# Starts and stops the domain servers on a schedule, so the lab costs money only during study
# hours. AWS EventBridge Scheduler calls EC2 directly; nothing runs on a server.
# A schedule costs nothing at this size (the first 14 million runs a month are free).

locals {
  scheduled_instance_arns = [
    for id in values(local.scheduled_servers) :
    "arn:${data.aws_partition.current.partition}:ec2:${var.aws_region}:${data.aws_caller_identity.current.account_id}:instance/${id}"
  ]

  # One start and one stop. MEMBER01 waits for DC01 on its own, so both can start at once.
  schedule_actions = length(local.scheduled_servers) == 0 ? {} : {
    start = { expression = var.schedule_start, action = "startInstances" }
    stop  = { expression = var.schedule_stop, action = "stopInstances" }
  }
}

resource "aws_iam_role" "scheduler" {
  count = length(local.scheduled_servers) == 0 ? 0 : 1

  name = "${var.name_prefix}-scheduler-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

# The schedule can start and stop only this lab's scheduled servers, nothing else.
resource "aws_iam_role_policy" "scheduler" {
  count = length(local.scheduled_servers) == 0 ? 0 : 1

  name = "start-and-stop-lab-servers"
  role = aws_iam_role.scheduler[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "StartStopLabServers"
      Effect   = "Allow"
      Action   = ["ec2:StartInstances", "ec2:StopInstances"]
      Resource = local.scheduled_instance_arns
    }]
  })
}

resource "aws_scheduler_schedule" "lab" {
  for_each = local.schedule_actions

  name                         = "${var.name_prefix}-${each.key}"
  description                  = "${title(each.key)} the Windows Server 2022 lab servers."
  schedule_expression          = each.value.expression
  schedule_expression_timezone = var.schedule_timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${data.aws_partition.current.partition}:scheduler:::aws-sdk:ec2:${each.value.action}"
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({ InstanceIds = values(local.scheduled_servers) })

    retry_policy {
      maximum_event_age_in_seconds = 3600
      maximum_retry_attempts       = 3
    }
  }

  depends_on = [aws_iam_role_policy.scheduler]
}
