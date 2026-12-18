data "aws_availability_zones" "available" {
  # Exclude Local Zones
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  name = "${var.environment}-${var.cluster_name}"
  azs  = slice(data.aws_availability_zones.available.names, 0, var.az_count)
}

# --- Network ------------------------------------------------------------------------

# One NAT gateway for all zones: cheaper, and a zone outage takes the outbound path with it.
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = local.name
  cidr = var.vpc_cidr

  azs             = local.azs
  private_subnets = [for k, v in local.azs : cidrsubnet(var.vpc_cidr, 4, k)]
  public_subnets  = [for k, v in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 48)]
  intra_subnets   = [for k, v in local.azs : cidrsubnet(var.vpc_cidr, 8, k + 52)]

  enable_nat_gateway = true
  single_nat_gateway = true

  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    # Karpenter finds the subnets for its nodes by this tag.
    "karpenter.sh/discovery" = local.name
  }
}

# Image layers come from S3. Through this free gateway endpoint they do not pass the NAT
# gateway, which bills per GB processed.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids

  tags = {
    Name = "${local.name}-s3"
  }
}

# --- Cluster ------------------------------------------------------------------------

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"

  name               = local.name
  kubernetes_version = var.kubernetes_version

  # The identity that runs Terraform becomes cluster admin, so the charts can be installed.
  enable_cluster_creator_admin_permissions = true
  endpoint_public_access                   = true
  endpoint_public_access_cidrs             = var.api_allowed_cidrs

  addons = {
    coredns = {}
    eks-pod-identity-agent = {
      before_compute = true
    }
    kube-proxy = {}
    vpc-cni = {
      before_compute = true
    }
  }

  vpc_id                   = module.vpc.vpc_id
  subnet_ids               = module.vpc.private_subnets
  control_plane_subnet_ids = module.vpc.intra_subnets

  # The only fixed capacity: two small Graviton nodes for the cluster add-ons and the
  # Karpenter controller. Karpenter cannot run on nodes that it manages itself. The taint
  # keeps application pods off these nodes, so they land on nodes that Karpenter can
  # remove when they are idle.
  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_ARM_64_STANDARD"
      instance_types = [var.system_instance_type]

      min_size     = 2
      max_size     = 3
      desired_size = 2

      labels = {
        "karpenter.sh/controller" = "true"
      }

      taints = {
        addons = {
          key    = "CriticalAddonsOnly"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }

  # Karpenter finds the security group for its nodes by this tag.
  node_security_group_tags = {
    "karpenter.sh/discovery" = local.name
  }
}

# --- Karpenter: IAM, node role and Spot interruption queue ---------------------------

module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "~> 21.0"

  cluster_name = module.eks.cluster_name

  # The node role name must match the role in the EC2NodeClass.
  node_iam_role_use_name_prefix   = false
  node_iam_role_name              = local.name
  create_pod_identity_association = true

  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}

# --- FinOps: budget, anomaly alerts, cost allocation tags ---------------------------

module "finops" {
  source = "./modules/finops"

  name                          = local.name
  monthly_budget_usd            = var.monthly_budget_usd
  alert_emails                  = var.alert_emails
  anomaly_threshold_usd         = var.anomaly_threshold_usd
  budget_scope_tag              = var.budget_scope_tag
  cost_allocation_tag_keys      = ["team", "cost-center", "environment", "karpenter.sh/nodepool"]
  activate_cost_allocation_tags = var.activate_cost_allocation_tags
}
