"""
Observability Stack Module

Deploys Prometheus, Grafana, and Tempo for comprehensive monitoring and tracing.

Architecture:
- EARLY DEPLOYMENT: Deployed before monitored services exist
- DNS FORWARD REFERENCES: Pre-configured with service names that will exist
- SINGLE PUBLIC INTERFACE: Only Grafana is exposed to users
- INTERNAL COMMUNICATION: All other services communicate within enclave

Data Flow:
1. Bee nodes & Reth → expose /metrics endpoints
2. Prometheus → scrapes metrics from all services (via DNS)
3. Bee nodes → send traces to Tempo (via Jaeger UDP protocol)
4. Grafana → queries Prometheus & Tempo (internal)
5. User → accesses Grafana UI (http://grafana:3000)

Exposure Model:
- Grafana (3000): PUBLIC - Main UI for users
- Prometheus (9090): INTERNAL - Queried by Grafana only
- Tempo (3200): INTERNAL - Queried by Grafana only
- Tempo (6831/UDP): INTERNAL - Receives traces from Bee nodes

Note on Logging:
Kurtosis does not allow Docker socket mounting, so in-enclave log collection
is not possible. Use `kurtosis service logs <enclave> <service>` for log access,
or run `kurtosis grafloki start` before deployment for external Loki integration.
"""


def deploy_tempo(plan):
    """
    Deploy Tempo for distributed tracing.

    Tempo receives traces from Bee nodes via the Jaeger UDP protocol (port 6831)
    and provides a query API for Grafana.

    Args:
        plan: Kurtosis plan object

    Returns:
        Tempo service object
    """

    plan.print("Deploying Tempo (distributed tracing)...")

    # Tempo configuration with Jaeger receiver for Bee nodes
    tempo_config = """
server:
  http_listen_port: 3200

distributor:
  receivers:
    jaeger:
      protocols:
        thrift_compact:
          endpoint: 0.0.0.0:6831
        thrift_binary:
          endpoint: 0.0.0.0:6832
        thrift_http:
          endpoint: 0.0.0.0:14268
        grpc:
          endpoint: 0.0.0.0:14250
    otlp:
      protocols:
        grpc:
          endpoint: 0.0.0.0:4317
        http:
          endpoint: 0.0.0.0:4318

ingester:
  trace_idle_period: 10s
  max_block_bytes: 1_000_000
  max_block_duration: 5m

compactor:
  compaction:
    compaction_window: 1h
    max_block_bytes: 100_000_000
    block_retention: 1h
    compacted_block_retention: 10m

storage:
  trace:
    backend: local
    local:
      path: /tmp/tempo/blocks
    wal:
      path: /tmp/tempo/wal

metrics_generator:
  registry:
    external_labels:
      source: tempo
      cluster: swarm-kurtosis
  storage:
    path: /tmp/tempo/generator/wal
    remote_write:
      - url: http://prometheus:9090/api/v1/write
        send_exemplars: true
  processor:
    local_blocks:
      flush_to_storage: true
    service_graphs:
      dimensions:
        - service.name
    span_metrics:
      dimensions:
        - service.name

overrides:
  defaults:
    metrics_generator:
      processors: [local-blocks, service-graphs, span-metrics]
"""

    # Upload Tempo config as artifact
    tempo_config_artifact = plan.render_templates(
        name="tempo-config", config={"tempo.yaml": struct(template=tempo_config, data={})}
    )

    # Deploy Tempo service
    tempo_service = plan.add_service(
        name="tempo",
        config=ServiceConfig(
            image="grafana/tempo:latest",
            ports={
                "http": PortSpec(
                    number=3200, transport_protocol="TCP", application_protocol="http"
                ),
                "jaeger-compact": PortSpec(
                    number=6831, transport_protocol="UDP"
                ),
                "jaeger-binary": PortSpec(
                    number=6832, transport_protocol="UDP"
                ),
                "jaeger-http": PortSpec(
                    number=14268, transport_protocol="TCP", application_protocol="http"
                ),
                "otlp-grpc": PortSpec(
                    number=4317, transport_protocol="TCP"
                ),
                "otlp-http": PortSpec(
                    number=4318, transport_protocol="TCP", application_protocol="http"
                ),
            },
            files={"/etc/tempo": tempo_config_artifact},
            cmd=["-config.file=/etc/tempo/tempo.yaml"],
        ),
        description="Tempo distributed tracing backend",
    )

    plan.print("   Tempo deployed at http://tempo:3200")
    plan.print("   Jaeger receiver: tempo:6831 (UDP compact thrift)")

    return tempo_service


