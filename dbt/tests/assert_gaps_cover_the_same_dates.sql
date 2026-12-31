-- Every line and date with scheduled gaps must have actual ones, and the other way round.
-- Otherwise the two averages describe different days. Returns one row per mismatch.

select
    route_id,
    gap_date,
    min(source) as only_source
from {{ ref('fct_rail_gaps') }}
group by route_id, gap_date
having count(distinct source) < 2
