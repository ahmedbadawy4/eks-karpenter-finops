#!/usr/bin/env bash
# Behaviour tests for the cost-aware-nodes chart. They run on a kind cluster with the
# Karpenter KWOK provider (see setup-kwok.sh), so no AWS account is needed.
#
# What they show:
#   1. Pods that fit the general pool get Spot nodes, because Spot is cheaper.
#   2. Pods that tolerate the stable taint get On-Demand nodes, and nothing else runs there.
#   3. The pool limit caps the cost: more demand than the limit leaves pods Pending.
#   4. Half-empty and empty nodes are consolidated away. A stable node that runs pods stays.
#   5. The admission policy rejects workloads without cost labels or requests.
#
# KWOK invents its instance types and prices (Spot is 0.7 of On-Demand). The tests check the
# scheduling and disruption rules of the chart, not AWS prices or AWS instance types.
set -euo pipefail

cd "$(dirname "$0")/.."
ns=cost-test
chart=charts/cost-aware-nodes

pass() { echo "ok    $*"; }
fail() { echo "FAIL  $*" >&2; exit 1; }

dump() {
  echo "::group::cluster state at the failure"
  kubectl get nodepools,nodeclaims -o wide || true
  kubectl get nodes -L karpenter.sh/nodepool,karpenter.sh/capacity-type || true
  kubectl -n "$ns" get deploy,pods -o wide || true
  kubectl -n kube-system get pods -o wide || true
  kubectl -n kube-system logs -l app=kwok-controller --tail=60 --all-containers || true
  first=$(kubectl get nodes -l karpenter.sh/nodepool -o name | head -1)
  if [ -n "$first" ]; then kubectl describe "$first" | head -70 || true; fi
  echo "-- Karpenter errors, shortest form"
  kubectl -n kube-system logs deploy/karpenter --tail=400 | jq -r 'select(.level == "ERROR") | .message + " " + ((.error // "") | tostring)' 2>/dev/null | sort | uniq -c | sort -rn | head -10 || true
  kubectl -n kube-system logs deploy/karpenter --tail=40 | cut -c1-400 || true
  echo "::endgroup::"
}
trap 'rc=$?; if [ "$rc" -ne 0 ]; then dump; fi; exit "$rc"' EXIT

# wait_until <description> <timeout in seconds> <command...>
wait_until() {
  local description=$1 timeout=$2
  shift 2
  local end=$((SECONDS + timeout))
  until "$@" >/dev/null 2>&1; do
    if ((SECONDS >= end)); then fail "timed out after ${timeout}s: ${description}"; fi
    sleep 5
  done
  pass "$description"
}

nodes_json() { kubectl get nodes -l "karpenter.sh/nodepool=$1" -o json; }
node_count() { nodes_json "$1" | jq '.items | length'; }
capacity_types() { nodes_json "$1" | jq -r '[.items[].metadata.labels["karpenter.sh/capacity-type"]] | unique | join(",")'; }
# The CPU that Karpenter counts against the pool limit, in millicores. The status shows it as
# 14500m or 16 or nothing at all.
pool_millicores() {
  local value
  value=$(kubectl get nodepool "$1" -o jsonpath='{.status.resources.cpu}')
  case $value in
    "") echo 0 ;;
    *m) echo "${value%m}" ;;
    *) echo $((value * 1000)) ;;
  esac
}
ready_replicas() { kubectl -n "$ns" get deploy "$1" -o jsonpath='{.status.readyReplicas}' | sed 's/^$/0/'; }
pending_pods() { kubectl -n "$ns" get pods --field-selector=status.phase=Pending -o name | wc -l | tr -d ' '; }

has_pending() { [ "$(pending_pods)" -gt 0 ]; }
replicas_ready() { [ "$(ready_replicas "$1")" = "$2" ]; }
nodes_at_most() { [ "$(node_count "$1")" -le "$2" ]; }
nodes_at_least() { [ "$(node_count "$1")" -ge "$2" ]; }

echo "== Install the chart with the kwok provider"
helm upgrade --install nodes "$chart" -f test/kwok-values.yaml --wait
kubectl get nodepools general stable >/dev/null && pass "NodePools general and stable exist"

kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -
kubectl label namespace "$ns" cost-governance=enforced --overwrite

echo "== 1. Spot first"
kubectl -n "$ns" apply -f examples/web-spot.yaml
kubectl -n "$ns" scale deploy/web --replicas=8
wait_until "8 web replicas are ready" 300 replicas_ready web 8
[ "$(capacity_types general)" = "spot" ] || fail "general nodes must all be Spot, got: $(capacity_types general)"
pass "every general node is Spot"

