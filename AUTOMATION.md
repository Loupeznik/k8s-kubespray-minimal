# Automation Scripts

This directory contains scripts to automate the Kubernetes cluster deployment and resolve the MetalLB IPVS integration issue.

## Scripts Overview

### 1. `deploy-complete.sh` - Complete Automation
**One-command deployment of the entire cluster with all components.**

```bash
./deploy-complete.sh [inventory_file]
```

**What it does:**
- Deploys Kubernetes cluster via Kubespray
- Installs MetalLB load balancer
- Deploys ingress-nginx controller
- Applies MetalLB IPVS integration fix
- Fetches and configures kubeconfig
- Verifies everything is working

**Usage:**
```bash
pip3 install -r requirements.txt
./deploy-complete.sh                           # Use default inventory
./deploy-complete.sh inventory/my-env/hosts.yaml  # Use custom inventory
```

### 2. `fix-metallb-ipvs.sh` - MetalLB Fix Only
**Standalone script to fix MetalLB LoadBalancer connectivity issues.**

```bash
./fix-metallb-ipvs.sh [options]
```

**What it does:**
- Enables kube-ipvs0 interfaces on all nodes
- Adds LoadBalancer IPs to physical network interfaces
- Restarts MetalLB speakers
- Tests connectivity

**Options:**
- `--help` - Show help
- `--install-service` - Install systemd service for automatic fix on boot

**Usage:**
```bash
KUBECONFIG=admin.conf ./fix-metallb-ipvs.sh
```

### 3. `fix-metallb-ipvs.yml` - Ansible Playbook
**Ansible playbook version of the MetalLB fix for integration with existing automation.**

```bash
ansible-playbook -i inventory/your-env/hosts.yaml --become --become-user=root fix-metallb-ipvs.yml
```

## The MetalLB IPVS Issue

### Problem
When kube-proxy runs in IPVS mode (Kubespray default), MetalLB assigns LoadBalancer IPs to the virtual `kube-ipvs0` interface. This interface cannot respond to external ARP requests, making LoadBalancer services unreachable from outside the cluster.

### Symptoms
- LoadBalancer services show external IP assigned
- Services work from inside the cluster
- External connections to LoadBalancer IP timeout
- `ping` to LoadBalancer IP fails with "Destination Port Unreachable"

### Root Cause
```bash
# LoadBalancer IP is assigned to virtual interface
ip addr show kube-ipvs0
# Shows: inet 10.9.11.100/32 scope global kube-ipvs0

# But interface is down or cannot handle external ARP
ping 10.9.11.100
# Result: Destination Port Unreachable
```

### Solution
The automation scripts fix this by:

1. **Enabling the virtual interface:**
   ```bash
   ip link set kube-ipvs0 up
   ```

2. **Adding LoadBalancer IP to physical interface:**
   ```bash
   ip addr add 10.9.11.100/32 dev ens18
   ```

3. **Restarting MetalLB speakers:**
   ```bash
   kubectl delete pods -n metallb-system -l component=speaker
   ```

## Automation Benefits

### For New Deployments
- **Zero manual intervention** - Complete cluster setup in one command
- **Consistent results** - Same configuration every time
- **Error prevention** - Automated fix prevents the IPVS issue

### For Existing Clusters
- **Retroactive fix** - Apply fix to already deployed clusters
- **Systematic solution** - Handles multiple LoadBalancer services
- **Service installation** - Optional systemd service for persistent fix

## Integration with CI/CD

### GitLab CI Example
```yaml
deploy-cluster:
  script:
    - pip3 install -r requirements.txt
    - ./deploy-complete.sh inventory/production/hosts.yaml
  only:
    - main
```

### Manual Integration
```bash
# Traditional deployment
ansible-playbook -i inventory/hosts.yaml cluster.yml

# Add MetalLB and ingress-nginx
kubectl apply -f metallb-manifests.yaml
kubectl apply -f ingress-nginx-manifests.yaml

# Apply fix
./fix-metallb-ipvs.sh
```

## Future Improvements

1. **Kubespray Integration**: Submit upstream patch to Kubespray to handle this automatically
2. **CNI Detection**: Auto-detect when IPVS mode is used and apply fix conditionally
3. **Health Monitoring**: Add monitoring to detect when fix needs to be reapplied
4. **Multi-Cloud Support**: Extend automation for different cloud providers

## Troubleshooting the Automation

### Script Fails with Permission Denied
```bash
chmod +x deploy-complete.sh fix-metallb-ipvs.sh
```

### SSH Connection Issues
```bash
# Test SSH connectivity first
ansible -i inventory/hosts.yaml all -m ping
```

### Kubeconfig Issues
```bash
# Verify kubeconfig works
KUBECONFIG=admin.conf kubectl get nodes
```

### MetalLB Not Ready
```bash
# Check MetalLB status
kubectl get pods -n metallb-system
kubectl logs -n metallb-system -l component=speaker
```

For more detailed troubleshooting, see `TROUBLESHOOTING.md`.