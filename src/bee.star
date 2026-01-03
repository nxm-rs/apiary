"""
Bee node deployment module

Deploys Bee nodes (bootnode, full nodes, light nodes) for Swarm testing.

Node Types:
- Bootnode: BEE_BOOTNODE_MODE=true, BEE_FULL_NODE=true
  Connects to all nodes, no storage incentives, used for peer discovery

- Full node: BEE_BOOTNODE_MODE=false, BEE_FULL_NODE=true
  Participates in storage, runs storage incentives, syncs chunks

- Light node: BEE_BOOTNODE_MODE=false, BEE_FULL_NODE=false
  No storage/incentives, can upload/download content, connects to bootnode
"""

# Note: Contract addresses are now dynamically extracted from deployment
# and passed to deploy functions. No hardcoded addresses needed.


def _base_env_vars(config, contract_addresses, node_name):
    """
    Generate base environment variables common to all node types.

    Args:
        config: Configuration dictionary
        contract_addresses: Dictionary of deployed contract addresses
        node_name: Name of the node (for tracing)

    Returns:
        Dictionary of environment variables
    """
    return {
        "BEE_API_ADDR": ":1633",
        "BEE_DEBUG_API_ENABLE": "true",
        "BEE_P2P_ADDR": ":1634",
        "BEE_DATA_DIR": "/home/bee/.bee",
        "BEE_PASSWORD": "beekeeper",
        "BEE_BLOCKCHAIN_RPC_ENDPOINT": "ws://reth-swap:8546",
        "BEE_VERBOSITY": str(config.get("verbosity", 5)),
        "BEE_NETWORK_ID": str(config.get("network_id", 0)),
        "BEE_MAINNET": "false",
        "BEE_SWAP_ENABLE": "true" if config.get("enable_swap", True) else "false",
        "BEE_POSTAGE_STAMP_ADDRESS": contract_addresses["postage_stamp"],
        "BEE_POSTAGE_STAMP_START_BLOCK": "1",
        "BEE_PRICE_ORACLE_ADDRESS": contract_addresses["price_oracle"],
        "BEE_SWAP_FACTORY_ADDRESS": contract_addresses["swap_factory"],
        "BEE_SWAP_INITIAL_DEPOSIT": "500000000000000000",
        "BEE_BLOCK_TIME": "1",
        "BEE_ALLOW_PRIVATE_CIDRS": "true",
        "BEE_CORS_ALLOWED_ORIGINS": "*",
        # Distributed tracing - sends traces to Tempo
        "BEE_TRACING_ENABLE": "true"
        if config.get("enable_observability", True)
        else "false",
        "BEE_TRACING_ENDPOINT": "tempo:6831",
        "BEE_TRACING_SERVICE_NAME": node_name,
        # Disable warmup gate for local devnets - bee nodes normally wait 5 minutes
        # before participating in pushsync to ensure stable neighborhood view.
        # For testing, we disable this to allow immediate chunk propagation.
        "BEE_WARMUP_TIME": "0s",
    }


def _deploy_bee_node(
    plan,
    config,
    contract_addresses,
    key_artifact,
    node_name,
    node_type,
    bootnode_underlay=None,
):
    """
    Deploy a single Bee node with the specified configuration.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary
        contract_addresses: Dictionary of deployed contract addresses
        key_artifact: Artifact name containing the swarm.key
        node_name: Name of the node service
        node_type: One of "boot", "full", or "light"
        bootnode_underlay: Bootnode underlay multiaddr (required for non-bootnode)

    Returns:
        Dictionary with service object and metadata
    """
    bee_image = config.get("bee_image", "ethersphere/bee:latest")

    # Start with base env vars
    env_vars = _base_env_vars(config, contract_addresses, node_name)

    # Add node-type specific configuration
    if node_type == "boot":
        env_vars["BEE_BOOTNODE_MODE"] = "true"
        env_vars["BEE_FULL_NODE"] = "true"
        env_vars["BEE_STORAGE_INCENTIVES_ENABLE"] = "true"
        env_vars["BEE_REDISTRIBUTION_ADDRESS"] = contract_addresses["redistribution"]
        env_vars["BEE_STAKING_ADDRESS"] = contract_addresses["staking"]
    elif node_type == "full":
        env_vars["BEE_BOOTNODE_MODE"] = "false"
        env_vars["BEE_BOOTNODE"] = bootnode_underlay
        env_vars["BEE_FULL_NODE"] = "true"
        env_vars["BEE_STORAGE_INCENTIVES_ENABLE"] = "true"
        env_vars["BEE_REDISTRIBUTION_ADDRESS"] = contract_addresses["redistribution"]
        env_vars["BEE_STAKING_ADDRESS"] = contract_addresses["staking"]
    elif node_type == "light":
        env_vars["BEE_BOOTNODE_MODE"] = "false"
        env_vars["BEE_BOOTNODE"] = bootnode_underlay
        env_vars["BEE_FULL_NODE"] = "false"
        env_vars["BEE_STORAGE_INCENTIVES_ENABLE"] = "false"
        # Light nodes don't need redistribution/staking addresses

    # Node service configuration
    # Mount keys to /tmp/mounted-keys and copy to writable location at startup
    # This is necessary because Kurtosis mounts artifacts as read-only, but Bee needs
    # to create libp2p_v2.key and pss.key in the keys directory
    node_config = ServiceConfig(
        image=bee_image,
        entrypoint=["/bin/sh"],
        cmd=[
            "-c",
            "mkdir -p /home/bee/.bee/keys && cp /tmp/mounted-keys/* /home/bee/.bee/keys/ && bee start",
        ],
        ports={
            "api": PortSpec(
                number=1633,
                transport_protocol="TCP",
                application_protocol="http",
            ),
            "p2p": PortSpec(
                number=1634,
                transport_protocol="TCP",
            ),
        },
        files={
            "/tmp/mounted-keys": key_artifact,
        },
        env_vars=env_vars,
    )

    node_service = plan.add_service(
        name=node_name,
        config=node_config,
        description="Bee {} node: {}".format(node_type, node_name),
    )

    return {"service": node_service, "name": node_name, "node_type": node_type}


