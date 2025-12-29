"""
Apiary - Ethereum Swarm Kurtosis Environment

The hive. Where Swarm bees live, work, and get stress-tested.

This package deploys a complete Swarm Bee testing environment including:
- Reth execution client (lightweight, fast Rust-based Ethereum client)
- Bee bootnode
- Bee nodes cluster
- Apiarist testing service
- Optional observability stack (Prometheus, Grafana, Tempo)

Usage:
    kurtosis run github.com/nxm-rs/apiary
    kurtosis run github.com/nxm-rs/apiary --args-file network_params.json
    kurtosis run . '{"full_node_count": 4, "light_node_count": 2, "checks_to_run": ["pingpong"]}'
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
    # Node counts by type
    "full_node_count": 4,
    "light_node_count": 0,
    # Images
    "bee_image": "ethersphere/bee:latest",
    "reth_image": "ghcr.io/paradigmxyz/reth:latest",
    # Network config
    "network_id": 0,
    "enable_swap": True,
    "verbosity": 5,
    # Observability
    "enable_observability": True,
    # Testing
    "checks_to_run": ["pingpong", "peercount", "fullconnectivity", "smoke"],
    "apiarist_image": "ghcr.io/nxm-rs/apiarist:latest",
    "check_timeout": "10m",
    # Check-specific options (empty = use defaults)
    # Example: {"smoke": {"duration_secs": 3600, "file_sizes": [1024, 10240]}}
    "check_options": {},
}


def run(plan, args={}):
    """
    Deploy Swarm Bee testing environment and run checks.

    Args:
        plan: Kurtosis plan object
        args: Configuration parameters (JSON)
            - full_node_count: Number of full Bee nodes (default: 4)
            - light_node_count: Number of light Bee nodes (default: 0)
            - bee_image: Bee Docker image (default: ethersphere/bee:latest)
            - reth_image: Reth Docker image (default: ghcr.io/paradigmxyz/reth:latest)
            - network_id: Swarm network ID (default: 0)
            - enable_swap: Enable SWAP protocol (default: true)
            - verbosity: Log verbosity level (default: 5)
            - checks_to_run: List of checks to execute
            - apiarist_image: Apiarist Docker image
            - check_timeout: Maximum time for all checks (default: 10m)
            - check_options: Per-check configuration options (default: {})
                Example: {"smoke": {"duration_secs": 3600, "file_sizes": [1024, 10240]}}

    Returns:
        Dictionary with deployment information and test results
    """

    # Merge provided args with defaults
    config = DEFAULT_CONFIG | args

    # Calculate total node count (bootnode + full + light)
    full_node_count = config["full_node_count"]
    light_node_count = config["light_node_count"]
    total_node_count = 1 + full_node_count + light_node_count  # +1 for bootnode

    plan.print("")
    plan.print("=" * 70)
    plan.print("Apiary - Ethereum Swarm Testing Environment")
    plan.print("=" * 70)
    plan.print("")
    plan.print("Configuration:")
    plan.print("  Full nodes:      {}".format(full_node_count))
    plan.print("  Light nodes:     {}".format(light_node_count))
    plan.print("  Total nodes:     {} (incl. bootnode)".format(total_node_count))
    plan.print("  Bee image:       {}".format(config["bee_image"]))
    plan.print("  Reth image:      {}".format(config["reth_image"]))
    plan.print("  Enable SWAP:     {}".format(config["enable_swap"]))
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
        service_name="reth-swap",
        recipe=GetHttpRequestRecipe(port_id="metrics", endpoint="/metrics"),
        field="code",
        assertion="==",
        target_value=200,
        timeout="2m",
    )
    plan.print("   Reth is ready")
    plan.print("")

    # Step 3: Deploy Smart Contracts
    plan.print("Step 3/9: Deploying smart contracts...")
    plan.print("")
    contract_addresses = contracts.deploy_contracts(plan, reth_service)
    plan.print("")

    # Step 4: Generate Bee Keys
    plan.print("Step 4/9: Generating {} keystore files...".format(total_node_count))
    plan.print("")
    keygen_result = keygen.generate_bee_keys(plan, total_node_count)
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
    bootnode_result = bee.deploy_bootnode(
        plan, config, reth_service, contract_addresses, key_artifacts[0]
    )
    plan.print("")

    # Wait for bootnode to be ready
    plan.print("Waiting for bootnode to be ready...")
    plan.wait(
        service_name="bootnode",
        recipe=GetHttpRequestRecipe(port_id="api", endpoint="/health"),
        field="code",
        assertion="==",
        target_value=200,
        timeout="3m",
    )
    plan.print("   Bootnode is ready")
    plan.print("")

    # Extract bootnode underlay address
    plan.print("Extracting bootnode P2P address...")
    bootnode_underlay = bee.extract_bootnode_underlay(plan, "bootnode")
    plan.print("   Bootnode underlay: {}".format(bootnode_underlay))
    plan.print("")

    # Step 7: Deploy Bee cluster nodes (full and light)
    cluster_node_count = full_node_count + light_node_count
    plan.print(
        "Step 7/9: Deploying {} Bee node(s) ({} full, {} light)...".format(
            cluster_node_count, full_node_count, light_node_count
        )
    )
    plan.print("")

    # Deploy full nodes first
    full_nodes = bee.deploy_full_nodes(
        plan, config, contract_addresses, key_artifacts, bootnode_underlay
    )

    # Deploy light nodes (if any)
    light_nodes = bee.deploy_light_nodes(
        plan,
        config,
        contract_addresses,
        key_artifacts,
        bootnode_underlay,
        full_node_count,
    )

    # Combine all cluster nodes for unified handling
    all_nodes = [bootnode_result] + full_nodes + light_nodes
    cluster_nodes = full_nodes + light_nodes  # Excludes bootnode
    plan.print("")

    # Wait for all cluster nodes to be ready
    for node in cluster_nodes:
        plan.wait(
            service_name=node["name"],
            recipe=GetHttpRequestRecipe(port_id="api", endpoint="/health"),
            field="code",
            assertion="==",
            target_value=200,
            timeout="3m",
        )
        plan.print("   {} is ready".format(node["name"]))

    # Step 8: Wait for peer discovery
    # Instead of a blind sleep, wait until bootnode has connected peers
    plan.print("Step 8/9: Waiting for peer discovery...")
    plan.wait(
        service_name="bootnode",
        recipe=GetHttpRequestRecipe(
            port_id="api", endpoint="/topology", extract={"connected": ".connected"}
        ),
        field="extract.connected",
        assertion=">=",
        target_value=cluster_node_count,  # Wait for all cluster nodes to connect
        timeout="2m",
        interval="5s",
    )
    plan.print(
        "   Peer discovery complete - bootnode has {} connected peers".format(
            cluster_node_count
        )
    )
    plan.print("")

    # Step 9: Run checks via apiarist
    plan.print("Step 9/9: Running integration tests...")
    test_results = apiarist.run_checks(plan, config, bootnode_result, cluster_nodes)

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
        plan.print("     - Tempo:         http://tempo:3200 [internal]")
        plan.print("")
    plan.print("  Reth:            reth-swap")
    plan.print("     - HTTP RPC:      http://reth-swap:8545")
    plan.print("     - WebSocket RPC: ws://reth-swap:8546")
    plan.print("     - Metrics:       http://reth-swap:9001/metrics")
    plan.print("")
    plan.print("  Bee bootnode:    bootnode")
    plan.print("     - API (+ debug): http://bootnode:1633")
    plan.print("")
    for node in full_nodes:
        plan.print("  Bee full node:   {}".format(node["name"]))
        plan.print("     - API (+ debug): http://{}:1633".format(node["name"]))
    for node in light_nodes:
        plan.print("  Bee light node:  {}".format(node["name"]))
        plan.print("     - API (+ debug): http://{}:1633".format(node["name"]))
    plan.print("")
    plan.print("  Apiarist:        apiarist")
    plan.print("     - Status API:    http://apiarist:8080/status")
    plan.print("     - Results:       http://apiarist:8080/results")
    plan.print("")
    plan.print("Test Results:")
    plan.print("  Checks run: {}".format(", ".join(config["checks_to_run"])))
    plan.print(
        "  Passed: {} | Failed: {}".format(
            test_results.get("checks_passed", "?"),
            test_results.get("checks_failed", "?"),
        )
    )
    plan.print("")
    plan.print("Quick Commands:")
    plan.print("  kurtosis service inspect <enclave> reth-swap")
    plan.print("  kurtosis service inspect <enclave> bootnode")
    if full_nodes:
        plan.print(
            "  kurtosis service inspect <enclave> {}".format(full_nodes[0]["name"])
        )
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
        "bootnode": bootnode_result,
        "full_nodes": full_nodes,
        "light_nodes": light_nodes,
        "all_nodes": all_nodes,
        "test_results": test_results,
    }
