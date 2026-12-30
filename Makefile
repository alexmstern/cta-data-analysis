# One command rebuilds everything from raw data:  make
# Raw files in data/raw are never touched by these targets except `data`, which only adds.

DBT := cd dbt && uv run dbt

.PHONY: all data dbt charts check lint test clean help

all: data dbt  ## Download any missing archive days, then build and test every dbt model

data:  ## Download archive days not yet on disk, and the schedule if CTA changed it
	uv run python -m ingest.archive
	uv run python -m ingest.schedule

dbt:  ## Install dbt packages, then run all models and their tests in dependency order
	mkdir -p data/warehouse  # DuckDB creates the file but not its folder
	$(DBT) deps
	$(DBT) build

charts:  ## Redraw the README charts from the built models
	uv run python charts/make_charts.py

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
