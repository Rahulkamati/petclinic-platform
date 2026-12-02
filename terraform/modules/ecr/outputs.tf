# Outputs for the ecr module.

output "repository_urls" {
  description = "Map of service name to ECR repository URL ({account}.dkr.ecr.ap-southeast-2.amazonaws.com/petclinic-{env}/{service})."
  value       = { for svc, repo in aws_ecr_repository.this : svc => repo.repository_url }
}

output "repository_arns" {
  description = "Map of service name to ECR repository ARN (for CI push IAM policies, E-10)."
  value       = { for svc, repo in aws_ecr_repository.this : svc => repo.arn }
}

output "registry_id" {
  description = "Registry ID (AWS account ID) that owns the repositories."
  value       = one(distinct([for repo in aws_ecr_repository.this : repo.registry_id]))
}
