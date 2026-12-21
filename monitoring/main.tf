locals {
  loki_svc_account_name           = "loki"
  is_eks                          = var.target_cluster == "eks"
  loki_values_template            = local.is_eks ? "${path.module}/assets/helm-values-loki.tpl" : "${path.module}/assets/helm-values-loki-non-eks.tpl"
  loki_role_arn                   = local.is_eks ? module.loki_service_account_role[0].arn : ""
  web_endpoint_monitoring_webhook = var.alert_manager_slack_webhook_url_web_endpoint_monitoring != "" ? var.alert_manager_slack_webhook_url_web_endpoint_monitoring : var.alert_manager_slack_webhook_url

  # Mirror the chart's own sizing rule -- round(allocatedMemory * 1.2), which it
  # implements in integer arithmetic as div (add (mul x 12) 5) 10 -- rather
  # than letting the caller set memcached's `-m` and the container memory limit
  # independently. Setting `resources` in the chart replaces the whole block, so
  # an inconsistent pair (say -m 1024 with a 256Mi limit) would OOMKill the
  # cache on first fill. Deriving it here makes that impossible.
  loki_chunks_cache_memory_mi  = floor((var.loki_chunks_cache_allocated_memory_mb * 12 + 5) / 10)
  loki_results_cache_memory_mi = floor((var.loki_results_cache_allocated_memory_mb * 12 + 5) / 10)

  # With listener_set the HTTPRoutes attach to the module's ListenerSet instead
  # of the caller's Gateway listeners (see helm-values-monitoring.tpl).
  listener_set_name = "monitoring"
}

# Prep. namespace:
resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = var.target_namespace
  }
}
# Create Loki storage bucket:
resource "aws_s3_bucket" "loki_storage" {
  bucket = var.loki_storage_bucket_name
  tags   = var.aws_tags
}

# Grant Loki access to the new bucket via a dedicated role (EKS only — non-EKS
# clusters use static AWS credentials passed through the Helm values).
resource "aws_iam_policy" "loki_storage_policy" {
  count       = local.is_eks ? 1 : 0
  name        = "loki-svc-account-policy"
  description = "Policy for Loki storage bucket"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = [
          "s3:*",
        ]
        Effect = "Allow"
        Resource = [
          aws_s3_bucket.loki_storage.arn,
        "${aws_s3_bucket.loki_storage.arn}/*", ]
      },
    ]
  })
  tags = var.aws_tags
}

# Pre-v0.19.0 these were declared without `count` (EKS-only module). Adding
# the toggle for non-EKS clusters required `count`, so existing EKS callers
# need `moved` blocks to avoid a destroy/create on the IAM role.
moved {
  from = aws_iam_policy.loki_storage_policy
  to   = aws_iam_policy.loki_storage_policy[0]
}

moved {
  from = module.loki_service_account_role
  to   = module.loki_service_account_role[0]
}

