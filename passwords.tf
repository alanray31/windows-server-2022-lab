locals {
  parameter_prefix = "/${var.name_prefix}"
  passwords        = toset(["domain-admin", "dsrm", "domain-join", "member-admin"])
}

# Terraform never saves ephemeral values in a plan or state file.
ephemeral "random_password" "lab" {
  for_each = local.passwords

  length           = 24
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  min_upper        = 2
  override_special = "!#%*-_=+"
}

# value_wo is write-only. AWS encrypts each password, and Terraform does not save it.
# Changing value_wo_version would change the stored passwords but not the ones in Windows.
resource "aws_ssm_parameter" "password" {
  for_each = local.passwords

  name             = "${local.parameter_prefix}/${each.key}"
  description      = "Windows lab password: ${each.key}"
  type             = "SecureString"
  value_wo         = ephemeral.random_password.lab[each.key].result
  value_wo_version = 1
}
