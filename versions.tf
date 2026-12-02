terraform {
  required_version = ">= 1.11.0"

  # Modules never declare a backend or provider block.

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.44, < 7.0"
    }
  }
}
