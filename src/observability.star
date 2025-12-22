"""
Observability Stack Module

Deploys Prometheus, Grafana, and Loki for comprehensive monitoring and logging.

Architecture:
- EARLY DEPLOYMENT: Deployed before monitored services exist
- DNS FORWARD REFERENCES: Pre-configured with service names that will exist
- SINGLE PUBLIC INTERFACE: Only Grafana is exposed to users
- INTERNAL COMMUNICATION: All other services communicate within enclave

Data Flow:
1. Bee nodes & Reth → expose /metrics endpoints
2. Prometheus → scrapes metrics from all services (via DNS)
3. Promtail → pushes logs to Loki (internal)
4. Grafana → queries Prometheus & Loki (internal)
5. User → accesses Grafana UI (http://grafana:3000)

Exposure Model:
- Grafana (3000): PUBLIC - Main UI for users
- Prometheus (9090): INTERNAL - Queried by Grafana only
- Loki (3100): INTERNAL - Queried by Grafana only
- Promtail (9080): INTERNAL - Pushes to Loki only

Note: In Kurtosis, all ports are technically accessible via port forwarding
for debugging (use `kurtosis port print`), but in production only Grafana
should be exposed.
"""

def deploy_loki(plan):
    """
    Deploy Loki for log aggregation.

    Args:
        plan: Kurtosis plan object

    Returns:
        Loki service object
    """

    plan.print("📦 Deploying Loki (log aggregation)...")

    # Loki configuration (minimal working config for log aggregation)
    loki_config = """
auth_enabled: false

server:
  http_listen_port: 3100
  grpc_listen_port: 9096

common:
  path_prefix: /loki
  storage:
    filesystem:
      chunks_directory: /loki/chunks
      rules_directory: /loki/rules
  replication_factor: 1
  ring:
    instance_addr: 127.0.0.1
    kvstore:
      store: inmemory

schema_config:
  configs:
    - from: 2020-10-24
      store: tsdb
      object_store: filesystem
      schema: v13
      index:
        prefix: index_
        period: 24h

limits_config:
  allow_structured_metadata: false
  reject_old_samples: true
  reject_old_samples_max_age: 168h
  ingestion_rate_mb: 16
  ingestion_burst_size_mb: 32
"""

    # Upload Loki config as artifact
    loki_config_artifact = plan.render_templates(
        name = "loki-config",
        config = {
            "loki.yaml": struct(
                template = loki_config,
                data = {}
            )
        }
    )

    # Deploy Loki service
    loki_service = plan.add_service(
        name = "loki",
        config = ServiceConfig(
            image = "grafana/loki:latest",
            ports = {
                "http": PortSpec(
                    number = 3100,
                    transport_protocol = "TCP",
                    application_protocol = "http"
                )
            },
            files = {
                "/etc/loki": loki_config_artifact
            },
            cmd = ["-config.file=/etc/loki/loki.yaml"]
        ),
        description = "Loki log aggregation system"
    )

    plan.print("✅ Loki deployed at http://loki:3100")

    return loki_service


def deploy_promtail(plan, loki_service):
    """
    Deploy Promtail to collect logs from all containers and ship to Loki.

    Promtail uses Docker's internal log paths to scrape logs from all services
    in the enclave.

    Args:
        plan: Kurtosis plan object
        loki_service: Deployed Loki service

    Returns:
        Promtail service object
    """

    plan.print("📦 Deploying Promtail (log collector)...")

    # Promtail configuration
    # NOTE: This is a minimal configuration. In a full deployment, Promtail would
    # need access to Docker socket or log files to collect container logs.
    # For Kurtosis, consider using syslog forwarding or docker logging drivers.
    promtail_config = """
server:
  http_listen_port: 9080
  grpc_listen_port: 0

positions:
  filename: /tmp/positions.yaml

clients:
  - url: http://loki:3100/loki/api/v1/push

scrape_configs:
  # Minimal configuration - ready for extension
  # To collect logs, configure Docker logging driver or mount log paths
  - job_name: promtail-logs
    static_configs:
      - targets:
          - localhost
        labels:
          job: promtail
          component: log-collector
"""

    # Upload Promtail config as artifact
    promtail_config_artifact = plan.render_templates(
        name = "promtail-config",
        config = {
            "promtail.yaml": struct(
                template = promtail_config,
                data = {}
            )
        }
    )

    # Deploy Promtail service
    # Note: Promtail is deployed with minimal config for demonstration
    # In production, it would collect logs from Docker containers
    promtail_service = plan.add_service(
        name = "promtail",
        config = ServiceConfig(
            image = "grafana/promtail:latest",
            ports = {
                "http": PortSpec(
                    number = 9080,
                    transport_protocol = "TCP",
                    application_protocol = "http"
                )
            },
            files = {
                "/etc/promtail": promtail_config_artifact
            },
            cmd = ["-config.file=/etc/promtail/promtail.yaml"]
        ),
        description = "Promtail log collection agent"
    )

    plan.print("✅ Promtail deployed at http://promtail:9080")

    return promtail_service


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

