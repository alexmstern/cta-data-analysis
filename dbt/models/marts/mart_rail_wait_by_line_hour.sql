-- Grain: one row per line, day type and hour (route_id, day_type, start_hour).
-- Average wait for a rider who turns up at a random moment, against what the schedule
-- promises. In minutes.
--
-- More riders arrive during a long gap than a short one, so the average wait isn't half the
-- average gap: it's sum(gap^2) / (2 * sum(gap)). That splits exactly into two parts:
--   half the average gap         -> grows when there are fewer trains
--   variance / (2 * average gap) -> grows when trains are unevenly spaced
-- The two excess columns below are how much each part adds over the schedule.

with waits as (

    select
        source,
        route_id,
        day_type,
        start_hour,
        count(*) as n_gaps,
        sum(gap_s * 1.0 * gap_s) / (2 * sum(gap_s)) / 60 as wait_min,
        avg(gap_s) / 2 / 60 as half_gap_min
    from {{ ref('fct_rail_gaps') }}
    group by source, route_id, day_type, start_hour

)

select
    a.route_id,
    a.day_type,
    a.start_hour,
    a.n_gaps as n_actual_gaps,
    s.n_gaps as n_scheduled_gaps,
    round(s.wait_min, 4) as scheduled_wait_min,
    round(a.wait_min, 4) as actual_wait_min,
    round(a.wait_min - s.wait_min, 4) as excess_wait_min,
    round(a.half_gap_min - s.half_gap_min, 4) as excess_from_fewer_trains_min,
    round((a.wait_min - a.half_gap_min) - (s.wait_min - s.half_gap_min), 4) as excess_from_uneven_gaps_min
from waits as a
inner join waits as s
    on s.route_id = a.route_id and s.day_type = a.day_type and s.start_hour = a.start_hour
where a.source = 'actual' and s.source = 'scheduled'
