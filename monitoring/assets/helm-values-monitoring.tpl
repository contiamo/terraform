coreDns:
  enabled: true
kubeDns:
  enabled: false

# Kubelet scrapes: the chart's default rule for each endpoint (keep
# metrics_path), plus: not the kubelets of Fargate nodes. Fargate lets
# nothing reach them on 10250, so every scrape timed out (TargetDown).
kubelet:
  serviceMonitor:
    relabelings:
      - action: replace
        sourceLabels: [__metrics_path__]
        targetLabel: metrics_path
      - action: drop
        sourceLabels: [__meta_kubernetes_endpoint_address_target_name]
        regex: fargate-.*
    cAdvisorRelabelings:
      - action: replace
        sourceLabels: [__metrics_path__]
        targetLabel: metrics_path
      - action: drop
        sourceLabels: [__meta_kubernetes_endpoint_address_target_name]
        regex: fargate-.*
    probesRelabelings:
      - action: replace
        sourceLabels: [__metrics_path__]
        targetLabel: metrics_path
      - action: drop
        sourceLabels: [__meta_kubernetes_endpoint_address_target_name]
        regex: fargate-.*
    resourceRelabelings:
      - action: replace
        sourceLabels: [__metrics_path__]
        targetLabel: metrics_path
      - action: drop
        sourceLabels: [__meta_kubernetes_endpoint_address_target_name]
        regex: fargate-.*

# Required by kube-prometheus-stack 83.x to upgrade CRDs in place rather
# than requiring out-of-band kubectl runs.
crds:
  upgradeJob:
    enabled: true

# No metrics about Secrets, so kube-state-metrics needs no right to list them.
kube-state-metrics:
  collectorsExclude:
    - secrets

grafana:
  # Role instead of ClusterRole: the sidecars read Secrets and ConfigMaps in
  # Grafana's own namespace only. Dashboards and data sources in any other
  # namespace are not picked up.
  rbac:
    namespaced: true
  sidecar:
    dashboards:
      searchNamespace: ${TARGET_NAMESPACE}
    datasources:
      searchNamespace: ${TARGET_NAMESPACE}
  assertNoLeakedSecrets: false
  adminUser: ${GRAFANA_ADMIN_USER}
  adminPassword: ${GRAFANA_ADMIN_PASSWORD}
  grafana.ini:
%{ if GRAFANA_AUTO_ASSIGN_ORG_ID > 0 ~}
    users:
      auto_assign_org_id: ${GRAFANA_AUTO_ASSIGN_ORG_ID}
%{ endif ~}
    server:
      root_url: https://${GRAFANA_HOST}
%{ if GRAFANA_OAUTH_ENABLED ~}
    auth.generic_oauth:
      enabled: true
      name: ${GRAFANA_OAUTH_NAME}
      client_id: ${GRAFANA_OAUTH_CLIENT_ID}
      client_secret: ${GRAFANA_OAUTH_CLIENT_SECRET}
      scopes: ${GRAFANA_OAUTH_SCOPES}
      auth_url: ${GRAFANA_OAUTH_AUTH_URL}
      token_url: ${GRAFANA_OAUTH_TOKEN_URL}
      api_url: ${GRAFANA_OAUTH_API_URL}
%{ if GRAFANA_OAUTH_ROLE_ATTRIBUTE_PATH != "" ~}
      role_attribute_path: ${GRAFANA_OAUTH_ROLE_ATTRIBUTE_PATH}
%{ endif ~}
      role_attribute_strict: ${GRAFANA_OAUTH_ROLE_ATTRIBUTE_STRICT}
      use_refresh_token: ${GRAFANA_OAUTH_USE_REFRESH_TOKEN}
      auto_login: ${GRAFANA_OAUTH_AUTO_LOGIN}
      skip_org_role_sync: ${GRAFANA_OAUTH_SKIP_ORG_ROLE_SYNC}
%{ endif ~}
%{ if length(GRAFANA_PLUGINS) > 0 ~}
  plugins:
%{ for plugin in GRAFANA_PLUGINS ~}
    - ${plugin}
%{ endfor ~}
%{ endif ~}
%{ if length(GRAFANA_EXTRA_DASHBOARD_PROVIDERS) > 0 ~}
  dashboardProviders:
    dashboardproviders.yaml:
      apiVersion: 1
      providers:
