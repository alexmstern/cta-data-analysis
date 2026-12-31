-- Grain: one row per trip seen in the positions feed (mode, service_date, trip_id).
-- Links each to its scheduled trip. Joining on trip_id alone silently loses whole days:
--   * Bus trip_ids are a 3-digit schedule prefix + schd_trip_id. Around schedule changes
--     and holidays the feed drops the prefix (0% matched on 2026-12-25).
--     Those fall back to schd_trip_id, limited to the same route and
--     to services running that date.
--   * The feed calls 12:08am '24:08' on the day before; CTA's schedule files the same
--     trip as 00:08 on the new day. schedule_date is the date by the schedule's rule.
-- Unmatched trips are kept with match_method null (mostly buses with negative trip_ids).

{{ by_date('service_date', ['mode', 'trip_id']) }}
{% set first = rebuild_from('service_date') %}

with observed as (

    select
        mode,
        service_date,
        trip_id,
        min(route_id) as route_id,
        min(start_time) as start_time,
        min(reported_at) as first_reported_at,
        max(reported_at) as last_reported_at,
        count(*) as n_reports
    from {{ ref('stg_positions') }}
    where {{ since('service_date', first) }}
    group by mode, service_date, trip_id

),

dated as (

    select
        *,
        case
            when {{ gtfs_time_to_seconds('start_time') }} >= 86400
                then cast({{ dbt.dateadd('day', 1, 'service_date') }} as date)
            else service_date
        end as schedule_date
    from observed

),

scheduled as (

    select t.schedule_version, t.trip_id, t.schd_trip_id, t.route_id, t.service_id, r.mode
    from {{ ref('stg_schedule_trips') }} as t
    inner join {{ ref('stg_schedule_routes') }} as r
        on r.schedule_version = t.schedule_version and r.route_id = t.route_id

),

service_days as (

    select * from {{ ref('int_schedule_service_days') }}

),

candidates as (

    select
        d.mode, d.service_date, d.trip_id,
        'trip_id' as match_method,
        s.schedule_version,
        s.trip_id as schedule_trip_id,
        s.route_id as schedule_route_id,
        sd.service_id is not null as is_service_active
    from dated as d
    inner join scheduled as s on s.mode = d.mode and s.trip_id = d.trip_id
    left join service_days as sd
        on sd.schedule_version = s.schedule_version
        and sd.service_id = s.service_id
        and sd.service_date = d.schedule_date

    union all

    select
        d.mode, d.service_date, d.trip_id,
        'schd_trip_id' as match_method,
        s.schedule_version,
        s.trip_id as schedule_trip_id,
        s.route_id as schedule_route_id,
        true as is_service_active
    from dated as d
    inner join scheduled as s
        on s.mode = d.mode
        and s.schd_trip_id = d.trip_id
        and s.route_id = d.route_id  -- without the prefix, an ID can belong to another route
    inner join service_days as sd
        on sd.schedule_version = s.schedule_version
        and sd.service_id = s.service_id
        and sd.service_date = d.schedule_date
    where d.mode = 'bus'

),

best as (

    -- A trip can be in several saved versions: prefer an exact ID, then a version whose
    -- calendar runs it that date, then the newest.
    select *
    from candidates
    qualify row_number() over (
        partition by mode, service_date, trip_id
        order by
            case match_method when 'trip_id' then 0 else 1 end,
            case when is_service_active then 0 else 1 end,
            schedule_version desc,
            schedule_trip_id
    ) = 1

)

select
    d.mode,
    d.service_date,
    d.trip_id,
    d.route_id,
    d.start_time,
    d.schedule_date,
    b.match_method,
    b.schedule_version,
    b.schedule_trip_id,
    b.schedule_route_id,
    b.is_service_active,
    d.first_reported_at,
    d.last_reported_at,
    d.n_reports
from dated as d
left join best as b
    on b.mode = d.mode and b.service_date = d.service_date and b.trip_id = d.trip_id
