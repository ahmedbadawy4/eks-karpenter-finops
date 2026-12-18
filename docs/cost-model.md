# Cost model

Why each setting is what it is, and what it costs you in return. The settings are defaults for a small to medium cluster. Change them with your own numbers: measure the spend with `scripts/cost_report.py` before and after.

## Where the money goes

An EKS cluster has three kinds of cost.

| Kind | Examples | Lever |
|------|----------|-------|
| Fixed | EKS control plane, the system nodes, the NAT gateway | Keep the fixed part small. |
| Capacity | The nodes that run application pods | Spot, right sizing, consolidation, limits. |
| Traffic | NAT data processing, cross-zone transfer | The S3 gateway endpoint. Zone-aware spreading is a choice, see below. |

## Capacity

### Spot first, On-Demand as the fallback

Spot capacity is cheaper than On-Demand, by an amount that depends on the instance type, the zone and the time. AWS can take it back with two minutes of notice. The general pool lists both capacity types. When both are allowed, Karpenter creates Spot capacity first and uses On-Demand when Spot is not available.

- The pool allows many instance families (`c`, `m`, `r`) and sizes up to 32 vCPU. A wide choice gives Spot more capacity pools to draw from, which lowers the chance of an interruption and of a missing node.
- The interruption queue lets Karpenter start a replacement node when AWS announces an interruption or a rebalance recommendation.
- `spotToSpotConsolidation` lets Karpenter replace a Spot node with a cheaper Spot node. Without it, it can only delete a Spot node, never replace one.

Trade-off: interruptions happen. A workload on the general pool must tolerate losing a node: more than one replica, spread over zones, a PodDisruptionBudget, a short termination grace period. A database or a singleton does not belong there. It goes to the `stable` pool.

### The stable pool

On-Demand only, tainted with `workload-class=stable:NoSchedule`. A pod runs there only if it tolerates the taint, and the node selector in the example asks for it. The pool consolidates only when a node is empty, so a node that runs pods is not moved. Trade-off: this capacity costs the On-Demand price. For a workload that you run all year, a Savings Plan or a reservation on top of the stable pool is cheaper than On-Demand. That is a purchase decision outside this repository.

### Right sizing

Karpenter chooses the instance from the sum of the requests of the pending pods. A pod without requests looks free, so the nodes are too small, or too full, or never match the real need. This is why the admission policy requires `cpu` and `memory` requests on every container, including init containers. Limits are not required: a memory limit equal to the request is a good default, and a CPU limit often only throttles.

`maxVcpu` stops Karpenter from buying one huge node for a small amount of work. A node that is half empty wastes more when it is large.

### Consolidation

`WhenEmptyOrUnderutilized` lets Karpenter remove an empty node, and also move the pods of an under-used node to other nodes or to one cheaper node. `consolidateAfter` is how long a node must look idle first. A short delay saves more and moves pods more often.

The disruption budget limits how many nodes may be disrupted at the same time (20% of the nodes in the general pool, one in the stable pool). The pods still have to leave politely: Karpenter drains with evictions, so a PodDisruptionBudget is respected.

`expireAfter: 720h` replaces every node after 30 days. It keeps the AMI current and stops very old nodes from collecting problems. Trade-off: it is a planned disruption for every workload once a month.

### Limits

`limits` caps the vCPU and memory that a pool may add. At the limit, new pods stay `Pending` and Karpenter creates no more nodes. It is a ceiling for the cost of a mistake, such as a runaway deployment or a bad autoscaler. Set it from the largest load that you expect plus a margin, not from the budget alone: a limit that is too low turns a busy day into an outage.

## Fixed cost

- **System nodes.** Two `t4g.medium` Graviton nodes, the smallest that run the add-ons and the Karpenter controller with a reserve. Karpenter must run on nodes that it does not manage.
- **NAT gateway.** One for all zones. It costs an hourly fee and a fee per GB. The setup has one, not one per zone, so a zone failure of the zone that hosts it stops the outbound traffic of all nodes. Change it in `terraform/main.tf` (`single_nat_gateway`) when the availability matters more.
- **S3 gateway endpoint.** Free. S3 traffic from the nodes, for example image layers from the ECR S3 storage, does not go through the NAT gateway.

## Cost allocation

Cost is only useful when someone owns it.

1. Terraform puts the default tags `team`, `cost-center`, `environment` and `managed-by` on every AWS resource it creates.
2. The node chart passes the same tags to the node class, so every EC2 instance, volume and network interface that Karpenter launches has them. Karpenter itself also adds `karpenter.sh/nodepool`.
3. Billing sees a tag only when you activate it as a cost allocation tag. `activate_cost_allocation_tags` does this for the four keys. It is a second apply, because a tag can be activated only after a resource has carried it, which takes up to 24 hours.
4. Tags on nodes tell you which pool and which cluster a node belongs to. They do not tell you which team's pods ran on it: a node is shared. The pod label `team` is the key for that, and it needs a tool that splits the node cost by pod, such as the Kubernetes labels view in a cost tool or a split-cost-allocation feature of your billing setup. This repository sets the labels and the node tags. It does not split node costs by pod.
5. `scripts/cost_report.py` groups the spend by a tag, and shows how much has no tag. A growing untagged share means that something is created outside Terraform and the chart.

## Alerts

- **Budget.** A monthly cost budget with alerts at 80% and 100% of the actual spend and at 100% of the forecast. The forecast alert is the early warning. AWS needs some spend history before it can forecast. A budget has no hard stop: it only informs.
- **Anomaly detection.** A monitor on the spend of every AWS service and a daily mail, when the impact of an anomaly is above `anomaly_threshold_usd`. It finds sudden changes, such as a forgotten load test, that a monthly budget finds too late.
- **Both** use email subscribers, so there is no SNS topic to manage.

## Admission policy

The policy is a native `ValidatingAdmissionPolicy`, so it needs no extra controller. It checks Deployments, StatefulSets, DaemonSets, Jobs and CronJobs in namespaces with the label `cost-governance=enforced`:

- the pod template has the labels in `policies.requiredLabels` (default `team` and `cost-center`), with a non-empty value;
- every container and init container has `cpu` and `memory` requests.

It checks the workload object, not the Pods that it creates, so a bad workload fails at `kubectl apply` with a clear message, and not later in a controller log. A bare Pod is not checked. Start with `policies.action=Warn` on a cluster that already runs workloads, and switch to `Deny` when the warnings are gone.

## How the tests relate to AWS

| Claim | Tested how | Proof level |
|-------|------------|-------------|
| The Terraform inputs are valid | `terraform validate` with the real modules | Syntax and schema |
| The budget, alert and tag logic is right | `terraform test` with a mock provider | Plan values, not real resources |
| The chart's AWS objects are accepted | Server-side dry run against the Karpenter AWS CRDs | The API server, including Karpenter's validation rules |
| Spot first, limits, consolidation, taints, policy | Karpenter KWOK provider on kind | Karpenter's real scheduler and disruption code, with fake nodes and invented prices |
| Real Spot pricing, real instance choice, interruptions, billing | Not tested | Needs an AWS account |

The KWOK provider shows that the settings of the chart make Karpenter behave as described. How much money that saves depends on your workloads and your account, so measure it there.
