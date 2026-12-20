# Uses a mock AWS provider, so these tests need no AWS account and create nothing.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ebs_volume" {
    defaults = { id = "vol-0123456789abcdef0", availability_zone = "us-east-1b" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-cloudfront" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z0000000000000000TEST", arn = "arn:aws:route53:::hostedzone/Z0000000000000000TEST" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [{
        domain_name           = "cis64.keytouch.me"
        resource_record_name  = "_abc.cis64.keytouch.me."
        resource_record_type  = "CNAME"
        resource_record_value = "_xyz.acm-validations.aws."
      }]
    }
  }
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000" }
  }
  mock_resource "aws_cloudfront_function" {
    defaults = { arn = "arn:aws:cloudfront::123456789012:function/ucertify-ws22-cis64-paths" }
  }
  # The schedule checks that its role is a real ARN.
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock-role" }
  }
}

run "defaults_are_safe" {
  command = plan

  assert {
    condition     = length([for r in aws_security_group.servers.ingress : r if length(coalesce(r.cidr_blocks, [])) > 0]) == 0
    error_message = "By default, nothing on the internet may connect to the domain servers."
  }

  assert {
    condition = alltrue([for i in concat([aws_instance.dc], aws_instance.member, values(aws_instance.web)) :
    i.metadata_options[0].http_tokens == "required" && i.root_block_device[0].encrypted])
    error_message = "Every server needs IMDSv2 and an encrypted disk."
  }

  assert {
    condition     = length(aws_instance.member) == 1 && length(aws_instance.web) == 1 && toset(keys(aws_ec2_instance_state.server)) == toset(["web"])
    error_message = "The default lab has three servers. The schedule controls the domain servers; Terraform controls the web server."
  }

  assert {
    condition     = alltrue([for p in aws_ssm_parameter.password : p.type == "SecureString"]) && length(aws_ssm_parameter.password) == 4
    error_message = "All four passwords must be encrypted."
  }
}

run "each_server_reads_only_its_own_passwords" {
  command = plan

  assert {
    condition = toset(jsondecode(aws_iam_role_policy.server["member"].policy).Statement[1].Resource) == toset([
      "arn:aws:ssm:us-east-1:123456789012:parameter/ucertify-ws22/member-admin",
      "arn:aws:ssm:us-east-1:123456789012:parameter/ucertify-ws22/domain-join",
    ])
    error_message = "The member server must not read the domain administrator or DSRM password."
  }

  assert {
    condition = alltrue(flatten([for p in aws_iam_role_policy.server : [for s in jsondecode(p.policy).Statement :
      s.Resource != "*" || !anytrue([for a in flatten([s.Action]) : strcontains(a, "GetParameter")])
    ]]))
    error_message = "No server may read every parameter."
  }
}

run "setup_scripts_use_the_settings" {
  command = plan

  variables {
    domain_name  = "lab.internal"
    netbios_name = "LAB"
  }

  assert {
    condition     = strcontains(aws_instance.dc.user_data, "'lab.internal'") && strcontains(aws_instance.dc.user_data, "\"/ucertify-ws22/$Name\"")
    error_message = "The DC script must use the domain and the password path."
  }

  assert {
    condition     = strcontains(aws_instance.dc.user_data, "-IPAddress '10.20.0.2'")
    error_message = "DC01 must send outside lookups to the VPC's DNS server."
  }

  assert {
    condition     = strcontains(aws_instance.member[0].user_data, "'LAB\\labjoin'") && strcontains(aws_instance.member[0].user_data, "'10.20.1.10'")
    error_message = "The member script must use the join account and DC01's address."
  }

  assert {
    condition = alltrue([for i in concat([aws_instance.dc], aws_instance.member) :
    strcontains(i.user_data, "<persist>true</persist>") && !strcontains(i.user_data, "FromBase64String")])
    error_message = "Scripts must run again after a restart and must not contain passwords."
  }

  assert {
    condition     = strcontains(aws_instance.dc.user_data, "Refusing to re-enable it") && !strcontains(aws_instance.dc.user_data, "Enable-ADAccount")
    error_message = "DC01 must not silently re-enable a disabled domain-join account."
  }
}

