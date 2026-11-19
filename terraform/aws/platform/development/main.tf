# The platform layer for development.
#
# This is a SECOND Terraform configuration, with its own state, applied AFTER
# the environment in terraform/aws/environments/development. It cannot be
# planned before that one is applied, because the data sources below read a
# cluster that would not exist yet. See ADR-0023.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

provider "aws" {
  region = "us-west-2"

  default_tags {
    tags = {
      Project     = "zero-production"
      Environment = "development"
      ManagedBy   = "terraform"
      Layer       = "platform"
    }
  }
}

locals {
  cluster_name = "kavira-development"
  region       = "us-west-2"
}

# Read the cluster rather than create it. This is the join between the two
# layers, and it is by NAME rather than by a Terraform reference, so nothing
# stops this configuration being pointed at the wrong cluster.
data "aws_eks_cluster" "this" {
  name = local.cluster_name
}

# A short-lived token, about fifteen minutes. Long enough for this layer. A
# longer apply would want the exec plugin calling aws eks get-token instead.
data "aws_eks_cluster_auth" "this" {
  name = local.cluster_name
}

provider "helm" {
  kubernetes = {
    host                   = data.aws_eks_cluster.this.endpoint
    cluster_ca_certificate = base64decode(data.aws_eks_cluster.this.certificate_authority[0].data)
    token                  = data.aws_eks_cluster_auth.this.token
  }
}

module "load_balancer_controller" {
  source = "../../modules/load-balancer-controller"

  cluster_name = local.cluster_name
  region       = local.region
  vpc_id       = data.aws_eks_cluster.this.vpc_config[0].vpc_id
}
