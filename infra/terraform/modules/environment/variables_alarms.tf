# Inputs for the cost and security alarms and the per-service budgets (security pass 2026-12-18,
# RL.12). Kept out of variables.tf so they do not collide with other changes to it. Budget figures
# are whole US dollars, owner-set, and deliberately low: a budget alerts and never stops spending,
# so an early email is the point.

variable "cost_alarm_period" {
  description = "How often the cost alarm (health?scope=cost: AI spend, geocoding, auth email) is probed. Each probe is an Edge Function call from three regions."
  type        = string
  default     = "900s"

  validation {
    condition     = contains(["60s", "300s", "600s", "900s"], var.cost_alarm_period)
    error_message = "cost_alarm_period must be one of the periods Cloud Monitoring accepts: 60s, 300s, 600s or 900s."
  }
}

variable "security_alarm_period" {
  description = "How often the security alarm (health?scope=security: refused webhook signatures, new fraud flags, failed device integrity, and webhooks refused with none accepted since over the last day) is probed. Its hourly counts cover the last hour by default, so 900 s loses little."
  type        = string
  default     = "900s"

  validation {
    condition     = contains(["60s", "300s", "600s", "900s"], var.security_alarm_period)
    error_message = "security_alarm_period must be one of the periods Cloud Monitoring accepts: 60s, 300s, 600s or 900s."
  }
}

variable "money_alarm_period" {
  description = "How often the money alarm (health?scope=money: stalled paid jobs, stuck payouts) is probed. Its shortest threshold is 24 hours, so 900 s loses nothing."
  type        = string
  default     = "900s"

  validation {
    condition     = contains(["60s", "300s", "600s", "900s"], var.money_alarm_period)
    error_message = "money_alarm_period must be one of the periods Cloud Monitoring accepts: 60s, 300s, 600s or 900s."
  }
}

variable "queue_alarm_period" {
  description = "How often the queue alarm (health?scope=queues: tickets, ID checks, Meet selfies, withdrawals, copies of data and reports waiting for staff) is probed. Its threshold is a day, so 900 s loses nothing."
  type        = string
  default     = "900s"

  validation {
    condition     = contains(["60s", "300s", "600s", "900s"], var.queue_alarm_period)
    error_message = "queue_alarm_period must be one of the periods Cloud Monitoring accepts: 60s, 300s, 600s or 900s."
  }
}

variable "vertex_billing_service_ids" {
  description = "Cloud Billing service ids (services/XXXX-XXXX-XXXX) the Vertex AI budget watches. Empty skips that budget. Read each id from the billing console (Billing > Pricing, or the Cloud Billing Catalog API) before setting it: an id that matches nothing is a budget that never fires."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.vertex_billing_service_ids : can(regex("^services/[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$", s))])
    error_message = "Each Vertex AI billing service id must look like services/XXXX-XXXX-XXXX."
  }
}

variable "vertex_monthly_budget_usd" {
  description = "Monthly Vertex AI budget in whole US dollars. Keep it at or above the monthly ceiling in remote config `ai.budget` (25 dollars when this was written), which the concierge enforces itself: this one catches spend that ceiling does not see."
  type        = number
  default     = 25

  validation {
    condition     = var.vertex_monthly_budget_usd >= 1 && floor(var.vertex_monthly_budget_usd) == var.vertex_monthly_budget_usd
    error_message = "vertex_monthly_budget_usd must be a whole number of dollars, at least 1."
  }
}

variable "maps_billing_service_ids" {
  description = "Cloud Billing service ids (services/XXXX-XXXX-XXXX) the Maps budget watches: the Geocoding API, and any other Maps Platform API a key in the watched projects can call. Empty skips that budget. Verify each id as for Vertex AI."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.maps_billing_service_ids : can(regex("^services/[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$", s))])
    error_message = "Each Maps billing service id must look like services/XXXX-XXXX-XXXX."
  }
}

variable "maps_monthly_budget_usd" {
  description = "Monthly Maps Platform budget in whole US dollars."
  type        = number
  default     = 25

  validation {
    condition     = var.maps_monthly_budget_usd >= 1 && floor(var.maps_monthly_budget_usd) == var.maps_monthly_budget_usd
    error_message = "maps_monthly_budget_usd must be a whole number of dollars, at least 1."
  }
}

variable "maps_budget_project_numbers" {
  description = "Project numbers whose Maps spend the Maps budget watches. Empty means this environment's project. Set it when the geocoding key belongs to another project. Never commit a project number: pass TF_VAR_maps_budget_project_numbers."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for n in var.maps_budget_project_numbers : can(regex("^[0-9]{6,20}$", n))])
    error_message = "maps_budget_project_numbers takes project numbers (digits), not project ids."
  }
}

variable "ops_project_number" {
  description = "Project number of suskii-ops, the Terraform state project, which has no budget of its own. Set it in one environment only, so the budget exists once. Null skips it. Never commit it: pass TF_VAR_ops_project_number."
  type        = string
  default     = null

  validation {
    condition     = var.ops_project_number == null || can(regex("^[0-9]{6,20}$", var.ops_project_number))
    error_message = "ops_project_number takes a project number (digits), not a project id."
  }
}

variable "ops_monthly_budget_usd" {
  description = "Monthly budget for suskii-ops in whole US dollars. It holds a state bucket, so anything near this is a surprise."
  type        = number
  default     = 10

  validation {
    condition     = var.ops_monthly_budget_usd >= 1 && floor(var.ops_monthly_budget_usd) == var.ops_monthly_budget_usd
    error_message = "ops_monthly_budget_usd must be a whole number of dollars, at least 1."
  }
}
