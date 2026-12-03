# NovaStore Terraform Guide

**Source:** `novastore-terraform.zip` → `terraform/`  
**Purpose:** Provision the AWS foundation for NovaStore (VPC, EKS, optional jump server). Application workloads (frontend, backend, MySQL) are **not** deployed by Terraform — they come from Helm + Argo CD / CI.

---

## Layout

```text
terraform/
├── main.tf                      # Wires vpc + eks + optional jump_server
├── variables.tf                 # Root inputs
├── outputs.tf                   # Cluster, VPC, jump server, kubeconfig cmd
├── versions.tf                  # Providers + S3 backend
├── terraform.tfvars.example     # Safe example values (copy → terraform.tfvars)
└── modules/
    ├── vpc/                     # VPC, public/private subnets, IGW, NAT
    ├── eks/                     # Cluster, node group, OIDC, IRSA, EBS CSI addon
    └── ec2/                     # Optional public jump host + user_data (ec2.sh)
```

---

## What it creates

| Module | Resources |
| --- | --- |
| **vpc** | VPC (`10.0.0.0/16` by default), 2 AZs, public + private subnets, Internet Gateway, single NAT Gateway + EIP, route tables. Subnets tagged for EKS (`kubernetes.io/role/elb`, `kubernetes.io/role/internal-elb`, `kubernetes.io/cluster/<name>=shared`) |
| **eks** | EKS control plane (public + private API), cluster SG, managed node group on **private** subnets (AL2023 AMI), node IAM (Worker + CNI + ECR read), OIDC provider, IRSA roles for **ALB controller** and **EBS CSI**, `aws-ebs-csi-driver` addon |
| **ec2** (optional) | Public EC2 jump server, SSH SG, IAM instance profile, `user_data` installs AWS CLI v2, kubectl, helm, sets up kubeconfig helpers |

**Tags:** `Project=<project_name>`, `ManagedBy=terraform`, `Environment=production`.

---

## Remote state

`versions.tf` configures:

| Setting | Value |
| --- | --- |
| Backend | S3 |
| Bucket | `novastore-terraform-state-1` |
| Key | `eks/terraform.tfstate` |
| Region | `us-east-1` |
| Encrypt | `true` |

The bucket must already exist (create once outside this stack if needed). There is no DynamoDB lock table in this config.

**Providers:** Terraform `>= 1.5.0`, AWS `~> 5.0`, TLS `~> 4.0`.

---

## Variables (root)

| Variable | Default | Description |
| --- | --- | --- |
| `aws_region` | `us-east-1` | Region for all resources |
| `project_name` | `nexora` (example tfvars uses `novastore`) | Name prefix / Project tag |
| `vpc_cidr` | `10.0.0.0/16` | VPC CIDR |
| `cluster_name` | `novastore-cluster` | EKS cluster name |
| `cluster_version` | `1.36` | Kubernetes version string passed to EKS |
| `node_instance_type` | `t3.medium` | Worker instance type |
| `node_desired_size` | `2` | Desired nodes |
| `node_min_size` | `1` | Min nodes |
| `node_max_size` | `4` | Max nodes |
| `create_jump_server` | `true` | Set `false` to skip the EC2 jump host |
| `jump_server_instance_type` | `t2.medium` | Jump instance type |
| `jump_server_allowed_ssh_cidrs` | `["0.0.0.0/0"]` | SSH allow list (**restrict in real prod**) |

Copy and edit:

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit values; do not commit terraform.tfvars if it has sensitive CIDRs
```

Example from `terraform.tfvars.example`:

```hcl
aws_region   = "us-east-1"
project_name = "novastore"
vpc_cidr     = "10.0.0.0/16"

cluster_name       = "novastore-cluster"
cluster_version    = "1.36"
node_instance_type = "t3.medium"
node_desired_size  = 2
node_min_size      = 1
node_max_size      = 4

