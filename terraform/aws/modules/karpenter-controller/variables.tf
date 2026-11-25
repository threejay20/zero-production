variable "cluster_name" {
  description = "The EKS cluster this controller creates nodes for. Karpenter uses it to find the subnets and security groups carrying the matching discovery tag."
  type        = string
}

variable "interruption_queue_name" {
  description = "The SQS queue modules/karpenter created, by name. That module lives in the other Terraform state, so this value cannot be a reference and is rebuilt from the cluster name by the caller."
  type        = string
}

variable "chart_version" {
  description = "Helm chart version. The AWS-side permission lists in modules/karpenter were transcribed from the CloudFormation template published with this same version, so the two are changed together."
  type        = string
  default     = "1.15.3"
}
