-- Grain: one row per exception (schedule_version, service_id, service_date).
-- exception_type 1 = service added on that date, 2 = service removed (GTFS codes).

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    service_id,
    {{ yyyymmdd_to_date('date') }} as service_date,
    case exception_type when '1' then 'added' when '2' then 'removed' end as exception,
    {{ source_filename() }} as source_file
from {{ source('schedule', 'calendar_dates') }}
