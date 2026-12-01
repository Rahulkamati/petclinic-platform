# Module: eks — control plane, IAM, OIDC (IRSA), logging, secrets encryption,
# access entries (PETPLAT-12, PETPLAT-14).
# Node group: node_group.tf (PETPLAT-13). Add-ons: addons.tf (PETPLAT-84).
# Spec: docs/technical-spec.md#eks-cluster

data "aws_partition" "current" {}
data "aws_region" "current" {}
data "aws_caller_identity" "current" {}

locals {
  name_prefix  = "${var.project}-${var.environment}"
  cluster_name = local.name_prefix # spec: petclinic-{env}
  partition    = data.aws_partition.current.partition
  account_id   = data.aws_caller_identity.current.account_id

  # default_tags from the provider do not reach launch-template
  # tag_specifications (instances/volumes created by the ASG), so the module
  # carries the required tags itself.
  required_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }
  tags = merge(var.tags, local.required_tags)

  log_group_name = "/aws/eks/${local.cluster_name}/cluster"
}

# -----------------------------------------------------------------------------
# KMS key — envelope encryption of Kubernetes Secrets + control plane log group
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "kms" {
  # Key policy, not an identity policy: "Resource": "*" can only mean "this key",
  # and a KMS key policy cannot name its own ARN before the key exists.
  # checkov:skip=CKV_AWS_109:Key policy; the root statement is AWS's default key policy and delegates control to IAM in this account only.
  # checkov:skip=CKV_AWS_111:Key policy; write actions apply only to this key. The logs statement is limited by the kms:EncryptionContext:aws:logs:arn condition to one log group.
  # checkov:skip=CKV_AWS_356:Key policy; "*" refers to this key alone, so no other resource can be restricted.
  statement {
    sid       = "AccountAdministration"
    actions   = ["kms:*"]
    resources = ["*"] # "*" in a key policy means "this key"
    principals {
      type        = "AWS"
      identifiers = ["arn:${local.partition}:iam::${local.account_id}:root"]
    }
  }

  statement {
    sid = "CloudWatchLogsControlPlaneLogGroup"
    actions = [
      "kms:Encrypt*",
      "kms:Decrypt*",
      "kms:ReEncrypt*",
      "kms:GenerateDataKey*",
      "kms:Describe*",
    ]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${data.aws_region.current.name}.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:${local.partition}:logs:${data.aws_region.current.name}:${local.account_id}:log-group:${local.log_group_name}"]
    }
  }
}

resource "aws_kms_key" "eks" {
  description             = "${local.cluster_name} EKS secrets and control plane log encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = data.aws_iam_policy_document.kms.json

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-kms" })
}

resource "aws_kms_alias" "eks" {
  name          = "alias/${local.name_prefix}-eks"
  target_key_id = aws_kms_key.eks.key_id
}

# -----------------------------------------------------------------------------
# Control plane log group (created first so retention + KMS apply from day one)
# -----------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "cluster" {
  # checkov:skip=CKV_AWS_338:Learning project with dev destroyed after each session. Retention is 7d (dev) / 30d (prod) for cost; there is no compliance requirement for 1 year (cluster_log_retention_days).
  name              = local.log_group_name
  retention_in_days = var.cluster_log_retention_days
  kms_key_id        = aws_kms_key.eks.arn

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-logs" })
}

# -----------------------------------------------------------------------------
# Cluster IAM role
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "cluster_assume" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "${local.name_prefix}-eks-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.cluster_assume.json

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-cluster-role" })
}

resource "aws_iam_role_policy_attachment" "cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

# Least privilege: only this key, only the actions EKS needs for envelope encryption.
data "aws_iam_policy_document" "cluster_kms" {
  statement {
    actions   = ["kms:Encrypt", "kms:Decrypt", "kms:ListGrants", "kms:DescribeKey"]
    resources = [aws_kms_key.eks.arn]
  }
}

resource "aws_iam_role_policy" "cluster_kms" {
  name   = "${local.name_prefix}-eks-cluster-kms"
  role   = aws_iam_role.cluster.id
  policy = data.aws_iam_policy_document.cluster_kms.json
}

# -----------------------------------------------------------------------------
# EKS cluster
# -----------------------------------------------------------------------------

resource "aws_eks_cluster" "main" {
  # checkov:skip=CKV_AWS_37:Spec logs api, audit, authenticator only. controllerManager and scheduler add CloudWatch ingest cost ($0.67/GB) with little value here; enable through cluster_log_types if needed.
  # checkov:skip=CKV_AWS_339:False positive. Checkov's version list lags EKS; cluster_version 1.36 was verified in STANDARD_SUPPORT until 2027-08-02 with "aws eks describe-cluster-versions", and upgrade_policy STANDARD blocks extended support.
  # checkov:skip=CKV_AWS_39:All-public design (ADR-0001): no VPN, bastion or Direct Connect, so the public endpoint is the only operator path. It is limited to the operator /32 (public_access_cidrs) plus IAM auth, and nodes use the private endpoint.
  # checkov:skip=CKV_AWS_38:public_access_cidrs is a required module input with no 0.0.0.0/0 default. The envs set the operator /32 in git-ignored terraform.tfvars (see docs/runbook.md). Checkov cannot resolve the variable, so it assumes the worst case.
  name     = local.cluster_name
  version  = var.cluster_version
  role_arn = aws_iam_role.cluster.arn

  # Managed explicitly as aws_eks_addon resources (addons.tf) so versions are
  # pinned and nothing is installed outside Terraform. Changing this later
  # forces cluster replacement.
  bootstrap_self_managed_addons = false

  vpc_config {
    subnet_ids              = var.subnet_ids
    security_group_ids      = [var.cluster_sg_id] # E-2 gate: attach vpc module cluster SG
    endpoint_public_access  = true
    endpoint_private_access = true # nodes reach the API server inside the VPC
    public_access_cidrs     = var.endpoint_public_access_cidrs
  }

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"
    # Admin access is granted explicitly below instead of implicitly to
    # whoever ran the first apply. Changing this later forces replacement.
    bootstrap_cluster_creator_admin_permissions = false
  }

  encryption_config {
    resources = ["secrets"]
    provider {
      key_arn = aws_kms_key.eks.arn
    }
  }

  enabled_cluster_log_types = var.cluster_log_types

  # Never drift into paid extended support ($0.60/h vs $0.10/h): at end of
  # standard support EKS upgrades the control plane instead.
  upgrade_policy {
    support_type = "STANDARD"
  }

  tags = merge(local.tags, { Name = local.cluster_name })

  depends_on = [
    aws_iam_role_policy_attachment.cluster_policy,
    aws_iam_role_policy.cluster_kms,
    aws_cloudwatch_log_group.cluster,
  ]
}

# -----------------------------------------------------------------------------
# OIDC provider for IRSA
# -----------------------------------------------------------------------------

resource "aws_iam_openid_connect_provider" "eks" {
  url            = aws_eks_cluster.main.identity[0].oidc[0].issuer
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list omitted: IAM trusts the EKS OIDC issuer's CA directly
  # (optional since AWS provider 5.81).

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-oidc" })
}

# -----------------------------------------------------------------------------
# Access entries — kubectl access for named principals (PETPLAT-14)
# -----------------------------------------------------------------------------

resource "aws_eks_access_entry" "admin" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.main.name
  principal_arn = each.value
  type          = "STANDARD"

  tags = local.tags
}

resource "aws_eks_access_policy_association" "admin" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.main.name
  principal_arn = aws_eks_access_entry.admin[each.key].principal_arn
  policy_arn    = "arn:${local.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }
}
