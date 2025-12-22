"""
Apiary - Ethereum Swarm Kurtosis Environment

The hive. Where Swarm bees live, work, and get stress-tested.

This package deploys a complete Swarm Bee testing environment including:
- Reth execution client (lightweight, fast Rust-based Ethereum client)
- Bee bootnode
- Bee nodes cluster
- Apiarist testing service
- Optional observability stack (Prometheus, Grafana, Loki)

Usage:
    kurtosis run github.com/nxm-rs/apiary
    kurtosis run github.com/nxm-rs/apiary --args-file network_params.json
    kurtosis run . --args '{"bee_count": 5, "checks_to_run": ["pingpong"]}'
"""

# Import service modules
reth = import_module("./src/reth.star")
contracts = import_module("./src/contracts.star")
keygen = import_module("./src/keygen.star")
funding = import_module("./src/funding.star")
bee = import_module("./src/bee.star")
observability = import_module("./src/observability.star")
apiarist = import_module("./src/apiarist.star")

# Default configuration
DEFAULT_CONFIG = {
    "bee_count": 3,
    "bee_image": "ethersphere/bee:latest",
    "reth_image": "ghcr.io/paradigmxyz/reth:latest",
    "network_id": 0,
    "enable_swap": True,  # Enabled - contracts are deployed automatically
    "enable_debug_api": True,
    "full_node": True,
    "verbosity": 5,
    "enable_observability": True,  # Enabled - deploys Prometheus and Grafana
    "checks_to_run": ["pingpong"],
    "apiarist_image": "ghcr.io/nxm-rs/apiarist:latest",  # Apiarist Docker image
    "check_timeout": "10m",  # Maximum time for all checks
}

