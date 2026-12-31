"""Turn the collector's raw position files into one Parquet file per UTC day.

Run:  uv run python -m ingest.decode [--raw DIR] [--out DIR] [--force]

Input:   data/raw/live/vehicle_positions/date=YYYY-MM-DD/YYYYMMDDTHHMMSSZ.pb.gz
Output:  data/decoded/positions/date=YYYY-MM-DD/positions.parquet

The feed is a full snapshot every 30 seconds, and most vehicles haven't reported again
since the last one. A row is written only when a vehicle's report differs from its report
in the previous snapshot of that day; dbt collapses any repeats that remain.

Output is derived and can always be rebuilt from raw. A day is decoded again when its raw
files have changed (today's grows all day), and skipped otherwise.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import logging
import os
import re
import zlib
from concurrent.futures import ProcessPoolExecutor
from datetime import UTC, datetime
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq
from google.protobuf.message import DecodeError
from google.transit import gtfs_realtime_pb2

# The feed doesn't say which vehicles are trains. These are CTA's rail route_ids.
RAIL_ROUTES = frozenset({"Red", "Blue", "Brn", "G", "Org", "P", "Pink", "Y"})
MAX_BAD_SHARE = 0.01  # more unreadable files than this in a day means something is wrong
MAX_WORKERS = 4  # each holds one day in memory
RAW_NAME = re.compile(r"^\d{8}T\d{6}Z\.pb\.gz$")
FINGERPRINT_KEY = b"raw_files"

SCHEMA = pa.schema(
    [
        ("fetch_ts", pa.int64()),  # when the collector asked, epoch seconds
        ("feed_ts", pa.int64()),  # when CTA built the snapshot
        ("mode", pa.string()),
        ("route_id", pa.string()),
        ("vehicle_id", pa.string()),
        ("label", pa.string()),
        ("trip_id", pa.string()),
        ("start_date", pa.string()),
        ("start_time", pa.string()),
        ("direction_id", pa.int8()),
        ("lat", pa.float64()),
        ("lon", pa.float64()),
        ("bearing", pa.float32()),
        ("vehicle_ts", pa.int64()),  # when the vehicle reported
        ("stop_id", pa.string()),
    ]
)

log = logging.getLogger("decode")


def fetch_time(path: Path) -> int:
    """'20261229T180600Z.pb.gz' -> epoch seconds."""
    stamp = path.name.split(".")[0]
    return int(datetime.strptime(stamp, "%Y%m%dT%H%M%SZ").replace(tzinfo=UTC).timestamp())


def optional(message, field: str):
    """The field's value, or None if CTA didn't send it (protobuf would give 0 or '')."""
    return getattr(message, field) if message.HasField(field) else None


def rows_in(body: bytes, fetch_ts: int) -> list[tuple]:
    """One tuple per vehicle, in SCHEMA order. Raises DecodeError on bad bytes."""
    feed = gtfs_realtime_pb2.FeedMessage()
    feed.ParseFromString(body)
    feed_ts = feed.header.timestamp
    rows = []
    for entity in feed.entity:
        if not entity.HasField("vehicle"):
            continue
        v = entity.vehicle
        trip, position = v.trip, v.position
        route_id = optional(trip, "route_id")
        rows.append(
            (
                fetch_ts,
                feed_ts,
                "rail" if route_id in RAIL_ROUTES else "bus",
                route_id,
                optional(v.vehicle, "id"),
                optional(v.vehicle, "label"),
                optional(trip, "trip_id"),
                optional(trip, "start_date"),
                optional(trip, "start_time"),
                optional(trip, "direction_id"),
                # Sent as 4-byte floats; 6 decimals (10 cm) drops only conversion noise.
                round(position.latitude, 6),
                round(position.longitude, 6),
                optional(position, "bearing"),
                optional(v, "timestamp"),
                optional(v, "stop_id"),
            )
        )
    return rows


def raw_files(day_dir: Path) -> list[Path]:
    """A day's raw files, oldest first (the timestamp format sorts as text)."""
    return sorted(p for p in day_dir.iterdir() if RAW_NAME.match(p.name))


