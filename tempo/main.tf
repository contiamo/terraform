# Grafana Tempo with a trace collector (alloy-tracing) in front of it.
#
#   app --OTLP/HTTP--> alloy-tracing --> Tempo --> S3
#                                          ^
#                                       Grafana
#
# Tempo has no authentication. Access is limited by the NetworkPolicies in
# network-policies.tf, and apps never talk to Tempo directly.

locals {
  alloy_name    = "alloy-tracing"
  tempo_name    = "tempo"
  tenant_label  = "tracing.contiamo.com/tenant"
  otlp_port     = 4318
  tempo_port    = 3200
  alloy_ui_port = 12345

  tempo_url = "http://${local.tempo_name}.${var.namespace}.svc.cluster.local"

  # Kept for every tenant. None of these holds user input in a correctly
  # instrumented app. Left out on purpose: url.path and url.full (IDs, tokens),
  # url.query, db.query.text (some apps put values into the statement), user.*,
  # client.address and all headers.
  base_span_attributes = [
    "db.namespace",
    "db.operation.name",
    "db.system.name",
    "error.type",
    "http.request.method",
    "http.response.status_code",
    "http.route",
    "network.protocol.version",
    "rpc.method",
    "rpc.service",
    "rpc.system",
    "server.address",
    "server.port",
  ]

  # The k8s.* attributes are set by alloy-tracing, not taken from the app.
  resource_attributes = [
    "deployment.environment.name",
    "k8s.namespace.name",
    "k8s.pod.name",
    "service.name",
    "service.namespace",
    "service.version",
    "telemetry.sdk.language",
    "telemetry.sdk.name",
    "telemetry.sdk.version",
  ]

  alloy_config = templatefile("${path.module}/assets/config.alloy.tftpl", {
    tenants = {
      for id, t in var.tenants : id => {
        span_attributes = sort(distinct(concat(local.base_span_attributes, t.span_attributes)))
      }
    }
    resource_attributes = local.resource_attributes
    tenant_label        = local.tenant_label
    otlp_port           = local.otlp_port
    tempo_otlp_url      = "${local.tempo_url}:${local.otlp_port}"
  })

  tempo_config = templatefile("${path.module}/assets/tempo.yaml.tftpl", {
    bucket         = aws_s3_bucket.traces.id
    region         = data.aws_region.current.region
    retention      = "${var.retention_days * 24}h"
    otlp_port      = local.otlp_port
    tempo_port     = local.tempo_port
    reporting      = false
    data_directory = "/var/tempo"
  })

  restricted_container = {
    allowPrivilegeEscalation = false
    readOnlyRootFilesystem   = true
    capabilities             = { drop = ["ALL"] }
  }
}

data "aws_region" "current" {}

resource "kubernetes_namespace_v1" "tracing" {
  metadata {
    name = var.namespace
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
    }
  }
}

resource "helm_release" "tempo" {
  depends_on = [
    aws_eks_pod_identity_association.tempo,
    aws_iam_role_policy.tempo,
    kubernetes_network_policy_v1.default_deny,
    kubernetes_network_policy_v1.tempo,
  ]

  name       = local.tempo_name
  repository = "https://grafana-community.github.io/helm-charts"
  chart      = "tempo"
  version    = "3.2.2"
  namespace  = kubernetes_namespace_v1.tracing.metadata[0].name

  values = [yamlencode({
    # More than one replica is not supported in single-binary mode.
    replicas = 1
    config   = local.tempo_config
    tempo = {
      resources       = var.tempo_resources
      securityContext = local.restricted_container
      # No volume claim: traces are in S3, and a restart loses at most what
      # Tempo had not written there yet.
      extraVolumeMounts = [{ name = "data", mountPath = "/var/tempo" }]
    }
    extraVolumes = [{ name = "data", emptyDir = { sizeLimit = "10Gi" } }]
    securityContext = {
      runAsNonRoot   = true
      runAsUser      = 10001
      runAsGroup     = 10001
      fsGroup        = 10001
      seccompProfile = { type = "RuntimeDefault" }
    }
    serviceAccount = {
      name = local.tempo_name
      # Tempo does not use the Kubernetes API. Pod Identity mounts its own token.
      automountServiceAccountToken = false
    }
    serviceMonitor = {
      enabled          = true
      additionalLabels = var.service_monitor_labels
    }
  })]
}

resource "helm_release" "alloy_tracing" {
  depends_on = [
    kubernetes_network_policy_v1.default_deny,
    kubernetes_network_policy_v1.alloy,
    helm_release.tempo,
  ]

  name       = local.alloy_name
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.17.0"
  namespace  = kubernetes_namespace_v1.tracing.metadata[0].name

  values = [yamlencode({
    crds = { create = false }
    global = {
      podSecurityContext = {
        runAsNonRoot   = true
        runAsUser      = 473
        runAsGroup     = 473
        fsGroup        = 473
        seccompProfile = { type = "RuntimeDefault" }
      }
    }
    controller = {
      type     = "deployment"
      replicas = 2
      # There is no config reloader; a changed config rolls the pods.
      podAnnotations      = { "checksum/config" = sha256(local.alloy_config) }
      podDisruptionBudget = { enabled = true, maxUnavailable = 1 }
      topologySpreadConstraints = [{
        maxSkew           = 1
        topologyKey       = "kubernetes.io/hostname"
        whenUnsatisfiable = "ScheduleAnyway"
        labelSelector     = { matchLabels = { "app.kubernetes.io/instance" = local.alloy_name } }
      }]
      volumes = { extra = [{ name = "tmp", emptyDir = {} }] }
    }
    configReloader = { enabled = false }
    alloy = {
      enableReporting = false
      configMap       = { create = true, content = local.alloy_config }
      extraPorts = [{
        name       = "otlp-http"
        port       = local.otlp_port
        targetPort = local.otlp_port
        protocol   = "TCP"
      }]
      mounts          = { extra = [{ name = "tmp", mountPath = "/tmp" }] }
      resources       = var.alloy_resources
      securityContext = local.restricted_container
    }
    # Least privilege instead of the chart's broad default role: this Alloy
    # only looks up which pod, and so which namespace, sent a span. The
    # chart needs at least one entry in each of the two lists.
    rbac = {
      rules        = [{ apiGroups = [""], resources = ["pods"], verbs = ["get", "list", "watch"] }]
      clusterRules = [{ apiGroups = [""], resources = ["namespaces"], verbs = ["get", "list", "watch"] }]
    }
    serviceMonitor = {
      enabled          = true
      additionalLabels = var.service_monitor_labels
    }
  })]
}

# Picked up by the Grafana data source sidecar. The header selects the tenant.
resource "kubernetes_config_map_v1" "grafana_datasources" {
  metadata {
    name      = "tempo-grafana-datasources"
    namespace = var.monitoring_namespace
    labels    = { grafana_datasource = "1" }
  }

  data = {
    "tempo-datasources.yaml" = yamlencode({
      apiVersion = 1
      datasources = [
        for id, t in var.tenants : {
          name           = "Tempo ${id}"
          uid            = "tempo-${id}"
          type           = "tempo"
          access         = "proxy"
          orgId          = t.grafana_org_id
          url            = "${local.tempo_url}:${local.tempo_port}"
          jsonData       = { httpHeaderName1 = "X-Scope-OrgID" }
          secureJsonData = { httpHeaderValue1 = id }
        }
      ]
    })
  }
}
