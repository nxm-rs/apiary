"""
Bee Node Funding Module

Funds Bee node addresses with ETH and BZZ tokens using Foundry's cast.
"""


def fund_bee_nodes(plan, addresses_artifact, test_token_address):
    """
    Fund Bee node Ethereum addresses with ETH and BZZ tokens using Foundry cast.

    Args:
        plan: Kurtosis plan object
        addresses_artifact: Artifact containing addresses.txt from keygen
        test_token_address: Address of the deployed TestToken contract

    Returns:
        None
    """

    # Deployer private key from test mnemonic:
    # "test test test test test test test test test test test junk"
    # First account: 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
    DEPLOYER_PRIVATE_KEY = (
        "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
    )
    RPC_URL = "http://reth-swap:8545"

    plan.print("💰 Funding Bee nodes with ETH and BZZ...")

    # Create funding script using cast
    # BZZ has 16 decimals, so 100 BZZ = 100e16 = 1000000000000000000
    funding_script = """
set -e

PRIVATE_KEY="{private_key}"
RPC_URL="{rpc_url}"
TOKEN_ADDRESS="{token_address}"

echo "Reading addresses from /keys/addresses.txt..." >&2
cat /keys/addresses.txt >&2
echo "" >&2

# Fund each address
cat /keys/addresses.txt | while IFS= read -r ADDRESS; do
    if [ -z "$ADDRESS" ]; then
        continue
    fi

    echo "Funding $ADDRESS..." >&2

    # Send 100 BZZ (100 * 10^16 = 100e16)
    echo "  Sending 100 BZZ..." >&2
    cast send "$TOKEN_ADDRESS" \\
        "transfer(address,uint256)" \\
        "$ADDRESS" \\
        "100000000000000000000" \\
        --private-key "$PRIVATE_KEY" \\
        --rpc-url "$RPC_URL" \\
        --silent

    # Send 1 ETH
    echo "  Sending 1 ETH..." >&2
    cast send "$ADDRESS" \\
        --value "1ether" \\
        --private-key "$PRIVATE_KEY" \\
        --rpc-url "$RPC_URL" \\
        --silent

    echo "  ✓ Successfully funded $ADDRESS" >&2
done

echo "" >&2
echo "All Bee nodes funded successfully!" >&2
""".format(
        private_key=DEPLOYER_PRIVATE_KEY,
        rpc_url=RPC_URL,
        token_address=test_token_address,
    )

    # Run funding as a task service - it will execute and complete
    plan.add_service(
        name="bee-funder",
        config=ServiceConfig(
            image="ghcr.io/foundry-rs/foundry:latest",
            entrypoint=["/bin/sh"],
            cmd=["-c", funding_script],
            files={
                "/keys": addresses_artifact,
            },
        ),
    )

    plan.print("✅ Bee nodes funded successfully")
