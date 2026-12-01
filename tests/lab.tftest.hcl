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
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
}

run "defaults_are_safe" {
  command = plan

  assert {
    condition     = length([for r in aws_security_group.servers.ingress : r if length(coalesce(r.cidr_blocks, [])) > 0]) == 0
    error_message = "By default, nothing on the internet may connect to the servers."
  }

  assert {
    condition = alltrue([for i in concat([aws_instance.dc], aws_instance.member) :
    i.metadata_options[0].http_tokens == "required" && i.root_block_device[0].encrypted])
    error_message = "Every server needs IMDSv2 and an encrypted disk."
  }

  assert {
    condition     = length(aws_instance.member) == 1 && length(aws_ec2_instance_state.server) == 2
    error_message = "The default lab has two servers."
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
    domain_name  = "lab.example"
    netbios_name = "LAB"
  }

  assert {
    condition     = strcontains(aws_instance.dc.user_data, "'lab.example'") && strcontains(aws_instance.dc.user_data, "\"/ucertify-ws22/$Name\"")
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
    member_server_edition = "Core"
    power_state           = "stopped"
  }

  assert {
    condition     = length(aws_instance.member) == 0 && aws_ec2_instance_state.server["dc"].state == "stopped"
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

run "rejects_reserved_server_address" {
  command = plan

  variables {
    domain_controller_private_ip = "10.20.1.2"
  }

  expect_failures = [aws_instance.dc]
}
