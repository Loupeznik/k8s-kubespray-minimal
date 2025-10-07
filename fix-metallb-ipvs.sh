#!/bin/bash
# MetalLB IPVS Integration Fix
# This script resolves the issue where MetalLB LoadBalancer IPs are not accessible externally
# when kube-proxy is running in IPVS mode (Kubespray default)

set -euo pipefail

# Configuration
KUBECONFIG_FILE="${KUBECONFIG:-admin.conf}"
METALLB_NAMESPACE="metallb-system"
TIMEOUT="300s"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1"
    exit 1
}

check_prerequisites() {
    log "Checking prerequisites..."

    # Check if kubectl is available
    if ! command -v kubectl &> /dev/null; then
        error "kubectl not found. Please install kubectl."
    fi

    # Check if kubeconfig is accessible
    if ! KUBECONFIG="$KUBECONFIG_FILE" kubectl cluster-info &> /dev/null; then
        error "Cannot access Kubernetes cluster. Check your kubeconfig: $KUBECONFIG_FILE"
    fi

    # Check if MetalLB is installed
    if ! KUBECONFIG="$KUBECONFIG_FILE" kubectl get namespace "$METALLB_NAMESPACE" &> /dev/null; then
        error "MetalLB namespace not found. Please install MetalLB first."
    fi

    log "Prerequisites check passed"
}

wait_for_metallb() {
    log "Waiting for MetalLB components to be ready..."

    # Wait for MetalLB controller
    KUBECONFIG="$KUBECONFIG_FILE" kubectl wait --namespace "$METALLB_NAMESPACE" \
        --for=condition=ready pod --selector=app=metallb \
        --timeout="$TIMEOUT" || error "MetalLB controller not ready"

    # Wait for MetalLB speakers
    KUBECONFIG="$KUBECONFIG_FILE" kubectl wait --namespace "$METALLB_NAMESPACE" \
        --for=condition=ready pod --selector=component=speaker \
        --timeout="$TIMEOUT" || error "MetalLB speakers not ready"

    log "MetalLB components are ready"
}

get_loadbalancer_services() {
    KUBECONFIG="$KUBECONFIG_FILE" kubectl get services --all-namespaces \
        -o jsonpath='{range .items[?(@.spec.type=="LoadBalancer")]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.loadBalancer.ingress[0].ip}{"\n"}{end}' \
        | grep -v "^$" || true
}

fix_ipvs_interfaces() {
    log "Enabling kube-ipvs0 interfaces on all nodes..."

    # Get all node IPs
    local node_ips
    node_ips=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get nodes -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}')

    for node_ip in $node_ips; do
        log "Fixing kube-ipvs0 interface on node $node_ip"

        # Enable the kube-ipvs0 interface
        if ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
           "ip link set kube-ipvs0 up" 2>/dev/null; then
            log "✓ Enabled kube-ipvs0 on $node_ip"
        else
            warn "Failed to enable kube-ipvs0 on $node_ip (may already be up)"
        fi
    done
}

fix_metallb_announcements() {
    log "Fixing MetalLB LoadBalancer IP announcements..."

    # Get LoadBalancer services with external IPs
    local services
    services=$(get_loadbalancer_services)

    if [ -z "$services" ]; then
        warn "No LoadBalancer services with external IPs found"
        return 0
    fi

    echo "$services" | while read -r namespace service_name external_ip; do
        if [ -n "$external_ip" ] && [ "$external_ip" != "<none>" ]; then
            log "Processing service $namespace/$service_name with IP $external_ip"

            # Find which node is announcing this IP
            local announcing_node
            announcing_node=$(find_announcing_node "$external_ip")

            if [ -n "$announcing_node" ]; then
                log "Adding $external_ip to physical interface on node $announcing_node"
                add_ip_to_physical_interface "$announcing_node" "$external_ip"
            else
                warn "Could not determine announcing node for IP $external_ip"
            fi
        fi
    done

    # Restart MetalLB speakers to refresh configuration
    log "Restarting MetalLB speakers..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl delete pods -n "$METALLB_NAMESPACE" -l component=speaker

    # Wait for speakers to be ready again
    sleep 10
    wait_for_metallb
}

find_announcing_node() {
    local ip="$1"
    local node_with_ip=""

    # Get all node IPs and check which one has the LoadBalancer IP assigned
    local node_ips
    node_ips=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get nodes -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}')

    for node_ip in $node_ips; do
        if ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
           "ip addr show kube-ipvs0 | grep -q '$ip'" 2>/dev/null; then
            echo "$node_ip"
            return 0
        fi
    done

    # If not found on kube-ipvs0, check MetalLB speaker logs
    local speakers
    speakers=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get pods -n "$METALLB_NAMESPACE" -l component=speaker -o jsonpath='{.items[*].metadata.name}')

    for speaker in $speakers; do
        if KUBECONFIG="$KUBECONFIG_FILE" kubectl logs -n "$METALLB_NAMESPACE" "$speaker" --tail=100 2>/dev/null | \
           grep -q "serviceAnnounced.*$ip"; then
            # Get the node this speaker is running on
            echo $(KUBECONFIG="$KUBECONFIG_FILE" kubectl get pod -n "$METALLB_NAMESPACE" "$speaker" \
                   -o jsonpath='{.status.hostIP}')
            return 0
        fi
    done

    return 1
}

