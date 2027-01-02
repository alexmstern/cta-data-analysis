-- At least 95% of each mode's trips must link to the schedule on every service date.
-- An ID format change by CTA shows up here as one bad day, which an overall average hides.
-- Returns one row per day below that. Days with under 100 trips are skipped as partial.
--
-- Today is skipped too, and checked tomorrow. The daily job runs at 5:30am, when a few dozen
-- extra buses (negative trip_ids, never in the schedule) can outweigh the few that have
-- started: 2027-01-01 was at 88% then, and 99% by the evening.
--
-- Known exceptions: rail on 2026-12-25 (88%) and 2027-01-01 (90%). The published schedule
-- doesn't describe the trains that ran: over 100 trips each day are in no saved version, and
-- most matched ones belong to services that weren't running (is_service_active = false).
-- Don't compare rail to the schedule on those days (var rail_off_schedule_dates).

select
    mode,
    service_date,
    count(*) as n_trips,
    count(match_method) as n_matched
from {{ ref('int_trips_matched') }}
where not (mode = 'rail' and {{ is_rail_off_schedule('service_date') }})
    and service_date < {{ chicago_date('current_timestamp') }}
group by mode, service_date
having count(*) >= 100 and count(match_method) < 0.95 * count(*)
