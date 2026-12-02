output "environment" {
  description = "Environment name."
  value       = var.environment
}

output "aws_region" {
  description = "AWS region this environment is deployed to."
  value       = var.aws_region
}

output "name_prefix" {
  description = "Resource name prefix (petclinic-{env})."
  value       = local.name_prefix
}

output "common_tags" {
  description = "Tags applied to every resource via provider default_tags."
  value       = local.common_tags
}

# -----------------------------------------------------------------------------
# Networking (E-2)
# -----------------------------------------------------------------------------

output "vpc_id" {
  description = "ID of the VPC."
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets."
  value       = module.vpc.public_subnet_ids
}

output "eks_cluster_sg_id" {
  description = "EKS cluster security group ID."
  value       = module.vpc.eks_cluster_sg_id
}

output "eks_node_sg_id" {
  description = "EKS node security group ID."
  value       = module.vpc.eks_node_sg_id
}

output "rds_sg_id" {
  description = "RDS security group ID."
  value       = module.vpc.rds_sg_id
}

output "alb_sg_id" {
  description = "ALB security group ID."
  value       = module.vpc.alb_sg_id
}

# -----------------------------------------------------------------------------
# EKS (E-3) — null while eks_enabled = false
# -----------------------------------------------------------------------------

output "eks_cluster_name" {
  description = "EKS cluster name."
  value       = try(module.eks[0].cluster_name, null)
}

output "eks_cluster_endpoint" {
  description = "EKS API server endpoint."
  value       = try(module.eks[0].cluster_endpoint, null)
}

output "eks_oidc_provider_arn" {
  description = "OIDC provider ARN for IRSA roles (E-6, E-7, E-14)."
  value       = try(module.eks[0].oidc_provider_arn, null)
}

output "eks_oidc_provider_url" {
  description = "OIDC issuer host for IRSA trust policy conditions."
  value       = try(module.eks[0].oidc_provider_url, null)
}

output "eks_node_group_name" {
  description = "Managed node group name."
  value       = try(module.eks[0].node_group_name, null)
}

output "eks_node_role_arn" {
  description = "Worker node IAM role ARN."
  value       = try(module.eks[0].node_role_arn, null)
}

output "eks_kubeconfig_command" {
  description = "Run this to configure kubectl for the cluster."
  value       = try(module.eks[0].kubeconfig_command, null)
}

# -----------------------------------------------------------------------------
# ECR (E-4)
# -----------------------------------------------------------------------------

output "ecr_repository_urls" {
  description = "Map of service name to ECR repository URL."
  value       = module.ecr.repository_urls
}

output "ecr_repository_arns" {
  description = "Map of service name to ECR repository ARN."
  value       = module.ecr.repository_arns
}

output "ecr_registry" {
  description = "ECR registry host for docker login."
  value       = "${module.ecr.registry_id}.dkr.ecr.${var.aws_region}.amazonaws.com"
}
