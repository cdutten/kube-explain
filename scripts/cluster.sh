#!/usr/bin/env bash
# Local test cluster: kind (3 zoned workers) + Kyverno + our policies and exceptions.
# Usage: scripts/cluster.sh up | down
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="$ROOT/cluster/kubeconfig"
NAME=kube-explain
KUBECTL="$ROOT/bin/kubectl"; HELM="$ROOT/bin/helm"; KIND="$ROOT/bin/kind"
KYVERNO_CHART_VERSION="${KYVERNO_CHART_VERSION:-3.9.2}"   # chart 3.9.2 = Kyverno v1.19.2
EXCEPTION_NS=policy-exceptions

[[ -x "$KIND" && -x "$KUBECTL" && -x "$HELM" ]] || { echo "run scripts/install-cluster-tools.sh first" >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "docker is not reachable (is the daemon running, are you in the docker group?)" >&2; exit 1; }

up() {
  if "$KIND" get clusters 2>/dev/null | grep -qx "$NAME"; then
    echo "cluster $NAME already exists"
    "$KIND" export kubeconfig --name "$NAME" --kubeconfig "$KUBECONFIG" >/dev/null
  else
    "$KIND" create cluster --name "$NAME" --config "$ROOT/cluster/kind-config.yaml" --kubeconfig "$KUBECONFIG"
  fi
  "$KUBECTL" wait --for=condition=Ready nodes --all --timeout=180s

  "$HELM" repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
  "$HELM" repo update kyverno >/dev/null
  # Exceptions are honored ONLY from one central namespace, so teams cannot
  # approve their own exceptions by creating them in their own namespaces.
  "$HELM" upgrade --install kyverno kyverno/kyverno --version "$KYVERNO_CHART_VERSION" \
    -n kyverno --create-namespace \
    --set features.policyExceptions.enabled=true \
    --set features.policyExceptions.namespace="$EXCEPTION_NS" \
    --wait --timeout 8m

  "$KUBECTL" create namespace "$EXCEPTION_NS" --dry-run=client -o yaml | "$KUBECTL" apply -f -
  "$KUBECTL" apply -f "$ROOT/cluster/rbac-read-nodes.yaml"   # cluster-shape rules need to list Nodes
  "$KUBECTL" apply -R -f "$ROOT/policies/"
  "$KUBECTL" apply -f "$ROOT/exceptions/"
  "$KUBECTL" wait --for=jsonpath='{.status.conditionStatus.ready}'=true validatingpolicy --all --timeout=120s
  echo "ready. use: export KUBECONFIG=$KUBECONFIG"
}

down() { "$KIND" delete cluster --name "$NAME"; rm -f "$KUBECONFIG"; }

case "${1:-}" in
  up) up ;;
  down) down ;;
  *) echo "usage: $0 up|down" >&2; exit 1 ;;
esac
