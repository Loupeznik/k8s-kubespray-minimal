# Troubleshooting Guide

Common issues and solutions for Kubernetes cluster deployment.

## SSH and Connectivity Issues

### Problem: Permission denied (publickey)
```
TASK [Gathering Facts] *********************************************************
fatal: [k8s-master]: UNREACHABLE! => {"changed": false, "msg": "Failed to connect to the host via ssh: Permission denied (publickey)."}
```

**Solutions:**
1. **Verify SSH key exists and has correct permissions:**
   ```bash
   ls -la ~/.ssh/id_ed25519_k8s_nodes
   chmod 600 ~/.ssh/id_ed25519_k8s_nodes
   ```

2. **Test SSH connection manually:**
   ```bash
   ssh -i ~/.ssh/id_ed25519_k8s_nodes root@YOUR_MASTER_IP
   ```

3. **Check inventory configuration:**
   ```yaml
   ansible_user: root  # Ensure this is 'root', not 'ubuntu'
   ansible_ssh_private_key_file: ~/.ssh/id_ed25519_k8s_nodes  # Correct path
   ```

### Problem: Host key verification failed
```
TASK [Gathering Facts] *********************************************************
fatal: [k8s-master]: UNREACHABLE! => {"changed": false, "msg": "Failed to connect to the host via ssh: Host key verification failed."}
```

**Solution:**
```bash
# Add hosts to known_hosts
ssh-keyscan -H YOUR_MASTER_IP >> ~/.ssh/known_hosts
ssh-keyscan -H YOUR_WORKER_IP >> ~/.ssh/known_hosts
```

## Node Naming Issues

### Problem: Nodes show as "node1", "node2" instead of hostnames
```bash
kubectl get nodes
NAME    STATUS   ROLES           AGE   VERSION
node1   Ready    control-plane   5m    v1.32.8
node2   Ready    <none>          4m    v1.32.8
```

**Solution:**
This indicates the inventory hostnames weren't properly applied. Reset and redeploy:

1. **Reset cluster:**
   ```bash
   ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root reset.yml --extra-vars "reset_confirmation=yes"
   ```

2. **Verify inventory has descriptive hostnames:**
   ```yaml
   all:
     hosts:
       k8s-prod-02-master-01:  # Use descriptive names
         ansible_host: 10.9.11.50
         ip: 10.9.11.50
   ```

3. **Redeploy:**
   ```bash
   ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
   ```

## Deployment Failures

### Problem: Deployment fails with addon errors
```
TASK [kubernetes-apps/ingress_controller/ingress_nginx : NGINX Ingress Controller | Create manifests] ***
fatal: [k8s-master]: FAILED!
```

**Solution:**
Deploy basic cluster first, then add components manually:

1. **Ensure all addons are disabled in `inventory/k8s-prod-02/group_vars/k8s_cluster/addons.yml`:**
   ```yaml
   ingress_nginx_enabled: false
   metallb_enabled: false
   ```

2. **Deploy basic cluster:**
   ```bash
   ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
   ```

3. **Add MetalLB and ingress-nginx manually** (see QUICKSTART.md)

### Problem: Etcd cluster unhealthy
```
TASK [etcd : Check etcd cluster health] ***************************************
fatal: [k8s-master]: FAILED! => {"changed": false, "msg": "Etcd cluster is not healthy"}
```

**Solution:**
1. **Check etcd pods:**
   ```bash
   kubectl get pods -n kube-system -l component=etcd
   ```

2. **Reset and redeploy if etcd is corrupted:**
   ```bash
   ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root reset.yml --extra-vars "reset_confirmation=yes"
   ```

## Network and Load Balancer Issues

### Problem: MetalLB LoadBalancer IPs not accessible externally (IPVS Mode Issue)
```bash
kubectl get services -n ingress-nginx
NAME                       TYPE           CLUSTER-IP     EXTERNAL-IP   PORT(S)
ingress-nginx-controller   LoadBalancer   10.233.30.51   10.9.11.100   80:32442/TCP,443:30638/TCP

curl http://10.9.11.100
# Connection timeout
```

**Root Cause:** When kube-proxy runs in IPVS mode (Kubespray default), MetalLB assigns LoadBalancer IPs to the virtual `kube-ipvs0` interface, but this interface cannot respond to external ARP requests, making the IP unreachable from outside the cluster.

**Automated Solution:**
```bash
# Run the automated fix script
./fix-metallb-ipvs.sh

# Or use the Ansible playbook
ansible-playbook -i inventory/your-env/hosts.yaml --become --become-user=root fix-metallb-ipvs.yml
```

**Manual Solution:**
```bash
# 1. Enable kube-ipvs0 interfaces on all nodes
ssh root@NODE_IP "ip link set kube-ipvs0 up"

# 2. Get LoadBalancer IP
LB_IP=$(kubectl get service -n ingress-nginx ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].ip}')

# 3. Find announcing node (check MetalLB speaker logs)
kubectl logs -n metallb-system -l component=speaker | grep serviceAnnounced

# 4. Add IP to physical interface on announcing node
ssh root@ANNOUNCING_NODE_IP "ip addr add $LB_IP/32 dev ens18"

# 5. Restart MetalLB speakers
kubectl delete pods -n metallb-system -l component=speaker
```

