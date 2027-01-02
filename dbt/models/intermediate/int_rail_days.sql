-- Grain: one row per service date with trains (service_date).
-- Did rail run to the published schedule that day?
--
-- On some holidays it doesn't: most trains carry IDs of scheduled trips whose service wasn't
-- running that date. On 2026-12-25 and 2027-01-01 about 5% and 2% of trips were on a running
-- service; on other days it's over 94%. Those days can't be compared with the schedule.
--
-- Only judged when most trips match the schedule at all. If they don't, the IDs themselves
-- have changed, and assert_trips_match_schedule_every_day must fail, not skip the day.

with days as (

    select
        service_date,
        count(*) as n_trips,
        count(match_method) as n_matched,
        sum(case when is_service_active then 1 else 0 end) as n_active
    from {{ ref('int_trips_matched') }}
    where mode = 'rail'
    group by service_date

)

select
    service_date,
    n_trips,
    n_matched,
    n_active,
    n_matched >= 0.8 * n_trips and n_active < 0.5 * n_matched as is_off_schedule
from days
