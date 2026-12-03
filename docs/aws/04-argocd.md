# Phase 4 — Deploy NovaStore with Argo CD (EKS)

**Status:** ✅ Written for the NovaStore ecommerce app on EKS. Reflects the exact commands that work with this chart and CI pipeline, not a theoretical guide.

**Goal:** Move the store from a manual `helm install` to a GitOps loop where every push to `main` ends up in the cluster automatically. After this phase:

```text
you edit code  →  git push  →  GitHub Actions (build + push to Docker Hub + bump values.yaml)
                                          ↓
                              Argo CD detects the values.yaml change
                                          ↓
                              Argo CD syncs the chart on the cluster
                                          ↓
                              new pods roll out with the new image tag
```

There is no manual `helm upgrade` or `kubectl apply` for the app in that loop once it is set up.

---

## Prerequisites (from earlier phases)

| What | How to check |
| --- | --- |
| EKS cluster reachable from `kubectl` | `kubectl config current-context` returns the cluster ARN |
| Traefik installed (namespace `traefik`) | `kubectl -n traefik get svc traefik` shows an EXTERNAL-IP (NLB hostname) |
| CI pushes images to Docker Hub & bumps `helm/novastore/values.yaml` | A recent `main` commit by `novastore-ci[bot]` titled `ci(gitops): update images to <sha> [skip ci]` |
| `helm` v3 + `kubectl` locally | `helm version`, `kubectl version --client` |
| Default StorageClass (for MySQL PVC) | `kubectl get sc` shows a default (e.g. `gp3`) |
| Docker Hub image pull secret plan | Chart creates `regcred` / pods use `imagePullSecrets` for private images |

---

## Step 1 — Remove any manual Helm release (if you did one)

If you tested the chart with `helm install novastore …`, delete it first so Argo CD can own that same release (two controllers must not fight over the same objects). If you never ran a manual install, skip to Step 2.

```bash
helm uninstall novastore -n novastore
# if the release was installed into default:
# helm uninstall novastore
```

What survives the uninstall:

| Resource | State |
| --- | --- |
| Deployments, Services, ConfigMaps, Secrets, Ingress | deleted |
| MySQL PVC (`mysql-pvc`) | preserved (if reclaim policy leaves the PV Bound) |
| Namespace `novastore` | often preserved |

```bash
kubectl -n novastore get pvc
# Expect: mysql-pvc Bound (if it was created)
```

Helm uninstall does not always delete PVCs; when Argo CD re-creates the MySQL Deployment it can reattach to the existing PVC so product/order data survives.

There is a short window between uninstall and Argo CD’s first sync where the app is unreachable — expected for a clean transition.

---

## Step 2 — Install Argo CD

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update argo

helm install argocd argo/argo-cd \
  --namespace argocd --create-namespace \
  --set server.service.type=ClusterIP \
  --set 'configs.params.server\.insecure=true' \
  --set 'configs.params.server\.rootpath=/argocd' \
  --wait --timeout=5m
```

What these flags do:

| Flag | Why |
| --- | --- |
| `server.service.type=ClusterIP` | Put Argo CD behind the existing Traefik NLB via an IngressRoute — no second load balancer |
| `configs.params.server\.insecure=true` | Argo serves plain HTTP; Traefik can terminate TLS later. Without this it redirects to `https://` and the route breaks |
| `configs.params.server\.rootpath=/argocd` | Serve the UI under `/argocd`. The IngressRoute matches the same prefix |
| `--wait --timeout=5m` | Block until all pods are Ready |

Expect the Argo CD pods Running:

```bash
kubectl -n argocd get pods
# argocd-application-controller-0, applicationset-controller, dex-server,
# notifications-controller, redis, repo-server, server  (all Running)
```

---

## Step 3 — Expose Argo CD via Traefik (`/argocd` path)

Reuse the same Traefik NLB that fronts the store. Apply an IngressRoute in the `argocd` namespace:

```bash
kubectl apply -f - <<'EOF'
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: argocd
  namespace: argocd
spec:
  entryPoints:
    - web              # plain HTTP for now; add websecure + TLS when HTTPS is ready
  routes:
    - match: PathPrefix(`/argocd`)
      kind: Rule
      priority: 100    # MUST beat the app Host/PathPrefix("/") router once NovaStore
                       # is deployed — else /argocd falls through to the frontend SPA
      services:
        - name: argocd-server
          port: 80
EOF
```

No StripPrefix middleware. Because we set `server.rootpath=/argocd`, Argo CD expects the `/argocd` prefix and rewrites its own links. Stripping it would break the UI.

Verify it is reachable through the NLB:

```bash
NLB=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -sI -o /dev/null -w "/argocd  -> HTTP %{http_code}\n"  "http://${NLB}/argocd"
curl -sI -o /dev/null -w "/argocd/ -> HTTP %{http_code}\n"  "http://${NLB}/argocd/"
# Expect: /argocd -> 307 (redirect to trailing slash),  /argocd/ -> 200 (login)
```

