# Deploying Boutique on EKS — split repos + AWS RDS (manual Helm)

A step-by-step guide to deploy the **boutique** app on EKS in its restructured
form:

- **Frontend** and **backend** live in **separate GitHub repos** (`boutique-frontend`,
  `boutique-backend`), each building its own image(s) to ECR.
- **Database = AWS RDS** Postgres (external — no in-cluster Postgres).
- **Helm** (the generic `microservice-app` chart + `helm/apps/boutique.yaml`) renders
  all the app manifests.
- **Deploy manually** with `helm upgrade --install` first; **Step 11** then switches to
  ArgoCD GitOps auto-deploy (which replaces the manual deploy).
- **Prometheus/Grafana/Alertmanager** are deployed in **Step 8b** (alongside the app).
  **Fluent Bit is off** for now (added later).

Each step says **what** you are doing and **why**. Steps 3, 4, 6, 7, 8b, 9, 10, 11 need
live AWS credentials and a running cluster.

> **Already done in the repo (context):**
> - `Infrastructure/modules/rds` and `Infrastructure/modules/secrets-manager` exist and are
>   wired into the `prod`/`stage` roots (gated by `enable_rds` / `enable_secrets_manager`).
> - The `monitoring` module + its `grafana_url` output are **enabled in the `stage` root**
>   (still commented out in `prod` — uncomment to match). See Step 8b.
> - `helm/apps/boutique.yaml` is set to `database.mode: external`, monitoring **ON**
>   (`serviceMonitor.enabled: true` + `monitored: true` on the 6 backend services), with
>   `global.imageTag` for the 6 backend services and a per-service `tag` on the frontend.
> - The two app repos were split out of `boutique-microservices/`; the RDS loader lives at
>   `boutique-backend/db/rds-init.sql`.

---

## Prerequisites

| Tool | Check |
| --- | --- |
| AWS CLI | `aws sts get-caller-identity` |
| Terraform | `terraform version` (**≥ 1.10**) |
| kubectl | `kubectl version --client` |
| Helm | `helm version` (v3) |

Set these once and reuse them:

```bash
export ENV=prod                      # or stage
export REGION=us-west-2
export CLUSTER=boutique-$ENV         # boutique-prod / boutique-stage
export ACCOUNT_ID=<your-aws-account-id>
export TF_VAR_rds_master_password='choose-a-strong-db-password'
```

Also harden the env's S3 state bucket once (versioning, SSE, block-public-access).

---

## Step 3 — Provision the infrastructure (incl. RDS + the secret)

**What:** create VPC, EKS, ECR, IAM, ArgoCD, RDS, and the (empty) Secrets Manager secret.
**Why:** everything else runs on this.

1. In `Infrastructure/$ENV/$ENV.tfvars`: set `enable_rds = true`, restrict
   `public_access_cidrs` to your IP/VPN, and confirm `enable_secrets_manager = true`.
   Leave `enable_dns = false` (domainless for now).
2. Apply:

   ```bash
   cd Infrastructure/$ENV
   terraform init
   terraform apply -var-file=$ENV.tfvars        # ~15–20 min
   ```

3. Capture the outputs you'll reuse:

   ```bash
   terraform output rds_endpoint          # RDS host
   terraform output app_secret_arn        # boutique/app-secrets
   terraform output ecr_repository_urls
   ```

---

## Step 4 — Connect kubectl

**What:** point your local tools at the cluster.
**Why:** Terraform used its own credentials; kubectl/helm need a kubeconfig.

```bash
aws eks update-kubeconfig --name $CLUSTER --region $REGION
kubectl get nodes
kubectl get clustersecretstore aws-secretsmanager   # STATUS: Valid
```

---

## Step 5 — Set the two placeholders in `helm/apps/boutique.yaml`

**What:** replace the sample ECR host and RDS host with the real ones.
**Why:** the chart pulls images from `global.registry`; the DB host should document reality.

```yaml
global:
  registry: <ACCOUNT_ID>.dkr.ecr.us-west-2.amazonaws.com   # from Step 3
database:
  host: <rds_endpoint>                                     # from Step 3
```

---

## Step 6 — Load schema + seed into RDS

**What:** create the 4 databases and tables from `boutique-backend/db/rds-init.sql`.
**Why:** RDS has no auto-init hook; every backend query fails until the tables exist.
RDS is private, so run it **from inside the cluster**.

```bash
kubectl create namespace boutique --dry-run=client -o yaml | kubectl apply -f -

kubectl run pg-init -n boutique --rm -i --restart=Never \
  --image=postgres:16-alpine \
  --env="PGPASSWORD=$TF_VAR_rds_master_password" \
  --command -- psql \
  "postgres://<master-user>@<rds_endpoint>:5432/postgres?sslmode=require" \
  -v ON_ERROR_STOP=1 -f - < ../../boutique-backend/db/rds-init.sql
```

