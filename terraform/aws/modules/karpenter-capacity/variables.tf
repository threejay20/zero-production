variable "cluster_name" {
  description = "The cluster this capacity belongs to. Written into the tag Karpenter matches when looking for subnets and security groups, so it must equal the value modules/networking and modules/karpenter put on those tags."
  type        = string
}

variable "environment" {
  description = "Stamped onto every instance Karpenter creates. Karpenter builds those machines, not Terraform, so the provider's default_tags never reach them."
  type        = string
}

variable "node_role_name" {
  description = "The role Karpenter attaches to the machines it builds, by name rather than by full identifier. Karpenter creates the instance profile around it itself. Named rather than referenced because modules/eks is in the other Terraform state."
  type        = string
}

variable "node_ami_id" {
  description = "The machine image for new nodes. Read by the caller from the parameter AWS publishes for the recommended image at this cluster's Kubernetes version, so a newly published image appears as a change in the next plan rather than arriving unannounced."
  type        = string
}

variable "node_pools" {
  description = "The pools Karpenter may build from. Karpenter uses the highest weight first and falls back to a lower one when that pool's cpu limit is reached, which is how a baseline of one capacity type and an overflow of another is expressed. One capacity type per pool: a pool offered both would always take the cheaper."
  type = list(object({
    name          = string
    weight        = number
    capacity_type = string
    cpu_limit     = string
  }))

  validation {
    condition     = alltrue([for p in var.node_pools : contains(["on-demand", "spot"], p.capacity_type)])
    error_message = "capacity_type must be either on-demand or spot. Karpenter spells them exactly that way and will not match anything else."
  }

  validation {
    condition     = length(distinct([for p in var.node_pools : p.weight])) == length(var.node_pools)
    error_message = "Each pool needs a different weight. Two pools of equal weight leave the choice between them undefined, which is not something you want decided for you during a shift change."
  }
}

variable "consolidate_after" {
  description = "How long a node must sit empty or underused before Karpenter removes it. The chart default is 0s, which reacts to every momentary lull. Long enough here to ignore a dip inside a shift change."
  type        = string
  default     = "5m"
}

variable "expire_after" {
  description = "Maximum age of a node before it is replaced even though nothing is wrong with it. Thirty days, so no machine in the fleet carries an unexamined kernel or an image that has been superseded for months."
  type        = string
  default     = "720h"
}
