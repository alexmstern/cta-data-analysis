# The daily job: decode new files in the bucket, then update BigQuery with dbt.
#   Cloud Scheduler (each morning) -> Cloud Run job (ingest/daily.py) -> BigQuery
# The image must exist before the first apply creates the job: see `make build-pipeline`.

locals {
  pipeline_image = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}/pipeline:latest"

  # Written by ingest/decode.py; the same list as its SCHEMA, plus the folder's date. Types are
  # the names BigQuery reports back (not INT64, FLOAT64), or every plan would show a change.
  position_columns = {
    fetch_ts     = "INTEGER"
    feed_ts      = "INTEGER"
    mode         = "STRING"
    route_id     = "STRING"
    vehicle_id   = "STRING"
    label        = "STRING"
    trip_id      = "STRING"
    start_date   = "STRING"
    start_time   = "STRING"
    direction_id = "INTEGER"
    lat          = "FLOAT"
    lon          = "FLOAT"
    bearing      = "FLOAT"
    vehicle_ts   = "INTEGER"
    stop_id      = "STRING"
    date         = "DATE"
  }
  schedule_columns = jsondecode(file("${path.module}/../ingest/schedule_columns.json"))
}

# ---------- BigQuery ----------

resource "google_bigquery_dataset" "raw" {
  dataset_id  = "cta_raw"
  location    = var.region # must match the bucket
  description = "External tables over the decoded files in the bucket. No data is stored here."
  depends_on  = [google_project_service.apis]
}

resource "google_bigquery_dataset" "models" {
  dataset_id  = "cta"
  location    = var.region
  description = "Tables built by dbt."
  depends_on  = [google_project_service.apis]
}

resource "google_bigquery_table" "positions" {
  dataset_id          = google_bigquery_dataset.raw.dataset_id
  table_id            = "positions"
  deletion_protection = false # only a pointer to files

  schema = jsonencode([for name, type in local.position_columns : { name = name, type = type }])

  external_data_configuration {
    source_format = "PARQUET"
    autodetect    = false
    source_uris   = ["${google_storage_bucket.raw.url}/decoded/positions/*"]
    # Adds a `date` column from the folder name; filtering on it skips files
    hive_partitioning_options {
      mode              = "CUSTOM"
      source_uri_prefix = "${google_storage_bucket.raw.url}/decoded/positions/{date:DATE}"
    }
  }
}

resource "google_bigquery_table" "schedule" {
  for_each            = local.schedule_columns
  dataset_id          = google_bigquery_dataset.raw.dataset_id
  table_id            = "schedule_${each.key}"
  deletion_protection = false

  schema = jsonencode([for name in each.value : { name = name, type = "STRING" }])

  external_data_configuration {
    source_format = "PARQUET"
    autodetect    = false
    source_uris   = ["${google_storage_bucket.raw.url}/decoded/schedule/${each.key}/*"]
  }
}

# ---------- Identity the job runs as, with only what it needs ----------

resource "google_service_account" "pipeline" {
  account_id   = "pipeline"
  display_name = "CTA daily pipeline"
}

resource "google_storage_bucket_iam_member" "pipeline_reads_bucket" {
  bucket = google_storage_bucket.raw.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.pipeline.member
}

# It can write decoded files but can't change or delete the raw ones
resource "google_storage_bucket_iam_member" "pipeline_writes_decoded" {
  bucket = google_storage_bucket.raw.name
  role   = "roles/storage.objectUser"
  member = google_service_account.pipeline.member
  condition {
    title      = "decoded_only"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.raw.name}/objects/decoded/\")"
  }
}

resource "google_bigquery_dataset_iam_member" "pipeline_reads_raw" {
  dataset_id = google_bigquery_dataset.raw.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = google_service_account.pipeline.member
}

resource "google_bigquery_dataset_iam_member" "pipeline_writes_models" {
  dataset_id = google_bigquery_dataset.models.dataset_id
  role       = "roles/bigquery.dataEditor"
  member     = google_service_account.pipeline.member
}

resource "google_project_iam_member" "pipeline_runs_queries" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = google_service_account.pipeline.member
}

# ---------- The dashboard's data: one small file anyone can read ----------
# Separate from the raw bucket, which stays private. The page itself is on GitHub Pages.

resource "google_storage_bucket" "public" {
  name                        = "${var.project_id}-public"
  location                    = var.region
  uniform_bucket_level_access = true

  cors {
    origin          = ["*"]
    method          = ["GET"]
    response_header = ["Content-Type"]
    max_age_seconds = 3600
  }
}

