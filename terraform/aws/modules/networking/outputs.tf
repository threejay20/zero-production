# What this module hands to the layers built on top of it.

output "vpc_id" {
  description = "The VPC, for anything that needs to be placed inside it."
  value       = aws_vpc.this.id
}

output "private_subnet_ids" {
  description = "Private subnets, one per zone. EKS nodes and pods go here."
  value       = aws_subnet.private[*].id
}

output "public_subnet_ids" {
  description = "Public subnets, one per zone. Load balancers go here."
  value       = aws_subnet.public[*].id
}

output "database_subnet_ids" {
  description = "Database subnets, one per zone. The database goes here."
  value       = aws_subnet.database[*].id
}
