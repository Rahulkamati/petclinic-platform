# Managed node group + launch template (PETPLAT-13).
#
# E-2 gate: managed node groups do NOT attach custom security groups on their
# own. The launch template sets vpc_security_group_ids = [node_sg_id] so the
# RDS (3306 from node SG) and ALB -> node rules from the vpc module actually
# match the worker nodes (and the pods, which share the node's primary ENI SG
# with the default VPC CNI settings).

# -----------------------------------------------------------------------------
# Node IAM role
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${local.name_prefix}-eks-node-role"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-node-role" })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEKS_CNI_Policy",
    "AmazonEC2ContainerRegistryReadOnly",
  ])

  role       = aws_iam_role.node.name
  policy_arn = "arn:${local.partition}:iam::aws:policy/${each.value}"
}

# -----------------------------------------------------------------------------
# Launch template
# -----------------------------------------------------------------------------

resource "aws_launch_template" "node" {
  name                   = "${local.name_prefix}-eks-node-lt"
  description            = "EKS managed node group ${local.name_prefix}-nodes: node SG, encrypted gp3 root, IMDSv2"
  update_default_version = true

  # No image_id / user_data: EKS picks the AMI from ami_type and generates
  # the bootstrap config (nodeadm on AL2023).

  vpc_security_group_ids = [var.node_sg_id]

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = var.node_disk_size
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  # IMDSv2 only, hop limit 1 (CKV_AWS_341): ordinary pods cannot reach the
  # node's IMDS, so they cannot borrow the node IAM role. Pods get AWS access
  # only through IRSA (EKS pod identity webhook injects AWS_REGION + web-identity
  # token). hostNetwork pods (aws-node / vpc-cni, kube-proxy) still reach IMDS.
  # EBS CSI: controller uses IRSA (AWS_REGION injected); node plugin falls back
  # to Kubernetes node metadata when IMDS is unreachable.
  # E-6 NOTE: the AWS Load Balancer Controller cannot discover region/VPC from
  # IMDS with hop limit 1. Install it with --aws-region=ap-southeast-2 and
  # --aws-vpc-id=<vpc id> (Helm values region / vpcId) and its own IRSA role
  # (petclinic-{env}-lb-controller-role), never the node role.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  monitoring {
    enabled = false # detailed (1-min) EC2 monitoring is billed; Prometheus covers metrics (E-11)
  }

  tag_specifications {
    resource_type = "instance"
    tags          = merge(local.tags, { Name = "${local.name_prefix}-eks-node" })
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.tags, { Name = "${local.name_prefix}-eks-node-root" })
  }

  tag_specifications {
    resource_type = "network-interface"
    tags          = merge(local.tags, { Name = "${local.name_prefix}-eks-node-eni" })
  }

  tags = merge(local.tags, { Name = "${local.name_prefix}-eks-node-lt" })
}

# -----------------------------------------------------------------------------
# Managed node group
# -----------------------------------------------------------------------------

resource "aws_eks_node_group" "main" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.name_prefix}-nodes"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = var.subnet_ids

  ami_type       = var.node_ami_type
  capacity_type  = var.node_capacity_type
  instance_types = var.node_instance_types
  # disk_size must NOT be set when a launch template is used (set in the LT).

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  scaling_config {
    min_size     = var.node_min_size
    max_size     = var.node_max_size
    desired_size = var.node_desired_size
  }

  update_config {
    max_unavailable = 1
  }

  labels = merge(var.node_labels, {
    environment = var.environment
    managed-by  = "terraform"
  })

  dynamic "taint" {
    for_each = var.node_taints
    content {
      key    = taint.value.key
      value  = taint.value.value
      effect = taint.value.effect
    }
  }

  tags = merge(local.tags, { Name = "${local.name_prefix}-nodes" })

  lifecycle {
    # Leave room for an autoscaler (Karpenter, E-14) to change the count.
    ignore_changes = [scaling_config[0].desired_size]
  }

  # Networking add-ons must exist before nodes join, otherwise nodes stay
  # NotReady (bootstrap_self_managed_addons = false installs nothing).
  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_eks_addon.vpc_cni,
    aws_eks_addon.kube_proxy,
  ]
}
