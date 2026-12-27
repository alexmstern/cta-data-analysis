-- Grain: one row per service that actually ran on a date, in each schedule version
-- (schedule_version, service_date, service_id).
-- Expands stg_schedule_calendar's weekly rules into dates, then applies
-- stg_schedule_calendar_dates' exceptions (added / removed).

with rules as (

    select * from {{ ref('stg_schedule_calendar') }}

),

exceptions as (

    select * from {{ ref('stg_schedule_calendar_dates') }}

),

calendar as (

    -- One row per date from the earliest start_date to the latest end_date.
    -- dbt_utils.date_spine works on DuckDB and BigQuery; its end date is exclusive.
    select cast(date_day as date) as service_date
    from (
        {{ dbt_utils.date_spine(
            datepart="day",
            start_date="(select min(start_date) from " ~ ref('stg_schedule_calendar') ~ ")",
            end_date="(select " ~ dbt.dateadd('day', 1, 'max(end_date)') ~ " from " ~ ref('stg_schedule_calendar') ~ ")",
        ) }}
    ) as spine

),

days as (

    -- Each rule joined to every date in its range (both ends included).
    select
        rules.schedule_version,
        rules.service_id,
        calendar.service_date,
        rules.runs_monday,
        rules.runs_tuesday,
        rules.runs_wednesday,
        rules.runs_thursday,
        rules.runs_friday,
        rules.runs_saturday,
        rules.runs_sunday
    from rules
    inner join calendar
        on calendar.service_date between rules.start_date and rules.end_date

),

from_rules as (

    select schedule_version, service_date, service_id
    from days
    where case {{ iso_weekday('service_date') }}
        when 1 then runs_monday
        when 2 then runs_tuesday
        when 3 then runs_wednesday
        when 4 then runs_thursday
        when 5 then runs_friday
        when 6 then runs_saturday
        when 7 then runs_sunday
    end

),

added as (

    select schedule_version, service_date, service_id
    from exceptions
    where exception = 'added'

),

removed as (

    select schedule_version, service_date, service_id
    from exceptions
    where exception = 'removed'

),

combined as (

    -- distinct: a service in its weekly rule AND 'added' on the same date counts once.
    -- (Spelled out because BigQuery rejects a bare union/except.)
    select * from from_rules
    union distinct
    select * from added

)

select schedule_version, service_date, service_id from combined
except distinct
select schedule_version, service_date, service_id from removed