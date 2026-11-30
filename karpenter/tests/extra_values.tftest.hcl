mock_provider "helm" {}
mock_provider "kubectl" {}

variables {
  cluster_name             = "demo"
  cluster_endpoint         = "https://demo.eks.example"
  interruption_queue       = "demo-interruptions"
  service_account_role_arn = "arn:aws:iam::123456789012:role/karpenter"
}

run "module_values_without_extra_values" {
  command = plan

  assert {
    condition     = yamldecode(helm_release.controller.values[0]).settings.clusterName == "demo"
    error_message = "settings.clusterName must come from var.cluster_name."
  }

  assert {
    condition     = yamldecode(helm_release.controller.values[0]).settings.interruptionQueue == "demo-interruptions"
    error_message = "settings.interruptionQueue must come from var.interruption_queue."
  }
}

run "settings_tweak_keeps_module_settings" {
  command = plan

  variables {
    extra_values = {
      settings = {
        featureGates = { spotToSpotConsolidation = true }
      }
    }
  }

  assert {
    condition = yamldecode(helm_release.controller.values[0]).settings == {
      clusterName       = "demo"
      clusterEndpoint   = "https://demo.eks.example"
      interruptionQueue = "demo-interruptions"
    }
    error_message = "A settings key in extra_values must not drop the settings the module sets."
  }

  assert {
    condition     = yamldecode(helm_release.controller.values[length(helm_release.controller.values) - 1]).settings.featureGates.spotToSpotConsolidation == true
    error_message = "extra_values must reach Helm as the last values document so it is merged over the module's values."
  }
}

run "service_account_tweak_keeps_irsa_annotation" {
  command = plan

  variables {
    extra_values = {
      serviceAccount = { name = "karpenter-controller" }
    }
  }

  assert {
    condition     = try(yamldecode(helm_release.controller.values[0]).serviceAccount.annotations["eks.amazonaws.com/role-arn"], null) == "arn:aws:iam::123456789012:role/karpenter"
    error_message = "A serviceAccount key in extra_values must not drop the IRSA role annotation."
  }
}

run "extra_values_still_override_module_scalars" {
  command = plan

  variables {
    extra_values = { replicas = 1 }
  }

  assert {
    condition     = yamldecode(helm_release.controller.values[length(helm_release.controller.values) - 1]).replicas == 1
    error_message = "extra_values must keep overriding values the module sets."
  }
}
