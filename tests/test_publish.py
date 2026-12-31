from datetime import UTC, date, datetime, timedelta

import pytest

from ingest import publish as p

NOW = datetime(2027, 1, 2, 11, 30, tzinfo=UTC)


def row(day: date, route="Red", hour=8, gap=600):
    values = dict.fromkeys(p.VALUES, gap)
    return {
        "service_day": day,
        "route_id": route,
        "day_type": "weekday",
        "start_hour": hour,
        **values,
    }


def test_rows_point_at_their_day_and_line():
    data = p.payload([row(date(2027, 1, 1), "Red"), row(date(2026, 12, 31), "Blue", 9, 5)], NOW)
    assert [d["date"] for d in data["days"]] == ["2026-12-31", "2027-01-01"]
    assert data["routes"] == ["Blue", "Red"]
    assert data["rows"] == [[1, 1, 8] + [600] * 6, [0, 0, 9] + [5] * 6]
    assert data["generated_at"] == "2027-01-02T11:30:00+00:00"


def test_only_the_latest_days_are_kept():
    first = date(2026, 1, 1)
    data = p.payload([row(first + timedelta(days=i)) for i in range(p.DAYS + 5)], NOW)
    assert len(data["days"]) == len(data["rows"]) == p.DAYS
    assert data["days"][0]["date"] == "2026-01-06"
    assert data["rows"][0][0] == 0


def test_nothing_to_publish_raises_instead_of_blanking_the_page():
    with pytest.raises(ValueError, match="no complete days"):
        p.payload([], NOW)
