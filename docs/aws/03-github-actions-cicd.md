# Phase — CI/CD with GitHub Actions (→ Docker Hub + Argo CD)

**Status:** ✅ Written as we do it. Reflects the exact workflow file and the Docker Hub / DefectDojo / GitOps config that make it run.

**Goal:** On every push to `main`, run security scans → build → Trivy-scan → push both service images to Docker Hub, upload scan reports to DefectDojo, then bump the image tags in the Helm `values.yaml` and commit that back. Argo CD does the deploy — this pipeline never runs `helm` or `kubectl` against the cluster.

**Time:** ~10 minutes to configure (Docker Hub token + repo secrets); builds run on push.

**Workflow file:** `.github/workflows/ci.yaml` (security scans + build/scan/push + DefectDojo upload + GitOps bump)

---

## Why it's built this way

| Decision | Why |
| --- | --- |
| GitOps split — CI pushes images + bumps `values.yaml`; Argo CD deploys | One source of truth (git); the pipeline needs no cluster credentials at all |
| Two Docker Hub images (`stephenadonis/novastore-backend`, `stephenadonis/novastore-frontend`) | Matches the monorepo: one Spring Boot API, one React/nginx storefront |
| Matrix build (backend + frontend in parallel) | Both images are rebuilt from the same commit SHA |
| Docker Hub access token | Simplest registry auth; the token only needs push access to those two repos |
| Trivy scan (report-only by default) | Scans every image for HIGH/CRITICAL and prints a table; `exit-code: "0"` so it never blocks (learning setup). Flip to `"1"` to make it a hard gate. Also writes JSON for DefectDojo |
| Repo security scans before image build | Gitleaks, Semgrep (Java + JavaScript), njsscan, and Retire.js run as a separate job. Findings are uploaded, not used as a merge gate (`continue-on-error: true`) |
| DefectDojo import after scans + builds | Central place to review SAST / secrets / dependency / image findings on a CI/CD engagement |
| `[skip ci]` on the bump commit | The GitOps commit must not re-trigger the pipeline (infinite loop). **Note:** GitHub Actions does not honor `[skip ci]` by itself — add an `if:` check on jobs, or keep path filters such that only the values bump does not re-run builds |
| Path filtering (`on.push.paths` / `on.pull_request.paths`) | Pipeline is created only when files under `backend/`, `frontend/`, `helm/novastore/`, `scripts/`, or `.github/workflows/ci.yaml` change |

---

## Pipeline overview

```text
push to main
   │
   ├─ security-scans
   │     Gitleaks JSON
   │     Semgrep (p/java + p/javascript) JSON
   │     njsscan SARIF
   │     Retire.js JSON
   │        → artifact: security-reports
   │
   ├─ build   (matrix: backend + frontend, in parallel)
   │     docker build (Buildx + GHA layer cache)
   │        → Trivy table (HIGH/CRITICAL, report-only: exit-code 0)
   │        → Trivy JSON artifact
   │        → push to Docker Hub (main only):
   │             stephenadonis/novastore-backend:<sha>
   │             stephenadonis/novastore-backend:latest
   │             stephenadonis/novastore-frontend:<sha>
   │             stephenadonis/novastore-frontend:latest
   │
   ├─ upload-defectdojo   (main only, after scans + builds, always)
   │     python scripts/upload-report.py → DefectDojo import-scan API
   │
   └─ update-gitops   (main only, after ALL builds pass)
        yq sets images.backend / images.frontend
           in helm/novastore/values.yaml
           → git commit "ci(gitops): update images to <sha> [skip ci]"
                     │
                     ▼
              Argo CD detects the commit → syncs → cluster
```

PRs build and scan only. They do not push images, upload to DefectDojo, or commit a GitOps bump.

---

## ✅ Prerequisites

| Need | How to check / get |
| --- | --- |
| Docker Hub repos `novastore-backend` and `novastore-frontend` under `stephenadonis` | Docker Hub → Repositories |
| Docker Hub access token with Read & Write (push) | Docker Hub → Account Settings → Personal access tokens |
| Repo on GitHub (`stephenadonis-group/ecommerce-store`) | `git remote -v` |
| DefectDojo CI/CD engagement + API token | Engagement URL id (e.g. `/engagement/40`); profile → API key (raw key only, no `Token ` prefix) |
| `scripts/upload-report.py` in the repo | `ls scripts/upload-report.py` |
| Helm chart at `helm/novastore/` with `images.backend` / `images.frontend` | `grep -A5 '^images:' helm/novastore/values.yaml` |

