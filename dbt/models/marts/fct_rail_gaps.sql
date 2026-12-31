-- Grain: one row per gap between two trains of a line at a platform, actual or scheduled
-- (source, route_id, stop_id, gap_start). Actual and scheduled go through the same filters,
-- so they cover the same stations, dates and hours.
--
-- Kept only where a gap can be trusted:
--   * 6am-10pm, both ends. Overnight, lines close and riders plan around the timetable.
--   * Every hour it touches has a usable feed (int_feed_coverage_hourly), and it lies inside
--     the period positions were collected. The schedule covers whole days; the first and
--     latest days of data are partial.
--   * Stations seen for at least 80% of the trains that ran. Stations split cleanly into
--     88%+ and under 40%: the last one before a terminal is almost never seen, and all of
--     the Yellow Line drops out here.
--   * Not across a break of over an hour in the timetable (Purple's express stops midday).
--   * Dates the saved schedule covers, except 2026-12-25, when rail didn't run to it.

with trips_seen as (

    select service_date, trip_id
    from {{ ref('int_trips_matched') }}
    where mode = 'rail' and is_service_active

),

measurable_stops as (

    select s.route_id, s.stop_id
    from {{ ref('int_rail_scheduled_stops') }} as s
    inner join trips_seen as t on t.service_date = s.service_date and t.trip_id = s.trip_id
    left join {{ ref('int_rail_stop_events') }} as e
        on e.service_date = s.service_date and e.trip_id = s.trip_id and e.stop_id = s.stop_id
    group by s.route_id, s.stop_id
    having count(e.passed_at) >= 0.8 * count(*)

),

passes as (

    select 'actual' as source, route_id, stop_id, passed_at from {{ ref('int_rail_stop_events') }}
    union all
    select 'scheduled' as source, route_id, stop_id, scheduled_at from {{ ref('int_rail_scheduled_stops') }}

),

gaps as (

    select
        source,
        route_id,
        stop_id,
        passed_at as gap_start,
        lead(passed_at) over (partition by source, route_id, stop_id order by passed_at) as gap_end
    from passes

),

timetable_breaks as (

    select route_id, stop_id, gap_start as break_start, gap_end as break_end
    from gaps
    where source = 'scheduled'
        and {{ dbt.datediff('gap_start', 'gap_end', 'second') }} > 3600

),

collected as (

    select
        min(hour_start) as first_hour,
        {{ dbt.dateadd('hour', 1, 'max(hour_start)') }} as end_hour
    from {{ ref('int_feed_coverage_hourly') }}
    where mode = 'rail'

),

daytime as (

    select
        gaps.*,
        {{ chicago_date('gap_start') }} as gap_date,
        {{ chicago_hour('gap_start') }} as start_hour,
        {{ dbt.datediff('gap_start', 'gap_end', 'second') }} as gap_s
    from gaps
    inner join measurable_stops
        on measurable_stops.route_id = gaps.route_id and measurable_stops.stop_id = gaps.stop_id
    where {{ chicago_hour('gap_start') }} >= 6
        and {{ chicago_hour('gap_end') }} < 22
        and {{ chicago_date('gap_start') }} = {{ chicago_date('gap_end') }}

)

select
    source,
    route_id,
    stop_id,
    gap_date,
    case when {{ iso_weekday('gap_date') }} <= 5 then 'weekday' else 'weekend' end as day_type,
    start_hour,
    gap_start,
    gap_end,
    gap_s
from daytime
cross join collected
where gap_s > 0
    and gap_start >= collected.first_hour
    and gap_end < collected.end_hour
    and gap_date != '2026-12-25'
    and gap_date in (select service_date from {{ ref('int_schedule_service_days') }})
    and not exists (
        select 1
        from {{ ref('int_feed_coverage_hourly') }} as h
        where h.mode = 'rail'
            and not h.is_usable
            and h.hour_start < daytime.gap_end
            and {{ dbt.dateadd('hour', 1, 'h.hour_start') }} > daytime.gap_start
    )
    and not exists (
        select 1
        from timetable_breaks as b
        where b.route_id = daytime.route_id
            and b.stop_id = daytime.stop_id
            and b.break_start < daytime.gap_end
            and b.break_end > daytime.gap_start
    )
