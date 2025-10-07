# Two-Node Kubernetes Cluster Deployment with Kubespray

This guide provides step-by-step instructions for deploying a production-ready two-node Kubernetes cluster on Ubuntu 24.04 virtual machines using Kubespray, including MetalLB load balancer and ingress-nginx controller.

## Prerequisites

### Infrastructure Requirements
- **2 Ubuntu Server 24.04 VMs** with the following specifications:
  - Master node: 2+ CPU cores, 4+ GB RAM, 20+ GB disk
  - Worker node: 2+ CPU cores, 4+ GB RAM, 20+ GB disk
  - Static IP addresses assigned
  - Network connectivity between nodes

### Network Configuration
- **Master Node IP**: 10.9.11.50
- **Worker Node IP**: 10.9.11.51
- **MetalLB IP Range**: 10.9.11.100-10.9.11.115
- **SSH Access**: Root user with SSH key authentication

### Required Tools
- Ansible 2.12+
- Python 3.8+
- Git
- SSH client

## Step 1: Environment Setup

### Clone Kubespray Repository
```bash
git clone https://github.com/kubernetes-sigs/kubespray.git
cd kubespray
git checkout release-2.26
```

### Install Dependencies
```bash
pip3 install -r requirements.txt
```

### SSH Key Configuration
Ensure SSH key access to target nodes:
```bash
# Test SSH connectivity
ssh -i ~/.ssh/id_ed25519_k8s_nodes root@10.9.11.50
ssh -i ~/.ssh/id_ed25519_k8s_nodes root@10.9.11.51
```

## Step 2: Inventory Configuration

### Create Inventory Directory
```bash
mkdir -p inventory/k8s-prod-02
```

### Create Hosts Configuration
Create `inventory/k8s-prod-02/hosts.yaml`:

```yaml
all:
  hosts:
    k8s-prod-02-master-01:
      ansible_host: 10.9.11.50
      ip: 10.9.11.50
      etcd_member_name: etcd1
      ansible_user: root
      ansible_ssh_private_key_file: ~/.ssh/id_ed25519_k8s_nodes
    k8s-prod-02-worker-01:
      ansible_host: 10.9.11.51
      ip: 10.9.11.51
      ansible_user: root
      ansible_ssh_private_key_file: ~/.ssh/id_ed25519_k8s_nodes
  children:
    kube_control_plane:
      hosts:
        k8s-prod-02-master-01:
    etcd:
      hosts:
        k8s-prod-02-master-01:
    kube_node:
      hosts:
        k8s-prod-02-master-01:
        k8s-prod-02-worker-01:
    k8s_cluster:
      children:
        kube_control_plane:
        kube_node:
```

### Configure Addons
Create `inventory/k8s-prod-02/group_vars/k8s_cluster/addons.yml`:

```yaml
---
# Kubernetes dashboard
dashboard_enabled: false

# Helm deployment
helm_enabled: false

# Registry deployment
registry_enabled: false

# Metrics Server deployment
metrics_server_enabled: false

# Local Path Provisioner
local_path_provisioner_enabled: false

# Local volume provisioner deployment
local_volume_provisioner_enabled: false

# Gateway API CRDs
gateway_api_enabled: false

# Nginx ingress controller deployment
ingress_nginx_enabled: false

# ALB ingress controller deployment
ingress_alb_enabled: false

# Cert manager deployment
cert_manager_enabled: false

# MetalLB deployment
metallb_enabled: false

# Argo CD deployment
argocd_enabled: false

# Kube VIP
kube_vip_enabled: false

# Node Feature Discovery
node_feature_discovery_enabled: false
```

## Step 3: Cluster Deployment

### Deploy Basic Cluster
```bash
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
```

**Important Notes:**
- Deploy addons separately to avoid deployment failures
- Basic cluster deployment typically takes 15-20 minutes
- Monitor deployment progress for any SSH or connectivity issues

### Verify Deployment
```bash
# Fetch kubeconfig
scp -i ~/.ssh/id_ed25519_k8s_nodes root@10.9.11.50:/etc/kubernetes/admin.conf admin.conf.new

# Update server address for remote access
sed -i 's|https://127.0.0.1:6443|https://10.9.11.50:6443|' admin.conf.new

# Test cluster access
KUBECONFIG=admin.conf.new kubectl get nodes
```

Expected output:
```
NAME                    STATUS   ROLES           AGE   VERSION
k8s-prod-02-master-01   Ready    control-plane   5m    v1.32.8
k8s-prod-02-worker-01   Ready    <none>          4m    v1.32.8
```

## Step 4: MetalLB Load Balancer Setup

### Install MetalLB
```bash
KUBECONFIG=admin.conf.new kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.14.8/config/manifests/metallb-native.yaml
```

### Wait for MetalLB Pods
```bash
KUBECONFIG=admin.conf.new kubectl wait --namespace metallb-system --for=condition=ready pod --selector=app=metallb --timeout=120s
```

### Configure IP Address Pool
Create `metallb-config.yaml`:

```yaml
---
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: primary-pool
  namespace: metallb-system
spec:
  addresses:
  - 10.9.11.100-10.9.11.115
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: primary-l2-adv
  namespace: metallb-system
spec:
  ipAddressPools:
  - primary-pool
```

