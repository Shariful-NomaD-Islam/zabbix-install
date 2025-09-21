#!/bin/bash
# Graylog Docker/Podman Installer
# Usage:
#   ./graylog-installer.sh                  # Install non-secured version (default)
#   ./graylog-installer.sh non-secured      # Install non-secured version
#   ./graylog-installer.sh secured          # Install secured version
#   ./graylog-installer.sh help             # Show help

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

# Configuration
NETWORK_NAME="graylog-net"
MONGO_CONTAINER="mongo"
OPENSEARCH_CONTAINER="opensearch"
GRAYLOG_CONTAINER="graylog"
MONGO_USER="admin"
MONGO_PASS="admin"
GRAYLOG_USER="admin"
GRAYLOG_PASS="admin"

show_help() {
    echo "Graylog Installer Script"
    echo "Usage: $0 [mode]"
    echo "Modes:"
    echo "  non-secured     Install Graylog with OpenSearch security disabled (default)"
    echo "  secured         Install Graylog with OpenSearch security enabled"
    echo "  help            Show this help message"
    echo ""
    echo "Access: http://localhost:9000 (admin/admin)"
}

detect_container_runtime() {
    if command -v podman &> /dev/null; then
        CONTAINER_CMD="podman"
        log_info "Using Podman as container runtime"
    elif command -v docker &> /dev/null; then
        CONTAINER_CMD="docker"
        log_info "Using Docker as container runtime"
    else
        log_error "Neither Podman nor Docker is installed"
        exit 1
    fi
}

check_container_runtime() {
    if [ "$CONTAINER_CMD" = "docker" ]; then
        if ! docker info &> /dev/null; then
            log_error "Docker daemon is not running"
            exit 1
        fi
    fi
}

cleanup() {
    log_warn "Cleaning up existing containers and network..."
    $CONTAINER_CMD rm -f $MONGO_CONTAINER $OPENSEARCH_CONTAINER $GRAYLOG_CONTAINER 2>/dev/null || true
    $CONTAINER_CMD network rm $NETWORK_NAME 2>/dev/null || true
}

create_network() {
    log_step "1/4 Creating network: $NETWORK_NAME"
    if [ "$CONTAINER_CMD" = "docker" ]; then
        docker network create --driver bridge $NETWORK_NAME || true
    else
        podman network create $NETWORK_NAME || true
    fi
    log_info "✅ Network created (or already exists)"
}

start_mongodb() {
    log_step "2/4 Starting MongoDB..."
    $CONTAINER_CMD run --name $MONGO_CONTAINER \
        -d --rm \
        --network $NETWORK_NAME \
        -e MONGO_INITDB_ROOT_USERNAME=$MONGO_USER \
        -e MONGO_INITDB_ROOT_PASSWORD=$MONGO_PASS \
        mongo:6.0
    
    log_info "Waiting for MongoDB to be ready..."
    sleep 15
    log_info "✅ MongoDB is running"
}

start_opensearch_non_secured() {
    log_step "3/4 Starting OpenSearch (non-secured)..."
    $CONTAINER_CMD run --name $OPENSEARCH_CONTAINER \
        -d --rm \
        --network $NETWORK_NAME \
        -e "discovery.type=single-node" \
        -e "OPENSEARCH_JAVA_OPTS=-Xms1g -Xmx1g" \
        -e "plugins.security.disabled=true" \
        -p 9200:9200 \
        opensearchproject/opensearch:2.11.1
    
    log_info "Waiting for OpenSearch to be ready..."
    sleep 20
    log_info "✅ OpenSearch is running (security disabled)"
}

start_opensearch_secured() {
    log_step "3/4 Starting OpenSearch (secured)..."
    $CONTAINER_CMD run --name $OPENSEARCH_CONTAINER \
        -d --rm \
        --network $NETWORK_NAME \
        -e "discovery.type=single-node" \
        -e "OPENSEARCH_JAVA_OPTS=-Xms512m -Xmx512m" \
        -p 9200:9200 \
        opensearchproject/opensearch:2.11.1
    
    log_info "Waiting for OpenSearch to be ready..."
    sleep 20
    log_info "✅ OpenSearch is running (security enabled)"
}

