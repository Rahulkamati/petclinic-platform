# Input variables for the eks module.
# Spec: docs/technical-spec.md#module-eks

variable "project" {
  description = "Project name, used as the prefix in resource names."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Deployment environment (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be either \"dev\" or \"prod\"."
  }
}

variable "cluster_version" {
  description = "Kubernetes version for the EKS control plane. Pick a version in STANDARD support (aws eks describe-cluster-versions) — extended support costs 6x."
  type        = string
  default     = "1.36"
}

variable "subnet_ids" {
  description = "Subnet IDs for the control plane ENIs and the node group (public subnets, ADR-0001)."
  type        = list(string)

  validation {
    condition     = length(var.subnet_ids) >= 2
    error_message = "EKS requires subnets in at least two Availability Zones."
  }
}

variable "cluster_sg_id" {
  description = "Security group attached to the control plane ENIs (vpc module eks_cluster_sg_id)."
  type        = string
}

variable "node_sg_id" {
  description = "Security group attached to worker nodes through the launch template (vpc module eks_node_sg_id)."
  type        = string
}

variable "endpoint_public_access_cidrs" {
  description = "CIDRs allowed to reach the public Kubernetes API endpoint (required, no default). Use the operator IP/32; see docs/runbook.md."
  type        = list(string)

  validation {
    condition     = length(var.endpoint_public_access_cidrs) > 0 && alltrue([for c in var.endpoint_public_access_cidrs : can(cidrhost(c, 0))])
    error_message = "endpoint_public_access_cidrs must be a non-empty list of valid CIDRs, e.g. [\"203.0.113.10/32\"]."
  }
}

variable "cluster_log_types" {
  description = "Control plane log types sent to CloudWatch Logs."
  type        = list(string)
  default     = ["api", "audit", "authenticator"]
}

variable "cluster_log_retention_days" {
  description = "Retention in days for the control plane CloudWatch log group."
  type        = number
  default     = 7
}

variable "cluster_admin_principal_arns" {
  description = "IAM principal ARNs granted cluster-admin through EKS access entries (PETPLAT-14)."
  type        = list(string)
  default     = []
}

variable "node_instance_types" {
  description = "Instance types for the managed node group (ARM/Graviton to match linux/arm64 images)."
  type        = list(string)
  default     = ["t4g.small"]
}

variable "node_ami_type" {
  description = "AMI type for the managed node group. AL2 AMIs are not published for Kubernetes 1.33+, so use AL2023."
  type        = string
  default     = "AL2023_ARM_64_STANDARD"
}

variable "node_capacity_type" {
  description = "Capacity type for the node group: ON_DEMAND or SPOT."
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.node_capacity_type)
    error_message = "node_capacity_type must be ON_DEMAND or SPOT."
  }
}

variable "node_min_size" {
  description = "Minimum number of worker nodes."
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of worker nodes."
  type        = number
  default     = 4
}

variable "node_desired_size" {
  description = "Desired number of worker nodes at creation (later changes are ignored so an autoscaler can own it)."
  type        = number
  default     = 2
}

variable "node_disk_size" {
  description = "Root EBS volume size in GiB for each node (gp3, encrypted)."
  type        = number
  default     = 20
}

variable "node_labels" {
  description = "Extra Kubernetes labels for the nodes (environment and managed-by are always added)."
  type        = map(string)
  default     = {}
}

variable "node_taints" {
  description = "Kubernetes taints for the nodes."
  type = list(object({
    key    = string
    value  = optional(string)
    effect = string
  }))
  default = []
}

variable "addon_versions" {
  description = "Pinned EKS add-on versions (PETPLAT-84). List valid ones with: aws eks describe-addon-versions --region ap-southeast-2 --kubernetes-version <v> --addon-name <name>."
  type = object({
    vpc_cni            = string
    kube_proxy         = string
    coredns            = string
    aws_ebs_csi_driver = string
  })
  default = {
    vpc_cni            = "v1.22.4-eksbuild.14"
    kube_proxy         = "v1.36.0-eksbuild.65"
    coredns            = "v1.14.7-eksbuild.35"
    aws_ebs_csi_driver = "v1.68.1-eksbuild.1"
  }
}

variable "tags" {
  description = "Additional tags merged onto every resource (required tags come from provider default_tags)."
  type        = map(string)
  default     = {}
}
