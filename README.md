# Minimal Kubespray Deployment Package

This is a minimal, production-ready Kubespray package containing only the essential files needed to deploy a two-node Kubernetes cluster with MetalLB and ingress-nginx.

The deployment is based on the original [Kubespray](https://github.com/kubernetes-sigs/kubespray) repository, but stripped down to reduce size and complexity. This package is ideal for users who want a quick and easy way to set up a Kubernetes cluster without the overhead of the full Kubespray repository.

## What's Included

### Core Kubespray Files
- `roles/` - Essential Ansible roles for Kubernetes deployment
- `playbooks/` - Core deployment playbooks
- `cluster.yml` - Main cluster deployment playbook
- `reset.yml` - Cluster reset playbook
- `requirements.txt` - Python dependencies
- `ansible.cfg` - Ansible configuration

### Our Configuration
- `inventory/k8s-prod-02/` - Complete inventory configuration
  - `hosts.yaml` - Node definitions and SSH configuration
  - `group_vars/k8s_cluster/addons.yml` - Addon configuration
- `metallb-config.yaml` - MetalLB IP pool configuration
- `DEPLOYMENT_GUIDE.md` - Complete deployment documentation

## Quick Start

### Automated Deployment (Recommended)
```bash
pip3 install -r requirements.txt
./deploy-complete.sh
```

### Manual Deployment
1. **Install dependencies:**
   ```bash
   pip3 install -r requirements.txt
   ```

2. **Update inventory:**
   Edit `inventory/k8s-prod-02/hosts.yaml` with your node IPs and SSH configuration.

3. **Deploy cluster:**
   ```bash
   ansible-playbook -i inventory/k8s-prod-02/hosts.yaml --become --become-user=root cluster.yml
   ```

4. **Follow the deployment guide:**
   See `QUICKSTART.md` for complete instructions including MetalLB and ingress-nginx setup.

## Advantages of This Minimal Package

- **Small size**: ~50MB vs 524MB for full Kubespray
- **Clean**: Only essential files, no Git history or unused components
- **Portable**: Easy to version control and distribute
- **Battle-tested**: Configurations proven to work in production

## Creating New Environments

1. Copy `inventory/k8s-prod-02/` to `inventory/your-env-name/`
2. Update `hosts.yaml` with your environment's node configuration
3. Modify `addons.yml` if needed
4. Deploy using the same commands

## Version Information

- **Kubespray Version**: 2.26.x
- **Kubernetes Version**: 1.32.8
- **Based on**: Ubuntu 24.04 LTS
- **Tested with**: MetalLB v0.14.8, ingress-nginx v1.12.0

For detailed deployment instructions, see `DEPLOYMENT_GUIDE.md`.
