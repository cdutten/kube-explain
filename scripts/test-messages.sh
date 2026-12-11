#!/usr/bin/env bash
# `kyverno test` only checks pass/fail. Dynamic messages (messageExpression) can
# still fail to evaluate, so this runs the cluster-shape fixtures and asserts on
# the rendered text.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fails=0

run() { # <test-dir> <policy-file>
  "$ROOT/bin/kyverno" apply "$ROOT/policies/cluster-shape/$2" \
    -r "$ROOT/tests/$1/resources.yaml" --context-file "$ROOT/tests/$1/context.yaml" 2>&1
}
expect() { # <label> <output> <resource> <substring>
  local block
  block="$(grep -A1 -F "resource default/$3 failed" <<<"$2")"
  if grep -qF -- "$4" <<<"$block"; then echo "  PASS  $1"; else echo "  FAIL  $1: missing '$4'"; fails=$((fails + 1)); fi
}

spread="$(run spread-feasible-for-cluster spread-feasible-for-cluster.yaml)"
fits="$(run pod-fits-some-node pod-fits-some-node.yaml)"

for label_out in "spread:$spread" "fits:$fits"; do
  if grep -qE 'failed to evaluate|error: [1-9]|message: .error' <<<"${label_out#*:}"; then
    echo "  FAIL  ${label_out%%:*}: message/expression evaluation error"; fails=$((fails + 1))
  else echo "  PASS  ${label_out%%:*}: no evaluation errors"; fi
done

expect "spread: names the unusable zone"      "$spread" Deployment/bad-three-replicas "domain(s) zone-c"
expect "spread: says how many fit"            "$spread" Deployment/bad-three-replicas "can only place 2 of them"
expect "spread: suggests lowering replicas"   "$spread" Deployment/bad-three-replicas "lower replicas to 2"
expect "spread: explains minDomains"          "$spread" Deployment/bad-mindomains "minDomains is 5"
expect "spread: no 'lower to 0' advice"       "$spread" Deployment/bad-too-big "use ScheduleAnyway |"
expect "spread: missing label key"            "$spread" Deployment/bad-missing-label "no node matches this Pod and has the label example.com/rack"
expect "fits: shows largest allocatable"      "$fits" Pod/bad-too-much-memory "largest eligible: 4 CPU, 8192Mi"
expect "fits: points at the tainted big node" "$fits" Pod/bad-big-no-toleration "node-c1 is big enough but has a taint"
expect "fits: nodeSelector matches nobody"    "$fits" Pod/bad-selector-nobody "no node has the labels in this Pod's nodeSelector"

# The human-readable report (scripts/check.sh -> format-report.py)
out="$("$ROOT/scripts/check.sh" "$ROOT/examples/bad-deployment.yaml")"; rc=$?
[[ $rc -eq 1 ]] && echo "  PASS  check: bad example exits 1" || { echo "  FAIL  check: bad example exit $rc"; fails=$((fails + 1)); }
for want in "12 issues in 3 resources" "1 would be BLOCKED" "must allow at least one eviction BLOCKED" "Why   " "Fix   "; do
  grep -qF -- "$want" <<<"$out" && echo "  PASS  check: shows '$want'" || { echo "  FAIL  check: missing '$want'"; fails=$((fails + 1)); }
done
out="$("$ROOT/scripts/check.sh" "$ROOT/examples/good-deployment.yaml")"; rc=$?
[[ $rc -eq 0 && $out == *"No issues found"* ]] && echo "  PASS  check: good example is clean, exit 0" || { echo "  FAIL  check: good example rc=$rc"; fails=$((fails + 1)); }
"$ROOT/scripts/check.sh" /nonexistent.yaml >/dev/null 2>&1 && { echo "  FAIL  check: missing file should fail"; fails=$((fails + 1)); } || echo "  PASS  check: missing file is a clean error"

(( fails == 0 )) && echo "messages OK" || echo "messages FAILED ($fails)"
exit $(( fails > 0 ))
