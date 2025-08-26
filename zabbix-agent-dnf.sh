#!/bin/bash
# Simple Zabbix Agent 2 Installation Script
# Usage: ./install-zabbix-agent2.sh <server_ip> <server_port> <listen_port> <hostname>

set -e

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Check parameters
if [ $# -ne 4 ]; then
    echo "Usage: $0 <server_ip> <server_port> <listen_port> <hostname>"
    echo "Example: $0 192.168.100.20 10051 10050 bec_client"
    exit 1
fi

SERVER_IP=$1
SERVER_PORT=$2
LISTEN_PORT=$3
HOSTNAME=$4

log_info "Installing Zabbix Agent 2 with config:"
echo "  Server: $SERVER_IP:$SERVER_PORT"
echo "  Listen: $LISTEN_PORT"
echo "  Hostname: $HOSTNAME"

# Install RPM
log_info "Installing Zabbix Agent 2 RPM..."
#sudo rpm -Uvh https://repo.zabbix.com/zabbix/7.4/stable/rhel/9/x86_64/zabbix-agent2-7.4.1-release1.el9.x86_64.rpm

# Install via DNF
#log_info "Installing dependencies..."
#sudo dnf install zabbix-agent2 -y
sudo dnf localinstall zabbix-agent2-7.4.1-release1.el9.x86_64.rpm 

# Verify installation
zabbix_agent2 --version

# Configure firewall
log_info "Configuring firewall..."
sudo firewall-cmd --permanent --add-port=$LISTEN_PORT/tcp
sudo firewall-cmd --permanent --add-service=zabbix-agent
sudo firewall-cmd --reload

# Create configuration file
log_info "Creating configuration..."
sudo tee /etc/zabbix/zabbix_agent2.conf << EOF
ListenPort=$LISTEN_PORT
ListenIP=0.0.0.0
Server=$SERVER_IP
ServerActive=$SERVER_IP:$SERVER_PORT
Hostname=$HOSTNAME
EOF

# Setup service
log_info "Setting up service..."
sudo mkdir -p /run/zabbix
sudo chown zabbix:zabbix /run/zabbix

# Start and enable service
log_info "Starting service..."
sudo systemctl start zabbix-agent2
sudo systemctl enable zabbix-agent2

# Check status
if sudo systemctl is-active --quiet zabbix-agent2; then
    log_info "✅ Zabbix Agent 2 installed and running successfully!"
    echo "Configuration: $SERVER_IP:$SERVER_PORT -> $HOSTNAME:$LISTEN_PORT"
else
    log_error "❌ Service failed to start"
    exit 1
fi
