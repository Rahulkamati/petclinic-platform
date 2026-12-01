# Outputs for the eks module (IDs, ARNs, endpoints needed downstream).
# Spec: docs/technical-spec.md#module-eks

output "cluster_name" {
  description = "EKS cluster name."
  value       = aws_eks_cluster.main.name
}

output "cluster_arn" {
  description = "EKS cluster ARN."
  value       = aws_eks_cluster.main.arn
}

output "cluster_version" {
  description = "Kubernetes version of the control plane."
  value       = aws_eks_cluster.main.version
}

output "cluster_endpoint" {
  description = "EKS API server endpoint."
  value       = aws_eks_cluster.main.endpoint
}

output "cluster_ca_certificate" {
  description = "Base64-encoded cluster CA certificate."
  value       = aws_eks_cluster.main.certificate_authority[0].data
}

output "cluster_primary_security_group_id" {
  description = "EKS-created cluster security group (attached to control plane ENIs alongside cluster_sg_id)."
  value       = aws_eks_cluster.main.vpc_config[0].cluster_security_group_id
}

output "oidc_provider_arn" {
  description = "IAM OIDC provider ARN, for IRSA trust policies."
  value       = aws_iam_openid_connect_provider.eks.arn
}

output "oidc_provider_url" {
  description = "OIDC issuer host without https:// (the condition-key prefix in IRSA trust policies)."
  value       = local.oidc_issuer_host
}

output "node_group_name" {
  description = "Managed node group name."
  value       = aws_eks_node_group.main.node_group_name
}

output "node_role_arn" {
  description = "Worker node IAM role ARN."
  value       = aws_iam_role.node.arn
}

output "node_launch_template_id" {
  description = "Launch template used by the node group (carries the node security group)."
  value       = aws_launch_template.node.id
}

output "ebs_csi_role_arn" {
  description = "IRSA role ARN used by the EBS CSI driver add-on."
  value       = aws_iam_role.ebs_csi.arn
}

output "kms_key_arn" {
  description = "KMS key ARN encrypting Kubernetes Secrets and the control plane log group."
  value       = aws_kms_key.eks.arn
}

output "kubeconfig_command" {
  description = "Command that adds this cluster to your kubeconfig."
  value       = "aws eks update-kubeconfig --name ${aws_eks_cluster.main.name} --region ${data.aws_region.current.name}"
}
