mock_provider "aws" {
  mock_resource "aws_ce_anomaly_monitor" {
    defaults = {
      arn = "arn:aws:ce::111111111111:anomalymonitor/00000000-0000-0000-0000-000000000000"
    }
  }
}

variables {
  name                          = "dev-shop"
  monthly_budget_usd            = 300
  alert_emails                  = ["finops@example.com", "lead@example.com"]
  anomaly_threshold_usd         = 50
  cost_allocation_tag_keys      = ["team", "cost-center"]
  activate_cost_allocation_tags = false
}

run "budget_is_monthly_in_dollars" {
  assert {
    condition     = aws_budgets_budget.monthly.name == "dev-shop-monthly" && aws_budgets_budget.monthly.limit_amount == "300"
    error_message = "The budget must carry the name and the limit."
  }

  assert {
    condition     = aws_budgets_budget.monthly.limit_unit == "USD" && aws_budgets_budget.monthly.time_unit == "MONTHLY" && aws_budgets_budget.monthly.budget_type == "COST"
    error_message = "The budget must be a monthly cost budget in US dollars."
  }
}

run "budget_warns_before_and_after_the_limit_and_on_forecast" {
  assert {
    condition     = toset([for n in aws_budgets_budget.monthly.notification : "${n.notification_type}-${n.threshold}"]) == toset(["ACTUAL-80", "ACTUAL-100", "FORECASTED-100"])
    error_message = "Expected alerts at 80 percent actual, 100 percent actual and 100 percent forecast."
  }

  assert {
    condition     = alltrue([for n in aws_budgets_budget.monthly.notification : toset(n.subscriber_email_addresses) == toset(["finops@example.com", "lead@example.com"])])
    error_message = "Every alert must go to every address."
  }
}

run "budget_covers_the_whole_account_by_default" {
  assert {
    condition     = length(aws_budgets_budget.monthly.cost_filter) == 0
    error_message = "Without budget_scope_tag the budget must have no cost filter."
  }
}

run "budget_can_be_scoped_to_a_tag" {
  variables {
    budget_scope_tag = {
      key   = "environment"
      value = "dev"
    }
  }

  assert {
    condition     = length(aws_budgets_budget.monthly.cost_filter) == 1
    error_message = "Expected one cost filter."
  }

  assert {
    condition     = one([for f in aws_budgets_budget.monthly.cost_filter : f.name]) == "TagKeyValue" && one(flatten([for f in aws_budgets_budget.monthly.cost_filter : tolist(f.values)])) == "user:environment$dev"
    error_message = "The filter must select the user tag environment with the value dev."
  }
}

run "anomaly_detection_watches_every_service_and_mails_daily" {
  assert {
    condition     = aws_ce_anomaly_monitor.services.monitor_type == "DIMENSIONAL" && aws_ce_anomaly_monitor.services.monitor_dimension == "SERVICE"
    error_message = "The monitor must watch the spend of every AWS service."
  }

  assert {
    condition     = aws_ce_anomaly_subscription.daily.frequency == "DAILY" && toset([for s in aws_ce_anomaly_subscription.daily.subscriber : s.address]) == toset(["finops@example.com", "lead@example.com"])
    error_message = "The subscription must mail every address once a day."
  }

  assert {
    condition     = one(aws_ce_anomaly_subscription.daily.threshold_expression[0].dimension[0].values) == "50"
    error_message = "The alert threshold must follow anomaly_threshold_usd."
  }
}

run "tags_are_not_activated_on_the_first_apply" {
  assert {
    condition     = length(output.active_cost_allocation_tags) == 0
    error_message = "No cost allocation tag may be activated while activate_cost_allocation_tags is false."
  }
}

run "tags_are_activated_on_request" {
  variables {
    activate_cost_allocation_tags = true
  }

  assert {
    condition     = output.active_cost_allocation_tags == tolist(["cost-center", "team"])
    error_message = "Both tag keys must be activated."
  }
}

run "alerts_need_a_recipient" {
  command = plan

  variables {
    alert_emails = []
  }

  expect_failures = [var.alert_emails]
}

run "budget_must_be_positive" {
  command = plan

  variables {
    monthly_budget_usd = 0
  }

  expect_failures = [var.monthly_budget_usd]
}
