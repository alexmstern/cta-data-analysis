# How long do you really wait for the L?

[![checks](https://github.com/alexmstern/cta-data-analysis/actions/workflows/checks.yml/badge.svg)](https://github.com/alexmstern/cta-data-analysis/actions/workflows/checks.yml)

**On weekdays in December 2026, riders on Chicago's L waited about 30% longer than the schedule promised: 5.2 minutes on average instead of 4.0.** I took train positions recorded every 30 seconds, worked out when each train passed each station, and compared the gaps between trains with the timetable.

![Average wait by line, scheduled and actual](docs/img/wait_by_line.png)

*Average wait on 12 weekdays, December 11 to 29, 2026, from 6am to 10pm.*

- **Long waits are much more common than they should be.** 11% of riders waited over 10 minutes. If trains had run to schedule, it would have been 1.6%.
- **Uneven spacing is the bigger part.** It accounts for about 60% of the extra wait, and having fewer trains than planned for the rest. The two are linked, since a cancelled train also leaves an uneven gap.
- **The evening rush is worst**, adding about 1.5 minutes between 4 and 6pm.

Here is what uneven spacing looks like on an ordinary afternoon. Each dot is a train.

![Scheduled and actual trains at Racine, one dot per train](docs/img/one_station.png)

*Blue Line trains toward Forest Park at Racine, December 21, 2026. 27 were scheduled and 23 came. I picked this day and station because they were closest to the line's average, not because they were bad.*

The extra wait is there all day, but it peaks in the evening rush.

![Extra wait by hour of the day](docs/img/extra_wait_by_hour.png)

*All measured lines, same 12 weekdays.*

## How it works

```mermaid
flowchart LR
    subgraph data["Data"]
        direction TB
        positions["<b>Train positions</b><br/>public archive"]
        schedule["<b>Schedule</b><br/>from CTA"]
        live["<b>Live feeds</b><br/>my cloud collector,<br/>to check results"]
    end

    subgraph model["dbt + DuckDB"]
        direction TB
        clean["Clean"] --> match["Match to schedule"]
        match --> passes["Time each station"]
        passes --> waits["Measure waits"]
    end

    charts(["<b>Charts</b>"])

    data ==> model ==> charts

    classDef source fill:#dbeafe,stroke:#257de0,color:#0e3d7e
    classDef cloud fill:#ede9fe,stroke:#6a4ce2,color:#3b2a8c
    classDef step fill:#f8fafc,stroke:#94a3b8,color:#191919
    classDef result fill:#f47230,stroke:#c2541a,color:#191919
    class positions,schedule source
    class live cloud
    class clean,match,passes,waits step
    class charts result
    style data fill:transparent,stroke:#94a3b8
    style model fill:transparent,stroke:#94a3b8
```

| Folder | What's in it |
|---|---|
| `ingest/` | Python scripts that download the data, and the collector that saves CTA's live feeds |
| `dbt/` | SQL models that turn raw positions into waits, with 77 tests |
| `infra/` | Terraform for the collector: a small VM, a storage bucket and email alerts |
| `charts/` | Draws the charts above |

So far the analysis uses the public archive for positions. My collector started on December 24 and also saves CTA's arrival predictions, cancellations and alerts, which I used to check the results.

### Measuring the wait

Someone who turns up at a random moment is more likely to land in a long gap than a short one. So the average wait isn't half the average gap; it's `sum(gap²) / (2 × sum(gap))`. Trains 2 and 18 minutes apart mean an average wait of 8.2 minutes. The same number of trains spaced 10 minutes apart mean 5.

### Problems I had to solve

- **Bus trip IDs change format without warning.** On December 20 and 25, joining to the schedule on trip ID matched 7% and 0% of buses, as if almost none had run. Matching on a second ID, route and date brings that to 97% and 99.6%, and a test now fails if any day drops below 95%.
- **The feed can freeze while looking healthy.** On December 8 nearly every request succeeded, but for about eight hours almost no new bus positions came through. I measure how long each feed goes without new data and skip hours with a gap of over 5 minutes.
- **Trains slip past stations between updates.** Up to a fifth of station passes on a line are never seen directly, and each would look like a missing train. I estimate those from the stations on either side.

## How far to trust it

- **Day-to-day variation:** the 1.2 extra minutes has a 95% range of 1.1 to 1.3, from resampling the 12 weekdays.
- **Station times:** close to CTA's own last-minute predictions. Over one hour on December 29, half were between 35 seconds earlier and 8 seconds later.
- **Missing trains are mostly real cancellations.** Of 75 scheduled trains that never appeared between 7am and 4pm on December 29, CTA had marked 56 as cancelled.
- **Gaps in the data:** if every train I saw also made the stops I couldn't see, the extra wait would be 1.1 minutes instead of 1.2. The Purple Line changes most, from 1.7 to 1.3, so I wouldn't call it the worst line.

**What this doesn't cover:**

- It's 12 weekdays in one December, not the CTA in general.
- Every station and time of day counts equally, because I didn't use ridership data.
- It assumes people don't time their arrival to the schedule.
- It leaves out weekends (apparent track work on two of three), Christmas Day, the Yellow Line, and stations next to the end of a line, which the data can't show reliably.
- Buses are cleaned and matched to the schedule, but I haven't measured their waits yet.

## Run it yourself

You need [uv](https://docs.astral.sh/uv/) and about 5 GB of disk space.

```
git clone https://github.com/alexmstern/cta-data-analysis.git
cd cta-data-analysis
make          # download the data, build the models, run the tests
make charts   # redraw the charts
```

No API key is needed. `make` downloads every day in the archive so far, so your numbers will include newer days than mine. CTA only publishes its current schedule, so once it stops covering December 2026, these exact results can't be rebuilt from public data alone.

## Credits

- Vehicle positions come from Sam Ehrlich's [cta-realtime-archive](https://github.com/SamEhrlich/cta-realtime-archive).
- Data provided by the Chicago Transit Authority. This project isn't affiliated with or endorsed by CTA.

The code is available under the [MIT License](LICENSE).