`<master-user>` = `rds_master_username` from the tfvars. The script creates the 4
databases (`auth_db`, `products_db`, `orders_db`, `users_db`) with `\gexec` (safe to
re-run) and loads schema + seed. Expect no errors.

> Replace the placeholder bcrypt hashes in the `auth_db.users` seed with real ones
> before expecting the seeded logins to authenticate.

---

## Step 7 — Fill the secret (the 7 keys → RDS)

**What:** put the real DB URLs into `boutique/app-secrets`.
**Why:** External Secrets Operator syncs them into the `boutique-secrets` K8s Secret the
services read. Terraform created the secret empty and **ignores drift**, so this value
is preserved across `terraform apply`.

```bash
PW="$TF_VAR_rds_master_password"; H="<rds_endpoint>"; U="<master-user>"
aws secretsmanager put-secret-value --secret-id boutique/app-secrets --region $REGION \
  --secret-string "{
    \"POSTGRES_DB\": \"postgres\",
    \"POSTGRES_USER\": \"$U\",
    \"POSTGRES_PASSWORD\": \"$PW\",
    \"AUTH_DB_URL\":     \"postgresql://$U:$PW@$H:5432/auth_db?sslmode=require&uselibpqcompat=true\",
    \"PRODUCTS_DB_URL\": \"postgresql://$U:$PW@$H:5432/products_db?sslmode=require&uselibpqcompat=true\",
    \"ORDERS_DB_URL\":   \"postgresql://$U:$PW@$H:5432/orders_db?sslmode=require&uselibpqcompat=true\",
    \"USERS_DB_URL\":    \"postgresql://$U:$PW@$H:5432/users_db?sslmode=require&uselibpqcompat=true\"
  }"
```

`order-service` and `orders` both use `ORDERS_DB_URL` → `orders_db`.

> **Why `&uselibpqcompat=true`?** Newer `pg` / `pg-connection-string` (node-postgres)
> treat a bare `sslmode=require` as `verify-full`, so the service tries to verify the
> RDS server cert against its CA bundle — which lacks the Amazon RDS CA — and dies at
> startup with `self-signed certificate in certificate chain`
> (`SELF_SIGNED_CERT_IN_CHAIN`). `uselibpqcompat=true` restores libpq semantics:
> `require` = encrypt but don't verify the CA. Only `gateway` (no DB) and `frontend`
> (static) survive without it. The stricter alternative is to mount the Amazon RDS CA
> bundle and use `sslmode=verify-full&sslrootcert=/path/to/rds-ca.pem`.

---

## Step 8 — Build & push the 7 images (app-repo CI)

**What:** get the images into ECR.
**Why:** pods can't start until the images exist.

In **each** app repo (`boutique-backend`, `boutique-frontend`) →
**Settings → Secrets and variables → Actions**:

- Secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ACCOUNT_ID`
- Variable: `AWS_REGION = us-west-2`

Push to `main` (or run the workflow). The backend CI builds 6 images via a matrix; the
frontend CI builds 1. Confirm:

```bash
aws ecr list-images --repository-name gateway  --region $REGION
aws ecr list-images --repository-name frontend --region $REGION
```

Then set the tags in `boutique.yaml`: `global.imageTag` = the backend commit SHA,
`frontend.tag` = the frontend commit SHA (manual for now — the auto-bump is a later
item). Leave `latest` only if ECR actually has a `latest` tag.

---

## Step 8b — Deploy the monitoring stack (Prometheus + Grafana + Alertmanager)

**What:** install `kube-prometheus-stack` via the Terraform `monitoring` module.
**Why:** bring observability up **before** the app, so the `ServiceMonitor` the app
renders in Step 9 lands on an existing CRD and Prometheus scrapes the services from the
first rollout. Deploying the app first fails with `no matches for kind "ServiceMonitor"`.

> **One-time enablement (already done for `stage`, 2026-12-11):** uncomment the
> `module "monitoring"` block in `Infrastructure/$ENV/main.tf`, the `grafana_url` output
> in `output.tf`, and the `grafana_admin_password` variable in `variable.tf`. Do the same
> for a new env (e.g. `prod`). `expose_admin_uis = true` + `enable_dns = false` gives a
> domainless, plain-HTTP Grafana on a **public NLB** — fine for stage; set
> `expose_admin_uis = false` for port-forward-only access instead.

Prereqs already in the repo: the **EBS CSI driver** (managed EKS add-on) and the **gp3
StorageClass** (addons module) back the Prometheus (20Gi) / Grafana (10Gi) PVCs.

Apply (this is the **same `terraform apply` as Step 3** once the module is enabled —
run it there and this step is just verification):

```bash
cd Infrastructure/$ENV
export TF_VAR_grafana_admin_password='choose-a-strong-password'
export TF_VAR_rds_master_password='...'          # still required; no default

