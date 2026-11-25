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
      Environment = "production"
      ManagedBy   = "terraform"
      Layer       = "platform"
    }
  }
}

locals {
  cluster_name = "kavira-production"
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

module "karpenter_controller" {
  source = "../../modules/karpenter-controller"

  cluster_name = local.cluster_name

  # Rebuilt from the cluster name rather than read from the module that created
  # it, because that module is in the OTHER Terraform state and this layer
  # cannot reach across. The queue's real name is set in modules/karpenter as
  # "<cluster name>-karpenter"; change it there and this silently stops
  # matching, at which point Karpenter runs with interruption handling quietly
  # disabled. A remote state backend would turn this into a reference. Until
  # there is one, this is a duplicated string and it is written down as such.
  interruption_queue_name = "${local.cluster_name}-karpenter"
}

# The image AWS currently recommends for this cluster's Kubernetes version.
# Read here rather than written down, so that a newly published image shows up
# as a change in the next plan. Reading it does not apply it; applying does.
data "aws_ssm_parameter" "node_ami" {
  name = "/aws/service/eks/optimized-ami/${data.aws_eks_cluster.this.version}/amazon-linux-2023/x86_64/standard/recommended/image_id"
}

module "karpenter_capacity" {
  source = "../../modules/karpenter-capacity"

  cluster_name = local.cluster_name
  environment  = "production"

  # Rebuilt from the cluster name for the same reason as the queue above: the
  # module that created this role is in the other Terraform state.
  node_role_name = "${local.cluster_name}-eks-node"

  node_ami_id = data.aws_ssm_parameter.node_ami.value

  node_pools = [
    # Steady traffic, on machines nobody can take away. The limit here is the
    # dividing line: once it is reached Karpenter falls through to the pool
    # below. Unmeasured, like the node maximum set on 13 November, and the
    # first load test should replace it.
    {
      name          = "baseline"
      weight        = 100
      capacity_type = "on-demand"
      cpu_limit     = "32"
    },
    # The shift-change overflow, on spot. Short-lived by nature, which is both
    # why an interruption matters less here and why the saving is small. Sized
    # for a spike several times the baseline.
    {
      name          = "spike"
      weight        = 10
      capacity_type = "spot"
      cpu_limit     = "256"
    },
  ]

  # Nothing below references the controller, so the order is stated. Without
  # this, Terraform is free to install these objects before the chart that
  # teaches the cluster what they are.
  depends_on = [module.karpenter_controller]
}
