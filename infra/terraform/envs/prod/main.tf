# prod environment. State lives in the ops state bucket; pass it at init:
#   terraform init -backend-config="bucket=<state bucket>"
# Copy terraform.tfvars.example to terraform.tfvars (git-ignored) before plan.

terraform {
  required_version = ">= 1.9"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.3"
    }
  }
  backend "gcs" {
    prefix = "suskii/prod"
  }
}

provider "google" {
  project               = var.project_id
  region                = "europe-west2"
  user_project_override = true
  billing_project       = var.project_id
}

module "environment" {
  source = "../../modules/environment"

  environment             = "prod"
  project_id              = var.project_id
  github_deploy_condition = "assertion.ref == 'refs/heads/main' && (assertion.environment == 'production' || assertion.environment == 'infra-prod')"
  billing_account_id      = var.billing_account_id
  monthly_budget_usd      = var.monthly_budget_usd
  alert_emails            = var.alert_emails
  supabase_project_ref    = var.supabase_project_ref
  health_check_api_key    = var.health_check_api_key
  scoped_alarms           = var.scoped_alarms
  # Supabase Free (the testers' sandbox): a 60 s health check from six regions is about 260k of
  # the 500k monthly Edge Function calls, and the SOS alarm (60 s, three regions) another 130k.
  # The SOS alarm keeps the minute; an outage can wait five. Back to 60 s on a paid plan. The cost
  # and security alarms (alarms.tf, 900 s, three regions) add about 17k between them.
  uptime_check_period = "300s"
  deploy_ai_service   = var.deploy_ai_service
  ai_service_image    = var.ai_service_image
  backup_worker_image = var.backup_worker_image
  flw_relay_image     = var.flw_relay_image

  # Budgets beside the monthly one (budgets.tf). Amounts and billing service ids are owner-set and
  # may be written here; project numbers come from the environment only.
  maps_budget_project_numbers = var.maps_budget_project_numbers
  ops_project_number          = var.ops_project_number
}

output "workload_identity_provider" {
  value = module.environment.workload_identity_provider
}

output "deployer_service_account" {
  value = module.environment.deployer_service_account
}

output "terraform_service_account" {
  value = module.environment.terraform_service_account
}

output "artifact_registry" {
  value = module.environment.artifact_registry
}

output "flw_relay_url" {
  value = module.environment.flw_relay_url
}

output "flw_relay_egress_ip" {
  value = module.environment.flw_relay_egress_ip
}