module "loki_service_account_role" {
  count   = local.is_eks ? 1 : 0
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.2.1"
  name    = "loki-svc-account-role"
  policies = {
    bucket = aws_iam_policy.loki_storage_policy[0].arn,
  }
  oidc_providers = {
    one = {
      provider_arn = var.oidc_provider_arn
      namespace_service_accounts = [
        "${kubernetes_namespace_v1.monitoring.metadata[0].name}:${local.loki_svc_account_name}"
      ]
    }
  }
}
# Get current region:
data "aws_region" "current" {}
# Create Loki Helm release:
resource "helm_release" "loki" {
  depends_on = [
    kubernetes_namespace_v1.monitoring,
    aws_s3_bucket.loki_storage,
    module.loki_service_account_role,
  ]
  name       = "loki"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "loki"
  version    = var.loki_version
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  # The loki-canary DaemonSet rolls one node at a time; on EKS (11 nodes) a
  # chart bump took longer than Helm's default 5 min and the apply errored
  # after the rollout had in fact succeeded.
  timeout = 900
  values = concat([
    templatefile(local.loki_values_template,
      {
        LOKI_BUCKET_AWS_REGION                 = data.aws_region.current.region,
        LOKI_STORAGE_BUCKET_NAME               = aws_s3_bucket.loki_storage.id,
        LOKI_STORAGE_BUCKET_SECRET_ACCESS_KEY  = var.loki_storage_bucket_secret_access_key,
        LOKI_STORAGE_BUCKET_ACCESS_KEY_ID      = var.loki_storage_bucket_access_key_id,
        LOKI_STORAGE_CLASS_NAME                = var.loki_storage_class_name,
        LOKI_SVC_ACCOUNT_NAME                  = local.loki_svc_account_name,
        LOKI_SVC_ACCOUNT_IAM_ROLE_ARN          = local.loki_role_arn,
        LOKI_CHUNKS_CACHE_ALLOCATED_MEMORY_MB  = var.loki_chunks_cache_allocated_memory_mb,
        LOKI_CHUNKS_CACHE_MEMORY_MI            = local.loki_chunks_cache_memory_mi,
        LOKI_CHUNKS_CACHE_CPU_REQUEST          = var.loki_chunks_cache_cpu_request,
        LOKI_RESULTS_CACHE_ALLOCATED_MEMORY_MB = var.loki_results_cache_allocated_memory_mb,
        LOKI_RESULTS_CACHE_MEMORY_MI           = local.loki_results_cache_memory_mi,
        LOKI_RESULTS_CACHE_CPU_REQUEST         = var.loki_results_cache_cpu_request,
        LOKI_RETENTION_PERIOD                  = var.loki_retention_period,
        LOKI_RETENTION_SWEEP_INTERVAL          = var.loki_retention_sweep_interval,
      }
    )
    ],
    # Optional image override, for a patch release the chart does not ship yet.
    # Unset adds nothing, so existing callers see no change.
    var.loki_image_tag == null ? [] : [yamlencode({ loki = { image = { tag = var.loki_image_tag } } })],
    # Every Loki component except the canary DaemonSet.
    var.system_scheduling == null ? [] : [yamlencode({
      for c in ["read", "write", "backend", "gateway", "chunksCache", "resultsCache"] : c => var.system_scheduling
    })],
  )
}
# Prepare Loki datasource conmfigmap that will be picked up by Grafana:
resource "kubernetes_config_map_v1" "loki_datasource" {
  metadata {
    name      = "loki-grafana-datasource"
    namespace = kubernetes_namespace_v1.monitoring.metadata[0].name
    labels = {
      "grafana_datasource" = "1"
    }
  }
  data = {
    "datasource.yaml" = <<-EOT
      apiVersion: 1
      datasources:
      - name: Loki
        type: loki
        uid: loki
        url: http://loki-gateway.${kubernetes_namespace_v1.monitoring.metadata[0].name}.svc.cluster.local
        access: proxy
        jsonData:
          httpHeaderName1: 'X-Scope-OrgID'
        secureJsonData:
          httpHeaderValue1: '1'
        EOT
  }
}
# HTTPS listeners for Grafana and Alertmanager, when the caller sets
# listener_set (e.g. the tailnet identity gateway, which has no shared
# wildcard listener):
# - cert-manager sees the issuer annotation and issues one certificate per
#   host. Don't create the Certificate by hand.
# - No external-dns target annotation: ExternalDNS falls back to the parent
#   Gateway's.
# - No HTTP listener: the Gateway's own port 80 listener redirects.
# - allowedRoutes is omitted, so only routes in this namespace can attach.
resource "kubernetes_manifest" "listener_set" {
  count = var.listener_set != null ? 1 : 0

  manifest = {
    apiVersion = "gateway.networking.k8s.io/v1"
    kind       = "ListenerSet"
    metadata = {
      name      = local.listener_set_name
      namespace = kubernetes_namespace_v1.monitoring.metadata[0].name
      annotations = {
        "cert-manager.io/cluster-issuer" = var.listener_set.cluster_issuer
      }
    }
    spec = {
      parentRef = {
        group     = "gateway.networking.k8s.io"
        kind      = "Gateway"
        name      = var.listener_set.gateway_name
        namespace = var.listener_set.gateway_namespace
      }
      listeners = [for l in [
        { name = "grafana", hostname = var.grafana_host },
        { name = "alertmanager", hostname = var.alert_manager_host },
        ] : {
        name     = l.name
        hostname = l.hostname
        port     = 443
        protocol = "HTTPS"
        tls = {
          mode            = "Terminate"
          certificateRefs = [{ kind = "Secret", name = "${l.hostname}-auto-generated" }]
        }
      }]
    }
  }
}

