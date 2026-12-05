# EVA production host on AWS sa-east-1 — see docs/infra/migracao-aws.md.
# Owner runs this with their own credentials; nothing here is applied by CI.
#
#   mkdir eva-aws && cp eva-aws.tf eva-aws-cloud-init.yaml eva-aws && cd eva-aws
#   terraform init
#   terraform plan  -var 'deploy_public_key=ssh-ed25519 AAAA... eva-vps-deploy' -var 'alert_email=voce@exemplo.com'
#   terraform apply -var ...   (same vars)
#
# Idempotent: re-running apply converges; user_data changes do NOT replace the instance
# (lifecycle.ignore_changes) so a running production host is never recreated by accident.

terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
  }
}

variable "region" {
  type    = string
  default = "sa-east-1"
}

variable "instance_type" {
  type        = string
  default     = "t4g.medium" # 2 vCPU / 4 GiB arm64. x86 fallback: t3a.medium (+ change ami_ssm_parameter).
  description = "EC2 size."
}

variable "ami_ssm_parameter" {
  type    = string
  default = "/aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id"
}

variable "root_volume_gb" {
  type    = number
  default = 40
}

variable "deploy_public_key" {
  type        = string
  description = "Public half of the key already stored in the GitHub secret VPS_DEPLOY_KEY."
}

variable "ssh_allowed_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"] # GitHub-hosted runners have no fixed IP; key-only + fail2ban.
  description = "Who may reach port 22."
}

variable "acme_email" {
  type    = string
  default = "ti@yattatecnologia.com"
}

variable "test_host" {
  type        = string
  default     = "aws-crm.yattatecnologia.com"
  description = "Temporary hostname for smoke tests before the DNS cutover."
}

variable "alert_email" {
  type        = string
  description = "Receives budget and instance-health alerts."
}

variable "monthly_budget_usd" {
  type    = number
  default = 70
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = "eva"
      Env       = "production"
      ManagedBy = "terraform"
    }
  }
}

data "aws_ssm_parameter" "ami" {
  name = var.ami_ssm_parameter
}

data "aws_vpc" "default" {
  default = true
}

data "aws_caller_identity" "current" {}

resource "aws_security_group" "eva" {
  name        = "eva-production"
  description = "EVA production: HTTP/HTTPS public, SSH restricted"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "HTTP (ACME + redirect)"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "HTTPS"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "SSH (deploy workflow)"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = var.ssh_allowed_cidrs
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Session Manager access as an SSH-less break-glass path.
resource "aws_iam_role" "eva" {
  name = "eva-production-ec2"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.eva.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "eva" {
  name = "eva-production-ec2"
  role = aws_iam_role.eva.name
}

resource "aws_instance" "eva" {
  ami                    = data.aws_ssm_parameter.ami.value
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.eva.id]
  iam_instance_profile   = aws_iam_instance_profile.eva.name
  monitoring             = false

  user_data = templatefile("${path.module}/eva-aws-cloud-init.yaml", {
    deploy_public_key = var.deploy_public_key
    acme_email        = var.acme_email
    test_host         = var.test_host
  })

  metadata_options {
    http_tokens   = "required" # IMDSv2 only
    http_endpoint = "enabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_gb
    encrypted             = true
    delete_on_termination = false
    tags                  = { Name = "eva-production-root", Backup = "daily" }
  }

  credit_specification {
    cpu_credits = "unlimited"
  }

  disable_api_termination = true

  tags = { Name = "eva-production" }

  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

resource "aws_eip" "eva" {
  domain   = "vpc"
  instance = aws_instance.eva.id
  tags     = { Name = "eva-production" }
}

# Daily EBS snapshots, 7 kept. The host is almost stateless (data lives in Supabase);
# the snapshot mainly protects runtime.env, scheduler.env, Traefik ACME and release state.
resource "aws_iam_role" "dlm" {
  name = "eva-dlm-lifecycle"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "dlm.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}

resource "aws_dlm_lifecycle_policy" "daily" {
  description        = "EVA daily root volume snapshots"
  execution_role_arn = aws_iam_role.dlm.arn
  state              = "ENABLED"

  policy_details {
    resource_types = ["VOLUME"]
    target_tags    = { Backup = "daily" }

    schedule {
      name      = "daily-7"
      copy_tags = true
      create_rule {
        interval      = 24
        interval_unit = "HOURS"
        times         = ["06:00"] # UTC = 03:00 BRT
      }
      retain_rule {
        count = 7
      }
    }
  }
}

# Alerts: instance health auto-recovery + monthly budget.
resource "aws_sns_topic" "alerts" {
  name = "eva-production-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "system_recover" {
  alarm_name          = "eva-production-system-check"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_System"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  dimensions          = { InstanceId = aws_instance.eva.id }
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:recover", aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "instance_check" {
  alarm_name          = "eva-production-instance-check"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed_Instance"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  dimensions          = { InstanceId = aws_instance.eva.id }
  alarm_actions       = ["arn:aws:automate:${var.region}:ec2:reboot", aws_sns_topic.alerts.arn]
}

resource "aws_budgets_budget" "monthly" {
  name         = "eva-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  # Credits hide the real spend; alert on gross cost.
  cost_types {
    include_credit = false
    include_refund = false
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.alert_email]
  }
}

output "public_ip" {
  value       = aws_eip.eva.public_ip
  description = "New A record for crm/paciente; VPS_HOST secret."
}

output "instance_id" {
  value = aws_instance.eva.id
}

output "known_hosts_hint" {
  value = "ssh-keyscan -t ed25519 ${aws_eip.eva.public_ip} | sed 's/^[^ ]*/eva-production/'  # -> secret VPS_KNOWN_HOSTS"
}
