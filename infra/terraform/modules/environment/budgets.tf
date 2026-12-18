# Budgets beside the project's monthly one in main.tf (security pass 2026-12-18, RL.12): Vertex AI
# and Maps, where a leaked key or an abuse would show first, and suskii-ops, which had none. Each
# alerts at 50, 80 and 100 percent of actual spend and when the month is forecast to pass 100.
# A budget alerts and never stops anything: the ceilings that stop spend are in the database
# (`ai.budget`, `geocode.daily_platform`), and `health?scope=cost` pages before they are reached
# (alarms.tf). These are the independent check, on what Google bills rather than what we metered.
#
# Budgets filter on Cloud Billing service ids, not API names, and an id that matches nothing is a
# budget that never fires. None is written here from memory: each list stays empty, and its budget
# uncreated, until the owner reads the ids from the billing console (VERIFY-IN-RESEARCH).

locals {
  this_project_budget_scope = ["projects/${data.google_project.this.number}"]

  service_budgets = {
    vertex = {
      services = var.vertex_billing_service_ids
      amount   = var.vertex_monthly_budget_usd
      projects = local.this_project_budget_scope
    }
    maps = {
      services = var.maps_billing_service_ids
      amount   = var.maps_monthly_budget_usd
      projects = length(var.maps_budget_project_numbers) > 0 ? [for n in var.maps_budget_project_numbers : "projects/${n}"] : local.this_project_budget_scope
    }
  }
}

resource "google_billing_budget" "service" {
  for_each = var.billing_account_id == null ? {} : {
    for name, budget in local.service_budgets : name => budget if length(budget.services) > 0
  }
  billing_account = var.billing_account_id
  display_name    = "suskii-${var.environment}-${each.key}-monthly"

  budget_filter {
    projects = each.value.projects
    services = each.value.services
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(each.value.amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 0.8, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }

  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [for c in google_monitoring_notification_channel.email : c.id]
  }
}

# suskii-ops is created by hand and holds the state bucket (bootstrap/). Its budget lives here, not
# in bootstrap/: that root runs once on local state, and a re-run would try to create the bucket
# again. Set ops_project_number in one environment only.
resource "google_billing_budget" "ops" {
  count           = var.billing_account_id != null && var.ops_project_number != null ? 1 : 0
  billing_account = var.billing_account_id
  display_name    = "suskii-ops-monthly"

  budget_filter {
    projects = ["projects/${var.ops_project_number}"]
  }

  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(var.ops_monthly_budget_usd)
    }
  }

  dynamic "threshold_rules" {
    for_each = [0.5, 0.8, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }

  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [for c in google_monitoring_notification_channel.email : c.id]
  }
}