# Create Grafana Helm release. We want to creater it after Loki so that we camn use Loki as a datasource:
resource "helm_release" "monitoring" {
  depends_on = [
    kubernetes_namespace_v1.monitoring,
    helm_release.loki,
    kubernetes_manifest.listener_set,
  ]
  name       = "monitoring-stack"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "kube-prometheus-stack"
  version    = var.kube_prometheus_version
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  # kps 83 upgrades roll Grafana + Prometheus + Alertmanager — the default 5
  # min is too tight, especially on smaller non-EKS clusters.
  timeout = 900
  values = concat([
    templatefile("${path.module}/assets/helm-values-monitoring.tpl",
      {
        TARGET_NAMESPACE                                        = kubernetes_namespace_v1.monitoring.metadata[0].name,
        GRAFANA_PVC_SIZE                                        = var.grafana_pvc_size,
        GRAFANA_RESOURCES                                       = yamlencode(var.grafana_resources),
        GRAFANA_PVC_STORAGE_CLASS                               = var.grafana_pvc_storage_class,
        LISTENER_SET_ENABLED                                    = var.listener_set != null,
        LISTENER_SET_NAME                                       = local.listener_set_name,
        GRAFANA_GATEWAY_NAME                                    = try(var.grafana_gateway_parent_ref.name, ""),
        GRAFANA_GATEWAY_NAMESPACE                               = try(var.grafana_gateway_parent_ref.namespace, ""),
        GRAFANA_GATEWAY_SECTION                                 = try(var.grafana_gateway_parent_ref.section_name, ""),
        GRAFANA_HOST                                            = var.grafana_host,
        GRAFANA_ADMIN_USER                                      = var.grafana_admin_user,
        GRAFANA_ADMIN_PASSWORD                                  = var.grafana_admin_password,
        GRAFANA_PLUGINS                                         = var.grafana_plugins,
        GRAFANA_OAUTH_ENABLED                                   = var.grafana_oauth_enabled,
        GRAFANA_OAUTH_NAME                                      = var.grafana_oauth_name,
        GRAFANA_OAUTH_CLIENT_ID                                 = var.grafana_oauth_client_id,
        GRAFANA_OAUTH_CLIENT_SECRET                             = var.grafana_oauth_client_secret,
        GRAFANA_OAUTH_SCOPES                                    = var.grafana_oauth_scopes,
        GRAFANA_OAUTH_AUTH_URL                                  = var.grafana_oauth_auth_url,
        GRAFANA_OAUTH_TOKEN_URL                                 = var.grafana_oauth_token_url,
        GRAFANA_OAUTH_API_URL                                   = var.grafana_oauth_api_url,
        GRAFANA_OAUTH_ROLE_ATTRIBUTE_PATH                       = var.grafana_oauth_role_attribute_path,
        GRAFANA_OAUTH_ROLE_ATTRIBUTE_STRICT                     = var.grafana_oauth_role_attribute_strict,
        GRAFANA_OAUTH_USE_REFRESH_TOKEN                         = var.grafana_oauth_use_refresh_token,
        GRAFANA_OAUTH_AUTO_LOGIN                                = var.grafana_oauth_auto_login,
        GRAFANA_OAUTH_SKIP_ORG_ROLE_SYNC                        = var.grafana_oauth_skip_org_role_sync,
        GRAFANA_AUTO_ASSIGN_ORG_ID                              = var.grafana_auto_assign_org_id,
        ALERT_MANAGER_GATEWAY_NAME                              = try(var.alert_manager_gateway_parent_ref.name, ""),
        ALERT_MANAGER_GATEWAY_NAMESPACE                         = try(var.alert_manager_gateway_parent_ref.namespace, ""),
        ALERT_MANAGER_GATEWAY_SECTION                           = try(var.alert_manager_gateway_parent_ref.section_name, ""),
        ALERT_MANAGER_HOST                                      = var.alert_manager_host,
        ALERT_MANAGER_SLACK_WEBHOOK_URL                         = var.alert_manager_slack_webhook_url,
        ALERT_MANAGER_SLACK_WEBHOOK_URL_WEB_ENDPOINT_MONITORING = local.web_endpoint_monitoring_webhook,
        GRAFANA_EXTRA_DASHBOARD_PROVIDERS                       = var.grafana_extra_dashboard_providers,
        PROMETHEUS_RETENTION                                    = var.prometheus_retention,
        PROMETHEUS_RETENTION_SIZE                               = "${floor(var.prometheus_storage_size_gb * 0.9)}GB",
        PROMETHEUS_RESOURCES                                    = yamlencode(var.prometheus_resources),
        PROMETHEUS_STORAGE_SIZE                                 = "${var.prometheus_storage_size_gb}Gi",
        PROMETHEUS_STORAGE_CLASS                                = var.prometheus_storage_class != "" ? var.prometheus_storage_class : var.grafana_pvc_storage_class,
      }
    )
    ],
    # Optional Grafana image override, for a security patch the bundled
    # Grafana chart does not ship yet. Unset adds nothing.
    var.grafana_image_tag == null ? [] : [yamlencode({ grafana = { image = { tag = var.grafana_image_tag } } })],
    # Operator (reads every Secret it renders), Prometheus, Alertmanager,
    # kube-state-metrics, Grafana and the hook Jobs. node-exporter stays a
    # DaemonSet on every node.
    var.system_scheduling == null ? [] : [yamlencode({
      prometheusOperator = merge(var.system_scheduling, {
        admissionWebhooks = {
          deployment = var.system_scheduling
          patch      = var.system_scheduling
        }
      })
      prometheus   = { prometheusSpec = var.system_scheduling }
      alertmanager = { alertmanagerSpec = var.system_scheduling }
      # Also exports the selected node labels (kube_node_labels), so an
      # alert can tell which pods run outside the dedicated pool.
      "kube-state-metrics" = merge(var.system_scheduling, {
        metricLabelsAllowlist = ["nodes=[${join(",", keys(var.system_scheduling.nodeSelector))}]"]
      })
      grafana = var.system_scheduling
      crds    = { upgradeJob = var.system_scheduling }
    })],
  )
}

