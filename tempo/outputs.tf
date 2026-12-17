output "otlp_endpoint" {
  description = "OTLP/HTTP base URL for apps (OTEL_EXPORTER_OTLP_ENDPOINT). Traces only, over HTTP; there is no gRPC port."
  value       = "http://${local.alloy_name}.${var.namespace}.svc.cluster.local:${local.otlp_port}"
}

output "tenant_label" {
  description = "Namespace label that assigns an app's namespace to a tenant; the value is the tenant ID."
  value       = local.tenant_label
}

output "bucket_arn" {
  description = "ARN of the trace bucket, for example to record S3 data events for it."
  value       = aws_s3_bucket.traces.arn
}

output "alloy_config" {
  description = "Rendered alloy-tracing configuration."
  value       = local.alloy_config
}

output "tempo_config" {
  description = "Rendered Tempo configuration."
  value       = local.tempo_config
}