def deploy_prometheus(plan, config):
    """
    Deploy Prometheus with pre-configured scrape targets using DNS forward references.

    This function deploys Prometheus BEFORE the monitored services exist. It uses
    DNS names that will resolve once services are deployed. Prometheus will show
    targets as "down" until services start, then automatically begin collecting.

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary containing bee_count

    Returns:
        Prometheus service object
    """

    plan.print("📦 Deploying Prometheus (metrics collection)...")

    bee_count = config.get("bee_count", 3)

    # Generate Prometheus scrape configs with DNS forward references
    # These service names will exist in the future
    prometheus_config = """
global:
  scrape_interval: 15s
  evaluation_interval: 15s
  external_labels:
    cluster: 'swarm-kurtosis'
    environment: 'development'

scrape_configs:
  # Prometheus itself
  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']
        labels:
          service: 'prometheus'
          type: 'observability'

  # Reth blockchain metrics (DNS forward reference)
  - job_name: 'reth'
    static_configs:
      - targets: ['reth-swap:9001']
        labels:
          service: 'reth'
          type: 'blockchain'

  # Bee bootnode metrics (DNS forward reference)
  - job_name: 'bootnode'
    static_configs:
      - targets: ['bootnode:1633']
        labels:
          service: 'bootnode'
          type: 'bootnode'
          node_index: '0'
    metrics_path: '/metrics'

"""

    # Add Bee node scrape configs (DNS forward references)
    for i in range(bee_count):
        prometheus_config += """  # Bee node {index} (DNS forward reference)
  - job_name: 'bee-{index}'
    static_configs:
      - targets: ['bee-{index}:1633']
        labels:
          service: 'bee-{index}'
          type: 'bee-node'
          node_index: '{index}'
    metrics_path: '/metrics'

""".format(
            index=i
        )

    # Add Apiarist scrape config (DNS forward reference)
    prometheus_config += """  # Apiarist testing service (DNS forward reference)
  - job_name: 'apiarist'
    static_configs:
      - targets: ['apiarist:8080']
        labels:
          service: 'apiarist'
          type: 'testing'
    metrics_path: '/metrics'
    scrape_interval: 5s

"""

    # Upload Prometheus config as artifact
    config_artifact = plan.render_templates(
        name="prometheus-config",
        config={"prometheus.yml": struct(template=prometheus_config, data={})},
    )

    # Deploy Prometheus service
    prometheus_service = plan.add_service(
        name="prometheus",
        config=ServiceConfig(
            image="prom/prometheus:latest",
            ports={
                "http": PortSpec(
                    number=9090, transport_protocol="TCP", application_protocol="http"
                )
            },
            files={"/etc/prometheus": config_artifact},
            cmd=[
                "--config.file=/etc/prometheus/prometheus.yml",
                "--storage.tsdb.path=/prometheus",
                "--web.console.libraries=/usr/share/prometheus/console_libraries",
                "--web.console.templates=/usr/share/prometheus/consoles",
                "--web.enable-lifecycle",
            ],
        ),
        description="Prometheus metrics collection and storage",
    )

    plan.print("✅ Prometheus deployed at http://prometheus:9090")
    plan.print("   Pre-configured scrape targets:")
    plan.print("     - Reth: reth-swap:9001")
    plan.print("     - Bootnode: bootnode:1633/metrics")
    for i in range(bee_count):
        plan.print("     - bee-{}: bee-{}:1633/metrics".format(i, i))
    plan.print("     - Apiarist: apiarist:8080/metrics")
    plan.print("   Note: Targets will show as 'down' until services start")

    return prometheus_service


