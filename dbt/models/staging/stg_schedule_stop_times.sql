-- Grain: one row per stop on each scheduled trip (schedule_version, trip_id, stop_sequence).
-- Times are seconds after the start of the service day, not clock times: a trip that
-- leaves at 23:50 and arrives at 25:10:00 is still on the earlier service date.

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    trip_id,
    cast(stop_sequence as {{ dbt.type_int() }}) as stop_sequence,
    stop_id,
    arrival_time,  -- original text kept for checking
    {{ gtfs_time_to_seconds('arrival_time') }} as arrival_s,
    {{ gtfs_time_to_seconds('departure_time') }} as departure_s,
    stop_headsign,
    cast(pickup_type as {{ dbt.type_int() }}) as pickup_type,
    cast(shape_dist_traveled as {{ dbt.type_float() }}) as shape_dist_traveled,
    {{ source_filename() }} as source_file
from {{ source('schedule', 'stop_times') }}
