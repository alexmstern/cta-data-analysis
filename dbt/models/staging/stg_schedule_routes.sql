-- Grain: one row per route in each schedule version (schedule_version, route_id).

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    route_id,
    route_short_name,
    route_long_name,
    cast(route_type as {{ dbt.type_int() }}) as route_type,
    case route_type when '1' then 'rail' when '3' then 'bus' end as mode,  -- GTFS codes
    route_color,
    {{ source_filename() }} as source_file
from {{ source('schedule', 'routes') }}
