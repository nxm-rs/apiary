"""
Bee node deployment module

Deploys Bee nodes (bootnode and regular nodes) for Swarm testing.
"""

# Note: Contract addresses are now dynamically extracted from deployment
# and passed to deploy functions. No hardcoded addresses needed.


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
        Service object for the bootnode
    """

    bee_image = config.get("bee_image", "ethersphere/bee:latest")

    # Bootnode service configuration
    # Mount keys to /tmp/mounted-keys and copy to writable location at startup
    # This is necessary because Kurtosis mounts artifacts as read-only, but Bee needs
    # to create libp2p_v2.key and pss.key in the keys directory
    bootnode_service_config = ServiceConfig(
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
        env_vars={
            "BEE_API_ADDR": ":1633",
            "BEE_DEBUG_API_ENABLE": "true",
            "BEE_P2P_ADDR": ":1634",
            "BEE_DATA_DIR": "/home/bee/.bee",
            "BEE_PASSWORD": "beekeeper",
            "BEE_BLOCKCHAIN_RPC_ENDPOINT": "ws://reth-swap:8546",
            "BEE_BOOTNODE_MODE": "true",
            "BEE_VERBOSITY": str(config.get("verbosity", 5)),
            "BEE_NETWORK_ID": str(config.get("network_id", 0)),
            "BEE_MAINNET": "false",
            "BEE_SWAP_ENABLE": "true" if config.get("enable_swap", True) else "false",
            "BEE_STORAGE_INCENTIVES_ENABLE": "false",  # Disabled until contracts are deployed
            "BEE_FULL_NODE": "true" if config.get("full_node", True) else "false",
            "BEE_POSTAGE_STAMP_ADDRESS": contract_addresses["postage_stamp"],
            "BEE_POSTAGE_STAMP_START_BLOCK": "1",
            "BEE_PRICE_ORACLE_ADDRESS": contract_addresses["price_oracle"],
            "BEE_REDISTRIBUTION_ADDRESS": contract_addresses["redistribution"],
            "BEE_STAKING_ADDRESS": contract_addresses["staking"],
            "BEE_SWAP_FACTORY_ADDRESS": contract_addresses["swap_factory"],
            "BEE_SWAP_INITIAL_DEPOSIT": "500000000000000000",
            "BEE_BLOCK_TIME": "1",
            "BEE_ALLOW_PRIVATE_CIDRS": "true",
            "BEE_CORS_ALLOWED_ORIGINS": "*",
            # Distributed tracing - sends traces to Tempo
            "BEE_TRACING_ENABLE": "true" if config.get("enable_observability", True) else "false",
            "BEE_TRACING_ENDPOINT": "tempo:6831",
            "BEE_TRACING_SERVICE_NAME": "bootnode",
        },
    )

    bootnode = plan.add_service(
        name="bootnode",
        config=bootnode_service_config,
        description="Bee bootnode for cluster bootstrapping",
    )

    plan.print("✅ Bee bootnode deployed")
    plan.print("   Overlay address: (will be shown after health check)")
    plan.print("   API (includes debug): http://bootnode:1633")

    return bootnode


def deploy_cluster(
    plan, config, reth_service, contract_addresses, key_artifacts, bootnode_underlay
):
    """
    Deploy Bee node cluster.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary
        reth_service: Deployed Reth service
        contract_addresses: Dictionary of deployed contract addresses
        key_artifacts: List of artifact names containing swarm.key for each node
        bootnode_underlay: Bootnode underlay multiaddr (extracted from /addresses)

    Returns:
        List of deployed Bee node services
    """

    bee_image = config.get("bee_image", "ethersphere/bee:latest")
    bee_count = config.get("bee_count", 3)

    bee_nodes = []

    for i in range(bee_count):
        node_name = "bee-{}".format(i)
        node_index = i + 1  # +1 because bootnode is index 0
        key_artifact = key_artifacts[node_index]

        # Node service configuration
        # Mount keys to /tmp/mounted-keys and copy to writable location at startup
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
            env_vars={
                "BEE_API_ADDR": ":1633",
                "BEE_DEBUG_API_ENABLE": "true",
                "BEE_P2P_ADDR": ":1634",
                "BEE_DATA_DIR": "/home/bee/.bee",
                "BEE_PASSWORD": "beekeeper",
                "BEE_BLOCKCHAIN_RPC_ENDPOINT": "ws://reth-swap:8546",
                "BEE_BOOTNODE_MODE": "false",
                "BEE_BOOTNODE": bootnode_underlay,
                "BEE_VERBOSITY": str(config.get("verbosity", 5)),
                "BEE_NETWORK_ID": str(config.get("network_id", 0)),
                "BEE_MAINNET": "false",
                "BEE_SWAP_ENABLE": "true"
                if config.get("enable_swap", True)
                else "false",
                "BEE_STORAGE_INCENTIVES_ENABLE": "false",  # Disabled until contracts are deployed
                "BEE_FULL_NODE": "true" if config.get("full_node", True) else "false",
                "BEE_POSTAGE_STAMP_ADDRESS": contract_addresses["postage_stamp"],
                "BEE_POSTAGE_STAMP_START_BLOCK": "1",
                "BEE_PRICE_ORACLE_ADDRESS": contract_addresses["price_oracle"],
                "BEE_REDISTRIBUTION_ADDRESS": contract_addresses["redistribution"],
                "BEE_STAKING_ADDRESS": contract_addresses["staking"],
                "BEE_SWAP_FACTORY_ADDRESS": contract_addresses["swap_factory"],
                "BEE_SWAP_INITIAL_DEPOSIT": "500000000000000000",
                "BEE_BLOCK_TIME": "1",
                "BEE_ALLOW_PRIVATE_CIDRS": "true",
                "BEE_CORS_ALLOWED_ORIGINS": "*",
                # Distributed tracing - sends traces to Tempo
                "BEE_TRACING_ENABLE": "true" if config.get("enable_observability", True) else "false",
                "BEE_TRACING_ENDPOINT": "tempo:6831",
                "BEE_TRACING_SERVICE_NAME": node_name,
            },
        )

        node_service = plan.add_service(
            name=node_name,
            config=node_config,
            description="Bee node {}".format(i),
        )

        bee_nodes.append(node_service)

    plan.print("✅ Deployed {} Bee nodes".format(bee_count))

    return bee_nodes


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
