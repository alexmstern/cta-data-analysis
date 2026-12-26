-- Exploring the archive: Dec 15 and 16

create or replace view p as
select
    *,
    regexp_extract(filename, '(\d{4}-\d{2}-\d{2})', 1) as file_day
from read_parquet('data/raw/positions/2026/12/*.parquet', filename = true);


-- 1. One route 66 bus, 8:00-8:15am Chicago time on Dec 15
--    How often does it report? How old is each report when polled? Anything odd?
with bus as (
    -- the bus with the most reports in the window, so it was actually moving
    select vehicle_id
    from p
    where route_id = '66'
      and file_day = '2026-12-15'
      and vehicle_ts between epoch(timestamptz '2026-12-15 08:00:00 America/Chicago')
                         and epoch(timestamptz '2026-12-15 08:15:00 America/Chicago')
    group by vehicle_id
    order by count(distinct vehicle_ts) desc, vehicle_id
    limit 1
)
select
    vehicle_id,
    strftime(to_timestamp(fetch_ts) at time zone 'America/Chicago', '%H:%M:%S') as fetched,
    strftime(to_timestamp(vehicle_ts) at time zone 'America/Chicago', '%H:%M:%S') as reported,
    fetch_ts - vehicle_ts as age_s,
    vehicle_ts - lag(vehicle_ts) over (order by fetch_ts) as since_prev_report_s,
    lat,
    lon,
    trip_id
from p
where vehicle_id = (select vehicle_id from bus)
  and route_id = '66'
  and vehicle_ts between epoch(timestamptz '2026-12-15 08:00:00 America/Chicago')
                     and epoch(timestamptz '2026-12-15 08:15:00 America/Chicago')
order by fetch_ts;


-- 2. Report age (fetch_ts - vehicle_ts) across everything, by mode
--    Does "bus reports are about 45s old" hold? What about rail? Any strange values?
select
    mode,
    count(*) as n_rows,
    min(fetch_ts - vehicle_ts) as min_s,
    quantile_cont(fetch_ts - vehicle_ts, 0.05) as p05_s,
    quantile_cont(fetch_ts - vehicle_ts, 0.50) as median_s,
    quantile_cont(fetch_ts - vehicle_ts, 0.95) as p95_s,
    max(fetch_ts - vehicle_ts) as max_s
from p
group by mode;


-- 3. Duplicates: rows sharing (mode, route_id, vehicle_id, vehicle_ts)
--    How many? Which mode?
select
    mode,
    count(*) as n_rows,
    count(distinct (route_id, vehicle_id, vehicle_ts)) as n_distinct_reports,
    count(*) - count(distinct (route_id, vehicle_id, vehicle_ts)) as n_extra_rows
from p
group by mode;


-- 4. Within a duplicate group, do the copies differ in anything besides fetch_ts?
select
    mode,
    count(*) as n_groups,
    max(n) as max_copies,
    count(*) filter (where n_positions > 1) as groups_with_different_position,
    count(*) filter (where n_trips > 1) as groups_with_different_trip
from (
    select
        mode, route_id, vehicle_id, vehicle_ts,
        count(*) as n,
        count(distinct (lat, lon)) as n_positions,
        count(distinct trip_id) as n_trips
    from p
    group by all
    having count(*) > 1
)
group by mode;


-- 5. Taking each vehicle's rows in fetch order: does vehicle_ts ever go backwards?
select
    mode,
    count(*) filter (where vehicle_ts < prev_vehicle_ts) as n_went_backwards,
    count(*) filter (where vehicle_ts = prev_vehicle_ts) as n_same_as_prev,
    count(*) as n_rows
from (
    select
        mode,
        vehicle_ts,
        lag(vehicle_ts) over (partition by mode, route_id, vehicle_id, file_day order by fetch_ts)
            as prev_vehicle_ts
    from p
)
group by mode;


-- 6. Polls per day. A full day is 2,880 polls (every 30s).
--    Do bus and rail appear in the same number of polls? If not, why might that be?
select
    file_day,
    count(distinct fetch_ts) as polls_any,
    count(distinct fetch_ts) filter (where mode = 'bus') as polls_with_bus,
    count(distinct fetch_ts) filter (where mode = 'rail') as polls_with_rail
from p
group by file_day
order by file_day;


-- 7. Gaps between polls longer than 30s
select
    file_day,
    strftime(to_timestamp(prev_fetch) at time zone 'America/Chicago', '%H:%M:%S') as gap_starts,
    fetch_ts - prev_fetch as gap_s
from (
    select
        file_day,
        fetch_ts,
        lag(fetch_ts) over (partition by file_day order by fetch_ts) as prev_fetch
    from (select distinct file_day, fetch_ts from p)
)
where fetch_ts - prev_fetch > 30
order by gap_s desc;


-- 8. Which columns are empty for which mode?
select
    mode,
    count(*) - count(stop_id) as null_stop_id,
    count(*) - count(direction_id) as null_direction_id,
    count(*) - count(bearing) as null_bearing,
    count(*) - count(label) as null_label,
    count(*) - count(trip_id) as null_trip_id
from p
group by mode;


-- 9. Service date (start_date) vs. the file's calendar day
select file_day, start_date, count(*) as n_rows
from p
group by all
order by all;


-- 10. Trip start times past midnight (GTFS allows times like 25:30:00)
select
    mode,
    count(*) filter (where start_time >= '24:00:00') as n_after_midnight,
    max(start_time) as latest_start_time
from p
group by mode;


-- 11. Coordinates: anything outside the Chicago area?
select
    mode,
    min(lat) as min_lat, max(lat) as max_lat,
    min(lon) as min_lon, max(lon) as max_lon,
    count(*) filter (where lat not between 41.5 and 42.2 or lon not between -88.2 and -87.4)
        as n_outside_chicago
from p
group by mode;
