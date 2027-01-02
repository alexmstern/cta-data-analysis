terraform {
  required_version = ">= 1.6"

  # State lives in a private, versioned bucket, created by hand because Terraform can't
  # store its state in a bucket it hasn't made yet. On a new machine:
  #   terraform init -backend-config="bucket=<project_id>-tfstate"
  backend "gcs" {
    prefix = "collector"
  }

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 6.0"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

locals {
  bucket_name = coalesce(var.bucket_name, "${var.project_id}-cta-raw")
  image       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}/collector:latest"
}

# ---------- APIs ----------

resource "google_project_service" "apis" {
  for_each = toset([
    "compute.googleapis.com",
    "storage.googleapis.com",
    "artifactregistry.googleapis.com",
    "cloudbuild.googleapis.com",
    "secretmanager.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "bigquery.googleapis.com",
    "run.googleapis.com",
    "cloudscheduler.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
  ])
  service            = each.value
  disable_on_destroy = false
}

# ---------- Storage for raw feed files ----------

resource "google_storage_bucket" "raw" {
  name                        = local.bucket_name
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  # Deleted or overwritten objects stay recoverable for 7 days
  soft_delete_policy {
    retention_duration_seconds = 604800
  }

  depends_on = [google_project_service.apis]
}

# ---------- Container image registry ----------

resource "google_artifact_registry_repository" "images" {
  repository_id = "cta"
  location      = var.region
  format        = "DOCKER"

  # Keep the 5 most recent images, delete older ones
  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }
  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      older_than = "2592000s"
    }
  }

  depends_on = [google_project_service.apis]
}

# ---------- API key (value added by hand, never in Terraform) ----------

resource "google_secret_manager_secret" "cta_key" {
  secret_id = "cta-gtfs-rt-key"
  replication {
    auto {}
  }
  depends_on = [google_project_service.apis]
}

# ---------- Identity the VM runs as, with only what it needs ----------

resource "google_service_account" "collector" {
  account_id   = "collector"
  display_name = "CTA feed collector"
}

resource "google_storage_bucket_iam_member" "collector_writes_raw" {
  bucket = google_storage_bucket.raw.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.collector.email}"
}

resource "google_artifact_registry_repository_iam_member" "collector_pulls_image" {
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.collector.email}"
}

resource "google_secret_manager_secret_iam_member" "collector_reads_key" {
  secret_id = google_secret_manager_secret.cta_key.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.collector.email}"
}

resource "google_project_iam_member" "collector_writes_logs" {
  project = var.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.collector.email}"
}

# ---------- The VM ----------

resource "google_compute_instance" "collector" {
  name         = "collector"
  machine_type = "e2-micro" # free tier in us-central1, us-east1, us-west1
  zone         = var.zone

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12" # ships with the gcloud CLI
      size  = 30                       # GB; 30 GB standard disk is free tier
      type  = "pd-standard"
    }
  }

  network_interface {
    network = "default"
    access_config {} # public IP, needed to reach CTA without paying for a NAT
  }

  service_account {
    email  = google_service_account.collector.email
    scopes = ["cloud-platform"] # actual access is limited by the IAM roles above
  }

  metadata = {
    enable-oslogin = "TRUE"
    startup-script = templatefile("${path.module}/startup.sh.tftpl", {
      image  = local.image
      region = var.region
      bucket = google_storage_bucket.raw.name
      secret = google_secret_manager_secret.cta_key.secret_id
    })
  }

  allow_stopping_for_update = true

  depends_on = [
    google_storage_bucket_iam_member.collector_writes_raw,
    google_artifact_registry_repository_iam_member.collector_pulls_image,
    google_secret_manager_secret_iam_member.collector_reads_key,
  ]
}
