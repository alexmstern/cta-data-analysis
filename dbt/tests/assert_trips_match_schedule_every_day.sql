-- At least 95% of each mode's trips must link to the schedule on every service date.
-- An ID format change by CTA shows up here as one bad day, which an overall average hides.
-- Returns one row per day below that. Days with under 100 trips are skipped as partial.
--
-- Today is skipped too, and checked tomorrow. The daily job runs at 5:30am, when a few dozen
-- extra buses (negative trip_ids, never in the schedule) can outweigh the few that have
-- started: 2027-01-01 was at 88% then, and 99% by the evening.
--
-- Rail is skipped on days it didn't run to the published schedule (int_rail_days), when 10%
-- or more of trips are in no saved version. assert_rail_ran_to_schedule reports those.

select
    mode,
    service_date,
    count(*) as n_trips,
    count(match_method) as n_matched
from {{ ref('int_trips_matched') }}
where not (
    mode = 'rail'
    and service_date in (select service_date from {{ ref('int_rail_days') }} where is_off_schedule)
)
    and service_date < {{ chicago_date('current_timestamp') }}
group by mode, service_date
having count(*) >= 100 and count(match_method) < 0.95 * count(*)
