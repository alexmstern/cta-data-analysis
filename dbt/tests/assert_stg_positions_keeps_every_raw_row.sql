-- Deduplication may collapse rows but must never lose one.
-- Every raw row should be counted in exactly one staged row's n_raw_rows.
-- Returns a row (fails) if the totals differ.

select
    raw.n as raw_rows,
    staged.n as staged_raw_rows
from (
    select count(*) as n
    from {{ source('collector', 'positions') }}
    where {{ recent('date') }}
        and {{ recent(yyyymmdd_to_date('start_date')) }}
) as raw
cross join (
    select sum(n_raw_rows) as n
    from {{ ref('stg_positions') }}
    where {{ recent('service_date') }}
) as staged
where raw.n != staged.n
