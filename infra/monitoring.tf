# Email alerts when the collector stops saving data. Three independent checks:
#   1. heartbeat: the collector logs a summary every 10 min; it counts only if at
#      least one vehicle_positions fetch succeeded in that window
#   2. sync: the hourly upload to the bucket logs "sync ok" after it succeeds
#   3. schedule: the 6-hourly schedule check logs "schedule ok", changed or not
# Each alert fires when its log line stops arriving. Short gaps that recover on
# their own (e.g. a VM restart) are found from the attempts log instead.

resource "google_monitoring_notification_channel" "email" {
  display_name = "Collector alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
  depends_on = [google_project_service.apis]
}

# ---------- Log-based metrics: turn matching log lines into a count ----------

resource "google_logging_metric" "collector_heartbeat" {
  name = "collector_heartbeat"
  # Container stdout/stderr arrives through Docker's gcplogs driver as jsonPayload.message.
  # =~ is a regex match: ok=[1-9] means at least one successful positions fetch.
  filter = <<-EOT
    logName="projects/${var.project_id}/logs/gcplogs-docker-driver"
    jsonPayload.message=~"heartbeat vehicle_positions_ok=[1-9]"
  EOT
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_logging_metric" "collector_sync_ok" {
  name   = "collector_sync_ok"
  filter = "logName=\"projects/${var.project_id}/logs/collector-sync\" AND textPayload=\"sync ok\""
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_logging_metric" "collector_schedule_ok" {
  name   = "collector_schedule_ok"
  filter = "logName=\"projects/${var.project_id}/logs/collector-schedule\" AND textPayload=\"schedule ok\""
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

# ---------- Alert policies: email when a metric has no data for too long ----------

resource "google_monitoring_alert_policy" "collector_heartbeat_missing" {
  display_name          = "CTA collector: no healthy heartbeat for 90 min"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.id]

  conditions {
    display_name = "No heartbeat with successful position fetches"
    condition_absent {
      filter   = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.collector_heartbeat.name}\" AND resource.type=\"gce_instance\""
      duration = "5400s"
      aggregations {
        alignment_period   = "600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    content = "Check the VM (`gcloud compute instances describe collector`), the container (`sudo docker ps -a` over SSH) and the attempts log in the bucket for ok=false lines."
  }
}

resource "google_monitoring_alert_policy" "collector_sync_missing" {
  display_name          = "CTA collector: no successful bucket sync for 3 hours"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.id]

  conditions {
    display_name = "No 'sync ok' log entry"
    condition_absent {
      # gcloud logging write records entries against the "global" resource.
      filter   = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.collector_sync_ok.name}\" AND resource.type=\"global\""
      duration = "10800s"
      aggregations {
        alignment_period   = "3600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    content = "Files are piling up on the VM, not lost: local copies are only deleted after a successful sync. See /var/log/sync-collector.log on the VM."
  }
}

resource "google_monitoring_alert_policy" "collector_schedule_missing" {
  display_name          = "CTA collector: no successful schedule check for 23 hours"
  combiner              = "OR"
  notification_channels = [google_monitoring_notification_channel.email.id]

  conditions {
    display_name = "No 'schedule ok' log entry"
    condition_absent {
      filter   = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.collector_schedule_ok.name}\" AND resource.type=\"global\""
      duration = "82800s" # the API allows at most 23.5 hours
      aggregations {
        alignment_period   = "3600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    content = "CTA only serves the current schedule, so a version missed while this is broken is lost. See /var/log/save-schedule.log on the VM."
  }
}
