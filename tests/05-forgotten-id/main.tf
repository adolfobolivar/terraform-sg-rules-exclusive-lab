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
  name   = "sgx-lab-05-forgotten-id"
  vpc_id = var.vpc_id
}

output "sg_id" {
  value = aws_security_group.lab.id
}

resource "aws_vpc_security_group_ingress_rule" "https" {
  security_group_id = aws_security_group.lab.id
  cidr_ipv4         = "10.99.0.0/16"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.lab.id
  cidr_ipv4         = "10.99.0.0/16"
  from_port         = 443
  to_port           = 443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_ingress_rule" "forgotten" {
  security_group_id = aws_security_group.lab.id
  cidr_ipv4         = "10.99.0.0/16"
  from_port         = 8443
  to_port           = 8443
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_rules_exclusive" "lab" {
  security_group_id = aws_security_group.lab.id
  ingress_rule_ids  = [aws_vpc_security_group_ingress_rule.https.id]
  egress_rule_ids   = [aws_vpc_security_group_egress_rule.https.id]

  # Ordering only: the rule is deliberately missing from the list above.
  depends_on = [aws_vpc_security_group_ingress_rule.forgotten]
}
