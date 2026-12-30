-- A bus trip linked to the schedule must be on the route the bus reported; a different
-- route would mean the ID match is wrong. (Rail is excluded: trains do change line mid-run.)

select mode, service_date, trip_id, route_id, schedule_route_id, match_method
from {{ ref('int_trips_matched') }}
where mode = 'bus' and route_id != schedule_route_id
