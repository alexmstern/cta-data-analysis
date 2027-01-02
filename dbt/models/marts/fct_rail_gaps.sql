-- Grain: one row per gap between two trains of a line at a platform, actual or scheduled
-- (source, route_id, stop_id, gap_start). Actual and scheduled go through the same filters,
-- so they cover the same stations, dates and hours.
--
-- Kept only where a gap can be trusted:
--   * 6am-10pm, both ends. Overnight, lines close and riders plan around the timetable.
--   * Every hour it touches has a usable feed (int_feed_coverage_hourly), and it lies inside
--     the period positions were collected. The schedule covers whole days; the first and
--     latest days of data are partial.
--   * Stations seen for at least 80% of the trains that ran, over the 7 days up to and
--     including that date (so later data never changes an earlier day). Stations split cleanly into
--     88%+ and under 40%: the last one before a terminal is almost never seen, and all of
--     the Yellow Line drops out here.
--   * Not across a break of over an hour in the timetable (Purple's express stops midday).
--   * Dates the saved schedule covers, except days rail didn't run to it (int_rail_days).

{{ by_date('gap_date', ['source', 'route_id']) }}
{% set first = rebuild_from('gap_date') %}

with trips_seen as (

    select service_date, trip_id
    from {{ ref('int_trips_matched') }}
    where mode = 'rail' and is_service_active
        and {{ since('service_date', first, lookback=6) }}

),

seen_per_day as (

    select s.service_date, s.route_id, s.stop_id, count(*) as n_trains, count(e.passed_at) as n_seen
    from {{ ref('int_rail_scheduled_stops') }} as s
    inner join trips_seen as t on t.service_date = s.service_date and t.trip_id = s.trip_id
    left join {{ ref('int_rail_stop_events') }} as e
        on e.service_date = s.service_date and e.trip_id = s.trip_id and e.stop_id = s.stop_id
        and {{ since('e.service_date', first, lookback=6) }}
    where {{ since('s.service_date', first, lookback=6) }}
    group by s.service_date, s.route_id, s.stop_id

),

measurable_stops as (

    select d.service_date, d.route_id, d.stop_id
    from seen_per_day as d
    inner join seen_per_day as week
        on week.route_id = d.route_id
        and week.stop_id = d.stop_id
        and week.service_date <= d.service_date
        and week.service_date > cast({{ dbt.dateadd('day', -7, 'd.service_date') }} as date)
    group by d.service_date, d.route_id, d.stop_id
    having sum(week.n_seen) >= 0.8 * sum(week.n_trains)

),

passes as (

    -- days before the first rebuilt one are needed to see where a long break in the
    -- timetable began: Purple's express stops have no trains from Friday to Monday
    select 'actual' as source, route_id, stop_id, passed_at
    from {{ ref('int_rail_stop_events') }}
    where {{ since('service_date', first, lookback=6) }}
    union all
    select 'scheduled' as source, route_id, stop_id, scheduled_at as passed_at
    from {{ ref('int_rail_scheduled_stops') }}
    where {{ since('service_date', first, lookback=6) }}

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
        {{ add_seconds('max(hour_start)', 3600) }} as end_hour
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
        on measurable_stops.route_id = gaps.route_id
        and measurable_stops.stop_id = gaps.stop_id
        and measurable_stops.service_date = {{ chicago_date('gaps.gap_start') }}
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
    and {{ since('gap_date', first) }}
    and gap_start >= collected.first_hour
    and gap_end < collected.end_hour
    and gap_date not in (select service_date from {{ ref('int_rail_days') }} where is_off_schedule)
    and gap_date in (select service_date from {{ ref('int_schedule_service_days') }})
    and not exists (
        select 1
        from {{ ref('int_feed_coverage_hourly') }} as h
        where h.mode = 'rail'
            and not h.is_usable
            and h.hour_date = daytime.gap_date
            and h.hour_start < daytime.gap_end
            and {{ add_seconds('h.hour_start', 3600) }} > daytime.gap_start
    )
    and not exists (
        select 1
        from timetable_breaks as b
        where b.route_id = daytime.route_id
            and b.stop_id = daytime.stop_id
            and b.break_start < daytime.gap_end
            and b.break_end > daytime.gap_start
    )