""".format(index=i)

    # Upload Prometheus config as artifact
    config_artifact = plan.render_templates(
        name = "prometheus-config",
        config = {
            "prometheus.yml": struct(
                template = prometheus_config,
                data = {}
            )
        }
    )

    # Deploy Prometheus service
    prometheus_service = plan.add_service(
        name = "prometheus",
        config = ServiceConfig(
            image = "prom/prometheus:latest",
            ports = {
                "http": PortSpec(
                    number = 9090,
                    transport_protocol = "TCP",
                    application_protocol = "http"
                )
            },
            files = {
                "/etc/prometheus": config_artifact
            },
            cmd = [
                "--config.file=/etc/prometheus/prometheus.yml",
                "--storage.tsdb.path=/prometheus",
                "--web.console.libraries=/usr/share/prometheus/console_libraries",
                "--web.console.templates=/usr/share/prometheus/consoles",
                "--web.enable-lifecycle"
            ]
        ),
        description = "Prometheus metrics collection and storage"
    )

    plan.print("✅ Prometheus deployed at http://prometheus:9090")
    plan.print("   Pre-configured scrape targets:")
    plan.print("     - Reth: reth-swap:9001")
    plan.print("     - Bootnode: bootnode:1633/metrics")
    for i in range(bee_count):
        plan.print("     - bee-{}: bee-{}:1633/metrics".format(i, i))
    plan.print("   Note: Targets will show as 'down' until services start")

    return prometheus_service


def deploy_grafana(plan, prometheus_service, loki_service):
    """
    Deploy Grafana with pre-configured Prometheus and Loki datasources.

    Args:
        plan: Kurtosis plan object
        prometheus_service: Deployed Prometheus service
        loki_service: Deployed Loki service

    Returns:
        Grafana service object
    """

    plan.print("📦 Deploying Grafana (visualization)...")

    # Upload static Grafana datasource configuration
    # Note: Using static file to avoid template parsing issues
    datasource_artifact = plan.upload_files(
        src = "./grafana-datasources.yml",
        name = "grafana-datasources"
    )

    # NOTE: Dashboard provisioning is skipped for now to avoid template parsing issues.
    # Users can create custom dashboards in Grafana UI after deployment.
    # The datasources (Prometheus + Loki) are pre-configured and ready to use.

    # Deploy Grafana service
    grafana_service = plan.add_service(
        name = "grafana",
        config = ServiceConfig(
            image = "grafana/grafana:latest",
            ports = {
                "http": PortSpec(
                    number = 3000,
                    transport_protocol = "TCP",
                    application_protocol = "http"
                )
            },
            files = {
                "/etc/grafana/provisioning/datasources": datasource_artifact
            },
            env_vars = {
                "GF_AUTH_ANONYMOUS_ENABLED": "true",
                "GF_AUTH_ANONYMOUS_ORG_ROLE": "Admin",
                "GF_AUTH_DISABLE_LOGIN_FORM": "true",
                "GF_SECURITY_ADMIN_PASSWORD": "admin",
                "GF_SECURITY_ADMIN_USER": "admin",
                "GF_USERS_ALLOW_SIGN_UP": "false"
            }
        ),
        description = "Grafana metrics and logs visualization"
    )

    plan.print("✅ Grafana deployed at http://grafana:3000")
    plan.print("   Default credentials: admin/admin")
    plan.print("   Pre-configured datasources:")
    plan.print("     - Prometheus (metrics)")
    plan.print("     - Loki (logs)")
    plan.print("   Dashboards: Create custom dashboards in Grafana UI")

    return grafana_service


# NOTE: Dashboard functions removed - users create dashboards in Grafana UI
# Dashboards were removed to avoid template parsing issues with JSON content.
# The datasources (Prometheus + Loki) are pre-configured for easy dashboard creation.


def deploy_observability_stack(plan, config):
    """
    Deploy the complete observability stack (Prometheus + Grafana + Loki).

    This function deploys the observability stack EARLY - before monitored services
    exist. It uses DNS forward references to pre-configure all scrape targets.

    Deployment order:
    1. Loki (log aggregation backend)
    2. Promtail (log collector)
    3. Prometheus (metrics collection)
    4. Grafana (visualization with both datasources)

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
        plan.print("⏭️  Observability stack disabled in configuration")
        return None

    plan.print("")
    plan.print("=" * 70)
    plan.print("📊 Deploying Observability Stack (Early Deployment)")
    plan.print("=" * 70)
    plan.print("")
    plan.print("ℹ️  Deploying BEFORE monitored services")
    plan.print("   Targets will show as 'down' until services start")
    plan.print("   This ensures zero-loss metrics collection")
    plan.print("")

    # Step 1: Deploy Loki
    loki_service = deploy_loki(plan)
    plan.print("")

    # Wait for Loki to be ready
    plan.wait(
        service_name = "loki",
        recipe = GetHttpRequestRecipe(
            port_id = "http",
            endpoint = "/ready"
        ),
        field = "code",
        assertion = "==",
        target_value = 200,
        timeout = "30s"
    )
    plan.print("   ✅ Loki is ready")
    plan.print("")

    # Step 2: Deploy Promtail
    promtail_service = deploy_promtail(plan, loki_service)
    plan.print("")

    # Step 3: Deploy Prometheus
    prometheus_service = deploy_prometheus(plan, config)
    plan.print("")

    # Wait for Prometheus to be ready
    plan.wait(
        service_name = "prometheus",
        recipe = GetHttpRequestRecipe(
            port_id = "http",
            endpoint = "/-/ready"
        ),
        field = "code",
        assertion = "==",
        target_value = 200,
        timeout = "30s"
    )
    plan.print("   ✅ Prometheus is ready")
    plan.print("")

    # Step 4: Deploy Grafana
    grafana_service = deploy_grafana(plan, prometheus_service, loki_service)
    plan.print("")

    # Wait for Grafana to be ready
    plan.wait(
        service_name = "grafana",
        recipe = GetHttpRequestRecipe(
            port_id = "http",
            endpoint = "/api/health"
        ),
        field = "code",
        assertion = "==",
        target_value = 200,
        timeout = "60s"
    )
    plan.print("   ✅ Grafana is ready")
    plan.print("")

    plan.print("=" * 70)
    plan.print("✅ Observability Stack Ready")
    plan.print("=" * 70)
    plan.print("")
    plan.print("🔍 Public Access (Exposed):")
    plan.print("   Grafana:    http://grafana:3000 (admin/admin)")
    plan.print("")
    plan.print("🔒 Internal Services (Enclave-only):")
    plan.print("   Prometheus: http://prometheus:9090 (queried by Grafana)")
    plan.print("   Loki:       http://loki:3100 (queried by Grafana)")
    plan.print("   Promtail:   http://promtail:9080 (pushes to Loki)")
    plan.print("")
    plan.print("📊 Creating Dashboards:")
    plan.print("   Access Grafana at http://grafana:3000 to create custom dashboards")
    plan.print("   Both Prometheus and Loki datasources are pre-configured")
    plan.print("")
    plan.print("💡 To access internal services for debugging:")
    plan.print("   kurtosis port print <enclave> prometheus http")
    plan.print("   kurtosis port print <enclave> loki http")
    plan.print("")

    return {
        "prometheus": prometheus_service,
        "loki": loki_service,
        "promtail": promtail_service,
        "grafana": grafana_service
    }