start_graylog_non_secured() {
    log_step "4/4 Starting Graylog (non-secured)..."
    $CONTAINER_CMD run --name $GRAYLOG_CONTAINER \
        -d --rm \
        --network $NETWORK_NAME \
        -p 9000:9000 \
        -p 12201:12201/udp \
        -e GRAYLOG_PASSWORD_SECRET="$(openssl rand -base64 32)" \
        -e GRAYLOG_ROOT_PASSWORD_SHA2="$(echo -n $GRAYLOG_PASS | sha256sum | awk '{print $1}')" \
        -e GRAYLOG_HTTP_EXTERNAL_URI="http://127.0.0.1:9000/" \
        -e GRAYLOG_MONGODB_URI="mongodb://$MONGO_USER:$MONGO_PASS@$MONGO_CONTAINER:27017/admin" \
        -e GRAYLOG_ELASTICSEARCH_HOSTS="http://$OPENSEARCH_CONTAINER:9200" \
        graylog/graylog:6.3.3
    
    log_info "Waiting for Graylog to be ready..."
    sleep 30
    log_info "✅ Graylog is running"
}

start_graylog_secured() {
    log_step "4/4 Starting Graylog (secured)..."
    $CONTAINER_CMD run --name $GRAYLOG_CONTAINER \
        -d --rm \
        --network $NETWORK_NAME \
        -p 9000:9000 \
        -p 12201:12201/udp \
        -e GRAYLOG_PASSWORD_SECRET="$(openssl rand -base64 32)" \
        -e GRAYLOG_ROOT_PASSWORD_SHA2="$(echo -n $GRAYLOG_PASS | sha256sum | awk '{print $1}')" \
        -e GRAYLOG_HTTP_EXTERNAL_URI="http://127.0.0.1:9000/" \
        -e GRAYLOG_MONGODB_URI="mongodb://$MONGO_USER:$MONGO_PASS@$MONGO_CONTAINER:27017/admin" \
        -e GRAYLOG_ELASTICSEARCH_HOSTS="https://admin:admin@$OPENSEARCH_CONTAINER:9200" \
        graylog/graylog:6.3.3
    
    log_info "Waiting for Graylog to be ready..."
    sleep 30
    log_info "✅ Graylog is running"
}

install_non_secured() {
    log_info "Installing Graylog stack (non-secured mode)"
    detect_container_runtime
    check_container_runtime
    cleanup
    create_network
    start_mongodb
    start_opensearch_non_secured
    start_graylog_non_secured
    show_success_message
}

install_secured() {
    log_info "Installing Graylog stack (secured mode)"
    detect_container_runtime
    check_container_runtime
    cleanup
    create_network
    start_mongodb
    start_opensearch_secured
    start_graylog_secured
    show_success_message
}

show_success_message() {
    echo ""
    log_info "🎉 Graylog installation completed successfully!"
    echo ""
    echo "Access Information:"
    echo "=================="
    echo "Web Interface: http://localhost:9000"
    echo "Username: $GRAYLOG_USER"
    echo "Password: $GRAYLOG_PASS"
    echo ""
    echo "Services:"
    echo "- MongoDB: Internal network only"
    echo "- OpenSearch: http://localhost:9200"
    echo "- Graylog: http://localhost:9000 (web), UDP 12201 (GELF)"
    echo ""
    echo "Container Runtime: $CONTAINER_CMD"
    echo "Network: $NETWORK_NAME"
}

# Main entrypoint
case "${1:-non-secured}" in
    non-secured|"")
        install_non_secured
        ;;
    secured)
        install_secured
        ;;
    help|-h|--help)
        show_help
        ;;
    *)
        echo "Unknown mode: $1"
        show_help
        exit 1
        ;;
esac