# Grafana Alloy, log shipper. Replaces promtail (which the project archived
# in 2025). Two releases:
#
# - alloy-v1 (one-replica StatefulSet) ships cluster events. Events come from
#   the API server, so a second replica would ship every event twice.
# - alloy-logs (DaemonSet) ships pod logs by tailing the kubelet's files under
#   /var/log/pods on its own node. Previously alloy-v1 streamed
#   pod logs through the API and only for Pending/Running pods, which lost the
#   logs of pods that finished within a second or two (half of all runs of
#   some CronJobs). The files exist from the first byte a container writes
#   until the pod object is deleted, whatever the pod's phase, so short-lived
#   pods are covered as long as finished pods are kept for a few minutes (e.g.
#   ttlSecondsAfterFinished >= 300 on Jobs).
#
# See https://hodovi.cc/blog/kubernetes-events-monitoring-with-loki-alloy-and-grafana/
# for the relabel-rules background.
resource "helm_release" "grafana_alloy" {
  depends_on = [
    kubernetes_namespace_v1.monitoring,
    helm_release.loki,
    # Bring the DaemonSet up before alloy-v1 stops shipping pod logs, so the
    # switch overlaps (briefly duplicated lines) instead of leaving a gap.
    helm_release.grafana_alloy_logs,
  ]
  name       = "alloy-v1"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.12.1"
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  values = concat([
    <<-EOT
    controller:
      type: 'statefulset'
      replicas: 1

    # Least privilege instead of the chart's broad default role: this
    # release only reads events. The chart fails to render when either list is
    # empty, so the one rule is split by API group: the same events are served
    # by the core group and by events.k8s.io.
    rbac:
      rules:
        - apiGroups: [""]
          resources: ["events"]
          verbs: ["get", "list", "watch"]
      clusterRules:
        - apiGroups: ["events.k8s.io"]
          resources: ["events"]
          verbs: ["get", "list", "watch"]

    alloy:
      configMap:
        create: true
        content: |
          logging {
            level = "info"
            format = "logfmt"
          }

          loki.source.kubernetes_events "events" {
            log_format = "json"
            forward_to = [loki.write.local.receiver]
          }

          loki.write "local" {
            endpoint {
              url = "http://loki-write:3100/loki/api/v1/push"
            }
          }

    EOT
    ],
    # The event shipper; the alloy-logs DaemonSet stays on every node.
    var.system_scheduling == null ? [] : [yamlencode({ controller = var.system_scheduling })],
  )
}

