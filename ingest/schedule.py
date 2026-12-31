"""Save each version of CTA's GTFS schedule (google_transit.zip).

Run:  uv run python -m ingest.schedule [--root DIR]

Output:
  data/raw/schedule/fetched=YYYYMMDDTHHMMSSZ/google_transit.zip   CTA's bytes, unchanged

CTA only serves the current version and the feed has no version id, so a version is
identified by the zip's SHA-256. A download is kept only if its hash differs from the
most recent saved zip: running this daily saves a new folder only when CTA publishes a
change. Which version applies to which day is decided in dbt, from each version's
calendar, not from the fetch time.
"""

from __future__ import annotations

import argparse
import hashlib
import logging
import zipfile
from datetime import UTC, datetime
from pathlib import Path

import requests

URL = "https://www.transitchicago.com/downloads/sch_data/google_transit.zip"
TIMEOUT_SECONDS = 120
ZIP_NAME = "google_transit.zip"
# Files dbt can't work without. A zip missing any of them is rejected.
REQUIRED = {"stops.txt", "routes.txt", "trips.txt", "stop_times.txt", "calendar.txt"}

log = logging.getLogger("schedule")


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def saved_versions(root: Path) -> list[Path]:
    """Saved version folders, oldest first. The timestamp format sorts as text."""
    return sorted(p for p in root.glob("fetched=*") if (p / ZIP_NAME).exists())


def check_zip(path: Path) -> str | None:
    """Returns a reason the file isn't a usable GTFS zip, or None if it is."""
    if not zipfile.is_zipfile(path):
        return "not a zip file"
    with zipfile.ZipFile(path) as z:
        missing = REQUIRED - set(z.namelist())
    return f"missing {sorted(missing)}" if missing else None


def download(session: requests.Session, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    with session.get(URL, stream=True, timeout=TIMEOUT_SECONDS) as r:
        r.raise_for_status()
        with dest.open("wb") as fh:
            for chunk in r.iter_content(chunk_size=1 << 20):
                fh.write(chunk)


def fetch(session: requests.Session, root: Path, now: datetime | None = None) -> Path | None:
    """Download the current zip. Returns the new version folder, or None if unchanged.

    Raises on network errors or a bad zip, so the caller (and make) sees the failure.
    """
    now = now or datetime.now(UTC)
    part = root / f"{ZIP_NAME}.part"
    try:
        download(session, part)
        if reason := check_zip(part):
            raise ValueError(f"downloaded file rejected: {reason}")
        new_hash = sha256(part)
        versions = saved_versions(root)
        if versions and sha256(versions[-1] / ZIP_NAME) == new_hash:
            log.info("unchanged since %s (sha256 %s)", versions[-1].name, new_hash[:12])
            return None
        version = root / f"fetched={now:%Y%m%dT%H%M%SZ}"
        version.mkdir()
        part.replace(version / ZIP_NAME)  # atomic: the zip is either absent or complete
        log.info("new version %s (sha256 %s)", version.name, new_hash[:12])
        return version
    finally:
        part.unlink(missing_ok=True)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--root", type=Path, default=Path("data/raw/schedule"))
    p.add_argument("--zip-only", action="store_true", help="no effect; the VM's script passes it")
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    args = parse_args(argv)
    root = args.root
    with requests.Session() as session:
        fetch(session, root)
    log.info("%d version(s) on disk", len(saved_versions(root)))


if __name__ == "__main__":
    main()
