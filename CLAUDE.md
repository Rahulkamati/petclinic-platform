# Petclinic Platform — Claude Code Instructions

This repo contains ALL infrastructure code for deploying Spring Petclinic Microservices to AWS.
The application repo (spring-petclinic-microservices) is READ-ONLY — never modify it.

## Directory Layout

```
terraform/environments/{dev,prod}/   # Root modules (one per environment)
terraform/modules/{vpc,eks,ecr,rds,dns,secrets,observability,karpenter}/
helm/petclinic-service/              # Generic Helm chart (shared by all 8 services)
helm-values/                         # Per-service YAML + per-env (dev.yaml, prod.yaml)
k8s/base/                            # Namespaces, external-secrets CRs
k8s/argocd/install/                  # ArgoCD installation manifests
k8s/argocd/applications/{dev,prod}/  # ArgoCD Application CRDs
.github/workflows/                    # CI pipelines (build + push only, ArgoCD handles CD)
scripts/                             # Operational scripts
docs/                                # Architecture docs, runbooks, ADRs
```

## Terraform Conventions

- **Provider:** AWS provider ~> 5.0, region ap-southeast-2
- **ECR:** Uses `aws_ecr_repository` in ap-southeast-2 with lifecycle policies, scan-on-push, and configurable tag immutability
- **State:** S3 + DynamoDB locking, key pattern: `petclinic/{env}/terraform.tfstate`
- **Modules:** All reusable modules in `terraform/modules/`. Environments call modules.
- **Naming:** `petclinic-{env}-{resource}` (e.g., `petclinic-dev-vpc`, `petclinic-prod-eks`)
- **Tagging:** Every resource MUST have tags: `Project=petclinic`, `Environment={dev|prod}`, `ManagedBy=terraform`
- **Variables:** Use `variable` blocks with `description`, `type`, and `default` where sensible
- **Outputs:** Export IDs, ARNs, and endpoints needed by downstream modules
- **Sensitive values:** Never hardcode secrets. Use `sensitive = true` for secret outputs.
- **Formatting:** Run `terraform fmt` before committing. Use `terraform validate` after edits.
- **Files per module:** `main.tf`, `variables.tf`, `outputs.tf`, `versions.tf` (provider constraints)

## Kubernetes Conventions

- **Namespaces:** `petclinic-dev`, `petclinic-prod` (one namespace per environment)
- **Labels:** Every resource: `app.kubernetes.io/name`, `app.kubernetes.io/part-of=petclinic`, `app.kubernetes.io/managed-by=Helm`
- **Probes:** Every Deployment MUST have readinessProbe and livenessProbe using `/actuator/health/{readiness,liveness}`
- **Resources:** Every container MUST have requests and limits (memory: 128Mi request / 512Mi limit)
- **Image tags:** Use commit SHA tags, never `latest` in production
- **Secrets:** Use ExternalSecret CRs pointing to AWS Secrets Manager — never store secrets in YAML
- **Service startup order:** Config Server → Discovery Server → all others (use init containers)
- **Packaging:** Helm chart (`helm/petclinic-service/`), per-service + per-env values in `helm-values/`
- **Deployment:** ArgoCD GitOps — CI commits image tags to Git, ArgoCD syncs to cluster

## Helm Conventions

- **Single generic chart** in `helm/petclinic-service/` shared by all 8 services
- **Per-service config** in `helm-values/{service}.yaml` (ports, env vars, init containers)
- **Per-env config** in `helm-values/{dev,prod}.yaml` (replicas, HPA, PDB, resource quotas)
- **ArgoCD merges values:** service file + env file when deploying
- **Template outputs** validated with `helm template` before commit

## ArgoCD Conventions

- **CI pushes images**, ArgoCD deploys. GitHub Actions NEVER runs `kubectl apply`.
- **Dev:** auto-sync enabled (prune + self-heal)
- **Prod:** manual sync required (approval via ArgoCD UI/CLI)
- **Application CRDs** in `k8s/argocd/applications/{dev,prod}/`
- **One Application per service per environment** (16 total: 8 services × 2 envs)

## Security Rules (NON-NEGOTIABLE)