resource "helm_release" "grafana_alloy_logs" {
  depends_on = [
    kubernetes_namespace_v1.monitoring,
    helm_release.loki,
  ]
  name       = "alloy-logs"
  repository = "https://grafana.github.io/helm-charts"
  chart      = "alloy"
  version    = "1.12.1"
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  values = [
    <<-EOT
    controller:
      type: 'daemonset'
      # Every node runs pods whose logs we want, tainted or not.
      tolerations:
        - operator: Exists
      # Except Fargate nodes: each runs one pod in its own micro-VM and takes
      # no DaemonSet pods, so a pod for one would stay Pending. The same rule
      # as the EKS add-ons (aws-node, kube-proxy). Harmless where no node has
      # the label.
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
              - matchExpressions:
                  - key: eks.amazonaws.com/compute-type
                    operator: NotIn
                    values: ["fargate"]
      # Nodes that were already full when the DaemonSet arrived (pod count or
      # memory) left alloy-logs Pending; without a priority it cannot preempt
      # anything. system-node-critical is the usual class for node agents:
      # the scheduler evicts a lower-priority pod, which Karpenter places
      # elsewhere.
      priorityClassName: system-node-critical
      volumes:
        extra:
          - name: positions
            hostPath:
              path: /var/lib/alloy-logs
              type: DirectoryOrCreate

    # Least privilege instead of the chart's broad default role: this
    # release only lists pods, to find their log files on the node. The chart
    # fails to render when either list is empty, so the verbs are split.
    rbac:
      rules:
        - apiGroups: [""]
          resources: ["pods"]
          verbs: ["get", "list"]
      clusterRules:
        - apiGroups: [""]
          resources: ["pods"]
          verbs: ["watch"]

    alloy:
      mounts:
        # /var/log/pods, where the kubelet writes container logs.
        varlog: true
        extra:
          - name: positions
            mountPath: /var/lib/alloy
      # Read positions live on the node, so a restarted Alloy pod carries on
      # where it stopped instead of re-shipping every file it can see.
      storagePath: /var/lib/alloy
      resources:
        requests:
          cpu: 50m
          memory: 128Mi
        limits:
          memory: 512Mi
      configMap:
        create: true
        content: |
          logging {
            level = "info"
            format = "logfmt"
          }

          // Only the pods on this Alloy pod's node. The chart sets HOSTNAME
          // to spec.nodeName.
          discovery.kubernetes "pods" {
            role = "pod"
            selectors {
              role  = "pod"
              field = "spec.nodeName=" + sys.env("HOSTNAME")
            }
          }

          // The labels match those of the former loki.source.kubernetes
          // streams, so existing queries keep working; only job changes.
          // No phase filter: finished pods must stay targets until their log
          // files are read.
          discovery.relabel "pods" {
            targets = discovery.kubernetes.pods.targets

            rule {
              source_labels = ["__meta_kubernetes_namespace"]
              target_label  = "namespace"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_name"]
              target_label  = "pod"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_container_name"]
              target_label  = "container"
            }

            rule {
              source_labels = ["__meta_kubernetes_namespace", "__meta_kubernetes_pod_name", "__meta_kubernetes_pod_container_name"]
              separator     = ";"
              regex         = "(.+);(.+);(.+)"
              replacement   = "$1/$2:$3"
              target_label  = "instance"
            }

            rule {
              target_label = "job"
              replacement  = "loki.source.file.pods"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_label_app"]
              target_label  = "app"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_label_app_kubernetes_io_name"]
              target_label  = "app_name"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_label_app_kubernetes_io_instance"]
              target_label  = "app_instance"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_controller_kind", "__meta_kubernetes_pod_controller_name"]
              separator     = ";"
              regex         = "ReplicaSet;(.+)-[a-z0-9]+"
              target_label  = "deployment"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_controller_kind", "__meta_kubernetes_pod_controller_name"]
              separator     = ";"
              regex         = "StatefulSet;(.+)"
              target_label  = "statefulset"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_controller_kind", "__meta_kubernetes_pod_controller_name"]
              separator     = ";"
              regex         = "DaemonSet;(.+)"
              target_label  = "daemonset"
            }

            rule {
              source_labels = ["__meta_kubernetes_pod_node_name"]
              target_label  = "node"
            }

            // /var/log/pods/<namespace>_<pod>_<uid>/<container>/<restart>.log
            rule {
              source_labels = ["__meta_kubernetes_pod_uid", "__meta_kubernetes_pod_container_name"]
              separator     = "/"
              replacement   = "/var/log/pods/*$1/*.log"
              target_label  = "__path__"
            }
          }

          local.file_match "pods" {
            path_targets = discovery.relabel.pods.output
          }

          loki.source.file "pods" {
            targets    = local.file_match.pods.targets
            forward_to = [loki.process.pods.receiver]
          }

          // Unwrap the CRI log format (timestamp, stream, partial-line flag)
          // and drop the per-file label loki.source.file adds, which would
          // split a container's log into one stream per restart.
          loki.process "pods" {
            stage.cri {}

            stage.label_drop {
              values = ["filename"]
            }

            forward_to = [loki.write.local.receiver]
          }
          %{~if local.is_eks~}

          // EKS only: connections blocked by a network policy. The VPC CNI
          // node agent writes them to a file on the node, not to its
          // container output, so the pod pipeline above never sees them.
          // The file also holds the agent's debug log; keep only the DENY
          // lines (the add-on's enablePolicyEventLogs = "deny-only" writes
          // no ACCEPT lines). Query: {job="network-policy-agent"}.
          local.file_match "network_policy_agent" {
            path_targets = [{
              "__path__" = "/var/log/aws-routed-eni/network-policy-agent.log",
              "job"      = "network-policy-agent",
              "node"     = sys.env("HOSTNAME"),
            }]
          }

          loki.source.file "network_policy_agent" {
            targets    = local.file_match.network_policy_agent.targets
            forward_to = [loki.process.network_policy_agent.receiver]
          }

          loki.process "network_policy_agent" {
            stage.match {
              selector = "{job=\"network-policy-agent\"} !~ \"DENY\""
              action   = "drop"
            }

            stage.label_drop {
              values = ["filename"]
            }

            forward_to = [loki.write.local.receiver]
          }
          %{~endif~}

          loki.write "local" {
            endpoint {
              url = "http://loki-write:3100/loki/api/v1/push"
            }
          }

    EOT
  ]
}


resource "helm_release" "blackbox_exporter" {
  count = var.blackbox_exporter ? 1 : 0

  depends_on = [
    kubernetes_namespace_v1.monitoring,
    helm_release.monitoring,
  ]
  name       = "blackbox-exporter"
  repository = "https://prometheus-community.github.io/helm-charts"
  chart      = "prometheus-blackbox-exporter"
  version    = var.blackbox_exporter_version
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name

  values = var.system_scheduling == null ? [] : [yamlencode(var.system_scheduling)]
}
