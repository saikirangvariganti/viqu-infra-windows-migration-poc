variable "region" {
  description = "AWS region for deployment"
  type        = string
  default     = "eu-west-2"
}

variable "environment" {
  description = "Deployment environment"
  type        = string
  default     = "migration-poc"

  validation {
    condition     = contains(["dev", "staging", "production", "migration-poc"], var.environment)
    error_message = "Environment must be one of: dev, staging, production, migration-poc."
  }
}

variable "project_name" {
  description = "Project name prefix for all resources"
  type        = string
  default     = "viqu-migration"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.10.0.0/16"
}

variable "instance_type" {
  description = "EC2 instance type for the Windows Server"
  type        = string
  default     = "t3.medium"

  validation {
    condition     = can(regex("^(t3|m5|m6i|c5)\\.(medium|large|xlarge|2xlarge)$", var.instance_type))
    error_message = "Instance type must be a t3, m5, m6i, or c5 variant."
  }
}

variable "os_disk_gb" {
  description = "Size of the OS (root) EBS volume in GB"
  type        = number
  default     = 60

  validation {
    condition     = var.os_disk_gb >= 30 && var.os_disk_gb <= 500
    error_message = "OS disk must be between 30 and 500 GB."
  }
}

variable "data_disk_gb" {
  description = "Size of the data EBS volume in GB"
  type        = number
  default     = 100

  validation {
    condition     = var.data_disk_gb >= 20 && var.data_disk_gb <= 2000
    error_message = "Data disk must be between 20 and 2000 GB."
  }
}

variable "allowed_rdp_cidrs" {
  description = "CIDR blocks allowed to access RDP and WinRM"
  type        = list(string)
  default     = ["10.0.0.0/8"]

  validation {
    condition     = length(var.allowed_rdp_cidrs) > 0
    error_message = "At least one RDP CIDR must be specified."
  }
}

variable "ssh_public_key" {
  description = "SSH public key for EC2 key pair"
  type        = string
  default     = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC0placeholder-replace-with-actual-key"
}

variable "ad_domain_name" {
  description = "Active Directory domain FQDN"
  type        = string
  default     = "newdomain.local"
}

variable "enable_cloudwatch" {
  description = "Enable CloudWatch monitoring for the Windows Server"
  type        = bool
  default     = true
}

variable "tags" {
  description = "Additional tags to apply to all resources"
  type        = map(string)
  default     = {}
}
