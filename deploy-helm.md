# Deploying DevBoard on AWS EKS with Helm + RDS

A step-by-step guide to deploy a **two-container app** (React frontend + Go backend,
each with its own Dockerfile) onto Amazon EKS using the **generic Helm chart** in
`helm/charts/microservice-app`, with **AWS RDS Postgres** as the database.

Follow the steps in order. Each section says **what** you are doing and **why**.

> **How this differs from `deploy.md`:** that guide deploys the *boutique* app via the
> hand-written Kustomize manifests in `gitops/`, with Postgres running **inside** the
> cluster. This guide deploys *devboard* via the **reusable Helm chart** — you write
> **one values file** (`helm/apps/devboard.yaml`) and never touch a Kubernetes template —
> with the database living **outside** the cluster in **RDS**.
>
> Run one path or the other for a given app, never both.

> **Mode:** this guide is written for **domainless** deployment (`enable_dns = false`,
> the shipped default) — the app is reached over plain HTTP on the ALB's own AWS
> hostname. Section 12 covers the switch to a real domain + HTTPS.

---

## Table of Contents

1. [Prerequisites](#1-prerequisites)
2. [How the Pieces Fit — Flow Diagrams](#2-how-the-pieces-fit--flow-diagrams)
3. [Provision the Infrastructure (Terraform)](#3-provision-the-infrastructure-terraform)
4. [Connect to the Cluster](#4-connect-to-the-cluster)
5. [Create the RDS Postgres Database](#5-create-the-rds-postgres-database)
6. [Load the Schema + Seed Data into RDS](#6-load-the-schema--seed-data-into-rds)
7. [Store the Credentials in AWS Secrets Manager](#7-store-the-credentials-in-aws-secrets-manager)
8. [Build & Push the Two Images (CI → ECR)](#8-build--push-the-two-images-ci--ecr)
9. [Read the Values File — the One File You Own](#9-read-the-values-file--the-one-file-you-own)
10. [Deploy the App](#10-deploy-the-app)
11. [Verify & Test](#11-verify--test)
12. [Day-2 Operations](#12-day-2-operations)
13. [Troubleshooting](#13-troubleshooting)
14. [Teardown](#14-teardown)
15. [Appendix — Onboarding *Your Own* App](#15-appendix--onboarding-your-own-app)

---

## 1. Prerequisites

Install and configure these before you start:

| Tool       | Check it works                |
| ---------- | ----------------------------- |
| AWS CLI    | `aws sts get-caller-identity` |
| Terraform  | `terraform version` (**≥ 1.10** — required for S3-native state locking) |
| kubectl    | `kubectl version --client`    |
| Helm       | `helm version` (**v3**)       |
| Git        | `git --version`               |

You also need:

- An AWS account with permission to create VPC, EKS, ECR, RDS, KMS, Secrets Manager,
  and IAM resources.
- A GitHub account (to host this repo and run the CI pipeline).
- The AWS region this repo's tfvars use: **`us-west-2`** (both `stage.tfvars` and
  `prod.tfvars`). Change it everywhere if you use another.
- A Grafana admin password exported before you apply:
  `export TF_VAR_grafana_admin_password='choose-a-strong-password'`.
- A **one-time hardening of the state bucket** for the env you deploy
  (`terraform-statefile-amazatic` for stage, `tf-devops-ai-statefile` for prod):
  enable versioning, default SSE, and block-public-access.

### What the app looks like

```
devboard-app-with-docker-ai/
├── backend/            Dockerfile → Go/Gin API, listens on :8080
├── frontend/           Dockerfile → React SPA, served by `vite preview` on :4173
└── init/postgres/      01_schema.sql, 02_seed.sql   ← loaded into RDS by hand (step 6)
```

Three facts about this app drive the whole values file — read them once and the rest
of the guide makes sense:

1. **Only the frontend is public.** The frontend image bakes a `vite preview` proxy
   (`frontend/vite.preview.config.js`) that forwards `/api/*` to `http://backend:8080`,
   stripping the `/api` prefix. So there is **no `/api` rule on the ALB** and the backend
   stays `ClusterIP`.
2. **The backend Service MUST be named `backend` and listen on `8080`** — that hostname
   and port are compiled into the frontend image. Rename the Service and the UI breaks.
3. **The backend has no `/api` prefix on its routes** — it serves `/health`, `/projects`,
   `/tasks`, `/search`. The proxy's `rewrite` is what makes `/api/tasks` land on `/tasks`.

---

## 2. How the Pieces Fit — Flow Diagrams

### 2.1 Build & deploy pipeline (who does what)

```mermaid
flowchart TD
    subgraph DEV["You"]
        A["Edit code<br/>devboard-app-with-docker-ai/"]
        B["Edit values<br/>helm/apps/devboard.yaml"]
    end

    C["git push → GitHub"]

    subgraph CI["GitHub Actions · devboard-ci.yml"]
        D["docker build ×2<br/>backend + frontend"]
        E["docker push → ECR<br/>tag = git SHA"]
        F["sed: bump global.imageTag<br/>commit + push back"]
    end

    subgraph CD["ArgoCD in-cluster"]
        G["ApplicationSet<br/>scans helm/apps/*.yaml"]
        H["Application 'devboard'<br/>chart + values"]
        I["helm template → apply"]
    end

    subgraph K8S["EKS namespace: devboard"]
        J["Deployment/Service<br/>backend + frontend"]
        L["Ingress → ALB"]
        M["ExternalSecret"]
        N["NetworkPolicy"]
    end

    O["AWS Secrets Manager<br/>devboard/app-secrets"]

    A --> C
    B --> C
    C --> D
    D --> E
    E --> F
    F -->|"new commit in git"| G
    G --> H
    H --> I
    I --> J
    I --> L
    I --> M
    I --> N
    E -.->|"image pull"| J
    M -.->|"ESO reads"| O
    O -.->|"creates K8s Secret<br/>devboard-secrets"| J
```

### 2.2 Runtime request path

```mermaid
flowchart LR
    U["Browser"] -->|"HTTP :80"| ALB["ALB<br/>internet-facing<br/>group.name: devboard"]
    ALB -->|"path: /  → target-type: ip"| FE["Service: frontend :4173<br/>(vite preview)"]
    FE -->|"/api/* → strip /api<br/>proxy to backend"| BE["Service: backend :8080<br/>(Go/Gin, ClusterIP)"]
    BE -->|"POSTGRES_URL<br/>sslmode=require"| RDS[("AWS RDS Postgres<br/>private subnets")]

    ESO["External Secrets Operator<br/>(IRSA)"] -->|"GetSecretValue"| SM["AWS Secrets Manager<br/>devboard/app-secrets"]
    ESO -->|"creates/refreshes 1h"| SEC["Secret: devboard-secrets"]
    SEC -.->|"POSTGRES_URL env"| BE

    style RDS fill:#e8f0fe,stroke:#4285f4
    style SM fill:#fff4e5,stroke:#f59e0b
```

**Read it as:** the browser only ever talks to the ALB → frontend. Everything after
that is cluster-internal, except the backend's outbound hop to RDS and ESO's outbound
hop to Secrets Manager (both stay inside the VPC / go out via NAT).

### 2.3 Order of operations

```mermaid
flowchart TD
    S3["3 · terraform apply<br/>VPC · EKS · ECR · ESO · ALB ctrl · ArgoCD"]
    S4["4 · aws eks update-kubeconfig"]
    S5["5 · create RDS<br/>subnet group + SG + instance"]
    S6["6 · psql: load 01_schema.sql + 02_seed.sql"]
    S7["7 · aws secretsmanager create-secret<br/>devboard/app-secrets"]
    S8["8 · CI builds + pushes 2 images to ECR"]
    S9["9 · edit helm/apps/devboard.yaml<br/>registry · RDS host"]
    S10["10 · deploy (Helm or ArgoCD ApplicationSet)"]
    S11["11 · read ALB hostname → open in browser"]

    S3 --> S4 --> S5 --> S6 --> S7
    S3 --> S8
    S7 --> S10
    S8 --> S9 --> S10 --> S11
    S6 --> S10                                                              
    style S5 fill:#e8f0fe,stroke:#4285f4
    style S6 fill:#e8f0fe,stroke:#4285f4
    style S7 fill:#fff4e5,stroke:#f59e0b
```

> Steps 5–7 (database + secret) and step 8 (images) are **independent** — run them in
> parallel if you like. Both must finish before step 10.

---

## 3. Provision the Infrastructure (Terraform)

**What:** Create the VPC, EKS cluster + node group, ECR repos, and install the platform
add-ons (AWS Load Balancer Controller, External Secrets Operator + `ClusterSecretStore`,
metrics-server, gp3 StorageClass), ArgoCD, and the monitoring stack.
**Why:** The chart assumes all of this already exists — it renders an `Ingress` (needs
the ALB controller) and an `ExternalSecret` (needs ESO + the store).

### 3.1 Two fixes to apply first

The repo currently has two defects that sit directly in this deployment path. Fix them
before you apply, or the deploy will not work as documented.

**a) NetworkPolicy enforcement is switched off.** `devboard.yaml` sets
`networkPolicy.enabled: true`, but the VPC CNI add-on has enforcement disabled — the
policy object is created and **silently ignored**. In `Infrastructure/modules/eks/main.tf`
(~line 229):

```hcl
configuration_values = jsonencode({
  enableNetworkPolicy = "true"      # was "false" — flip it
})
```

**b) The ApplicationSet points at the wrong repository.** All three `repoURL` fields in
`helm/appset.yaml` reference `devops-ai-aws-k8s-tf.git`, but this repo's remote is
`boutique-eks-gitops-tf-modules.git`. ArgoCD will sync the wrong repo (or fail). Replace
all three with your actual repo URL:

```yaml
repoURL: https://github.com/<your-org>/boutique-eks-gitops-tf-modules.git
```

> Skip (b) only if you deploy with plain Helm (§10 Option A) instead of ArgoCD.

### 3.2 Check the ECR repositories exist

The chart pulls `<registry>/<image>:<tag>`, so the two ECR repos must be declared. They
already are, in both `stage.tfvars` and `prod.tfvars`:

```hcl
repositories = [
  ...
  # devboard app
  "devboard-backend",
  "devboard-frontend",
]
```

> Note the naming: the **ECR repo** is `devboard-backend` but the **Kubernetes Service**
> is `backend`. The values file bridges the two with the per-service `image:` field.

### 3.3 Apply

```bash
cd Infrastructure/stage          # or Infrastructure/prod
export TF_VAR_grafana_admin_password='choose-a-strong-password'

terraform init                          # providers + S3 backend (per-env state key)
terraform plan  -var-file=stage.tfvars  # review what will be created
terraform apply -var-file=stage.tfvars  # type "yes" to confirm
```

> Takes ~15–20 minutes (EKS and the node group are slow).

> **Before applying:** open the tfvars and restrict `public_access_cidrs` to your
> office/VPN ranges — both envs currently ship `0.0.0.0/0`. Also check `cluster_version`:
> stage is set to `1.36`, which is not a released EKS version and will fail the apply.
> Set both envs to a version EKS actually offers
> (`aws eks describe-addon-versions --query 'addons[0].addonVersions[0]'` or the AWS docs).

Confirm ESO and its store came up — the app's secret depends on them:

```bash
kubectl get pods -n external-secrets                 # external-secrets pods Running
kubectl get clustersecretstore aws-secretsmanager    # STATUS: Valid
```

---

## 4. Connect to the Cluster

**What:** Point `kubectl`/`helm` at your new cluster.
**Why:** Terraform used its own credentials; your local tools need their own kubeconfig.

```bash
aws eks update-kubeconfig --name boutique-stage --region us-west-2
kubectl get nodes          # STATUS Ready
kubectl get pods -A        # aws-load-balancer-controller, external-secrets, argocd all Running
```

---

## 5. Create the RDS Postgres Database

**What:** Create a Postgres RDS instance in the cluster's **private** subnets, reachable
only from the EKS nodes.
**Why:** `devboard.yaml` sets `database.mode: external`, so the chart renders **no**
in-cluster Postgres. The backend connects purely via `POSTGRES_URL`.

> **There is no `rds` module in `Infrastructure/modules/`** — this repo does not create
> the database for you. The CLI steps below are the quickest path. For anything beyond a
> demo, wrap them in a Terraform module so the database is versioned like the rest of the
> stack (see the note at the end of this section).

### 5.1 Collect the network IDs

```bash
CLUSTER=boutique-stage
REGION=us-west-2

VPC_ID=$(aws eks describe-cluster --name $CLUSTER --region $REGION \
  --query 'cluster.resourcesVpcConfig.vpcId' --output text)

# The cluster security group is attached to every managed node — allow it into RDS.
CLUSTER_SG=$(aws eks describe-cluster --name $CLUSTER --region $REGION \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' --output text)

# The vpc module tags private subnets with kubernetes.io/role/internal-elb=1
PRIVATE_SUBNETS=$(aws ec2 describe-subnets --region $REGION \
  --filters "Name=vpc-id,Values=$VPC_ID" \
            "Name=tag:kubernetes.io/role/internal-elb,Values=1" \
  --query 'Subnets[].SubnetId' --output text)

echo "VPC=$VPC_ID  CLUSTER_SG=$CLUSTER_SG  SUBNETS=$PRIVATE_SUBNETS"
```

### 5.2 Subnet group + security group

**Why a subnet group:** RDS needs to know which subnets it may place the instance in.
Using the **private** subnets keeps the database off the internet.

```bash
aws rds create-db-subnet-group --region $REGION \
  --db-subnet-group-name devboard-db-subnets \
  --db-subnet-group-description "DevBoard RDS - private subnets" \
  --subnet-ids $PRIVATE_SUBNETS

# A dedicated SG whose ONLY inbound rule is 5432 from the EKS nodes.
RDS_SG=$(aws ec2 create-security-group --region $REGION \
  --group-name devboard-rds-sg \
  --description "DevBoard RDS - allow 5432 from EKS nodes" \
  --vpc-id $VPC_ID --query 'GroupId' --output text)

aws ec2 authorize-security-group-ingress --region $REGION \
  --group-id $RDS_SG \
  --protocol tcp --port 5432 --source-group $CLUSTER_SG
```

> Sourcing from `$CLUSTER_SG` rather than a CIDR means only pods on this cluster's nodes
> can reach the database — no other workload in the VPC can.

### 5.3 Create the instance

```bash
aws rds create-db-instance --region $REGION \
  --db-instance-identifier devboard-db \
  --db-instance-class db.t4g.micro \
  --engine postgres \
  --engine-version 16 \
  --allocated-storage 20 \
  --storage-encrypted \
  --master-username devboard \
  --master-user-password 'choose-a-strong-password' \
  --db-name devboard \
  --db-subnet-group-name devboard-db-subnets \
  --vpc-security-group-ids $RDS_SG \
  --backup-retention-period 7 \
  --no-publicly-accessible

# Wait ~5-10 min, then grab the endpoint:
aws rds wait db-instance-available --region $REGION --db-instance-identifier devboard-db

RDS_HOST=$(aws rds describe-db-instances --region $REGION \
  --db-instance-identifier devboard-db \
  --query 'DBInstances[0].Endpoint.Address' --output text)
echo "RDS_HOST=$RDS_HOST"
```

Keep `$RDS_HOST` — you need it in steps 6, 7, and 9.

> **`--db-name devboard`** creates the database itself. Without it RDS gives you an
> instance with no database and the backend's connection fails.

> **Production:** use Multi-AZ, a larger instance class, `--deletion-protection`, and
> manage the master password with `--manage-master-user-password` (RDS-managed rotation
> in Secrets Manager) instead of passing it on the command line.

---

## 6. Load the Schema + Seed Data into RDS

**What:** Run `init/postgres/01_schema.sql` then `02_seed.sql` against the new database.
**Why:** In Docker Compose, Postgres auto-runs those files via
`/docker-entrypoint-initdb.d`. RDS has no such hook — nothing creates the `projects`
and `tasks` tables. Until they exist, **every backend query fails**.

The chart *can* run a seed Job (`database.seed.enabled`), but `devboard.yaml` ships it
disabled — a one-time out-of-band load is simpler and avoids re-running on every sync.

Because RDS sits in private subnets, run `psql` **from inside the cluster**:

```bash
# 1. Put the two SQL files into a ConfigMap
kubectl create namespace devboard --dry-run=client -o yaml | kubectl apply -f -

kubectl create configmap devboard-init -n devboard \
  --from-file=devboard-app-with-docker-ai/init/postgres/01_schema.sql \
  --from-file=devboard-app-with-docker-ai/init/postgres/02_seed.sql

# 2. Run a throwaway psql pod that mounts them
kubectl run devboard-psql -n devboard --rm -it --restart=Never \
  --image=postgres:16-alpine \
  --overrides='{
    "spec": {
      "containers": [{
        "name": "psql",
        "image": "postgres:16-alpine",
        "stdin": true, "tty": true,
        "command": ["sh","-c","psql \"$DSN\" -v ON_ERROR_STOP=1 -f /sql/01_schema.sql -f /sql/02_seed.sql && echo LOADED"],
        "env": [{"name":"DSN","value":"postgres://devboard:<pw>@<RDS_HOST>:5432/devboard?sslmode=require"}],
        "volumeMounts": [{"name":"sql","mountPath":"/sql"}]
      }],
      "volumes": [{"name":"sql","configMap":{"name":"devboard-init"}}]
    }
  }'
```

Substitute `<pw>` and `<RDS_HOST>` before running. Expect `LOADED` at the end.

Verify:

```bash
kubectl run devboard-psql-check -n devboard --rm -it --restart=Never \
  --image=postgres:16-alpine \
  --env="PGPASSWORD=<pw>" \
  --command -- psql "postgres://devboard@<RDS_HOST>:5432/devboard?sslmode=require" \
  -c '\dt' -c 'SELECT count(*) FROM tasks;'
```

You should see the `projects` and `tasks` tables and a non-zero task count.

Clean up the ConfigMap once loaded — it is not needed at runtime:

```bash
kubectl delete configmap devboard-init -n devboard
```

---

## 7. Store the Credentials in AWS Secrets Manager

**What:** Put the database DSN in AWS Secrets Manager; External Secrets Operator syncs
it into the cluster as the `devboard-secrets` Kubernetes Secret.
**Why:** Keeps real credentials out of Git. Terraform already installed ESO and the
`aws-secretsmanager` `ClusterSecretStore` (the `addons` module); this step creates the
secret it reads.

```bash
aws secretsmanager create-secret \
  --name devboard/app-secrets \
  --region us-west-2 \
  --secret-string "{
    \"POSTGRES_URL\": \"postgres://devboard:<pw>@${RDS_HOST}:5432/devboard?sslmode=require\",
    \"POSTGRES_PASSWORD\": \"<pw>\"
  }"
```

Two things must line up, or ESO produces a Secret the pods can't use:

| This key in AWS SM | Is referenced by |
| --- | --- |
| `POSTGRES_URL`      | `services[backend].envFromSecret[].key` in `devboard.yaml` |
| `POSTGRES_PASSWORD` | `database.passwordKey` (used only by the disabled seed Job) |

`dataFrom.extract` pulls **every** JSON key into the Secret, so you don't map them
one by one — add a key here and it appears in `devboard-secrets` automatically.

> **Path & permissions:** the ESO IRSA policy defaults to *any* secret in this
> account/region (`secrets_manager_path_prefix = ""` in the `eks` module), so
> `devboard/app-secrets` works with no IAM change. Set that variable to e.g. `devboard/`
> to lock it down.

> **`sslmode=require`** — RDS enforces TLS. `sslmode=disable` (the Compose default)
> will be rejected.

---

## 8. Build & Push the Two Images (CI → ECR)

**What:** Let GitHub Actions build each Dockerfile and push the image to ECR.
**Why:** Kubernetes pulls from ECR — the images must exist before the pods start.

`.github/workflows/devboard-ci.yml` already handles both containers via a matrix that
maps **ECR repo → build context**:

| ECR repo | Build context | Produces |
| --- | --- | --- |
| `devboard-backend`  | `devboard-app-with-docker-ai/backend`  | Go/Gin API on `:8080` |
| `devboard-frontend` | `devboard-app-with-docker-ai/frontend` | `vite preview` SPA on `:4173` |

1. In your GitHub repo → **Settings → Secrets and variables → Actions**, add:
   - Secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ACCOUNT_ID`
   - **Variable:** `AWS_REGION` = `us-west-2`

   > The workflow comment claims `AWS_REGION` "falls back to ap-south-1" — it does
   > **not**. If the variable is unset the ECR hostname renders as
   > `...ecr..amazonaws.com` and the login step fails. Set it.

2. Push to `main` (the workflow triggers on `main`, filtered to devboard paths):

   ```bash
   git add .
   git commit -m "deploy devboard"
   git push
   ```

3. Watch **Actions** until both images are pushed.

The `update-manifests` job then rewrites one line in `helm/apps/devboard.yaml` and
commits it back:

```yaml
global:
  imageTag: <git-sha>     # was: latest
```

That commit is what ArgoCD notices to trigger the rollout — the CI never talks to the
cluster. Both images always share one tag.

> **No frontend rebuild per URL.** Unlike boutique, the devboard SPA calls **relative**
> `/api` paths (`frontend/src/api/client.js`), so the image is domain-agnostic. You never
> rebuild it just because the ALB hostname or domain changed.

Confirm the images landed:

```bash
aws ecr list-images --repository-name devboard-backend  --region us-west-2
aws ecr list-images --repository-name devboard-frontend --region us-west-2
```

---

## 9. Read the Values File — the One File You Own

**What:** `helm/apps/devboard.yaml` is the *only* file that describes this app. It is
**data only** — no templating, no Kubernetes YAML.
**Why:** The chart in `helm/charts/microservice-app` turns it into every object below.
This is what "deploy any app by writing one values file" means in practice.

| Block in `devboard.yaml` | Renders |
| --- | --- |
| `appName`, `global.namespace` | names + target namespace |
| `global.registry` / `global.imageTag` | the image host and tag for **both** services |
| `services[]` (2 entries) | 2 Deployments + 2 Services |
| `externalSecret` | 1 `ExternalSecret` → Secret `devboard-secrets` |
| `ingress` | 1 ALB `Ingress` (frontend only) |
| `networkPolicy` | 1 namespace-wide `NetworkPolicy` |
| `database.mode: external` | **nothing** — no StatefulSet, no PVC |
| `secret.enabled: false` | **nothing** — no plaintext Secret in Git |
| `serviceMonitor.enabled: false` | **nothing** — Gin exposes no `/metrics` |

### 9.1 Edit these two values

Everything else ships correct for this app.

```yaml
global:
  registry: <your-account-id>.dkr.ecr.us-west-2.amazonaws.com   # ← your ECR host

database:
  host: <RDS_HOST>            # ← from step 5.3
```

> `database.host` in `external` mode is **informational** — the real connection string
> is `POSTGRES_URL` from Secrets Manager. Keep them consistent anyway so the file
> documents reality.

### 9.2 The parts that must not change

```yaml
services:
  - name: backend       # ← the frontend image proxies to http://backend:8080.
    image: devboard-backend    # ECR repo name ≠ Service name — this bridges them
    port: 8080          # ← same reason
    env:
      PORT: "8080"
      GIN_MODE: release
    envFromSecret:
      - name: POSTGRES_URL     # env var the Go app reads (main.go)
        key: POSTGRES_URL      # key inside the devboard-secrets Secret

  - name: frontend
    image: devboard-frontend
    port: 4173          # vite preview's port
```

Rename the `backend` Service or move it off `8080` and the SPA's `/api` calls 502 —
the proxy target is compiled into the frontend image.

### 9.3 Verify it renders before you deploy

No cluster needed:

```bash
helm lint helm/charts/microservice-app -f helm/apps/devboard.yaml

helm template devboard helm/charts/microservice-app \
  -f helm/apps/devboard.yaml --namespace devboard | less
```

Check in the output that:
- both images carry **your** registry and the expected tag,
- **no** `kind: StatefulSet` appears (proves `database.mode: external` took effect),
- the `ExternalSecret` targets `devboard-secrets`.

---

## 10. Deploy the App

Pick **one** of the two options.

### Option A — Plain Helm (imperative, good for a first run)

**Why:** Fastest feedback loop; no ArgoCD or repo wiring involved. Use it to prove the
values file is right before handing the app to GitOps.

```bash
helm upgrade --install devboard helm/charts/microservice-app \
  -f helm/apps/devboard.yaml \
  --namespace devboard --create-namespace

helm status devboard -n devboard
```

### Option B — ArgoCD ApplicationSet (GitOps, recommended)

**Why:** ArgoCD watches Git and syncs continuously — CI bumps `imageTag`, ArgoCD rolls
it out, and `selfHeal` reverts anything changed by hand in the cluster. **This is what
makes the "drop in a values file" workflow work**: the ApplicationSet's git generator
scans `helm/apps/*.yaml` and creates one Application per file, so committing
`devboard.yaml` is the entire deployment action.

1. Fix the `repoURL`s in `helm/appset.yaml` if you haven't (§3.1b), and commit.

2. Connect ArgoCD to your repo — UI → **Settings → Repositories → Connect repo using
   HTTPS** (username + a GitHub PAT with `repo` read scope). Get the UI first:

   ```bash
   kubectl get svc argocd-server -n argocd    # copy the EXTERNAL-IP (AWS LB hostname)
   kubectl -n argocd get secret argocd-initial-admin-secret \
     -o jsonpath="{.data.password}" | base64 -d; echo    # password for user "admin"
   ```

3. Apply the ApplicationSet **once**:

   ```bash
   kubectl apply -f helm/appset.yaml -n argocd
   ```

4. Watch it create the Application:

   ```bash
   kubectl get applicationset -n argocd
   kubectl get application devboard -n argocd     # SYNC STATUS: Synced, HEALTH: Healthy
   ```

From here on you never run `kubectl apply` for this app again — commit to Git instead.

> **How it finds the values file:** the Application uses two sources — the chart
> directory, plus the same repo again with `ref: values` — so the chart can read
> `$values/helm/apps/devboard.yaml`, which lives *outside* the chart directory.
> `syncPolicy.automated` has `prune: true` and `selfHeal: true`, and
> `CreateNamespace=true` makes the `devboard` namespace.

---

## 11. Verify & Test

Work outward from the database to the browser — each check rules out one layer.

```bash
# 1. ESO produced the Secret from AWS Secrets Manager
kubectl get externalsecret -n devboard        # READY: True
kubectl get secret devboard-secrets -n devboard

# 2. Both workloads are up
kubectl get pods,svc -n devboard              # backend + frontend Running 1/1

# 3. The backend actually reached RDS (this endpoint checks the DB)
kubectl exec -n devboard deploy/backend -- wget -qO- http://localhost:8080/health
kubectl exec -n devboard deploy/backend -- wget -qO- http://localhost:8080/tasks

# 4. The frontend's proxy hop works (this is the /api rewrite)
kubectl exec -n devboard deploy/frontend -- wget -qO- http://backend:8080/tasks

# 5. The ALB is provisioned
kubectl get ingress devboard -n devboard      # ADDRESS = an AWS ALB hostname
```

Then open it:

```bash
ALB=$(kubectl get ingress devboard -n devboard \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
echo "http://$ALB"
```

- App: `http://<alb-hostname>`
- API through the proxy: `http://<alb-hostname>/api/tasks`

Both should work immediately — no frontend rebuild needed (§8).

> **Offline fallback** if the ALB isn't ready:
> `kubectl port-forward svc/frontend -n devboard 4173:4173` → `http://localhost:4173`.

To prove ArgoCD self-heals (Option B only):

```bash
kubectl delete deployment backend -n devboard
kubectl get pods -n devboard -w        # ArgoCD recreates it within a minute
```

---

## 12. Day-2 Operations

### Ship a new version

Push code → CI builds both images, bumps `global.imageTag`, commits → ArgoCD syncs.
Nothing manual. With plain Helm (Option A), re-run the `helm upgrade` after the CI
commit lands.

### Rotate the database password

1. Change it in RDS (`aws rds modify-db-instance --master-user-password ...`).
2. Update `devboard/app-secrets` in Secrets Manager (`aws secretsmanager put-secret-value`).
3. ESO re-syncs within `refreshInterval` (**1h**). Roll the pods to pick it up now:
   `kubectl rollout restart deploy/backend -n devboard`.

No redeploy, no Git commit — credentials never touch the repo.

### Switch to a domain + HTTPS

Two independent switches:

| Scope | Where | Change |
| --- | --- | --- |
| The **app's** ALB | `helm/apps/devboard.yaml` | set `ingress.host`, swap the `listen-ports` annotation to `'[{"HTTP":80},{"HTTPS":443}]'`, uncomment `ssl-redirect: '443'` |
| **ArgoCD / Grafana** | env tfvars | `enable_dns = true` + `domain` + `hosted_zone_name`, then `terraform apply` |

The chart itself is mode-agnostic — the three lines in `devboard.yaml` are pre-written
with comment markers, so flipping the comments is the whole edit. `ingress.host` must
match a SAN on the ACM cert (the apex or a single-level wildcard). The frontend image
needs **no** rebuild.

### Tighten the NetworkPolicy

`devboard.yaml` leaves egress open so the backend can reach RDS and Secrets Manager.
To lock it down, set `restrictEgress: true` and add your VPC CIDR (for RDS) plus a route
to the AWS APIs to `allowEgressCidrs` — NetworkPolicy can't match AWS services by name,
so start permissive and narrow while watching for connection errors.

---

## 13. Troubleshooting

| Symptom | Cause | Fix |
| ------- | ----- | --- |
| `externalsecret` READY `False`, `SecretSyncedError` | IRSA not wired, or the secret id doesn't exist | `kubectl describe externalsecret -n devboard`; check `kubectl logs -n external-secrets deploy/external-secrets`; confirm the AWS SM secret name is exactly `devboard/app-secrets` **in the deploy region** |
| `clustersecretstore` not `Valid` | ESO SA missing the role annotation | `kubectl get sa external-secrets -n external-secrets -o yaml` → needs `eks.amazonaws.com/role-arn`; re-run `terraform apply` |
| backend `CrashLoopBackOff`, logs show connection refused / timeout to RDS | RDS security group doesn't allow the nodes | Confirm the RDS SG has 5432 inbound from the **cluster security group** (§5.2), and that RDS is in the same VPC |
| backend logs `pq: SSL is not enabled` / TLS error | `sslmode=disable` in the DSN | RDS requires TLS — use `?sslmode=require` in `POSTGRES_URL` |
| backend runs, but `/tasks` returns an error / empty | Schema never loaded into RDS | Run step 6; RDS has no `docker-entrypoint-initdb.d` hook |
| UI loads but every API call 502s | Backend Service renamed or moved off 8080 | The frontend image hard-codes `http://backend:8080` — the Service **must** be `backend:8080` |
| `ImagePullBackOff` | Wrong `global.registry`, or the tag isn't in ECR | `kubectl describe pod`; compare `global.registry` to your account/region and check `aws ecr list-images` |
| Ingress has no `ADDRESS` | ALB controller can't provision | `kubectl -n kube-system logs deploy/aws-load-balancer-controller`; confirm public subnets carry `kubernetes.io/role/elb=1` |
| ArgoCD Application never appears | `repoURL` wrong, or repo not connected | Fix all three `repoURL`s in `appset.yaml` (§3.1b); check `kubectl describe applicationset microservice-apps -n argocd` |
| ArgoCD `ComparisonError` on `$values` | The second source (`ref: values`) is missing or points elsewhere | Both sources in `appset.yaml` must use the **same** repo URL and revision |
| NetworkPolicy seems to have no effect | VPC CNI enforcement off | Set `enableNetworkPolicy = "true"` in the `eks` module (§3.1a) and re-apply |
| `kubectl` → `localhost:8080 connection refused` | No kubeconfig | `aws eks update-kubeconfig --name boutique-stage --region us-west-2` |

---

## 14. Teardown

Order matters — Kubernetes-created load balancers are invisible to `terraform destroy`.

```bash
# 1. Remove the app (deletes the Ingress → the ALB)
kubectl delete -f helm/appset.yaml -n argocd     # Option B: stops ArgoCD recreating it
helm uninstall devboard -n devboard              # Option A
kubectl delete namespace devboard

# 2. Delete the RDS instance and its network objects
aws rds delete-db-instance --region us-west-2 \
  --db-instance-identifier devboard-db --skip-final-snapshot
aws rds wait db-instance-deleted --region us-west-2 --db-instance-identifier devboard-db
aws rds delete-db-subnet-group --region us-west-2 --db-subnet-group-name devboard-db-subnets
aws ec2 delete-security-group --region us-west-2 --group-id $RDS_SG

# 3. Delete the secret
aws secretsmanager delete-secret --region us-west-2 \
  --secret-id devboard/app-secrets --force-delete-without-recovery

# 4. Destroy the infrastructure
cd Infrastructure/stage
terraform destroy -var-file=stage.tfvars
```

> Use `--skip-final-snapshot` only for throwaway data. Drop it (and pass
> `--final-db-snapshot-identifier`) for anything you might want back.

---

## 15. Appendix — Onboarding *Your Own* App

The devboard flow generalizes. For an app with N containers:

1. **Add the ECR repos** to `repositories` in `stage.tfvars` / `prod.tfvars` →
   `terraform apply`.
2. **Add a CI matrix entry** per container in a workflow modeled on
   `devboard-ci.yml` (repo name → build context), including the `update-manifests`
   job that bumps `global.imageTag`.
3. **Copy `helm/apps/devboard.yaml` → `helm/apps/<yourapp>.yaml`** and change the data:
   `appName`, `global.namespace`, `global.registry`, the `services:` list
   (name / image / port / env / envFromSecret), `ingress.rules`, and the `database` block.
4. **Create the AWS SM secret** at `<yourapp>/app-secrets` with the keys your
   `envFromSecret` entries reference.
5. **Commit and push.** The ApplicationSet creates and syncs a new ArgoCD Application
   automatically — no other file changes, and **nothing under `templates/` is ever
   touched**.

Two design choices worth copying from devboard:

- **Relative API paths in the SPA** (or a proxy inside the frontend image) so the image
  is domain-agnostic and never needs a rebuild when the URL changes. The boutique app
  bakes `REACT_APP_API_URL` at build time and pays for it with a two-pass deploy.
- **One AWS SM secret per app** holding all keys as JSON, pulled in with
  `dataFrom.extract` — adding a credential is an AWS-side change only.

Which database mode to pick:

| | `database.mode: in-cluster` | `database.mode: external` (this guide) |
| --- | --- | --- |
| Chart renders | StatefulSet + headless Service + PVC | nothing |
| Backups / HA / patching | yours to build | managed by RDS |
| Schema load | chart's seed Job or a restore Job | out-of-band, once (step 6) |
| Survives cluster teardown | no | yes |
| Good for | demos, ephemeral envs | anything with real data |
