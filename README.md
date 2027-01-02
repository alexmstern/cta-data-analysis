# CTA rail wait times pipeline

[![checks](https://github.com/alexmstern/cta-data-analysis/actions/workflows/checks.yml/badge.svg)](https://github.com/alexmstern/cta-data-analysis/actions/workflows/checks.yml)

How long do riders on Chicago's L actually wait, compared with what the schedule promises? This pipeline records every train's position around the clock, works out when each train passed each station, and measures the wait by line, day and hour.

**[See the dashboard](https://alexstern.io/cta-data-analysis/)**, updated every morning.

## How it works

```mermaid
flowchart LR
    cta["<b>CTA feeds</b><br/>positions, predictions,<br/>alerts, schedule"]

    subgraph gcp["Google Cloud"]
        direction TB
        collector["<b>Collector</b><br/>small VM, always on"] --> bucket["<b>Raw files</b><br/>storage bucket"]
        bucket --> decode["<b>Decode</b><br/>daily job, raw to Parquet"]
        decode --> dbt["<b>dbt + BigQuery</b><br/>same job: match, time, measure"]
    end

    page(["<b>Dashboard</b>"])

    cta ==> gcp ==> page
```

1. **Collect.** A small VM saves CTA's vehicle positions every 30 seconds, arrival predictions every minute and service alerts every 5 minutes, exactly as received. It also saves each new version of the schedule. Email alerts fire if collection or copying to the bucket stops.
2. **Decode.** `ingest/decode.py` turns each day's position files into one Parquet file, keeping only reports that changed. Only days with new raw files are decoded again.
3. **Model.** dbt cleans the positions, matches trips to the schedule, times each train at each station and measures the gaps between trains. In BigQuery each run rebuilds only the last few days, and catches up by itself after an outage.
4. **Publish.** If every test passes, the job writes the last 90 complete days to a small public file, which the dashboard loads.

The same models run on DuckDB on a laptop, where every table is rebuilt in full. That makes development free and gives something to check the cloud results against.

| Folder | What's in it |
|---|---|
| `ingest/` | The collector, the schedule downloader, the decoders and the daily job |
| `dbt/` | SQL models that turn raw positions into waits, and their tests |
| `dashboard/` | The web page, a single HTML file |
| `infra/` | Terraform for the VM, bucket, BigQuery, daily job and email alerts |

The results are in three tables:

- `mart_rail_wait_daily`: one row per line and day, with how much of the day had good data
- `mart_rail_wait_hourly`: the sums behind the average, by line, date and hour, for the dashboard
- `mart_rail_wait_by_line_hour`: one row per line, hour and weekday or weekend

## Measuring the wait

Someone who turns up at a random moment is more likely to land in a long gap than a short one. So the average wait isn't half the average gap; it's `sum(gap²) / (2 × sum(gap))`. Trains 2 and 18 minutes apart mean an average wait of 8.2 minutes. The same number of trains spaced 10 minutes apart mean 5.

The extra wait over the schedule splits into two parts: fewer trains than planned, and uneven spacing.

## Problems it handles

- **Bus trip IDs change format without warning.** On December 25, joining to the schedule on trip ID matched no buses, as if none had run. Matching on a second ID, route and date fixes that, and a test fails if any finished day drops below 95%.
- **The feed can freeze while looking healthy.** Requests succeed but return the same old positions. The pipeline measures how long each feed goes without new data and skips hours with a gap of over 5 minutes.
- **Trains slip past stations between updates.** Each unseen pass would look like a missing train, so those times are estimated from the stations on either side.
- **Some days are only partly recorded.** Actual and scheduled waits cover the same dates and hours, and each day is marked complete or not.

## What it doesn't cover

- Waits are measured from 6am to 10pm. Every station and time of day counts equally, because there's no ridership data.
- It assumes people don't time their arrival to the schedule.
- It leaves out the Yellow Line and stations next to the end of a line, which the positions can't show reliably, and days when trains didn't run to the published schedule, such as December 25, 2026 and January 1, 2027. Those are detected automatically and reported by email.
- Weekend track work isn't identified, so a weekend can look worse than the service riders were told to expect.
- Buses are cleaned and matched to the schedule, but their waits aren't measured yet.

## Running it

You need [uv](https://docs.astral.sh/uv/), the [gcloud CLI](https://cloud.google.com/sdk/docs/install) and Terraform, signed in to the Google Cloud project that holds the bucket.

```
make                   # copy new files, decode them, build the models in DuckDB, run the tests
make check             # lint and unit tests
make deploy-pipeline   # deploy the daily job by hand; pushing to main does it too
make run-pipeline      # start the daily job now
```

## Credits

Data provided by the Chicago Transit Authority. This project isn't affiliated with or endorsed by CTA.

The code is available under the [MIT License](LICENSE).
