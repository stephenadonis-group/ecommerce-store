# Traefik Ingress Controller on AWS EKS

## Overview

This guide sets up Traefik as the ingress controller for NovaStore on AWS EKS. Traefik creates an AWS NLB (Network Load Balancer) in the public subnet, routing external traffic into the frontend and backend pods running on private nodes.

Internet
    |
    v
AWS NLB (public subnet)  <-- Traefik creates this automatically
    |            |
    | :80        | :443 (HTTPS)
    v            v
Traefik pod (private node, namespace: traefik)
    |              |
    v              v
Frontend        Backend
 pod             pod
(namespace: novastore)

## Prerequisites

- kubectl connected to your EKS cluster
- helm v3 installed locally
- AWS CLI configured
- A domain you control, for example shop.yourdomain.com and api.yourdomain.com

## Step 1: Connect to EKS Cluster

aws eks update-kubeconfig --name novastore-cluster --region us-east-1
kubectl get nodes -o wide

## Step 2: Install Traefik via Helm
```
helm repo add traefik https://traefik.github.io/charts
helm repo update
kubectl create namespace traefik
```
`traefik-values.yaml:`
```
service:
  type: LoadBalancer
  annotations:
    service.beta.kubernetes.io/aws-load-balancer-type: "nlb"
    service.beta.kubernetes.io/aws-load-balancer-scheme: "internet-facing"
    service.beta.kubernetes.io/aws-load-balancer-cross-zone-load-balancing-enabled: "true"

ports:
  web:
    port: 8000
    exposedPort: 80
    redirections:
      entryPoint:
        to: websecure
        scheme: https
  websecure:
    port: 8443
    exposedPort: 443
    tls:
      enabled: true

logs:
  general:
    level: INFO
```
```
helm upgrade --install traefik traefik/traefik \
  --namespace traefik \
  -f traefik-values.yaml
```
`Verify Traefik is running`
```
kubectl get pods -n traefik
kubectl get svc -n traefik
```
## Step 3: DNS
```
NLB=$(kubectl get svc traefik -n traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
```
CNAME shop.yourdomain.com -> that hostname
CNAME api.yourdomain.com  -> that hostname

## Step 4: TLS with cert-manager
```
helm repo add jetstack https://charts.jetstack.io
helm repo update
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace --set crds.enabled=true
```
ClusterIssuer letsencrypt-prod (HTTP-01, ingressClassName: traefik).

Certificates in namespace novastore:
- secret novastore-frontend-tls for shop.yourdomain.com
- secret novastore-backend-tls for api.yourdomain.com

## Step 5: IngressRoutes
```
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: novastore-backend
  namespace: novastore
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`api.yourdomain.com`) && (PathPrefix(`/api`) || Path(`/actuator/health`) || Path(`/actuator/prometheus`))
      kind: Rule
      services:
        - name: backend
          port: 8080
  tls:
    secretName: novastore-backend-tls
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: novastore-frontend
  namespace: novastore
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`shop.yourdomain.com`) && PathPrefix(`/`)
      kind: Rule
      services:
        - name: frontend
          port: 80
  tls:
    secretName: novastore-frontend-tls
```
## Step 6: Access

https://shop.yourdomain.com
https://api.yourdomain.com/api
https://api.yourdomain.com/actuator/health

Rebuild frontend:
docker build --build-arg VITE_API_URL=https://api.yourdomain.com ...

## Helm values if you use Ingress objects instead of IngressRoute

ingress:
  enabled: true
  className: traefik
  tls:
    enabled: true
  annotations:
    cert-manager.io/cluster-issuer: letsencrypt-prod
    traefik.ingress.kubernetes.io/router.entrypoints: websecure

Do not apply both Ingress and IngressRoute for the same hosts.

# HTTPS Setup with cert-manager & Let's Encrypt on EKS

This guide sets up free, auto-renewing SSL/TLS certificates for NovaStore using cert-manager and Let's Encrypt with the Traefik ingress controller.

## Prerequisites

- EKS cluster running with Traefik ingress controller installed
- Domain name pointing to the Traefik NLB (via Route53 / GoDaddy)
- Application accessible over HTTP
- NovaStore running in namespace novastore (frontend port 80, backend port 8080)

## Step 1: Install cert-manager
```
helm repo add jetstack https://charts.jetstack.io
helm repo update
```
```
helm install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --set crds.enabled=true
```
```
kubectl get pods -n cert-manager
```
## Step 2: Create ClusterIssuer

apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: stephenadonis2020@gmail.com
    privateKeySecretRef:
      name: letsencrypt-prod-key
    solvers:
      - http01:
          ingress:
            ingressClassName: traefik

kubectl get clusterissuer
# READY should be True

## Step 3: Create Certificate

apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: novastore-tls
  namespace: novastore
spec:
  secretName: novastore-tls-secret
  issuerRef:
    name: letsencrypt-prod
    kind: ClusterIssuer
  dnsNames:
    - steveops.site

kubectl get certificate -n novastore
# Wait until READY is True

## Step 4: HTTPS IngressRoute

apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: novastore-websecure
  namespace: novastore
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`steveops.site`) && PathPrefix(`/api`)
      kind: Rule
      services:
        - name: backend
          port: 8080
    - match: Host(`steveops.site`) && PathPrefix(`/actuator`)
      kind: Rule
      services:
        - name: backend
          port: 8080
    - match: Host(`steveops.site`)
      kind: Rule
      services:
        - name: frontend
          port: 80
  tls:
    secretName: novastore-tls-secret

## Step 5: HTTP to HTTPS redirect
```
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: redirect-https
  namespace: novastore
spec:
  redirectScheme:
    scheme: https
    permanent: true
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: novastore-web-redirect
  namespace: novastore
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`steveops.site`)
      kind: Rule
      middlewares:
        - name: redirect-https
      services:
        - name: frontend
          port: 80
```
## Verification

curl -I https://steveops.site
curl -I https://steveops.site/api/categories
curl -I https://steveops.site/actuator/health
curl -I http://steveops.site
# 301 Location: https://steveops.site

Rebuild frontend:
docker build --build-arg VITE_API_URL=https://steveops.site ...