"""
Smart Contract Deployment Module

Deploys Swarm contracts using Foundry's forge script.
Uses the DeployAll.s.sol script which handles deployment order and role configuration.

Contract Source Options:
1. Default: Clone from GitHub
2. Local: Mount contracts directory as file artifact (for development)

The deployment script outputs contract addresses which are parsed and returned.
"""

# Contract source configuration
CONTRACT_REPO_URL = "https://github.com/nxm-rs/swarm-contracts.git"


def deploy_contracts(plan, reth_service):
    """
    Deploy Swarm smart contracts to Reth using Foundry's forge script.

    Args:
        plan: Kurtosis plan object
        reth_service: Deployed Reth service

    Returns:
        Dictionary with deployed contract addresses
    """

    # Deployer private key from test mnemonic:
    # "test test test test test test test test test test test junk"
    # First account: 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
    DEPLOYER_PRIVATE_KEY = (
        "0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
    )
    RPC_URL = "http://reth-swap:8545"
    NETWORK_ID = 0  # Local testing network

    # Deployment script using forge script
    deployment_script = """
set -e

export PRIVATE_KEY="{private_key}"
RPC_URL="{rpc_url}"
export NETWORK_ID={network_id}
DEPLOYER_ADDRESS="0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"

echo "========================================" >&2
echo "=== Testing Reth RPC connection ===" >&2
echo "========================================" >&2

echo "Block number:" >&2
cast block-number --rpc-url "$RPC_URL" >&2

echo "Chain ID:" >&2
cast chain-id --rpc-url "$RPC_URL" >&2

echo "Deployer balance:" >&2
cast balance "$DEPLOYER_ADDRESS" --rpc-url "$RPC_URL" >&2

echo "" >&2
echo "========================================" >&2
echo "=== Setting up contract source ===" >&2
echo "========================================" >&2

# Check if contracts are mounted locally or need to be cloned
if [ -d "/contracts/src" ]; then
    echo "Using mounted contracts from /contracts" >&2
    cd /contracts
else
    echo "Cloning contracts repository..." >&2
    git clone --depth 1 --recurse-submodules {repo_url} /tmp/contracts >&2 2>&1
    cd /tmp/contracts
fi

# Ensure Foundry dependencies are available
echo "Installing Foundry dependencies..." >&2
forge install --no-git >&2 2>&1 || true

echo "" >&2
echo "========================================" >&2
echo "=== Running DeployAll Script ===" >&2
echo "========================================" >&2

# Run the deployment script
# Console output goes to stderr, we capture it to parse addresses
DEPLOY_OUTPUT=$(forge script script/DeployAll.s.sol:DeployAll \\
    --rpc-url "$RPC_URL" \\
    --broadcast \\
    --legacy 2>&1)

echo "$DEPLOY_OUTPUT" >&2

# Extract contract addresses from the console output
# Format: "ContractName deployed at: 0x..."
TEST_TOKEN=$(echo "$DEPLOY_OUTPUT" | grep "TestToken deployed at:" | sed 's/.*: //')
POSTAGE_STAMP=$(echo "$DEPLOY_OUTPUT" | grep "PostageStamp deployed at:" | sed 's/.*: //')
STORAGE_PRICE_ORACLE=$(echo "$DEPLOY_OUTPUT" | grep "StoragePriceOracle deployed at:" | sed 's/.*: //')
SWAP_PRICE_ORACLE=$(echo "$DEPLOY_OUTPUT" | grep "SwapPriceOracle deployed at:" | sed 's/.*: //')
STAKE_REGISTRY=$(echo "$DEPLOY_OUTPUT" | grep "StakeRegistry deployed at:" | sed 's/.*: //')
REDISTRIBUTION=$(echo "$DEPLOY_OUTPUT" | grep "Redistribution deployed at:" | sed 's/.*: //')
SWAP_FACTORY=$(echo "$DEPLOY_OUTPUT" | grep "SimpleSwapFactory deployed at:" | sed 's/.*: //')

echo "" >&2
echo "========================================" >&2
echo "=== Deployment Complete ===" >&2
echo "========================================" >&2

# Output addresses in parseable format
echo "CONTRACT_ADDRESSES_START" >&2
echo "TestToken=$TEST_TOKEN" >&2
echo "PostageStamp=$POSTAGE_STAMP" >&2
echo "StoragePriceOracle=$STORAGE_PRICE_ORACLE" >&2
echo "SwapPriceOracle=$SWAP_PRICE_ORACLE" >&2
echo "StakeRegistry=$STAKE_REGISTRY" >&2
echo "Redistribution=$REDISTRIBUTION" >&2
echo "SimpleSwapFactory=$SWAP_FACTORY" >&2
echo "CONTRACT_ADDRESSES_END" >&2

echo "" >&2
echo "Deployer account has BZZ tokens for funding Bee nodes" >&2
echo "Deployer: $DEPLOYER_ADDRESS" >&2
echo "BZZ Token: $TEST_TOKEN" >&2
echo "" >&2
echo "For Bee node configuration:" >&2
echo "  BEE_PRICE_ORACLE_ADDRESS: $SWAP_PRICE_ORACLE" >&2

# Write each address to a separate file for easy extraction
echo -n "$TEST_TOKEN" > /tmp/addr_test_token
echo -n "$POSTAGE_STAMP" > /tmp/addr_postage_stamp
echo -n "$STORAGE_PRICE_ORACLE" > /tmp/addr_storage_price_oracle
echo -n "$SWAP_PRICE_ORACLE" > /tmp/addr_swap_price_oracle
echo -n "$STAKE_REGISTRY" > /tmp/addr_stake_registry
echo -n "$REDISTRIBUTION" > /tmp/addr_redistribution
echo -n "$SWAP_FACTORY" > /tmp/addr_swap_factory

# Write completion marker
echo "DEPLOYMENT_COMPLETE" > /tmp/deployment_complete

# Keep container running for funding operations
tail -f /dev/null
""".format(
        private_key=DEPLOYER_PRIVATE_KEY,
        rpc_url=RPC_URL,
        network_id=NETWORK_ID,
        repo_url=CONTRACT_REPO_URL,
    )

    plan.print("Deploying smart contracts using forge script...")

    # Run the deployment service using Foundry image
    deploy_result = plan.add_service(
        name="contract-deployer",
        config=ServiceConfig(
            image="ghcr.io/foundry-rs/foundry:latest",
            entrypoint=["/bin/sh"],
            cmd=["-c", deployment_script],
        ),
        description="Deploys Swarm smart contracts using Foundry",
    )

    # Wait for deployment to complete by polling for completion marker
    plan.print("   Waiting for contract deployment (this may take 60-120 seconds)...")
    plan.wait(
        service_name="contract-deployer",
        recipe=ExecRecipe(
            command=[
                "sh",
                "-c",
                "test -f /tmp/deployment_complete && head -1 /tmp/deployment_complete",
            ]
        ),
        field="output",
        assertion="==",
        target_value="DEPLOYMENT_COMPLETE\n",
        timeout="180s",
        interval="5s",
    )

    # Extract actual deployed addresses from the deployer container
    # forge script deploys to addresses that may differ from nonce-based calculations

    test_token_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_test_token"]),
    )
    postage_stamp_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_postage_stamp"]),
    )
    storage_price_oracle_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_storage_price_oracle"]),
    )
    swap_price_oracle_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_swap_price_oracle"]),
    )
    stake_registry_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_stake_registry"]),
    )
    redistribution_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_redistribution"]),
    )
    swap_factory_result = plan.exec(
        service_name="contract-deployer",
        recipe=ExecRecipe(command=["cat", "/tmp/addr_swap_factory"]),
    )

    # Build contract addresses dict from actual deployment results
    # Note: "price_oracle" uses SwapPriceOracle for BEE_PRICE_ORACLE_ADDRESS
    contract_addresses = {
        "test_token": test_token_result["output"],
        "postage_stamp": postage_stamp_result["output"],
        "storage_price_oracle": storage_price_oracle_result["output"],
        "price_oracle": swap_price_oracle_result[
            "output"
        ],  # Bee nodes use SwapPriceOracle
        "staking": stake_registry_result["output"],
        "redistribution": redistribution_result["output"],
        "swap_factory": swap_factory_result["output"],
    }

    plan.print("Smart contracts deployed successfully")
    plan.print("   TestToken:           {}".format(contract_addresses["test_token"]))
    plan.print("   PostageStamp:        {}".format(contract_addresses["postage_stamp"]))
    plan.print(
        "   StoragePriceOracle:  {}".format(contract_addresses["storage_price_oracle"])
    )
    plan.print("   SwapPriceOracle:     {}".format(contract_addresses["price_oracle"]))
    plan.print("   StakeRegistry:       {}".format(contract_addresses["staking"]))
    plan.print(
        "   Redistribution:      {}".format(contract_addresses["redistribution"])
    )
    plan.print("   SwapFactory:         {}".format(contract_addresses["swap_factory"]))
    plan.print("")
    plan.print(
        "   BEE_PRICE_ORACLE_ADDRESS: {}".format(contract_addresses["price_oracle"])
    )

    return contract_addresses