create_jump_server        = true
jump_server_instance_type = "t2.medium"
# jump_server_allowed_ssh_cidrs = ["YOUR.IP.ADDR.0/32"]
```

---

## Module details

### VPC (`modules/vpc`)

- Uses first **2** available AZs.
- Public CIDRs: `cidrsubnet(vpc_cidr, 8, 0..1)` → e.g. `10.0.0.0/24`, `10.0.1.0/24`.
- Private CIDRs: `cidrsubnet(vpc_cidr, 8, 10..11)` style (offset in module) for private ranges.
- **One NAT** in `public[0]` (cost-saving; private subnets share it).
- Public subnets: `map_public_ip_on_launch = true`, tagged `kubernetes.io/role/elb=1`.
- Private subnets: tagged `kubernetes.io/role/internal-elb=1`.

**Outputs:** `vpc_id`, `vpc_cidr`, `public_subnet_ids`, `private_subnet_ids`, `internet_gateway_id`, `nat_gateway_id`.

### EKS (`modules/eks`)

- Cluster subnets = public + private; nodes only on **private**.
- API: `endpoint_public_access = true`, `endpoint_private_access = true`.
- Cluster SG allows **443** from `0.0.0.0/0` (tighten for production).
- Node group: `AL2023_x86_64_STANDARD`, `max_unavailable = 1`.
- OIDC provider for IRSA.
- **ALB controller role:** trust `system:serviceaccount:kube-system:aws-load-balancer-controller` (policy attached: `ElasticLoadBalancingFullAccess` — broad; refine later if needed).
- **EBS CSI role + addon:** `aws-ebs-csi-driver` with IRSA for PVCs (MySQL, monitoring).

**Outputs:** `cluster_name`, `cluster_endpoint`, CA data (sensitive), SGs, node role, `alb_controller_role_arn`, `ebs_csi_role_arn`, OIDC ARN/URL.

### Jump server (`modules/ec2`)

Enabled when `create_jump_server = true` (`count = 1`).

- Placed in **first public subnet**.
- SSH (22) from `allowed_ssh_cidrs`.
- `user_data` script `ec2.sh`: apt update, AWS CLI v2, kubectl, helm, convenience setup for talking to the cluster.

**Outputs (root):** `jump_server_public_ip`, `jump_server_instance_id`, `jump_server_console_url`.

---

## Apply

```bash
cd terraform

# 1. Ensure S3 state bucket exists
aws s3 ls s3://novastore-terraform-state-1 || \
  aws s3 mb s3://novastore-terraform-state-1 --region us-east-1

# 2. Configure credentials (admin / power user for VPC+EKS+IAM)
aws sts get-caller-identity

# 3. Init / plan / apply
terraform init
terraform fmt -recursive
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

EKS + nodes typically take **15–25 minutes**.

### After apply

```bash
terraform output
terraform output -raw kubeconfig_command
# → aws eks update-kubeconfig --name novastore-cluster --region us-east-1

aws eks update-kubeconfig --name novastore-cluster --region us-east-1
kubectl get nodes -o wide
```

Useful outputs:

| Output | Use |
| --- | --- |
| `kubeconfig_command` | Configure local kubectl |
| `cluster_name` / `cluster_endpoint` | CI, scripts |
| `alb_controller_role_arn` | Annotate AWS Load Balancer Controller ServiceAccount (if you use ALB instead of / in addition to Traefik) |
| `ebs_csi_role_arn` | Already wired via addon; PVCs need a `gp3` StorageClass |
| `jump_server_public_ip` | SSH / Session Manager access to a bastion |

---

## What this stack does **not** do

| Concern | Where it lives |
| --- | --- |
| NovaStore Helm chart (frontend, backend, MySQL) | `helm/novastore` + Argo CD |
| Image build / Docker Hub push | GitHub Actions (`.github/workflows/ci.yaml`) |
| Traefik NLB | Helm install on the cluster |
| cert-manager / HTTPS | Platform docs after cluster is up |
| Grafana / Prometheus | `kube-prometheus-stack` |
| Default StorageClass name | Confirm `kubectl get sc` after EBS CSI is Ready |

---

## Security notes (production)

1. **SSH CIDRs:** replace `0.0.0.0/0` with your IP `/32`.
2. **Cluster API SG:** API ingress is open to the world on 443; prefer restricted CIDRs or private-only access + VPN/jump.
3. **ALB controller policy:** `ElasticLoadBalancingFullAccess` is convenient but wide; swap for the official least-privilege policy JSON when hardening.
4. **Jump server:** disable with `create_jump_server = false` if unused (saves cost and attack surface).
5. **State bucket:** enable versioning + block public access; consider DynamoDB locking for teams.
6. **Kubernetes version:** `1.36` must be a version AWS EKS supports in your region at apply time; adjust `cluster_version` if the plan fails.

---

## Day-2 changes

```bash
# Scale nodes or change instance type in terraform.tfvars
terraform plan
terraform apply
```

App image tags change via CI → `helm/novastore/values.yaml` → Argo CD, **not** Terraform.

---

## Destroy

1. Delete Kubernetes `LoadBalancer` Services (e.g. Traefik) so NLBs are removed.
2. Delete PVCs / apps if you need a clean VPC teardown.
3. Then:

```bash
terraform destroy
```

Stuck ENIs/NLBs often block VPC deletion until those Services are gone.

---

## Quick reference

```bash
cd terraform
terraform init
terraform apply
aws eks update-kubeconfig --name novastore-cluster --region us-east-1
kubectl get nodes

# Jump host (if enabled)
terraform output jump_server_public_ip
```

**Next after a healthy cluster:** Traefik → Argo CD → NovaStore Application → CI GitOps loop (see app docs for Helm, CI, MySQL, observability).
