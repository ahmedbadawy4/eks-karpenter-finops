variable "aws_region" {
  description = "Region of the cluster."
  type        = string
  default     = "eu-west-1"
}

variable "environment" {
  description = "Environment name such as dev or prod. Lowercase letters, digits and hyphens, up to 8 characters."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*$", var.environment)) && length(var.environment) <= 8
    error_message = "environment must use lowercase letters, digits and hyphens, start with a letter and be at most 8 characters."
  }
}

variable "cluster_name" {
  description = "Cluster name without the environment. The cluster is named <environment>-<cluster_name>. Up to 20 characters."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]*$", var.cluster_name)) && length(var.cluster_name) <= 20
    error_message = "cluster_name must use lowercase letters, digits and hyphens, start with a letter and be at most 20 characters."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes version of the EKS control plane, for example 1.34. Check that your Karpenter version supports it."
  type        = string
}

variable "team" {
  description = "Team that pays for this cluster. Cost allocation tag team."
  type        = string
}

variable "cost_center" {
  description = "Cost center that pays for this cluster. Cost allocation tag cost-center."
  type        = string
}

variable "vpc_cidr" {
  description = "IPv4 range of the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "az_count" {
  description = "Number of availability zones. More zones give Spot more pools to choose from. Between 2 and 3."
  type        = number
  default     = 3

  validation {
    condition     = var.az_count >= 2 && var.az_count <= 3
    error_message = "az_count must be 2 or 3."
  }
}

variable "api_allowed_cidrs" {
  description = "CIDR blocks that may reach the public Kubernetes API endpoint, for example your office address followed by /32."
  type        = list(string)
}

variable "system_instance_type" {
  description = "Instance type of the two fixed system nodes. Graviton (arm64) types such as t4g.medium are cheaper."
  type        = string
  default     = "t4g.medium"
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget in US dollars. You get an email at 80 percent and at 100 percent of actual cost and at 100 percent of forecast cost."
  type        = number
}

variable "alert_emails" {
  description = "Email addresses for the budget and anomaly alerts."
  type        = list(string)
}

variable "anomaly_threshold_usd" {
  description = "Send a cost anomaly alert when the total impact is at least this many US dollars."
  type        = number
  default     = 50
}

variable "budget_scope_tag" {
  description = "Limit the budget to resources with this tag, for example { key = \"environment\", value = \"dev\" }. Needs the tag to be an active cost allocation tag. null budgets the whole account."
  type = object({
    key   = string
    value = string
  })
  default = null
}

variable "activate_cost_allocation_tags" {
  description = "Activate the cost allocation tags in Billing. Set it to true on the second apply: tag keys appear in Billing up to 24 hours after the first resources use them."
  type        = bool
  default     = false
}
