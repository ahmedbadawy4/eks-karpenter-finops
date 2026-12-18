output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = module.eks.cluster_name
}

output "update_kubeconfig_command" {
  description = "Command that points kubectl at the cluster."
  value       = "aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}"
}

output "karpenter_chart_values" {
  description = "Values for the Karpenter Helm chart. Save them with: terraform output -json karpenter_chart_values > karpenter-values.generated.json"
  value = {
    settings = {
      clusterName       = module.eks.cluster_name
      interruptionQueue = module.karpenter.queue_name
    }
  }
}

output "nodes_chart_values" {
  description = "Values for the cost-aware-nodes Helm chart. Save them with: terraform output -json nodes_chart_values > nodes-values.generated.json"
  value = {
    provider    = "aws"
    clusterName = module.eks.cluster_name
    nodeRole    = module.karpenter.node_iam_role_name
    tags = {
      team        = var.team
      cost-center = var.cost_center
      environment = var.environment
    }
  }
}
