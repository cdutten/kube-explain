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

### Trying it in a real cluster (optional)

Needs Docker. Creates a 4-node [kind](https://kind.sigs.k8s.io) cluster (3 workers
labelled as zones), installs Kyverno 1.19.2 and applies everything here:

```bash
make cluster-up     # ~2 min; installs kind/kubectl/helm into ./bin first
make e2e            # 11 live checks: Deny, live replica lookup, exceptions, Pending demo
make cluster-down
```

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
policies/<area>/*.yaml   ValidatingPolicies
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
