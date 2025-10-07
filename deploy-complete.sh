#!/bin/bash
# Complete Kubernetes Cluster Deployment with MetalLB and ingress-nginx
# This script automates the entire deployment process and fixes common issues

set -euo pipefail

# Configuration
INVENTORY_FILE="${1:-inventory/k8s-prod-02/hosts.yaml}"
KUBECONFIG_FILE="admin.conf"
METALLB_VERSION="v0.14.8"
INGRESS_NGINX_VERSION="controller-v1.12.0"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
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

step() {
    echo -e "${BLUE}[STEP]${NC} $1"
}

check_prerequisites() {
    log "Checking prerequisites..."

    # Check if ansible is available
    if ! command -v ansible-playbook &> /dev/null; then
        error "ansible-playbook not found. Please install Ansible."
    fi

    # Check if inventory file exists
    if [ ! -f "$INVENTORY_FILE" ]; then
        error "Inventory file not found: $INVENTORY_FILE"
    fi

    # Check if kubectl is available
    if ! command -v kubectl &> /dev/null; then
        error "kubectl not found. Please install kubectl."
    fi

    log "Prerequisites check passed"
}

test_connectivity() {
    log "Testing SSH connectivity to nodes..."

    if ansible -i "$INVENTORY_FILE" all -m ping; then
        log "SSH connectivity test passed"
    else
        error "SSH connectivity test failed. Check your inventory and SSH keys."
    fi
}

deploy_cluster() {
    step "Deploying Kubernetes cluster..."

    log "Starting cluster deployment (this may take 15-30 minutes)..."
    if ansible-playbook -i "$INVENTORY_FILE" --become --become-user=root cluster.yml; then
        log "✓ Cluster deployment completed successfully"
    else
        error "Cluster deployment failed"
    fi
}

fetch_kubeconfig() {
    step "Fetching kubeconfig..."

    local master_ip
    master_ip=$(ansible-inventory -i "$INVENTORY_FILE" --list | jq -r '.kube_control_plane.children.etcd.hosts[0]')

    if [ -z "$master_ip" ] || [ "$master_ip" == "null" ]; then
        # Fallback: get first master IP from hosts
        master_ip=$(ansible-inventory -i "$INVENTORY_FILE" --list | jq -r '.kube_control_plane.hosts[0]')
    fi

    if [ -z "$master_ip" ] || [ "$master_ip" == "null" ]; then
        error "Could not determine master node IP from inventory"
    fi

    # Get the actual IP address from inventory
    local actual_ip
    actual_ip=$(ansible-inventory -i "$INVENTORY_FILE" --host "$master_ip" | jq -r '.ansible_host // .ip')

    log "Fetching kubeconfig from master node: $actual_ip"

    # Backup existing kubeconfig if it exists
    if [ -f "$KUBECONFIG_FILE" ]; then
        cp "$KUBECONFIG_FILE" "${KUBECONFIG_FILE}.backup.$(date +%Y%m%d-%H%M%S)"
        log "Backed up existing kubeconfig"
    fi

    # Fetch kubeconfig
    scp -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "root@$actual_ip:/etc/kubernetes/admin.conf" "$KUBECONFIG_FILE"

    # Update server address to use external IP
    sed -i.bak "s|https://127.0.0.1:6443|https://$actual_ip:6443|" "$KUBECONFIG_FILE"

    # Test kubeconfig
    if KUBECONFIG="$KUBECONFIG_FILE" kubectl get nodes; then
        log "✓ Kubeconfig fetched and configured successfully"
    else
        error "Failed to access cluster with fetched kubeconfig"
    fi
}

deploy_metallb() {
    step "Deploying MetalLB..."

    log "Installing MetalLB $METALLB_VERSION..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl apply -f \
        "https://raw.githubusercontent.com/metallb/metallb/$METALLB_VERSION/config/manifests/metallb-native.yaml"

    log "Waiting for MetalLB components to be ready..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl wait --namespace metallb-system \
        --for=condition=ready pod --selector=app=metallb --timeout=300s

    log "Applying MetalLB configuration..."
    if [ -f "metallb-config.yaml" ]; then
        KUBECONFIG="$KUBECONFIG_FILE" kubectl apply -f metallb-config.yaml
        log "✓ MetalLB deployed and configured successfully"
    else
        warn "metallb-config.yaml not found. Please create and apply MetalLB configuration manually."
    fi
}