run "public_site_is_isolated" {
  command = plan

  variables {
    admin_cidr = "203.0.113.25/32"
  }

  assert {
    condition = [for r in aws_security_group.web["web"].ingress :
      [r.from_port, r.to_port, length(coalesce(r.cidr_blocks, [])), tolist(r.prefix_list_ids)[0], r.self == true]
    ] == [[80, 80, 0, "pl-cloudfront", false]]
    error_message = "Only CloudFront may connect to the web server, and only on port 80, in this group (the CloudFront list nearly fills a group)."
  }

  assert {
    condition     = length(jsondecode(aws_iam_role_policy.server["web"].policy).Statement) == 1 && !strcontains(aws_iam_role_policy.server["web"].policy, "GetParameter")
    error_message = "The web server must not read any passwords."
  }

  assert {
    condition     = aws_cloudfront_distribution.site["web"].default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    error_message = "Visitors must use HTTPS."
  }

  assert {
    condition     = length(aws_instance.web["web"].user_data) < 16000 && strcontains(aws_instance.web["web"].user_data, local.site_files)
    error_message = "The startup script must include the site and stay under 16,000 bytes."
  }

  assert {
    condition     = !strcontains(aws_instance.web["web"].user_data, "Get-SSMParameter")
    error_message = "The web server's startup script must not read passwords."
  }
}

run "database_is_separate" {
  command = plan

  assert {
    condition     = aws_volume_attachment.site["web"].volume_id == "vol-0123456789abcdef0" && aws_volume_attachment.site["web"].stop_instance_before_detaching
    error_message = "The lab must connect the saved disk, and stop the server before disconnecting it."
  }

  assert {
    condition     = aws_subnet.public.availability_zone == "us-east-1b"
    error_message = "The lab must use the same zone as the saved disk."
  }

  assert {
    condition     = strcontains(aws_instance.web["web"].user_data, "-VolumeId 'vol-0123456789abcdef0'")
    error_message = "Setup must use the exact disk ID."
  }
}

run "site_changes_replace_only_the_web_server" {
  command = plan

  assert {
    condition     = aws_instance.web["web"].user_data_replace_on_change && aws_instance.dc.user_data_replace_on_change != true
    error_message = "Site changes must replace WEB01. Setup changes must not replace the domain controller."
  }
}

run "rejects_regions_outside_the_us" {
  command = plan

  variables {
    aws_region = "eu-west-1"
  }

  expect_failures = [var.aws_region]
}

run "one_rdp_address_is_allowed" {
  command = plan

  variables {
    admin_cidr = "203.0.113.25/32"
  }

  assert {
    condition = [for r in aws_security_group.servers.ingress : [r.from_port, r.cidr_blocks] if length(coalesce(r.cidr_blocks, [])) > 0] == [
      [3389, tolist(["203.0.113.25/32"])]
    ]
    error_message = "Only RDP from the approved address may be open."
  }
}

run "server_core_dc_only_and_stopped" {
  command = plan

  variables {
    create_member_server  = false
    create_public_site    = false
    member_server_edition = "Core"
    power_state           = "stopped"
    schedule_enabled      = false
  }

  assert {
    condition     = length(aws_instance.member) == 0 && length(aws_instance.web) == 0 && !contains(keys(aws_iam_role.server), "web") && output.site_url == null && aws_ec2_instance_state.server["dc"].state == "stopped"
    error_message = "The lab must support a DC on its own and stopped servers."
  }
}

run "rejects_rdp_from_anywhere" {
  command = plan

  variables {
    admin_cidr = "0.0.0.0/0"
  }

  expect_failures = [var.admin_cidr]
}

