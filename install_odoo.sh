#!/bin/bash
################################################################################
# Script for installing Odoo 20 on Ubuntu 24.04 (could be used for other version too)
# Author: BanasTech Private Limited
#-------------------------------------------------------------------------------
# This script will install Odoo on your Ubuntu server. It can install multiple Odoo instances
# in one Ubuntu because of the different xmlrpc_ports
#-------------------------------------------------------------------------------
# Make a new file:
# sudo nano install_odoo.sh
# Place this content in it and then make the file executable:
# sudo chmod +x install_odoo.sh
# Execute the script to install Odoo:
# sudo ./install_odoo.sh
################################################################################

set -Eeuo pipefail

###############################################################################
# Global Variables
###############################################################################

readonly SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_VERSION="1.0.0"
readonly ODOO_VERSION="20.0"

readonly SERVICE_NAME="odoo20"

readonly ODOO_USER="odoo"
readonly ODOO_GROUP="odoo"

readonly ODOO_HOME="/opt/odoo"
readonly ODOO_SOURCE="${ODOO_HOME}/${SERVICE_NAME}"
readonly ODOO_VENV="${ODOO_HOME}/venv-${SERVICE_NAME}"

readonly CONFIG_FILE="/etc/${SERVICE_NAME}.conf"
readonly SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"

readonly LOG_DIR="/var/log/odoo"
readonly INST_LOG_FILE="${LOG_DIR}/install.log"
readonly ODOO_LOG_FILE="${LOG_DIR}/${SERVICE_NAME}.log"

# Edit these two values before running the script if you want a fixed
# master password / port instead of the defaults below.
ADMIN_PASSWORD="admin"
XMLRPC_PORT="8069"

###############################################################################
# Colors
###############################################################################

readonly RED="\033[0;31m"
readonly GREEN="\033[0;32m"
readonly YELLOW="\033[1;33m"
readonly BLUE="\033[0;34m"
readonly NC="\033[0m"

###############################################################################
# Logging
###############################################################################

mkdir -p "$LOG_DIR"
[[ -f "$INST_LOG_FILE" ]] || touch "$INST_LOG_FILE"

log() {
    echo -e "$1"
    echo "$(date '+%F %T') : $(echo -e "$1" | sed 's/\x1B\[[0-9;]*[mK]//g')" >>"$INST_LOG_FILE"
}

info()    { log "${BLUE}[INFO]${NC} $1"; }
success() { log "${GREEN}[SUCCESS]${NC} $1"; }
warning() { log "${YELLOW}[WARNING]${NC} $1"; }
fatal()   { log "${RED}[ERROR]${NC} $1"; exit 1; }

trap 'fatal "Installation failed at line $LINENO"' ERR

###############################################################################
# Banner
###############################################################################

banner() {
    echo
    echo "==============================================================="
    echo "                 ODOO 20 INSTALLER"
    echo "==============================================================="
    echo "Version : $SCRIPT_VERSION"
    echo " Odoo Version : ${ODOO_VERSION}"
    echo " Service Name : ${SERVICE_NAME}"
    echo "==============================================================="
    echo
}

check_root() {
    [[ "$EUID" -ne 0 ]] && fatal "Please run using sudo."
    success "Root permission verified."
}

check_os() {
    if ! grep -qi ubuntu /etc/os-release; then
        fatal "Only Ubuntu is supported."
    fi

    local VERSION
    VERSION=$(grep VERSION_ID /etc/os-release | cut -d '"' -f2)
    success "Ubuntu $VERSION detected."
}

check_internet() {
    info "Checking Internet..."

    if ping -c 3 github.com >/dev/null 2>&1; then
        success "Internet connection available."
    else
        fatal "Internet connection not found."
    fi
}

update_system() {
    info "Updating package index..."
    apt update -y
    success "Package index updated."
}

###############################################################################
# Package List
###############################################################################

