# Module: ecr — one private ECR repository per service (PETPLAT-18, PETPLAT-19).
# Spec: docs/technical-spec.md#ecr-container-registry

locals {
  repository_prefix = "${var.project}-${var.environment}"

  # Rule order matters: ECR requires a tagStatus "any" rule to have the highest
  # rulePriority value, so the untagged rule runs first.
  lifecycle_policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Expire untagged images after ${var.untagged_expiry_days} days"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = var.untagged_expiry_days
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep last ${var.max_image_count} images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = var.max_image_count
        }
        action = { type = "expire" }
      },
    ]
  })
}

resource "aws_ecr_repository" "this" {
  for_each = toset(var.service_names)

  # checkov:skip=CKV_AWS_136:Spec mandates AES256 (AWS-managed) encryption; a CMK adds cost with no benefit for public app images (docs/technical-spec.md#encryption).
  # checkov:skip=CKV_AWS_51:Tag mutability is variable-driven: MUTABLE in dev by design (re-push during development), IMMUTABLE in prod.
  name                 = "${local.repository_prefix}/${each.key}"
  image_tag_mutability = var.image_tag_mutability
  force_delete         = var.force_delete

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  tags = merge(var.tags, {
    Name      = "${local.repository_prefix}/${each.key}"
    Service   = each.key
    Component = "registry"
  })
}

resource "aws_ecr_lifecycle_policy" "this" {
  for_each = aws_ecr_repository.this

  repository = each.value.name
  policy     = local.lifecycle_policy
}
