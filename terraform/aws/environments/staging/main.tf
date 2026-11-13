# Staging environment. Calls the networking module with staging's
# settings. This is planned against the real account and never applied.
#
# No backend block yet: nothing is applied, so there is no state to store.
# If this were ever built, its state would live at
# aws/staging/terraform.tfstate in the state bucket.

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
      Environment = "staging"
      ManagedBy   = "terraform"
    }
  }
}

module "networking" {
  source = "../../modules/networking"

  name              = "kavira-staging"
  vpc_cidr          = "10.30.0.0/16"
  az_count          = 2
  nat_gateway_count = 1
}