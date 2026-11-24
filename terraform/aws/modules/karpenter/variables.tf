variable "name" {
  description = "The cluster name. Karpenter discovers subnets and security groups by matching a tag against this exact value, so it must be the same string the eks module was given."
  type        = string
}

variable "cluster_name" {
  description = "The same text as name, but passed in as a reference to the eks module's output. The pod identity association uses this one, so that Terraform knows the association cannot be created before the cluster exists. A reference carries build order; a string built from name does not."
  type        = string
}

variable "region" {
  description = "The region this cluster runs in. Written into the controller's permission lists, which bound most actions to one region. Passed in as a plain value rather than read from a data source, because the aws provider's region data source is mid-rename and its attribute names are not settled."
  type        = string
}

variable "cluster_security_group_id" {
  description = "The security group EKS creates for the cluster. Karpenter attaches it to the nodes it launches, and finds it by the discovery tag this module applies."
  type        = string
}

variable "node_role_arn" {
  description = "The role the nodes wear. Karpenter attaches it to every machine it starts, so its permission list allows iam:PassRole for this one ARN and nothing else."
  type        = string
}

variable "tags" {
  description = "Tags applied to everything this module creates."
  type        = map(string)
  default     = {}
}
