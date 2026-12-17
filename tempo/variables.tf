variable "cluster_name" {
  description = "Name of the EKS cluster. Used for the Pod Identity association that gives Tempo its bucket access; the cluster needs the eks-pod-identity-agent add-on."
  type        = string
}

variable "namespace" {
  description = "Namespace the module creates for Tempo and alloy-tracing. Nothing else should run in it: its default NetworkPolicy blocks all traffic that is not listed."
  type        = string
  default     = "tracing"
}

variable "bucket_name" {
  description = "Name of the S3 bucket the module creates for traces."
  type        = string
}

variable "retention_days" {
  description = "How many days Tempo keeps traces, for all tenants. An S3 lifecycle rule deletes whatever is left 7 days later."
  type        = number
  default     = 14

  validation {
    condition     = var.retention_days >= 1 && floor(var.retention_days) == var.retention_days
    error_message = "Use a whole number of days, at least 1."
  }
}

variable "tenants" {
  description = <<-EOT
    Groups of apps whose traces are stored and read separately, keyed by tenant
    ID. Use one tenant per group of readers, not one per app. An app joins a
    tenant through the label tracing.contiamo.com/tenant=<tenant ID> on its
    namespace.

    - span_attributes: span attributes to keep on top of the module's base list
      (local.base_span_attributes). Everything else is removed before storage.
      List only attributes that never hold personal data or secrets.
    - grafana_org_id: ID of the Grafana organisation that gets the tenant's data
      source. 1 is Grafana's default organisation. Create any other
      organisation first: Grafana does not start with a data source for an
      organisation that does not exist.
  EOT
  type = map(object({
    span_attributes = optional(list(string), [])
    grafana_org_id  = optional(number, 1)
  }))

  validation {
    condition     = length(var.tenants) > 0 && alltrue([for id in keys(var.tenants) : can(regex("^[a-z][a-z0-9]{0,30}$", id))])
    error_message = "Set at least one tenant. Tenant IDs are lower-case letters and digits, starting with a letter."
  }

  validation {
    condition     = alltrue(flatten([for t in values(var.tenants) : [for a in t.span_attributes : can(regex("^[A-Za-z0-9_.-]+$", a))]]))
    error_message = "Span attribute names may hold letters, digits, dots, underscores and hyphens only. Wildcards are not supported."
  }
}

variable "monitoring_namespace" {
  description = "Namespace of Grafana and Prometheus (the monitoring module). Only their pods may query Tempo, and the Grafana data sources are created there."
  type        = string
  default     = "monitoring"
}

variable "service_monitor_labels" {
  description = "Labels on the ServiceMonitors. Prometheus picks up only those that match its selector; the default fits the monitoring module."
  type        = map(string)
  default     = { release = "monitoring-stack" }
}

variable "tempo_resources" {
  description = "Resource requests and limits of the Tempo container. The default is a starting point for a handful of small apps; adjust it to measured use."
  type = object({
    requests = map(string)
    limits   = optional(map(string), {})
  })
  default = {
    requests = { cpu = "100m", memory = "1Gi" }
    limits   = { memory = "2Gi" }
  }
}

variable "alloy_resources" {
  description = "Resource requests and limits of each of the two alloy-tracing pods. Keep a memory limit: the collector starts refusing spans at 80% of it."
  type = object({
    requests = map(string)
    limits   = map(string)
  })
  default = {
    requests = { cpu = "50m", memory = "128Mi" }
    limits   = { memory = "512Mi" }
  }

  validation {
    condition     = contains(keys(var.alloy_resources.limits), "memory")
    error_message = "Set limits.memory."
  }
}

variable "tags" {
  description = "Tags for the AWS resources."
  type        = map(string)
  default     = { ManagedBy = "Terraform" }
}
