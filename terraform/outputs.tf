output "windows_server_public_ip" {
  description = "Public IP address of the Windows Server 2025 instance"
  value       = aws_eip.windows_server.public_ip
}

output "windows_server_private_ip" {
  description = "Private IP address of the Windows Server 2025 instance"
  value       = aws_instance.windows_server.private_ip
}

output "windows_server_instance_id" {
  description = "EC2 Instance ID of the Windows Server"
  value       = aws_instance.windows_server.id
}

output "windows_server_ami_id" {
  description = "AMI ID used for the Windows Server instance"
  value       = data.aws_ami.windows_server_2025.id
}

output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.migration.id
}

output "public_subnet_ids" {
  description = "Public subnet IDs"
  value       = aws_subnet.public[*].id
}

output "private_subnet_ids" {
  description = "Private subnet IDs"
  value       = aws_subnet.private[*].id
}

output "security_group_id" {
  description = "Windows Server security group ID"
  value       = aws_security_group.windows_server.id
}

output "iam_role_arn" {
  description = "IAM Role ARN for the Windows Server EC2 instance"
  value       = aws_iam_role.windows_server.arn
}

output "data_volume_id" {
  description = "EBS data volume ID"
  value       = aws_ebs_volume.data.id
}

output "rdp_connection_command" {
  description = "Command to connect via RDP"
  value       = "mstsc /v:${aws_eip.windows_server.public_ip}"
  sensitive   = false
}

output "ssm_session_command" {
  description = "AWS CLI command to start SSM session"
  value       = "aws ssm start-session --target ${aws_instance.windows_server.id} --region ${var.region}"
}
