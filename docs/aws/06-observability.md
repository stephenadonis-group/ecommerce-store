# Phase — Observability for NovaStore on EKS

**Status:** Written for production EKS (not minikube). Matches the NovaStore backend metrics path, Traefik ingress, and kube-prometheus-stack install pattern used in this project.

**Goal:** Run Prometheus + Grafana + Alertmanager on the cluster, scrape the Spring Boot backend at `/actuator/prometheus`, and expose Grafana (and optionally Prometheus) through the same Traefik NLB used by the store — no NodePort, no `minikube service`.

**Stack:**

| Component | Role |
| --- | --- |
| kube-prometheus-stack | Prometheus Operator, Prometheus, Grafana, Alertmanager, node-exporter, kube-state-metrics |
| Spring Boot Actuator + Micrometer | App metrics on `novastore-backend` |
| ServiceMonitor | Tells Prometheus how to scrape the backend |
| Traefik IngressRoute | Public HTTPS paths for Grafana (and optional Prometheus UI) |

---

## What gets scraped

With Actuator + `micrometer-registry-prometheus` enabled and `/actuator/prometheus` permitted in Spring Security, Prometheus collects:

| Metric family | Meaning |
| --- | --- |
| `http_server_requests_seconds_*` | Request count, latency, status, URI (after traffic hits the API) |
| `jvm_*` | Heap, GC, threads, classes |
| `process_*` / `system_cpu_*` | Process and host CPU |
| `tomcat_*` / `executor_*` | Embedded Tomcat / thread pools |
| `hikaricp_*` (if exposed) | JDBC pool usage |

Node and Kubernetes metrics come from the stack itself (node-exporter, kube-state-metrics, cAdvisor).

---

## Prerequisites

| Need | How to check |
| --- | --- |
| EKS cluster + `kubectl` context | `kubectl get nodes` |
| Traefik installed (`namespace: traefik`) with NLB | `kubectl -n traefik get svc traefik` shows EXTERNAL-IP |
| NovaStore running (`namespace: novastore`) | `kubectl -n novastore get pods` — backend, frontend, mysql Ready |
| Backend exposes metrics | `kubectl -n novastore exec deploy/backend -- wget -qO- http://127.0.0.1:8080/actuator/prometheus \| head` |
| Helm v3 | `helm version` |
| DNS for the store host (e.g. `steveops.site`) pointing at the Traefik NLB | For HTTPS Grafana under the same host or a dedicated subdomain |

---

## Step 1 — Backend: Actuator + Prometheus registry

These belong in the **backend image** (already required for scraping).

### 1a — `pom.xml` dependencies

```xml
<dependency>
    <groupId>org.springframework.boot</groupId>
    <artifactId>spring-boot-starter-actuator</artifactId>
</dependency>
<dependency>
    <groupId>io.micrometer</groupId>
    <artifactId>micrometer-registry-prometheus</artifactId>
</dependency>
```

### 1b — `application.yml` (management)

```yaml
management:
  endpoints:
    web:
      exposure:
        include: health,prometheus,info
  endpoint:
    health:
      show-details: when_authorized
  metrics:
    tags:
      application: novastore-backend
```

### 1c — Spring Security: permit scrape paths

In `SecurityConfig`, **before** `.anyRequest().authenticated()`:

```java
.antMatchers("/actuator/health", "/actuator/prometheus").permitAll()
```

Without this, Prometheus gets **401** and targets stay DOWN.

### 1d — Confirm on a running pod

```bash
kubectl -n novastore exec deploy/backend -- \
  wget -qO- http://127.0.0.1:8080/actuator/prometheus | head -20
```

You should see lines like `jvm_classes_loaded_classes` and `application="novastore-backend"`.

Rebuild and push the backend image via CI so the cluster runs this build.

---

## Step 2 — Install kube-prometheus-stack on EKS

Use a **values file** (not long `--set` chains) so annotation strings stay strings.

### 2a — Add the Helm repo

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
kubectl create namespace monitoring
```

### 2b — `monitoring-values.yaml` (production-oriented)

```yaml
# Release name: kps  →  ServiceMonitor selector often includes release: kps

grafana:
  adminPassword: "CHANGE-ME-STRONG"   # or use existingSecret in real prod
  service:
    type: ClusterIP                   # expose via Traefik, not NodePort / LB
  persistence:
    enabled: true
    size: 10Gi
    storageClassName: gp3             # match your EKS default SC

