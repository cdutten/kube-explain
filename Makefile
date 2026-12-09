.PHONY: install test check demo

KYVERNO := bin/kyverno

install: ## Download the pinned Kyverno CLI into ./bin
	@scripts/install-kyverno.sh

test: install ## Run every policy test in tests/
	@$(KYVERNO) test tests/

check: install ## Explain problems in a manifest: make check FILE=path.yaml
	@test -n "$(FILE)" || (echo "usage: make check FILE=path/to/manifest.yaml" && exit 1)
	@scripts/check.sh $(FILE)

demo: install ## Run the checks against a deliberately bad example
	@scripts/check.sh examples/bad-deployment.yaml || true