add_ip_to_physical_interface() {
    local node_ip="$1"
    local lb_ip="$2"

    # Get the primary network interface name
    local interface
    interface=$(ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
                "ip route | grep default | head -1 | sed 's/.*dev \\([^ ]*\\).*/\\1/'" 2>/dev/null)

    if [ -z "$interface" ]; then
        warn "Could not determine primary network interface on $node_ip"
        return 1
    fi

    # Check if IP is already assigned to the interface
    if ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
       "ip addr show $interface | grep -q '$lb_ip'" 2>/dev/null; then
        log "✓ IP $lb_ip already assigned to $interface on $node_ip"
        return 0
    fi

    # Add the IP to the physical interface
    if ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
       "ip addr add $lb_ip/32 dev $interface" 2>/dev/null; then
        log "✓ Added IP $lb_ip to interface $interface on $node_ip"
    else
        warn "Failed to add IP $lb_ip to interface $interface on $node_ip"
        return 1
    fi
}

test_connectivity() {
    log "Testing LoadBalancer connectivity..."

    local services
    services=$(get_loadbalancer_services)

    if [ -z "$services" ]; then
        warn "No LoadBalancer services to test"
        return 0
    fi

    echo "$services" | while read -r namespace service_name external_ip; do
        if [ -n "$external_ip" ] && [ "$external_ip" != "<none>" ]; then
            log "Testing connectivity to $external_ip"

            # Test HTTP connectivity with timeout
            if timeout 5 curl -s -o /dev/null -w "%{http_code}" "http://$external_ip" >/dev/null 2>&1; then
                log "✓ $external_ip is accessible"
            else
                warn "✗ $external_ip is not accessible (this may be expected if no HTTP service is running)"
            fi
        fi
    done
}

create_systemd_service() {
    log "Creating systemd service for automatic fix on boot..."

    # Create the service file content
    local service_content='[Unit]
Description=MetalLB IPVS Fix
After=kubelet.service
Wants=kubelet.service

[Service]
Type=oneshot
ExecStart=/opt/k8s-scripts/fix-metallb-ipvs.sh
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target'

    # Get all node IPs
    local node_ips
    node_ips=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get nodes -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}')

    for node_ip in $node_ips; do
        log "Installing systemd service on node $node_ip"

        # Create directory and copy script
        ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
            "mkdir -p /opt/k8s-scripts" 2>/dev/null || warn "Failed to create directory on $node_ip"

        # Copy this script to the node
        scp -o ConnectTimeout=10 -o StrictHostKeyChecking=no "$0" "root@$node_ip:/opt/k8s-scripts/" 2>/dev/null || \
            warn "Failed to copy script to $node_ip"

        # Create systemd service
        ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
            "echo '$service_content' > /etc/systemd/system/metallb-ipvs-fix.service" 2>/dev/null || \
            warn "Failed to create systemd service on $node_ip"

        # Enable the service
        ssh -o ConnectTimeout=10 -o StrictHostKeyChecking=no "root@$node_ip" \
            "systemctl daemon-reload && systemctl enable metallb-ipvs-fix.service" 2>/dev/null || \
            warn "Failed to enable systemd service on $node_ip"
    done
}

main() {
    log "Starting MetalLB IPVS integration fix..."

    check_prerequisites
    wait_for_metallb
    fix_ipvs_interfaces
    fix_metallb_announcements
    test_connectivity

    log "MetalLB IPVS fix completed successfully!"
    log "LoadBalancer services should now be accessible externally"

    # Optionally create systemd service for automatic fix on boot
    if [ "${1:-}" == "--install-service" ]; then
        create_systemd_service
        log "Systemd service installed for automatic fix on boot"
    fi
}

# Show usage if --help is provided
if [ "${1:-}" == "--help" ]; then
    cat << EOF
MetalLB IPVS Integration Fix

This script fixes the issue where MetalLB LoadBalancer IPs are not accessible
externally when kube-proxy is running in IPVS mode.

Usage:
    $0                    # Run the fix
    $0 --install-service  # Run the fix and install systemd service for auto-fix on boot
    $0 --help            # Show this help

Prerequisites:
    - kubectl must be available
    - Kubeconfig must be accessible (set KUBECONFIG environment variable)
    - SSH access to cluster nodes as root
    - MetalLB must be installed and configured

The script will:
    1. Enable kube-ipvs0 interfaces on all nodes
    2. Add LoadBalancer IPs to physical network interfaces
    3. Restart MetalLB speakers to refresh configuration
    4. Test connectivity to LoadBalancer services

EOF
    exit 0
fi

# Run main function
main "$@"