"""Download daily position files from github.com/SamEhrlich/cta-realtime-archive.

Run:  uv run python -m ingest.archive [--start YYYY-MM-DD] [--end YYYY-MM-DD] [--force]

Output mirrors the archive's own layout, which the dbt source globs:
  data/raw/positions/YYYY/MM/YYYY-MM-DD.parquet   one file per America/Chicago day

Days already on disk are skipped unless --force. A day the archive doesn't have (404)
is logged and counted, not treated as an error: today's file isn't published until the
day ends, and the archive could stop. Any other failure makes the exit code non-zero.
"""

from __future__ import annotations

import argparse
import logging
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from pathlib import Path
from zoneinfo import ZoneInfo

import requests

BASE_URL = "https://raw.githubusercontent.com/SamEhrlich/cta-realtime-archive/main/positions"
FIRST_DAY = date(2026, 12, 4)
TIMEOUT_SECONDS = 60
CHICAGO = ZoneInfo("America/Chicago")
PARQUET_MAGIC = b"PAR1"  # every Parquet file starts and ends with these 4 bytes

log = logging.getLogger("archive")


def day_url(day: date) -> str:
    return f"{BASE_URL}/{day:%Y/%m}/{day:%Y-%m-%d}.parquet"


def day_path(root: Path, day: date) -> Path:
    return root / f"{day:%Y}" / f"{day:%m}" / f"{day:%Y-%m-%d}.parquet"


def days_between(start: date, end: date) -> list[date]:
    """Every day from start to end, both included."""
    return [start + timedelta(days=i) for i in range((end - start).days + 1)]


def yesterday_in_chicago(now: datetime | None = None) -> date:
    """Files are per Chicago day, so 'yesterday' means Chicago's, not UTC's."""
    now = now or datetime.now(CHICAGO)
    return now.astimezone(CHICAGO).date() - timedelta(days=1)


def looks_like_parquet(path: Path) -> bool:
    """Cheap guard against saving an HTML error page or a truncated download."""
    size = path.stat().st_size
    if size < 8:
        return False
    with path.open("rb") as fh:
        head = fh.read(4)
        fh.seek(-4, 2)  # 2 = from the end of the file
        tail = fh.read(4)
    return head == PARQUET_MAGIC and tail == PARQUET_MAGIC


@dataclass
class Summary:
    downloaded: list[date] = field(default_factory=list)
    skipped: list[date] = field(default_factory=list)
    missing: list[date] = field(default_factory=list)  # 404: archive doesn't have it
    failed: list[date] = field(default_factory=list)  # anything else


def download_day(session: requests.Session, root: Path, day: date, force: bool = False) -> str:
    """Fetch one day. Returns 'downloaded', 'skipped', 'missing' or 'failed'. Never raises."""
    path = day_path(root, day)
    if path.exists() and not force:
        return "skipped"

    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(path.name + ".part")
    try:
        with session.get(day_url(day), stream=True, timeout=TIMEOUT_SECONDS) as r:
            if r.status_code == 404:
                log.warning("%s: not in the archive (404)", day)
                return "missing"
            r.raise_for_status()
            with part.open("wb") as fh:
                for chunk in r.iter_content(chunk_size=1 << 20):  # 1 MiB at a time
                    fh.write(chunk)
        if not looks_like_parquet(part):
            log.error("%s: response is not a Parquet file", day)
            part.unlink()
            return "failed"
        part.replace(path)  # rename is atomic: path is either absent or complete
        log.info("%s: downloaded %d bytes", day, path.stat().st_size)
        return "downloaded"
    except requests.RequestException as e:
        log.error("%s: %s: %s", day, type(e).__name__, e)
        part.unlink(missing_ok=True)
        return "failed"


def run(session: requests.Session, root: Path, days: list[date], force: bool = False) -> Summary:
    summary = Summary()
    for day in days:
        getattr(summary, download_day(session, root, day, force)).append(day)
    return summary


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--start", type=date.fromisoformat, default=FIRST_DAY)
    p.add_argument("--end", type=date.fromisoformat, default=None, help="default: yesterday")
    p.add_argument("--force", action="store_true", help="re-download days already on disk")
    p.add_argument("--root", type=Path, default=Path("data/raw/positions"))
    return p.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    args = parse_args(argv)
    end = args.end or yesterday_in_chicago()
    if end < args.start:
        raise SystemExit(f"--end {end} is before --start {args.start}")

    with requests.Session() as session:
        s = run(session, args.root, days_between(args.start, end), args.force)

    log.info(
        "done: %d downloaded, %d skipped, %d missing, %d failed",
        len(s.downloaded),
        len(s.skipped),
        len(s.missing),
        len(s.failed),
    )
    for name in ("missing", "failed"):
        if days := getattr(s, name):
            log.info("%s: %s", name, ", ".join(map(str, days)))
    return 1 if s.failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
