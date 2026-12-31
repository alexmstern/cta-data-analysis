"""Poll CTA's GTFS Realtime feeds and save each response, unchanged, to disk.

Run:  uv run --env-file .env python -m ingest.collector

Output, all times UTC:
  data/raw/live/<feed>/date=YYYY-MM-DD/YYYYMMDDTHHMMSSZ.pb.gz   one file per successful fetch
  data/raw/live/_attempts/date=YYYY-MM-DD.jsonl                  one line per attempt

The attempts log is how gaps are told apart:
  - an attempt line with ok=false  -> CTA or the network failed
  - no attempt line for a slot     -> the collector itself wasn't running
"""

from __future__ import annotations

import gzip
import json
import logging
import os
import signal
import time
from dataclasses import dataclass
from datetime import UTC, datetime
from pathlib import Path

import requests

BASE_URL = "https://transitdata.transitchicago.com/GtfsRealtime"
SLOT_SECONDS = 30  # the loop wakes on every 30-second boundary of the clock
TIMEOUT_SECONDS = 10
HEARTBEAT_SECONDS = 600  # one summary log line every 10 minutes; alerts watch for these

log = logging.getLogger("collector")


@dataclass(frozen=True)
class Feed:
    name: str  # folder name on disk
    path: str  # file name on CTA's server
    every_seconds: int  # must be a multiple of SLOT_SECONDS


# Positions every 30s, about as often as trains report. Trip updates change more slowly and are
# 7x larger, so every 60s. Alerts rarely change.
FEEDS = (
    Feed("vehicle_positions", "VehiclePositions.pb", 30),
    Feed("trip_updates", "TripUpdates.pb", 60),
    Feed("service_alerts", "ServiceAlerts.pb", 300),
)


def due_feeds(slot: int, feeds: tuple[Feed, ...] = FEEDS) -> list[Feed]:
    """Feeds to fetch in this slot. `slot` is epoch seconds on a 30-second boundary.

    Using the clock (not a counter) means a restart keeps the same schedule.
    """
    return [f for f in feeds if slot % f.every_seconds == 0]


def output_path(root: Path, feed: Feed, slot: int) -> Path:
    t = datetime.fromtimestamp(slot, UTC)
    return root / feed.name / f"date={t:%Y-%m-%d}" / f"{t:%Y%m%dT%H%M%SZ}.pb.gz"


def write_atomic(path: Path, data: bytes) -> None:
    """Write to a temp file, then rename. A crash mid-write never leaves a half file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)  # rename is atomic on the same disk


def redact(text: str, key: str) -> str:
    """requests puts the full URL, key included, in its error messages."""
    return text.replace(key, "***") if key else text


def fetch(session: requests.Session, feed: Feed, key: str) -> tuple[bytes | None, dict]:
    """One request. Returns (body or None, facts for the attempts log). Never raises."""
    started = time.time()
    info: dict = {"feed": feed.name, "ok": False}
    try:
        r = session.get(f"{BASE_URL}/{feed.path}", params={"key": key}, timeout=TIMEOUT_SECONDS)
        info["status"] = r.status_code
        info["bytes"] = len(r.content)
        ctype = r.headers.get("content-type", "")
        # A 200 with an HTML error page would otherwise be saved as if it were data.
        if r.status_code == 200 and "protobuf" in ctype and r.content:
            info["ok"] = True
            return r.content, info
        info["error"] = f"unexpected response: {ctype or 'no content-type'}"
        return None, info
    except requests.RequestException as e:
        info["error"] = redact(f"{type(e).__name__}: {e}", key)
        return None, info
    finally:
        info["seconds"] = round(time.time() - started, 3)


def log_attempt(root: Path, slot: int, info: dict) -> None:
    t = datetime.fromtimestamp(slot, UTC)
    path = root / "_attempts" / f"date={t:%Y-%m-%d}.jsonl"
    path.parent.mkdir(parents=True, exist_ok=True)
    line = {"slot": t.isoformat(), "fetched_at": datetime.now(UTC).isoformat(), **info}
    with path.open("a") as fh:
        fh.write(json.dumps(line) + "\n")


def run_slot(session: requests.Session, root: Path, slot: int, key: str) -> list[dict]:
    """Fetch every feed due in this slot. Returns one attempts-log entry per fetch made."""
    attempts = []
    for feed in due_feeds(slot):
        path = output_path(root, feed, slot)
        if path.exists():  # restarted within the same slot: don't fetch twice
            continue
        body, info = fetch(session, feed, key)
        if body is not None:
            write_atomic(path, gzip.compress(body))  # lossless: gunzip gives CTA's exact bytes
        else:
            log.warning("%s failed: %s", feed.name, info.get("error") or info.get("status"))
        log_attempt(root, slot, info)
        attempts.append(info)
    return attempts


class Heartbeat:
    """Counts fetch results and logs a summary on every HEARTBEAT_SECONDS boundary.

    The alert in infra/monitoring.tf needs vehicle_positions_ok above 0, so it fires
    when the collector is dead and also when it runs but every fetch fails.
    """

    def __init__(self) -> None:
        self.positions_ok = 0
        self.failed = 0

    def record(self, attempts: list[dict]) -> None:
        for a in attempts:
            if not a["ok"]:
                self.failed += 1
            elif a["feed"] == "vehicle_positions":
                self.positions_ok += 1

    def line(self) -> str:
        return f"heartbeat vehicle_positions_ok={self.positions_ok} failed={self.failed}"

    def maybe_emit(self, slot: int) -> None:
        if slot % HEARTBEAT_SECONDS == 0:
            log.info(self.line())
            self.positions_ok = self.failed = 0


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    key = os.environ.get("CTA_GTFS_RT_KEY", "")
    if not key:
        raise SystemExit("CTA_GTFS_RT_KEY is not set. Run with: uv run --env-file .env ...")
    root = Path(os.environ.get("COLLECTOR_ROOT", "data/raw/live"))

    # Docker and Ctrl-C both ask to stop with a signal. Finish the current slot, then exit.
    stopping = False

    def stop(signum, _frame):
        nonlocal stopping
        log.info("signal %s received, stopping after this slot", signum)
        stopping = True

    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGINT, stop)

    log.info("collector started, writing to %s", root)
    heartbeat = Heartbeat()
    with requests.Session() as session:  # reuses one connection instead of reconnecting
        while not stopping:
            now = time.time()
            next_slot = (int(now) // SLOT_SECONDS + 1) * SLOT_SECONDS
            # Sleep in short steps so a stop signal is noticed quickly.
            while not stopping and time.time() < next_slot:
                time.sleep(min(1.0, next_slot - time.time()))
            if not stopping:
                heartbeat.record(run_slot(session, root, next_slot, key))
                heartbeat.maybe_emit(next_slot)
    log.info("collector stopped")


if __name__ == "__main__":
    main()