run "rejects_unsafe_or_invalid_settings" {
  command = plan

  variables {
    domain_name           = "corp'; whoami; '"
    netbios_name          = "THIS-NAME-IS-TOO-LONG"
    name_prefix           = "ssm-lab"
    subnet_cidr           = "10.20.0.0/16"
    member_server_edition = "Nano"
    power_state           = "deleted"
  }

  expect_failures = [
    var.domain_name,
    var.netbios_name,
    var.name_prefix,
    var.subnet_cidr,
    var.member_server_edition,
    var.power_state,
  ]
}

run "default_domain_works_with_windows_dns" {
  command = plan

  assert {
    condition     = var.domain_name == "corp.internal"
    error_message = "The default domain must be one that Windows DNS accepts."
  }
}

run "rejects_example_domains" {
  command = plan

  variables {
    domain_name = "corp.example"
  }

  expect_failures = [var.domain_name]
}

run "rejects_subnet_outside_vpc" {
  command = plan

  variables {
    subnet_cidr                  = "10.99.1.0/24"
    domain_controller_private_ip = "10.99.1.10"
    member_server_private_ip     = "10.99.1.20"
  }

  expect_failures = [aws_subnet.public]
}

run "ignores_unused_member_address" {
  command = plan

  variables {
    create_member_server     = false
    member_server_private_ip = "10.20.1.10"
  }

  assert {
    condition     = length(aws_instance.member) == 0
    error_message = "MEMBER01 must not be created."
  }
}

run "rejects_reserved_server_address" {
  command = plan

  variables {
    domain_controller_private_ip = "10.20.1.2"
  }

  expect_failures = [aws_instance.dc]
}

run "site_uses_cloudfront_name_by_default" {
  command = plan

  assert {
    condition     = length(aws_cloudfront_distribution.site["web"].aliases) == 0 && aws_cloudfront_distribution.site["web"].viewer_certificate[0].cloudfront_default_certificate
    error_message = "Without a custom name, the site uses CloudFront's own address and certificate."
  }
}

run "site_can_use_a_custom_name" {
  command = plan

  variables {
    site_domain_name     = "alerts.be-fierce.com"
    site_certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
  }

  assert {
    condition     = aws_cloudfront_distribution.site["web"].aliases == toset(["alerts.be-fierce.com"])
    error_message = "The custom name must be an alternate domain name."
  }

  assert {
    condition     = aws_cloudfront_distribution.site["web"].viewer_certificate[0].acm_certificate_arn == "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000000"
    error_message = "A custom name needs its own certificate."
  }

  assert {
    condition     = aws_cloudfront_distribution.site["web"].viewer_certificate[0].ssl_support_method == "sni-only"
    error_message = "A custom certificate must use SNI, which costs nothing extra."
  }

  assert {
    condition     = aws_cloudfront_distribution.site["web"].viewer_certificate[0].minimum_protocol_version == "TLSv1.2_2021"
    error_message = "A custom name must require TLS 1.2 or later."
  }
}

run "name_and_certificate_go_together" {
  command = plan

  variables {
    site_domain_name = "alerts.be-fierce.com"
  }

  expect_failures = [var.site_certificate_arn]
}

run "schedule_runs_only_the_domain_servers_by_default" {
  # Instance IDs exist only after an apply. The mock provider creates nothing.
  command = apply

  assert {
    condition     = toset(keys(aws_scheduler_schedule.lab)) == toset(["start", "stop"]) && aws_scheduler_schedule.lab["start"].schedule_expression_timezone == "America/Boise"
    error_message = "The default lab starts and stops on a schedule in Boise time."
  }

  assert {
    condition     = toset(keys(local.scheduled_servers)) == toset(["dc", "member"])
    error_message = "By default the schedule must leave the public web server running."
  }

  assert {
    condition = alltrue([for s in aws_scheduler_schedule.lab :
    endswith(s.target[0].arn, "Instances") && length(jsondecode(s.target[0].input).InstanceIds) == 2])
    error_message = "Each schedule must start or stop exactly the two domain servers."
  }
}

