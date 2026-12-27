import gzip
import json
from pathlib import Path

import requests

from ingest import collector as c


def slot_at(iso: str) -> int:
    from datetime import datetime

    return int(datetime.fromisoformat(iso).timestamp())


def test_due_feeds_follow_the_clock():
    names = lambda s: [f.name for f in c.due_feeds(s)]  # noqa: E731
    assert names(slot_at("2026-12-24T12:00:00+00:00")) == [
        "vehicle_positions",
        "trip_updates",
        "service_alerts",
    ]
    assert names(slot_at("2026-12-24T12:00:30+00:00")) == ["vehicle_positions"]
    assert names(slot_at("2026-12-24T12:01:00+00:00")) == ["vehicle_positions", "trip_updates"]


def test_output_path_uses_utc_date_and_time():
    # 23:59:30 in Chicago on Dec 24 is already Dec 25 in UTC: the folder follows UTC.
    slot = slot_at("2026-12-24T23:59:30-06:00")
    p = c.output_path(Path("root"), c.FEEDS[0], slot)
    assert p == Path("root/vehicle_positions/date=2026-12-25/20261225T055930Z.pb.gz")


def test_write_atomic_leaves_no_temp_file(tmp_path):
    p = tmp_path / "a" / "b.pb.gz"
    c.write_atomic(p, b"hello")
    assert p.read_bytes() == b"hello"
    assert list(p.parent.iterdir()) == [p]


def test_redact_hides_key():
    assert c.redact("GET https://x/y.pb?key=SECRET failed", "SECRET") == (
        "GET https://x/y.pb?key=*** failed"
    )


class FakeResponse:
    def __init__(self, status=200, content=b"\x0a\x01x", ctype="application/x-protobuf"):
        self.status_code, self.content, self.headers = status, content, {"content-type": ctype}


class FakeSession:
    def __init__(self, response=None, error=None):
        self.response, self.error, self.calls = response, error, 0

    def get(self, url, params, timeout):
        self.calls += 1
        if self.error:
            raise self.error
        return self.response


def test_run_slot_saves_exact_bytes_and_logs(tmp_path):
    slot = slot_at("2026-12-24T12:00:30+00:00")  # only vehicle_positions is due
    session = FakeSession(FakeResponse(content=b"raw-bytes"))
    c.run_slot(session, tmp_path, slot, key="K")

    saved = tmp_path / "vehicle_positions/date=2026-12-24/20261224T120030Z.pb.gz"
    assert gzip.decompress(saved.read_bytes()) == b"raw-bytes"
    [line] = (tmp_path / "_attempts/date=2026-12-24.jsonl").read_text().splitlines()
    assert json.loads(line)["ok"] is True


def test_run_slot_skips_existing_file(tmp_path):
    slot = slot_at("2026-12-24T12:00:30+00:00")
    session = FakeSession(FakeResponse())
    c.run_slot(session, tmp_path, slot, key="K")
    c.run_slot(session, tmp_path, slot, key="K")
    assert session.calls == 1


def test_html_error_page_is_not_saved(tmp_path):
    slot = slot_at("2026-12-24T12:00:30+00:00")
    session = FakeSession(FakeResponse(content=b"<html>", ctype="text/html"))
    c.run_slot(session, tmp_path, slot, key="K")
    assert not (tmp_path / "vehicle_positions").exists()
    [line] = (tmp_path / "_attempts/date=2026-12-24.jsonl").read_text().splitlines()
    assert json.loads(line)["ok"] is False


def test_network_error_is_logged_without_key(tmp_path):
    slot = slot_at("2026-12-24T12:00:30+00:00")
    err = requests.ConnectionError("failed for https://x?key=SECRETKEY")
    c.run_slot(FakeSession(error=err), tmp_path, slot, key="SECRETKEY")
    text = (tmp_path / "_attempts/date=2026-12-24.jsonl").read_text()
    assert "SECRETKEY" not in text and '"ok": false' in text


def test_heartbeat_counts_and_resets_on_the_boundary(caplog):
    hb = c.Heartbeat()
    hb.record([{"feed": "vehicle_positions", "ok": True}, {"feed": "trip_updates", "ok": True}])
    hb.record([{"feed": "vehicle_positions", "ok": False}])
    hb.maybe_emit(slot_at("2026-12-24T12:00:30+00:00"))  # not a 10-minute boundary
    assert caplog.records == []

    with caplog.at_level("INFO", logger="collector"):
        hb.maybe_emit(slot_at("2026-12-24T12:10:00+00:00"))
    assert caplog.messages == ["heartbeat vehicle_positions_ok=1 failed=1"]
    assert hb.line() == "heartbeat vehicle_positions_ok=0 failed=0"


def test_heartbeat_reports_zero_when_every_fetch_fails(tmp_path):
    # The case a plain "I'm alive" heartbeat would miss: running, but saving nothing.
    hb = c.Heartbeat()
    err = requests.ConnectionError("down")
    for t in ("12:00:00", "12:00:30"):  # 3 feeds due, then 1
        slot = slot_at(f"2026-12-24T{t}+00:00")
        hb.record(c.run_slot(FakeSession(error=err), tmp_path, slot, "K"))
    assert hb.line() == "heartbeat vehicle_positions_ok=0 failed=4"