%{ for provider in GRAFANA_EXTRA_DASHBOARD_PROVIDERS ~}
        - name: '${provider.name}'
          orgId: ${provider.org_id}
          type: file
          disableDeletion: false
          editable: true
          options:
            path: /var/lib/grafana/dashboards/${provider.name}
%{ endfor ~}
  extraVolumeMounts:
%{ for provider in GRAFANA_EXTRA_DASHBOARD_PROVIDERS ~}
    - name: dashboards-${provider.name}
      mountPath: /var/lib/grafana/dashboards/${provider.name}
%{ endfor ~}
  extraVolumes:
%{ for provider in GRAFANA_EXTRA_DASHBOARD_PROVIDERS ~}
    - name: dashboards-${provider.name}
      configMap:
        name: ${provider.configmap_name}
%{ endfor ~}
%{ endif ~}
  persistence:
    type: pvc
    enabled: true
    storageClassName: ${GRAFANA_PVC_STORAGE_CLASS}
    accessModes:
      - ReadWriteOnce
    size: ${GRAFANA_PVC_SIZE}
  # RWO PVC + RollingUpdate causes Multi-Attach errors on upgrade. Force the
  # old pod to terminate (releasing the volume) before the new one starts.
  deploymentStrategy:
    type: Recreate
  ingress:
    enabled: false
  route:
    main:
      enabled: true
      hostnames:
        - ${GRAFANA_HOST}
      parentRefs:
%{ if LISTENER_SET_ENABLED ~}
        # kind is required: without it a parentRef means a Gateway.
        - group: gateway.networking.k8s.io
          kind: ListenerSet
          name: ${LISTENER_SET_NAME}
          sectionName: grafana
%{ else ~}
        - name: ${GRAFANA_GATEWAY_NAME}
          namespace: ${GRAFANA_GATEWAY_NAMESPACE}
          sectionName: ${GRAFANA_GATEWAY_SECTION}
%{ endif ~}
  resources:
    ${indent(4, GRAFANA_RESOURCES)}
  readinessProbe:
    httpGet:
      path: /api/health
      port: 3000
    initialDelaySeconds: 30
    timeoutSeconds: 45
    failureThreshold: 10
    periodSeconds: 60

  livenessProbe:
    httpGet:
      path: /api/health
      port: 3000
    initialDelaySeconds: 60
    timeoutSeconds: 45
    failureThreshold: 10
    periodSeconds: 60
# Disabled alerts:
defaultRules:
  disabled:
    KubeControllerManagerDown: true
    KubeSchedulerDown: true
    KubeMemoryOvercommit: true
    KubeCPUOvercommit: true
    AlertmanagerFailedToSendAlerts: true
    CPUThrottlingHigh: true
    KubeletTooManyPods: true
    KubeProxyDown: true

prometheus:
  prometheusSpec:
    # Without a volume the chart keeps the TSDB in an emptyDir, so every
    # restart (each node replacement or consolidation) wiped the history.
    retention: ${PROMETHEUS_RETENTION}
    retentionSize: ${PROMETHEUS_RETENTION_SIZE}
    resources:
      ${indent(6, PROMETHEUS_RESOURCES)}
    storageSpec:
      volumeClaimTemplate:
        spec:
%{ if PROMETHEUS_STORAGE_CLASS != "" ~}
          storageClassName: ${PROMETHEUS_STORAGE_CLASS}
%{ endif ~}
          accessModes:
            - ReadWriteOnce
          resources:
            requests:
              storage: ${PROMETHEUS_STORAGE_SIZE}

alertmanager:
  ingress:
    enabled: false
  alertmanagerSpec:
    # Public URL Alertmanager advertises in notifications. Without it the
    # Slack title link and the Silence button (.ExternalURL) point at the
    # in-cluster Service URL. Follows var.alert_manager_host, like Grafana's
    # server.root_url follows var.grafana_host.
    externalUrl: https://${ALERT_MANAGER_HOST}
  route:
    main:
      enabled: true
      hostnames:
        - ${ALERT_MANAGER_HOST}
      parentRefs:
