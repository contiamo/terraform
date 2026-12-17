# tempo

Distributed tracing for an EKS cluster: [Grafana Tempo](https://grafana.com/docs/tempo/latest/) with its traces in S3, and a trace collector (`alloy-tracing`, two replicas) in front of it.

```
app --OTLP/HTTP--> alloy-tracing --> Tempo --> S3
                                       ^
                                    Grafana
```

Tempo has no login of its own, so access is closed at network level:

- Apps reach `alloy-tracing` only, and only from namespaces with a tenant label.
- Tempo takes traces from `alloy-tracing`, and queries from Grafana. Prometheus reaches the same port for metrics.
- Tempo has no HTTPRoute. Its only ways out are S3, DNS and the Pod Identity agent.

## Requirements

- NetworkPolicy enforcement: `enableNetworkPolicy` on the `vpc-cni` add-on. Without it, everything in the cluster can read the traces.
- The `eks-pod-identity-agent` add-on.
- The `monitoring` module (Grafana, Prometheus and the ServiceMonitor CRD).

## Usage

```hcl
module "tempo" {
  source = "github.com/contiamo/terraform?ref=tempo/v1.0.0"

  cluster_name = module.eks.cluster_name
  bucket_name  = "my-tempo-traces"

  tenants = {
    shop = {
      span_attributes = ["shop.order.id", "db.query.text"]
      grafana_org_id  = 2
    }
    internal = {}
  }
}
```

## Adding an app

1. Label its namespace `tracing.contiamo.com/tenant=<tenant ID>`.
2. Set `OTEL_EXPORTER_OTLP_ENDPOINT` to the `otlp_endpoint` output, with protocol `http/protobuf`. Turn off log and metric export: the collector accepts traces only.

## Tenants

A tenant is a group of apps whose traces the same people may read. Each has its own Grafana data source. The collector works out the tenant from the sending pod's namespace, so an app cannot write to another tenant.

The open-source Grafana has no permissions per data source: everyone in an organisation can query all of its data sources. To restrict a tenant, give it its own organisation with `grafana_org_id`. Create the organisation first.

## What is stored

The collector keeps a fixed list of span attributes (`base_span_attributes` in `main.tf`) plus the tenant's `span_attributes`. It removes all others, as well as status messages and exception messages, because those can quote user input.

Add `db.query.text` only for apps that pass values as query parameters and never write them into the SQL text.

Two things are not filtered, so apps must keep personal data out of them: span and event names, and attributes on span links.

## Retention

Tempo deletes traces after `retention_days` (default 14). An S3 lifecycle rule removes leftovers 7 days later. The bucket is not versioned, so deleted traces cannot be restored.

Tempo writes recent traces to S3 with a delay. A pod restart can lose the ones it had not written yet.
