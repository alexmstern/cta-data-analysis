-- At least 95% of each mode's trips must link to the schedule on every service date.
-- An ID format change by CTA shows up here as one bad day, which an overall average hides.
-- Returns one row per day below that. Days with under 100 trips are skipped as partial.
--
-- Known exception: rail on 2026-12-25 (88%). The published schedule doesn't describe the
-- trains that ran: 161 trips are in no saved version, and most matched ones belong to
-- services that weren't running (is_service_active = false). Don't compare rail to the
-- schedule that day.

select
    mode,
    service_date,
    count(*) as n_trips,
    count(match_method) as n_matched
from {{ ref('int_trips_matched') }}
where not (mode = 'rail' and service_date = '2026-12-25')
group by mode, service_date
having count(*) >= 100 and count(match_method) < 0.95 * count(*)
