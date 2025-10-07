# Example Applications

Sample applications to test your Kubernetes cluster with MetalLB and ingress-nginx.

## Example 1: Simple Web Application

### Deploy Application
```yaml
# app.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: hello-world
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: hello-world
  template:
    metadata:
      labels:
        app: hello-world
    spec:
      containers:
      - name: hello-world
        image: nginx:1.21
        ports:
        - containerPort: 80
        volumeMounts:
        - name: html
          mountPath: /usr/share/nginx/html
      volumes:
      - name: html
        configMap:
          name: hello-html
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: hello-html
  namespace: default
data:
  index.html: |
    <!DOCTYPE html>
    <html>
    <head>
        <title>Hello Kubernetes</title>
    </head>
    <body>
        <h1>Hello from Kubernetes!</h1>
        <p>Cluster: k8s-prod-02</p>
        <p>Pod: {{ .PodName }}</p>
        <p>Node: {{ .NodeName }}</p>
    </body>
    </html>
---
apiVersion: v1
kind: Service
metadata:
  name: hello-world-service
  namespace: default
spec:
  selector:
    app: hello-world
  ports:
  - port: 80
    targetPort: 80
  type: ClusterIP
```

### Deploy with LoadBalancer Service
```yaml
# loadbalancer-service.yaml
apiVersion: v1
kind: Service
metadata:
  name: hello-world-lb
  namespace: default
spec:
  selector:
    app: hello-world
  ports:
  - port: 80
    targetPort: 80
  type: LoadBalancer
```

### Deploy with Ingress
```yaml
# ingress.yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: hello-world-ingress
  namespace: default
  annotations:
    nginx.ingress.kubernetes.io/rewrite-target: /
spec:
  ingressClassName: nginx
  rules:
  - host: hello.local  # Add to /etc/hosts pointing to MetalLB IP
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: hello-world-service
            port:
              number: 80
```

### Apply Everything
```bash
kubectl apply -f app.yaml
kubectl apply -f loadbalancer-service.yaml
kubectl apply -f ingress.yaml

# Check deployment
kubectl get pods,services,ingress

# Test LoadBalancer access
curl http://METALLB_IP

# Test Ingress access (add hello.local to /etc/hosts first)
echo "METALLB_IP hello.local" >> /etc/hosts
curl http://hello.local
```

## Example 2: Multi-Service Application

### Backend API
```yaml
# backend.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: api-backend
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: api-backend
  template:
    metadata:
      labels:
        app: api-backend
    spec:
      containers:
      - name: api
        image: hashicorp/http-echo:0.2.3
        args:
        - "-text=Hello from API Backend"
        - "-listen=:8080"
        ports:
        - containerPort: 8080
---
apiVersion: v1
kind: Service
metadata:
  name: api-backend-service
  namespace: default
spec:
  selector:
    app: api-backend
  ports:
  - port: 8080
    targetPort: 8080
```

### Frontend
```yaml
# frontend.yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: frontend
  namespace: default
spec:
  replicas: 2
  selector:
    matchLabels:
      app: frontend
  template:
    metadata:
      labels:
        app: frontend
    spec:
      containers:
      - name: frontend
        image: nginx:1.21
        ports:
        - containerPort: 80
        volumeMounts:
        - name: html
          mountPath: /usr/share/nginx/html
      volumes:
      - name: html
        configMap:
          name: frontend-html
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: frontend-html
  namespace: default
data:
  index.html: |
    <!DOCTYPE html>
    <html>
    <head>
        <title>Frontend App</title>
    </head>
    <body>
        <h1>Frontend Application</h1>
        <button onclick="callAPI()">Call API</button>
        <div id="result"></div>
        <script>
        function callAPI() {
            fetch('/api')
                .then(response => response.text())
                .then(data => {
                    document.getElementById('result').innerHTML = '<p>' + data + '</p>';
                });
        }
        </script>
    </body>
    </html>
---
apiVersion: v1
kind: Service
metadata:
  name: frontend-service
  namespace: default
spec:
  selector:
    app: frontend
  ports:
  - port: 80
    targetPort: 80
```

### Ingress with Path-Based Routing
```yaml
# multi-service-ingress.yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: multi-service-ingress
  namespace: default
  annotations:
    nginx.ingress.kubernetes.io/rewrite-target: /$2
spec:
  ingressClassName: nginx
  rules:
  - host: myapp.local
    http:
      paths:
      - path: /()(.*)
        pathType: Prefix
        backend:
          service:
            name: frontend-service
            port:
              number: 80
      - path: /api(/|$)(.*)
        pathType: Prefix
        backend:
          service:
            name: api-backend-service
            port:
              number: 8080
```

### Deploy Multi-Service App
```bash
kubectl apply -f backend.yaml
kubectl apply -f frontend.yaml
kubectl apply -f multi-service-ingress.yaml

# Add to /etc/hosts
echo "METALLB_IP myapp.local" >> /etc/hosts

# Test
curl http://myapp.local        # Frontend
curl http://myapp.local/api    # Backend API
```

## Example 3: Persistent Storage Test

