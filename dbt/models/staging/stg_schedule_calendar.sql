-- Grain: one row per service pattern in each schedule version (schedule_version, service_id).
-- A rule, not dates: "runs on these weekdays between start_date and end_date".
-- Exceptions to it are in stg_schedule_calendar_dates.

select
    {{ schedule_version(source_filename()) }} as schedule_version,
    service_id,
    monday = '1' as runs_monday,
    tuesday = '1' as runs_tuesday,
    wednesday = '1' as runs_wednesday,
    thursday = '1' as runs_thursday,
    friday = '1' as runs_friday,
    saturday = '1' as runs_saturday,
    sunday = '1' as runs_sunday,
    {{ yyyymmdd_to_date('start_date') }} as start_date,
    {{ yyyymmdd_to_date('end_date') }} as end_date,  -- inclusive, per GTFS
    {{ source_filename() }} as source_file
from {{ source('schedule', 'calendar') }}
