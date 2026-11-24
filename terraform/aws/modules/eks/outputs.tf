# What this module hands to the layers built on top of it.

output "cluster_name" {
  description = "The cluster's name."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "Address of the Kubernetes API server."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_security_group_id" {
  description = "The security group EKS attaches to the workers. Anything that should be reachable by the workers points at this rather than at a list of addresses."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}

output "node_role_arn" {
  description = "The role the workers wear. Karpenter's permission list allows it to pass this one role to the machines it starts, and nothing else."
  value       = aws_iam_role.node.arn
}

output "node_role_name" {
  description = "The same role by name. Karpenter's EC2NodeClass takes the name rather than the full identifier, and builds the instance profile around it itself."
  value       = aws_iam_role.node.name
}
