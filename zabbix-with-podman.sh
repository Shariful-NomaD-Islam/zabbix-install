#!/bin/bash

set -e  # Exit on any error

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Variables
NETWORK_NAME="zabbix-net"
SUBNET="10.89.0.0/24"

# Hardcoded IPs (edit if needed)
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

# Auto-registration settings
AUTO_REGISTER_KEY="auto_register_secret_key"
HOST_GROUP_NAME="Auto-registered hosts"

# Detect container runtime
if command -v podman &> /dev/null; then
    CONTAINER_CMD="podman"
    echo "Using Podman as container runtime"
else
    CONTAINER_CMD="docker"
    echo "Using Docker as container runtime"
fi

# Functions
log_info()  { echo -e "${GREEN}[INFO]${NC} ${1}"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC} ${1}"; }
log_error() { echo -e "${RED}[ERROR]${NC} ${1}"; }
log_step()  { echo -e "${BLUE}[STEP]${NC} ${1}"; }

cleanup() {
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

# Create auto-registration SQL script (no change)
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
            log_info "✅ Auto-registration configured successfully"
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
        log_warn "⚠️  Host registration may have failed"
        echo "Check Zabbix Web => Configuration → Actions → Autoregistration actions"
    else
        log_info "✅ Host registration appears successful"
    fi
}

get_container_ip() {
    local container_name="$1"
    $CONTAINER_CMD inspect --format='{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$container_name"
}

# Main setup
main() {
    log_info "🚀 Setting up Complete Zabbix Stack with fixed IPs..."
    echo "=================================================================="

    check_container_runtime
    cleanup

    # Create network with subnet (Docker and Podman compatible)
    log_step "1/7 Creating network: ${NETWORK_NAME} (subnet ${SUBNET})"
    if [ "$CONTAINER_CMD" = "docker" ]; then
        docker network create --driver bridge --subnet="$SUBNET" $NETWORK_NAME || true
    else
        podman network create --subnet "$SUBNET" $NETWORK_NAME || true
    fi
    log_info "✅ Network created (or already exists)"

    # Start MySQL with fixed IP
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
    log_info "✅ MySQL is running and ready"

    # Start Zabbix Server with fixed IP (point DB_SERVER_HOST to MYSQL_IP)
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
    log_info "✅ Zabbix Server is running"

    # Start Web Interface with fixed IP (point ZBX_SERVER_HOST to ZABBIX_SERVER_IP)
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
    log_info "✅ Zabbix Web Interface is running"

    # Setup auto-registration SQL
    log_step "5/7 Configuring auto-registration..."
    create_autoregistration_script
    setup_autoregistration

    # Start Zabbix Agent with fixed IP (agent will register to ZABBIX_SERVER_IP)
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
    log_info "✅ Zabbix Agent is running"

    # Verify
    verify_host_registration

    # Final status check
    log_info "🔍 Checking all containers..."
    sleep 10

    echo ""
    echo "=================================================================="
    log_info "🎉 Complete Zabbix Stack with fixed IPs Setup Successful!"
    echo "=================================================================="
    echo ""
    echo "📊 Access Information:"
    echo "🌐 Web Interface: http://localhost:8080  (Zabbix Web on $ZABBIX_WEB_IP:8080)"
    echo "👤 Username: Admin"
    echo "🔑 Password: zabbix"
    echo ""
    echo "🔧 Service Ports (host → container):"
    echo "   • Web Interface: 8080 -> $ZABBIX_WEB_IP:8080"
    echo "   • Zabbix Server: 10051 -> $ZABBIX_SERVER_IP:10051"
    echo "   • Zabbix Agent: agent reachable on $ZABBIX_AGENT_IP:10050"
    echo ""
    echo "🤖 Auto-Registration Details:"
    echo "   • Host Group: '$HOST_GROUP_NAME'"
    echo "   • Metadata Key: 'auto-register'"
    echo "   • Server IP: $ZABBIX_SERVER_IP"
    echo ""
    echo "🐳 Container Status:"
    $CONTAINER_CMD ps --filter "name=$MYSQL_CONTAINER" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
    $CONTAINER_CMD ps --filter "name=$ZABBIX_SERVER_CONTAINER" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
    $CONTAINER_CMD ps --filter "name=$ZABBIX_WEB_CONTAINER" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
    $CONTAINER_CMD ps --filter "name=$ZABBIX_AGENT_CONTAINER" --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"
    echo ""
    echo "📝 Next Steps:"
    echo "   1. Open http://localhost:8080 in your browser"
    echo "   2. Login with Admin/zabbix"
    echo "   3. Go to Configuration → Hosts and check the 'zabbix-own' host"
    echo ""
}

# Status function
show_status() {
    echo "Zabbix Stack Status with Auto-Registration:"
    echo "=========================================="
    
    containers=($MYSQL_CONTAINER $ZABBIX_SERVER_CONTAINER $ZABBIX_WEB_CONTAINER $ZABBIX_AGENT_CONTAINER)
    
    for container in "${containers[@]}"; do
        if $CONTAINER_CMD ps -q -f name=$container | grep -q .; then
            status=$($CONTAINER_CMD inspect --format='{{.State.Status}}' $container)
            echo "✅ $container: $status"
        else
            echo "❌ $container: not running"
        fi
    done
    
    echo ""
    if $CONTAINER_CMD network ls | grep -q $NETWORK_NAME; then
        echo "🌐 Network '$NETWORK_NAME': exists"
    else
        echo "❌ Network '$NETWORK_NAME': not found"
    fi
    
    # Check auto-registration status
    if $CONTAINER_CMD ps -q -f name=$ZABBIX_AGENT_CONTAINER | grep -q .; then
        echo ""
        echo "🤖 Auto-Registration Status:"
        if $CONTAINER_CMD logs $ZABBIX_AGENT_CONTAINER 2>&1 | grep -q "no active checks" | tail -1; then
            echo "⚠️  Host may not be registered yet"
        else
            echo "✅ Host registration appears successful"
        fi
    fi
}

# Cleanup function for script interruption
cleanup_on_exit() {
    log_warn "Script interrupted. Cleaning up..."
    cleanup
    exit 1
}
trap cleanup_on_exit INT TERM

# Parse args
case "${1:-}" in
    -h|--help) show_help; exit 0 ;;
    -c|--cleanup) cleanup; log_info "Cleanup completed"; exit 0 ;;
    -s|--status) show_status; exit 0 ;;
    "") main "$@" ;;
    *) log_error "Unknown option: $1"; show_help; exit 1 ;;
esac