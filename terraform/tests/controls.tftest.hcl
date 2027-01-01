# Checks that the security settings the README promises are really in the modules.
# The Azure provider is mocked, so "apply" here creates nothing. It only fills in the
# values (like resource IDs) that Azure would normally return.

mock_provider "azurerm" {
  mock_resource "azurerm_container_registry" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ContainerRegistry/registries/acrtest"
      login_server = "acrtest.azurecr.io"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-test"
      principal_id = "11111111-1111-1111-1111-111111111111"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
    }
  }
  mock_resource "azurerm_sentinel_log_analytics_workspace_onboarding" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test/providers/Microsoft.SecurityInsights/onboardingStates/default"
    }
  }
  mock_resource "azurerm_logic_app_workflow" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.Logic/workflows/logic-test"
    }
  }
  mock_resource "azurerm_logic_app_trigger_http_request" {
    defaults = {
      callback_url = "https://example.logic.azure.com/trigger"
    }
  }
  mock_resource "azurerm_monitor_action_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.Insights/actionGroups/ag-test"
    }
  }
  mock_data "azurerm_network_service_tags" {
    defaults = {
      ipv4_cidrs = ["203.0.113.0/24"]
    }
  }
  mock_resource "azurerm_policy_definition" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/policyDefinitions/test"
    }
  }
}

run "registry_has_no_shared_password" {
  module {
    source = "./modules/storage"
  }

  assert {
    condition     = azurerm_container_registry.ACR.admin_enabled == false
    error_message = "The registry admin account must stay off. Pulls use the managed identity."
  }
}

run "app_identity_can_only_pull_from_one_registry" {
  module {
    source = "./modules/identity"
  }
  variables {
    acr_id = run.registry_has_no_shared_password.acr_output
  }

  assert {
    condition     = azurerm_role_assignment.assign_to_identity.role_definition_name == "AcrPull"
    error_message = "The app identity must hold AcrPull and nothing else."
  }
  assert {
    condition     = azurerm_role_assignment.assign_to_identity.scope == var.acr_id
    error_message = "The role must be scoped to the registry, not the resource group or subscription."
  }
  assert {
    condition     = azurerm_role_assignment.assign_to_identity.principal_id == azurerm_user_assigned_identity.managed_identity.principal_id
    error_message = "The role must go to the app's own identity."
  }
}

run "policies_deny_instead_of_audit" {
  module {
    source = "./modules/policy"
  }
  variables {
    assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test"
  }

  assert {
    condition = alltrue([
      for policy in [
        azurerm_policy_definition.location_policy,
        azurerm_policy_definition.acr_sku_policy,
        azurerm_policy_definition.container_ratio_policy,
      ] : jsondecode(policy.policy_rule).then.effect == "deny"
    ])
    error_message = "Every policy must deny. Audit would only report the problem."
  }
  assert {
    condition     = toset(jsondecode(azurerm_resource_group_policy_assignment.location_assignment.parameters).allowedLocations.value) == toset(["eastus", "eastus2", "global"])
    error_message = "Only eastus, eastus2 and global (needed by action groups) are allowed."
  }
  assert {
    condition = alltrue([
      for assignment in [
        azurerm_resource_group_policy_assignment.location_assignment,
        azurerm_resource_group_policy_assignment.acr_sku_assignment,
        azurerm_resource_group_policy_assignment.container_ratio_assignment,
      ] : assignment.resource_group_id == var.assignment_scope
    ])
    error_message = "Every policy must be assigned to the resource group. An unassigned policy does nothing."
  }
}

run "detection_covers_both_probe_types" {
  module {
    source = "./modules/monitoring"
  }
  variables {
    log_analytics_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
    discord_webhook_url        = "https://discord.com/api/webhooks/0/test"
    probe_threshold            = 7
  }

  assert {
    condition     = strcontains(azurerm_sentinel_alert_rule_scheduled.recon_probing.query, "Attempts >= 7")
    error_message = "The Sentinel rule must use probe_threshold."
  }
  assert {
    condition     = azurerm_monitor_scheduled_query_rules_alert_v2.recon_probing[0].criteria[0].query == azurerm_sentinel_alert_rule_scheduled.recon_probing.query
    error_message = "The Discord alert and the Sentinel rule must run the same query."
  }
  assert {
    condition     = toset(azurerm_logic_app_workflow.discord_notifier[0].access_control[0].trigger[0].allowed_caller_ip_address_range) == toset(["203.0.113.0/24"])
    error_message = "Only Azure Monitor action group addresses may trigger the Logic App."
  }
}

run "no_webhook_means_no_discord_path" {
  module {
    source = "./modules/monitoring"
  }
  variables {
    log_analytics_workspace_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test/providers/Microsoft.OperationalInsights/workspaces/log-test"
    discord_webhook_url        = ""
  }

  assert {
    condition     = length(azurerm_logic_app_workflow.discord_notifier) == 0 && length(azurerm_monitor_action_group.discord) == 0
    error_message = "Without a webhook URL, the Logic App and action group must not be built."
  }
}