def sizes(files: list[Path]) -> dict[str, int]:
    return {p.name: p.stat().st_size for p in files}


def fingerprint(files: dict[str, int]) -> bytes:
    """From raw file names and sizes. Changes when one is added, removed or resized."""
    listing = "\n".join(f"{name} {size}" for name, size in sorted(files.items()))
    return hashlib.sha256(listing.encode()).hexdigest().encode()


def is_current(out: Path, files: list[Path]) -> bool:
    if not out.exists():
        return False
    metadata = pq.read_schema(out).metadata or {}
    return metadata.get(FINGERPRINT_KEY) == fingerprint(sizes(files))


def decode_day(day_dir: Path, out: Path) -> tuple[int, int]:
    """Decode one day. Returns (rows written, unreadable files skipped).

    Raises ValueError, leaving any existing output alone, if too many files are unreadable.
    """
    files = raw_files(day_dir)
    columns: list[list] = [[] for _ in SCHEMA]
    previous: set[tuple] = set()
    bad = 0
    for path in files:
        try:
            rows = rows_in(gzip.decompress(path.read_bytes()), fetch_time(path))
        except (OSError, EOFError, zlib.error, DecodeError) as e:
            log.warning("%s: unreadable, skipped: %s", path.name, e)
            bad += 1
            continue
        current = set()
        for row in rows:
            report = row[2:]  # everything but the two poll times
            current.add(report)
            if report not in previous:
                for column, value in zip(columns, row, strict=True):
                    column.append(value)
        previous = current
    if bad > MAX_BAD_SHARE * len(files):
        raise ValueError(f"{day_dir.name}: {bad} of {len(files)} files are unreadable")

    schema = SCHEMA.with_metadata({FINGERPRINT_KEY: fingerprint(sizes(files))})
    table = pa.table(
        [pa.array(c, type=f.type) for c, f in zip(columns, SCHEMA, strict=True)], schema=schema
    )
    out.parent.mkdir(parents=True, exist_ok=True)
    part = out.with_name(out.name + ".part")
    pq.write_table(table, part, compression="zstd")
    part.replace(out)  # rename is atomic: out is either the old file or the complete new one
    return table.num_rows, bad


def run(raw: Path, out: Path, force: bool = False) -> int:
    """Decode every day that needs it. Returns how many days failed."""
    todo = []
    for day_dir in sorted(raw.glob("date=*")):
        files = raw_files(day_dir)
        target = out / day_dir.name / "positions.parquet"
        if files and (force or not is_current(target, files)):
            todo.append((day_dir, target))
    if not todo:
        log.info("nothing new to decode")
        return 0

    failed = 0
    workers = min(MAX_WORKERS, len(todo), os.cpu_count() or 1)
    with ProcessPoolExecutor(max_workers=workers) as pool:
        futures = [(day_dir, pool.submit(decode_day, day_dir, target)) for day_dir, target in todo]
        for day_dir, future in futures:
            try:
                n_rows, bad = future.result()
                log.info("%s: %d rows, %d unreadable files", day_dir.name, n_rows, bad)
            except Exception as e:  # one bad day shouldn't stop the others
                log.error("%s: failed: %s", day_dir.name, e)
                failed += 1
    return failed


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--raw", type=Path, default=Path("data/raw/live/vehicle_positions"))
    p.add_argument("--out", type=Path, default=Path("data/decoded/positions"))
    p.add_argument("--force", action="store_true", help="decode days that are up to date too")
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    args = parse_args(argv)
    if not args.raw.is_dir():
        raise SystemExit(f"{args.raw} doesn't exist. Download the raw files first: make data")
    return 1 if run(args.raw, args.out, args.force) else 0


if __name__ == "__main__":
    raise SystemExit(main())
