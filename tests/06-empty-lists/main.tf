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

variable "vpc_id" {
  type = string
}

resource "aws_security_group" "lab" {
  name   = "sgx-lab-06-empty-lists"
  vpc_id = var.vpc_id
}

output "sg_id" {
  value = aws_security_group.lab.id
}

resource "aws_vpc_security_group_rules_exclusive" "lab" {
  security_group_id = aws_security_group.lab.id
  ingress_rule_ids  = []
  egress_rule_ids   = []
}
