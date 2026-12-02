# Runbook — Petclinic Platform

**Last Updated:** 2026-12-02

**Purpose:** Day-to-day operating procedures for the petclinic platform: the dev EKS session lifecycle, cluster access, the EKS API allow-list, add-on and Kubernetes upgrades, and ECR image handling. The examples use `{env}` = `dev` | `prod` and region `ap-southeast-2`.

## Table of Contents

1. [EKS Access Model](#eks-access-model)
2. [Procedure: Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster)
3. [Procedure: Update the EKS API allow-list (your IP changed)](#procedure-update-the-eks-api-allow-list-your-ip-changed)
4. [Procedure: Grant cluster access to another user or role](#procedure-grant-cluster-access-to-another-user-or-role)
5. [EKS Add-ons](#eks-add-ons)
6. [Procedure: Upgrade an EKS add-on](#procedure-upgrade-an-eks-add-on)
7. [Procedure: Upgrade Kubernetes](#procedure-upgrade-kubernetes)
8. [Procedure: Recover from an EKS auto-upgrade](#procedure-recover-from-an-eks-auto-upgrade)
9. [Dev EKS Session Lifecycle](#dev-eks-session-lifecycle)
10. [Procedure: Start the dev EKS cluster](#procedure-start-the-dev-eks-cluster)
11. [Procedure: Stop the dev EKS cluster](#procedure-stop-the-dev-eks-cluster)
12. [ECR Container Registry](#ecr-container-registry)
13. [Procedure: Log Docker in to ECR](#procedure-log-docker-in-to-ecr)
14. [Procedure: Build and push an image manually](#procedure-build-and-push-an-image-manually)
15. [Procedure: Check ECR lifecycle policy and scan results](#procedure-check-ecr-lifecycle-policy-and-scan-results)

---

## EKS Access Model

PETPLAT-14 · `terraform/modules/eks/main.tf`

- The authentication mode is `API_AND_CONFIG_MAP`. Access comes from **EKS access entries**; never edit `aws-auth` by hand.
- `bootstrap_cluster_creator_admin_permissions = false`, so nobody gets admin implicitly. The principal running Terraform gets `AmazonEKSClusterAdminPolicy` explicitly, through `cluster_admin_principal_arns` in `terraform/environments/{env}/main.tf`.
- That ARN comes from `aws_iam_session_context`, so both IAM users and assumed roles or SSO sessions work. For a role, the role ARN is used, not the `sts::...:assumed-role/...` session ARN.
- The node role gets an `EC2_LINUX` access entry automatically from EKS.
- Two layers guard the public API: the **network allow-list** (`eks_public_access_cidrs`) and **IAM authentication**. Nodes use the private endpoint inside the VPC, so the allow-list doesn't affect them.
- `eks_public_access_cidrs` is set in the **git-ignored** `terraform/environments/{env}/terraform.tfvars`. `variables.tf` defaults to `0.0.0.0/0` only so that a fresh checkout still plans. Always set your own `/32`.

---

### Procedure: Connect kubectl to a cluster

**When:** After the cluster is applied, or on a new workstation
**Who:** A principal listed in `cluster_admin_principal_arns`, connecting from an IP in `eks_public_access_cidrs`
**Time:** 2 minutes

**Steps:**
1. `terraform -chdir=terraform/environments/{env} output -raw eks_kubeconfig_command`
2. `aws eks update-kubeconfig --name petclinic-{env} --region ap-southeast-2`

**Verify:**
- `kubectl get nodes` lists 2 `Ready` nodes.

**Rollback:**
- `kubectl config delete-context arn:aws:eks:ap-southeast-2:<account-id>:cluster/petclinic-{env}`

---

### Procedure: Update the EKS API allow-list (your IP changed)

**When:** `kubectl` fails with `dial tcp <ip>:443: i/o timeout`. If the error is `Unauthorized` or `You must be logged in`, the problem is IAM, not the allow-list. Home and mobile ISPs change public IPs often, so check this first.
**Who:** The Terraform operator
**Time:** 5–10 minutes (in-place cluster update; nodes are not touched)

**Steps:**
1. Check your current public IPv4. In PowerShell or cmd, use `curl.exe`, not the PowerShell `curl` alias:
   ```powershell
   curl.exe -4 ifconfig.me
   ```
   In Git Bash, Linux or macOS: `curl -4 ifconfig.me`
2. Compare it with what the cluster allows:
   ```bash
   aws eks describe-cluster --name petclinic-{env} --region ap-southeast-2 --query 'cluster.resourcesVpcConfig.publicAccessCidrs'
   ```
3. Edit `terraform/environments/{env}/terraform.tfvars`. Never commit this file.
   ```hcl
   eks_public_access_cidrs = ["<new-ip>/32"]
   ```
   You can list several entries, for example home and office: `["198.51.100.7/32", "203.0.113.10/32"]`.
4. Run a plan. Expect `1 to change` on `module.eks[0].aws_eks_cluster.main` (`public_access_cidrs`) and nothing else.
   ```bash
   terraform -chdir=terraform/environments/{env} plan -out plan.out
   ```
5. `terraform -chdir=terraform/environments/{env} apply plan.out`

You can't be locked out of this procedure: Terraform calls the EKS service API (`eks:UpdateClusterConfig`), not the Kubernetes endpoint.

**Verify:**
- Step 2 shows the new `/32`.
- `kubectl get nodes` responds.

**Rollback:**
- Put the previous CIDR back in `terraform.tfvars`, then run plan and apply again.

---

### Procedure: Grant cluster access to another user or role

**When:** A teammate or CI role needs `kubectl` access
**Who:** The Terraform operator
**Time:** 5 minutes

**Steps:**
1. Add the ARN in `terraform/environments/{env}/main.tf`. For SSO or assumed roles, use the **role** ARN, never an `sts::...:assumed-role/...` ARN.
   ```hcl
   cluster_admin_principal_arns = [
     data.aws_iam_session_context.current.issuer_arn,
     "arn:aws:iam::<account-id>:role/<role-name>",
   ]
   ```
2. `terraform -chdir=terraform/environments/{env} plan -out plan.out` (expect 2 to add: an access entry and a policy association)
3. `terraform -chdir=terraform/environments/{env} apply plan.out`
4. The new principal adds its IP to the allow-list (see the procedure above) and runs `aws eks update-kubeconfig --name petclinic-{env} --region ap-southeast-2`.

The module only grants cluster-admin. For least privilege, add a separate `aws_eks_access_entry` plus `aws_eks_access_policy_association`, using `AmazonEKSViewPolicy` or a namespace-scoped `AmazonEKSEditPolicy` with `access_scope { type = "namespace", namespaces = ["petclinic-{env}"] }`.

**Verify:**
- `aws eks list-access-entries --cluster-name petclinic-{env} --region ap-southeast-2` lists the ARN.

**Rollback:**
- Remove the ARN, then run plan and apply again (expect 2 to destroy, both access resources only).

---

## EKS Add-ons

PETPLAT-84 · `terraform/modules/eks/addons.tf`, versions in `addon_versions` (`terraform/modules/eks/variables.tf`)

| Add-on | Installed | IAM |
|--------|-----------|-----|
| `vpc-cni` | before the node group | node role (`AmazonEKS_CNI_Policy`) |
| `kube-proxy` | before the node group | none |
| `coredns` | after the node group | none |
| `aws-ebs-csi-driver` | after the node group | IRSA role `petclinic-{env}-ebs-csi-role` (`AmazonEBSCSIDriverPolicy`) |

- `bootstrap_self_managed_addons = false`: EKS installs nothing by itself, so Terraform is the only source for these four add-ons.
- Conflict resolution is `OVERWRITE` on create and on update. If someone customises an add-on with `kubectl`, switch to `PRESERVE`, or the next apply reverts the change.
- `upgrade_policy = STANDARD`: the cluster never enters paid extended support ($0.60/h instead of $0.10/h). Instead, EKS auto-upgrades the control plane when standard support ends. Kubernetes 1.36 standard support ends **2027-08-02**.

---

### Procedure: Upgrade an EKS add-on

**When:** A new add-on build is out (check monthly), or you need a security fix
**Who:** The Terraform operator
**Time:** 10 minutes per add-on

**Steps:**
1. List compatible versions. The default version is marked `True`.
   ```bash
   aws eks describe-addon-versions --region ap-southeast-2 --kubernetes-version 1.36 --addon-name coredns --query 'addons[0].addonVersions[].[addonVersion,compatibilities[0].defaultVersion]' --output table
   ```
2. Read the add-on's release notes. vpc-cni and aws-ebs-csi-driver publish theirs on GitHub. vpc-cni can only move **one minor version at a time**.
3. Bump the version in one of two places. To change both environments, edit the `addon_versions` default in `terraform/modules/eks/variables.tf`. To change one environment, pass `addon_versions = { ... }` in its `module "eks"` block.
4. Run a plan. Expect `1 to change` on `module.eks[0].aws_eks_addon.<name>`. Change **one add-on at a time**, dev first.
   ```bash
   terraform -chdir=terraform/environments/dev plan -out plan.out
   ```
5. `terraform -chdir=terraform/environments/dev apply plan.out`
6. Repeat for prod.

**Verify:**
- `aws eks describe-addon --cluster-name petclinic-{env} --addon-name <name> --region ap-southeast-2 --query 'addon.[addonVersion,status]'` returns the new version with status `ACTIVE`.
- `kubectl -n kube-system get pods`: all pods are `Running`.

**Rollback:**
- Restore the previous version string, then run plan and apply again. EKS allows downgrading an add-on, except vpc-cni across minor versions; for that, roll forward instead.

---

### Procedure: Upgrade Kubernetes

**When:** Before the end-of-standard-support date (`aws eks describe-cluster-versions --region ap-southeast-2`)
**Who:** The Terraform operator
**Time:** 30–45 minutes per minor version (the control plane takes about 10 minutes, then the nodes roll one at a time)

**Steps:**
1. Confirm that the next minor version is in standard support:
   ```bash
   aws eks describe-cluster-versions --region ap-southeast-2 --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output table
   ```
2. Look for deprecated APIs in `helm/` and `k8s/`, and read the EKS release notes for the version.
3. Set `cluster_version` to the **next** minor version only (EKS upgrades one minor version at a time), for example in `module "eks"` in `terraform/environments/dev/main.tf`.
4. Bump `addon_versions`. `kube-proxy` must match the new minor version. Bump the other three to the new defaults (step 1 of the add-on procedure, with the new `--kubernetes-version`).
5. `terraform -chdir=terraform/environments/dev plan -out plan.out`, then `terraform -chdir=terraform/environments/dev apply plan.out`. The node group rolls to the matching AL2023 AMI with `max_unavailable = 1`.
6. Repeat for prod.

**Verify:**
- `kubectl version` shows the new server version.
- `kubectl get nodes` shows every node on the new version and `Ready`.
- `kubectl -n kube-system get pods` shows every pod `Running`.

**Rollback:**
- None. EKS can't downgrade a control plane. Fix forward, or (dev only, with approval) destroy and recreate.

---

### Procedure: Recover from an EKS auto-upgrade

**When:** `terraform plan` wants to change `version` on `module.eks[0].aws_eks_cluster.main` to an **older** value, because EKS auto-upgraded the cluster when standard support ended
**Who:** The Terraform operator
**Time:** 10 minutes

**Steps:**
1. `aws eks describe-cluster --name petclinic-{env} --region ap-southeast-2 --query cluster.version`
2. Set `cluster_version` to that value.
3. Bump `addon_versions` to match (see step 4 of the Kubernetes upgrade procedure).
4. `terraform -chdir=terraform/environments/{env} plan -out plan.out` (expect no change to the cluster version), then `terraform -chdir=terraform/environments/{env} apply plan.out`

**Verify:**
- Running `terraform plan` again reports `No changes`.

**Rollback:**
- Not applicable. This procedure only brings the code back in line with the cluster.

---

## Dev EKS Session Lifecycle

E-4 · `terraform/environments/dev/main.tf` (`eks_enabled`)

- `module.eks` has `count = var.eks_enabled ? 1 : 0`. Dev defaults to `eks_enabled = false`; prod defaults to `true`.
- The dev cluster costs about $3.95/day, so it is created at the start of a working session and removed at the end. The VPC and ECR stay applied (ECR costs well under $0.03/day).
- Turning the cluster on or off is a normal `plan`/`apply`. A plain `terraform plan` in dev never wants to recreate the cluster, and no `-target` is needed.
- **Turning it off destroys 22 resources and is NOT caught by `block-destroy.sh`** (that hook only matches `terraform destroy` / `apply -destroy`). Always review the plan and get approval first.

---

### Procedure: Start the dev EKS cluster

**When:** Start of a session that needs Kubernetes (ECR work does not)
**Who:** The Terraform operator
**Time:** 15–20 minutes

**Steps:**
1. Check your public IP and update `eks_public_access_cidrs` in `terraform/environments/dev/terraform.tfvars` if it changed (see [Update the EKS API allow-list](#procedure-update-the-eks-api-allow-list-your-ip-changed)).
2. Set the toggle in the same git-ignored file:
   ```hcl
   eks_enabled = true
   ```
3. Plan. Expect **22 to add**, all under `module.eks[0]`, and nothing else:
   ```bash
   terraform -chdir=terraform/environments/dev plan -out plan.out
   ```
4. Apply, then delete the plan file:
   ```bash
   terraform -chdir=terraform/environments/dev apply plan.out
   ```
5. Configure kubectl:
   ```bash
   aws eks update-kubeconfig --name petclinic-dev --region ap-southeast-2
   ```

**Verify:**
- `kubectl get nodes` lists 2 `Ready` nodes.

**Rollback:**
- Follow [Stop the dev EKS cluster](#procedure-stop-the-dev-eks-cluster).

---

### Procedure: Stop the dev EKS cluster

**When:** End of a session in which the cluster was started
**Who:** The Terraform operator, **with explicit approval**
**Time:** 10–15 minutes

**Steps:**
1. Set `eks_enabled = false` in `terraform/environments/dev/terraform.tfvars` (or remove the line; the default is `false`).
2. Plan. Expect **22 to destroy**, all under `module.eks[0]`, **0 to add, 0 to change**, and nothing under `module.vpc` or `module.ecr`:
   ```bash
   terraform -chdir=terraform/environments/dev plan -out stop-eks.tfplan
   ```
3. Get approval for that plan, then apply it and delete the plan file:
   ```bash
   terraform -chdir=terraform/environments/dev apply stop-eks.tfplan
   ```

**Verify:**
- `aws eks list-clusters --region ap-southeast-2` returns an empty list.
- `terraform -chdir=terraform/environments/dev plan` reports `No changes`.

**Rollback:**
- Follow [Start the dev EKS cluster](#procedure-start-the-dev-eks-cluster).

---

## ECR Container Registry

PETPLAT-18–21, PETPLAT-85 · `terraform/modules/ecr/`

| Setting | Dev | Prod |
|---|---|---|
| Repositories | `petclinic-dev/{service}` ×8 | `petclinic-prod/{service}` ×8 (plan-only) |
| Tag mutability | `MUTABLE` | `IMMUTABLE` |
| `force_delete` | `true` (a repo can be deleted with images in it) | `false` |
| Scan on push | Basic, enabled | Basic, enabled |
| Encryption | AES256 | AES256 |
| Lifecycle | Rule 1: expire untagged images 7 days after push · Rule 2: keep the last 10 images | same |

- Registry host: `terraform -chdir=terraform/environments/{env} output -raw ecr_registry` (`<account-id>.dkr.ecr.ap-southeast-2.amazonaws.com`).
- Tags are the 7-character commit SHA of the app repo. Never `latest`.
- **Who pushes what:** `config-server` (and `discovery-server`, if done) were pushed manually in PETPLAT-85 to prove the process. The other images are built and pushed by CI in E-10 (PETPLAT-49, bootstrap run).
- Manual pushes over a slow home uplink take a long time: every repository stores its own copy of the ~200 MB `eclipse-temurin:17` base layers.

---

### Procedure: Log Docker in to ECR

**When:** Before any manual `docker push` or `docker pull`. The token lasts 12 hours.
**Who:** A principal with `ecr:GetAuthorizationToken`
**Time:** 1 minute

**Steps:**
1. Run the login script (options: `--region <region>`, default `ap-southeast-2`; `--profile <aws-profile>`):
   ```bash
   scripts/ecr-login.sh
   ```

**Verify:**
- Output ends with `Login Succeeded` and `Logged in to <account-id>.dkr.ecr.ap-southeast-2.amazonaws.com`.

**Rollback:**
- `docker logout <account-id>.dkr.ecr.ap-southeast-2.amazonaws.com`

---

### Procedure: Build and push an image manually

**When:** First image for a service, or CI (E-10) is unavailable
**Who:** Operator with Docker Desktop and push rights on `petclinic-{env}/*`
**Time:** About 5–10 minutes to build each image (arm64 under QEMU); the push time depends on upload speed

`scripts/build-push-image.sh` needs only Docker. It builds the JAR in a `maven:3.9-eclipse-temurin-17` container with the app repo mounted **read-only**, builds the app's `docker/Dockerfile` for `linux/arm64`, checks the result really is `linux/arm64`, and pushes with up to 3 attempts. Run **one service at a time**; a machine with 8 GB RAM cannot build several in parallel.

**Steps:**
1. Clone the app repo next to this one (`../spring-petclinic-microservices`) and check out the commit to build.
2. Log in: `scripts/ecr-login.sh`
3. Build and push one service. The tag defaults to the app repo's short commit SHA:
   ```bash
   scripts/build-push-image.sh config-server --env dev
   ```
   Options: `--tag <tag>`, `--app-repo <path>`, `--no-push` (build only).
4. If all 3 push attempts time out, push the image that is already built. Layers that already uploaded are skipped:
   ```bash
   docker push <account-id>.dkr.ecr.ap-southeast-2.amazonaws.com/petclinic-dev/config-server:<tag>
   ```

For `EXPOSED_PORT` the script uses the runtime ports from the CLAUDE.md service table, not the pom's `docker.image.exposed.port` (several pom values are wrong).

**Verify:**
- The image is listed and its scan finishes:
  ```bash
  aws ecr describe-images --region ap-southeast-2 --repository-name petclinic-dev/config-server --query 'imageDetails[].[imageTags[0],imagePushedAt,imageScanStatus.status]' --output table
  ```

**Rollback:**
- Dev tags are mutable: push a corrected image with the same tag, or delete it:
  ```bash
  aws ecr batch-delete-image --region ap-southeast-2 --repository-name petclinic-dev/config-server --image-ids imageTag=<tag>
  ```

---

### Procedure: Check ECR lifecycle policy and scan results

**When:** After changing the lifecycle policy, or when reviewing image vulnerabilities
**Who:** Operator with ECR read access
**Time:** 2 minutes

**Steps:**
1. Show the policy:
   ```bash
   aws ecr get-lifecycle-policy --region ap-southeast-2 --repository-name petclinic-dev/config-server --query lifecyclePolicyText --output text
   ```
2. Preview which images the policy would expire, without deleting anything:
   ```bash
   aws ecr start-lifecycle-policy-preview --region ap-southeast-2 --repository-name petclinic-dev/config-server
   aws ecr get-lifecycle-policy-preview --region ap-southeast-2 --repository-name petclinic-dev/config-server
   ```
3. Show scan findings for an image:
   ```bash
   aws ecr describe-image-scan-findings --region ap-southeast-2 --repository-name petclinic-dev/config-server --image-id imageTag=<tag> --query 'imageScanFindings.findingSeverityCounts'
   ```

**Verify:**
- The preview status is `COMPLETE`. ECR carries out real expiries asynchronously, within about 24 hours.

**Rollback:**
- Not applicable (read-only).
