output "bucket" {
  value = google_storage_bucket.raw.url
}

output "image" {
  description = "Tag to build and push with gcloud builds submit"
  value       = local.image
}

output "vm" {
  value = google_compute_instance.collector.name
}
