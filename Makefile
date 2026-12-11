.PHONY: install test check demo

KYVERNO := bin/kyverno

install: ## Download the pinned Kyverno CLI into ./bin
	@scripts/install-kyverno.sh

test: install ## Run every policy test in tests/ (+ message assertions)
	@$(KYVERNO) test tests/
	@scripts/test-messages.sh

check: install ## Explain problems in a manifest: make check FILE=path.yaml [NODES=cluster/nodes.yaml] [BRIEF=1]
	@test -n "$(FILE)" || (echo "usage: make check FILE=path/to/manifest.yaml" && exit 1)
	@NODES=$(NODES) BRIEF=$(BRIEF) scripts/check.sh $(FILE)

demo: install ## Run the checks against a deliberately bad example
	@scripts/check.sh examples/bad-deployment.yaml || true

.PHONY: cluster-tools cluster-up cluster-down e2e

cluster-tools: ## Install kind, kubectl, helm into ./bin (Docker must already be installed)
	@scripts/install-cluster-tools.sh

cluster-up: cluster-tools ## Create the kind cluster, install Kyverno, apply policies
	@scripts/cluster.sh up

cluster-down: ## Delete the kind cluster
	@scripts/cluster.sh down

e2e: ## Run end-to-end checks against the live cluster
	@scripts/e2e.sh

.PHONY: snapshot-nodes

snapshot-nodes: ## Save the current cluster's nodes to cluster/nodes.yaml for offline cluster-shape checks
	@scripts/snapshot-nodes.sh
