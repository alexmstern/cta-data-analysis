"""Turn saved GTFS schedule zips into Parquet files, one per table and version.

Run:  uv run python -m ingest.decode_schedule [--raw DIR] [--out DIR]

Input:   data/raw/schedule/fetched=YYYYMMDDTHHMMSSZ/google_transit.zip
Output:  data/decoded/schedule/<table>/fetched=YYYYMMDDTHHMMSSZ.parquet

Every column stays text, so leading zeros, times past 24:00:00 and IDs are exactly as CTA
wrote them; dbt does the typing. Only the columns dbt uses are kept. They are listed in
schedule_columns.json, which Terraform also reads to define the BigQuery tables.
"""

from __future__ import annotations

import argparse
import json
import logging
import zipfile
from pathlib import Path

import pyarrow as pa
import pyarrow.csv as pc
import pyarrow.parquet as pq

from ingest.schedule import ZIP_NAME, saved_versions

COLUMNS: dict[str, list[str]] = json.loads(
    Path(__file__).with_name("schedule_columns.json").read_text()
)

log = logging.getLogger("decode_schedule")


def output_paths(out: Path, version: str) -> dict[str, Path]:
    """Table name -> file, for a version folder name like 'fetched=20261230T204946Z'."""
    return {table: out / table / f"{version}.parquet" for table in COLUMNS}


def read_table(z: zipfile.ZipFile, table: str) -> pa.Table:
    """One GTFS file as text columns, empty values as null. Raises if a column is missing."""
    if table == "calendar_dates" and f"{table}.txt" not in z.namelist():  # optional in GTFS
        return pa.schema([(c, pa.string()) for c in COLUMNS[table]]).empty_table()
    with z.open(f"{table}.txt") as fh:
        return pc.read_csv(
            fh,
            parse_options=pc.ParseOptions(newlines_in_values=True),
            convert_options=pc.ConvertOptions(
                include_columns=COLUMNS[table],
                column_types={c: pa.string() for c in COLUMNS[table]},
                null_values=[""],
                strings_can_be_null=True,
            ),
        )


def decode_version(zip_path: Path, out: Path, version: str) -> list[Path]:
    """Write every table of one version. stop_times is last, so its file means 'complete'."""
    written = []
    with zipfile.ZipFile(zip_path) as z:
        paths = output_paths(out, version)
        for table in sorted(COLUMNS, key=lambda t: t == "stop_times"):
            path = paths[table]
            path.parent.mkdir(parents=True, exist_ok=True)
            part = path.with_name(path.name + ".part")
            pq.write_table(read_table(z, table), part, compression="zstd")
            part.replace(path)
            written.append(path)
    log.info("%s: decoded", version)
    return written


def run(raw: Path, out: Path) -> int:
    """Decode versions not decoded yet. Returns how many there were."""
    todo = [v for v in saved_versions(raw) if not output_paths(out, v.name)["stop_times"].exists()]
    for version in todo:
        decode_version(version / ZIP_NAME, out, version.name)
    return len(todo)


def main(argv: list[str] | None = None) -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--raw", type=Path, default=Path("data/raw/schedule"))
    p.add_argument("--out", type=Path, default=Path("data/decoded/schedule"))
    args = p.parse_args(argv)
    log.info("%d new version(s)", run(args.raw, args.out))


if __name__ == "__main__":
    main()
