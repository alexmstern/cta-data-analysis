-- Grain: one row per line and Chicago date (route_id, service_day), 6am-10pm.
-- The daily version of mart_rail_wait_by_line_hour, which explains the wait formula.
--
-- Averages can't be averaged. To combine lines or days, add up the gap sums and use
-- wait = sum_gap_sq_s2 / (2 * sum_gap_s) / 60.

with waits as (

    select
        source,
        route_id,
        gap_date,
        day_type,
        count(*) as n_gaps,
        sum(gap_s) as sum_gap_s,
        sum(gap_s * 1.0 * gap_s) as sum_gap_sq_s2,
        sum(gap_s * 1.0 * gap_s) / (2 * sum(gap_s)) / 60 as wait_min,
        avg(gap_s) / 2 / 60 as half_gap_min
    from {{ ref('fct_rail_gaps') }}
    group by source, route_id, gap_date, day_type

),

coverage as (

    select
        {{ chicago_date('hour_start') }} as gap_date,
        count(*) as usable_hours
    from {{ ref('int_feed_coverage_hourly') }}
    where mode = 'rail'
        and is_usable
        and {{ chicago_hour('hour_start') }} >= 6
        and {{ chicago_hour('hour_start') }} < 22
    group by {{ chicago_date('hour_start') }}

)

select
    a.route_id,
    a.gap_date as service_day,
    a.day_type,
    coverage.usable_hours,
    coverage.usable_hours = 16 as is_complete_day,
    a.n_gaps as n_actual_gaps,
    s.n_gaps as n_scheduled_gaps,
    a.sum_gap_s as actual_sum_gap_s,
    a.sum_gap_sq_s2 as actual_sum_gap_sq_s2,
    s.sum_gap_s as scheduled_sum_gap_s,
    s.sum_gap_sq_s2 as scheduled_sum_gap_sq_s2,
    round(s.wait_min, 4) as scheduled_wait_min,
    round(a.wait_min, 4) as actual_wait_min,
    round(a.wait_min - s.wait_min, 4) as excess_wait_min,
    round(a.half_gap_min - s.half_gap_min, 4) as excess_from_fewer_trains_min,
    round((a.wait_min - a.half_gap_min) - (s.wait_min - s.half_gap_min), 4) as excess_from_uneven_gaps_min
from waits as a
inner join waits as s
    on s.route_id = a.route_id and s.gap_date = a.gap_date
inner join coverage on coverage.gap_date = a.gap_date
where a.source = 'actual' and s.source = 'scheduled'
