"""
Reth (Rust Ethereum) service deployment module

Deploys a Reth node configured for Swarm Bee testing with:
- WebSocket RPC enabled for Bee nodes
- HTTP RPC for management
- Development mode (no consensus layer required)
- All necessary APIs enabled
"""


def deploy(plan, config):
    """
    Deploy Reth Ethereum execution client.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary

    Returns:
        Service object for the deployed Reth node
    """

    reth_image = config.get("reth_image", "ghcr.io/paradigmxyz/reth:latest")

    # Reth command with full RPC APIs enabled
    # --dev: Development mode (no consensus layer needed)
    # --dev.block-time 1: Fast block time for testing
    # --http: Enable HTTP RPC on 0.0.0.0:8545
    # --ws: Enable WebSocket RPC on 0.0.0.0:8546
    # --http.api and --ws.api: Enable all necessary APIs
    # --http.corsdomain "*": Allow CORS for development
    reth_cmd = [
        "node",
        "--dev",
        "--dev.block-time",
        "1s",
        "--http",
        "--http.addr",
        "0.0.0.0",
        "--http.port",
        "8545",
        "--http.api",
        "admin,debug,eth,net,trace,txpool,web3,rpc",
        "--http.corsdomain",
        "*",
        "--ws",
        "--ws.addr",
        "0.0.0.0",
        "--ws.port",
        "8546",
        "--ws.api",
        "admin,debug,eth,net,trace,txpool,web3,rpc",
        "--metrics",
        "0.0.0.0:9001",
        "--log.stdout.format",
        "json",
    ]

    # Service configuration
    reth_config = ServiceConfig(
        image=reth_image,
        ports={
            "rpc-http": PortSpec(
                number=8545,
                transport_protocol="TCP",
                application_protocol="http",
            ),
            "rpc-ws": PortSpec(
                number=8546,
                transport_protocol="TCP",
                application_protocol="ws",
            ),
            "p2p": PortSpec(
                number=30303,
                transport_protocol="TCP",
            ),
            "p2p-udp": PortSpec(
                number=30303,
                transport_protocol="UDP",
            ),
            "metrics": PortSpec(
                number=9001,
                transport_protocol="TCP",
                application_protocol="http",
            ),
        },
        entrypoint=["reth"],
        cmd=reth_cmd,
        env_vars={
            "RUST_LOG": "info",
        },
    )

    # Deploy Reth service
    reth_service = plan.add_service(
        name="reth-swap",
        config=reth_config,
        description="Reth Ethereum execution client for Swarm Bee testing",
    )

    plan.print("✅ Reth deployed: reth-swap")
    plan.print("   HTTP RPC:  http://reth-swap:8545")
    plan.print("   WS RPC:    ws://reth-swap:8546")
    plan.print("   Metrics:   http://reth-swap:9001/metrics")

    return reth_service
