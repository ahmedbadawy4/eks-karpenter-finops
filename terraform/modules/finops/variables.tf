variable "name" {
  description = "Name prefix for the budget and the anomaly monitor."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in US dollars."
  type        = number

  validation {
    condition     = var.monthly_budget_usd > 0
    error_message = "monthly_budget_usd must be greater than 0."
  }
}

variable "alert_emails" {
  description = "Email addresses for the budget and anomaly alerts."
  type        = list(string)

  validation {
    condition     = length(var.alert_emails) >= 1
    error_message = "Give at least one email address, or nobody hears the alerts."
  }
}

variable "anomaly_threshold_usd" {
  description = "Alert when the total impact of an anomaly is at least this many US dollars."
  type        = number

  validation {
    condition     = var.anomaly_threshold_usd >= 0
    error_message = "anomaly_threshold_usd must not be negative."
  }
}

variable "budget_scope_tag" {
  description = "Limit the budget to resources with this tag. null budgets the whole account."
  type = object({
    key   = string
    value = string
  })
  default = null
}

variable "cost_allocation_tag_keys" {
  description = "Tag keys to activate as cost allocation tags."
  type        = list(string)
}

variable "activate_cost_allocation_tags" {
  description = "Activate the tag keys. Tag keys appear in Billing up to 24 hours after resources first carry them."
  type        = bool
}
