# Each run hands Terraform one bad value and passes only if the matching rule rejects it.
# The Azure provider is mocked, so this needs no Azure sign-in and creates nothing.
# The good values come from environments/dev/terraform.tfvars (see ci.yml).

mock_provider "azurerm" {
  mock_data "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test"
    }
  }
}

# The mock can't fill in the subnet ID that the network module reads while planning.
# None of the rules below live in that module, so it's replaced with fixed outputs.
override_module {
  target = module.network
  outputs = {
    vnet_output   = "vnet-test"
    subnet_output = "snet-test"
    nsg_output    = "nsg-test"
  }
}

# The control: with good values the plan works, so the failures below come from the bad value.
run "accepts_the_dev_values" {
  command = plan
}

run "rejects_unapproved_region" {
  command = plan
  variables {
    location = "westeurope"
  }
  expect_failures = [var.location]
}

run "rejects_any_role_except_acrpull" {
  command = plan
  variables {
    role_definition_name = "Contributor"
  }
  expect_failures = [var.role_definition_name]
}

run "rejects_basic_registry_in_production" {
  command = plan
  variables {
    environment = "production"
    acr_sku     = "Basic"
  }
  expect_failures = [var.acr_sku]
}

run "rejects_unknown_environment" {
  command = plan
  variables {
    environment = "staging"
  }
  expect_failures = [var.environment]
}

run "rejects_invalid_registry_name" {
  command = plan
  variables {
    acr_name = "Not-Valid"
  }
  expect_failures = [var.acr_name]
}

run "rejects_wrong_cpu_memory_ratio" {
  command = plan
  variables {
    container_cpu    = 0.5
    container_memory = "4Gi"
  }
  expect_failures = [var.container_memory]
}

# The next two rules only exist inside the monitoring module, so they're tested there.

run "rejects_noisy_probe_threshold" {
  command = plan
  module {
    source = "./modules/monitoring"
  }
  variables {
    log_analytics_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
    probe_threshold            = 1
  }
  expect_failures = [var.probe_threshold]
}

run "rejects_webhook_that_is_not_discord" {
  command = plan
  module {
    source = "./modules/monitoring"
  }
  variables {
    log_analytics_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
    discord_webhook_url        = "https://example.com/collect"
  }
  expect_failures = [var.discord_webhook_url]
}
