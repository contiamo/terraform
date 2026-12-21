variable "target_cluster" {
  description = "Target cluster type. 'eks' uses IRSA for Loki bucket access; any other value provisions Loki with static AWS credentials and a PVC-backed storage class."
  type        = string
  default     = "eks"
}

variable "target_namespace" {
  type        = string
  description = "The namespace where the monitoring stack will be deployed."
  default     = "monitoring"
}

variable "kube_prometheus_version" {
  type        = string
  description = "kube-prometheus-stack Helm chart version."
}

variable "loki_version" {
  type        = string
  description = "Loki Helm chart version."
}

variable "loki_storage_bucket_name" {
  type        = string
  description = "The name of the S3 bucket where Loki will store logs. This bucket will be created by Terraform."
}

variable "loki_storage_bucket_secret_access_key" {
  type        = string
  description = "Secret access key for the S3 bucket where Loki stores logs. Used only when target_cluster != \"eks\"; EKS deployments authenticate via IRSA."
  sensitive   = true
  default     = ""
}

variable "loki_storage_bucket_access_key_id" {
  type        = string
  description = "Access key ID for the S3 bucket where Loki stores logs. Used only when target_cluster != \"eks\"; EKS deployments authenticate via IRSA."
  sensitive   = true
  default     = ""
}

variable "loki_retention_period" {
  description = "How long Loki keeps logs, as a Loki duration in whole days (e.g. 730d, 365d), or 0s to keep them for ever. The compactor deletes older chunks and index tables from the bucket. The default, 730d, keeps two years."
  type        = string
  default     = "730d"

  validation {
    condition     = var.loki_retention_period == "0s" || can(regex("^[0-9]+d$", var.loki_retention_period))
    error_message = "Use whole days (e.g. 730d) or 0s; Loki needs a multiple of the 24h index period."
  }
}

variable "loki_retention_sweep_interval" {
  description = "How often the Loki compactor applies retention (compactor.apply_retention_interval). Each sweep reads every index table, so a short interval means many S3 calls; 0s would sweep on every 10-minute compaction cycle."
  type        = string
  default     = "24h"
}

variable "loki_storage_class_name" {
  type        = string
  description = "StorageClass for Loki PVCs (read/write/backend persistence). Only used when target_cluster != \"eks\"."
  default     = "gp2"
}

variable "aws_tags" {
  type        = map(string)
  description = "Tags to apply to AWS resources. S3 bucket for Loki storage and IAM role for Loki service account."
  default = {
    "ManagedBy" = "Terraform"
  }
}

variable "oidc_provider_arn" {
  type        = string
  description = "ARN of the OIDC provider for the EKS cluster (IRSA for the Loki service account). Leave empty for non-EKS deployments."
  default     = ""
}

variable "grafana_admin_user" {
  type        = string
  description = "The admin user for Grafana."
}

variable "grafana_admin_password" {
  type        = string
  description = "The admin password for Grafana."
  sensitive   = true
}

variable "grafana_pvc_size" {
  description = "The size of the Grafana Persistent Volume Claim."
  type        = string
}

variable "grafana_pvc_storage_class" {
  description = "StorageClass for the Grafana PVC. Leave empty to use the cluster's default StorageClass."
  type        = string
  default     = ""
}

variable "grafana_gateway_parent_ref" {
  description = "Gateway parentRef for the Grafana HTTPRoute (name/namespace/sectionName). Required unless listener_set is set, which replaces it."
  type = object({
    name         = string
    namespace    = string
    section_name = string
  })
  default = null
}

variable "alert_manager_gateway_parent_ref" {
  description = "Gateway parentRef for the Alertmanager HTTPRoute (name/namespace/sectionName). Required unless listener_set is set, which replaces it."
  type = object({
    name         = string
    namespace    = string
    section_name = string
  })
  default = null
}

variable "listener_set" {
  description = <<-EOT
    Serve Grafana and Alertmanager through a ListenerSet the module creates in
    the monitoring namespace, instead of attaching the HTTPRoutes to an existing
    Gateway listener. Use it when the Gateway has no listener for these hosts,
    such as the tailnet identity gateway (github.com/contiamo/tailnet-id-gateway),
    which takes per-app ListenerSets.

    The ListenerSet attaches to gateway_name in gateway_namespace and has one
    HTTPS listener per host (sections "grafana" and "alertmanager"). cert-manager
    issues each host's certificate through cluster_issuer, which must be able to
    validate both hosts (e.g. a Route 53 DNS-01 issuer). When set, the
    *_gateway_parent_ref variables are ignored. Null (the default) keeps the
    routes on those Gateway listeners.
  EOT
  type = object({
    gateway_name      = string
    gateway_namespace = string
    cluster_issuer    = string
  })
  default = null

  validation {
    condition     = var.listener_set == null ? (var.grafana_gateway_parent_ref != null && var.alert_manager_gateway_parent_ref != null) : true
    error_message = "Set grafana_gateway_parent_ref and alert_manager_gateway_parent_ref, or set listener_set."
  }
}