resource "google_storage_bucket_iam_member" "anyone_reads_public" {
  bucket = google_storage_bucket.public.name
  role   = "roles/storage.legacyObjectReader" # read files, not list them
  member = "allUsers"
}

resource "google_storage_bucket_iam_member" "pipeline_writes_public" {
  bucket = google_storage_bucket.public.name
  role   = "roles/storage.objectUser"
  member = google_service_account.pipeline.member
}

# ---------- The job ----------

resource "google_cloud_run_v2_job" "daily" {
  name                = "daily-pipeline"
  location            = var.region
  deletion_protection = false

  template {
    template {
      service_account = google_service_account.pipeline.email
      timeout         = "3600s"
      max_retries     = 1 # safe: a run replaces dates, never adds to them
      containers {
        image = local.pipeline_image
        resources {
          limits = {
            cpu    = "2"
            memory = "4Gi" # decoding a day peaks around 1.6 GB, and /tmp is memory too
          }
        }
        env {
          name  = "BUCKET"
          value = google_storage_bucket.raw.name
        }
        env {
          name  = "PUBLIC_BUCKET"
          value = google_storage_bucket.public.name
        }
        env {
          name  = "GCP_PROJECT"
          value = var.project_id
        }
      }
    }
  }

  depends_on = [google_project_service.apis]
}

# ---------- The schedule ----------

resource "google_service_account" "scheduler" {
  account_id   = "pipeline-scheduler"
  display_name = "Starts the CTA daily pipeline"
}

resource "google_cloud_run_v2_job_iam_member" "scheduler_starts_job" {
  name     = google_cloud_run_v2_job.daily.name
  location = var.region
  role     = "roles/run.invoker"
  member   = google_service_account.scheduler.member
}

resource "google_cloud_scheduler_job" "daily" {
  name   = "daily-pipeline"
  region = var.region
  # 5:30 is after the last late-night trains, and after the 5:17 bucket sync. The later runs are
  # backups: safe to repeat, and 3 hours apart because Cloud Run can take 2 to give up on a run
  # that never starts. The alert below depends on these times.
  schedule  = "30 5,8,11 * * *"
  time_zone = "America/Chicago"

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/${google_cloud_run_v2_job.daily.id}:run"
    oauth_token {
      service_account_email = google_service_account.scheduler.email
    }
  }

  depends_on = [google_project_service.apis]
}

# ---------- Email when no run succeeds, whatever the reason ----------
# One failed run isn't worth an email, because a later one makes up for it. Normally the last
# success is at 11:30, so 23 hours without one means both the 5:30 and 8:30 runs failed. With a
# single backup, the usual gap after one failure would be 24 hours, more than the API can wait.

resource "google_logging_metric" "pipeline_ok" {
  name = "pipeline_ok"
  # The last line ingest/daily.py logs, after the tests pass and the dashboard is published
  filter = <<-EOT
    resource.type="cloud_run_job"
    resource.labels.job_name="${google_cloud_run_v2_job.daily.name}"
    textPayload=~"daily run finished"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_monitoring_alert_policy" "pipeline_missing" {
  display_name          = "CTA pipeline: no successful run for 23 hours"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.id]

  conditions {
    display_name = "No 'daily run finished' log entry"
    condition_absent {
      filter   = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.pipeline_ok.name}\" AND resource.type=\"cloud_run_job\""
      duration = "82800s" # the API allows at most 23.5 hours
      aggregations {
        alignment_period   = "600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    content = "Several runs in a row failed, so this probably needs a fix. See which: `gcloud run jobs executions list --job daily-pipeline --region ${var.region}`, then that run's log. No data is lost: the next successful run catches up."
  }
}

# ---------- Email when a day is left out because trains didn't run to the schedule ----------

resource "google_monitoring_alert_policy" "rail_off_schedule" {
  display_name          = "CTA pipeline: rail didn't run to the schedule"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = [google_monitoring_notification_channel.email.id]

  conditions {
    display_name = "Warning from assert_rail_ran_to_schedule"
    condition_matched_log {
      # dbt's result line, e.g. "60 of 97 WARN 1 assert_rail_ran_to_schedule ....."
      filter = <<-EOT
        resource.type="cloud_run_job"
        resource.labels.job_name="${google_cloud_run_v2_job.daily.name}"
        textPayload=~"WARN [0-9]+ assert_rail_ran_to_schedule"
      EOT
    }
  }

  alert_strategy {
    notification_rate_limit {
      period = "43200s" # every run that day repeats the warning; email it once
    }
  }

  documentation {
    content = "Yesterday's trains didn't follow the published schedule, so the day was left out of the rail waits. Nothing to do if it was a holiday. Otherwise check int_rail_days and int_trips_matched in BigQuery."
  }
}
