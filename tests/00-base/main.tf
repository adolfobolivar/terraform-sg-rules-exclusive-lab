terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
  }
}

provider "aws" {
  region = "us-east-2"
  default_tags {
    tags = { Project = "sg-rules-exclusive-lab" }
  }
}

resource "aws_vpc" "lab" {
  cidr_block = "10.99.0.0/16"
}

output "vpc_id" {
  value = aws_vpc.lab.id
}
