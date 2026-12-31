import zipfile

import pyarrow as pa
import pyarrow.parquet as pq
import pytest

from ingest import decode_schedule as d
from ingest.schedule import ZIP_NAME

VERSION = "fetched=20261227T210000Z"


def save_zip(root, **replace):
    files = {t: ",".join(cols) + "\n" for t, cols in d.COLUMNS.items()} | replace
    folder = root / VERSION
    folder.mkdir(parents=True)
    with zipfile.ZipFile(folder / ZIP_NAME, "w") as z:
        for table, text in files.items():
            if text is not None:
                z.writestr(f"{table}.txt", text)


def test_values_stay_text_and_blanks_become_null(tmp_path):
    # Extra column, different order, BOM, quoted comma: all seen in GTFS files
    text = (
        "\ufeffstop_name,extra,stop_id,stop_code,stop_desc,"
        "stop_lat,stop_lon,location_type,parent_station\n"
        '"A, B",x,007,,"",41.90,-87.6,0,\n'
    )
    save_zip(tmp_path / "raw", stops=text)
    assert d.run(tmp_path / "raw", tmp_path / "out") == 1
    table = pq.read_table(tmp_path / "out" / "stops" / f"{VERSION}.parquet")
    assert set(table.schema.types) == {pa.string()}
    (row,) = table.to_pylist()
    assert (row["stop_id"], row["stop_name"], row["stop_lat"]) == ("007", "A, B", "41.90")
    assert row["stop_code"] is None and row["stop_desc"] is None and row["parent_station"] is None
    assert "extra" not in row


def test_a_version_is_decoded_once(tmp_path):
    save_zip(tmp_path / "raw")
    assert d.run(tmp_path / "raw", tmp_path / "out") == 1
    assert d.run(tmp_path / "raw", tmp_path / "out") == 0


def test_missing_calendar_dates_gives_an_empty_table(tmp_path):
    save_zip(tmp_path / "raw", calendar_dates=None)
    d.run(tmp_path / "raw", tmp_path / "out")
    table = pq.read_table(tmp_path / "out" / "calendar_dates" / f"{VERSION}.parquet")
    assert table.num_rows == 0 and table.schema.names == d.COLUMNS["calendar_dates"]


def test_missing_column_raises_and_version_is_not_marked_complete(tmp_path):
    save_zip(tmp_path / "raw", trips="trip_id\n1\n")
    with pytest.raises(KeyError):
        d.run(tmp_path / "raw", tmp_path / "out")
    assert not (tmp_path / "out" / "stop_times" / f"{VERSION}.parquet").exists()
