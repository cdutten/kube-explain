# Where Kyverno falls short

## Verified in a real cluster (kind, Kyverno 1.19.2)

`make e2e` checks these against a live cluster:

- `Deny` works at admission and the WHAT/WHY/FIX message is shown to the
  developer in the `kubectl apply` error.
- `resource.List` works for real at admission (the admission controller can list
  Deployments/StatefulSets without extra RBAC), so the PDB-vs-replicas rule is
  enforced against actual cluster state, not only mocked data.
- Audit rules never block: Deployments with missing requests/probes are
  admitted, and the findings appear in `PolicyReport`s. Auto-generated rules
  cover Deployments, and Pod-level reports appear for the Pods they create.
- PolicyExceptions: with exceptions restricted to `policy-exceptions`, an
  exception created in a team namespace is **ignored** (Kyverno only warns
  "resource namespace must match the defined namespace"). One in the central
  namespace works, and only for the PDB named in `matchConditions`.
- `DoNotSchedule` really strands Pods: with `zone-c` tainted, 1 of 3 replicas
  stays `Pending` ("2 node(s) didn't match pod topology spread constraints"),
  while `ScheduleAnyway` runs all 3.

Surprises found while doing it:

- **Requests default to limits.** A container with `limits.cpu` but no
  `requests.cpu` gets `requests.cpu = limits.cpu` when the Pod is admitted. The
  `Deployment` fails `require-requests`, but its Pods pass it, and they reserve
  the whole limit when scheduling. `require-requests` should explain this
  (candidate wording change).
- Policy reports lag by tens of seconds; counting them immediately after an
  apply gives partial results.
- `kubectl wait` on a ValidatingPolicy must use
  `.status.conditionStatus.ready`, not `.status.ready`.
- The Kyverno chart marks `kyverno.io/v1 PolicyException` as deprecated, so we
  use `policies.kyverno.io/v1` for everything.

Notes collected while building the first sketch. Each item is a candidate
requirement for a custom tool (or a reason to stay with Kyverno).

## 1. Cluster shape (prototyped: `policies/cluster-shape/`)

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
**Prototype result:** it IS doable in Kyverno for the common cases, and the
live check matched the scheduler (3 replicas, zone-c tainted: the policy said
"can only place 2", the scheduler ran 2 and left 1 Pending). What it costs:

- `spread-feasible-for-cluster` and `pod-fits-some-node` are ~100 lines of CEL
  each (domain counting, taint/toleration matching, quantity math). Hard to
  read, review and extend compared with Go scheduler code.
- CEL quirks hit: `resource.List(...).items` is `any` (needs `dyn()`); map
  literals need `dyn()` values; manifest numbers arrive as doubles offline (needs
  `int()`); `string(list)` does not exist (use `join`).
- Kyverno cannot read Nodes by default: add `cluster/rbac-read-nodes.yaml`, or
  the rules error with "nodes is forbidden".
- Dynamic messages must be one line, so cluster-aware messages are single-line
  `A | B | C`. `kyverno test` does not check message text, so
  `scripts/test-messages.sh` greps the rendered output (it caught a real bug).
- Offline needs a node snapshot (`make snapshot-nodes`) that goes stale.
- **Not modelled** (the simplifications): current usage by other Pods (a node
  can be full yet count as "usable"), `nodeAffinity`/`nodeAffinityPolicy`/
  `nodeTaintsPolicy`, `matchLabelKeys`, multiple constraints interacting, Pod
  (anti-)affinity, init containers, ephemeral resources, PVC zone binding,
  autoscalers that would add nodes, DaemonSet overhead.

**Custom-tool candidate (still open):** take a cluster snapshot (or a small "cluster shape"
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