%{ if LISTENER_SET_ENABLED ~}
        # kind is required: without it a parentRef means a Gateway.
        - group: gateway.networking.k8s.io
          kind: ListenerSet
          name: ${LISTENER_SET_NAME}
          sectionName: alertmanager
%{ else ~}
        - name: ${ALERT_MANAGER_GATEWAY_NAME}
          namespace: ${ALERT_MANAGER_GATEWAY_NAMESPACE}
          sectionName: ${ALERT_MANAGER_GATEWAY_SECTION}
%{ endif ~}
  templateFiles:
  ## An example template:
    alert_silence_template.tmpl: |-
        {{/* Alertmanager Silence link */}}
        {{ define "__alert_silence_link" -}}
            {{ .ExternalURL }}/#/silences/new?filter=%7B
            {{- range .CommonLabels.SortedPairs -}}
                {{- if ne .Name "alertname" -}}
                    {{- .Name }}%3D"{{- .Value -}}"%2C%20
                {{- end -}}
            {{- end -}}
            alertname%3D"{{- .CommonLabels.alertname -}}"%7D
        {{- end }}
  config:
    global:
      resolve_timeout: 5m
      slack_api_url: ${ALERT_MANAGER_SLACK_WEBHOOK_URL}
    inhibit_rules:
      - source_matchers:
          - severity = critical
        target_matchers:
          - severity =~ warning|info
        equal:
          - namespace
          - alertname
      - source_matchers:
          - severity = warning
        target_matchers:
          - severity = info
        equal:
          - namespace
          - alertname

    receivers:
    # - name: 'cole'
    #   webhook_configs:
    #   - url: 'https://cole.prod.contiamo.io/ping/contiamo-eks-cluster'
    #     send_resolved: false
    - name: "null"
    - name: slack-web-endpoint-receiver
      slack_configs:
      - api_url: ${ALERT_MANAGER_SLACK_WEBHOOK_URL_WEB_ENDPOINT_MONITORING}
        channel: '#alerts'
        send_resolved: true
        actions:
          - type: button
            text: 'Silence :no_bell:'
            url: '{{ template "__alert_silence_link" . }}'
        text: |-
          {{ range .Alerts -}}
          <!subteam^S01CGLMNT5G>
          *Description:* {{ .Annotations.message }}
          *Endpoint Info:*
          {{- range $key, $value := .Labels }}
            {{- if match "^metadata_" $key }}
              *{{ $key | reReplaceAll "^metadata_" "" }}:* {{ $value }}
            {{- end }}
          {{- end }}
          *Alert Details:*
              *alertname:* `{{ .Labels.alertname }}`
              *endpoint:* `{{ .Labels.target }}`
          {{ end }}
        title: '[{{ .Status | toUpper }} {{ if eq .Status "firing" }}:{{ .Alerts.Firing | len }} {{ end }}] {{ .CommonLabels.alertname }}'
    - name: slack-receiver
      slack_configs:
      - channel: '#alerts'
        send_resolved: true
        text: >-
          {{ range .Alerts -}}
          *Notifying:* <!subteam^S01CGLMNT5G>
          *Description:* {{ .Annotations.message }}
          {{ if .Annotations.runbook_url }} *Runbook Link*: <{{ .Annotations.runbook_url }}|:notebook_with_decorative_cover:>{{ end }}
          {{ if .Annotations.grafana_url }} *Logs in Grafana*: <{{ .Annotations.grafana_url }}/{{ .Annotations.grafana_log_path }}|:chart_with_upwards_trend:>{{ end }}
          *Details:*
            {{ range .Labels.SortedPairs }} • *{{ .Name }}:* `{{ .Value }}`
            {{ end }}
          {{ end }}
        title: '[{{ .Status | toUpper }} {{ if eq .Status "firing" }}:{{ .Alerts.Firing | len }} {{ end }}] {{ .CommonLabels.alertname }}'
    route:
      group_by:
      - alertname
      - cluster
      - service
      group_interval: 5m
      group_wait: 30s
      receiver: slack-receiver
      repeat_interval: 1h
      routes:
      - match:
          job: blackbox-exporter
        receiver: slack-web-endpoint-receiver
      - match:
          alertname: Watchdog
        receiver: "null"
      - match:
          alertname: InfoInhibitor
        receiver: "null"
      - match:
          severity: info
        receiver: "null"
      - match:
          alertname: HeartBeat
        receiver: "null"
    templates:
    - '/etc/alertmanager/config/*.tmpl'

