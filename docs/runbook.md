# Runbook — Petclinic Platform

**Last Updated:** 2026-12-01

**Purpose:** Day-to-day operating procedures for the petclinic platform: cluster access, the EKS API allow-list, and add-on and Kubernetes upgrades. The examples use `{env}` = `dev` | `prod` and region `ap-southeast-2`.

## Table of Contents

1. [EKS Access Model](#eks-access-model)
2. [Procedure: Connect kubectl to a cluster](#procedure-connect-kubectl-to-a-cluster)
3. [Procedure: Update the EKS API allow-list (your IP changed)](#procedure-update-the-eks-api-allow-list-your-ip-changed)
4. [Procedure: Grant cluster access to another user or role](#procedure-grant-cluster-access-to-another-user-or-role)
5. [EKS Add-ons](#eks-add-ons)
6. [Procedure: Upgrade an EKS add-on](#procedure-upgrade-an-eks-add-on)
7. [Procedure: Upgrade Kubernetes](#procedure-upgrade-kubernetes)
8. [Procedure: Recover from an EKS auto-upgrade](#procedure-recover-from-an-eks-auto-upgrade)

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
4. Run a plan. Expect `1 to change` on `module.eks.aws_eks_cluster.main` (`public_access_cidrs`) and nothing else.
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
4. Run a plan. Expect `1 to change` on `module.eks.aws_eks_addon.<name>`. Change **one add-on at a time**, dev first.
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

**When:** `terraform plan` wants to change `version` on `module.eks.aws_eks_cluster.main` to an **older** value, because EKS auto-upgraded the cluster when standard support ended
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
