"""Write the dashboard's data file: hourly sums per line for the most recent complete days.

Called at the end of the daily run (ingest/daily.py), after every dbt test has passed, so
the public file is only ever replaced by checked data. The page is dashboard/index.html.
"""

from __future__ import annotations

import gzip
import json
from collections.abc import Iterable, Mapping
from datetime import UTC, datetime

FILE_NAME = "waits.json"
DAYS = 90  # the longest period the dashboard offers
VALUES = (
    "actual_sum_gap_s",
    "actual_sum_gap_sq_s2",
    "actual_sum_over_10min_s",
    "scheduled_sum_gap_s",
    "scheduled_sum_gap_sq_s2",
    "scheduled_sum_over_10min_s",
)
QUERY = f"""
select route_id, service_day, day_type, start_hour, {", ".join(VALUES)}
from {{table}}
where is_complete_day
order by service_day, route_id, start_hour
"""


def payload(rows: Iterable[Mapping], now: datetime) -> dict:
    """Rows are positional to keep the file small: [day index, line index, hour, *VALUES]."""
    rows = list(rows)
    if not rows:
        raise ValueError("no complete days to publish")
    types = {str(r["service_day"]): r["day_type"] for r in rows}
    days = sorted(types)[-DAYS:]
    routes = sorted({r["route_id"] for r in rows})
    day_index = {d: i for i, d in enumerate(days)}
    route_index = {r: i for i, r in enumerate(routes)}
    return {
        "generated_at": now.astimezone(UTC).isoformat(timespec="seconds"),
        "days": [{"date": d, "type": types[d]} for d in days],
        "routes": routes,
        "values": list(VALUES),
        "rows": [
            [
                day_index[str(r["service_day"])],
                route_index[r["route_id"]],
                int(r["start_hour"]),
                *(int(r[v]) for v in VALUES),
            ]
            for r in rows
            if str(r["service_day"]) in day_index
        ],
    }


def publish(project: str, bucket_name: str) -> int:
    """Query BigQuery and replace the public file. Returns the number of days in it."""
    from google.cloud import bigquery, storage

    query = QUERY.format(table=f"`{project}.cta.mart_rail_wait_hourly`")
    data = payload(bigquery.Client(project=project).query(query).result(), datetime.now(UTC))
    blob = storage.Client(project=project).bucket(bucket_name).blob(FILE_NAME)
    blob.cache_control = "public, max-age=300"
    blob.content_encoding = "gzip"
    body = gzip.compress(json.dumps(data, separators=(",", ":")).encode())
    blob.upload_from_string(body, content_type="application/json")
    return len(data["days"])