### StatefulSet with Persistent Volume
```yaml
# stateful-app.yaml
apiVersion: v1
kind: Service
metadata:
  name: postgres-service
  namespace: default
spec:
  selector:
    app: postgres
  ports:
  - port: 5432
    targetPort: 5432
  clusterIP: None
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: postgres
  namespace: default
spec:
  serviceName: postgres-service
  replicas: 1
  selector:
    matchLabels:
      app: postgres
  template:
    metadata:
      labels:
        app: postgres
    spec:
      containers:
      - name: postgres
        image: postgres:13
        env:
        - name: POSTGRES_DB
          value: testdb
        - name: POSTGRES_USER
          value: testuser
        - name: POSTGRES_PASSWORD
          value: testpass
        ports:
        - containerPort: 5432
        volumeMounts:
        - name: postgres-storage
          mountPath: /var/lib/postgresql/data
  volumeClaimTemplates:
  - metadata:
      name: postgres-storage
    spec:
      accessModes: ["ReadWriteOnce"]
      resources:
        requests:
          storage: 1Gi
```

### Test Persistent Data
```bash
kubectl apply -f stateful-app.yaml

# Wait for pod to be ready
kubectl wait --for=condition=ready pod postgres-0 --timeout=300s

# Test database connection
kubectl exec -it postgres-0 -- psql -U testuser -d testdb -c "CREATE TABLE test (id INTEGER, name TEXT);"
kubectl exec -it postgres-0 -- psql -U testuser -d testdb -c "INSERT INTO test VALUES (1, 'Hello Kubernetes');"

# Delete and recreate pod to test persistence
kubectl delete pod postgres-0
kubectl wait --for=condition=ready pod postgres-0 --timeout=300s

# Verify data survived
kubectl exec -it postgres-0 -- psql -U testuser -d testdb -c "SELECT * FROM test;"
```

## Example 4: Resource Monitoring

### Deploy Metrics Server (if not enabled)
```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

# Patch for self-signed certificates (development only)
kubectl patch deployment metrics-server -n kube-system --type='json' \
  -p='[{"op": "add", "path": "/spec/template/spec/containers/0/args/-", "value": "--kubelet-insecure-tls"}]'
```

### Test Resource Monitoring
```bash
# Check node resources
kubectl top nodes

# Check pod resources
kubectl top pods --all-namespaces

# Deploy resource-intensive app for testing
kubectl run stress-test --image=progrium/stress -- -c 2 -m 1024M

# Monitor resources
watch kubectl top pods
```

## Example 5: Network Policies

### Test Network Segmentation
```yaml
# network-policy-test.yaml
apiVersion: v1
kind: Namespace
metadata:
  name: secure-app
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web-app
  namespace: secure-app
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web-app
  template:
    metadata:
      labels:
        app: web-app
        role: frontend
    spec:
      containers:
      - name: web
        image: nginx:1.21
        ports:
        - containerPort: 80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: database
  namespace: secure-app
spec:
  replicas: 1
  selector:
    matchLabels:
      app: database
  template:
    metadata:
      labels:
        app: database
        role: backend
    spec:
      containers:
      - name: db
        image: postgres:13
        env:
        - name: POSTGRES_PASSWORD
          value: secret
        ports:
        - containerPort: 5432
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
  namespace: secure-app
spec:
  podSelector: {}
  policyTypes:
  - Ingress
  - Egress
---
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-web-to-db
  namespace: secure-app
spec:
  podSelector:
    matchLabels:
      role: backend
  policyTypes:
  - Ingress
  ingress:
  - from:
    - podSelector:
        matchLabels:
          role: frontend
    ports:
    - protocol: TCP
      port: 5432
```

## Testing Your Cluster

### Comprehensive Test Script
```bash
#!/bin/bash
# test-cluster.sh

echo "=== Kubernetes Cluster Test ==="

echo "1. Testing basic connectivity..."
kubectl get nodes -o wide

echo "2. Testing pod scheduling..."
kubectl run test-pod --image=busybox --rm -it --restart=Never -- echo "Pod scheduling works!"

echo "3. Testing service discovery..."
kubectl run test-dns --image=busybox --rm -it --restart=Never -- nslookup kubernetes.default

echo "4. Testing persistent storage..."
kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: test-pvc
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Mi
EOF

kubectl wait --for=condition=bound pvc/test-pvc --timeout=60s
kubectl delete pvc test-pvc

echo "5. Testing MetalLB load balancer..."
kubectl apply -f loadbalancer-service.yaml
sleep 30
EXTERNAL_IP=$(kubectl get svc hello-world-lb -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
if [ ! -z "$EXTERNAL_IP" ]; then
    echo "✅ MetalLB assigned IP: $EXTERNAL_IP"
    curl -s http://$EXTERNAL_IP > /dev/null && echo "✅ LoadBalancer service accessible"
else
    echo "❌ MetalLB did not assign external IP"
fi

echo "6. Testing ingress controller..."
kubectl get pods -n ingress-nginx
kubectl get svc -n ingress-nginx

echo "=== Test Complete ==="
```

Make the script executable and run:
```bash
chmod +x test-cluster.sh
./test-cluster.sh
```

These examples demonstrate the full capabilities of your Kubernetes cluster and help verify that all components are working correctly.