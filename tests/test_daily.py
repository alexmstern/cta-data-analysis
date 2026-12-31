from types import SimpleNamespace

import pytest

from ingest import daily, decode


class FakeBlob:
    def __init__(self, bucket, name):
        self.bucket, self.name, self.metadata = bucket, name, None
        self.size = 10

    def upload_from_filename(self, path):
        assert path.exists()
        self.bucket.blobs[self.name] = self


class FakeBucket:
    def __init__(self):
        self.blobs = {}

    def blob(self, name):
        return FakeBlob(self, name)

    def add(self, name):
        self.blobs[name] = self.blob(name)


class Listing(list):
    prefixes: set = frozenset()


class FakeClient:
    def __init__(self, bucket):
        self._bucket = bucket
        self.listed = []

    def bucket(self, name):
        return self._bucket

    def list_blobs(self, name, prefix, delimiter=None):
        self.listed.append(prefix)
        found = [b for n, b in sorted(self._bucket.blobs.items()) if n.startswith(prefix)]
        if not delimiter:
            return Listing(found)
        result = Listing()
        result.prefixes = {prefix + b.name[len(prefix) :].split("/")[0] + "/" for b in found}
        return result


@pytest.fixture
def cloud(monkeypatch):
    """A fake bucket with five raw days. Records which days get decoded."""
    bucket = FakeBucket()
    for d in range(1, 6):
        bucket.add(f"live/vehicle_positions/date=2027-01-0{d}/2027010{d}T000000Z.pb.gz")
    decoded = []

    def fake_decode(day_dir, out):
        decoded.append(day_dir.name[-2:])
        out.write_bytes(b"parquet")
        return 1, 0

    monkeypatch.setattr(daily.decode, "decode_day", fake_decode)
    monkeypatch.setattr(daily.transfer_manager, "download_many_to_path", lambda *a, **k: [None])
    return SimpleNamespace(bucket=bucket, client=FakeClient(bucket), decoded=decoded)


def test_first_run_decodes_everything_and_second_nothing(cloud):
    assert daily.decode_positions(cloud.client, "b") == 5
    assert daily.decode_positions(cloud.client, "b") == 0
    assert cloud.decoded == ["01", "02", "03", "04", "05"]


def test_only_a_changed_recent_day_is_decoded_again(cloud):
    daily.decode_positions(cloud.client, "b")
    cloud.decoded.clear()
    cloud.bucket.add("live/vehicle_positions/date=2027-01-05/20270105T000030Z.pb.gz")
    assert daily.decode_positions(cloud.client, "b") == 1
    assert cloud.decoded == ["05"]


def test_old_finished_days_are_not_listed_again(cloud):
    daily.decode_positions(cloud.client, "b")
    cloud.client.listed.clear()
    daily.decode_positions(cloud.client, "b")
    assert not any("live" in p and ("01-01" in p or "01-02" in p) for p in cloud.client.listed)


def test_a_failed_download_stops_the_run_before_uploading(cloud, monkeypatch):
    monkeypatch.setattr(
        daily.transfer_manager, "download_many_to_path", lambda *a, **k: [OSError("lost")]
    )
    with pytest.raises(RuntimeError, match="1 downloads failed"):
        daily.decode_positions(cloud.client, "b")
    assert not any(n.startswith("decoded/") for n in cloud.bucket.blobs)


def test_local_and_cloud_fingerprints_match(tmp_path):
    path = tmp_path / "20270101T000000Z.pb.gz"
    path.write_bytes(b"x" * 10)
    assert decode.fingerprint(decode.sizes([path])) == decode.fingerprint({path.name: 10})