---

## Step 1 — Create a Docker Hub token

1. Docker Hub → **Account Settings → Personal access tokens → Generate**.
2. Access: **Read & Write**.
3. Copy the token once. Do not put it in the workflow file or in git.

---

## Step 2 — Configure GitHub repo secrets & variables

**Settings → Secrets and variables → Actions**

| Kind | Name | Value |
| --- | --- | --- |
| Secret | `DOCKERHUB_USERNAME` | `stephenadonis` |
| Secret | `DOCKERHUB_TOKEN` | token from Step 1 |
| Secret | `GITOPS_TOKEN` (optional) | classic PAT with `contents:write`, only if branch protection blocks the default `GITHUB_TOKEN` |
| Secret | `DEFECTDOJO_API_TOKEN` | API key **only** — do not prefix with `Token ` |
| Secret or variable | `DEFECTDOJO_ENGAGEMENT_ID` | numeric id from the engagement URL (e.g. `40`) |
| Variable | `DEFECTDOJO_URL` (optional) | default: `https://demo.defectdojo.org/api/v2/import-scan/` |

Also set **Settings → Actions → General → Workflow permissions → Read and write**, or the GitOps job cannot push the values bump.

Image names are fixed in the workflow:

```text
stephenadonis/novastore-backend:<7-char-sha>
stephenadonis/novastore-frontend:<7-char-sha>
```

The tag is `github.sha` truncated to 7 characters (`GITHUB_SHA::7`).

---

## Step 3 — How the security-scans job works

Runs on `ubuntu-latest` for pushes and pull requests. Every scanner uses `continue-on-error: true`, so a finding does not fail the job. Reports are always uploaded as the `security-reports` artifact.

| Step | What it does |
| --- | --- |
| Checkout | Full history (`fetch-depth: 0`) so Gitleaks can see commits |
| Gitleaks | `gitleaks/gitleaks-action@v2` plus CLI JSON report → `gitleaks.json` (secrets in git) |
| Retire.js | `npm ci` in `frontend/`, then `retire` → `retire.json` (JavaScript dependency CVEs) |
| njsscan | Node/JS static scan → `njsscan.sarif` |
| Semgrep | Community rules `p/java` and `p/javascript`. CLI writes `semgrep.json` for DefectDojo |
| Upload artifact | `gitleaks.json`, `semgrep.json`, `njsscan.sarif`, `retire.json` |

Semgrep on Java covers the Spring Boot backend. njsscan and Retire.js cover the React frontend only.

---

## Step 4 — How the build job works

Matrix: `backend` → image `novastore-backend`, `frontend` → image `novastore-frontend`. Each leg runs, in order:

| Step | What it does |
| --- | --- |
| Checkout | Source for that commit |
| Compute tag | `sha=${GITHUB_SHA::7}` |
| Buildx | `docker/setup-buildx-action@v3` |
| Build (load, no push) | Context `./backend` or `./frontend`, Dockerfile in that directory, GHA cache `scope=<service>` so rebuilds are fast |
| Trivy table | `aquasecurity/trivy-action@v0.36.0`, `exit-code: "0"`, `ignore-unfixed: true`, severity HIGH,CRITICAL — scans + prints, never blocks |
| Trivy JSON | Same scan, `format: json`, file `trivy-backend.json` or `trivy-frontend.json`, uploaded as its own artifact for DefectDojo |
| Docker Hub login | Only on `push` to `main` |
| Push | Only on `push` to `main`. Tags `<sha>` and `latest` |

PRs stop after the scan. They never log in or push.

**Image naming:**

```text
stephenadonis/novastore-backend:<sha>
stephenadonis/novastore-backend:latest
stephenadonis/novastore-frontend:<sha>
stephenadonis/novastore-frontend:latest
```

The backend Dockerfile must build the JAR inside the image (multi-stage Maven). A Dockerfile that only `COPY`s a prebuilt `target/*.jar` will fail on a clean GitHub runner.

The frontend image bakes `VITE_API_URL` at **build** time. If that URL is wrong for production, fix the Dockerfile build-arg and rebuild — changing cluster env later does not change an already built React bundle.

---

## Step 5 — How the DefectDojo upload works

Job `upload-defectdojo` runs on `main` after `security-scans` and `build`, with `if: always()`, so a report-only scanner failure still uploads whatever files exist.