### 3a — Open the UI + get the admin password

```bash
NLB=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
echo "URL:      http://${NLB}/argocd/"
echo "Username: admin"
echo -n "Password: "; kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

Paste the URL (trailing slash matters) → Argo CD login → log in as `admin`.

### 3b — (optional) Access via port-forward instead

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:80
# then open http://localhost:8080/argocd/
```

### 3c — Lock down the bootstrap password (do once)

After first login: top-right (admin) → Update Password, then delete the one-shot secret:

```bash
kubectl -n argocd delete secret argocd-initial-admin-secret
```

---

## Step 4 — Give Argo CD access to the private repo (HTTPS + classic PAT)

`argocd-repo-server` has no Git identity. For a private repo, store credentials in a labeled Secret. Use HTTPS + a GitHub classic PAT (Argo treats it as the HTTP basic-auth password).

A fine-grained PAT often returns HTTP 404 because each repo must be allow-listed at creation. A classic PAT with the `repo` scope sees every repo your account can — use that.

### 4a — Create the PAT

GitHub → **Settings → Developer settings → Personal access tokens (classic) → Generate new token (classic)** → tick **repo** → copy the `ghp_…` value.

### 4b — Create the k8s Secret

```bash
GH_PAT='ghp_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'

kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: novastore-repo
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
stringData:
  type: git
  url: https://github.com/stephenadonis-group/ecommerce-store.git
  username: stephenadonis
  password: ${GH_PAT}
EOF
```

### 4c — Verify

```bash
kubectl -n argocd get secret novastore-repo \
  -o jsonpath='{.metadata.labels}{"\n"}'
# {"argocd.argoproj.io/secret-type":"repository"}
```

---

## Step 5 — Bootstrap GitOps (NovaStore Application)

NovaStore is a single Helm chart (`helm/novastore`): frontend, backend, MySQL, secrets, and optional Ingress. You do not need the full banking-style app-of-apps for the store itself. One Application is enough; add observability apps later if you want.

### 5a — Repo URL

```bash
export REPO_URL="https://github.com/stephenadonis-group/ecommerce-store.git"
export REVISION="main"
```

### 5b — AppProject

```bash
kubectl apply -f - <<EOF
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: novastore
  namespace: argocd
spec:
  description: NovaStore ecommerce
  sourceRepos:
    - "${REPO_URL}"
  destinations:
    - server: https://kubernetes.default.svc
      namespace: novastore
    - server: https://kubernetes.default.svc
      namespace: argocd
  clusterResourceWhitelist:
    - group: "*"
      kind: "*"
EOF
```

### 5c — Application (auto-sync)

Secrets for MySQL and Docker Hub pull must already exist in the cluster (or be created by the chart from values you do **not** commit). The chart path is `helm/novastore`; CI only rewrites `images.backend` and `images.frontend` in `values.yaml`.

```bash
kubectl apply -f - <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: novastore
  namespace: argocd
spec:
  project: novastore
  source:
    repoURL: ${REPO_URL}
    targetRevision: ${REVISION}
    path: helm/novastore
    helm:
      valueFiles:
        - values.yaml
      # Do not put production passwords in git.
      # Prefer ExternalSecrets / sealed-secrets, or create mysql-secret + regcred once in-cluster.
  destination:
    server: https://kubernetes.default.svc
    namespace: novastore
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
EOF
```

`syncPolicy.automated` means Argo starts cloning and reconciling immediately — no manual `argocd app sync`.

### Expected boot timeline (~1–3 min on a healthy node)

```text
0s    Argo discovers the Application, clones the repo
15s   Helm chart rendered; Namespace, Secrets, PVC, Deployments, Services applied
30s   MySQL starts; startup probe may fail until mysqld listens
60s   MySQL Ready; backend connects and may seed products
90s   frontend + backend Running 1/1
```

If MySQL was already initialized on the PVC, it comes up faster. Backend may restart once while waiting for MySQL DNS/readiness — expected.

### Verify

```bash
kubectl -n argocd get app novastore
# NAME        SYNC STATUS   HEALTH STATUS
# novastore   Synced        Healthy

kubectl -n novastore get pods
# backend-…    1/1 Running
# frontend-…   1/1 Running
# mysql-…      1/1 Running

kubectl -n novastore get svc
# backend    ClusterIP
# frontend   NodePort or ClusterIP (per values)
# mysql      ClusterIP
```

### 5d — In-cluster secrets Argo does not invent

Before or right after the first sync, ensure:

| Secret | Purpose |
| --- | --- |
| `mysql-secret` | `mysql-root-password`, `mysql-user`, `mysql-password` (and `jwt-secret` if the chart maps it) |
| `regcred` | Docker Hub pull for private `stephenadonis/novastore-*` images |

