# The dials on the database module. AWS runs the machine. We decide the size,
# the rules, and who may connect.

variable "name" {
  description = "Database identifier and prefix for related resources, for example kavira-production."
  type        = string
}

variable "vpc_id" {
  description = "The network the database and its security group live in."
  type        = string
}

variable "subnet_ids" {
  description = "The database subnets. AWS requires at least two, in different zones."
  type        = list(string)
}

variable "allowed_security_group_id" {
  description = "Only things wearing this badge may connect. The EKS workers' security group, not a list of addresses."
  type        = string
}

variable "engine_version" {
  description = "PostgreSQL version, for example 18.3."
  type        = string
}

variable "instance_class" {
  description = "Size of the database machine."
  type        = string
  default     = "db.t4g.micro"
}

variable "allocated_storage" {
  description = "Disk size in gigabytes. AWS will grow this automatically when it fills."
  type        = number
  default     = 20
}

variable "multi_az" {
  description = "Keep a second copy in another zone. Roughly doubles the price. Protects against a failed machine or zone, and not against a mistake."
  type        = bool
}

variable "backup_retention_days" {
  description = "Number of days to retain automated backups."
  type        = number

  validation {
    condition     = var.backup_retention_days >= 1 && var.backup_retention_days <= 35
    error_message = "Backup retention must be between 1 and 35 days. AWS accepts 0, meaning no backups at all, and this platform does not."
  }
}

variable "tags" {
  description = "Extra tags added to every resource."
  type        = map(string)
  default     = {}
}

