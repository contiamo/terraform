mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "eu-central-1" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { entries = [{ cidr = "52.219.0.0/16", description = "" }] }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/tempo" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::traces", id = "traces" }
  }
}
mock_provider "helm" {}
mock_provider "kubernetes" {
  mock_data "kubernetes_service_v1" {
    # Every attribute of the block has to be listed; only cluster_ip matters.
    defaults = {
      spec = [{
        cluster_ip                        = "172.20.0.1"
        cluster_ips                       = []
        allocate_load_balancer_node_ports = false
        external_ips                      = []
        external_name                     = ""
        external_traffic_policy           = ""
        health_check_node_port            = 0
        internal_traffic_policy           = ""
        ip_families                       = []
        ip_family_policy                  = ""
        load_balancer_class               = ""
        load_balancer_ip                  = ""
        load_balancer_source_ranges       = []
        port                              = []
        publish_not_ready_addresses       = false
        selector                          = {}
        session_affinity                  = ""
        session_affinity_config           = []
        type                              = ""
      }]
    }
  }
}

variables {
  cluster_name = "test"
  bucket_name  = "traces"
  tenants = {
    shop     = { span_attributes = ["shop.order.id"], grafana_org_id = 2 }
    internal = {}
  }
}

run "tenant_attributes_stay_with_their_tenant" {
  assert {
    condition     = length(regexall("shop\\.order\\.id", output.alloy_config)) == 1
    error_message = "A tenant's extra attribute must appear in that tenant's allow-list only."
  }
}

run "sensitive_attributes_are_not_in_the_base_list" {
  assert {
    condition     = !can(regex("\"(user\\.|url\\.|db\\.query|client\\.address|exception\\.message)", output.alloy_config))
    error_message = "The base allow-list must not hold attributes that can carry personal data."
  }
}

run "collector_cannot_read_secrets" {
  assert {
    condition = toset(flatten([
      for r in concat(
        yamldecode(helm_release.alloy_tracing.values[0]).rbac.rules,
        yamldecode(helm_release.alloy_tracing.values[0]).rbac.clusterRules,
      ) : r.resources
    ])) == toset(["namespaces", "pods"])
    error_message = "alloy-tracing may read pods and namespaces only."
  }
}

run "data_source_goes_to_the_tenants_organisation" {
  assert {
    condition = {
      for d in yamldecode(kubernetes_config_map_v1.grafana_datasources.data["tempo-datasources.yaml"]).datasources :
      d.secureJsonData.httpHeaderValue1 => d.orgId
    } == { shop = 2, internal = 1 }
    error_message = "Each tenant's data source belongs in its own Grafana organisation."
  }
}

run "rejects_a_tenant_id_that_breaks_the_config" {
  command = plan
  variables {
    tenants = { "my-app" = {} }
  }
  expect_failures = [var.tenants]
}
