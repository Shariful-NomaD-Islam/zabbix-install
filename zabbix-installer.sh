#!/bin/bash
# Zabbix Installer: Native Agent or Full Stack with Containers
# Usage:
#   ./zabbix-installer.sh agent   # Install Zabbix Agent 2 natively
#   ./zabbix-installer.sh stack   # Deploy full Zabbix stack with containers
#   ./zabbix-installer.sh help    # Show help

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step()  { echo -e "${BLUE}[STEP]${NC} $1"; }

show_help() {
    echo "Zabbix Installer Script"
    echo "Usage: $0 <mode> [args]"
    echo "Modes:"
    echo "  agent <server_ip> <server_port> <listen_port> <hostname>   Install Zabbix Agent 2 natively"
    echo "  stack [option]                                           Manage Zabbix stack with containers"
    echo "    stack -i|--install     Full install (default)"
    echo "    stack -c|--cleanup     Cleanup all stack containers/network"
    echo "    stack -s|--status      Show status of stack containers/network"
    echo "  help                                                   Show this help message"
}

install_agent() {
    if [ $# -ne 4 ]; then
        echo "Usage: $0 agent <server_ip> <server_port> <listen_port> <hostname>"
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
    log_info "Installing Zabbix Agent 2 RPM..."
    sudo dnf localinstall zabbix-agent2-7.4.1-release1.el9.x86_64.rpm
    zabbix_agent2 --version
    log_info "Configuring firewall..."
    sudo firewall-cmd --permanent --add-port=$LISTEN_PORT/tcp
    sudo firewall-cmd --permanent --add-service=zabbix-agent
    sudo firewall-cmd --reload
    log_info "Creating configuration..."
    sudo tee /etc/zabbix/zabbix_agent2.conf << EOF
ListenPort=$LISTEN_PORT
ListenIP=0.0.0.0
Server=$SERVER_IP
ServerActive=$SERVER_IP:$SERVER_PORT
Hostname=$HOSTNAME
EOF
    log_info "Setting up service..."
    sudo mkdir -p /run/zabbix
    sudo chown zabbix:zabbix /run/zabbix
    log_info "Starting service..."
    sudo systemctl start zabbix-agent2
    sudo systemctl enable zabbix-agent2
    if sudo systemctl is-active --quiet zabbix-agent2; then
        log_info "\u2705 Zabbix Agent 2 installed and running successfully!"
        echo "Configuration: $SERVER_IP:$SERVER_PORT -> $HOSTNAME:$LISTEN_PORT"
    else
        log_error "\u274c Service failed to start"
        exit 1
    fi
}

# --- Container Stack Section (from zabbix-with-podman.sh) ---

NETWORK_NAME="zabbix-net"
SUBNET="10.89.0.0/24"
MYSQL_IP="10.89.0.5"
ZABBIX_SERVER_IP="10.89.0.10"
ZABBIX_WEB_IP="10.89.0.11"
ZABBIX_AGENT_IP="10.89.0.12"
MYSQL_CONTAINER="mysql-server"
ZABBIX_SERVER_CONTAINER="zabbix-server-mysql"
ZABBIX_WEB_CONTAINER="zabbix-web-nginx-mysql"
ZABBIX_AGENT_CONTAINER="zabbix-agent"
DB_NAME="zabbix"
DB_USER="zabbix"
DB_PASSWORD="zabbix_pwd"
ROOT_PASSWORD="root_pwd"
AUTO_REGISTER_KEY="auto_register_secret_key"
HOST_GROUP_NAME="Auto-registered hosts"


# Show status of stack containers/network
show_status() {
    if command -v podman &> /dev/null; then
        CONTAINER_CMD="podman"
    else
        CONTAINER_CMD="docker"
    fi
    echo "Zabbix Stack Status with Auto-Registration:"
    echo "=========================================="
    containers=($MYSQL_CONTAINER $ZABBIX_SERVER_CONTAINER $ZABBIX_WEB_CONTAINER $ZABBIX_AGENT_CONTAINER)
    for container in "${containers[@]}"; do
        if $CONTAINER_CMD ps -q -f name=$container | grep -q .; then
            status=$($CONTAINER_CMD inspect --format='{{.State.Status}}' $container)
            echo "\u2705 $container: $status"
        else
            echo "\u274c $container: not running"
        fi
    done
    echo ""
    if $CONTAINER_CMD network ls | grep -q $NETWORK_NAME; then
        echo "\ud83c\udf10 Network '$NETWORK_NAME': exists"
    else
        echo "\u274c Network '$NETWORK_NAME': not found"
    fi
    # Check auto-registration status
    if $CONTAINER_CMD ps -q -f name=$ZABBIX_AGENT_CONTAINER | grep -q .; then
        echo ""
        echo "\ud83e\udd16 Auto-Registration Status:"
        if $CONTAINER_CMD logs $ZABBIX_AGENT_CONTAINER 2>&1 | grep -q "no active checks" | tail -1; then
            echo "\u26a0\ufe0f  Host may not be registered yet"
        else
            echo "\u2705 Host registration appears successful"
        fi
    fi
}

# Full install (default stack action)
stack_install() {
    # Detect container runtime
    if command -v podman &> /dev/null; then
        CONTAINER_CMD="podman"
        log_info "Using Podman as container runtime"
    else
        CONTAINER_CMD="docker"
        log_info "Using Docker as container runtime"
    fi
    check_container_runtime
    cleanup
    # Create network
    log_step "1/7 Creating network: ${NETWORK_NAME} (subnet ${SUBNET})"
    if [ "$CONTAINER_CMD" = "docker" ]; then
        docker network create --driver bridge --subnet="$SUBNET" $NETWORK_NAME || true
    else
        podman network create --subnet "$SUBNET" $NETWORK_NAME || true
    fi
    log_info "\u2705 Network created (or already exists)"
    # Start MySQL
    log_step "2/7 Starting MySQL Database ($MYSQL_IP)..."
    $CONTAINER_CMD run --name $MYSQL_CONTAINER \
        --network $NETWORK_NAME --ip $MYSQL_IP \
        -e MYSQL_DATABASE="$DB_NAME" \
        -e MYSQL_USER="$DB_USER" \
        -e MYSQL_PASSWORD="$DB_PASSWORD" \
        -e MYSQL_ROOT_PASSWORD="$ROOT_PASSWORD" \
        --restart=unless-stopped \
        -d mysql:8.0 \
        --log-bin-trust-function-creators=1
    wait_for_container $MYSQL_CONTAINER 30 "mysqladmin ping -h 127.0.0.1 --silent"
    log_info "\u2705 MySQL is running and ready"
    # Start Zabbix Server
    log_step "3/7 Starting Zabbix Server ($ZABBIX_SERVER_IP)..."
    $CONTAINER_CMD run --name $ZABBIX_SERVER_CONTAINER \
        --network $NETWORK_NAME --ip $ZABBIX_SERVER_IP \
        -e DB_SERVER_HOST="$MYSQL_IP" \
        -e MYSQL_DATABASE="$DB_NAME" \
        -e MYSQL_USER="$DB_USER" \
        -e MYSQL_PASSWORD="$DB_PASSWORD" \
        -e ZBX_CACHESIZE=128M \
        -e ZBX_TRENDCACHESIZE=4M \
        -e ZBX_HISTORYCACHESIZE=16M \
        -e ZBX_HISTORYINDEXCACHESIZE=4M \
        -e ZBX_STARTTRAPPERS=5 \
        -e ZBX_STARTPREPROCESSORS=3 \
        -e ZBX_STARTDBSYNCERS=4 \
        -e ZBX_ENABLEREMOTECOMMANDS=1 \
        -e ZBX_LOGREMOTECOMMANDS=1 \
        -e ZBX_AUTOREGISTRATION=1 \
        -p 10051:10051 \
        --restart=unless-stopped \
        -d zabbix/zabbix-server-mysql:latest
    wait_for_container $ZABBIX_SERVER_CONTAINER 60
    log_info "\u2705 Zabbix Server is running"
    # Start Web Interface
    log_step "4/7 Starting Zabbix Web Interface ($ZABBIX_WEB_IP)..."
    $CONTAINER_CMD run --name $ZABBIX_WEB_CONTAINER \
        --network $NETWORK_NAME --ip $ZABBIX_WEB_IP \
        -e ZBX_SERVER_HOST="$ZABBIX_SERVER_IP" \
        -e DB_SERVER_HOST="$MYSQL_IP" \
        -e MYSQL_DATABASE="$DB_NAME" \
        -e MYSQL_USER="$DB_USER" \
        -e MYSQL_PASSWORD="$DB_PASSWORD" \
        -e PHP_TZ="Asia/Dhaka" \
        -p 8080:8080 \
        --restart=unless-stopped \
        -d zabbix/zabbix-web-nginx-mysql:latest
    wait_for_container $ZABBIX_WEB_CONTAINER 30
    log_info "\u2705 Zabbix Web Interface is running"
    # Setup auto-registration SQL
    log_step "5/7 Configuring auto-registration..."
    create_autoregistration_script
    setup_autoregistration
    # Start Zabbix Agent
    log_step "6/7 Starting Zabbix Agent ($ZABBIX_AGENT_IP)..."
    $CONTAINER_CMD run --name $ZABBIX_AGENT_CONTAINER \
        --network $NETWORK_NAME --ip $ZABBIX_AGENT_IP \
        -e ZBX_HOSTNAME="zabbix-own" \
        -e ZBX_SERVER_HOST="$ZABBIX_SERVER_IP" \
        -e ZBX_SERVER_ACTIVE="$ZABBIX_SERVER_IP:10051" \
        -e ZBX_METADATA="Linux $CONTAINER_CMD auto-register" \
        -e ZBX_TIMEOUT=30 \
        -e ZBX_ENABLEREMOTECOMMANDS=1 \
        -e ZBX_REFRESHACTIVECHECKS=60 \
        -e ZBX_BUFFERSEND=5 \
        -e ZBX_BUFFERSIZE=100 \
        -e ZBX_HOSTMETADATA="auto-register" \
        --restart=unless-stopped \
        --cap-add SYS_PTRACE \
        --cap-add SYS_ADMIN \
        -v /proc:/host/proc:ro \
        -v /sys:/host/sys:ro \
        -v /dev:/host/dev:ro \
        -v /etc:/host/etc:ro \
        -d zabbix/zabbix-agent:latest
    wait_for_container $ZABBIX_AGENT_CONTAINER 15
    log_info "\u2705 Zabbix Agent is running"
    # Verify
    verify_host_registration
    log_info "\ud83c\udf89 Complete Zabbix Stack with fixed IPs Setup Successful!"
    echo "Web: http://localhost:8080 (Admin/zabbix)"
}

cleanup() {
    if [ -z "$CONTAINER_CMD" ]; then
        if command -v podman &> /dev/null; then
            CONTAINER_CMD="podman"
        else
            CONTAINER_CMD="docker"
        fi
    fi
    log_warn "Cleaning up existing containers..."
    $CONTAINER_CMD rm -f $MYSQL_CONTAINER $ZABBIX_SERVER_CONTAINER $ZABBIX_WEB_CONTAINER $ZABBIX_AGENT_CONTAINER 2>/dev/null || true
    $CONTAINER_CMD network rm $NETWORK_NAME 2>/dev/null || true
}

check_container_runtime() {
    if ! command -v $CONTAINER_CMD &> /dev/null; then
        log_error "$CONTAINER_CMD is not installed or not in PATH"
        exit 1
    fi
    if [ "$CONTAINER_CMD" = "docker" ]; then
        if ! docker info &> /dev/null; then
            log_error "Docker daemon is not running"
            exit 1
        fi
    fi
}

wait_for_container() {
    local container_name="$1"
    local wait_time="${2:-30}"
    local check_command="${3:-}"
    log_info "Waiting for ${container_name} to be ready..."
    sleep $wait_time
    if [ ! -z "$check_command" ]; then
        local retries=0
        local max_retries=10
        while [ $retries -lt $max_retries ]; do
            if $CONTAINER_CMD exec $container_name $check_command &> /dev/null; then
                log_info "${container_name} is ready!"
                return 0
            fi
            log_info "Waiting for ${container_name}... (attempt $((retries + 1))/$max_retries)"
            sleep 10
            retries=$((retries + 1))
        done
        log_warn "${container_name} may not be fully ready, but continuing..."
    fi
}

create_autoregistration_script() {
    cat > /tmp/auto_registration.sql << 'EOF'
-- Create host group for auto-registered hosts
INSERT IGNORE INTO hstgrp (groupid, name, type) VALUES (100, 'Auto-registered hosts', 0);
-- Create action for auto-registration
INSERT IGNORE INTO actions (actionid, name, eventsource, evaltype, status, esc_period) 
VALUES (100, 'Auto registration action', 2, 0, 0, '1h');
-- Create condition for auto-registration (host metadata contains 'auto-register')
INSERT IGNORE INTO conditions (conditionid, actionid, conditiontype, operator, value) 
VALUES (100, 100, 24, 2, 'auto-register');
-- Create operation for auto-registration (add to group)
INSERT IGNORE INTO operations (operationid, actionid, operationtype, esc_period, esc_step_from, esc_step_to, evaltype) 
VALUES (100, 100, 4, 0, 1, 1, 0);
-- Link operation to host group
INSERT IGNORE INTO opgroup (opgroupid, operationid, groupid) VALUES (100, 100, 100);
-- Create operation for linking template (Template OS Linux by Zabbix agent)
INSERT IGNORE INTO operations (operationid, actionid, operationtype, esc_period, esc_step_from, esc_step_to, evaltype) 
VALUES (101, 100, 6, 0, 1, 1, 0);
-- Link template operation (Template OS Linux by Zabbix agent has templateid 10001)
INSERT IGNORE INTO optemplate (optemplateid, operationid, templateid) VALUES (100, 101, 10001);
EOF
}

setup_autoregistration() {
    log_info "Setting up auto-registration in database..."
    sleep 20
    if $CONTAINER_CMD cp /tmp/auto_registration.sql $MYSQL_CONTAINER:/tmp/auto_registration.sql; then
        if $CONTAINER_CMD exec $MYSQL_CONTAINER mysql -u root -p"$ROOT_PASSWORD" "$DB_NAME" -e "source /tmp/auto_registration.sql" 2>/dev/null; then
            log_info "\u2705 Auto-registration configured successfully"
        else
            log_warn "Auto-registration setup failed - manual configuration needed"
        fi
        $CONTAINER_CMD exec $MYSQL_CONTAINER rm -f /tmp/auto_registration.sql
    else
        log_warn "Could not copy auto-registration script"
    fi
    rm -f /tmp/auto_registration.sql
}

verify_host_registration() {
    log_info "Verifying host registration..."
    sleep 30
    if $CONTAINER_CMD logs $ZABBIX_AGENT_CONTAINER 2>&1 | grep -q "no active checks"; then
        log_warn "\u26a0\ufe0f  Host registration may have failed"
        echo "Check Zabbix Web => Configuration \u2192 Actions \u2192 Autoregistration actions"
    else
        log_info "\u2705 Host registration appears successful"
    fi
}

# --- Main Entrypoint ---


case "${1:-}" in
    agent)
        shift
        install_agent "$@"
        ;;
    stack)
        # Parse stack subcommands
        case "${2:-}" in
            -c|--cleanup)
                cleanup
                ;;
            -s|--status)
                show_status
                ;;
            -i|--install|"")
                stack_install
                ;;
            *)
                echo "Unknown stack option: $2"
                show_help
                exit 1
                ;;
        esac
        ;;
    help|-h|--help)
        show_help
        ;;
    *)
        show_help
        exit 1
        ;;
esac