readonly PACKAGES=(
    git
    curl
    wget
    gcc
    g++
    make

    python3
    python3-dev
    python3-pip
    python3-venv

    build-essential

    libxml2-dev
    libxslt1-dev
    libzip-dev
    zlib1g-dev
    libsasl2-dev
    libldap2-dev
    libjpeg-dev
    libpq-dev
    libffi-dev
    libssl-dev

    postgresql
    postgresql-contrib

    npm
    node-less

    wkhtmltopdf
)

install_packages() {
    info "Installing required packages..."

    for pkg in "${PACKAGES[@]}"; do
        if dpkg -s "$pkg" >/dev/null 2>&1; then
            warning "$pkg already installed."
            continue
        fi

        info "Installing $pkg ..."
        apt install -y "$pkg"
    done

    success "All required packages installed."
}

setup_postgresql() {
    info "Configuring PostgreSQL..."

    systemctl enable postgresql >/dev/null 2>&1

    if ! systemctl is-active --quiet postgresql; then
        systemctl start postgresql
    fi

    if sudo -u postgres psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='${ODOO_USER}'" | grep -q 1; then
        warning "PostgreSQL user '${ODOO_USER}' already exists."
    else
        sudo -u postgres createuser -s "$ODOO_USER"
        success "PostgreSQL user '${ODOO_USER}' created."
    fi
}

setup_odoo_user() {
    info "Checking Linux user..."

    if id "$ODOO_USER" >/dev/null 2>&1; then
        warning "Linux user '${ODOO_USER}' already exists."
    else
        useradd \
            --system \
            --home "$ODOO_HOME" \
            --shell /bin/bash \
            --create-home \
            --user-group \
            "$ODOO_USER"

        success "Linux user created."
    fi
}

create_directories() {
    info "Creating directories..."

    mkdir -p "$ODOO_HOME"
    mkdir -p "$LOG_DIR"

    chown -R "${ODOO_USER}:${ODOO_GROUP}" "$ODOO_HOME"
    chown -R "${ODOO_USER}:${ODOO_GROUP}" "$LOG_DIR"

    chmod 755 "$ODOO_HOME"
    chmod 755 "$LOG_DIR"

    success "Directories created."
}

###############################################################################
# Clone Odoo Source
###############################################################################

clone_odoo() {
    info "Checking Odoo source..."

    if [[ -d "${ODOO_SOURCE}/.git" ]]; then
        warning "Odoo 20 source already exists."
        info "Updating source..."

        cd "$ODOO_SOURCE"
        sudo -u "$ODOO_USER" git pull

        success "Source updated."
        return
    fi

    info "Cloning Odoo ${ODOO_VERSION}..."

    sudo -u "$ODOO_USER" git clone \
        --depth 1 \
        --branch "$ODOO_VERSION" \
        --single-branch \
        https://github.com/odoo/odoo.git \
        "$ODOO_SOURCE"

    success "Odoo source cloned."
}

###############################################################################
# Install OS Dependencies (Odoo's own setup script)
###############################################################################

install_os_dependencies() {
    info "Installing Odoo system dependencies..."

    cd "$ODOO_SOURCE"
    chmod +x setup/debinstall.sh
    ./setup/debinstall.sh

    success "System dependencies installed."
}

create_virtualenv() {
    info "Creating Python virtual environment..."

    if [[ ! -d "$ODOO_VENV" ]]; then
        sudo -u "$ODOO_USER" python3 -m venv "$ODOO_VENV"
    fi

    success "Virtual environment ready."
}

install_python_requirements() {
    info "Installing Python requirements..."

    # Upgrade pip to a stable version
    sudo -u "$ODOO_USER" "${ODOO_VENV}/bin/python" -m pip install --upgrade "pip<25"

    # Install basic build tools
    sudo -u "$ODOO_USER" "${ODOO_VENV}/bin/pip" install \
        wheel \
        "setuptools<70" \
        "Cython<3"

    # Install Odoo requirements without build isolation
    sudo -u "$ODOO_USER" "${ODOO_VENV}/bin/pip" install \
        --no-build-isolation \
        -r "${ODOO_SOURCE}/requirements.txt"

    success "Python requirements installed."
}

