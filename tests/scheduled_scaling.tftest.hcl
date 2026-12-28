mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      id     = "us-east-1"
      region = "us-east-1"
    }
  }

  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
      arn        = "arn:aws:iam::123456789012:user/test"
      user_id    = "test"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition  = "aws"
      dns_suffix = "amazonaws.com"
    }
  }

  mock_data "aws_availability_zones" {
    defaults = {
      names = ["us-east-1a", "us-east-1b"]
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/test"
    }
  }

  mock_resource "aws_cloudwatch_event_rule" {
    defaults = {
      arn = "arn:aws:events:us-east-1:123456789012:rule/primary-01234567-scaler-schedule"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:us-east-1:123456789012:function:standby-01234567-scaler"
    }
  }

  mock_resource "aws_ssm_parameter" {
    defaults = {
      arn = "arn:aws:ssm:us-east-1:123456789012:parameter/test"
    }
  }

  # Targeting the schedules still builds the launch template, whose instance
  # profile ARN has to satisfy the provider's ARN validation.
  mock_resource "aws_iam_instance_profile" {
    defaults = {
      arn = "arn:aws:iam::123456789012:instance-profile/test"
    }
  }
}

mock_provider "archive" {}
mock_provider "random" {
  mock_resource "random_id" {
    defaults = {
      hex = "01234567"
    }
  }
}

# The AWS provider treats -1 as "omit this parameter from the scheduled action"
# and an unset value as a literal 0. Leaving max_size / desired_capacity unset
# therefore submits 0 alongside a non-zero min_size, which AWS rejects with
# "Desired capacity must be greater than or equal to min size".
run "scheduled_actions_only_move_min_size" {
  command = apply

  plan_options {
    target = [
      aws_autoscaling_schedule.scheduled_scale_up_action[0],
      aws_autoscaling_schedule.scheduled_scale_down_action[0],
    ]
  }

  variables {
    buildkite_agent_token    = "test-token"
    min_size                 = 0
    max_size                 = 20
    enable_scheduled_scaling = true
    scale_up_schedule        = "0 8 * * MON-FRI"
    scale_up_min_size        = 2
    scale_down_schedule      = "0 18 * * MON-FRI"
    scale_down_min_size      = 0
  }

  assert {
    condition     = aws_autoscaling_schedule.scheduled_scale_up_action[0].max_size == -1
    error_message = "scale-up max_size must be -1 (omitted), got ${aws_autoscaling_schedule.scheduled_scale_up_action[0].max_size}"
  }

  assert {
    condition     = aws_autoscaling_schedule.scheduled_scale_up_action[0].desired_capacity == -1
    error_message = "scale-up desired_capacity must be -1 (omitted), got ${aws_autoscaling_schedule.scheduled_scale_up_action[0].desired_capacity}"
  }

  assert {
    condition     = aws_autoscaling_schedule.scheduled_scale_down_action[0].max_size == -1
    error_message = "scale-down max_size must be -1 (omitted), got ${aws_autoscaling_schedule.scheduled_scale_down_action[0].max_size}"
  }

  assert {
    condition     = aws_autoscaling_schedule.scheduled_scale_down_action[0].desired_capacity == -1
    error_message = "scale-down desired_capacity must be -1 (omitted), got ${aws_autoscaling_schedule.scheduled_scale_down_action[0].desired_capacity}"
  }
}

run "scaler_schedule_defaults" {
  command = apply

  plan_options {
    target = [aws_cloudwatch_event_rule.scaler_schedule]
  }

  variables {
    buildkite_agent_token = "test-token"
    stack_name            = "primary"
    min_size              = 0
    max_size              = 2
  }

  assert {
    condition     = output.scaler_event_rule_name == "primary-01234567-scaler-schedule" && aws_cloudwatch_event_rule.scaler_schedule[0].state == "ENABLED"
    error_message = "Primary fleets should keep their existing enabled schedule and generated name."
  }
}

run "fixed_size_fleet_has_no_schedule" {
  command = apply

  plan_options {
    target = [aws_cloudwatch_event_rule.scaler_schedule, aws_lambda_function.scaler]
  }

  variables {
    buildkite_agent_token = "test-token"
    min_size              = 0
    max_size              = 0
  }

  assert {
    condition     = output.scaler_event_rule_name == null && length(aws_lambda_function.scaler) == 0
    error_message = "Fixed-size fleets should omit the scaler and schedule."
  }
}

run "standby_scaler_schedule" {
  command = apply

  plan_options {
    target = [aws_cloudwatch_event_target.scaler_lambda, aws_lambda_permission.allow_eventbridge]
  }

  variables {
    buildkite_agent_token               = "test-token"
    stack_name                          = "standby"
    min_size                            = 0
    max_size                            = 2
    scaler_event_rule_name              = "primary-01234567-scaler-schedule"
    scaler_event_rule_initially_enabled = false
  }

  assert {
    condition     = aws_cloudwatch_event_rule.scaler_schedule[0].state == "DISABLED" && aws_cloudwatch_event_target.scaler_lambda[0].rule == "primary-01234567-scaler-schedule"
    error_message = "Standby should have a disabled rule matching the primary schedule."
  }

  assert {
    condition     = aws_cloudwatch_event_target.scaler_lambda[0].arn == aws_lambda_function.scaler[0].arn && aws_lambda_permission.allow_eventbridge[0].source_arn == aws_cloudwatch_event_rule.scaler_schedule[0].arn
    error_message = "The standby rule must target and have permission to invoke the regional scaler."
  }
}

run "preserve_external_schedule_state" {
  command = plan

  variables {
    buildkite_agent_token               = "test-token"
    stack_name                          = "standby"
    min_size                            = 0
    max_size                            = 2
    scaler_event_rule_name              = "primary-01234567-scaler-schedule"
    scaler_event_rule_initially_enabled = true
  }

  assert {
    condition     = aws_cloudwatch_event_rule.scaler_schedule[0].state == "DISABLED"
    error_message = "Changing the initial state must preserve the current rule state."
  }
}