terraform init                                   # registers the newly-enabled module
terraform plan  -var-file=$ENV.tfvars            # expect ~2 to add, 0 to destroy
terraform apply -var-file=$ENV.tfvars            # Helm install ~3-6 min
```

Verify the stack is healthy:

```bash
terraform output grafana_url
kubectl get pods -n monitoring   # operator, prometheus-0, grafana, alertmanager-0, node-exporter, kube-state-metrics
kubectl get pvc  -n monitoring   # both Bound (gp3)

GRAFANA=$(kubectl get svc kube-prometheus-stack-grafana -n monitoring \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
echo "http://$GRAFANA"           # login: admin / $TF_VAR_grafana_admin_password
```

> If a monitoring pod stays **Pending** with `Insufficient cpu/memory`, bump
> `desired_size` to `2` in `$ENV.tfvars` and re-apply (no cluster-autoscaler here;
> `max_size` is 2). The 6 backend services all expose `/metrics` via `prom-client`, so
> Step 9's `helm upgrade` creates the ServiceMonitor and targets go **UP** with no code
> change. The frontend (static nginx) is not scraped.

---

## Step 9 — Deploy with plain Helm

**What:** install the app.
**Why:** manual-first deploy; ArgoCD comes later.

Run from the **repo root** (not `Infrastructure/stage`), and keep the `./` prefixes
— Helm treats a `path/with/slashes` chart arg as `repo/chart` unless it finds it on
disk, so from the wrong dir you get `Error: repo helm not found`.

```bash
cd "$(git rev-parse --show-toplevel)"   # repo root

helm upgrade --install boutique ./helm/charts/microservice-app \
  -f ./helm/apps/boutique.yaml -n boutique --create-namespace

helm status boutique -n boutique
```

---

## Step 10 — Verify & test

```bash
kubectl get externalsecret -n boutique     # READY: True (ESO pulled from Secrets Manager)
kubectl get secret boutique-secrets -n boutique
kubectl get pods -n boutique                # 7 pods Running/Ready
kubectl get ingress boutique -n boutique    # ADDRESS = an AWS ALB hostname
```

Open it:

```bash
ALB=$(kubectl get ingress boutique -n boutique \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
echo "http://$ALB"      # /  -> frontend,  /api -> gateway
```

Confirm Prometheus is scraping the app (monitoring from Step 8b):

```bash
kubectl get servicemonitor boutique-services -n monitoring
kubectl get svc -n boutique -l monitored=true          # the 6 backend services

# check the targets are UP:
kubectl port-forward svc/kube-prometheus-stack-prometheus -n monitoring 9090:9090
#   → http://localhost:9090/targets  (serviceMonitor/monitoring/boutique-services → UP)
```

---

## Step 11 — GitOps auto-deploy with ArgoCD (replaces manual Step 9)

**What:** install ArgoCD, point it at this (private) config repo, and let it deploy on
every commit.
**Why:** after this, pushing to the **app** repos auto-deploys — `boutique-backend` /
`boutique-frontend` CI pushes the image to ECR and bumps the tag in this repo's
`boutique.yaml`; ArgoCD sees the commit and syncs. Manual `helm upgrade` (Step 9) is
retired: ArgoCD's `selfHeal` would revert it.

**Two tokens (least-privilege):** a GitHub PAT with **Contents: Read** on the config
repo for ArgoCD (`TF_VAR_argocd_repo_password`), and a `CONFIG_REPO_PAT` with
**Contents: Read+Write** on the config repo, set as a secret in **both** app repos.

1. **Apply** — installs ArgoCD + the repo-credential Secret (the `argocd` module is
   enabled in `stage`; uncomment it in `prod` to match):

   ```bash
   cd Infrastructure/$ENV
   export TF_VAR_grafana_admin_password='...'      # still required by monitoring
   export TF_VAR_rds_master_password='...'
   export TF_VAR_argocd_repo_password='<GitHub PAT, read on config repo>'
   terraform init
   terraform plan  -var-file=$ENV.tfvars           # expect: argocd ns + helm release + repo secret to add
   terraform apply -var-file=$ENV.tfvars
   ```

2. **Get the UI + admin password:**

   ```bash
   terraform output argocd_url
   ARGO=$(kubectl get svc argocd-server -n argocd \
     -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
   echo "http://$ARGO"
   kubectl -n argocd get secret argocd-initial-admin-secret \
     -o jsonpath='{.data.password}' | base64 -d; echo        # login: admin / <that>
   ```

   In the UI → **Settings → Repositories** the config repo should show **Successful**
   (confirms the private-repo credential).

3. **Create the Applications** (from the config-repo root):

   ```bash
   cd "$(git rev-parse --show-toplevel)"
   kubectl apply -f helm/appset.yaml -n argocd
   kubectl get applications -n argocd        # "boutique" appears and begins syncing
   ```

   > First sync **adopts** the resources Step 9 created (ServerSideApply) — do NOT
   > `helm uninstall` (that deletes the live pods/ALB); just stop using Helm directly.

4. **Set CI secrets + push the workflows:** add `CONFIG_REPO_PAT` to both app repos'
   GitHub secrets, then commit/push the updated `.github/workflows/ci.yml` in each.

5. **Test the loop:** push a trivial change to `boutique-backend` → CI builds the 6
   images → `update-manifests` commits `global.imageTag=<sha>` to this repo → ArgoCD
   syncs (git generator polls ~every 3 min) → pods roll.

---

## Later (deferred — flip on when ready)

| Item | How |
| --- | --- |
| **Auto image-tag bump** | **Done** — each app repo's CI has an `update-manifests` job: backend bumps `global.imageTag`, frontend bumps the `frontend` service `tag`, in this config repo's `boutique.yaml`. Needs a `CONFIG_REPO_PAT` secret (write) in each app repo. |
| **ArgoCD GitOps** | **Done (stage)** — `argocd` module enabled; private-repo credential via `TF_VAR_argocd_repo_password`. After apply: `kubectl apply -f helm/appset.yaml -n argocd`. It reads `helm/apps/*.yaml` and syncs with auto-prune + self-heal — **replaces** the manual Step 9 `helm upgrade`. (`prod`: uncomment the module + `argocd_url` output to match.) |
| **Monitoring** | **Done — now Step 8b** (enabled in `stage`; `boutique.yaml` already has `serviceMonitor.enabled: true`, `networkPolicy.allowMonitoring: true`, `monitored: true` on the 6 services). For `prod`: uncomment the module + `grafana_url` output + `grafana_admin_password` variable to match `stage`. |
| **Fluent Bit → CloudWatch** | **Wired, off by default** — `aws-for-fluent-bit` in the `addons` module (uses the `fluent_bit_irsa` role), gated by `enable_fluent_bit` (currently `false` in both tfvars). Set `true` + apply to ship container logs to `/aws/eks/<cluster>/application`. Metrics come from monitoring (Step 8b); this is logs. |
| **Domain + HTTPS** | `enable_dns = true` + `domain` + `hosted_zone_name`, apply; in `boutique.yaml` set `ingress.host` and swap `listen-ports` to include HTTPS + `ssl-redirect`. |

---

## Teardown

```bash
# 1. remove the app first so the ALB (created by the Ingress) is deleted
helm uninstall boutique -n boutique
kubectl delete namespace boutique

# 2. destroy the infra
cd Infrastructure/$ENV
terraform destroy -var-file=$ENV.tfvars
```

> Terraform won't delete load balancers Kubernetes created — delete the app/Ingress
> first. For RDS, note the `rds_deletion_protection` / `rds_skip_final_snapshot` settings
> in the tfvars.

---

## Gating flags recap

| Flag | State for this guide |
| --- | --- |
| `enable_rds` | **true** (Step 3) |
| `enable_secrets_manager` | **true** (already) |
| `enable_dns` | false (domainless) |
| `monitoring` module | **enabled** (`stage`; Step 8b) — still off in `prod` |



---

## Updating the app secret in Secrets Manager (after the first deploy)

The services read the DB URLs as **env vars** (injected at container start) that ESO
syncs from AWS SM. So after you edit `boutique/app-secrets`, two gaps must be closed —
ESO only re-reads SM on its refresh interval (1h), and env vars don't change until pods
restart. Correct sequence:

```bash
# 1. nudge ESO to pull the new value now (don't wait for the 1h refresh)
kubectl annotate externalsecret boutique-external-secret -n boutique force-sync="$(date +%s)" --overwrite

# 2. confirm the K8s Secret actually updated BEFORE restarting
kubectl get secret boutique-secrets -n boutique -o jsonpath='{.data.AUTH_DB_URL}' | base64 -d; echo

# 3. only then restart the pods so they pick up the new env
kubectl rollout restart deploy -n boutique
```

> Restarting before step 1/2 just re-reads the *same stale* Secret — the common
> mistake. You never restart ESO itself, only the app Deployments.