variable "project_id" {
  type = string
}

variable "billing_account_id" {
  type    = string
  default = null
}

variable "monthly_budget_usd" {
  type    = number
  default = 2000
}

variable "alert_emails" {
  type = list(string)
}

variable "supabase_project_ref" {
  type    = string
  default = null
}

variable "health_check_api_key" {
  type      = string
  default   = null
  sensitive = true
}

variable "scoped_alarms" {
  type    = bool
  default = true
}

variable "deploy_ai_service" {
  type    = bool
  default = false
}

variable "ai_service_image" {
  type    = string
  default = null
}

variable "backup_worker_image" {
  type    = string
  default = null
}

variable "flw_relay_image" {
  description = "Image digest of services/flw-relay (ADR-0039); null until the owner approves the relay for this environment."
  type        = string
  default     = null
}

variable "maps_budget_project_numbers" {
  description = "Project numbers the Maps budget watches when the geocoding key is not in this project. Never committed: TF_VAR_maps_budget_project_numbers."
  type        = list(string)
  default     = []
}

variable "ops_project_number" {
  description = "Project number of suskii-ops, for its budget, which lives in this environment only. Never committed: TF_VAR_ops_project_number."
  type        = string
  default     = null
}
