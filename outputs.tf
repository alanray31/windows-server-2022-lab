locals {
  tunnel = "aws ssm start-session --region ${var.aws_region} --document-name AWS-StartPortForwardingSession"
}

output "domain_name" {
  description = "Active Directory domain."
  value       = var.domain_name
}

output "domain_controller_id" {
  description = "Instance ID for DC01."
  value       = aws_instance.dc.id
}

output "member_server_id" {
  description = "Instance ID for MEMBER01, or null if it was not created."
  value       = one(aws_instance.member[*].id)
}

output "private_ips" {
  description = "Private address of each server."
  value = merge(
    { DC01 = aws_instance.dc.private_ip },
    { for i in aws_instance.member : "MEMBER01" => i.private_ip },
  )
}

output "rdp_tunnels" {
  description = "Commands that forward RDP to your computer. No inbound ports are needed."
  value = merge(
    { "DC01 (localhost:13389)" = "${local.tunnel} --target ${aws_instance.dc.id} --parameters portNumber=3389,localPortNumber=13389" },
    { for i in aws_instance.member : "MEMBER01 (localhost:13390)" => "${local.tunnel} --target ${i.id} --parameters portNumber=3389,localPortNumber=13390" },
  )
}

output "password_parameters" {
  description = "Names of the encrypted password parameters. This does not show the passwords."
  value       = sort([for p in aws_ssm_parameter.password : p.name])
}

output "region" {
  description = "AWS region for the lab."
  value       = var.aws_region
}

output "power_state" {
  description = "Whether the servers are set to running or stopped."
  value       = var.power_state
}

output "schedule" {
  description = "When the scheduled servers start and stop, or null if there is no schedule."
  value = length(aws_scheduler_schedule.lab) == 0 ? null : {
    servers  = keys(local.scheduled_servers)
    start    = aws_scheduler_schedule.lab["start"].schedule_expression
    stop     = aws_scheduler_schedule.lab["stop"].schedule_expression
    timezone = var.schedule_timezone
  }
}
