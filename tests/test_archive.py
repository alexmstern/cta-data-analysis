from datetime import UTC, date, datetime
from pathlib import Path

import requests

from ingest import archive as a

FAKE_PARQUET = a.PARQUET_MAGIC + b"some row groups" + a.PARQUET_MAGIC


class FakeResponse:
    def __init__(self, status: int, body: bytes = b""):
        self.status_code = status
        self.body = body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def raise_for_status(self):
        if self.status_code >= 400:
            raise requests.HTTPError(f"{self.status_code}")

    def iter_content(self, chunk_size):
        yield self.body


class FakeSession:
    """Answers from a dict of url -> FakeResponse (or an exception to raise)."""

    def __init__(self, responses: dict):
        self.responses = responses
        self.calls: list[str] = []

    def get(self, url, **kwargs):
        self.calls.append(url)
        r = self.responses.get(url, FakeResponse(404))
        if isinstance(r, Exception):
            raise r
        return r


DAY = date(2026, 12, 15)


def test_url_and_path_mirror_the_archive_layout():
    assert a.day_url(DAY).endswith("/positions/2026/12/2026-12-15.parquet")
    assert a.day_path(Path("root"), DAY) == Path("root/2026/12/2026-12-15.parquet")


def test_days_between_includes_both_ends():
    assert a.days_between(date(2026, 12, 30), date(2027, 1, 2)) == [
        date(2026, 12, 30),
        date(2026, 12, 31),
        date(2027, 1, 1),
        date(2027, 1, 2),
    ]


def test_yesterday_uses_chicago_not_utc():
    # 03:00 UTC on Dec 27 is still 21:00 on Dec 26 in Chicago.
    assert a.yesterday_in_chicago(datetime(2026, 12, 27, 3, tzinfo=UTC)) == date(2026, 12, 25)


def test_download_writes_file_and_leaves_no_part(tmp_path):
    session = FakeSession({a.day_url(DAY): FakeResponse(200, FAKE_PARQUET)})
    assert a.download_day(session, tmp_path, DAY) == "downloaded"
    path = a.day_path(tmp_path, DAY)
    assert path.read_bytes() == FAKE_PARQUET
    assert list(path.parent.iterdir()) == [path]


def test_existing_file_is_skipped_without_a_request(tmp_path):
    path = a.day_path(tmp_path, DAY)
    path.parent.mkdir(parents=True)
    path.write_bytes(b"old")
    session = FakeSession({})
    assert a.download_day(session, tmp_path, DAY) == "skipped"
    assert session.calls == []
    assert path.read_bytes() == b"old"


def test_force_replaces_existing_file(tmp_path):
    path = a.day_path(tmp_path, DAY)
    path.parent.mkdir(parents=True)
    path.write_bytes(b"old")
    session = FakeSession({a.day_url(DAY): FakeResponse(200, FAKE_PARQUET)})
    assert a.download_day(session, tmp_path, DAY, force=True) == "downloaded"
    assert path.read_bytes() == FAKE_PARQUET


def test_404_is_missing_not_failed(tmp_path):
    assert a.download_day(FakeSession({}), tmp_path, DAY) == "missing"
    assert not a.day_path(tmp_path, DAY).exists()


def test_non_parquet_body_is_rejected_and_cleaned_up(tmp_path):
    session = FakeSession({a.day_url(DAY): FakeResponse(200, b"<html>rate limited</html>")})
    assert a.download_day(session, tmp_path, DAY) == "failed"
    assert list(a.day_path(tmp_path, DAY).parent.iterdir()) == []


def test_network_error_keeps_the_old_file(tmp_path):
    # With --force, a failed re-download must not destroy the copy we already have.
    path = a.day_path(tmp_path, DAY)
    path.parent.mkdir(parents=True)
    path.write_bytes(FAKE_PARQUET)
    session = FakeSession({a.day_url(DAY): requests.ConnectionError("down")})
    assert a.download_day(session, tmp_path, DAY, force=True) == "failed"
    assert path.read_bytes() == FAKE_PARQUET
    assert list(path.parent.iterdir()) == [path]


def test_run_sorts_days_into_buckets(tmp_path):
    d1, d2 = date(2026, 12, 15), date(2026, 12, 16)
    session = FakeSession({a.day_url(d1): FakeResponse(200, FAKE_PARQUET)})
    s = a.run(session, tmp_path, [d1, d2])
    assert (s.downloaded, s.missing, s.failed) == ([d1], [d2], [])
