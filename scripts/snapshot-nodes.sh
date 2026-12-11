#!/usr/bin/env bash
# Saves the nodes of the cluster kubectl currently points at (or the local kind
# cluster) so `make check NODES=cluster/nodes.yaml` can predict scheduling offline.
# Only scheduling-relevant fields are kept (labels, taints, allocatable): no IPs,
# node info, images or annotations.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="${KUBECONFIG:-$ROOT/cluster/kubeconfig}"
OUT="${1:-$ROOT/cluster/nodes.yaml}"
"$ROOT/bin/kubectl" get nodes -o json | python3 -c '
import json, sys, yaml
nodes = []
for n in json.load(sys.stdin)["items"]:
    nodes.append({"apiVersion": "v1", "kind": "Node",
        "metadata": {"name": n["metadata"]["name"], "labels": n["metadata"].get("labels", {})},
        "spec": {"taints": n["spec"].get("taints", [])},
        "status": {"allocatable": n["status"]["allocatable"]}})
yaml.safe_dump_all(nodes, sys.stdout, sort_keys=False)
' > "$OUT"
echo "wrote $(grep -c '^kind: Node' "$OUT") node(s) to $OUT"
