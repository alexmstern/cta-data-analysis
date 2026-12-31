# One command rebuilds everything from raw data:  make
# Raw files in data/raw are never touched by these targets except `data`, which only adds.

# The collector's bucket. Set BUCKET to skip asking Terraform.
BUCKET ?= $(shell terraform -chdir=infra output -raw bucket)

# gcloud splits large downloads into parts, which fails its own hash check on macOS
export CLOUDSDK_STORAGE_SLICED_OBJECT_DOWNLOAD_THRESHOLD := 0

DBT := cd dbt && uv run dbt

.PHONY: all data dbt build-pipeline deploy-pipeline run-pipeline check lint test clean help

all: data dbt  ## Fetch new collector files, then build and test every dbt model

data:  ## Copy new files from the collector's bucket, decode positions and schedules
	mkdir -p data/raw/live/vehicle_positions data/raw/schedule
	@bucket="$(BUCKET)"; \
	test -n "$$bucket" || { echo "No bucket: run terraform init in infra/, or pass BUCKET=gs://..."; exit 1; }; \
	gcloud storage rsync --recursive "$$bucket/live/vehicle_positions" data/raw/live/vehicle_positions && \
	gcloud storage rsync --recursive "$$bucket/schedule" data/raw/schedule
	uv run python -m ingest.decode
	uv run python -m ingest.decode_schedule

dbt:  ## Install dbt packages, then run all models and their tests in dependency order
	mkdir -p data/warehouse  # DuckDB creates the file but not its folder
	$(DBT) deps
	$(DBT) build

TF := terraform -chdir=infra output -raw

build-pipeline:  ## Build the daily job's image in Cloud Build and push it
	gcloud builds submit --project "$$($(TF) project)" --config infra/pipeline.cloudbuild.yaml \
		--substitutions "_IMAGE=$$($(TF) pipeline_image)" .

deploy-pipeline: build-pipeline  ## Build the image, then point the daily job at it
	gcloud run jobs update daily-pipeline --project "$$($(TF) project)" --region "$$($(TF) region)" \
		--image "$$($(TF) pipeline_image)"

run-pipeline:  ## Start the daily job now and wait for it to finish
	gcloud run jobs execute daily-pipeline --project "$$($(TF) project)" --region "$$($(TF) region)" --wait

check: lint test  ## Everything CI will run on Python code

lint:
	uv run ruff check .
	uv run ruff format --check .

test:
	uv run pytest

clean:  ## Delete the DuckDB warehouse and dbt build output. Raw data stays.
	rm -f data/warehouse/cta.duckdb data/warehouse/cta.duckdb.wal
	rm -rf dbt/target dbt/dbt_packages dbt/logs

help:  ## List targets
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | sed 's/:.*## /\t/'
