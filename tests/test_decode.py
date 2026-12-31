import gzip
from pathlib import Path

import pyarrow.parquet as pq
import pytest
from google.transit import gtfs_realtime_pb2

from ingest import decode as d

T0 = 1798567560  # 2026-12-29T18:06:00Z


def snapshot(*vehicles: dict, feed_ts: int = T0 - 4) -> bytes:
    feed = gtfs_realtime_pb2.FeedMessage()
    feed.header.gtfs_realtime_version = "2.0"
    feed.header.timestamp = feed_ts
    for spec in vehicles:
        e = feed.entity.add()
        e.id = spec["id"]
        v = e.vehicle
        v.vehicle.id = spec["id"]
        v.trip.route_id = spec["route"]
        v.trip.trip_id = "t1"
        v.trip.start_date = "20261229"
        v.trip.start_time = "24:08:00"
        v.position.latitude = 41.9835091
        v.position.longitude = -87.8593903
        v.timestamp = spec["ts"]
        if "stop" in spec:
            v.stop_id = spec["stop"]
            v.trip.direction_id = 0
    return feed.SerializeToString()


TRAIN = {"id": "204", "route": "Blue", "ts": T0 - 5, "stop": "30171"}
BUS = {"id": "1015", "route": "66", "ts": T0 - 40}


@pytest.fixture
def day(tmp_path: Path) -> Path:
    path = tmp_path / "raw" / "date=2026-12-29"
    path.mkdir(parents=True)
    return path


def save(day: Path, clock: str, body: bytes) -> Path:
    path = day / f"20261229T{clock}Z.pb.gz"
    path.write_bytes(gzip.compress(body))
    return path


def read(out: Path) -> list[dict]:
    return pq.read_table(out).to_pylist()


def test_fetch_time_reads_the_name_as_utc():
    assert d.fetch_time(Path("20261229T180600Z.pb.gz")) == T0


def test_train_fields():
    (row,) = d.rows_in(snapshot(TRAIN), T0)
    got = dict(zip(d.SCHEMA.names, row, strict=True))
    assert got["mode"] == "rail"
    assert (got["fetch_ts"], got["feed_ts"], got["vehicle_ts"]) == (T0, T0 - 4, T0 - 5)
    assert (got["stop_id"], got["start_time"]) == ("30171", "24:08:00")
    assert (got["lat"], got["lon"]) == (41.983509, -87.85939)


def test_direction_zero_is_kept_and_missing_fields_are_null():
    train, bus = d.rows_in(snapshot(TRAIN, BUS), T0)
    direction = d.SCHEMA.get_field_index("direction_id")
    stop = d.SCHEMA.get_field_index("stop_id")
    assert train[direction] == 0
    assert bus[direction] is None and bus[stop] is None
    assert bus[d.SCHEMA.get_field_index("mode")] == "bus"


def test_unchanged_reports_are_written_once(day, tmp_path):
    save(day, "180600", snapshot(TRAIN, BUS))
    save(day, "180630", snapshot({**TRAIN, "ts": T0 + 25}, BUS, feed_ts=T0 + 26))
    out = tmp_path / "out.parquet"
    assert d.decode_day(day, out) == (3, 0)
    assert [(r["vehicle_id"], r["fetch_ts"]) for r in read(out)] == [
        ("204", T0),
        ("1015", T0),
        ("204", T0 + 30),
    ]


def test_too_many_unreadable_files_fails_and_keeps_old_output(day, tmp_path):
    out = tmp_path / "out.parquet"
    out.write_bytes(b"old")
    save(day, "180600", snapshot(TRAIN))
    (day / "20261229T180630Z.pb.gz").write_bytes(b"not gzip")
    with pytest.raises(ValueError, match="1 of 2"):
        d.decode_day(day, out)
    assert out.read_bytes() == b"old"


def test_a_few_unreadable_files_are_skipped(day, tmp_path, monkeypatch):
    monkeypatch.setattr(d, "MAX_BAD_SHARE", 0.5)
    truncated = save(day, "180600", snapshot(TRAIN))
    truncated.write_bytes(truncated.read_bytes()[:-12])
    save(day, "180630", snapshot(BUS))
    assert d.decode_day(day, tmp_path / "out.parquet") == (1, 1)


def test_day_is_decoded_again_only_when_raw_files_change(day, tmp_path):
    out = tmp_path / "out"
    target = out / "date=2026-12-29" / "positions.parquet"
    save(day, "180600", snapshot(TRAIN))
    assert d.run(day.parent, out) == 0
    assert d.is_current(target, d.raw_files(day))

    save(day, "180630", snapshot(BUS))
    (day / "20261229T180700Z.pb.gz.tmp").write_bytes(b"half written")  # ignored
    assert not d.is_current(target, d.raw_files(day))
    assert d.run(day.parent, out) == 0
    assert len(read(target)) == 2


def test_run_counts_failed_days(day, tmp_path):
    (day / "20261229T180600Z.pb.gz").write_bytes(b"junk")
    assert d.run(day.parent, tmp_path / "out") == 1