def run(plan, args = {}):
    """
    Deploy Swarm Bee testing environment and run checks.

    Args:
        plan: Kurtosis plan object
        args: Configuration parameters (JSON)
            - bee_count: Number of Bee nodes to deploy (default: 3)
            - bee_image: Bee Docker image (default: ethersphere/bee:latest)
            - reth_image: Reth Docker image (default: ghcr.io/paradigmxyz/reth:latest)
            - network_id: Swarm network ID (default: 0)
            - enable_swap: Enable SWAP protocol (default: true, contracts deployed automatically)
            - enable_debug_api: Enable debug API (default: true)
            - full_node: Run as full nodes (default: true)
            - verbosity: Log verbosity level (default: 5)
            - checks_to_run: List of checks to execute (default: ["pingpong"])
            - apiarist_image: Apiarist Docker image (default: ghcr.io/nxm-rs/apiarist:latest)
            - check_timeout: Maximum time for all checks (default: 10m)

    Returns:
        Dictionary with deployment information and test results
    """

    # Merge provided args with defaults
    config = DEFAULT_CONFIG | args

    plan.print("")
    plan.print("=" * 70)
    plan.print("Apiary - Ethereum Swarm Testing Environment")
    plan.print("=" * 70)
    plan.print("")
    plan.print("Configuration:")
    plan.print("  Bee nodes:       {}".format(config["bee_count"]))
    plan.print("  Bee image:       {}".format(config["bee_image"]))
    plan.print("  Reth image:      {}".format(config["reth_image"]))
    plan.print("  Enable SWAP:     {}".format(config["enable_swap"]))
    plan.print("  Full nodes:      {}".format(config["full_node"]))
    plan.print("  Verbosity:       {}".format(config["verbosity"]))
    plan.print("  Checks to run:   {}".format(", ".join(config["checks_to_run"])))
    plan.print("")
    plan.print("=" * 70)
    plan.print("")

    # Step 1: Deploy Observability Stack (Early Deployment)
    observability_services = observability.deploy_observability_stack(plan, config)

    # Step 2: Deploy Reth execution client
    plan.print("Step 2/9: Deploying Reth Ethereum client...")
    plan.print("")
    reth_service = reth.deploy(plan, config)
    plan.print("")

    # Wait for Reth to be ready (check if it's producing blocks)
    plan.print("Waiting for Reth to start producing blocks...")
    plan.wait(
        service_name = "reth-swap",
        recipe = GetHttpRequestRecipe(
            port_id = "metrics",
            endpoint = "/metrics"
        ),
        field = "code",
        assertion = "==",
        target_value = 200,
        timeout = "2m"
    )
    plan.print("   Reth is ready")
    plan.print("")

    # Step 3: Deploy Smart Contracts
    plan.print("Step 3/9: Deploying smart contracts...")
    plan.print("")
    contract_addresses = contracts.deploy_contracts(plan, reth_service)
    plan.print("")

    # Step 4: Generate Bee Keys
    plan.print("Step 4/9: Generating Bee keystore files...")
    plan.print("")
    keygen_result = keygen.generate_bee_keys(plan, config["bee_count"])
    key_artifacts = keygen_result["key_artifacts"]
    addresses_artifact = keygen_result["addresses_artifact"]
    plan.print("")

    # Step 5: Fund Bee nodes (BEFORE starting any Bee nodes!)
    plan.print("Step 5/9: Pre-funding Bee node addresses...")
    plan.print("")
    funding.fund_bee_nodes(plan, addresses_artifact, contract_addresses["test_token"])
    plan.print("")

    # Step 6: Deploy Bee bootnode
    plan.print("Step 6/9: Deploying Bee bootnode...")
    plan.print("")
    bootnode = bee.deploy_bootnode(plan, config, reth_service, contract_addresses, key_artifacts[0])
    plan.print("")

    # Wait for bootnode to be ready
    plan.print("Waiting for bootnode to be ready...")
    plan.wait(
        service_name = "bootnode",
        recipe = GetHttpRequestRecipe(
            port_id = "api",
            endpoint = "/health"
        ),
        field = "code",
        assertion = "==",
        target_value = 200,
        timeout = "3m"
    )
    plan.print("   Bootnode is ready")
    plan.print("")

    # Step 5.5: Extract bootnode underlay address
    plan.print("Extracting bootnode P2P address...")
    bootnode_underlay = bee.extract_bootnode_underlay(plan, "bootnode")
    plan.print("   Bootnode underlay: {}".format(bootnode_underlay))
    plan.print("")

    # Step 7: Deploy Bee cluster nodes
    plan.print("Step 7/9: Deploying {} Bee node(s)...".format(config["bee_count"]))
    plan.print("")
    bee_nodes = bee.deploy_cluster(plan, config, reth_service, contract_addresses, key_artifacts, bootnode_underlay)
    plan.print("")

    # Wait for all cluster nodes to be ready
    for i in range(config["bee_count"]):
        node_name = "bee-{}".format(i)
        plan.wait(
            service_name = node_name,
            recipe = GetHttpRequestRecipe(
                port_id = "api",
                endpoint = "/health"
            ),
            field = "code",
            assertion = "==",
            target_value = 200,
            timeout = "3m"
        )
        plan.print("   {} is ready".format(node_name))

    # Step 8: Wait for peer discovery
    plan.print("Step 8/9: Waiting for peer discovery (30 seconds)...")
    plan.exec(
        service_name = "bootnode",
        recipe = ExecRecipe(command = ["sleep", "30"])
    )
    plan.print("")

    # Step 9: Run checks via apiarist
    plan.print("Step 9/9: Running integration tests...")
    test_results = apiarist.run_checks(plan, config, bootnode, bee_nodes)

    # Summary
    plan.print("")
    plan.print("=" * 70)
    plan.print("Deployment Complete!")
    plan.print("=" * 70)
    plan.print("")
    plan.print("Services deployed:")
    if observability_services:
        plan.print("  Observability Stack:")
        plan.print("     - Grafana:       http://grafana:3000 (admin/admin) [PUBLIC]")
        plan.print("     - Prometheus:    http://prometheus:9090 [internal]")
        plan.print("     - Loki:          http://loki:3100 [internal]")
        plan.print("     - Promtail:      http://promtail:9080 [internal]")
        plan.print("")
    plan.print("  Reth:            reth-swap")
    plan.print("     - HTTP RPC:      http://reth-swap:8545")
    plan.print("     - WebSocket RPC: ws://reth-swap:8546")
    plan.print("     - Metrics:       http://reth-swap:9001/metrics")
    plan.print("")
    plan.print("  Bee bootnode:    bootnode")
    plan.print("     - API (+ debug): http://bootnode:1633")
    plan.print("")
    for i in range(config["bee_count"]):
        node_name = "bee-{}".format(i)
        plan.print("  Bee node:        {}".format(node_name))
        plan.print("     - API (+ debug): http://{}:1633".format(node_name))
    plan.print("")
    plan.print("  Apiarist:        apiarist")
    plan.print("     - Status API:    http://apiarist:8080/status")
    plan.print("     - Results:       http://apiarist:8080/results")
    plan.print("")
    plan.print("Test Results:")
    status = "PASSED" if test_results.get("passed", False) else "FAILED"
    plan.print("  {} checks: {}".format(status, ", ".join(config["checks_to_run"])))
    plan.print("")
    plan.print("Quick Commands:")
    plan.print("  kurtosis service inspect <enclave> reth-swap")
    plan.print("  kurtosis service inspect <enclave> bootnode")
    plan.print("  kurtosis service inspect <enclave> bee-0")
    plan.print("  kurtosis service logs <enclave> reth-swap")
    plan.print("  kurtosis service logs <enclave> bootnode")
    plan.print("")
    plan.print("To access Bee API from host:")
    plan.print("  kurtosis port print <enclave> bootnode api")
    plan.print("")
    plan.print("=" * 70)
    plan.print("")

    return {
        "observability": observability_services,
        "reth": reth_service,
        "bootnode": bootnode,
        "bee_nodes": bee_nodes,
        "test_results": test_results
    }
