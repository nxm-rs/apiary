# apiary

[![CI](https://github.com/nxm-rs/apiary/actions/workflows/ci.yml/badge.svg)](https://github.com/nxm-rs/apiary/actions/workflows/ci.yml)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue.svg)](https://www.gnu.org/licenses/agpl-3.0)

**The hive. The enclave. Where Swarm bees live, work, and get stress-tested.**

A Kurtosis package that spins up a complete Ethereum Swarm environment in seconds. Reth, Bee nodes, contracts, and an apiarist ready to poke everything.

## One-liner Deployment

```bash
kurtosis run github.com/nxm-rs/apiary
```

That's it. You now have:
- Reth in dev mode (because Geth is so 2020)
- A bootnode and 3 Bee workers
- Smart contracts deployed and ready
- Apiarist standing by to torture-test everything
- Observability stack (Prometheus, Grafana, Loki)

## Configuration

```bash
# Use a configuration file
kurtosis run github.com/nxm-rs/apiary --args-file network_params.json

# Or inline JSON
kurtosis run github.com/nxm-rs/apiary --args '{"bee_count": 5, "verbosity": 3}'

# Run locally
kurtosis run .
```

### Parameters

| Parameter | Type | Default | What it does |
|-----------|------|---------|-------------|
| `bee_count` | int | 3 | How many bees in your hive |
| `bee_image` | string | `ethersphere/bee:latest` | Bee Docker image |
| `reth_image` | string | `ghcr.io/paradigmxyz/reth:latest` | Reth Docker image |
| `network_id` | int | 0 | Swarm network ID |
| `enable_swap` | bool | true | Enable SWAP payment protocol |
| `full_node` | bool | true | Full nodes vs light nodes |
| `verbosity` | int | 5 | Log verbosity (0-5) |
| `enable_observability` | bool | true | Deploy Prometheus/Grafana stack |
| `checks_to_run` | list | `["pingpong"]` | Tests to run |
| `apiarist_image` | string | `ghcr.io/nxm-rs/apiarist:latest` | Apiarist Docker image |
| `check_timeout` | string | `10m` | Max time for all checks |

### Example Configurations

**Minimal Setup** (2 light nodes, no SWAP, no observability):
```json
{
  "bee_count": 2,
  "enable_swap": false,
  "full_node": false,
  "enable_observability": false,
  "verbosity": 3,
  "checks_to_run": []
}
```

**Stress Test** (10 nodes, maximum verbosity):
```json
{
  "bee_count": 10,
  "verbosity": 5,
  "checks_to_run": ["pingpong"]
}
```

## Services

### Reth (reth-swap)
Ethereum execution client in development mode:
- **HTTP RPC**: `http://reth-swap:8545`
- **WebSocket RPC**: `ws://reth-swap:8546`
- **Metrics**: `http://reth-swap:9001/metrics`
- **Block time**: 1 second

### Bee Bootnode
Bootstrap node with hardcoded keys:
- **API**: `http://bootnode:1633`
- **P2P**: `tcp://bootnode:1634`

### Bee Nodes (bee-0, bee-1, ...)
Regular Bee nodes:
- **API**: `http://bee-N:1633`
- **P2P**: `tcp://bee-N:1634`

### Apiarist
The testing service:
- **Status API**: `http://apiarist:8080/status`
- **Results**: `http://apiarist:8080/results`
- **Health**: `http://apiarist:8080/health`

### Observability Stack
- **Grafana**: `http://grafana:3000` (admin/admin)
- **Prometheus**: `http://prometheus:9090`
- **Loki**: `http://loki:3100`

## Architecture

```
                            +------------------------------------------+
                            |              Kurtosis Enclave            |
                            +------------------------------------------+
                            |                                          |
  +----------------+        |   +--------------+                       |
  |  Observability |        |   |    Reth      |  (dev mode, 1s)       |
  |  Stack         |        |   |   reth-swap  |                       |
  |                |        |   +------+-------+                       |
  |  Grafana <-----+--------+          |                               |
  |  Prometheus    |        |          | RPC                           |
  |  Loki          |        |          v                               |
  |  Promtail      |        |   +--------------+                       |
  +----------------+        |   |   Bootnode   | <-------------+       |
                            |   +------+-------+               |       |
                            |          | P2P                   |       |
                            |          v                       |       |
                            |   +------+------+--------+       |       |
                            |   |             |        |       |       |
                            |   v             v        v       |       |
                            | +-----+     +-----+   +-----+    |       |
                            | |bee-0|     |bee-1|   |bee-2|    |       |
                            | +-----+     +-----+   +-----+    |       |
                            |                                  |       |
                            |   +--------------------------+   |       |
                            |   |       Apiarist           |---+       |
                            |   |   (stress-tests all)     |           |
                            |   +--------------------------+           |
                            |                                          |
                            +------------------------------------------+
```

## Kurtosis Commands

```bash
# List enclaves
kurtosis enclave ls

# View logs
kurtosis service logs <enclave> reth-swap
kurtosis service logs <enclave> bootnode
kurtosis service logs <enclave> bee-0 -f

# Access services from host
PORT=$(kurtosis port print <enclave> bootnode api | cut -d':' -f2)
curl http://localhost:$PORT/health

# Clean up
kurtosis enclave rm <enclave>
kurtosis clean -a
```

## Why Kurtosis?

[Beekeeper](https://github.com/ethersphere/beekeeper) exists and it's fine. But have you tried *not* running Kubernetes locally?

| Aspect | Beekeeper | Apiary |
|--------|-----------|--------|
| Backend | Kubernetes only | Docker or Kubernetes |
| Setup Time | K8s startup time | However fast Docker starts |
| Configuration | YAML files | Programmable Starlark |
| Local Dev | Requires K3s/K8s | Works with plain Docker |

## Why Reth?

1. **It's Rust** - You know why
2. **Dev mode is nice** - No consensus layer shenanigans
3. **Prometheus metrics** - For when you want to stare at dashboards
4. **Modern codebase** - Written this decade

## Etymology

An *apiary* is where bees live. This is where your Bee nodes live. The metaphor is complete. You're welcome.

## Development

```
apiary/
+-- kurtosis.yml              # Package metadata
+-- main.star                 # Entry point
+-- network_params*.json      # Config examples
+-- src/
    +-- reth.star             # Ethereum client
    +-- bee.star              # Bee nodes
    +-- contracts.star        # Contract deployment
    +-- apiarist.star         # Testing integration
    +-- funding.star          # Node funding
    +-- observability.star    # Grafana/Prometheus
    +-- keygen.star           # Key generation
```

## License

[AGPL-3.0-or-later](LICENSE) - because sharing is caring.
