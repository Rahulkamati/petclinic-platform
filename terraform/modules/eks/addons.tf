# EKS managed add-ons with pinned versions (PETPLAT-84).
# Spec: docs/technical-spec.md#eks-managed-add-ons
#
# Order: vpc-cni + kube-proxy BEFORE the node group (nodes need pod networking
# to become Ready); coredns + EBS CSI AFTER (their pods need nodes to run on,
# otherwise the add-on sits in DEGRADED and the apply times out).
#
# Upgrade procedure: docs/runbook.md (EKS add-ons)

locals {
  addon_conflicts = "OVERWRITE" # initial setup per spec; revisit to PRESERVE once add-ons carry custom config
}

resource "aws_eks_addon" "vpc_cni" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "vpc-cni"
  addon_version               = var.addon_versions.vpc_cni
  resolve_conflicts_on_create = local.addon_conflicts
  resolve_conflicts_on_update = local.addon_conflicts

  tags = local.tags
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "kube-proxy"
  addon_version               = var.addon_versions.kube_proxy
  resolve_conflicts_on_create = local.addon_conflicts
  resolve_conflicts_on_update = local.addon_conflicts

  tags = local.tags
}

resource "aws_eks_addon" "coredns" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "coredns"
  addon_version               = var.addon_versions.coredns
  resolve_conflicts_on_create = local.addon_conflicts
  resolve_conflicts_on_update = local.addon_conflicts

  tags = local.tags

  depends_on = [aws_eks_node_group.main]
}

resource "aws_eks_addon" "ebs_csi" {
  cluster_name                = aws_eks_cluster.main.name
  addon_name                  = "aws-ebs-csi-driver"
  addon_version               = var.addon_versions.aws_ebs_csi_driver
  service_account_role_arn    = aws_iam_role.ebs_csi.arn
  resolve_conflicts_on_create = local.addon_conflicts
  resolve_conflicts_on_update = local.addon_conflicts

  tags = local.tags

  depends_on = [
    aws_eks_node_group.main,
    aws_iam_role_policy_attachment.ebs_csi,
  ]
}

# -----------------------------------------------------------------------------
# IRSA role for the EBS CSI controller (spec: petclinic-{env}-ebs-csi-role)
# -----------------------------------------------------------------------------

locals {
  oidc_issuer_host = replace(aws_eks_cluster.main.identity[0].oidc[0].issuer, "https://", "")
}

data "aws_iam_policy_document" "ebs_csi_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer_host}:sub"
      values   = ["system:serviceaccount:kube-system:ebs-csi-controller-sa"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer_host}:aud"
      values   = ["sts.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ebs_csi" {
  name               = "${local.name_prefix}-ebs-csi-role"
  assume_role_policy = data.aws_iam_policy_document.ebs_csi_assume.json

  tags = merge(local.tags, { Name = "${local.name_prefix}-ebs-csi-role" })
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}