def deploy_bootnode(plan, config, reth_service, contract_addresses, key_artifact):
    """
    Deploy Bee bootnode.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary
        reth_service: Deployed Reth service
        contract_addresses: Dictionary of deployed contract addresses
        key_artifact: Artifact name containing the swarm.key for bootnode

    Returns:
        Dictionary with service object and metadata (node_type="boot")
    """
    result = _deploy_bee_node(
        plan=plan,
        config=config,
        contract_addresses=contract_addresses,
        key_artifact=key_artifact,
        node_name="bootnode",
        node_type="boot",
    )

    plan.print("   Bee bootnode deployed")
    plan.print("   API (includes debug): http://bootnode:1633")

    return result


def deploy_full_nodes(
    plan, config, contract_addresses, key_artifacts, bootnode_underlay
):
    """
    Deploy full Bee nodes.

    Full nodes participate in storage, run storage incentives, and sync chunks.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary
        contract_addresses: Dictionary of deployed contract addresses
        key_artifacts: List of artifact names (index 0 = bootnode)
        bootnode_underlay: Bootnode underlay multiaddr

    Returns:
        List of node dictionaries with service, name, and node_type="full"
    """
    full_node_count = config.get("full_node_count", 4)
    full_nodes = []

    for i in range(full_node_count):
        node_name = "bee-full-{}".format(i)
        # key_artifacts[0] is bootnode, full nodes start at index 1
        key_artifact = key_artifacts[1 + i]

        result = _deploy_bee_node(
            plan=plan,
            config=config,
            contract_addresses=contract_addresses,
            key_artifact=key_artifact,
            node_name=node_name,
            node_type="full",
            bootnode_underlay=bootnode_underlay,
        )
        full_nodes.append(result)

    plan.print("   Deployed {} full Bee nodes".format(full_node_count))
    return full_nodes


def deploy_light_nodes(
    plan, config, contract_addresses, key_artifacts, bootnode_underlay, full_node_count
):
    """
    Deploy light Bee nodes.

    Light nodes do NOT participate in storage or storage incentives.
    They can upload/download content but don't store chunks locally.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary
        contract_addresses: Dictionary of deployed contract addresses
        key_artifacts: List of artifact names (index 0 = bootnode, then full nodes)
        bootnode_underlay: Bootnode underlay multiaddr
        full_node_count: Number of full nodes (for key_artifact offset)

    Returns:
        List of node dictionaries with service, name, and node_type="light"
    """
    light_node_count = config.get("light_node_count", 0)

    if light_node_count == 0:
        return []

    light_nodes = []

    for i in range(light_node_count):
        node_name = "bee-light-{}".format(i)
        # key_artifacts: [bootnode, full_0, full_1, ..., light_0, light_1, ...]
        key_artifact = key_artifacts[1 + full_node_count + i]

        result = _deploy_bee_node(
            plan=plan,
            config=config,
            contract_addresses=contract_addresses,
            key_artifact=key_artifact,
            node_name=node_name,
            node_type="light",
            bootnode_underlay=bootnode_underlay,
        )
        light_nodes.append(result)

    plan.print("   Deployed {} light Bee nodes".format(light_node_count))
    return light_nodes


def extract_eth_address(plan, service_name):
    """
    Extract Ethereum address from Bee node via its API.

    Args:
        plan: Kurtosis plan object
        service_name: Name of the Bee service

    Returns:
        Runtime value containing the Ethereum address
    """

    # Use Kurtosis HTTP request with extract to get ethereum address
    addresses_result = plan.request(
        service_name=service_name,
        recipe=GetHttpRequestRecipe(
            port_id="api", endpoint="/addresses", extract={"ethereum": ".ethereum"}
        ),
    )

    # Return the extracted runtime value (placeholder that will be resolved during execution)
    return addresses_result["extract.ethereum"]


def extract_bootnode_underlay(plan, service_name):
    """
    Extract bootnode underlay multiaddr from Bee node's /addresses API.

    The underlay field contains the libp2p multiaddr(s) including the P2P ID.
    We filter to find an IP4 address that's not localhost, ensuring inter-container connectivity.

    Args:
        plan: Kurtosis plan object
        service_name: Name of the bootnode service

    Returns:
        Runtime value containing the bootnode underlay multiaddr (non-localhost ip4)
    """

    # Use Kurtosis HTTP request with jq extract to filter for a non-localhost IP4 address
    # This selects addresses that:
    # 1. Start with "/ip4/" (IPv4 multiaddr)
    # 2. Don't contain "127.0.0.1" (not localhost)
    result = plan.request(
        service_name=service_name,
        recipe=GetHttpRequestRecipe(
            port_id="api",
            endpoint="/addresses",
            extract={
                "underlay": '.underlay[] | select(startswith("/ip4/") and (contains("127.0.0.1") | not))'
            },
        ),
    )

    # Return the extracted runtime value (placeholder that will be resolved during execution)
    return result["extract.underlay"]
