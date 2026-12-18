output "budget_name" {
  description = "Name of the monthly budget."
  value       = aws_budgets_budget.monthly.name
}

output "active_cost_allocation_tags" {
  description = "Tag keys that this module activated."
  value       = sort(keys(aws_ce_cost_allocation_tag.this))
}
