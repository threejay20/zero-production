variable "name" {
  description = "The cluster name. Karpenter discovers subnets and security groups by matching a tag against this exact value, so it must be the same string the eks module was given."
  type        = string
}

variable "cluster_security_group_id" {
  description = "The security group EKS creates for the cluster. Karpenter attaches it to the nodes it launches, and finds it by the discovery tag this module applies."
  type        = string
}

variable "tags" {
  description = "Tags applied to everything this module creates."
  type        = map(string)
  default     = {}
}