echo "== 2. The stable pool is On-Demand and exclusive"
kubectl -n "$ns" apply -f examples/stable-workload.yaml
wait_until "2 ledger replicas are ready" 300 replicas_ready ledger 2
[ "$(capacity_types stable)" = "on-demand" ] || fail "stable nodes must all be On-Demand, got: $(capacity_types stable)"
pass "every stable node is On-Demand"
stable_nodes=$(nodes_json stable | jq -r '[.items[].metadata.name]')
# System DaemonSets such as kube-proxy tolerate every taint, so only the test namespace is checked.
strangers=$(kubectl -n "$ns" get pods -o json | jq --argjson nodes "$stable_nodes" \
  '[.items[] | select(.spec.nodeName as $n | $nodes | index($n)) | select(.metadata.labels.app != "ledger")] | length')
[ "$strangers" = "0" ] || fail "$strangers pod(s) without the toleration run on stable nodes"
pass "only ledger pods run on stable nodes"
general_nodes=$(nodes_json general | jq -r '[.items[].metadata.name]')
outside=$(kubectl -n "$ns" get pods -l app=web -o json | jq --argjson nodes "$general_nodes" \
  '[.items[] | select(.spec.nodeName as $n | $nodes | index($n) | not)] | length')
[ "$outside" = "0" ] || fail "$outside web pod(s) run outside the general nodes"
pass "every web pod runs on a general node"

echo "== 3. The pool limit caps the cost"
kubectl -n "$ns" apply -f - <<'YAML'
apiVersion: apps/v1
kind: Deployment
metadata:
  name: burst
spec:
  replicas: 40
  selector:
    matchLabels:
      app: burst
  template:
    metadata:
      labels:
        app: burst
        team: platform
        cost-center: "1000"
    spec:
      containers:
        - name: burst
          image: public.ecr.aws/docker/library/nginx:1.27
          resources:
            requests:
              cpu: "1"
              memory: 256Mi
YAML
wait_until "some burst pods stay Pending" 180 has_pending
sleep 30
millicores=$(pool_millicores general)
[ "$millicores" -gt 0 ] || fail "the general pool reports no CPU"
[ "$millicores" -le 16000 ] || fail "general pool has ${millicores}m CPU, the limit is 16"
pass "general pool stops at ${millicores}m CPU, within its limit of 16"
[ "$(pending_pods)" -gt 0 ] || fail "expected Pending pods while the pool is at its limit"

echo "== 4. Consolidation"
kubectl -n "$ns" delete deploy/burst
kubectl -n "$ns" scale deploy/web --replicas=1
wait_until "one web replica is ready" 120 replicas_ready web 1
wait_until "general pool shrinks to one node" 420 nodes_at_most general 1
wait_until "stable node is kept while ledger runs" 5 nodes_at_least stable 1
kubectl -n "$ns" scale deploy/web --replicas=0
wait_until "empty general nodes are removed" 300 nodes_at_most general 0

echo "== 5. Empty stable nodes go as well"
kubectl -n "$ns" delete deploy/ledger
wait_until "empty stable nodes are removed" 300 nodes_at_most stable 0

echo "== 6. Admission policy"
rejected() { # <manifest> <expected text in the message>
  local out
  out=$(kubectl -n "$ns" apply --dry-run=server -f "$1" 2>&1) && return 1
  grep -q "$2" <<<"$out"
}
wait_until "missing cost labels are rejected" 90 rejected test/policy/missing-labels.yaml "labels team and cost-center"
wait_until "missing requests are rejected" 30 rejected test/policy/missing-requests.yaml "must request cpu and memory"
wait_until "a CronJob without labels is rejected" 30 rejected test/policy/cronjob-missing-labels.yaml "labels team and cost-center"
kubectl -n "$ns" apply --dry-run=server -f test/policy/cronjob-compliant.yaml >/dev/null && pass "a compliant CronJob is accepted"
kubectl -n "$ns" apply --dry-run=server -f examples/web-spot.yaml >/dev/null && pass "the web example is accepted"
kubectl -n "$ns" apply --dry-run=server -f examples/stable-workload.yaml >/dev/null && pass "the stable example is accepted"
kubectl -n default apply --dry-run=server -f test/policy/missing-labels.yaml >/dev/null && pass "a namespace without the label is not checked"

echo "All checks passed."
