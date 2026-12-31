-- Grain: one row per scheduled train and stop on each date (service_date, trip_id, stop_id).
-- The planned counterpart of int_rail_stop_events, with first and last stops left out the
-- same way so the two can be compared.

{{ by_date('service_date', ['route_id', 'stop_id']) }}
{% set first = rebuild_from('service_date') %}

with version_for_date as (

    -- Newest saved schedule that covers the date
    select service_date, max(schedule_version) as schedule_version
    from {{ ref('int_schedule_service_days') }}
    where {{ since('service_date', first) }}
    group by service_date

),

stops as (

    select
        d.service_date,
        t.trip_id,
        t.route_id,
        st.stop_id,
        st.stop_sequence,
        st.arrival_s,
        st.stop_sequence = min(st.stop_sequence) over (partition by d.service_date, t.trip_id)
        or st.stop_sequence = max(st.stop_sequence) over (partition by d.service_date, t.trip_id)
            as is_terminal
    from version_for_date as v
    inner join {{ ref('int_schedule_service_days') }} as d
        on d.service_date = v.service_date and d.schedule_version = v.schedule_version
    inner join {{ ref('stg_schedule_trips') }} as t
        on t.schedule_version = d.schedule_version and t.service_id = d.service_id
    inner join {{ ref('stg_schedule_routes') }} as r
        on r.schedule_version = t.schedule_version and r.route_id = t.route_id and r.mode = 'rail'
    inner join {{ ref('stg_schedule_stop_times') }} as st
        on st.schedule_version = t.schedule_version and st.trip_id = t.trip_id
    -- only dates there are positions for; the schedule runs months ahead
    where d.service_date in (select distinct service_date from {{ ref('int_trips_matched') }})

)

select
    service_date,
    trip_id,
    route_id,
    stop_id,
    stop_sequence,
    {{ service_time_to_timestamp('service_date', 'arrival_s') }} as scheduled_at
from stops
where not is_terminal
