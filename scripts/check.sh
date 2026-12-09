#!/usr/bin/env bash
# Usage: scripts/check.sh <manifest.yaml> [more.yaml ...]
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

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
python3 - "$tmp/context.yaml" "$@" <<'PY'
import sys, yaml
out, files = sys.argv[1], sys.argv[2:]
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
yaml.safe_dump({"apiVersion": "cli.kyverno.io/v1alpha1", "kind": "Context",
                "metadata": {"name": "context"}, "spec": {"resources": workloads}},
               open(out, "w"), sort_keys=False)
PY

args=(apply "$ROOT/policies" --context-file "$tmp/context.yaml")
for f in "$@"; do args+=(--resource "$f"); done
for e in "$ROOT"/exceptions/*.yaml; do [[ -e "$e" ]] && args+=(--exception "$e"); done
"$KYVERNO" "${args[@]}"
