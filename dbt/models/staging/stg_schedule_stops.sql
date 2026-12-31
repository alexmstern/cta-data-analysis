-- Grain: one row per stop in each schedule version (schedule_version, stop_id).
-- location_type: 0 = stop or rail platform, 1 = rail station (parent of its platforms),
-- 2 = station entrance. Positions report platform stop_ids (location_type 0).

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    stop_id,
    stop_code,
    stop_name,
    stop_desc,
    cast(stop_lat as {{ dbt.type_float() }}) as stop_lat,
    cast(stop_lon as {{ dbt.type_float() }}) as stop_lon,
    cast(location_type as {{ dbt.type_int() }}) as location_type,
    nullif(parent_station, '') as parent_station,
    {{ source_filename() }} as source_file
from {{ source('schedule', 'stops') }}
