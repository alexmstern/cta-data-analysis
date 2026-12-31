-- Grain: one row per vehicle report (mode, route_id, vehicle_id, reported_at).
-- Collapses duplicate copies of a report. Positions outside Chicago are flagged, not removed.
-- A service date starts after midnight UTC, so its reports are never in an earlier UTC file:
-- to rebuild from a date on, it's enough to read files from that date on.

{{ by_date('service_date', ['mode', 'route_id']) }}
{% set first = rebuild_from('service_date') %}

with source as (

    select *, {{ source_filename() }} as source_file
    from {{ source('collector', 'positions') }}
    where {{ since('date', first) }}

),

renamed as (

    select
        mode,
        route_id,
        vehicle_id,
        label as vehicle_label,
        trip_id,
        {{ yyyymmdd_to_date('start_date') }} as service_date,
        start_time,  -- kept as text: GTFS allows values past 24:00:00
        direction_id,
        stop_id,
        lat,
        lon,
        bearing,
        vehicle_ts,
        fetch_ts,
        {{ epoch_to_timestamp('vehicle_ts') }} as reported_at,
        {{ epoch_to_timestamp('fetch_ts') }} as fetched_at,
        {{ epoch_to_timestamp('feed_ts') }} as feed_at,
        source_file
    from source

),

deduplicated as (

    select
        *,
        count(*) over (partition by mode, route_id, vehicle_id, vehicle_ts) as n_raw_rows
    from renamed
    qualify row_number() over (
        partition by mode, route_id, vehicle_id, vehicle_ts
        -- now and then one poll lists a train under two trips; trip_id makes the pick repeatable
        order by fetch_ts, source_file, trip_id
    ) = 1

)

select
    mode,
    route_id,
    vehicle_id,
    vehicle_label,
    trip_id,
    service_date,
    start_time,
    direction_id,
    stop_id,
    lat,
    lon,
    bearing,
    reported_at,
    fetched_at as first_seen_at,
    feed_at,
    fetch_ts - vehicle_ts as report_age_s,
    n_raw_rows,
    (
        lat between {{ var('chicago_min_lat') }} and {{ var('chicago_max_lat') }}
        and lon between {{ var('chicago_min_lon') }} and {{ var('chicago_max_lon') }}
    ) as is_valid_position,
    source_file
from deduplicated
where {{ since('service_date', first) }}
