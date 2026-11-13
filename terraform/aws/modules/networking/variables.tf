# The dials on the networking module. Everything that differs between
# environments is here. Everything they share is in main.tf.

variable "name" {
  description = "Prefix for every resource name and tag, for example kavira-production."
  type        = string
}

variable "vpc_cidr" {
  description = "Address range for the VPC. Cannot be changed after creation."
  type        = string

  # AWS allows /16 at most. We require exactly /16 so the subnet arithmetic in
  # main.tf holds for every environment.
  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && endswith(var.vpc_cidr, "/16")
    error_message = "vpc_cidr must be a valid /16 range, for example 10.20.0.0/16."
  }
}

variable "az_count" {
  description = "How many availability zones get subnets. Subnets are free."
  type        = number

  # Two is the floor because an RDS subnet group must span two zones.
  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "tags" {
  description = "Extra tags added to every resource."
  type        = map(string)
  default     = {}
}

variable "nat_gateway_count" {
  description = "How many NAT gateways to create. Typically one per availability zone."
  type        = number

  validation {
    condition     = var.nat_gateway_count >= 1 && var.nat_gateway_count <= var.az_count
    error_message = "nat_gateway_count must be between 1 and the number of availability zones."
  }
}