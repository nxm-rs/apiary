"""
Key Generation Module

Generates Ethereum keystore files (swarm.key) for Bee nodes.
Uses Foundry's `cast wallet` to create standard encrypted keystore format.
"""


def generate_bee_keys(plan, node_count):
    """
    Generate swarm.key files for all Bee nodes (bootnode + cluster).

    Uses Foundry's cast wallet command to generate random wallets
    and export them as encrypted keystores.

    Args:
        plan: Kurtosis plan object
        node_count: Number of cluster nodes (bootnode is +1)

    Returns:
        Dictionary with:
            - addresses: List of Ethereum addresses [bootnode_addr, node0_addr, ...]
            - keygen_service: Service name for accessing generated keys
    """

    total_nodes = node_count + 1  # +1 for bootnode

    plan.print(
        "🔑 Generating {} Bee keystore files using Foundry cast...".format(total_nodes)
    )

    # Inline bash script to generate keystores using cast wallet
    # We embed it directly in the command to avoid render_templates issues
    keygen_command = """
set -e

PASSWORD="beekeeper"
NODE_COUNT={node_count}

# Create output directories
mkdir -p /tmp/tmp/keys
rm -f /tmp/keys/addresses.txt

# Generate wallets for each node
for i in $(seq 0 $((NODE_COUNT - 1))); do
    echo "Generating keys for node $i..."

    # Generate new random wallet and capture output
    WALLET_OUTPUT=$(cast wallet new)

    # Extract address and private key
    ADDRESS=$(echo "$WALLET_OUTPUT" | grep "Address:" | awk '{{print $2}}')
    PRIVATE_KEY=$(echo "$WALLET_OUTPUT" | grep "Private key:" | awk '{{print $3}}')

    # Create node key directory
    mkdir -p /tmp/keys/node-$i

    # Import private key as encrypted keystore (swarm.key format)
    # Note: cast wallet import requires --unsafe-password for non-interactive mode
    cast wallet import \
        --keystore-dir /tmp/keys/node-$i \
        --unsafe-password "$PASSWORD" \
        --private-key "$PRIVATE_KEY" \
        node-$i > /dev/null

    # Rename the keystore file to swarm.key
    # cast creates a file named after the account label
    mv /tmp/keys/node-$i/* /tmp/keys/node-$i/swarm.key 2>/dev/null || true

    # Save address to list
    echo "$ADDRESS" >> /tmp/keys/addresses.txt

    echo "Node $i: $ADDRESS"
done

echo "KEY_GENERATION_COMPLETE"
touch /tmp/keys/.ready
tail -f /dev/null
""".format(
        node_count=total_nodes
    )

    # Start keygen service using Foundry image
    keygen_service = plan.add_service(
        name="keygen",
        config=ServiceConfig(
            image="ghcr.io/foundry-rs/foundry:latest",
            entrypoint=["/bin/sh"],
            cmd=["-c", keygen_command],
        ),
    )

    # Wait for key generation to complete
    plan.exec(
        service_name="keygen",
        recipe=ExecRecipe(
            command=[
                "sh",
                "-c",
                "while [ ! -f /tmp/keys/.ready ]; do sleep 1; done && echo 'ready'",
            ]
        ),
    )

    # Store the keys directory as artifacts for each node
    node_key_artifacts = []
    for i in range(total_nodes):
        artifact_name = "node-{}-keys".format(i)
        plan.store_service_files(
            service_name="keygen",
            src="/tmp/keys/node-{}".format(i),
            name=artifact_name,
        )
        node_key_artifacts.append(artifact_name)

    # Store addresses.txt as an artifact for funding
    plan.store_service_files(
        service_name="keygen",
        src="/tmp/keys/addresses.txt",
        name="bee-addresses",
    )

    # Extract addresses
    addresses_result = plan.exec(
        service_name="keygen",
        recipe=ExecRecipe(command=["cat", "/tmp/keys/addresses.txt"]),
    )

    addresses_output = addresses_result["output"].strip()
    addresses = addresses_output.split("\n") if addresses_output else []

    plan.print("✅ Generated {} keystore files".format(total_nodes))
    plan.print("")
    plan.print("   Addresses:")
    for i, addr in enumerate(addresses):
        node_label = "bootnode" if i == 0 else "bee-{}".format(i - 1)
        plan.print("   {} -> {}".format(node_label, addr))
    plan.print("")

    return {
        "addresses": addresses,
        "key_artifacts": node_key_artifacts,
        "addresses_artifact": "bee-addresses",
    }
