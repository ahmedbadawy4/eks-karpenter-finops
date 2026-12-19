# Cost-aware Kubernetes on AWS: EKS, Karpenter and FinOps

A reference setup for running EKS so that the bill can be explained and kept under control. Terraform creates the cluster, a small fixed node group for the add-ons, the AWS resources that Karpenter needs, and the cost controls: a monthly budget, anomaly alerts and cost allocation tags. A Helm chart creates the Karpenter node pools (Spot first, idle nodes removed) and admission policies that reject workloads that no team can be charged for. A Python script reports the spend by team.

It is an experimental example that shows the approach. It is a reference setup, not a production platform, and it is not deployed anywhere: CI has no AWS credentials and never applies anything to an account. [Limits](#limits) lists what it leaves out and what CI does not prove.

## How the pieces save or explain money

```mermaid
flowchart TB
  subgraph tf["Terraform"]
    eks["EKS cluster<br/>+ 2 system nodes (Graviton)"]
    kar["Karpenter AWS side<br/>node role, queue, pod identity"]
    fin["Budget, anomaly alerts,<br/>cost allocation tags"]
  end
  subgraph chart["Helm: cost-aware-nodes"]
    gen["NodePool general<br/>Spot first, On-Demand fallback"]
    stb["NodePool stable<br/>On-Demand only, tainted"]
    pol["Admission policy<br/>team + cost-center + requests"]
  end
  pods["Workloads"] --> pol
  pol --> gen
  pol --> stb
  gen -->|"idle or half-empty node"| gone["Node removed"]
  tf --> chart
  fin --> rep["scripts/cost_report.py<br/>spend by team, Spot share"]
```

| Lever | What it does | Where |
|-------|--------------|-------|
| Spot first | The general pool allows Spot and On-Demand. Karpenter buys Spot when it can and falls back to On-Demand when no Spot capacity is available. | `charts/cost-aware-nodes` |
| Right-sized nodes | Karpenter picks instances from the pending pods' requests. The policy refuses workloads without requests, so it always has something to size from. | chart policy |
| Consolidation | Empty and under-used nodes are removed or replaced by cheaper ones, at most 20% of the nodes at a time. | chart pool settings |
| Hard ceiling | Each pool has a vCPU and memory limit. When it is reached, new pods wait instead of adding cost. | chart pool settings |
| Protected capacity | The `stable` pool is On-Demand and tainted, for pods that must not be interrupted. | chart pool settings |
| Attribution | Every node carries the tags `team`, `cost-center`, `environment` and `karpenter.sh/nodepool`. The policy requires the first two on every pod. | Terraform, chart |
| Alerts | A monthly budget alerts at 80% and 100% of the actual spend and at 100% of the forecast. Cost anomaly detection mails a daily summary. | `terraform/modules/finops` |
| Reporting | A script shows the spend by team, the untagged share and the Spot share of the EC2 spend. | `scripts/cost_report.py` |

[docs/cost-model.md](docs/cost-model.md) explains each choice and its trade-off.

## What it creates

- A VPC with three private subnets (the nodes), three intra subnets (the control plane) and public subnets for the NAT gateway. One NAT gateway, to save money. A gateway endpoint for S3, so S3 traffic does not pay NAT data fees.
- An EKS cluster with a public API endpoint that only the addresses in `api_allowed_cidrs` can reach, and the add-ons CoreDNS, kube-proxy, VPC CNI and Pod Identity Agent.
- A managed node group `system` with two Graviton nodes. It runs the add-ons and the Karpenter controller, and is tainted so that application pods do not land on it.
- The AWS side of Karpenter: the node IAM role, an SQS queue for Spot interruption and rebalance events, the EventBridge rules for it and the controller's IAM role with a Pod Identity association.
- The FinOps controls: a monthly budget, cost anomaly detection and cost allocation tags.

## Layout

| Path | What it holds |
|------|---------------|
| `terraform/` | Root module: VPC, EKS, Karpenter AWS resources, the FinOps module |
| `terraform/modules/finops/` | Budget, anomaly monitor and subscription, cost allocation tags |
| `terraform/tests/`, `terraform/modules/finops/tests/` | Terraform tests that run against a mock AWS provider |
| `charts/cost-aware-nodes/` | NodePools, the node class and the admission policies |
| `deploy/karpenter-values.yaml` | Values for the upstream Karpenter chart |
| `examples/` | A Spot-tolerant web service and a workload for the stable pool |
| `test/` | KWOK setup, the behaviour test and the policy fixtures |
| `scripts/` | The cost report script and its tests |
| `docs/cost-model.md` | The reasoning behind the settings |

## Prerequisites

- Terraform 1.10 or newer, the AWS CLI, `kubectl` and Helm 3.
- AWS credentials in your shell that can create the resources above.
- An S3 bucket for the state, with versioning on.
- The Spot service-linked role in the account. If the account never used Spot, create it once: `aws iam create-service-linked-role --aws-service-name spot.amazonaws.com`.

## Usage

### 1. Terraform

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars: kubernetes_version, api_allowed_cidrs, team, cost_center, alert_emails

terraform init \
  -backend-config="bucket=<state-bucket>" \
  -backend-config="key=eks-karpenter/dev/terraform.tfstate" \
  -backend-config="region=<state-bucket-region>"
terraform plan
terraform apply
```

Check the addresses in `alert_emails`: the budget alerts and the daily anomaly mail go there.

### 2. Install Karpenter and the node chart

```bash
$(terraform output -raw update_kubeconfig_command)
terraform output -json karpenter_chart_values > karpenter-values.generated.json
terraform output -json nodes_chart_values    > nodes-values.generated.json
cd ..

helm upgrade --install karpenter oci://public.ecr.aws/karpenter/karpenter \
  --version 1.15.5 --namespace kube-system \
  -f deploy/karpenter-values.yaml -f terraform/karpenter-values.generated.json --wait

helm upgrade --install nodes charts/cost-aware-nodes \
  -f terraform/nodes-values.generated.json --wait
```

Check the node chart first on a cluster that already runs workloads: set `policies.action=Warn` so that the admission policy warns instead of rejecting, and read the warnings.

### 3. Use it

Label the namespaces that the policies should check, then deploy.

```bash
kubectl create namespace shop
kubectl label namespace shop cost-governance=enforced
kubectl -n shop apply -f examples/web-spot.yaml
kubectl -n shop apply -f examples/stable-workload.yaml
kubectl get nodes -L karpenter.sh/nodepool,karpenter.sh/capacity-type
```

### 4. Activate the cost allocation tags

Tags appear in billing only after you activate them, and a tag shows up in the list of activatable tags up to 24 hours after the first resource carries it. So the first apply does not activate them. A day later:

```bash
terraform apply -var activate_cost_allocation_tags=true
```

A tag counts from the day it is activated. For earlier months, start a backfill in the Billing console.

### 5. Report

```bash
pip install --require-hashes -r scripts/requirements.txt
python scripts/cost_report.py --days 30 --tag team
python scripts/cost_report.py --days 30 --max-untagged-percent 10   # exit 1 above 10% untagged
```

Cost Explorer needs permission for `ce:GetCostAndUsage`, and every request costs a small fee.

## Chart values

| Value | Default | Description |
|-------|---------|-------------|
| `provider` | `aws` | `aws` creates an `EC2NodeClass`. `kwok` creates a `KWOKNodeClass` for the test cluster. |
| `clusterName`, `nodeRole` | empty | From Terraform. Required for `aws`. |
| `tags` | empty | Cost tags that Karpenter puts on every instance, volume and network interface. |
| `nodePools.<name>.capacityTypes` | general: spot and on-demand, stable: on-demand | Allowed purchase options. |
| `nodePools.<name>.maxVcpu` | general 32, stable 16 | Largest instance size. |
| `nodePools.<name>.limits` | general 200 vCPU, stable 40 vCPU | Ceiling for the pool. |
| `nodePools.<name>.disruption` | see `values.yaml` | Consolidation policy, delay and the disruption budget. |
| `policies.enabled`, `policies.action` | `true`, `Deny` | `Deny`, `Warn` or `Audit`. |
| `policies.requiredLabels` | `team`, `cost-center` | Pod labels that every workload must set. |

You can add a pool by adding a key under `nodePools`.

## How it is checked

| Check | What it proves | Where |
|-------|----------------|-------|
| `terraform fmt`, `validate`, tflint | Syntax, and that the inputs of the VPC, EKS and Karpenter modules exist | CI |
| `terraform test` with a mock AWS provider | The budget, alerts, tag activation and the chart values, and that bad inputs are rejected | CI |
| `helm lint` and `helm template` | The chart renders for both providers and fails without a node role or cluster name | CI |
| Server-side dry run against the Karpenter AWS CRDs | The `NodePool` and `EC2NodeClass` that the chart renders for AWS are accepted by the API server, with the validation rules of Karpenter | CI, kind |
| Behaviour test with the Karpenter KWOK provider on kind | Spot is chosen first, the stable pool is On-Demand and exclusive, the limit holds, idle nodes are consolidated, the admission policy accepts and rejects the right workloads | CI, kind |
| `ruff`, `mypy`, `pytest` on the report script | The report logic, against a fake Cost Explorer client | CI |
| Checkov | Advisory findings on the Terraform | CI |

## Limits

- Nothing here ran against a real AWS account. CI has no AWS credentials. Not run in CI: `terraform apply`, the Karpenter install on EKS, Spot capacity decisions, the Spot interruption queue, budget mails and the cost report against real billing data.
- The KWOK provider invents its instance types, and it prices Spot at 0.7 of On-Demand. The test shows that the scheduling and disruption rules of the chart work. It does not show which instances AWS picks, or what they cost.
- Spot nodes can be interrupted with two minutes of notice. Run only stateless, restartable workloads on the general pool, with replicas in more than one zone and a PodDisruptionBudget. [examples/web-spot.yaml](examples/web-spot.yaml) shows both.
- The Karpenter controller runs on the system node group. Karpenter cannot run on a node that it manages.
- One NAT gateway is a single point of failure for the outbound traffic of all nodes. Use one per zone when the availability matters more than the cost.
- The API endpoint is public, limited to your addresses. A private endpoint with a VPN or bastion is stricter.
- No network policies, no pod security configuration, no logging or monitoring stack, and no image scanning in the cluster.
- The admission policies check namespaces with the label `cost-governance=enforced`. A namespace without the label is not checked.
- The budget covers the whole account by default. A budget filtered by tag shows zero until the tag is an active cost allocation tag, so `budget_scope_tag` is off by default.
- Tag-based reports only see spend from the day a tag was activated, unless you start a backfill.

## Cost of running it

The cluster has a fixed part: the EKS control plane, the two system nodes, the NAT gateway and its data transfer. Nodes that Karpenter creates cost money while they run, up to the pool limits. Destroy the stack when you do not need it: delete the workloads and wait for the nodes to go before `terraform destroy`, or the VPC cannot be removed.

## License

Copyright 2026 Ahmed Badawy. Licensed under the GNU Affero General Public License v3.0 (AGPL-3.0-only). You may use, change and share it under those terms, and if you run a changed version as a network service you must offer its source to the users of that service. See [LICENSE](LICENSE).
