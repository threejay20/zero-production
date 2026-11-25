# Production environment. Calls the networking module with production's
# settings. This is planned against the real account and never applied.
#
# No backend block yet: nothing is applied, so there is no state to store.
# If this were ever built, its state would live at
# aws/production/terraform.tfstate in the state bucket.
#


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
      Environment = "production"
      ManagedBy   = "terraform"
    }
  }
}

module "networking" {
  source = "../../modules/networking"

  name              = "kavira-production"
  vpc_cidr          = "10.20.0.0/16"
  az_count          = 3
  nat_gateway_count = 3
}

module "eks" {
  source = "../../modules/eks"

  name               = "kavira-production"
  kubernetes_version = "1.36"

  # The cluster goes in the private subnets the network module built.
  subnet_ids = module.networking.private_subnet_ids

  # This group no longer runs the application. Karpenter creates nodes for that.
  # What is left here is the platform's own components, which have to exist
  # before Karpenter can do anything: Karpenter itself, CoreDNS and the load
  # balancer controller. See ADR-0024.
  #
  # Three, one per zone. Not because the work needs three machines, it does not,
  # but because this is the only group in the cluster that nothing else can
  # rescue. Karpenter replaces a failed application node; nothing replaces the
  # node Karpenter is running on. Three means losing a whole zone leaves two
  # survivors and the cluster can still heal itself.
  #
  # The maximum of four exists so a replacement can start before a sick machine
  # is removed. It is not headroom for traffic. This group does not grow with
  # load any more.
  node_min_size = 3
  node_max_size = 4

  # Stand-in range reserved for documentation. In a real company this would be
  # the address the VPN or office comes out of.
  api_public_access_cidrs = ["203.0.113.0/24"]
}

module "database" {
  source = "../../modules/database"

  name   = "kavira-production"
  vpc_id = module.networking.vpc_id

  # The walled-off subnets built for exactly this.
  subnet_ids = module.networking.database_subnet_ids

  # Only the cluster's workers may connect.
  allowed_security_group_id = module.eks.cluster_security_group_id

  engine_version = "18.3"

  # Bigger than the other two, because this one serves real customers. A
  # starting point, not a measured figure: the right size comes from watching
  # it under a real shift-change peak.
  instance_class = "db.t4g.medium"

  # A second copy in another zone, so losing a zone does not stop clock-ins.
  multi_az = true

  # Two full payroll cycles plus room to investigate.
  backup_retention_days = 35
}

module "karpenter" {
  source = "../../modules/karpenter"

  name = "kavira-production"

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