prometheus:
  prometheusSpec:
    retention: 15d
    serviceMonitorSelectorNilUsesHelmValues: true
    podMonitorSelectorNilUsesHelmValues: true
    resources:
      requests:
        cpu: 200m
        memory: 1Gi
      limits:
        cpu: "1"
        memory: 2Gi
    storageSpec:
      volumeClaimTemplate:
        spec:
          storageClassName: gp3
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 50Gi

alertmanager:
  alertmanagerSpec:
    storage:
      volumeClaimTemplate:
        spec:
          storageClassName: gp3
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 10Gi

# Keep node-exporter / kube-state-metrics enabled (defaults)
```

Install:

```bash
helm upgrade --install kps prometheus-community/kube-prometheus-stack \
  -n monitoring \
  -f monitoring-values.yaml \
  --wait --timeout=10m
```

### 2c — Verify

```bash
kubectl -n monitoring get pods
kubectl -n monitoring get svc
# Expect: kps-grafana, prometheus-operated, alertmanager-operated, operator, node-exporter, kube-state-metrics
```

**Do not** set `grafana.service.type=NodePort` on EKS. That was a minikube shortcut. On EKS, Traefik (or an ALB) is the front door.

---

## Step 3 — ServiceMonitor for NovaStore backend

Prometheus Operator only scrapes targets described by ServiceMonitor (or PodMonitor) objects whose **labels match** the Prometheus `serviceMonitorSelector`.

With release name **`kps`**, the common label is:

```text
release: kps
```

Confirm on your cluster:

```bash
kubectl -n monitoring get prometheus -o yaml | grep -A20 serviceMonitorSelector
```

### 3a — Manifest (`k8s/backend-servicemonitor.yaml` or under Helm)

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: novastore-backend
  namespace: monitoring
  labels:
    release: kps
    app: novastore
spec:
  namespaceSelector:
    matchNames:
      - novastore
  selector:
    matchLabels:
      app: backend
  endpoints:
    - port: http
      path: /actuator/prometheus
      interval: 30s
      scrapeTimeout: 10s
```

The Service in namespace `novastore` must expose a named port **`http`** (or change `port:` above to match whatever `kubectl -n novastore get svc backend -o yaml` shows).

```bash
kubectl apply -f k8s/backend-servicemonitor.yaml
kubectl -n monitoring get servicemonitor
```

### 3b — Confirm the target is UP

Port-forward Prometheus only for a one-time check (or use the Traefik route from Step 4):

```bash
kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090:9090
```

