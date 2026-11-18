# The dials on the EKS module. The control plane is run by AWS. The workers
# are ours, and most of these dials are about them.

variable "name" {
  description = "Cluster name and prefix for related resources, for example kavira-production."
  type        = string
}

variable "kubernetes_version" {
  description = "Kubernetes version for the control plane, for example 1.36."
  type        = string
}

variable "subnet_ids" {
  description = "Private subnets for the control plane's network interfaces and the workers. One per zone."
  type        = list(string)
}

variable "node_instance_type" {
  description = "Size of each worker machine."
  type        = string
  default     = "t3.large"
}

variable "node_min_size" {
  description = "Fewest workers that always run. Production needs at least one per zone."
  type        = number

  validation {
    condition     = var.node_min_size >= 1
    error_message = "node_min_size must be at least 1."
  }
}

variable "node_max_size" {
  description = "Most workers that can run. Should be at least as large as node_min_size."
  type        = number

  validation {
    condition     = var.node_max_size >= var.node_min_size
    error_message = "node_max_size must be at least as large as node_min_size."
  }
}

variable "api_public_access_cidrs" {
  description = "Address ranges allowed to reach the public API endpoint. No default, so opening it to everyone has to be typed on purpose."
  type        = list(string)
}

variable "tags" {
  description = "Extra tags added to every resource."
  type        = map(string)
  default     = {}
}

variable "load_balancer_controller_version" {
  description = "Controller release whose published permission list is vendored in policies/. Change this and the JSON file together."
  type        = string
  default     = "v2.14.1"
}