**Prevention:** Always run the fix script after deploying MetalLB, or use the automated deployment script `./deploy-complete.sh`.

### Problem: MetalLB not assigning external IPs
```bash
kubectl get services -n ingress-nginx
NAME                       TYPE           CLUSTER-IP     EXTERNAL-IP   PORT(S)
ingress-nginx-controller   LoadBalancer   10.233.30.51   <pending>     80:32442/TCP,443:30638/TCP
```

**Solutions:**
1. **Check MetalLB pods:**
   ```bash
   kubectl get pods -n metallb-system
   ```

2. **Verify IP pool configuration:**
   ```bash
   kubectl get ipaddresspools -n metallb-system -o yaml
   ```

3. **Check IP range doesn't conflict with existing network:**
   ```bash
   # Ensure range 10.9.11.100-10.9.11.115 is available
   ping 10.9.11.100  # Should timeout/fail
   ```

4. **Recreate IP pool with correct range:**
   ```bash
   kubectl delete ipaddresspool -n metallb-system primary-pool
   kubectl apply -f metallb-config.yaml
   ```

### Problem: Can't access cluster from outside
```bash
kubectl get nodes
Unable to connect to the server: dial tcp 10.9.11.50:6443: connect: connection refused
```

**Solutions:**
1. **Check kubeconfig server address:**
   ```bash
   grep server admin.conf
   # Should show: server: https://10.9.11.50:6443
   # NOT: server: https://127.0.0.1:6443
   ```

2. **Update server address:**
   ```bash
   sed -i 's|https://127.0.0.1:6443|https://10.9.11.50:6443|' admin.conf
   ```

3. **Check API server is running:**
   ```bash
   ssh root@10.9.11.50 "kubectl get nodes"
   ```

## Resource Issues

### Problem: Pods stuck in Pending state
```bash
kubectl get pods --all-namespaces
NAMESPACE     NAME                          READY   STATUS    RESTARTS   AGE
kube-system   coredns-76f75df574-xyz        0/1     Pending   0          5m
```

**Solutions:**
1. **Check node resources:**
   ```bash
   kubectl describe nodes
   # Look for resource pressure
   ```

2. **Check for taints:**
   ```bash
   kubectl get nodes -o json | jq '.items[].spec.taints'
   ```

3. **Ensure worker node is properly joined:**
   ```bash
   kubectl get nodes -o wide
   ```

## Kubeconfig Issues

### Problem: Multiple cluster contexts conflicting
```bash
kubectl config get-contexts
# Shows duplicate or conflicting context names
```

**Solution:**
1. **Backup existing config:**
   ```bash
   cp ~/.kube/config ~/.kube/config.backup
   ```

2. **Create unique cluster name in new config:**
   ```bash
   sed -i 's/cluster\.local/k8s-prod-02-cluster/g' admin.conf
   ```

3. **Merge configs:**
   ```bash
   KUBECONFIG=~/.kube/config:admin.conf kubectl config view --flatten > ~/.kube/config.merged
   mv ~/.kube/config.merged ~/.kube/config
   ```

## Performance Issues

### Problem: Slow deployment or pod startup
**Solutions:**
1. **Check disk space:**
   ```bash
   df -h
   ```

2. **Check memory usage:**
   ```bash
   free -h
   ```

3. **Verify network connectivity between nodes:**
   ```bash
   # From master to worker
   ping WORKER_IP
   ```

## Getting Help

### Useful Debug Commands

```bash
# Check cluster status
kubectl get nodes -o wide
kubectl get pods --all-namespaces

# Check component health
kubectl get componentstatuses

# Check events
kubectl get events --all-namespaces --sort-by='.lastTimestamp'

# Check logs
kubectl logs -n kube-system -l component=kube-apiserver
kubectl logs -n kube-system -l app=calico-node

# Check system resources
kubectl top nodes
kubectl top pods --all-namespaces
```

### Log Locations on Nodes

```bash
# Kubelet logs
journalctl -u kubelet -f

# Container runtime logs
journalctl -u containerd -f

# System logs
journalctl -f
```

### Reset Everything (Nuclear Option)

If all else fails, completely reset the cluster:

```bash
# Reset cluster
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root reset.yml --extra-vars "reset_confirmation=yes"

# Clean any remaining containers/networks
ssh root@MASTER_IP "docker system prune -a -f && systemctl restart containerd"
ssh root@WORKER_IP "docker system prune -a -f && systemctl restart containerd"

# Redeploy
ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
```

Remember: Most issues can be prevented by following the exact steps in QUICKSTART.md and ensuring proper SSH connectivity before starting deployment.