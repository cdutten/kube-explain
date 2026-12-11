# kube-explain

Kubernetes policies that **explain** instead of just complaining.

Developers often have the right Kubernetes features available but don't know
how they behave: topology spread constraints that leave Pods `Pending`, limits
that people think affect scheduling, PDBs that silently block every node drain.
Each rule here prints:

```
WHAT: what is wrong in your manifest
WHY:  what will actually happen at schedule/run time
FIX:  the concrete YAML change
DOCS: the Kubernetes docs page
```

Built on [Kyverno](https://kyverno.io) `ValidatingPolicy` (CEL). Everything
runs offline with the Kyverno CLI: no cluster and no Docker needed. The same
policies can be installed into a cluster running Kyverno as admission control.

## Quick start

```bash
make install                        # downloads the pinned kyverno CLI into ./bin
make demo                           # explain everything wrong in examples/bad-deployment.yaml
make check FILE=path/to/app.yaml    # check your own manifests
make test                           # run the policy test suite
```

### Cluster-shape rules offline

These rules read your real nodes. In a cluster they list them live. Offline,
save a snapshot (labels, taints and allocatable only) and pass it in:

```bash
make snapshot-nodes                                   # from the cluster kubectl points at
make check FILE=app.yaml NODES=cluster/nodes.yaml
```

Without `NODES` they stay silent. In a real cluster Kyverno also needs read
access to Nodes: apply [`cluster/rbac-read-nodes.yaml`](cluster/rbac-read-nodes.yaml).

### Trying it in a real cluster (optional)

Needs Docker. Creates a 4-node [kind](https://kind.sigs.k8s.io) cluster (3 workers
labelled as zones), installs Kyverno 1.19.2 and applies everything here:

```bash
make cluster-up     # ~2 min; installs kind/kubectl/helm into ./bin first
make e2e            # 15 live checks: Deny, live lookups, exceptions, Pending demo, cluster-shape predictions
make cluster-down
```

### Reading the output

`make check` groups issues by resource, sorts them by severity, wraps to your
terminal and marks rules that would be **BLOCKED** at admission:

```
12 issues in 3 resources  ·  4 high, 6 medium, 2 low  ·  1 would be BLOCKED

shop/Deployment/checkout   7 issues
  HIGH   Containers must set CPU and memory requests  require-requests
      What  a container is missing resources.requests.cpu and/or resources.requests.memory.
      Why   REQUESTS (not limits) decide which node a Pod is scheduled on: ...
      Fix   set requests to what the app needs under normal load, e.g. ...
      Docs  https://kubernetes.io/docs/...
```

| Option | Effect |
|---|---|
| `make check FILE=x.yaml BRIEF=1` | one line per issue (what only) |
| `RAW=1 scripts/check.sh x.yaml` | the Kyverno CLI's own output |
| `NO_COLOR=1` / `FORCE_COLOR=1` | turn colour off / on when piped |

## Rules

| Policy | Area | Action | Catches |
|---|---|---|---|
| `spread-selector-matches-pod` | Topology spread | Audit | Spread selector doesn't match the Pod's labels, so the constraint does nothing |
| `spread-matchlabelkeys-hash` | Topology spread | Audit | Missing `matchLabelKeys: [pod-template-hash]`, so the spread skews during rollouts |
| `spread-donotschedule-risk` | Topology spread | Audit | `DoNotSchedule` on zone/hostname, which can leave Pods Pending forever |
| `require-requests` | Resources | Audit | Missing CPU/memory requests (scheduling, BestEffort QoS) |
| `require-memory-limit` | Resources | Audit | No memory limit, so one leak can evict neighbours |
| `cpu-limit-throttling` | Resources | Audit | CPU limit set, causing latency from throttling (informational) |
| `requests-close-to-limits` | Resources | Audit | Request < 25% of limit, so the node is overcommitted |
| `require-readiness-probe` | Availability | Audit | No readiness probe, so traffic arrives before the app is ready |
| `liveness-not-equal-readiness` | Availability | Audit | Same check for liveness and readiness, causing restart loops |
| `single-replica` | Availability | Audit | `replicas: 1`, so there is downtime on every drain |
| `pdb-no-unkillable-pods` | Availability | **Deny** | PDB allows zero evictions (`maxUnavailable: 0`, `minAvailable: 100%`, or `minAvailable >= replicas`) |

**Cluster shape** (needs node data, see below)

| Policy | Action | Catches |
|---|---|---|
| `spread-feasible-for-cluster` | Audit | Hard topology spread that your actual nodes can't satisfy, e.g. "3 replicas but only 2 can be placed: zone-c's nodes are tainted", or fewer domains than `minDomains` |
| `pod-fits-some-node` | Audit | Requests larger than every eligible node's *allocatable*, or a `nodeSelector`/taint that leaves no node, so the Pod is Pending forever (also names a big-enough node excluded by a taint) |

Pod rules are auto-generated for Deployments, StatefulSets, DaemonSets, Jobs
and CronJobs.

## Requesting an exception

`pdb-no-unkillable-pods` is the only blocking rule. Unkillable Pods stall node
drains and cluster upgrades for everyone, so they need an explicit, reviewed
exception:

1. Copy [`exceptions/shop-legacy-db.yaml`](exceptions/shop-legacy-db.yaml) to
   `exceptions/<namespace>-<name>.yaml`.
2. Fill in the `kube-explain/*` annotations: owner, reason, ticket, and an
   **expiry date**.
3. Keep `metadata.namespace: policy-exceptions` and scope `matchConditions` to
   exactly your PDB (namespace + name).
4. Open a PR. Approval of the PR is the approval of the exception.

In a cluster, Kyverno must run with PolicyExceptions enabled **and restricted to
the central namespace** (Helm: `features.policyExceptions.enabled=true`,
`features.policyExceptions.namespace=policy-exceptions`; `scripts/cluster.sh`
does this). Verified: an exception created in a team's own namespace is ignored,
so teams cannot approve their own exceptions. Never set the namespace to `*`.

## Layout

```
policies/<area>/*.yaml   ValidatingPolicies (topology-spread, resources, availability, cluster-shape)
tests/<policy>/          kyverno-test.yaml + good/bad resources (+ mocked context)
exceptions/              approved PolicyExceptions (deployed to the policy-exceptions namespace)
cluster/                 kind config for the optional real-cluster test
examples/                bad and good manifests for the demo
scripts/                 CLI install, check wrapper, cluster + e2e scripts
docs/limitations.md      what Kyverno can't do (yet) → custom-tool backlog
```

## Adding a rule

1. Add `policies/<area>/<name>.yaml`, following the WHAT/WHY/FIX/DOCS message format.
2. Add `tests/<name>/` with at least one passing and one failing resource.
3. `make test`.
