output "bucket" {
  value = google_storage_bucket.raw.url
}

output "image" {
  description = "Tag to build and push with gcloud builds submit"
  value       = local.image
}

output "project" {
  value = var.project_id
}

output "region" {
  value = var.region
}

output "pipeline_image" {
  value = local.pipeline_image
}

output "vm" {
  value = google_compute_instance.collector.name
}

output "github_provider" {
  description = "GitHub repository variable GCP_WORKLOAD_IDENTITY_PROVIDER"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "deployer" {
  description = "GitHub repository variable GCP_DEPLOYER"
  value       = google_service_account.deployer.email
}
