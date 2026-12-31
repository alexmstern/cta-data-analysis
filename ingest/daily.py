"""The daily cloud run: decode new files in the bucket, update BigQuery with dbt, then
publish the dashboard's data.

Run by a Cloud Run job (infra/pipeline.tf). Needs BUCKET and PUBLIC_BUCKET (names only) and
GCP_PROJECT.

  gs://BUCKET/live/vehicle_positions/...  ->  gs://BUCKET/decoded/positions/date=.../positions.parquet
  gs://BUCKET/schedule/fetched=.../       ->  gs://BUCKET/decoded/schedule/<table>/fetched=....parquet

Safe to run again at any time: days whose raw files haven't changed are skipped, and dbt
replaces recent dates instead of adding to them. After an outage it catches up by itself.
"""

from __future__ import annotations

import logging
import os
import subprocess
import tempfile
from pathlib import Path

from google.cloud import storage
from google.cloud.storage import transfer_manager

from ingest import decode, decode_schedule, publish
from ingest.schedule import ZIP_NAME

RAW_POSITIONS = "live/vehicle_positions/"
RAW_SCHEDULE = "schedule/"
DECODED = "decoded/"
# The collector's hourly copy can add files to the last day or two. Older decoded days are
# final, and not listing their thousands of files keeps the run fast as history grows.
RECHECK_DAYS = 3
FINGERPRINT = decode.FINGERPRINT_KEY.decode()
DBT_DIR = Path(__file__).resolve().parent.parent / "dbt"

log = logging.getLogger("daily")


def folders(client: storage.Client, bucket: str, prefix: str) -> list[str]:
    """Names of the folders directly under prefix, oldest first."""
    blobs = client.list_blobs(bucket, prefix=prefix, delimiter="/")
    for _ in blobs:  # prefixes are only filled in once the listing has been read
        pass
    return sorted(p.removeprefix(prefix).rstrip("/") for p in blobs.prefixes)


def decode_positions(client: storage.Client, bucket_name: str) -> int:
    """Decode every day that is new or has changed. Returns how many."""
    bucket = client.bucket(bucket_name)
    days = folders(client, bucket_name, RAW_POSITIONS)
    done = {
        b.name: (b.metadata or {}).get(FINGERPRINT)
        for b in client.list_blobs(bucket_name, prefix=f"{DECODED}positions/")
    }
    n = 0
    for day in days:
        target = f"{DECODED}positions/{day}/positions.parquet"
        if target in done and day not in days[-RECHECK_DAYS:]:
            continue
        raw = {}
        for blob in client.list_blobs(bucket_name, prefix=f"{RAW_POSITIONS}{day}/"):
            name = blob.name.rsplit("/", 1)[-1]
            if decode.RAW_NAME.match(name):
                raw[name] = blob.size
        mark = decode.fingerprint(raw).decode()
        if not raw or done.get(target) == mark:
            continue

        with tempfile.TemporaryDirectory() as tmp:
            day_dir, out = Path(tmp) / day, Path(tmp) / "positions.parquet"
            day_dir.mkdir()
            results = transfer_manager.download_many_to_path(
                bucket,
                list(raw),
                destination_directory=str(day_dir),
                blob_name_prefix=f"{RAW_POSITIONS}{day}/",
                worker_type=transfer_manager.THREAD,
                max_workers=16,
            )
            if errors := [r for r in results if isinstance(r, Exception)]:
                raise RuntimeError(f"{day}: {len(errors)} downloads failed") from errors[0]
            n_rows, bad = decode.decode_day(day_dir, out)
            blob = bucket.blob(target)
            blob.metadata = {FINGERPRINT: mark}
            blob.upload_from_filename(out)
        log.info("%s: %d files, %d rows, %d unreadable", day, len(raw), n_rows, bad)
        n += 1
    return n


def decode_schedules(client: storage.Client, bucket_name: str) -> int:
    """Decode every schedule version not decoded yet. Returns how many."""
    bucket = client.bucket(bucket_name)
    done = {b.name for b in client.list_blobs(bucket_name, prefix=f"{DECODED}schedule/")}
    n = 0
    for version in folders(client, bucket_name, RAW_SCHEDULE):
        if f"{DECODED}schedule/stop_times/{version}.parquet" in done:
            continue
        with tempfile.TemporaryDirectory() as tmp:
            zip_path, out = Path(tmp) / ZIP_NAME, Path(tmp) / "out"
            bucket.blob(f"{RAW_SCHEDULE}{version}/{ZIP_NAME}").download_to_filename(zip_path)
            for path in decode_schedule.decode_version(zip_path, out, version):
                name = f"{DECODED}schedule/{path.relative_to(out).as_posix()}"
                bucket.blob(name).upload_from_filename(path)
        n += 1
    return n


def build() -> None:
    """Update and test every model. Unit tests use made-up rows, so they only run locally."""
    subprocess.run(
        ["dbt", "build", "--target", "bigquery", "--exclude-resource-type", "unit_test"],
        cwd=DBT_DIR,
        check=True,
    )


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    bucket_name = os.environ["BUCKET"]
    client = storage.Client(project=os.environ["GCP_PROJECT"])
    log.info("positions: %d day(s) decoded", decode_positions(client, bucket_name))
    log.info("schedule: %d version(s) decoded", decode_schedules(client, bucket_name))
    build()  # raises if any test fails, so bad data is never published
    n_days = publish.publish(os.environ["GCP_PROJECT"], os.environ["PUBLIC_BUCKET"])
    log.info("dashboard: %d day(s) published", n_days)
    log.info("daily run finished")


if __name__ == "__main__":
    main()
