-- Every exception must be applied: a 'removed' service never appears on its date,
-- and an 'added' service always does. Returns one row per exception that wasn't.

select d.schedule_version, d.service_id, d.service_date, d.exception
from {{ ref('stg_schedule_calendar_dates') }} as d
left join {{ ref('int_schedule_service_days') }} as s
    on s.schedule_version = d.schedule_version
    and s.service_id = d.service_id
    and s.service_date = d.service_date
where (d.exception = 'removed' and s.service_id is not null)
   or (d.exception = 'added' and s.service_id is null)
