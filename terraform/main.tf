/*
  viqu-infra-windows-migration-poc — Terraform
  AWS Infrastructure for Windows Server Hybrid Migration Demo

  Provisions:
  - VPC with public/private subnets
  - Windows Server 2025 EC2 instance
  - EBS volumes (OS + Data)
  - IAM role with SSM + AD join policies
  - Security Groups (RDP, WinRM, AD ports)
  - Key Pair
*/

terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.5"
    }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = "viqu-windows-migration"
      Environment = var.environment
      ManagedBy   = "Terraform"
      Owner       = "saikiran-variganti"
    }
  }
}

# ─── Data Sources ─────────────────────────────────────────────────────────────

data "aws_availability_zones" "available" {
  state = "available"
}

# Windows Server 2025 AMI (eu-west-2)
data "aws_ami" "windows_server_2025" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["Windows_Server-2025-English-Full-Base-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# ─── Networking ───────────────────────────────────────────────────────────────

resource "aws_vpc" "migration" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project_name}-vpc" }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.migration.id
  tags   = { Name = "${var.project_name}-igw" }
}

resource "aws_subnet" "public" {
  count             = 2
  vpc_id            = aws_vpc.migration.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index)
  availability_zone = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = { Name = "${var.project_name}-public-${count.index + 1}" }
}

resource "aws_subnet" "private" {
  count             = 2
  vpc_id            = aws_vpc.migration.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, count.index + 10)
  availability_zone = data.aws_availability_zones.available.names[count.index]

  tags = { Name = "${var.project_name}-private-${count.index + 1}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.migration.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = { Name = "${var.project_name}-public-rt" }
}

resource "aws_route_table_association" "public" {
  count          = 2
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ─── Security Groups ──────────────────────────────────────────────────────────

resource "aws_security_group" "windows_server" {
  name        = "${var.project_name}-windows-sg"
  description = "Security group for Windows Server migration demo"
  vpc_id      = aws_vpc.migration.id

  ingress {
    description = "RDP access"
    from_port   = 3389
    to_port     = 3389
    protocol    = "tcp"
    cidr_blocks = var.allowed_rdp_cidrs
  }

  ingress {
    description = "WinRM HTTP"
    from_port   = 5985
    to_port     = 5985
    protocol    = "tcp"
    cidr_blocks = var.allowed_rdp_cidrs
  }

  ingress {
    description = "WinRM HTTPS"
    from_port   = 5986
    to_port     = 5986
    protocol    = "tcp"
    cidr_blocks = var.allowed_rdp_cidrs
  }

  ingress {
    description = "LDAP"
    from_port   = 389
    to_port     = 389
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "LDAPS"
    from_port   = 636
    to_port     = 636
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "Kerberos"
    from_port   = 88
    to_port     = 88
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "DNS"
    from_port   = 53
    to_port     = 53
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "DNS UDP"
    from_port   = 53
    to_port     = 53
    protocol    = "udp"
    cidr_blocks = [var.vpc_cidr]
  }

  ingress {
    description = "SMB"
    from_port   = 445
    to_port     = 445
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project_name}-windows-sg" }
}

# ─── IAM Role ─────────────────────────────────────────────────────────────────

resource "aws_iam_role" "windows_server" {
  name = "${var.project_name}-windows-ec2-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action    = "sts:AssumeRole"
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.windows_server.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cloudwatch" {
  role       = aws_iam_role.windows_server.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

resource "aws_iam_instance_profile" "windows_server" {
  name = "${var.project_name}-windows-instance-profile"
  role = aws_iam_role.windows_server.name
}

# ─── Key Pair ─────────────────────────────────────────────────────────────────

resource "aws_key_pair" "migration" {
  key_name   = "${var.project_name}-key"
  public_key = var.ssh_public_key

  tags = { Name = "${var.project_name}-key" }
}

# ─── EC2 — Windows Server 2025 ────────────────────────────────────────────────

resource "aws_instance" "windows_server" {
  ami                    = data.aws_ami.windows_server_2025.id
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public[0].id
  key_name               = aws_key_pair.migration.key_name
  vpc_security_group_ids = [aws_security_group.windows_server.id]
  iam_instance_profile   = aws_iam_instance_profile.windows_server.name

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.os_disk_gb
    encrypted             = true
    delete_on_termination = true

    tags = { Name = "${var.project_name}-os-disk" }
  }

  user_data = base64encode(<<-POWERSHELL
    <powershell>
    # Set time zone
    Set-TimeZone -Id "GMT Standard Time"

    # Enable WinRM
    Enable-PSRemoting -Force
    Set-Item WSMan:\localhost\Client\TrustedHosts -Value "*" -Force
    winrm set winrm/config/service/auth '@{Basic="true"}'
    winrm set winrm/config/service '@{AllowUnencrypted="true"}'

    # Enable RDP
    Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' `
      -Name "fDenyTSConnections" -Value 0
    Enable-NetFirewallRule -DisplayGroup "Remote Desktop"

    # Install AD tools
    Add-WindowsFeature -Name "RSAT-AD-PowerShell","RSAT-AD-AdminCenter","RSAT-DNS-Server","RSAT-DHCP" -IncludeManagementTools

    # Tag instance with migration info
    $instanceId = (Invoke-RestMethod -Uri "http://169.254.169.254/latest/meta-data/instance-id")
    Write-EventLog -LogName Application -Source "MigrationBootstrap" `
      -EventId 1001 -EntryType Information `
      -Message "Windows Server migration node $instanceId bootstrapped successfully."
    </powershell>
  POWERSHELL
  )

  tags = { Name = "${var.project_name}-windows-server-2025" }

  lifecycle {
    ignore_changes = [ami, user_data]
  }
}

# ─── Additional EBS (Data Volume) ─────────────────────────────────────────────

resource "aws_ebs_volume" "data" {
  availability_zone = aws_instance.windows_server.availability_zone
  size              = var.data_disk_gb
  type              = "gp3"
  encrypted         = true

  tags = { Name = "${var.project_name}-data-disk" }
}

resource "aws_volume_attachment" "data" {
  device_name  = "/dev/xvdf"
  volume_id    = aws_ebs_volume.data.id
  instance_id  = aws_instance.windows_server.id
  force_detach = true
}

# ─── Elastic IP ───────────────────────────────────────────────────────────────

resource "aws_eip" "windows_server" {
  instance = aws_instance.windows_server.id
  domain   = "vpc"

  tags = { Name = "${var.project_name}-eip" }
}
