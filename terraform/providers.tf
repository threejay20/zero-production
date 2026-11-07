terraform {
  required_version = ">= 1.10"

  # State lives in S3 rather than on this laptop. A state file on one disk is a
  # single point of failure, and it cannot live in the cluster it describes,
  # because the moment you need it most is the moment the cluster is gone.
  #
  # The bucket is created by hand, not by Terraform, because Terraform would
  # need somewhere to record that it had created it. See ADR-0018.
  backend "s3" {
    bucket       = "zp-terraform-state-kavira"
    key          = "lab/terraform.tfstate"
    region       = "ap-southeast-1"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.0"
    }
  }
}

provider "kubernetes" {
  config_path = "~/.kube/config"
}

provider "helm" {
  kubernetes = {
    config_path = "~/.kube/config"
  }
}