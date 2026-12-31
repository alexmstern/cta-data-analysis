import io
import zipfile
from datetime import UTC, datetime

import pytest
import requests

from ingest import schedule as s

T1 = datetime(2026, 12, 27, 21, 0, tzinfo=UTC)
T2 = datetime(2026, 12, 28, 21, 0, tzinfo=UTC)


def make_zip(extra: dict[str, str] | None = None, drop: str | None = None) -> bytes:
    files = {name: "header\n" for name in s.REQUIRED} | (extra or {})
    files.pop(drop, None)
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for name, text in files.items():
            z.writestr(name, text)
    return buf.getvalue()


class FakeResponse:
    def __init__(self, body: bytes, status: int = 200):
        self.body, self.status_code = body, status

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def raise_for_status(self):
        if self.status_code >= 400:
            raise requests.HTTPError(str(self.status_code))

    def iter_content(self, chunk_size):
        yield self.body


class FakeSession:
    def __init__(self, response):
        self.response = response

    def get(self, url, **kwargs):
        if isinstance(self.response, Exception):
            raise self.response
        return self.response


def test_first_download_is_saved_unchanged(tmp_path):
    body = make_zip()
    version = s.fetch(FakeSession(FakeResponse(body)), tmp_path, now=T1)
    assert version == tmp_path / "fetched=20261227T210000Z"
    assert (version / s.ZIP_NAME).read_bytes() == body
    assert not list(tmp_path.glob("*.part"))


def test_same_bytes_again_saves_nothing(tmp_path):
    body = make_zip()
    s.fetch(FakeSession(FakeResponse(body)), tmp_path, now=T1)
    assert s.fetch(FakeSession(FakeResponse(body)), tmp_path, now=T2) is None
    assert len(s.saved_versions(tmp_path)) == 1


def test_changed_bytes_save_a_new_version(tmp_path):
    s.fetch(FakeSession(FakeResponse(make_zip())), tmp_path, now=T1)
    changed = make_zip(extra={"calendar.txt": "header\nnew,row\n"})
    s.fetch(FakeSession(FakeResponse(changed)), tmp_path, now=T2)
    assert [v.name for v in s.saved_versions(tmp_path)] == [
        "fetched=20261227T210000Z",
        "fetched=20261228T210000Z",
    ]


def test_zip_missing_a_required_file_is_rejected(tmp_path):
    with pytest.raises(ValueError, match="stop_times.txt"):
        s.fetch(FakeSession(FakeResponse(make_zip(drop="stop_times.txt"))), tmp_path, now=T1)
    assert s.saved_versions(tmp_path) == []
    assert not list(tmp_path.glob("*.part"))


def test_html_error_page_is_rejected(tmp_path):
    with pytest.raises(ValueError, match="not a zip"):
        s.fetch(FakeSession(FakeResponse(b"<html>maintenance</html>")), tmp_path, now=T1)


def test_network_error_raises_and_leaves_nothing(tmp_path):
    with pytest.raises(requests.ConnectionError):
        s.fetch(FakeSession(requests.ConnectionError("down")), tmp_path, now=T1)
    assert list(tmp_path.iterdir()) == []


def test_extract_unzips_and_skips_unsafe_names(tmp_path):
    body = make_zip(extra={"../escape.txt": "x", "sub/dir.txt": "x"})
    version = s.fetch(FakeSession(FakeResponse(body)), tmp_path, now=T1)
    s.extract(version)
    names = sorted(p.name for p in (version / "files").iterdir())
    assert names == sorted(s.REQUIRED)
    assert not (tmp_path / "escape.txt").exists()
    assert not (version / "files.part").exists()


def test_extract_is_rebuilt_after_files_are_deleted(tmp_path):
    version = s.fetch(FakeSession(FakeResponse(make_zip())), tmp_path, now=T1)
    s.extract(version)
    (version / "files" / "stops.txt").unlink()
    (version / "files").rename(version / "gone")  # simulate a clean of derived files
    s.extract(version)
    assert (version / "files" / "stops.txt").exists()


def test_zip_only_saves_the_zip_without_extracting(tmp_path, monkeypatch):
    monkeypatch.setattr(s, "download", lambda session, dest: dest.write_bytes(make_zip()))
    s.main(["--root", str(tmp_path), "--zip-only"])
    [version] = s.saved_versions(tmp_path)
    assert [p.name for p in version.iterdir()] == [s.ZIP_NAME]
    s.main(["--root", str(tmp_path)])  # a normal run later fills in files/
    assert (version / "files" / "stops.txt").exists()


def test_unzip_only_extracts_saved_versions_without_downloading(tmp_path, monkeypatch):
    version = tmp_path / "fetched=20261227T210000Z"
    version.mkdir()
    (version / s.ZIP_NAME).write_bytes(make_zip())
    monkeypatch.setattr(s, "download", lambda *a: pytest.fail("should not download"))
    s.main(["--root", str(tmp_path), "--unzip-only"])
    assert (version / "files" / "stops.txt").exists()
