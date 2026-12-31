-- Grain: one row per scheduled trip in each schedule version (schedule_version, trip_id).
-- A trip runs on every date its service_id is active; see the calendar models.

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    trip_id,
    route_id,
    service_id,
    cast(direction_id as {{ dbt.type_int() }}) as direction_id,
    direction,  -- CTA's own label (North, South, ...); not standard GTFS
    block_id,
    shape_id,
    schd_trip_id,  -- CTA extra: the trip number from their scheduling system
    {{ source_filename() }} as source_file
from {{ source('schedule', 'trips') }}
