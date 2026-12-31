-- Grain: one row per line, Chicago date and hour (route_id, service_day, start_hour).
-- Sums, not averages, so the dashboard can combine any lines, days and hours exactly:
--   average wait (s)          = sum_gap_sq_s2 / (2 * sum_gap_s)
--   share waiting over 10 min = sum_over_10min_s / sum_gap_s
-- (Someone arriving in a gap waits over 10 minutes if they come more than 10 minutes before
-- it ends, so each gap contributes its length beyond 10 minutes.)

with sums as (

    select
        source,
        route_id,
        gap_date,
        day_type,
        start_hour,
        sum(gap_s) as sum_gap_s,
        sum(gap_s * gap_s) as sum_gap_sq_s2,
        sum(case when gap_s > 600 then gap_s - 600 else 0 end) as sum_over_10min_s
    from {{ ref('fct_rail_gaps') }}
    group by source, route_id, gap_date, day_type, start_hour

)

select
    a.route_id,
    a.gap_date as service_day,
    a.day_type,
    a.start_hour,
    d.is_complete_day,
    a.sum_gap_s as actual_sum_gap_s,
    a.sum_gap_sq_s2 as actual_sum_gap_sq_s2,
    a.sum_over_10min_s as actual_sum_over_10min_s,
    s.sum_gap_s as scheduled_sum_gap_s,
    s.sum_gap_sq_s2 as scheduled_sum_gap_sq_s2,
    s.sum_over_10min_s as scheduled_sum_over_10min_s
from sums as a
inner join sums as s
    on s.route_id = a.route_id and s.gap_date = a.gap_date and s.start_hour = a.start_hour
inner join {{ ref('mart_rail_wait_daily') }} as d
    on d.route_id = a.route_id and d.service_day = a.gap_date
where a.source = 'actual' and s.source = 'scheduled'
