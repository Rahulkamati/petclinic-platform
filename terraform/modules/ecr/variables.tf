# Input variables for the ecr module.
# Interface: docs/technical-spec.md#module-ecr

variable "project" {
  description = "Project name, used as the repository namespace prefix (petclinic-{env}/...)."
  type        = string
  default     = "petclinic"
}

variable "environment" {
  description = "Deployment environment name (dev or prod)."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be either \"dev\" or \"prod\"."
  }
}

variable "service_names" {
  description = "Service names; one private repository petclinic-{env}/{service} is created per entry."
  type        = list(string)

  validation {
    condition     = length(var.service_names) > 0 && length(var.service_names) == length(distinct(var.service_names))
    error_message = "service_names must be a non-empty list of unique names."
  }
}

variable "image_tag_mutability" {
  description = "Tag mutability: MUTABLE (dev, allows re-pushing a tag) or IMMUTABLE (prod, deployed tags cannot be overwritten)."
  type        = string
  default     = "MUTABLE"

  validation {
    condition     = contains(["MUTABLE", "IMMUTABLE"], var.image_tag_mutability)
    error_message = "image_tag_mutability must be MUTABLE or IMMUTABLE."
  }
}

variable "untagged_expiry_days" {
  description = "Untagged images are expired this many days after push (lifecycle rule 1)."
  type        = number
  default     = 7
}

variable "max_image_count" {
  description = "Keep at most this many images per repository; older ones are expired (lifecycle rule 2)."
  type        = number
  default     = 10
}

variable "force_delete" {
  description = "Allow Terraform to delete a repository that still contains images. true for dev only."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags for every repository (Project/Environment/ManagedBy come from provider default_tags)."
  type        = map(string)
  default     = {}
}
