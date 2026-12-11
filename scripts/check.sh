#!/usr/bin/env bash
# Usage: [NODES=nodes.yaml] [BRIEF=1] [RAW=1] scripts/check.sh <manifest.yaml> [more.yaml ...]
#
# NODES: optional snapshot of your cluster's nodes (scripts/snapshot-nodes.sh).
# Without it the cluster-shape rules (policies/cluster-shape) have no node data
# and stay silent.
#
# Runs every policy against the given manifests and prints the explanations.
# Cross-resource rules (e.g. PDB vs replicas) need "cluster state". Offline we
# use the Deployments/StatefulSets in the files you pass as that state, so a
# PDB is checked against the workload defined next to it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KYVERNO="$ROOT/bin/kyverno"
[[ -x "$KYVERNO" ]] || { echo "kyverno CLI missing, run: make install" >&2; exit 1; }
(( $# > 0 )) || { echo "usage: $0 <manifest.yaml> [...]" >&2; exit 1; }
for f in "$@"; do [[ -f "$f" ]] || { echo "no such file: $f" >&2; exit 1; }; done

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/context.yaml" "${NODES:-}" "$@" <<'PY'
import sys, yaml
out, nodes_file, files = sys.argv[1], sys.argv[2], sys.argv[3:]
docs = [d for f in files for d in yaml.safe_load_all(open(f)) if d]
workloads = [d for d in docs if d.get("kind") in ("Deployment", "StatefulSet")]
# The CLI's fake cluster only knows kinds present in the context: listing a
# kind with no objects errors instead of returning []. Placeholders in an
# unused namespace make both kinds "exist" (see docs/limitations.md).
for kind in ("Deployment", "StatefulSet"):
    workloads.append({"apiVersion": "apps/v1", "kind": kind,
        "metadata": {"name": "placeholder", "namespace": "kube-explain-placeholder"},
        "spec": {"replicas": 0, "selector": {"matchLabels": {"x": "y"}},
                 "template": {"metadata": {"labels": {"x": "y"}}, "spec": {"containers": []}}}})
# Nodes: real snapshot if given, else one placeholder (the rules ignore it).
nodes = []
if nodes_file:
    for d in yaml.safe_load_all(open(nodes_file)):
        if not d: continue
        nodes += d["items"] if d.get("kind") == "List" else [d]
    nodes = [n for n in nodes if n.get("kind") == "Node"]
if not nodes:
    nodes = [{"apiVersion": "v1", "kind": "Node",
              "metadata": {"name": "placeholder", "labels": {"kube-explain/placeholder": "true"}},
              "spec": {}, "status": {"allocatable": {"cpu": "0", "memory": "0"}}}]
workloads += nodes
yaml.safe_dump({"apiVersion": "cli.kyverno.io/v1alpha1", "kind": "Context",
                "metadata": {"name": "context"}, "spec": {"resources": workloads}},
               open(out, "w"), sort_keys=False)
PY

args=(apply "$ROOT/policies" --context-file "$tmp/context.yaml")
for f in "$@"; do args+=(--resource "$f"); done
for e in "$ROOT"/exceptions/*.yaml; do [[ -e "$e" ]] && args+=(--exception "$e"); done
# RAW=1 prints the CLI's own output. Otherwise render the structured report for
# humans (grouped, sorted by severity, wrapped). BRIEF=1 gives one line per issue.
if [[ -n "${RAW:-}" ]]; then exec "$KYVERNO" "${args[@]}"; fi
rc=0
report="$("$KYVERNO" "${args[@]}" -p 2>"$tmp/stderr")" || rc=$?
if [[ "$report" != *"results:"* ]]; then   # not a report: show what the CLI said
  cat "$tmp/stderr" >&2; printf '%s\n' "$report"; exit $(( rc == 0 ? 1 : rc ))
fi
fmt=("$ROOT/scripts/format-report.py"); [[ -n "${BRIEF:-}" ]] && fmt+=(--brief)
"${fmt[@]}" <<<"$report"