If the chart templates create them from values, those values must come from a non-git source (Sealed Secrets, External Secrets, or a one-time `kubectl apply` / `helm` with `-f values-secret.yaml` only on a bootstrap machine — never commit real passwords).

```bash
kubectl -n novastore get secret mysql-secret regcred
```

---

## Step 6 — Verify the GitOps loop end-to-end

```text
 1. edit backend or frontend (e.g. a comment)
 2. git push origin main
 3. .github/workflows/ci.yaml runs
       → security-scans + build matrix
       → Trivy scan → push to Docker Hub
            stephenadonis/novastore-backend:<sha>
            stephenadonis/novastore-frontend:<sha>
       → update-gitops rewrites helm/novastore/values.yaml
       → commits & pushes as novastore-ci[bot]
            ("ci(gitops): update images to <sha> [skip ci]")
 4. Argo CD poller (default ~3 min) sees the commit — or click Refresh in the UI
 5. Argo diffs cluster vs git, sees new image tags → OutOfSync
 6. selfHeal=true → Argo applies the new spec → kubelet rolls the pods
 7. New pods run the just-built images. Done.
```

Smoke test once green:

```bash
NLB=$(kubectl -n traefik get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
# If Traefik routes Host(steveops.site) or path-based routes exist:
curl -sI "http://${NLB}/" -H "Host: steveops.site"
curl -s "http://${NLB}/api/categories" -H "Host: steveops.site" | head
# Or port-forward while DNS/IngressRoute is still being set:
kubectl -n novastore port-forward svc/frontend 8088:80
kubectl -n novastore port-forward svc/backend 8080:8080
```

---

## A note on routing

Serve the store and Argo on the same Traefik NLB:

| Path / host | Backend |
| --- | --- |
| `/argocd` (priority 100) | `argocd-server` |
| Host `steveops.site` + `/api`, `/actuator` | NovaStore `backend:8080` |
| Host `steveops.site` + `/` | NovaStore `frontend:80` |

Use the Traefik IngressRoutes from the NovaStore HTTPS docs (`docs/https-setup.md` / `traefik-on-eks.md`). Keep Argo’s `/argocd` priority higher than the SPA catch-all.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| App ComparisonError: SSH agent requested but SSH_AUTH_SOCK not-specified | `repoURL` is the `git@github.com:…` SSH form but the Secret holds an HTTPS PAT | Use `https://github.com/stephenadonis-group/ecommerce-store.git` in the Secret and the Application |
| GitHub API HTTP 404 with a valid PAT | Fine-grained PAT missing this repo in its allowlist | Add the repo to the token, or use a classic PAT with `repo` scope |
| App Unknown / Unable to connect to repository | Repo Secret missing the `repository` label, or `url` does not byte-match `source.repoURL` | Confirm the label; make `url` and `repoURL` match exactly (including trailing `.git`) |
| ImagePullBackOff after sync | Tag not on Docker Hub / no `imagePullSecrets` | Confirm CI pushed the tag; ensure `regcred` exists and pods reference it |
| Backend CrashLoop / Access denied for MySQL user | Secret/PVC credential mismatch after password change | Align `mysql-secret` with the data dir, or reset PVC only if you accept data loss |
| MySQL `Unable to lock ./ibdata1` | Two MySQL pods on the same RWO PVC | Scale MySQL to 1 replica; delete extra pods |
| Many pods Pending / TLS handshake to kubelet | Node NotReady (minikube/EKS node issue) | Fix node health first; `kubectl get nodes` |
| Argo UI loads but assets 404 / blank | `server.rootpath` not set, or StripPrefix on the route | `helm upgrade argocd … --set 'configs.params.server\.rootpath=/argocd'`; do not add StripPrefix |
| CI `update-gitops` push denied | `GITHUB_TOKEN` lacks contents:write or branch protection blocks bots | Settings → Actions → Workflow permissions = Read and write, or set `GITOPS_TOKEN` PAT |
| Pipeline loops after values bump | `[skip ci]` not enforced by GitHub Actions | Add `if: ${{ !contains(github.event.head_commit.message, '[skip ci]') }}` on build jobs, or drop `helm/novastore/**` from `on.push.paths` |
| Frontend still calls `localhost:8080` | `VITE_API_URL` baked at image build | Rebuild frontend image with public API URL (`https://steveops.site` or similar) |

---

## Quick reference

```bash
# Argo apps
kubectl get applications -n argocd

# NovaStore workload
kubectl get pods,svc,pvc -n novastore

# Force refresh
kubectl -n argocd annotate application novastore \
  argocd.argoproj.io/refresh=hard --overwrite

# Traefik NLB
kubectl -n traefik get svc traefik

# Admin password (if secret still exists)
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

---