`scripts/upload-report.py` maps each file to a DefectDojo scan type:

| File | DefectDojo `scan_type` |
| --- | --- |
| `gitleaks.json` | Gitleaks Scan |
| `semgrep.json` | Semgrep JSON Report |
| `njsscan.sarif` | SARIF |
| `retire.json` | Retire.js Scan |
| `trivy-backend.json` / `trivy-frontend.json` | Trivy Scan |

The script sends `Authorization: Token <DEFECTDOJO_API_TOKEN>` and `engagement=<DEFECTDOJO_ENGAGEMENT_ID>`. A **201** response means the import landed on that engagement.

---

## Step 6 — How the update-gitops job works

Runs once, after **both** image builds succeed, on `main` only:

1. Checks out `main` with `GITOPS_TOKEN` if set, otherwise `GITHUB_TOKEN`.
2. Installs `yq` v4.44.3.
3. Sets `images.backend` and `images.frontend` in `helm/novastore/values.yaml` to `stephenadonis/novastore-*:${SHA}`.
4. If the file changed, commits `ci(gitops): update images to <sha> [skip ci]` and pushes to `main`.

Argo CD renders the chart from that `values.yaml`, so the commit is the deploy trigger. Cluster secrets (`values-secret.yaml`, `regcred`) stay out of git.

### Stop the GitOps commit from looping

`[skip ci]` in the commit message is **not enough** on GitHub Actions by itself. Either:

- Add this to jobs that should not run on the bump:

```yaml
if: ${{ !contains(github.event.head_commit.message, '[skip ci]') }}
```

- Or remove `helm/novastore/**` from `on.push.paths` so the values-only commit does not start a new workflow (the bump job still runs after a real app change).

Without one of those, the values commit matches `helm/novastore/**`, the workflow starts again, and it can push a new SHA in a loop.

---

## Step 7 — Trigger and watch

The workflow is created only when one of these paths changes:

```text
backend/**
frontend/**
helm/novastore/**
scripts/**
.github/workflows/ci.yaml
```

```bash
git add .github/workflows/ci.yaml scripts/upload-report.py
git commit -m "ci: add security scans and DefectDojo upload"
git push origin main
```

Watch the **Actions** tab: `security-scans` and the `build` matrix, then `upload-defectdojo` and `update-gitops`. On success, `main` has a new commit updating `helm/novastore/values.yaml`, and DefectDojo shows imports on the engagement.

Confirm the images on Docker Hub:

```text
stephenadonis/novastore-backend:<sha>
stephenadonis/novastore-frontend:<sha>
```

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| `denied` / `unauthorized` on push | Bad Docker Hub token or username | Reset `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN`. Token needs Read & Write |
| Workflow did not start | Push did not touch a path in `on.push.paths` | Change a file under `backend/`, `frontend/`, `helm/novastore/`, `scripts/`, or the workflow file |
| `update-gitops` push rejected | Branch protection blocks `GITHUB_TOKEN` | Add `GITOPS_TOKEN` (classic PAT, contents write) and allow Actions read/write |
| Pipeline loops forever | Bump commit re-triggers CI | Add the `[skip ci]` `if:` check on jobs. GitHub does not skip on that string by itself |
| DefectDojo `403` `Token string should not contain spaces` | Secret includes the word `Token` or a trailing space | Store the raw API key only |
| DefectDojo wrong engagement / failed import | Bad id or URL | `DEFECTDOJO_ENGAGEMENT_ID` is the number in `/engagement/<id>`. URL must end with `/api/v2/import-scan/` |
| Trivy prints CVEs but the job is green | Report-only (`exit-code: "0"`) | Set `exit-code: "1"` to fail on fixable HIGH/CRITICAL |
| Backend Docker build cannot find the JAR | Dockerfile only copies `target/*.jar` | Use a multi-stage Maven build inside the image |
| Frontend calls `localhost:8080` in the cluster | `VITE_API_URL` was baked in at image build | Rebuild the frontend image with the public API URL |
| Buildx cache misses every run | First run / cache eviction | Normal on first build; subsequent runs reuse `scope=backend` / `scope=frontend` |
| Semgrep `0 findings` | Community rules matched nothing | Expected. Not a proof the app has no bugs. Trivy and Gitleaks still matter |
| Unable to resolve `aquasecurity/trivy-action@0.28.0` | Action tags use a `v` prefix | Use `aquasecurity/trivy-action@v0.36.0` (as in this workflow) |
