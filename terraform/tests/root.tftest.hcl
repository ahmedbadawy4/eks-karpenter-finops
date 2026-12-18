mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    }
  }

  mock_resource "aws_ce_anomaly_monitor" {
    defaults = {
      arn = "arn:aws:ce::111111111111:anomalymonitor/00000000-0000-0000-0000-000000000000"
    }
  }
}

# The community modules for the VPC, the cluster and Karpenter are replaced by their
# outputs. These tests cover what this repository adds on top of them.
override_module {
  target = module.vpc
  outputs = {
    vpc_id                  = "vpc-0123456789abcdef0"
    private_subnets         = ["subnet-0aaaaaaaaaaaaaaaa", "subnet-0bbbbbbbbbbbbbbbb", "subnet-0cccccccccccccccc"]
    intra_subnets           = ["subnet-0dddddddddddddddd", "subnet-0eeeeeeeeeeeeeeee", "subnet-0ffffffffffffffff"]
    private_route_table_ids = ["rtb-0123456789abcdef0"]
  }
}

override_module {
  target = module.eks
  outputs = {
    cluster_name = "dev-shop"
  }
}

override_module {
  target = module.karpenter
  outputs = {
    queue_name         = "dev-shop"
    node_iam_role_name = "dev-shop"
  }
}

variables {
  environment        = "dev"
  cluster_name       = "shop"
  kubernetes_version = "1.34"
  team               = "platform"
  cost_center        = "1000"
  api_allowed_cidrs  = ["203.0.113.10/32"]
  monthly_budget_usd = 300
  alert_emails       = ["finops@example.com"]
}

run "s3_traffic_skips_the_nat_gateway" {
  assert {
    condition     = aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" && aws_vpc_endpoint.s3.service_name == "com.amazonaws.eu-west-1.s3"
    error_message = "Expected a gateway endpoint for S3 in the cluster region."
  }

  assert {
    condition     = aws_vpc_endpoint.s3.route_table_ids == toset(["rtb-0123456789abcdef0"])
    error_message = "The endpoint must be on the private route tables."
  }
}

run "finops_follows_the_cluster_name" {
  assert {
    condition     = module.finops.budget_name == "dev-shop-monthly"
    error_message = "The budget must be named after <environment>-<cluster_name>."
  }
}

run "charts_get_the_cost_tags" {
  assert {
    condition     = output.nodes_chart_values.tags == { team = "platform", "cost-center" = "1000", environment = "dev" }
    error_message = "The node chart must get the same cost tags as the AWS resources."
  }

  assert {
    condition     = output.nodes_chart_values.provider == "aws" && output.karpenter_chart_values.settings.interruptionQueue == "dev-shop"
    error_message = "The charts must get the provider, the node role and the interruption queue."
  }
}

run "tags_are_activated_on_the_second_apply" {
  variables {
    activate_cost_allocation_tags = true
  }

  assert {
    condition     = module.finops.active_cost_allocation_tags == tolist(["cost-center", "environment", "karpenter.sh/nodepool", "team"])
    error_message = "All four cost allocation tags must be activated."
  }
}

run "environment_follows_the_naming_rules" {
  command = plan

  variables {
    environment = "Production"
  }

  expect_failures = [var.environment]
}

run "at_least_two_zones" {
  command = plan

  variables {
    az_count = 1
  }

  expect_failures = [var.az_count]
}
