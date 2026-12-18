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
(cd "$src" && ./hack/install-kwok.sh)

# Build the Karpenter KWOK controller and load the image straight into the kind nodes.
image=$(cd "$src" && KO_DOCKER_REPO=kind.local ko build sigs.k8s.io/karpenter/kwok)
repository=${image%%:*}

kubectl apply --server-side --force-conflicts -f "$src/kwok/charts/crds"
helm upgrade --install karpenter "$src/kwok/charts" \
  --namespace kube-system --skip-crds \
  --set controller.image.repository="$repository" \
  --set controller.image.tag=latest \
  --set logLevel=debug \
  --wait --timeout 5m

# Like the system node group on EKS: keep test pods off the kind node that runs the
# controllers, so they need a Karpenter node. The controllers tolerate this taint.
kubectl taint nodes --all CriticalAddonsOnly=true:NoSchedule --overwrite