Apply configuration:
```bash
KUBECONFIG=admin.conf.new kubectl apply -f metallb-config.yaml
```

## Step 5: Ingress-nginx Controller Setup

### Install Ingress-nginx
```bash
KUBECONFIG=admin.conf.new kubectl apply -f https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-v1.12.0/deploy/static/provider/cloud/deploy.yaml
```

### Wait for Controller
```bash
KUBECONFIG=admin.conf.new kubectl wait --namespace ingress-nginx --for=condition=ready pod --selector=app.kubernetes.io/component=controller --timeout=120s
```

### Verify Load Balancer IP Assignment
```bash
KUBECONFIG=admin.conf.new kubectl get services -n ingress-nginx
```

Expected output:
```
NAME                                 TYPE           CLUSTER-IP      EXTERNAL-IP   PORT(S)
ingress-nginx-controller             LoadBalancer   10.233.30.51    10.9.11.100   80:32442/TCP,443:30638/TCP
```

## Step 6: Kubeconfig Integration

### Create Clean Kubeconfig
If you need to integrate with existing kubeconfig, follow these steps:

1. **Backup existing kubeconfig:**
```bash
cp ~/.kube/config ~/.kube/config.backup
```

2. **Update cluster name in new config to avoid conflicts:**
```bash
# Edit admin.conf.new to use unique cluster name
sed -i 's/cluster\.local/k8s-prod-02-cluster/g' admin.conf.new
sed -i 's/kubernetes-admin@cluster\.local/kubernetes-admin@k8s-prod-02-cluster/g' admin.conf.new
```

3. **Merge configurations:**
```bash
KUBECONFIG=~/.kube/config:admin.conf.new kubectl config view --flatten > ~/.kube/config.merged
mv ~/.kube/config.merged ~/.kube/config
```

4. **Switch to new cluster:**
```bash
kubectl config use-context kubernetes-admin@k8s-prod-02-cluster
kubectl get nodes
```

## Common Issues and Solutions

### Issue 1: Node Naming Problems
**Problem**: Nodes appear with generic names (node1, node2) instead of hostnames.

**Solution**: Ensure proper hostname configuration in inventory:
- Use descriptive hostnames in inventory (k8s-prod-02-master-01)
- Verify `ansible_host` and `ip` are correctly set
- If nodes have wrong names, perform cluster reset and redeploy

### Issue 2: SSH Authentication Failures
**Problem**: Permission denied during Ansible execution.

**Solution**: Verify SSH configuration:
```bash
# Test SSH access
ssh -i ~/.ssh/id_ed25519_k8s_nodes root@10.9.11.50

# Check inventory SSH settings
ansible_user: root
ansible_ssh_private_key_file: ~/.ssh/id_ed25519_k8s_nodes
```

### Issue 3: Deployment Failures with Addons
**Problem**: Cluster deployment fails when addons are enabled.

**Solution**: Deploy basic cluster first, then add components:
1. Set all addons to `false` in `addons.yml`
2. Deploy cluster successfully
3. Install MetalLB and ingress-nginx manually

### Issue 4: Kubeconfig Server Address
**Problem**: Kubeconfig points to localhost instead of cluster IP.

**Solution**: Update server address:
```bash
sed -i 's|https://127.0.0.1:6443|https://10.9.11.50:6443|' admin.conf.new
```

## Cluster Reset (If Needed)

If you need to reset the cluster:

```bash
# Reset cluster
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root reset.yml --extra-vars "reset_confirmation=yes"

# Redeploy
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
```

## Verification Checklist

- [ ] Both nodes are in Ready state
- [ ] Nodes have correct hostnames
- [ ] MetalLB pods are running in metallb-system namespace
- [ ] Ingress-nginx controller has external IP assigned
- [ ] External IP is from configured MetalLB range
- [ ] Can access cluster via kubectl with proper context

## Production Considerations

### Security
- Use dedicated SSH keys for cluster nodes
- Implement proper firewall rules
- Configure RBAC policies
- Enable audit logging

### Backup
- Regular etcd backups
- Persistent volume backups
- Configuration backup (inventory, manifests)

### Monitoring
- Deploy metrics-server for resource monitoring
- Consider Prometheus/Grafana stack
- Implement log aggregation

### High Availability
- For production, consider 3+ control plane nodes
- External etcd cluster
- Load balancer for API server access

## Next Steps

1. **Deploy Applications**: Create ingress resources for your applications
2. **SSL/TLS**: Configure cert-manager for automated certificate management
3. **Storage**: Set up persistent storage solutions (NFS, Ceph, or cloud storage)
4. **Monitoring**: Deploy monitoring stack (Prometheus, Grafana)
5. **Backup**: Implement backup strategies for etcd and applications

## Troubleshooting Commands

```bash
# Check cluster status
kubectl get nodes -o wide
kubectl get pods --all-namespaces

# Check MetalLB
kubectl get pods -n metallb-system
kubectl get ipaddresspools -n metallb-system

# Check ingress-nginx
kubectl get pods -n ingress-nginx
kubectl get services -n ingress-nginx

# Check logs
kubectl logs -n metallb-system deployment/controller
kubectl logs -n ingress-nginx deployment/ingress-nginx-controller
```

This guide provides a complete, tested procedure for deploying a two-node Kubernetes cluster with essential components. Follow the steps sequentially and refer to the troubleshooting section for common issues.