1. **No secrets in code** — use AWS Secrets Manager + External Secrets Operator
2. **No public S3 buckets** — block public access on all buckets
3. **No open security groups** — no 0.0.0.0/0 ingress except ALB on 80/443
4. **Encryption everywhere** — RDS encryption at rest, S3 SSE, EBS encryption
5. **Least privilege IAM** — specific actions on specific resources, never `*/*`
6. **Security groups are the perimeter** — all resources in public subnets (cost optimization for learning), SGs enforce access control
7. **No terraform destroy without approval** — hooks block this command
8. **No *.tfvars or .env files committed** — .gitignore enforces this
9. **ap-southeast-2 is the ONLY allowed region** — the AWS account is pinned to this home region by an AWS-managed SCP; every other region is explicitly denied (AccessDenied). Never create or reference resources in any other region. Availability Zones: `ap-southeast-2a`, `ap-southeast-2b`. Always pass/pin `ap-southeast-2` explicitly in scripts and CLI calls rather than relying on a profile default.

## AWS Environment Details

| Setting | Dev | Prod |
|---------|-----|------|
| Region | ap-southeast-2 | ap-southeast-2 |
| K8s namespace | petclinic-dev | petclinic-prod |
| State key | petclinic/dev/terraform.tfstate | petclinic/prod/terraform.tfstate |
| RDS instance | db.t4g.micro, single-AZ (free tier) | db.t4g.micro, single-AZ (free tier) |
| EKS nodes | 2x t4g.small ARM (Graviton free trial) | 2x t4g.small ARM (Graviton free trial) |
| Deploy mode | ArgoCD auto-sync | ArgoCD manual sync |
| Replicas | 1 per service | 2+ per service, HPA |

## Application Services (8 total)

| Service | Port | Needs MySQL | Notes |
|---------|------|-------------|-------|
| config-server | 8888 | No | Must start first, Git-backed config |
| discovery-server | 8761 | No | Eureka, must start second |
| api-gateway | 8080 | No | Frontend + routing, public-facing |
| customers-service | 8081 | Yes | Owners & pets |
| visits-service | 8082 | Yes | Visit records |
| vets-service | 8083 | Yes | Vet data, Caffeine cache |
| genai-service | 8084 | Optional | Needs OPENAI_API_KEY |
| admin-server | 9090 | No | Spring Boot Admin dashboard |

## Docker Image Details

- Base: `eclipse-temurin:17`, memory limit 512M
- **Target platform:** `linux/arm64` (required for Graviton t4g nodes)
- Profile: `SPRING_PROFILES_ACTIVE=docker` (set in container)
- MySQL profile: add `mysql` to active profiles for RDS-backed services
- ECR repos: `{account}.dkr.ecr.ap-southeast-2.amazonaws.com/petclinic-{env}/{service-name}`
- CI/CD builds require `docker buildx` + QEMU for ARM cross-compilation on x86 runners

## Workflow Commands

```bash
# Terraform workflow (always plan before apply)
terraform fmt -recursive
terraform validate
terraform plan -out plan.out
terraform apply plan.out        # Never apply without a saved plan

# Helm template validation
helm template my-release helm/petclinic-service/ -f helm-values/{service}.yaml -f helm-values/{env}.yaml

# ArgoCD (after install)
kubectl port-forward svc/argocd-server -n argocd 8443:443
argocd app sync {service}-{env}

# Security scanning
checkov -d terraform/modules/{module}
```

## MCP Servers (configured in .mcp.json)

Five MCP servers configured at the project level:

| Server | Purpose |
|--------|---------|
| `awslabs.terraform-mcp-server` | AWS/AWSCC provider docs, Checkov scanning, terraform/terragrunt execution |
| `aws-knowledge-mcp` | AWS documentation search, regional availability, documentation reader |
| `awslabs.aws-pricing-mcp-server` | Cost estimation for AWS services (RDS, EKS, EC2, ALB) |
| `context7` | Up-to-date library documentation (Terraform, Kubernetes, Helm) |
| `atlassian` | Jira ticket lookup, creation, updates — drives the task-based workflow |

## CI/CD Pipeline Conventions

