locals {
  name_prefix = "${var.project}-${var.environment}"

  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
  }

  # Network layout — docs/technical-spec.md#cidr-allocation
  # Not secrets; kept here (not tfvars) so they are version-controlled.
  vpc_cidr            = "10.1.0.0/16"
  public_subnet_cidrs = ["10.1.1.0/24", "10.1.2.0/24"]
  availability_zones  = ["ap-southeast-2a", "ap-southeast-2b"]
}

# -----------------------------------------------------------------------------
# E-2 Networking (PETPLAT-10)
# -----------------------------------------------------------------------------

module "vpc" {
  source = "../../modules/vpc"

  project             = var.project
  environment         = var.environment
  vpc_cidr            = local.vpc_cidr
  public_subnet_cidrs = local.public_subnet_cidrs
  availability_zones  = local.availability_zones
}

# -----------------------------------------------------------------------------
# E-3 EKS Cluster (PETPLAT-17, PETPLAT-84)
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}

# Resolves an assumed-role/SSO session ARN back to its IAM role ARN (EKS access
# entries reject sts:assumed-role ARNs); returns the user ARN unchanged for IAM users.
data "aws_iam_session_context" "current" {
  arn = data.aws_caller_identity.current.arn
}

module "eks" {
  source = "../../modules/eks"
  count  = var.eks_enabled ? 1 : 0

  project     = var.project
  environment = var.environment

  subnet_ids    = module.vpc.public_subnet_ids
  cluster_sg_id = module.vpc.eks_cluster_sg_id
  node_sg_id    = module.vpc.eks_node_sg_id # attached via launch template (E-2 gate)

  endpoint_public_access_cidrs = var.eks_public_access_cidrs
  cluster_log_retention_days   = 30

  # Whoever runs Terraform gets cluster-admin (PETPLAT-14). Add more principals
  # here; see docs/runbook.md (EKS access).
  cluster_admin_principal_arns = [data.aws_iam_session_context.current.issuer_arn]

  # Spec sizing: 2x t4g.small ARM, min 2 / max 4 / desired 2, 20 GiB gp3.
  node_instance_types = ["t4g.small"]
  node_min_size       = 2
  node_max_size       = 4
  node_desired_size   = 2
  node_disk_size      = 20
}

# module.eks gained count (eks_enabled); keep any existing state at the new address.
moved {
  from = module.eks
  to   = module.eks[0]
}

# -----------------------------------------------------------------------------
# E-4 Container Registry (PETPLAT-18)
# -----------------------------------------------------------------------------

module "ecr" {
  source = "../../modules/ecr"

  project     = var.project
  environment = var.environment

  service_names = [
    "config-server",
    "discovery-server",
    "api-gateway",
    "customers-service",
    "visits-service",
    "vets-service",
    "genai-service",
    "admin-server",
  ]

  image_tag_mutability = "IMMUTABLE" # deployed tags can never be overwritten
  force_delete         = false       # never delete prod images with the repo
}

# Remaining module calls (rds, dns, secrets, observability, karpenter)
# are added by their respective epics (E-5 onwards).
