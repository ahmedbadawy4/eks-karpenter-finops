# Every resource gets the three cost allocation tags. Karpenter copies the same tags to the
# instances it launches (see the chart), so node cost can be split by team and cost center.
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      team        = var.team
      cost-center = var.cost_center
      environment = var.environment
      managed-by  = "terraform"
    }
  }
}
