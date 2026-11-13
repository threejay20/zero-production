# Development environment. Calls the networking module with development's
# settings. This is planned against the real account and never applied.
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