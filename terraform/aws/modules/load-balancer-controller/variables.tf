variable "cluster_name" {
  description = "The EKS cluster this controller manages load balancers for."
  type        = string
}

variable "region" {
  description = "AWS region. Set explicitly so the controller does not have to ask the instance metadata service."
  type        = string
}

variable "vpc_id" {
  description = "The VPC whose subnets the controller may place load balancers in."
  type        = string
}

variable "chart_version" {
  description = "Helm chart version. Must be changed together with the vendored IAM policy and load_balancer_controller_version in the eks module, because all three describe the same controller release."
  type        = string
  default     = "1.14.0"
}
