# The namespace is closed in both directions; the two policies after the
# default one list every allowed connection. They only work if the cluster
# enforces NetworkPolicy (on EKS: enableNetworkPolicy on the vpc-cni add-on).

# S3 addresses of the region. AWS changes this list rarely; the next apply
# picks a change up. Until then Tempo could fail to reach a new range.
data "aws_ec2_managed_prefix_list" "s3" {
  name = "com.amazonaws.${data.aws_region.current.region}.s3"
}

# Cluster IP of the Kubernetes API. The VPC CNI checks egress before the
# Service address is translated, so this is the address to allow.
data "kubernetes_service_v1" "kubernetes_api" {
  metadata {
    name      = "kubernetes"
    namespace = "default"
  }
}

resource "kubernetes_network_policy_v1" "default_deny" {
  metadata {
    name      = "default-deny"
    namespace = kubernetes_namespace_v1.tracing.metadata[0].name
  }

  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_network_policy_v1" "alloy" {
  metadata {
    name      = local.alloy_name
    namespace = kubernetes_namespace_v1.tracing.metadata[0].name
  }

  spec {
    policy_types = ["Ingress", "Egress"]

    pod_selector {
      match_labels = { "app.kubernetes.io/instance" = local.alloy_name }
    }

    # Apps in namespaces that belong to a tenant.
    ingress {
      from {
        namespace_selector {
          match_expressions {
            key      = local.tenant_label
            operator = "In"
            values   = keys(var.tenants)
          }
        }
      }
      ports {
        port     = local.otlp_port
        protocol = "TCP"
      }
    }

    # Prometheus scrapes the collector's own metrics.
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = var.monitoring_namespace }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "prometheus" }
        }
      }
      ports {
        port     = local.alloy_ui_port
        protocol = "TCP"
      }
    }

    egress {
      to {
        pod_selector {
          match_labels = { "app.kubernetes.io/instance" = local.tempo_name }
        }
      }
      ports {
        port     = local.otlp_port
        protocol = "TCP"
      }
    }

    egress {
      to {
        ip_block {
          cidr = "${data.kubernetes_service_v1.kubernetes_api.spec[0].cluster_ip}/32"
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }

    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "k8s-app" = "kube-dns" }
        }
      }
      ports {
        port     = 53
        protocol = "UDP"
      }
      ports {
        port     = 53
        protocol = "TCP"
      }
    }
  }
}

resource "kubernetes_network_policy_v1" "tempo" {
  metadata {
    name      = local.tempo_name
    namespace = kubernetes_namespace_v1.tracing.metadata[0].name
  }

  spec {
    policy_types = ["Ingress", "Egress"]

    pod_selector {
      match_labels = { "app.kubernetes.io/instance" = local.tempo_name }
    }

    ingress {
      from {
        pod_selector {
          match_labels = { "app.kubernetes.io/instance" = local.alloy_name }
        }
      }
      ports {
        port     = local.otlp_port
        protocol = "TCP"
      }
    }

    # Queries from Grafana, metrics for Prometheus. Tempo serves both on one
    # port, so Prometheus could also query traces.
    ingress {
      from {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = var.monitoring_namespace }
        }
        pod_selector {
          match_expressions {
            key      = "app.kubernetes.io/name"
            operator = "In"
            values   = ["grafana", "prometheus"]
          }
        }
      }
      ports {
        port     = local.tempo_port
        protocol = "TCP"
      }
    }

    egress {
      dynamic "to" {
        for_each = data.aws_ec2_managed_prefix_list.s3.entries
        content {
          ip_block {
            cidr = to.value.cidr
          }
        }
      }
      ports {
        port     = 443
        protocol = "TCP"
      }
    }

    # EKS Pod Identity agent, which hands out the AWS credentials.
    egress {
      to {
        ip_block {
          cidr = "169.254.170.23/32"
        }
      }
      ports {
        port     = 80
        protocol = "TCP"
      }
    }

    egress {
      to {
        namespace_selector {
          match_labels = { "kubernetes.io/metadata.name" = "kube-system" }
        }
        pod_selector {
          match_labels = { "k8s-app" = "kube-dns" }
        }
      }
      ports {
        port     = 53
        protocol = "UDP"
      }
      ports {
        port     = 53
        protocol = "TCP"
      }
    }
  }
}