deploy_ingress_nginx() {
    step "Deploying ingress-nginx..."

    log "Installing ingress-nginx $INGRESS_NGINX_VERSION..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl apply -f \
        "https://raw.githubusercontent.com/kubernetes/ingress-nginx/$INGRESS_NGINX_VERSION/deploy/static/provider/cloud/deploy.yaml"

    log "Waiting for ingress-nginx controller to be ready..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl wait --namespace ingress-nginx \
        --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=300s

    # Verify traffic policy is set to Local for client IP preservation
    local traffic_policy
    traffic_policy=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get service -n ingress-nginx ingress-nginx-controller \
                     -o jsonpath='{.spec.externalTrafficPolicy}' 2>/dev/null || echo "")

    if [ "$traffic_policy" = "Local" ]; then
        log "✓ ingress-nginx deployed with externalTrafficPolicy=Local (client IP preservation enabled)"
    else
        warn "ingress-nginx deployed but externalTrafficPolicy is not Local (client IPs may not be preserved)"
    fi
}

fix_metallb_ipvs() {
    step "Applying MetalLB IPVS integration fix..."

    if [ -f "fix-metallb-ipvs.sh" ]; then
        log "Running automated MetalLB IPVS fix..."
        KUBECONFIG="$KUBECONFIG_FILE" ./fix-metallb-ipvs.sh
        log "✓ MetalLB IPVS integration fixed"
    else
        warn "fix-metallb-ipvs.sh not found. Running Ansible playbook fix..."
        if [ -f "fix-metallb-ipvs.yml" ]; then
            ansible-playbook -i "$INVENTORY_FILE" --become --become-user=root fix-metallb-ipvs.yml
            log "✓ MetalLB IPVS integration fixed via Ansible"
        else
            error "Neither fix-metallb-ipvs.sh nor fix-metallb-ipvs.yml found"
        fi
    fi
}

verify_deployment() {
    step "Verifying deployment..."

    log "Checking cluster status..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl get nodes -o wide

    log "Checking MetalLB status..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl get pods -n metallb-system

    log "Checking ingress-nginx status..."
    KUBECONFIG="$KUBECONFIG_FILE" kubectl get services -n ingress-nginx

    # Get LoadBalancer IP
    local lb_ip
    lb_ip=$(KUBECONFIG="$KUBECONFIG_FILE" kubectl get service -n ingress-nginx ingress-nginx-controller \
            -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || echo "")

    if [ -n "$lb_ip" ]; then
        log "✓ LoadBalancer IP assigned: $lb_ip"

        # Test connectivity
        log "Testing LoadBalancer connectivity..."
        if timeout 10 curl -s -o /dev/null -w "%{http_code}" "http://$lb_ip" >/dev/null 2>&1; then
            log "✓ LoadBalancer is accessible externally"
        else
            warn "LoadBalancer IP is assigned but not accessible (this may be expected without applications)"
        fi
    else
        warn "LoadBalancer IP not yet assigned"
    fi

    log "✓ Deployment verification completed"
}

show_summary() {
    step "Deployment Summary"

    cat << EOF

🎉 Kubernetes cluster deployment completed successfully!

📋 Cluster Information:
   - Kubeconfig: $KUBECONFIG_FILE
   - MetalLB: Deployed and configured
   - ingress-nginx: Deployed and ready

🚀 Next Steps:
   1. Merge kubeconfig with your existing ~/.kube/config:
      KUBECONFIG=~/.kube/config:$KUBECONFIG_FILE kubectl config view --flatten > ~/.kube/config.new
      mv ~/.kube/config.new ~/.kube/config

   2. Deploy applications using LoadBalancer services or Ingress resources

   3. Example test application:
      kubectl apply -f examples/

📖 Documentation:
   - QUICKSTART.md: Fast deployment guide
   - TROUBLESHOOTING.md: Common issues and solutions
   - EXAMPLES.md: Sample applications

EOF
}

main() {
    log "Starting complete Kubernetes cluster deployment..."

    check_prerequisites
    test_connectivity
    deploy_cluster
    fetch_kubeconfig
    deploy_metallb
    deploy_ingress_nginx
    fix_metallb_ipvs
    verify_deployment
    show_summary

    log "Complete deployment finished successfully! 🎉"
}

# Show usage if --help is provided
if [ "${1:-}" == "--help" ]; then
    cat << EOF
Complete Kubernetes Cluster Deployment Script

This script automates the entire deployment process including:
- Kubernetes cluster deployment via Kubespray
- MetalLB load balancer installation and configuration
- ingress-nginx controller deployment
- MetalLB IPVS integration fix

Usage:
    $0 [inventory_file]

Arguments:
    inventory_file    Path to Ansible inventory file (default: inventory/k8s-prod-02/hosts.yaml)

Prerequisites:
    - Ansible and kubectl installed
    - SSH access to target nodes
    - Inventory file configured with node details

Examples:
    $0                                           # Use default inventory
    $0 inventory/my-cluster/hosts.yaml          # Use custom inventory

EOF
    exit 0
fi

# Run main function
main "$@"