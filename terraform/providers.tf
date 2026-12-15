terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

variable "aws_region" {
  description = "Región de AWS donde se despliega el API Gateway"
  type        = string
  default     = "us-east-1"
}

provider "aws" {
  region = var.aws_region
}

