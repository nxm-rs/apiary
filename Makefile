# Apiary Makefile
# Local development helpers for Kurtosis testing

# Settings
ENCLAVE_NAME ?= apiary-local
APIARIST_DIR := ../apiarist
BEE_DIR := ../bee
APIARIST_IMAGE ?= apiarist:local
BEE_IMAGE ?= bee:local

.PHONY: help run run-local run-minimal clean logs status build-apiarist build-bee

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN {FS = ":.*?## "}; {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}'

# ============================================================================
# Kurtosis
# ============================================================================

run: ## Run apiary with default config (uses published images)
	kurtosis run . --enclave $(ENCLAVE_NAME)

run-minimal: ## Run apiary with minimal config (uses published images)
	kurtosis run . --enclave $(ENCLAVE_NAME) --args-file network_params_minimal.json

run-local: build-apiarist build-bee ## Build local images and run apiary
	kurtosis run . --enclave $(ENCLAVE_NAME) --args-file network_params_local.json

run-stress: ## Run apiary stress test (10 nodes)
	kurtosis run . --enclave $(ENCLAVE_NAME) '{"bee_count": 10, "checks_to_run": ["pingpong", "fullconnectivity"]}'

# ============================================================================
# Build Dependencies
# ============================================================================

build-apiarist: ## Build apiarist Docker image locally
	@echo "Building apiarist:local..."
	cd $(APIARIST_DIR) && docker build -t $(APIARIST_IMAGE) .
	@echo ""
	@echo "Built: $(APIARIST_IMAGE)"

build-bee: ## Build bee Docker image locally (from source with local fixes)
	@echo "Building bee:local from source..."
	cd $(BEE_DIR) && make docker-build BEE_IMAGE=$(BEE_IMAGE)
	@echo ""
	@echo "Built: $(BEE_IMAGE)"

# ============================================================================
# Monitoring
# ============================================================================

logs: ## Show all service logs
	kurtosis service logs $(ENCLAVE_NAME) apiarist -f

logs-bootnode: ## Show bootnode logs
	kurtosis service logs $(ENCLAVE_NAME) bootnode -f

logs-reth: ## Show reth logs
	kurtosis service logs $(ENCLAVE_NAME) reth-swap -f

logs-bee-%: ## Show bee-N logs (e.g., make logs-bee-0)
	kurtosis service logs $(ENCLAVE_NAME) bee-$* -f

status: ## Check apiarist status
	@PORT=$$(kurtosis port print $(ENCLAVE_NAME) apiarist api 2>/dev/null | cut -d':' -f2) && \
	if [ -n "$$PORT" ]; then \
		curl -s http://localhost:$$PORT/status | jq .; \
	else \
		echo "Error: Could not find apiarist port. Is the enclave running?"; \
	fi

results: ## Get apiarist test results
	@PORT=$$(kurtosis port print $(ENCLAVE_NAME) apiarist api 2>/dev/null | cut -d':' -f2) && \
	if [ -n "$$PORT" ]; then \
		curl -s http://localhost:$$PORT/results | jq .; \
	else \
		echo "Error: Could not find apiarist port. Is the enclave running?"; \
	fi

metrics: ## Get apiarist Prometheus metrics
	@PORT=$$(kurtosis port print $(ENCLAVE_NAME) apiarist api 2>/dev/null | cut -d':' -f2) && \
	if [ -n "$$PORT" ]; then \
		curl -s http://localhost:$$PORT/metrics; \
	else \
		echo "Error: Could not find apiarist port. Is the enclave running?"; \
	fi

# ============================================================================
# Service Access
# ============================================================================

port-bootnode: ## Print bootnode API port
	kurtosis port print $(ENCLAVE_NAME) bootnode api

port-reth: ## Print reth HTTP RPC port
	kurtosis port print $(ENCLAVE_NAME) reth-swap http-rpc

port-apiarist: ## Print apiarist API port
	kurtosis port print $(ENCLAVE_NAME) apiarist api

port-grafana: ## Print Grafana port
	kurtosis port print $(ENCLAVE_NAME) grafana http

shell-%: ## Open shell in service (e.g., make shell-bootnode)
	kurtosis service shell $(ENCLAVE_NAME) $*

inspect-%: ## Inspect service (e.g., make inspect-bootnode)
	kurtosis service inspect $(ENCLAVE_NAME) $*

# ============================================================================
# Cleanup
# ============================================================================

clean: ## Remove the local Kurtosis enclave
	kurtosis enclave rm $(ENCLAVE_NAME) --force || true

clean-all: ## Remove all Kurtosis enclaves
	kurtosis clean -a
