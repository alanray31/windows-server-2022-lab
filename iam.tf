data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

locals {
  parameter_arn = "arn:${data.aws_partition.current.partition}:ssm:${var.aws_region}:${data.aws_caller_identity.current.account_id}:parameter${local.parameter_prefix}"

  # Each server can read only the passwords listed for it.
  # The public web server cannot read any.
  server_passwords = merge(
    {
      dc     = ["domain-admin", "dsrm", "domain-join"]
      member = ["member-admin", "domain-join"]
    },
    { for name, _ in local.site : name => [] },
  )
}

resource "aws_iam_role" "server" {
  for_each = local.server_passwords

  name = "${var.name_prefix}-${each.key}-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# This does not use AmazonSSMManagedInstanceCore. That policy lets a server read every
# parameter in the account, including the other server's passwords.
resource "aws_iam_role_policy" "server" {
  for_each = local.server_passwords

  name = "session-manager-and-own-passwords"
  role = aws_iam_role.server[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid    = "SessionManager"
        Effect = "Allow"
        Action = [
          "ssm:UpdateInstanceInformation",
          "ssmmessages:CreateControlChannel",
          "ssmmessages:CreateDataChannel",
          "ssmmessages:OpenControlChannel",
          "ssmmessages:OpenDataChannel",
        ]
        Resource = "*" # These actions do not support specific resources.
      },
      ], length(each.value) == 0 ? [] : [
      {
        Sid      = "OwnPasswords"
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = [for name in each.value : "${local.parameter_arn}/${name}"]
      },
    ])
  })
}

resource "aws_iam_instance_profile" "server" {
  for_each = local.server_passwords

  name = "${var.name_prefix}-${each.key}-profile"
  role = aws_iam_role.server[each.key].name
}
