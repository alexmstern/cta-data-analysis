variable "project_id" {
  description = "Google Cloud project ID"
  type        = string
}

variable "region" {
  description = "Region for all resources. us-central1 qualifies for the free e2-micro."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  type    = string
  default = "us-central1-a"
}

variable "bucket_name" {
  description = "Raw data bucket. Must be globally unique. Defaults to <project_id>-cta-raw."
  type        = string
  default     = null
}

variable "alert_email" {
  description = "Where collector alerts are emailed. Set in terraform.tfvars, which is gitignored."
  type        = string
}

variable "github_repository_id" {
  description = "Repository allowed to deploy: gh api repos/OWNER/NAME --jq .id"
  type        = string
  default     = "1510701480"
}