variable "alert_manager_host" {
  description = "The host for Alert Manager"
  type        = string
}

variable "alert_manager_slack_webhook_url" {
  description = "The Slack Webhook URL for Alert Manager"
  type        = string
  sensitive   = true
}

variable "alert_manager_slack_webhook_url_web_endpoint_monitoring" {
  description = "Slack Webhook URL for the Web Endpoint monitoring (blackbox exporter). Falls back to alert_manager_slack_webhook_url when empty."
  type        = string
  sensitive   = true
  default     = ""
}

variable "grafana_host" {
  description = "The host for Grafana"
  type        = string
}

variable "blackbox_exporter_version" {
  type        = string
  description = "Blackbox exporter version."
  default     = "9.0.0"
}

variable "blackbox_exporter" {
  description = "Whether to install the Blackbox Exporter"
  type        = bool
  default     = true
}

variable "grafana_plugins" {
  description = "List of Grafana plugins to install."
  type        = list(string)
  default     = []
}

variable "grafana_oauth_enabled" {
  description = "Enable OAuth authentication for Grafana."
  type        = bool
  default     = false
}

variable "grafana_oauth_name" {
  description = "Display name for the OAuth provider (shown on the Grafana login page)."
  type        = string
  default     = "OAuth"
}

variable "grafana_oauth_client_id" {
  description = "OAuth client ID."
  type        = string
  default     = ""
}

variable "grafana_oauth_client_secret" {
  description = "OAuth client secret."
  type        = string
  sensitive   = true
  default     = ""
}

variable "grafana_oauth_scopes" {
  description = "OAuth scopes (space-separated)."
  type        = string
  default     = "openid email profile"
}

variable "grafana_oauth_auth_url" {
  description = "OAuth authorization URL."
  type        = string
  default     = ""
}

variable "grafana_oauth_token_url" {
  description = "OAuth token URL."
  type        = string
  default     = ""
}

variable "grafana_oauth_api_url" {
  description = "OAuth API / userinfo URL."
  type        = string
  default     = ""
}

variable "grafana_oauth_role_attribute_path" {
  description = "JMESPath expression used to resolve the Grafana role from the OAuth userinfo response."
  type        = string
  default     = ""
}

variable "grafana_oauth_role_attribute_strict" {
  description = "If true, deny login when the Grafana role cannot be extracted via role_attribute_path."
  type        = bool
  default     = false
}

variable "grafana_oauth_use_refresh_token" {
  description = "Enable refresh token usage for OAuth."
  type        = bool
  default     = true
}

variable "grafana_oauth_auto_login" {
  description = "Skip the Grafana login page and redirect directly to the OAuth provider."
  type        = bool
  default     = false
}

variable "grafana_oauth_skip_org_role_sync" {
  description = "Skip syncing org roles from the OAuth provider on login (preserves manual org assignments)."
  type        = bool
  default     = false
}

variable "grafana_auto_assign_org_id" {
  description = "Default org ID for new OAuth users. 0 falls back to Grafana's default org (1)."
  type        = number
  default     = 0
}

variable "grafana_extra_dashboard_providers" {
  description = "Additional dashboard providers for multi-org support. Each entry mounts a ConfigMap at /var/lib/grafana/dashboards/<name> and provisions into the specified org."
  type = list(object({
    name           = string
    org_id         = number
    configmap_name = string
  }))
  default = []
}

########################################
# Resource sizing
#
# The Loki chart ships caches sized for a high-volume deployment: chunksCache
# defaults to 8192 MB and resultsCache to 1024 MB, and the chart derives the
# memcached memory request/limit as floor(allocatedMemory * 1.2) while
# hardcoding a 500m CPU request. On a small cluster that reserves ~11 GiB of
# memory and 1 vCPU for two caches, which is often more than every application
# workload combined. These variables make the sizing explicit.
#
# Defaults below reproduce the chart's own defaults, so adopting a module
# version that includes them changes nothing until a caller opts in.
########################################