prepare_logs() {
    info "Preparing log directory..."

    mkdir -p "$LOG_DIR"
    [[ -f "$ODOO_LOG_FILE" ]] || touch "$ODOO_LOG_FILE"

    chown "${ODOO_USER}:${ODOO_GROUP}" "$LOG_DIR"
    chown "${ODOO_USER}:${ODOO_GROUP}" "$ODOO_LOG_FILE"

    chmod 755 "$LOG_DIR"
    chmod 644 "$ODOO_LOG_FILE"

    success "Log directory and log file are ready."
}

###############################################################################
# Generate Config
###############################################################################

generate_config() {
    info "Generating Odoo configuration..."

    cat >"$CONFIG_FILE" <<EOF
[options]

admin_passwd = ${ADMIN_PASSWORD}
db_host = False
db_port = False
db_user = ${ODOO_USER}
db_password = False
addons_path = ${ODOO_SOURCE}/addons
logfile = ${ODOO_LOG_FILE}
xmlrpc_port = ${XMLRPC_PORT}
proxy_mode = false
EOF

    chown "${ODOO_USER}:${ODOO_GROUP}" "$CONFIG_FILE"
    chmod 640 "$CONFIG_FILE"

    success "Configuration created."
}

###############################################################################
# Generate Service
###############################################################################

generate_service() {
    info "Creating systemd service..."

    cat >"$SERVICE_FILE" <<EOF
[Unit]
Description=Odoo 20 ERP
Documentation=https://www.odoo.com
After=network.target postgresql.service

[Service]
Type=simple

User=${ODOO_USER}
Group=${ODOO_GROUP}

WorkingDirectory=${ODOO_SOURCE}

ExecStart=${ODOO_VENV}/bin/python3 ${ODOO_SOURCE}/odoo-bin -c ${CONFIG_FILE}

Restart=always
RestartSec=5

KillMode=mixed

StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    chmod 644 "$SERVICE_FILE"
    success "Service created."
}

reload_systemd() {
    info "Reloading systemd..."
    systemctl daemon-reload
    success "Systemd reloaded."
}

enable_service() {
    info "Enabling ${SERVICE_NAME} service..."
    systemctl enable "$SERVICE_NAME"
    success "${SERVICE_NAME} service enabled."
}

start_service() {
    info "Starting ${SERVICE_NAME} service..."

    systemctl restart "$SERVICE_NAME"
    sleep 5

    if systemctl is-active --quiet "$SERVICE_NAME"; then
        success "${SERVICE_NAME} service started."
    else
        fatal "${SERVICE_NAME} service failed to start."
    fi
}

service_status() {
    info "Checking ${SERVICE_NAME} service status..."
    systemctl --no-pager status "$SERVICE_NAME"
}

###############################################################################
# Summary
###############################################################################

summary() {
    echo
    echo "==============================================================="
    success "Odoo20 Installation COMPLETED"
    echo
    
    echo "Port"
    echo "   ${XMLRPC_PORT}"
    echo

    echo "Master Password (database)"
    echo "   $ADMIN_PASSWORD"
    echo

    echo "Service"
    echo "   sudo systemctl status ${SERVICE_NAME}"
    echo

    echo "Start"
    echo "   sudo systemctl start ${SERVICE_NAME}"
    echo

    echo "Stop"
    echo "   sudo systemctl stop ${SERVICE_NAME}"
    echo

    echo "Restart"
    echo "   sudo systemctl restart ${SERVICE_NAME}"
    echo
    echo "==============================================================="
}

###############################################################################
# Main
###############################################################################

main() {
    banner

    check_root
    check_os
    check_internet

    update_system
    install_packages

    setup_postgresql
    setup_odoo_user
    create_directories

    clone_odoo
    install_os_dependencies

    create_virtualenv
    install_python_requirements

    prepare_logs
    generate_config
    generate_service

    reload_systemd
    enable_service
    start_service
    service_status

    summary
}

main
