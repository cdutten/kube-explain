# Where Kyverno falls short

Notes collected while building the first sketch. Each item is a candidate
requirement for a custom tool (or a reason to stay with Kyverno).

## 1. Cluster shape is invisible offline (not attempted yet)

The most valuable warnings depend on the cluster, not on the manifest:

- "3 replicas + `DoNotSchedule` on zone + your node selector only matches nodes
  in 2 zones ⇒ the 3rd Pod is Pending forever."
- "This Pod requests 6Gi but the largest node in the pool has 5.5Gi
  *allocatable* (not capacity) ⇒ Pending forever."

In a cluster, a ValidatingPolicy can call `resource.List('v1', 'nodes', '')`.
Offline, nodes would have to come from a mocked Context file that someone keeps
in sync with the real node pools. Even with the data available, simulating
spread skew, `minDomains`, `nodeAffinityPolicy` and allocatable math in CEL is
unpleasant to write and to test.
**Custom-tool candidate:** take a cluster snapshot (or a small "cluster shape"
YAML) and reuse the real scheduler plugins (or kube-scheduler-simulator) to
answer "where would these Pods go, and which would stay Pending?".

## 2. Cross-resource checks work, but only with mocked state

`pdb-no-unkillable-pods` compares a PDB with the replicas of the workloads it
selects, through `resource.List`. It works in tests with a `Context` file, and
`scripts/check.sh` builds that context from the files being checked. Friction
found:

- The CLI's fake cluster errors when you list a kind that has **no** objects in
  the context (`statefulsets.apps resource not found`) instead of returning an
  empty list. We add placeholder objects to work around it.
- Only workloads in the files you pass are visible. A PDB checked alone, with
  its Deployment in another repo, silently skips the replica check.
- Replicas come from `spec.replicas`. An HPA-managed Deployment (where the HPA
  `minReplicas` is what matters) is not considered.
- The PDB selector supports `matchLabels` only. `matchExpressions` is ignored.

## 3. Messages are static

`messageExpression` (which could print the actual values, e.g. "minAvailable 3
>= 3 replicas") must be a single line. Multi-line messages make it fall back to
the static `message`. We chose readable multi-line WHAT/WHY/FIX text over
dynamic values. A custom tool could do both.

## 4. Audit vs Deny only matters in-cluster

`kyverno apply` exits 1 on any failure, including rules that are only `Audit`.
CI cannot tell "must fix" from "worth knowing" by the exit code alone. It would
need to parse the `-p` policy report and check `severity`/the policy's
validationActions.

## 5. API churn

`kyverno.io/v1 ClusterPolicy` was deprecated in 1.19 and removed in 1.20, so
this repo uses `policies.kyverno.io/v1 ValidatingPolicy` (CEL only). Most
community examples online still use ClusterPolicy and JMESPath, which makes
it harder for newcomers to contribute rules.