variable "loki_chunks_cache_allocated_memory_mb" {
  description = "Memory in MB handed to the Loki chunks-cache memcached (its `-m` flag). The module derives the container memory request/limit from this as floor(x * 1.2), matching the chart's formula. Chart default is 8192; check `memcached_current_bytes` on the exporter before lowering it."
  type        = number
  default     = 8192

  validation {
    condition     = var.loki_chunks_cache_allocated_memory_mb >= 64
    error_message = "Below ~64 MB memcached thrashes and the cache stops being useful."
  }
}

variable "loki_chunks_cache_cpu_request" {
  description = "CPU request for the Loki chunks-cache memcached container. The chart hardcodes 500m, which these caches do not come close to using."
  type        = string
  default     = "500m"
}

variable "loki_results_cache_allocated_memory_mb" {
  description = "Memory in MB handed to the Loki results-cache memcached (its `-m` flag). Derived request/limit as per loki_chunks_cache_allocated_memory_mb. Chart default is 1024."
  type        = number
  default     = 1024

  validation {
    condition     = var.loki_results_cache_allocated_memory_mb >= 64
    error_message = "Below ~64 MB memcached thrashes and the cache stops being useful."
  }
}

variable "loki_results_cache_cpu_request" {
  description = "CPU request for the Loki results-cache memcached container. The chart hardcodes 500m."
  type        = string
  default     = "500m"
}

variable "grafana_resources" {
  description = "Resource requests and limits for the Grafana container. The default reproduces what this module previously hardcoded (500m / 2Gi on both sides)."
  type = object({
    requests = object({
      cpu    = string
      memory = string
    })
    limits = object({
      cpu    = string
      memory = string
    })
  })
  default = {
    requests = { cpu = "500m", memory = "2Gi" }
    limits   = { cpu = "500m", memory = "2Gi" }
  }
}

variable "prometheus_storage_size_gb" {
  description = "Size in GiB of the Prometheus volume. Prometheus also gets a size-based retention of 90% of this figure (in GB), so it deletes the oldest data before the volume fills, whatever prometheus_retention says. 30 GiB holds about 30 days for a cluster with ~200k series."
  type        = number
  default     = 30

  validation {
    condition     = var.prometheus_storage_size_gb >= 5
    error_message = "Use at least 5 GiB; below that the size-based retention leaves almost no history."
  }
}

variable "prometheus_retention" {
  description = "How long Prometheus keeps data, in Prometheus duration format (e.g. 30d, 12w). The size-based limit from prometheus_storage_size_gb applies as well; whichever is reached first wins."
  type        = string
  default     = "30d"
}

variable "prometheus_storage_class" {
  description = "StorageClass for the Prometheus volume. Leave empty to use grafana_pvc_storage_class, and if that is empty too, the cluster's default StorageClass. Clusters without a default class (OTC CCE) therefore need one of the two set."
  type        = string
  default     = ""
}

variable "prometheus_resources" {
  description = "Resource requests (and optional limits) for the Prometheus container. The default reserves roughly what Prometheus uses on our clusters (665-870 MiB, a few dozen millicores) and sets no limit, so large dashboard queries are not OOM-killed."
  type = object({
    requests = map(string)
    limits   = optional(map(string), {})
  })
  default = {
    requests = { cpu = "100m", memory = "1Gi" }
  }
}

variable "grafana_image_tag" {
  type        = string
  default     = null
  description = <<-EOT
    Grafana image tag (docker.io/grafana/grafana), overriding the one the
    kube-prometheus-stack chart's bundled Grafana chart pins. Use it to take a
    Grafana patch or security release before a chart ships it, for example
    "13.2.8". Null (default) keeps the chart's tag. Remove the override once
    kube_prometheus_version bundles that Grafana version or newer.
  EOT
}

variable "loki_image_tag" {
  type        = string
  default     = null
  description = <<-EOT
    Loki image tag (docker.io/grafana/loki), overriding the chart's appVersion.
    Use it to take a Loki patch release before a chart ships it, for example
    "3.6.23". Null (default) keeps the chart's tag. Remove the override once
    loki_version ships that Loki version or newer.
  EOT
}

variable "system_scheduling" {
  description = "Node selection for the stack's controllers and stores (Prometheus operator, Prometheus, Alertmanager, kube-state-metrics, Grafana, Loki except the canary, the alloy-v1 event shipper, the blackbox exporter), e.g. to keep them on a dedicated, tainted node pool. An object with `nodeSelector` (map of labels) and `tolerations` (list of Kubernetes tolerations), passed as is to each chart. The DaemonSets (node-exporter, alloy-logs, loki-canary) are not affected. Null leaves the charts' defaults."
  type = object({
    nodeSelector = map(string)
    tolerations = list(object({
      key      = string
      operator = string
      value    = optional(string)
      effect   = optional(string)
    }))
  })
  default = null
}
