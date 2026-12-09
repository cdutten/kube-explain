#!/usr/bin/env bash
# End-to-end checks against the live kind cluster (scripts/cluster.sh up first).
# Verifies what the offline CLI tests cannot: real admission (Deny), live
# resource.List lookups, the exception flow, audit-only behaviour, and that
# DoNotSchedule really leaves Pods Pending.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export KUBECONFIG="$ROOT/cluster/kubeconfig"
K="$ROOT/bin/kubectl"
NS=e2e-shop
IMG=registry.k8s.io/pause:3.10
fails=0

pass() { echo "  PASS  $1"; }
fail() { echo "  FAIL  $1"; fails=$((fails + 1)); }

cleanup() {
  "$K" taint node kube-explain-worker3 e2e=full:NoSchedule- >/dev/null 2>&1
  "$K" delete namespace "$NS" --wait=false >/dev/null 2>&1
  "$K" delete policyexception -n policy-exceptions e2e-legacy-db >/dev/null 2>&1
}
trap cleanup EXIT

# expect <admitted|denied> <label> ; manifest on stdin
expect() {
  local want="$1" label="$2" out rc
  out="$("$K" apply -f - 2>&1)"; rc=$?
  if [[ $want == admitted && $rc -eq 0 ]]; then pass "$label admitted"
  elif [[ $want == denied && $rc -ne 0 && $out == *"denied the request"* ]]; then pass "$label denied"
  else fail "$label: wanted $want, got rc=$rc: ${out:0:200}"; fi
}

pdb() { # name, field, app
  printf 'apiVersion: policy/v1\nkind: PodDisruptionBudget\nmetadata: {name: %s, namespace: %s}\nspec:\n  %s\n  selector: {matchLabels: {app: %s}}\n' "$1" "$NS" "$2" "$3"
}
deploy() { # name, whenUnsatisfiable
  cat <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: $1, namespace: $NS}
spec:
  replicas: 3
  selector: {matchLabels: {app: $1}}
  template:
    metadata: {labels: {app: $1}}
    spec:
      topologySpreadConstraints:
        - {maxSkew: 1, topologyKey: topology.kubernetes.io/zone, whenUnsatisfiable: $2, labelSelector: {matchLabels: {app: $1}}}
      containers: [{name: c, image: $IMG}]
EOF
}

"$K" create namespace "$NS" >/dev/null 2>&1 || true

echo "== live workloads (state for the PDB replica lookup)"
cat <<EOF | "$K" apply -f - >/dev/null
apiVersion: apps/v1
kind: Deployment
metadata: {name: web, namespace: $NS}
spec:
  replicas: 3
  selector: {matchLabels: {app: web}}
  template:
    metadata: {labels: {app: web}}
    spec: {containers: [{name: web, image: $IMG}]}
---
apiVersion: apps/v1
kind: StatefulSet
metadata: {name: db, namespace: $NS}
spec:
  replicas: 1
  serviceName: db
  selector: {matchLabels: {app: db}}
  template:
    metadata: {labels: {app: db}}
    spec: {containers: [{name: db, image: $IMG}]}
EOF

echo "== PDB rule (Deny)"
pdb ok-max-unavailable 'maxUnavailable: 1' web | expect admitted "maxUnavailable: 1"
pdb ok-min-available 'minAvailable: 2' web | expect admitted "minAvailable 2 of 3 replicas"
pdb bad-zero 'maxUnavailable: 0' web | expect denied "maxUnavailable: 0"
pdb bad-100 'minAvailable: "100%"' web | expect denied "minAvailable: 100%"
pdb bad-eq 'minAvailable: 3' web | expect denied "minAvailable 3 of 3 replicas (live lookup)"
pdb bad-db 'minAvailable: 1' db | expect denied "minAvailable 1 of 1 replica (StatefulSet, live lookup)"

echo "== exceptions"
exc() { # namespace
  cat <<EOF
apiVersion: policies.kyverno.io/v1
kind: PolicyException
metadata: {name: e2e-legacy-db, namespace: $1}
spec:
  policyRefs: [{name: pdb-no-unkillable-pods, kind: ValidatingPolicy}]
  matchConditions:
    - name: only-this-pdb
      expression: "object.kind == 'PodDisruptionBudget' && object.metadata.namespace == '$NS' && object.metadata.name == 'approved-db'"
EOF
}
exc "$NS" | "$K" apply -f - >/dev/null 2>&1; sleep 5
pdb approved-db 'minAvailable: 1' db | expect denied "exception in a team namespace is ignored"
"$K" delete policyexception -n "$NS" e2e-legacy-db >/dev/null 2>&1
exc policy-exceptions | "$K" apply -f - >/dev/null; sleep 5
pdb approved-db 'minAvailable: 1' db | expect admitted "exception in central namespace honored"
pdb other-db 'minAvailable: 1' db | expect denied "exception does not cover other PDBs"

echo "== audit rules do not block"
deploy audit-only ScheduleAnyway | expect admitted "Deployment without requests/probes"

echo "== DoNotSchedule really leaves Pods Pending (zone-c has no capacity)"
"$K" taint node kube-explain-worker3 e2e=full:NoSchedule --overwrite >/dev/null
deploy hard DoNotSchedule | "$K" apply -f - >/dev/null
deploy soft ScheduleAnyway | "$K" apply -f - >/dev/null
for _ in $(seq 30); do
  running_soft=$("$K" get pods -n "$NS" -l app=soft --no-headers 2>/dev/null | grep -c Running)
  running_hard=$("$K" get pods -n "$NS" -l app=hard --no-headers 2>/dev/null | grep -c Running)
  [[ $running_soft -eq 3 && $running_hard -ge 2 ]] && break; sleep 2
done
pending_hard=$("$K" get pods -n "$NS" -l app=hard --no-headers | grep -c Pending)
[[ $running_soft -eq 3 ]] && pass "ScheduleAnyway: 3/3 Running" || fail "ScheduleAnyway: only $running_soft Running"
[[ $pending_hard -ge 1 ]] && pass "DoNotSchedule: $pending_hard Pod(s) stuck Pending" || fail "DoNotSchedule: nothing Pending"

echo; (( fails == 0 )) && echo "e2e OK" || echo "e2e FAILED ($fails)"
exit $(( fails > 0 ))