- **Architecture:** CI (GitHub Actions) + CD (ArgoCD). GitHub Actions NEVER deploys directly.
- **CI Platform:** GitHub Actions, OIDC federation to AWS (no long-lived credentials)
- **Image tags:** Commit SHA (`${GITHUB_SHA::7}`), never `latest`
- **ECR login:** `aws ecr get-login-password --region ap-southeast-2` (same region as infrastructure)
- **Image tag update:** CI commits new tag to `helm-values/{service}.yaml` → ArgoCD picks up
- **Prod gates:** ArgoCD manual sync (not GitHub Environments)
- **Scanning:** Trivy scan after Docker build, fail on CRITICAL CVEs

## Safety Hooks (configured in .claude/settings.json)

| Hook | Type | What it catches |
|------|------|----------------|
| `block-destroy.sh` | Block | `terraform destroy`, `terraform apply -destroy`, `kubectl delete` ns/deploy/svc/ingress/secret in prod |
| `block-dangerous-rm.sh` | Block | `rm -rf` on terraform/, k8s/, helm/, helm-values/, .github/, .claude/ |
| `warn-apply-without-plan.sh` | Warn | `terraform apply` without saved plan.out file |
| `suggest-validate.sh` | Info | Suggests validate/dry-run after editing .tf, K8s .yaml, Helm, or pipeline files |
| `block-secret-commit.sh` | Block | `git add .`, committing .env, .tfvars, .pem, .key files |
| `block-mcp-destroy.sh` | Block | `destroy` via MCP Terraform/Terragrunt tools |

## Technical Specification

All infrastructure values (CIDRs, ports, instance sizes, security groups, K8s resources, probe timings, alert thresholds) are in [`docs/technical-spec.md`](docs/technical-spec.md). Every Jira story references the relevant spec section. **Read the spec before implementing any story.**

## Jira Backlog

Work is tracked in `docs/jira-backlog.md` (17 epics including Helm + ArgoCD, E-12 removed).
Dependency chain: E-0 → E-1 → VPC → EKS → K8s → Helm → ArgoCD; VPC → RDS → Secrets → K8s

## Current Status

