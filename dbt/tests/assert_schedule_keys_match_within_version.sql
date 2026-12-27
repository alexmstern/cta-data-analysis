-- Every trip's route and service, and every stop time's trip and stop, must exist in the
-- SAME schedule version. The generic relationships tests only check "exists somewhere",
-- which stops being enough once several versions are on disk.
-- Returns one row per broken link (fails if any).

select 'trip -> route' as link, t.schedule_version, t.trip_id as id
from {{ ref('stg_schedule_trips') }} as t
left join {{ ref('stg_schedule_routes') }} as r
    on r.schedule_version = t.schedule_version and r.route_id = t.route_id
where r.route_id is null

union all

-- A service must have a weekly rule or at least one dated exception.
select 'trip -> service', t.schedule_version, t.trip_id
from {{ ref('stg_schedule_trips') }} as t
where not exists (
    select 1 from {{ ref('stg_schedule_calendar') }} as c
    where c.schedule_version = t.schedule_version and c.service_id = t.service_id
)
and not exists (
    select 1 from {{ ref('stg_schedule_calendar_dates') }} as d
    where d.schedule_version = t.schedule_version and d.service_id = t.service_id
)

union all

select 'stop_time -> trip', st.schedule_version, st.trip_id
from {{ ref('stg_schedule_stop_times') }} as st
left join {{ ref('stg_schedule_trips') }} as t
    on t.schedule_version = st.schedule_version and t.trip_id = st.trip_id
where t.trip_id is null

union all

select 'stop_time -> stop', st.schedule_version, st.stop_id
from {{ ref('stg_schedule_stop_times') }} as st
left join {{ ref('stg_schedule_stops') }} as s
    on s.schedule_version = st.schedule_version and s.stop_id = st.stop_id
where s.stop_id is null
