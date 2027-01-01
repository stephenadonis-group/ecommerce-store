# NovaStore: E-commerce Platform on AWS EKS

[![CI](https://github.com/stephenadonis-group/ecommerce-store/actions/workflows/ci.yaml/badge.svg)](https://github.com/stephenadonis-group/ecommerce-store/actions/workflows/ci.yaml)

**Application**

![React](https://img.shields.io/badge/React-19-61DAFB?logo=react&logoColor=black)
![Vite](https://img.shields.io/badge/Vite-646CFF?logo=vite&logoColor=white)
![Redux](https://img.shields.io/badge/Redux_Toolkit-764ABC?logo=redux&logoColor=white)
![MUI](https://img.shields.io/badge/MUI-007FFF?logo=mui&logoColor=white)
![Java](https://img.shields.io/badge/Java-11-ED8B00?logo=openjdk&logoColor=white)
![Spring Boot](https://img.shields.io/badge/Spring_Boot-2.7-6DB33F?logo=springboot&logoColor=white)
![MySQL](https://img.shields.io/badge/MySQL-8-4479A1?logo=mysql&logoColor=white)
![Nginx](https://img.shields.io/badge/Nginx-009639?logo=nginx&logoColor=white)

**Cloud and delivery**

![AWS](https://img.shields.io/badge/AWS-EKS_·_ALB_·_Route_53-FF9900)
![Terraform](https://img.shields.io/badge/Terraform-844FBA?logo=terraform&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-2496ED?logo=docker&logoColor=white)
![Kubernetes](https://img.shields.io/badge/Kubernetes-326CE5?logo=kubernetes&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?logo=helm&logoColor=white)
![Traefik](https://img.shields.io/badge/Traefik-24A1C1?logo=traefikproxy&logoColor=white)
![GitHub Actions](https://img.shields.io/badge/GitHub_Actions-2088FF?logo=githubactions&logoColor=white)
![Argo CD](https://img.shields.io/badge/Argo_CD-EF7B4D?logo=argo&logoColor=white)

**Security and monitoring**

![Gitleaks](https://img.shields.io/badge/Gitleaks-secrets-CC0000)
![Semgrep](https://img.shields.io/badge/Semgrep-SAST-2ACFA6?logo=semgrep&logoColor=white)
![Trivy](https://img.shields.io/badge/Trivy-scanning-1904DA?logo=trivy&logoColor=white)
![Prometheus](https://img.shields.io/badge/Prometheus-E6522C?logo=prometheus&logoColor=white)
![Grafana](https://img.shields.io/badge/Grafana-F46800?logo=grafana&logoColor=white)

NovaStore is a full-stack online store (React, Spring Boot, MySQL), containerised and deployed to Amazon EKS with Terraform, Helm, GitHub Actions and Argo CD.

Shoppers can browse and search products, keep a cart and wishlist, place orders and write reviews.

## Architecture
```mermaid
flowchart TB
    dev([Developer])
    gh[("GitHub Repo<br/>code · Helm chart · Terraform")]
    subgraph pipe["GitHub Actions - secure CI pipeline"]
        direction TB
        scan["1 · Security scans<br/>Gitleaks (blocks) · Semgrep · njsscan<br/>Retire.js · Trivy repo and IaC"]
        build["2 · Build images"]
        gate{"3 · Trivy gate<br/>fixable CRITICAL?"}
        push["4 · Push the scanned image"]
        tags["5 · Update Helm image tags"]
        stop["Pipeline stops"]
        dojo["DefectDojo<br/>reports (optional)"]
        scan -->|pass| build --> gate
        scan -->|secret found| stop
        gate -->|yes| stop
        gate -->|no| push --> tags
        scan -.->|reports| dojo
        gate -.->|reports| dojo
    end
    hub[("Docker Hub<br/>backend + frontend images")]
    tf["Terraform<br/>VPC · EC2 · EKS · IAM"]

    dev -->|git push| gh
    gh -->|trigger| scan
    push -->|push images| hub
    tags -.->|commit new tags| gh

    user([Browser])
    r53["Route 53<br/>steveops.site"]
    acm["AWS Certificate Manager<br/>TLS certificate"]
    alb["AWS ALB<br/>HTTPS :443 · HTTP redirects"]

    subgraph cluster["Amazon EKS - novastore-cluster (eu-north-1)"]
        direction TB
        argo["Argo CD<br/>syncs the NovaStore chart"]

        subgraph platform["Ingress"]
            traefik["Traefik<br/>NodePort"]
            lbc["AWS Load Balancer Controller"]
        end

        subgraph shop["novastore namespace"]
            fe["React Frontend<br/>nginx"]
            be["Spring Boot API :8080<br/>JWT auth"]
            db[("MySQL")]
        end

        subgraph obs["monitoring namespace"]
            prom["Prometheus + Alertmanager"]
            graf["Grafana"]
        end

        csi["EBS CSI Driver"]

        argo -.->|syncs| shop
        traefik -->|/| fe
        traefik -->|/api| be
        traefik -->|grafana subdomain| graf
        traefik -->|argocd subdomain| argo
        traefik -->|prometheus subdomain + password| prom
        be --> db
        prom -.->|scrape /actuator/prometheus| be
        graf --> prom
    end

    ebs[("Amazon EBS<br/>MySQL volume")]

    user -->|look up domain| r53
    user -->|HTTPS| alb
    r53 -.->|points to| alb
    acm -.->|certificate| alb
    alb --> traefik
    lbc -.->|creates| alb
    argo -.->|watches| gh
    hub -.->|nodes pull images| shop
    tf -.->|creates| cluster
    csi -.->|provisions| ebs
    db --> ebs

    classDef security  fill:#fee2e2,stroke:#b91c1c,color:#1f2937,stroke-width:2px
    classDef blocked   fill:#b91c1c,stroke:#7f1d1d,color:#ffffff,stroke-width:2px
    classDef external  fill:#fef3c7,stroke:#92400e,color:#1f2937,stroke-width:2px
    classDef cisrc     fill:#dbeafe,stroke:#1e40af,color:#1f2937,stroke-width:2px
    classDef gitops    fill:#ede9fe,stroke:#6d28d9,color:#1f2937,stroke-width:2px
    classDef ingress   fill:#ffedd5,stroke:#c2410c,color:#1f2937,stroke-width:2px
    classDef app       fill:#d1fae5,stroke:#065f46,color:#1f2937,stroke-width:2px
    classDef datastore fill:#fce7f3,stroke:#9d174d,color:#1f2937,stroke-width:2px
    classDef obs       fill:#cffafe,stroke:#0e7490,color:#1f2937,stroke-width:2px

    class dev,user external
    class gh,build,push,tags,hub,tf cisrc
    class scan,gate,dojo security
    class stop blocked
    class argo gitops
    class r53,acm,alb,traefik,lbc ingress
    class fe,be app
    class db,ebs datastore
    class prom,graf,csi obs
```

## Tech stack

| Area | Tools |
|---|---|
| Frontend | React 19, Vite, Redux Toolkit, MUI, nginx |
| Backend | Java 11, Spring Boot 2.7.18, Spring Security (JWT), JPA |
| Database | MySQL 8 |
| Infrastructure | Terraform, Amazon EKS, EBS, ALB, Route 53, ACM |
| Delivery | Docker, Helm, GitHub Actions, Argo CD |
| Security | Gitleaks, Semgrep, njsscan, Retire.js, Trivy, DefectDojo (optional) |
| Monitoring | Prometheus, Grafana, Alertmanager |

## Repository layout

```
frontend/                  React app and Dockerfile
backend/                   Spring Boot API and Dockerfile
helm/novastore/            Application Helm chart
terraform/                 AWS infrastructure
deploy/argocd/             Argo CD Application
.github/workflows/ci.yaml  CI pipeline
scripts/                   Report upload script
traefik-values.yaml        Traefik settings
traefik-alb-ingress.yaml   ALB in front of Traefik
monitoring-values.yaml     Prometheus and Grafana settings
docker-compose.yml         Local run with containers
```

## Run locally

```bash
docker build -t novastore-backend ./backend
docker build -t novastore-frontend --build-arg VITE_API_URL=http://localhost:8080 ./frontend
docker compose up -d
```

Open http://localhost:5173. Stop with `docker compose down`. The Compose credentials are for local use only.

## Deploy to AWS

These steps use `novastore-cluster`, `eu-north-1` and `steveops.site`. Replace them, and the Docker Hub user `stephenadonis`, with your own. Run commands from the repository root.

### Step 0: Prerequisites

- AWS CLI v2 (configured), Terraform 1.5+, kubectl, Helm, eksctl, Docker, Git
- An AWS account allowed to create load balancers and IAM roles
- A domain name and a Docker Hub account

```bash
git clone https://github.com/stephenadonis-group/ecommerce-store.git
cd ecommerce-store
export CLUSTER=novastore-cluster REGION=eu-north-1 DOMAIN=steveops.site
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
```

### Step 1: Create the infrastructure

`terraform/lbc-role.tf` expects an existing cluster and existing IAM resources. **For a first build**, rename it to `lbc-role.tf.off` and comment out the `alb_controller_role_arn` output.

```bash
cp terraform/terraform.tfvars.example terraform/terraform.tfvars   # then edit it
terraform -chdir=terraform init
terraform -chdir=terraform apply
aws eks update-kubeconfig --name $CLUSTER --region $REGION
eksctl utils associate-iam-oidc-provider --cluster $CLUSTER --region $REGION --approve
kubectl get nodes
```

Then restore the file and the output, delete the three `import` blocks, and run `terraform apply` again. If the IAM role or policy already exists in your account, keep the `import` blocks.

### Step 2: Storage driver

Skip if Terraform already installs the EBS CSI add-on with a role.

```bash
eksctl create iamserviceaccount --cluster $CLUSTER --region $REGION \
  --namespace kube-system --name ebs-csi-controller-sa \
  --role-name NovaStoreEBSCSIRole --role-only --approve \
  --attach-policy-arn arn:aws:iam::aws:policy/AmazonEBSCSIDriverPolicyV2

aws eks create-addon --cluster-name $CLUSTER --region $REGION \
  --addon-name aws-ebs-csi-driver \
  --service-account-role-arn arn:aws:iam::$ACCOUNT_ID:role/NovaStoreEBSCSIRole
```

### Step 3: AWS Load Balancer Controller

Public subnets need the tag `kubernetes.io/role/elb=1`.

```bash
ROLE_ARN=$(terraform -chdir=terraform output -raw alb_controller_role_arn)
VPC_ID=$(aws eks describe-cluster --name $CLUSTER --region $REGION \
  --query cluster.resourcesVpcConfig.vpcId --output text)

helm repo add eks https://aws.github.io/eks-charts && helm repo update
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller \
  -n kube-system --version 3.6.3 \
  --set clusterName=$CLUSTER --set region=$REGION --set vpcId=$VPC_ID \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set serviceAccount.annotations."eks\.amazonaws\.com/role-arn"=$ROLE_ARN
```

### Step 4: Traefik

```bash
helm repo add traefik https://traefik.github.io/charts && helm repo update
helm upgrade --install traefik traefik/traefik -n traefik --create-namespace \
  -f traefik-values.yaml
```

### Step 5: Docker images and CI secrets

In GitHub, go to **Settings, Secrets and variables, Actions** and add:

| Name | Value |
|---|---|
| `DOCKERHUB_USERNAME` | Your Docker Hub user |
| `DOCKERHUB_TOKEN` | Access token with Read & Write |
| `GITOPS_TOKEN` | Optional, if the default token cannot push |
| `DEFECTDOJO_API_TOKEN` | Optional |

For DefectDojo, also set the variables `DEFECTDOJO_URL` (your own server) and `DEFECTDOJO_ENGAGEMENT_ID`.

Push a change under `backend/`, `frontend/` or `helm/novastore/` and wait for the pipeline to pass.

### Step 6: Deploy the application

Create `helm/novastore/values-secret.yaml`. **Never commit it.** To see which values it needs:

```bash
grep -n "\.Values" helm/novastore/templates/secret.yaml helm/novastore/templates/imagepullsecret.yaml
```

```bash
helm upgrade --install novastore ./helm/novastore -n default \
  -f helm/novastore/values-secret.yaml --set createSecrets=true
kubectl get pods,pvc,ingress -n novastore
```

### Step 7: Domain and HTTPS

1. Create a Route 53 hosted zone and set its four nameservers at your registrar.
2. Request a certificate in ACM (in `eu-north-1`) for `steveops.site` and `*.steveops.site`, using DNS validation. Wait until it is **Issued**.
3. Put the certificate ARN in `traefik-alb-ingress.yaml`. It needs these annotations:

```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP":80},{"HTTPS":443}]'
alb.ingress.kubernetes.io/certificate-arn: <certificate ARN>
alb.ingress.kubernetes.io/ssl-redirect: '443'
alb.ingress.kubernetes.io/success-codes: '200,404'
```

4. Apply it: `kubectl apply -f traefik-alb-ingress.yaml`
5. In Route 53, create two alias `A` records, `steveops.site` and `*.steveops.site`, pointing to the ALB shown by `kubectl get ingress -n traefik`.

### Step 8: Monitoring

```bash
kubectl create namespace monitoring
read -s -p "Monitoring password: " PASS; echo
kubectl create secret generic prom-auth -n monitoring \
  --from-literal=users="admin:$(openssl passwd -apr1 "$PASS")"

kubectl apply -f - << 'YAML'
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: prom-auth
  namespace: monitoring
spec:
  basicAuth:
    secret: prom-auth
YAML

helm repo add prometheus-community https://prometheus-community.github.io/helm-charts && helm repo update
helm upgrade --install monitoring prometheus-community/kube-prometheus-stack \
  -n monitoring -f monitoring-values.yaml --set-string grafana.adminPassword="$PASS"
```

### Step 9: Argo CD

```bash
helm repo add argo https://argoproj.github.io/argo-helm && helm repo update
helm upgrade --install argocd argo/argo-cd -n argocd --create-namespace \
  --set global.domain=argocd.$DOMAIN \
  --set configs.params."server\.insecure"=true \
  --set server.ingress.enabled=true \
  --set server.ingress.ingressClassName=traefik

kubectl get secret argocd-initial-admin-secret -n argocd -o jsonpath='{.data.password}' | base64 -d; echo
```

Log in at https://argocd.steveops.site as `admin` and change the password. If the repository is private, add it under **Settings, Repositories** with a read-only token. Then:

```bash
kubectl apply -f deploy/argocd/novastore.yaml
```

Sync the app and check it is **Healthy**. Then remove Helm's release record, so only Argo CD manages it:

```bash
kubectl delete secret -n default -l owner=helm,name=novastore
```

Do not use `helm uninstall`, which can delete the database volume.

### Step 10: Verify

```bash
curl -I https://$DOMAIN
curl https://$DOMAIN/api/categories
curl -s https://$DOMAIN/actuator/prometheus | head -3   # must NOT show metrics
kubectl get applications -n argocd
```

| Service | Address |
|---|---|
| Store | https://steveops.site |
| Argo CD | https://argocd.steveops.site |
| Grafana | https://grafana.steveops.site |
| Prometheus | https://prometheus.steveops.site |

## CI/CD pipeline

1. Security scans run. A detected secret stops the pipeline.
2. Images are built.
3. Fixable critical vulnerabilities stop the push.
4. The scanned images are pushed to Docker Hub.
5. The image tags in `helm/novastore/values.yaml` are updated.
6. Argo CD deploys the change.

Pull requests are scanned and built, but nothing is pushed.

## Troubleshooting

| Symptom | Check |
|---|---|
| EBS controller in `CrashLoopBackOff` | The add-on has no IAM role |
| `AssumeRoleWithWebIdentity` denied | The role exists and its trust policy matches the cluster OIDC provider |
| `does not support creating load balancers` | Contact AWS Support |
| `404 page not found` | `kubectl get ingress -n novastore`, and `ingress.enabled: true` |
| Docker push `insufficient scopes` | Token needs Read & Write |
| Pods `Pending` | `kubectl describe pod`: node capacity or storage |

## Remove everything

Deleting the database volume destroys its data. Back it up first.

```bash
kubectl delete application novastore -n argocd
kubectl delete namespace novastore monitoring argocd
kubectl delete -f traefik-alb-ingress.yaml      # wait until the ALB is gone
helm uninstall traefik -n traefik
helm uninstall aws-load-balancer-controller -n kube-system
terraform -chdir=terraform destroy
```

Also delete the Route 53 records, certificate and any IAM roles created by hand.

## Known limitations and next steps

- Secrets are created by hand. Move to External Secrets or Sealed Secrets.
- MySQL runs in the cluster without backups. Consider Amazon RDS.
- Metrics and Grafana dashboards are not persisted.
- Upgrade Spring Boot and Java to supported versions.
- Remove the seeded test account before real users sign up.



## Screenshots

### NovaStore application
![NovaStore application](docs/nexora-ui.png)

### Argo CD
![Argo CD dashboard](docs/argocd-nexora-ui.png)