- **E-1 Foundation & Remote State — ✅ complete** (PETPLAT-1 to 5, merged in PR #2). Remote state is live in ap-southeast-2: S3 bucket `petclinic-terraform-state-{account-id}` + DynamoDB table `petclinic-terraform-locks`; `terraform init` succeeds for dev and prod.
- **E-2 Networking (VPC) — ✅ complete** (PETPLAT-6, 8–11). `terraform/modules/vpc/` (VPC, 2 public subnets, IGW, route table, locked-down default SG, 4 baseline SGs in `security_groups.tf`). Dev VPC `10.0.0.0/16` is **applied**; prod `10.1.0.0/16` is wired and **plan-only** (not applied). Checkov: 0 failed, skips documented inline.
  - **E-3 gate:** EKS managed node groups don't attach custom SGs by default — E-3 MUST attach `module.vpc.eks_node_sg_id` via a launch template (`vpc_security_group_ids`) and add `eks_cluster_sg_id` to the cluster `vpc_config`, otherwise RDS (3306 from node SG) and ALB→node rules match nothing.
- **E-3 EKS Cluster — ✅ dev applied 2026-12-01** (PETPLAT-12–17, 84; 22 resources). 2 Ready t4g.small AL2023 nodes on 1.36, all 4 add-ons ACTIVE, EBS CSI using IRSA with the IMDS hop limit at 1. Prod is wired and **plan-only**. Checkov: 0 failed, 8 skips documented inline. `terraform/modules/eks/` (`main.tf` cluster/IAM/OIDC/KMS/logs/access entries, `node_group.tf` launch template + managed node group, `addons.tf` pinned add-ons + EBS CSI IRSA). Wired into dev and prod. The E-2 gate is met: node SG via the launch template `vpc_security_group_ids`, cluster SG via `vpc_config`.
  - **Spec deviation:** K8s **1.36** (1.29 is no longer offered) and **AL2023_ARM_64_STANDARD** (no AL2 AMIs for 1.33+). `upgrade_policy = STANDARD` keeps clusters off extended support ($0.60/h).
  - API allow-list: `eks_public_access_cidrs` is set to the operator's `/32` in the git-ignored `terraform.tfvars` (the default `0.0.0.0/0` exists only so a fresh checkout plans). Procedures are in `docs/runbook.md`.
  - **Cost:** about $3.95/day per environment (control plane $2.40). Dev is destroyed after each session (needs approval; hook-blocked).
  - **Session lifecycle (dev):** dev EKS is switched by `eks_enabled` (`module.eks` has `count`; dev default `false`, prod default `true`). It is turned on only for sessions that need Kubernetes and turned off afterwards. The VPC (26 resources) and ECR (16) stay applied. Assume the cluster does NOT exist when a session starts (`aws eks list-clusters --region ap-southeast-2`). Procedures are in `docs/runbook.md` (Dev EKS Session Lifecycle).
    - Start: check the operator IP (`curl.exe -4 ifconfig.me`) and update `eks_public_access_cidrs` in `terraform.tfvars` if it changed. Set `eks_enabled = true` there, run `terraform plan -out plan.out` (expect 22 to add, all `module.eks[0]`) and `terraform apply plan.out`, then `aws eks update-kubeconfig --name petclinic-dev --region ap-southeast-2`.
    - End: set `eks_enabled = false`, run `terraform plan -out stop-eks.tfplan` and review it (22 to destroy, all `module.eks[0]`, nothing else). Apply it only after explicit approval, then delete the plan file. **This destroy is a normal apply, so `block-destroy.sh` does NOT catch it.**
- **E-4 Container Registry (ECR) — ✅ complete 2026-12-04** (PETPLAT-18–21, 85) on branch `feature/E-4-ecr`, PR to `main` open for review.
  - **Repos (PETPLAT-18/19/20), dev applied, 16 resources:** `terraform/modules/ecr/` creates 8 `petclinic-dev/{service}` repos with scan-on-push, AES256 and a lifecycle policy (untagged images expire after 7 days, keep the last 10). Dev: `MUTABLE` + `force_delete = true`. Prod: `IMMUTABLE` + `force_delete = false`, wired and **plan-only**. Checkov: 0 failed, 2 skips documented inline (KMS, dev mutability). Cost < $0.03/day. E-4 does not need EKS.
  - **Scripts (PETPLAT-21, 85):** `scripts/ecr-login.sh`; `scripts/build-push-image.sh <service>` runs Maven in a container with the app repo mounted read-only, builds `linux/arm64`, verifies the architecture, and retries the push up to 3 times. Build **one image at a time** on the 8 GB machine.
  - **Images (PETPLAT-85):** all 8 pushed manually as `petclinic-dev/{service}:1d76b00` (240–310 MB each). A stalled push is fixed with Docker `"max-concurrent-uploads": 1` and re-running `docker push` (runbook: Fix a stalled ECR push).
  - **Scan-on-push:** `COMPLETE` for all 8, **0 CRITICAL**. 7 images: 37 HIGH + 1 UNDEFINED. config-server: 49 HIGH, 12 MEDIUM, 2 LOW, 2 UNDEFINED, because it was built on an older `eclipse-temurin:17` base. All findings are OS packages in the base image (openssl/libssl3t64, util-linux); basic scanning does not cover Java dependencies (Trivy in CI, PETPLAT-105).
  - **Gotcha, image index:** Docker Desktop pushes an OCI image index per tag (3 entries per push: tagged index, untagged arm64 manifest, provenance attestation). Scan results sit on the arm64 **digest**, so `describe-image-scan-findings --image-id imageTag=...` returns `ScanNotFoundException`; use the digest lookup in the runbook. Index children are protected from the untagged-expiry rule. "Keep last 10" counts all 3 entries (≈ 3–4 versions kept). CI (E-10) may want `--provenance=false`.
  - **Follow-ups:** rebuild config-server on the current base, through CI or `scripts/build-push-image.sh config-server`. PETPLAT-19 "old images pruned" is verified only by a lifecycle preview (0 to expire); actual pruning needs older images to exist.
  - **Next:** E-5 RDS (start only when explicitly asked). The E-6 LB Controller needs `--aws-region`, `--aws-vpc-id` and its own IRSA role (IMDS hop limit 1).