def deploy_grafana(plan, prometheus_service, tempo_service):
    """
    Deploy Grafana with pre-configured Prometheus and Tempo datasources.

    Args:
        plan: Kurtosis plan object
        prometheus_service: Deployed Prometheus service
        tempo_service: Deployed Tempo service

    Returns:
        Grafana service object
    """

    plan.print("Deploying Grafana (visualization)...")

    # Upload static Grafana datasource configuration
    # Note: Using static file to avoid template parsing issues
    # Path is relative to this file (src/), so go up one level to package root
    datasource_artifact = plan.upload_files(
        src="../grafana-datasources.yml", name="grafana-datasources"
    )

    # Deploy Grafana service
    grafana_service = plan.add_service(
        name="grafana",
        config=ServiceConfig(
            image="grafana/grafana:latest",
            ports={
                "http": PortSpec(
                    number=3000, transport_protocol="TCP", application_protocol="http"
                )
            },
            files={"/etc/grafana/provisioning/datasources": datasource_artifact},
            env_vars={
                "GF_AUTH_ANONYMOUS_ENABLED": "true",
                "GF_AUTH_ANONYMOUS_ORG_ROLE": "Admin",
                "GF_AUTH_DISABLE_LOGIN_FORM": "true",
                "GF_SECURITY_ADMIN_PASSWORD": "admin",
                "GF_SECURITY_ADMIN_USER": "admin",
                "GF_USERS_ALLOW_SIGN_UP": "false",
            },
        ),
        description="Grafana metrics and traces visualization",
    )

    plan.print("   Grafana deployed at http://grafana:3000")
    plan.print("   Pre-configured datasources:")
    plan.print("     - Prometheus (metrics)")
    plan.print("     - Tempo (traces)")

    return grafana_service


# NOTE: Dashboard functions removed - users create dashboards in Grafana UI
# Dashboards were removed to avoid template parsing issues with JSON content.
# The datasources (Prometheus + Tempo) are pre-configured for easy dashboard creation.


def deploy_observability_stack(plan, config):
    """
    Deploy the complete observability stack (Prometheus + Grafana + Tempo).

    This function deploys the observability stack EARLY - before monitored services
    exist. It uses DNS forward references to pre-configure all scrape targets.

    Deployment order:
    1. Tempo (distributed tracing backend)
    2. Prometheus (metrics collection)
    3. Grafana (visualization with both datasources)

    Args:
        plan: Kurtosis plan object
        config: Configuration dictionary

    Returns:
        Dictionary with observability services, or None if disabled
    """

    # Check if observability is enabled
    enable_observability = config.get("enable_observability", True)

    if not enable_observability:
        plan.print("")
        plan.print("Observability stack disabled in configuration")
        return None

    plan.print("")
    plan.print("=" * 70)
    plan.print("Step 1/9: Deploying Observability Stack (Early Deployment)")
    plan.print("=" * 70)
    plan.print("")
    plan.print("   Deploying BEFORE monitored services")
    plan.print("   Targets will show as 'down' until services start")
    plan.print("   This ensures zero-loss metrics and trace collection")
    plan.print("")

    # Step 1: Deploy Tempo
    tempo_service = deploy_tempo(plan)
    plan.print("")

    # Wait for Tempo to be ready
    plan.wait(
        service_name="tempo",
        recipe=GetHttpRequestRecipe(port_id="http", endpoint="/ready"),
        field="code",
        assertion="==",
        target_value=200,
        timeout="30s",
    )
    plan.print("   Tempo is ready")
    plan.print("")

    # Step 2: Deploy Prometheus
    prometheus_service = deploy_prometheus(plan, config)
    plan.print("")

    # Wait for Prometheus to be ready
    plan.wait(
        service_name="prometheus",
        recipe=GetHttpRequestRecipe(port_id="http", endpoint="/-/ready"),
        field="code",
        assertion="==",
        target_value=200,
        timeout="30s",
    )
    plan.print("   Prometheus is ready")
    plan.print("")

    # Step 3: Deploy Grafana
    grafana_service = deploy_grafana(plan, prometheus_service, tempo_service)
    plan.print("")

    # Wait for Grafana to be ready
    plan.wait(
        service_name="grafana",
        recipe=GetHttpRequestRecipe(port_id="http", endpoint="/api/health"),
        field="code",
        assertion="==",
        target_value=200,
        timeout="60s",
    )
    plan.print("   Grafana is ready")
    plan.print("")

    plan.print("=" * 70)
    plan.print("Observability Stack Ready")
    plan.print("=" * 70)
    plan.print("")
    plan.print("Public Access:")
    plan.print("   Grafana:    http://grafana:3000 (anonymous admin)")
    plan.print("")
    plan.print("Internal Services:")
    plan.print("   Prometheus: http://prometheus:9090 (metrics)")
    plan.print("   Tempo:      http://tempo:3200 (traces)")
    plan.print("   Tempo:      tempo:6831/UDP (Jaeger receiver for Bee nodes)")
    plan.print("")
    plan.print("Logs:")
    plan.print("   Use: kurtosis service logs <enclave> <service>")
    plan.print("   Or run `kurtosis grafloki start` before deployment")
    plan.print("")

    return {
        "prometheus": prometheus_service,
        "tempo": tempo_service,
        "grafana": grafana_service,
    }