# Corrected to a map for kube-prometheus-stack 83.x
additionalPrometheusRulesMap:
  blackbox-exporter:
    groups:
      - name: blackbox-exporter
        rules:
        - alert: HttpProbeFailed
          annotations:
            description: |-
              Probe failed
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} probe failed.'
            summary: Probe failed (instance {{ $labels.instance }})
          expr: probe_success == 0
          for: 5m
          labels:
            severity: error
            job: blackbox-exporter
        - alert: SlowPing
          annotations:
            description: |-
              Blackbox ping took more than 2s
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} Ping took more than 2s.'
            summary: Slow ping (instance {{ $labels.instance }})
          expr: avg_over_time(probe_icmp_duration_seconds[1m]) > 2
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SlowProbe
          annotations:
            description: |-
              Blackbox probe took more than 2s to complete
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} probe took more than 2s.'
            summary: Slow probe (instance {{ $labels.instance }})
          expr: avg_over_time(probe_duration_seconds[1m]) > 2
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: HttpStatusCode
          annotations:
            description: |-
              HTTP status code is not 200-399
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} HTTP status code is not 200-399.'
            summary: HTTP Status Code (instance {{ $labels.instance }})
          expr: probe_http_status_code <= 199 OR probe_http_status_code >= 400
          for: 5m
          labels:
            severity: error
            job: blackbox-exporter
        - alert: SslCertExpiresIn15to10Days
          annotations:
            description: |-
              SSL certificate expires in 15 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 15 to 10 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 10 < probe_ssl_earliest_cert_expiry - time() < 86400 * 15
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SslCertExpiresIn10to5Days
          annotations:
            description: |-
              SSL certificate expires in 10 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 10 to 6 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 5 < probe_ssl_earliest_cert_expiry - time() < 86400 * 10
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SslCertExpiresIn5Days
          annotations:
            description: |-
              SSL certificate expires in 5 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 5 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 5 < probe_ssl_earliest_cert_expiry - time() < 86400 * 6
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SslCertExpiresIn4Days
          annotations:
            description: |-
              SSL certificate expires in 4 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 4 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 4 < probe_ssl_earliest_cert_expiry - time() < 86400 * 5
          for: 5m
          labels:
            severity: warning
        - alert: SslCertExpiresIn3Days
          annotations:
            description: |-
              SSL certificate expires in 3 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 3 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 3 < probe_ssl_earliest_cert_expiry - time() < 86400 * 4
          for: 5m
          labels:
            job: blackbox-exporter
            severity: warning
        - alert: SslCertExpiresIn1Days
          annotations:
            description: |-
              SSL certificate expires in 2 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 2 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 2 < probe_ssl_earliest_cert_expiry - time() < 86400 * 3
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SslCertExpiresIn1Days
          annotations:
            description: |-
              SSL certificate expires in 1 day
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} ssl cert expires in 2 days.'
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
          expr: 86400 * 1 < probe_ssl_earliest_cert_expiry - time() < 86400 * 2
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
        - alert: SslCertificateHasExpired
          annotations:
            description: |-
              SSL certificate has expired already
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            summary: SSL certificate has expired (instance {{ $labels.instance }})
          expr: probe_ssl_earliest_cert_expiry - time()  <= 0
          for: 5m
          labels:
            severity: error
            job: blackbox-exporter
        - alert: SslCertExpiresIn15Days
          annotations:
            description: |-
              SSL certificate expires in 15 days
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            summary: SSL certificate will expire soon (instance {{ $labels.instance }})
            message: '{{ $labels.target }} ssl cert expires in 15 days.'
          expr: probe_ssl_earliest_cert_expiry - time() < 86400 * 15
          for: 5m
          labels:
            severity: critical
            job: blackbox-exporter
        - alert: SslCertificateHasExpired
          annotations:
            description: |-
              SSL certificate has expired already
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} SSL certificate expired.'
            summary: SSL certificate has expired (instance {{ $labels.instance }})
          expr: probe_ssl_earliest_cert_expiry - time()  <= 0
          for: 5m
          labels:
            severity: error
            job: blackbox-exporter
        - alert: HttpSlowRequests
          annotations:
            description: |-
              HTTP request took more than 2s
                VALUE = {{ $value }}
                LABELS: {{ $labels }}
            message: '{{ $labels.target }} HTTP request took more than 2s.'
            summary: HTTP slow requests (instance {{ $labels.instance }})
          expr: avg_over_time(probe_http_duration_seconds[1m]) > 2
          for: 5m
          labels:
            severity: warning
            job: blackbox-exporter
  contiamo-rules:
    groups:
      - name: contiamo-rules
        rules:
        - alert: HeartBeat
          annotations:
            message: "Heartbeat alert from Prometheus. *Runbook Link*: <https://github.com/contiamo/cole#how-does-it-work|:notebook_with_decorative_cover:>"
          expr: vector(1)
          labels:
            severity: none
        - alert: KubePodCrashLooping
          annotations:
            grafana_log_path: explore?orgId=1&left=%5B"now-1h","now","Loki",%7B"expr":"%7Bpod%3D%5C"{{
              $labels.pod }}%5C",namespace%3D%5C"{{ $labels.namespace }}%5C"%7D"%7D,%7B"mode":"Logs"%7D,%7B"ui":%5Btrue,true,true,"none"%5D%7D%5D
            #grafana_url: https://grafana.dev.contiamo.io/
            grafana_url: https://${GRAFANA_HOST}
            message: Pod {{ $labels.namespace }}/{{ $labels.pod }} ({{ $labels.container
              }}) is restarting {{ printf "%.2f" $value }} times / 5 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubepodcrashloopingA
          expr: increase(kube_pod_container_status_restarts_total{job="kube-state-metrics",namespace=~".*"}[5m]) > 0
          for: 5m
          labels:
            severity: critical
        - alert: KubePodNotReady
          annotations:
            message: Pod {{ $labels.namespace }}/{{ $labels.pod }} has been in a non-ready
              state for longer than 15 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubepodnotready
          expr: sum by (namespace, pod) (max by(namespace, pod) (kube_pod_status_phase{job="kube-state-metrics",
            namespace=~".*", phase=~"Pending|Unknown"}) * on(namespace, pod) group_left(owner_kind)
            max by(namespace, pod, owner_kind) (kube_pod_owner{owner_kind!="Job"})) >
            0
          for: 15m
          labels:
            severity: critical
        - alert: KubeDeploymentGenerationMismatch
          annotations:
            message: Deployment generation for {{ $labels.namespace }}/{{ $labels.deployment
              }} does not match, this indicates that the Deployment has failed but has
              not been rolled back.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubedeploymentgenerationmismatch
          expr: |-
            kube_deployment_status_observed_generation{job="kube-state-metrics", namespace=~".*"}
              !=
            kube_deployment_metadata_generation{job="kube-state-metrics", namespace=~".*"}
          for: 15m
          labels:
            severity: critical
        - alert: KubeDeploymentReplicasMismatch
          annotations:
            message: Deployment {{ $labels.namespace }}/{{ $labels.deployment }} has not
              matched the expected number of replicas for longer than 15 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubedeploymentreplicasmismatch
          expr: |-
            (
              kube_deployment_spec_replicas{job="kube-state-metrics", namespace=~".*"}
                !=
              kube_deployment_status_replicas_available{job="kube-state-metrics", namespace=~".*"}
            ) and (
              changes(kube_deployment_status_replicas_updated{job="kube-state-metrics", namespace=~".*"}[5m])
                ==
              0
            )
          for: 15m
          labels:
            severity: critical
        - alert: KubeStatefulSetReplicasMismatch
          annotations:
            message: StatefulSet {{ $labels.namespace }}/{{ $labels.statefulset }} has
              not matched the expected number of replicas for longer than 15 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubestatefulsetreplicasmismatch
          expr: |-
            (
              kube_statefulset_status_replicas_ready{job="kube-state-metrics", namespace=~".*"}
                !=
              kube_statefulset_status_replicas{job="kube-state-metrics", namespace=~".*"}
            ) and (
              changes(kube_statefulset_status_replicas_updated{job="kube-state-metrics", namespace=~".*"}[5m])
                ==
              0
            )
          for: 15m
          labels:
            severity: critical
        - alert: KubeStatefulSetGenerationMismatch
          annotations:
            message: StatefulSet generation for {{ $labels.namespace }}/{{ $labels.statefulset
              }} does not match, this indicates that the StatefulSet has failed but has
              not been rolled back.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubestatefulsetgenerationmismatch
          expr: |-
            kube_statefulset_status_observed_generation{job="kube-state-metrics", namespace=~".*"}
              !=
            kube_statefulset_metadata_generation{job="kube-state-metrics", namespace=~".*"}
          for: 15m
          labels:
            severity: critical
        - alert: KubeStatefulSetUpdateNotRolledOut
          annotations:
            message: StatefulSet {{ $labels.namespace }}/{{ $labels.statefulset }} update
              has not been rolled out.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubestatefulsetupdatenotrolledout
          expr: |-
            max without (revision) (
              kube_statefulset_status_current_revision{job="kube-state-metrics", namespace=~".*"}
                unless
              kube_statefulset_status_update_revision{job="kube-state-metrics", namespace=~".*"}
            )
              *
            (
              kube_statefulset_replicas{job="kube-state-metrics", namespace=~".*"}
                !=
              kube_statefulset_status_replicas_updated{job="kube-state-metrics", namespace=~".*"}
            )
          for: 15m
          labels:
            severity: critical
        - alert: KubeDaemonSetRolloutStuck
          annotations:
            message: Only {{ $value | humanizePercentage }} of the desired Pods of DaemonSet
              {{ $labels.namespace }}/{{ $labels.daemonset }} are scheduled and ready.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubedaemonsetrolloutstuck
          expr: |-
            kube_daemonset_status_number_ready{job="kube-state-metrics", namespace=~".*"}
              /
            kube_daemonset_status_desired_number_scheduled{job="kube-state-metrics", namespace=~".*"} < 1.00
          for: 15m
          labels:
            severity: critical
        - alert: KubeContainerWaiting
          annotations:
            message: Pod {{ $labels.namespace }}/{{ $labels.pod }} container {{ $labels.container}}
              has been in waiting state for longer than 1 hour.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubecontainerwaiting
          expr: sum by (namespace, pod, container) (kube_pod_container_status_waiting_reason{job="kube-state-metrics",
            namespace=~".*"}) > 0
          for: 1h
          labels:
            severity: warning
        - alert: KubeDaemonSetNotScheduled
          annotations:
            message: '{{ $value }} Pods of DaemonSet {{ $labels.namespace }}/{{ $labels.daemonset
              }} are not scheduled.'
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubedaemonsetnotscheduled
          expr: |-
            kube_daemonset_status_desired_number_scheduled{job="kube-state-metrics", namespace=~".*"}
              -
            kube_daemonset_status_current_number_scheduled{job="kube-state-metrics", namespace=~".*"} > 0
          for: 10m
          labels:
            severity: warning
        - alert: KubeDaemonSetMisScheduled
          annotations:
            message: '{{ $value }} Pods of DaemonSet {{ $labels.namespace }}/{{ $labels.daemonset
              }} are running where they are not supposed to run.'
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubedaemonsetmisscheduled
          expr: kube_daemonset_status_number_misscheduled{job="kube-state-metrics", namespace=~".*"}
            > 0
          for: 15m
          labels:
            severity: warning
        - alert: KubeCronJobRunning
          annotations:
            message: CronJob {{ $labels.namespace }}/{{ $labels.cronjob }} is taking more
              than 1h to complete.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubecronjobrunning
          expr: time() - kube_cronjob_next_schedule_time{job="kube-state-metrics", namespace=~".*"}
            > 3600
          for: 1h
          labels:
            severity: warning
        - alert: KubeJobCompletion
          annotations:
            message: Job {{ $labels.namespace }}/{{ $labels.job_name }} is taking more
              than one hour to complete.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubejobcompletion
          expr: kube_job_spec_completions{job="kube-state-metrics", namespace=~".*"} -
            kube_job_status_succeeded{job="kube-state-metrics", namespace=~".*"}  > 0
          for: 1h
          labels:
            severity: warning
        - alert: KubeJobFailed
          annotations:
            message: Job {{ $labels.namespace }}/{{ $labels.job_name }} failed to complete.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubejobfailed
          expr: kube_job_failed{job="kube-state-metrics", namespace=~".*"}  > 0
          for: 15m
          labels:
            severity: warning
        - alert: KubeHpaReplicasMismatch
          annotations:
            message: HPA {{ $labels.namespace }}/{{ $labels.hpa }} has not matched the
              desired number of replicas for longer than 15 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubehpareplicasmismatch
          expr: |-
            (kube_hpa_status_desired_replicas{job="kube-state-metrics", namespace=~".*"}
              !=
            kube_hpa_status_current_replicas{job="kube-state-metrics", namespace=~".*"})
              and
            changes(kube_hpa_status_current_replicas[15m]) == 0
          for: 15m
          labels:
            severity: warning
        - alert: KubeHpaMaxedOut
          annotations:
            message: HPA {{ $labels.namespace }}/{{ $labels.hpa }} has been running at
              max replicas for longer than 15 minutes.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubehpamaxedout
          expr: |-
            kube_hpa_status_current_replicas{job="kube-state-metrics", namespace=~".*"}
              ==
            kube_hpa_spec_max_replicas{job="kube-state-metrics", namespace=~".*"}
          for: 15m
          labels:
            severity: warning
        - alert: KubeCPUQuotaOvercommit
          annotations:
            message: Cluster has overcommitted CPU resource requests for Namespaces.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubecpuquotaovercommit
          expr: |-
            sum(kube_resourcequota{job="kube-state-metrics", type="hard", resource="cpu"})
              /
            sum(kube_node_status_allocatable_cpu_cores)
              > 1.5
          for: 5m
          labels:
            severity: warning
        - alert: KubeMemoryQuotaOvercommit
          annotations:
            message: Cluster has overcommitted memory resource requests for Namespaces.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubememoryquotaovercommit
          expr: |-
            sum(kube_resourcequota{job="kube-state-metrics", type="hard", resource="memory"})
              /
            sum(kube_node_status_allocatable_memory_bytes{job="node-exporter"})
              > 1.5
          for: 5m
          labels:
            severity: warning
        - alert: KubeQuotaExceeded
          annotations:
            message: Namespace {{ $labels.namespace }} is using {{ $value | humanizePercentage
              }} of its {{ $labels.resource }} quota.
            runbook_url: https://github.com/kubernetes-monitoring/kubernetes-mixin/tree/master/runbook.md#alert-name-kubequotaexceeded
          expr: |-
            kube_resourcequota{job="kube-state-metrics", type="used"}
              / ignoring(instance, job, type)
            (kube_resourcequota{job="kube-state-metrics", type="hard"} > 0)
              > 0.90
          for: 15m
          labels:
            severity: warning
        - alert: NginxError
          annotations:
            message: Ingress {{ $labels.ingress }} non 4**/5** response rate is {{ $value }} over last 1m.
            runbook_url: https://github.com/contiamo/ops-docs/tree/master/runbook
          expr: |-
              sum(rate(nginx_ingress_controller_request_duration_seconds_count{status =~"[4-5].*",}[1m])) > 10.00
          for: 5m
          labels:
            severity: warning
        - alert: NginxErrors
          annotations:
            message: 'Ingress 4-- or 5-- responses over last minute: {{ $value }}.'
            runbook_url: https://github.com/contiamo/ops-docs/tree/master/runbook/NginxIngressMetrics.md#nginxlatency
          expr: sum(rate(nginx_ingress_controller_request_duration_seconds_count{status=~"[4-5].*",}[1m])) by(path, status, ingress, namespace) > 10.00
          for: 1m
          labels:
            severity: warning
        - alert: NginxLatency
          annotations:
            message: Ingress {{ $labels.host }} 99th req. latency percentile {{ $value }}.
            runbook_url: https://github.com/contiamo/ops-docs/tree/master/runbook/NginxIngressMetrics.md#nginxerrors
          expr: histogram_quantile(0.99, sum(rate(nginx_ingress_controller_request_duration_seconds_bucket{ingress!=""}[5m])) by (le, ingress, host, exported_namespace)) > 10
          for: 10m
          labels:
            severity: warning
