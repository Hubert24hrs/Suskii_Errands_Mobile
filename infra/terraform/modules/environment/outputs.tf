output "workload_identity_provider" {
  description = "Value for google-github-actions/auth `workload_identity_provider`."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "deployer_service_account" {
  description = "Value for google-github-actions/auth `service_account`."
  value       = google_service_account.deployer.email
}

output "terraform_service_account" {
  description = "Identity for infra-deploy.yaml; add it to the state bucket admins in bootstrap."
  value       = google_service_account.terraform.email
}

output "artifact_registry" {
  value = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "backup_bucket" {
  value = google_storage_bucket.backups.name
}

output "kyc_backup_bucket" {
  value = google_storage_bucket.kyc_backups.name
}

output "secret_ids" {
  value = [for s in google_secret_manager_secret.runtime : s.secret_id]
}

output "flw_relay_url" {
  description = "Set as FLW_RELAY_URL on the environment's Supabase functions."
  value       = local.flw_relay == 1 ? module.flw_relay[0].uri : null
}

output "flw_relay_egress_ip" {
  description = "The address to whitelist on the Flutterwave dashboard (Settings, IP whitelisting)."
  value       = local.flw_relay == 1 ? google_compute_address.egress[0].address : null
}
