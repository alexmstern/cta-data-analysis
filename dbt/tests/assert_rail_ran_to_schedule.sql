-- Warns, without stopping the run, when yesterday's trains didn't follow the published
-- schedule, so the day was left out of the waits. Expected on some holidays; on any other
-- day, look into it. The warning is emailed: infra/pipeline.tf looks for this test's name.
-- Only yesterday, so each day is reported once.

{{ config(severity='warn') }}

select service_date, n_trips, n_matched, n_active
from {{ ref('int_rail_days') }}
where is_off_schedule
    and service_date = cast({{ dbt.dateadd('day', -1, chicago_date('current_timestamp')) }} as date)
