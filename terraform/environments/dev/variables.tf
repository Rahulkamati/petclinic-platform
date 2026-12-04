variable "aws_region" {
  description = "AWS region for all resources in this environment."
  type        = string
  default     = "ap-southeast-2"
}

variable "environment" {
  description = "Deployment environment name (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be either \"dev\" or \"prod\"."
  }
}

variable "project" {
  description = "Project name, used as the prefix in resource names (petclinic-{env}-{resource})."
  type        = string
  default     = "petclinic"
}

variable "eks_public_access_cidrs" {
  description = "CIDRs allowed to reach the public EKS API endpoint. Set your own IP/32 in terraform.tfvars (git-ignored); see docs/runbook.md (EKS access)."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "eks_enabled" {
  description = "Create the EKS cluster (module.eks). Dev defaults to false: the cluster is created per session (set true in terraform.tfvars or -var) and turned off afterwards; see docs/runbook.md."
  type        = bool
  default     = false
}
