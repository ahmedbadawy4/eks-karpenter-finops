#!/usr/bin/env bash
# Installs the Karpenter KWOK provider into the current kind cluster. The KWOK provider
# creates fake nodes, so Karpenter's scheduling and disruption logic runs without AWS.
#
# Usage: test/setup-kwok.sh <path to a kubernetes-sigs/karpenter checkout> <kind cluster name>
# Needs: kubectl, helm, ko and go on the PATH.
set -euo pipefail

src=${1:?path to a kubernetes-sigs/karpenter checkout}
cluster=${2:?kind cluster name}
export KIND_CLUSTER_NAME=$cluster

# The KWOK controller that simulates the nodes and their pods.
# The script asks for 2 CPU and 4 GiB by default, which does not fit on a small CI runner.
(cd "$src" && CPU_RESOURCES=500m MEMORY_RESOURCES=1Gi ./hack/install-kwok.sh)
kubectl -n kube-system rollout status deploy/kwok-controller-a --timeout=180s || {
  kubectl -n kube-system get pods -o wide >&2 || true
  kubectl -n kube-system describe pod -l app=kwok-controller >&2 || true
  exit 1
}

# Build the Karpenter KWOK controller and load the image straight into the kind nodes.
image=$(cd "$src" && KO_DOCKER_REPO=kind.local ko build sigs.k8s.io/karpenter/kwok)
repository=${image%%@*}
repository=${repository%%:*}
echo "ko built $image, the repository is $repository"

kubectl apply --server-side --force-conflicts -f "$src/kwok/charts/crds"

# The deployment template of this chart version reads staticCapacity and capacityBuffer, but
# its values.yaml does not define them, so they must be set or the controller fails to start.
helm upgrade --install karpenter "$src/kwok/charts" \
  --namespace kube-system --skip-crds \
  --set controller.image.repository="$repository" \
  --set controller.image.tag=latest \
  --set logLevel=debug \
  --set settings.featureGates.staticCapacity=false \
  --set settings.featureGates.capacityBuffer=false \
  --wait --timeout 5m || {
  echo "Karpenter did not become ready. Pod state and logs:" >&2
  kubectl -n kube-system get pods -o wide >&2 || true
  kubectl -n kube-system describe pod -l app.kubernetes.io/name=karpenter >&2 || true
  kubectl -n kube-system logs -l app.kubernetes.io/name=karpenter --tail=100 --all-containers >&2 || true
  kubectl -n kube-system logs -l app.kubernetes.io/name=karpenter --previous --tail=100 --all-containers >&2 || true
  exit 1
}

# Like the system node group on EKS: keep test pods off the kind node that runs the
# controllers, so they need a Karpenter node. The controllers tolerate this taint.
kubectl taint nodes --all CriticalAddonsOnly=true:NoSchedule --overwrite