run "schedule_role_can_only_start_and_stop_lab_servers" {
  command = apply

  assert {
    condition = (
      toset(jsondecode(aws_iam_role_policy.scheduler[0].policy).Statement[0].Action) == toset(["ec2:StartInstances", "ec2:StopInstances"]) &&
      alltrue([for r in jsondecode(aws_iam_role_policy.scheduler[0].policy).Statement[0].Resource : r != "*" && strcontains(r, ":instance/")])
    )
    error_message = "The schedule may only start and stop the lab's own servers."
  }

  assert {
    condition     = jsondecode(aws_iam_role.scheduler[0].assume_role_policy).Statement[0].Condition.StringEquals["aws:SourceAccount"] == "123456789012"
    error_message = "Only this account's schedules may use the role."
  }
}

run "schedule_can_include_the_web_server" {
  command = plan

  variables {
    schedule_web_server = true
  }

  assert {
    condition     = toset(keys(local.scheduled_servers)) == toset(["dc", "member", "web"]) && length(aws_ec2_instance_state.server) == 0
    error_message = "With schedule_web_server, the schedule controls all three servers."
  }
}

run "schedule_can_be_turned_off" {
  command = plan

  variables {
    schedule_enabled = false
  }

  assert {
    condition     = length(aws_scheduler_schedule.lab) == 0 && length(aws_iam_role.scheduler) == 0 && length(aws_ec2_instance_state.server) == 3
    error_message = "Without the schedule, Terraform controls all three servers and creates no schedule."
  }
}

run "lower_cost_defaults" {
  command = plan

  assert {
    condition = (
      aws_instance.dc.instance_type == "t3a.medium" && aws_instance.member[0].instance_type == "t3a.medium" &&
      aws_instance.web["web"].instance_type == "t3a.small" &&
      alltrue([for i in concat([aws_instance.dc], aws_instance.member, values(aws_instance.web)) : i.root_block_device[0].volume_size == 40])
    )
    error_message = "The default servers and disks must use the lower-cost sizes."
  }
}

run "rejects_bad_schedule_and_disk_settings" {
  command = plan

  variables {
    schedule_start      = "every morning"
    schedule_stop       = "rate(1 hour)"
    root_volume_size_gb = 20
  }

  expect_failures = [
    var.schedule_start,
    var.schedule_stop,
    var.root_volume_size_gb,
  ]
}

run "cis64_subsite_is_https_and_narrow" {
  command = plan

  assert {
    condition     = one([for o in aws_cloudfront_distribution.cis64["web"].origin : o.custom_origin_config[0].origin_protocol_policy]) == "https-only"
    error_message = "CloudFront must reach WEB01 over HTTPS for the CIS 64 subsite, which has sign-ins."
  }

  assert {
    condition = [for r in aws_security_group.cis64_https["web"].ingress :
      [r.from_port, r.to_port, length(coalesce(r.cidr_blocks, [])), tolist(r.prefix_list_ids)[0]]
    ] == [[443, 443, 0, "pl-cloudfront"]]
    error_message = "Only CloudFront may reach WEB01 on 443, in a separate group."
  }

  assert {
    condition = (
      jsondecode(aws_iam_role_policy.cis64["web"].policy).Statement[0].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsNormalizedRecordNames"] == ["_acme-challenge.cis64-origin.keytouch.me"]
      && jsondecode(aws_iam_role_policy.cis64["web"].policy).Statement[3].Condition.StringEquals["ses:FromAddress"] == "alerts@be-fierce.com"
    )
    error_message = "WEB01 may change only its certificate's TXT record and send only as alerts@be-fierce.com."
  }

  assert {
    condition     = output.cis64_url == "https://cis64.keytouch.me/cis64/"
    error_message = "The subsite address is cis64.keytouch.me/cis64/."
  }
}

run "cis64_subsite_can_be_left_out" {
  command = plan

  variables {
    cis64_domain_name = null
  }

  assert {
    condition     = length(aws_cloudfront_distribution.cis64) == 0 && length(aws_iam_role_policy.cis64) == 0 && length(aws_security_group.cis64_https) == 0 && output.cis64_url == null
    error_message = "With no name, nothing for the CIS 64 subsite is created."
  }
}
