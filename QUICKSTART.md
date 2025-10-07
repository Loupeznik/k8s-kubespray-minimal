# Quick Start Guide

Get a two-node Kubernetes cluster running in under 30 minutes.

## Prerequisites Checklist

- [ ] 2 Ubuntu 24.04 VMs with static IPs
- [ ] SSH key access to both VMs as root user
- [ ] Python 3.8+ and pip installed locally
- [ ] Ansible 2.12+ installed

## Automated Deployment (Recommended)

### One-Command Deployment
```bash
cd k8s-kubespray-minimal
pip3 install -r requirements.txt
./deploy-complete.sh
```

This script automatically:
- Deploys the Kubernetes cluster
- Installs MetalLB and ingress-nginx
- Applies the IPVS integration fix
- Fetches and configures kubeconfig

## Manual Step-by-Step Setup

### 1. Install Dependencies
```bash
cd k8s-kubespray-minimal
pip3 install -r requirements.txt
```

### 2. Configure Your Environment
Edit `inventory/k8s-prod-02/hosts.yaml`:

```yaml
all:
  hosts:
    your-master-hostname:
      ansible_host: YOUR_MASTER_IP
      ip: YOUR_MASTER_IP
      etcd_member_name: etcd1
      ansible_user: root
      ansible_ssh_private_key_file: ~/.ssh/YOUR_SSH_KEY
    your-worker-hostname:
      ansible_host: YOUR_WORKER_IP
      ip: YOUR_WORKER_IP
      ansible_user: root
      ansible_ssh_private_key_file: ~/.ssh/YOUR_SSH_KEY
```

### 3. Test Connectivity
```bash
ansible -i inventory/k8s-prod-02/hosts.yaml all -m ping
```

### 4. Deploy Cluster
```bash
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
```

### 5. Get Access
```bash
# Fetch kubeconfig
scp -i ~/.ssh/YOUR_SSH_KEY root@YOUR_MASTER_IP:/etc/kubernetes/admin.conf admin.conf

# Update server address
sed -i 's|https://127.0.0.1:6443|https://YOUR_MASTER_IP:6443|' admin.conf

# Test access
KUBECONFIG=admin.conf kubectl get nodes
```

### 6. Deploy Load Balancer
```bash
# Install MetalLB
KUBECONFIG=admin.conf kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml

# Wait for pods
KUBECONFIG=admin.conf kubectl wait --namespace metallb-system --for=condition=ready pod --selector=app=metallb --timeout=120s

# Update MetalLB config with your IP range
vim metallb-config.yaml  # Edit IP range: 10.9.11.100-10.9.11.115

# Apply config
KUBECONFIG=admin.conf kubectl apply -f metallb-config.yaml
```

### 7. Deploy Ingress Controller
```bash
# Install ingress-nginx
KUBECONFIG=admin.conf kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.0/deploy/static/provider/cloud/deploy.yaml

# Wait for controller
KUBECONFIG=admin.conf kubectl wait --namespace ingress-nginx --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=120s

# Check external IP assignment
KUBECONFIG=admin.conf kubectl get services -n ingress-nginx

# Apply MetalLB IPVS fix (IMPORTANT!)
./fix-metallb-ipvs.sh

# Verify client IP preservation is enabled
KUBECONFIG=admin.conf kubectl get service -n ingress-nginx ingress-nginx-controller -o jsonpath='{.spec.externalTrafficPolicy}'
# Should output: Local
```

## ✅ Success!

Your cluster is ready when you see:
- All nodes in `Ready` state
- MetalLB pods running
- Ingress controller with `EXTERNAL-IP` assigned

## Next Steps

- See `DEPLOYMENT_GUIDE.md` for detailed explanations
- See `TROUBLESHOOTING.md` for common issues
- See `EXAMPLES.md` for sample applications