# Development environment. Calls the networking and EKS modules with
# development's settings. Planned against the real account, never applied.
#
# No backend block yet: nothing is applied, so there is no state to store.
# If this were ever built, its state would live at
# aws/development/terraform.tfstate in the state bucket.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  # Kavira's customers are in US Pacific and Central time.
  region = "us-west-2"

  # Stamped on every resource automatically.
  default_tags {
    tags = {
      Project     = "zero-production"
      Environment = "development"
      ManagedBy   = "terraform"
    }
  }
}

module "networking" {
  source = "../../modules/networking"

  name              = "kavira-development"
  vpc_cidr          = "10.40.0.0/16"
  az_count          = 2
  nat_gateway_count = 1
}

module "eks" {
  source = "../../modules/eks"

  name               = "kavira-development"
  kubernetes_version = "1.36"

  # The cluster goes in the private subnets the network module built.
  subnet_ids = module.networking.private_subnet_ids

  # This group no longer runs the application. Karpenter creates nodes for that.
  # What is left here is the platform's own components, which have to exist
  # before Karpenter can do anything: Karpenter itself, CoreDNS and the load
  # balancer controller. See ADR-0024.
  #
  # One node, accepting that losing it strands this cluster until someone
  # rebuilds the node group by hand. That is a deliberate trade for a
  # development cluster nothing depends on. Production is sized differently and
  # the reasoning is recorded there.
  node_min_size = 1
  node_max_size = 2


  # Placeholder for corporate office or VPN egress CIDR (203.0.113.0/24 is a TEST-3 documentation network reserved worldwide)

  api_public_access_cidrs = ["203.0.113.0/24"]
}

module "database" {
  source = "../../modules/database"

  name   = "kavira-development"
  vpc_id = module.networking.vpc_id

  # The walled-off subnets built for exactly this.
  subnet_ids = module.networking.database_subnet_ids

  # Only the cluster's workers may connect.
  allowed_security_group_id = module.eks.cluster_security_group_id

  engine_version        = "18.3"
  multi_az              = false
  backup_retention_days = 2
}

module "karpenter" {
  source = "../../modules/karpenter"

  name = "kavira-development"

  # Same text as name, but arriving as a reference, so that Terraform will not
  # try to bind the controller's identity before the cluster exists.
  cluster_name = module.eks.cluster_name

  # Written into the controller's permission lists, which bound nearly every
  # action to one region. Repeated here rather than read from the provider,
  # because a module cannot see the provider's own settings.
  region = "us-west-2"

  cluster_security_group_id = module.eks.cluster_security_group_id

  # The only role Karpenter may hand to a machine it starts.
  node_role_arn = module.eks.node_role_arn
}