Open [http://localhost:9090/targets](http://localhost:9090/targets) and find the backend job — **State should be UP**.

If DOWN:

| Check | Command / fix |
| --- | --- |
| ServiceMonitor labels | Must include `release: kps` (or whatever selector Prometheus uses) |
| Service labels | `app: backend` must match `selector.matchLabels` |
| Port name | Endpoint `port: http` must exist on the Service |
| Security | `/actuator/prometheus` must be `permitAll` |
| Network | Prometheus pods can reach `backend.novastore.svc:8080` |

---

## Step 4 — Expose Grafana (and optional Prometheus) via Traefik

Reuse the Traefik NLB. Prefer **path prefixes with high priority** so they beat the SPA `PathPrefix(/)`.

### 4a — Grafana IngressRoute

```bash
kubectl apply -f - <<'EOF'
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: grafana
  namespace: monitoring
spec:
  entryPoints:
    - websecure          # use web only if TLS is not ready yet
  routes:
    - match: Host(`steveops.site`) && PathPrefix(`/grafana`)
      kind: Rule
      priority: 100
      services:
        - name: kps-grafana
          port: 80
  tls:
    secretName: novastore-tls-secret   # same cert as the store, or a dedicated one
EOF
```

Grafana must know its public path. Set via Helm values (and upgrade):

```yaml
grafana:
  grafana.ini:
    server:
      root_url: https://steveops.site/grafana
      serve_from_sub_path: true
```

```bash
helm upgrade kps prometheus-community/kube-prometheus-stack \
  -n monitoring -f monitoring-values.yaml --reuse-values \
  --set grafana.grafana.ini.server.root_url=https://steveops.site/grafana \
  --set grafana.grafana.ini.server.serve_from_sub_path=true
```

### 4b — (Optional) Prometheus UI

Only if you accept exposing Prometheus on the public NLB (often restricted in real prod):

```bash
kubectl apply -f - <<'EOF'
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: prometheus
  namespace: monitoring
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`steveops.site`) && PathPrefix(`/prometheus`)
      kind: Rule
      priority: 100
      services:
        - name: kps-kube-prometheus-stack-prometheus
          port: 9090
  tls:
    secretName: novastore-tls-secret
EOF
```

You may need an extra Traefik middleware or Prometheus `externalUrl` for subpath hosting. Many teams keep Prometheus **ClusterIP-only** and use `kubectl port-forward` or VPN for the UI.

### 4c — Login

```bash
# Password if not overridden in values:
kubectl -n monitoring get secret kps-grafana \
  -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

Open: `https://steveops.site/grafana/`  
User: `admin`  
Change the password after first login.

---

## Step 5 — Useful Grafana queries

Datasource: **Prometheus** (pre-provisioned by the chart).

```promql
# Request rate
rate(http_server_requests_seconds_count{application="novastore-backend"}[5m])

# Latency (approximate mean)
rate(http_server_requests_seconds_sum{application="novastore-backend"}[5m])
/
rate(http_server_requests_seconds_count{application="novastore-backend"}[5m])

# JVM heap used
jvm_memory_used_bytes{application="novastore-backend", area="heap"}

# CPU
system_cpu_usage{application="novastore-backend"}
```

Generate traffic first (`curl` categories, place an order) or `http_server_requests_*` stays empty.

Import community dashboards (JVM Micrometer, Spring Boot 2.x) from Grafana.com if you want panels without building them by hand.

---

## Step 6 — Optional: scrape from inside the GitOps chart later

For a fully GitOps setup, commit:

- `k8s/backend-servicemonitor.yaml` (or a Helm template under `helm/novastore/templates/`)
- Grafana IngressRoute YAML under something like `deploy/observability/`

And either:

- manage `kps` with a separate Argo CD Application pointing at a values file in git, or  
- leave monitoring as a one-time Helm install (acceptable while the store chart stays focused on app workloads).

Do **not** put the real Grafana admin password in plain git; use a Secret / External Secrets.

---

## Production checklist (EKS vs minikube)

| Topic | Minikube (lab) | EKS (this doc) |
| --- | --- | --- |
| Grafana access | NodePort 30300 / port-forward | Traefik IngressRoute + TLS |
| Storage | emptyDir / local | PVC + `gp3` (or your SC) |
| Image pulls | Often slow / IPv6 issues | ECR or Docker Hub + `imagePullSecrets` as needed |
| Resources | Tiny limits | Requests/limits + retention sizing |
| Auth to Grafana | Default admin secret | Strong password / SSO later |
| Prometheus UI | Port-forward OK | Prefer private; path expose only if required |
| ServiceMonitor | `release: kps` | Same — label must match Prometheus selector |

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| ServiceMonitor exists but no target | Label selector mismatch | `kubectl get prometheus -n monitoring -o yaml` → match `release:` (or custom) on the ServiceMonitor |
| Target DOWN / 401 | Security blocks actuator | Permit `/actuator/prometheus` in `SecurityConfig` |
| Target DOWN / connection refused | Wrong port or Service | `kubectl -n novastore get svc backend -o yaml` |
| No `http_server_requests_*` | No traffic yet | Hit `/api/categories` then re-query |
| Grafana 404 under `/grafana` | `root_url` / `serve_from_sub_path` missing | Set Grafana ini server keys and re-upgrade Helm |
| `/grafana` shows the React SPA | IngressRoute priority too low | Set `priority: 100` (or higher than the frontend rule) |
| PVC Pending | StorageClass name wrong | Align `storageClassName` with `kubectl get sc` |
| Pods ImagePullBackOff | Registry / network | Fix pulls; do not rely on minikube `image load` on EKS |
| High memory on Prometheus | Retention / cardinality | Lower `retention`, add metric relabel drops, size the PVC |

---

## Quick reference

```bash
# Stack health
kubectl -n monitoring get pods,svc,servicemonitor

# Backend metrics endpoint
kubectl -n novastore exec deploy/backend -- \
  wget -qO- http://127.0.0.1:8080/actuator/prometheus | grep -c http_server_requests

# Grafana password
kubectl -n monitoring get secret kps-grafana \
  -o jsonpath='{.data.admin-password}' | base64 -d; echo

# Temporary Prometheus UI
kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090:9090

# Traefik NLB
kubectl -n traefik get svc traefik
```

---

**Related docs:** Traefik on EKS, HTTPS / cert-manager, Argo CD (NovaStore Application), GitHub Actions CI (image build that includes Actuator).
