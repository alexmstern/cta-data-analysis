-- Grain: one row per mode and clock hour, from the first poll to the last.
-- Says whether the feed was fresh enough that hour to measure gaps between vehicles.
-- Counting polls isn't enough: CTA has returned the same stale bus positions for 8 hours
-- while every poll succeeded and rail stayed live. So this counts polls
-- that brought at least one NEW report, separately for each mode.

{{ by_date('hour_date', ['mode']) }}
{% set first = rebuild_from('hour_date') %}

with fresh_polls as (

    select distinct mode, first_seen_at as polled_at
    from {{ ref('stg_positions') }}
    -- one day extra, so silence that began before the first rebuilt date is measured
    where {{ since('service_date', first, lookback=1) }}

),

hours as (

    -- Every hour, including ones with no data at all. (Not dbt_utils.date_spine: it queries
    -- the warehouse while compiling, which breaks unit tests. 20,000 hours is 2+ years.)
    select {{ add_seconds('period.first_hour', 'n.i * 3600') }} as hour_start
    from (
        select
            {{ dbt.date_trunc('hour', 'min(polled_at)') }} as first_hour,
            max(polled_at) as last_poll
        from fresh_polls
    ) as period
    cross join (
        select cast(generated_number as {{ dbt.type_bigint() }}) - 1 as i
        from ({{ dbt_utils.generate_series(20000) }}) as series
    ) as n
    where {{ add_seconds('period.first_hour', 'n.i * 3600') }} <= period.last_poll

),

grid as (

    select
        modes.mode,
        hours.hour_start,
        {{ add_seconds('hours.hour_start', 3600) }} as hour_end
    from hours
    cross join (select distinct mode from fresh_polls) as modes

),

points as (

    -- The edges of the whole period count as points, so silence before the first poll
    -- and after the last one is measured too.
    select mode, polled_at from fresh_polls
    union distinct
    select mode, min(hour_start) from grid group by mode
    union distinct
    select mode, max(hour_end) from grid group by mode

),

gaps as (

    select
        mode,
        lag(polled_at) over (partition by mode order by polled_at) as gap_start,
        polled_at as gap_end
    from points

),

longest as (

    -- A gap counts in full for every hour it touches.
    select
        grid.mode,
        grid.hour_start,
        max({{ dbt.datediff('gaps.gap_start', 'gaps.gap_end', 'second') }}) as longest_gap_s
    from grid
    inner join gaps
        on gaps.mode = grid.mode
        and gaps.gap_start < grid.hour_end
        and gaps.gap_end > grid.hour_start
    group by grid.mode, grid.hour_start

),

counts as (

    select
        grid.mode,
        grid.hour_start,
        count(fresh_polls.polled_at) as n_fresh_polls
    from grid
    left join fresh_polls
        on fresh_polls.mode = grid.mode
        and fresh_polls.polled_at >= grid.hour_start
        and fresh_polls.polled_at < grid.hour_end
    group by grid.mode, grid.hour_start

)

select
    counts.mode,
    counts.hour_start,
    {{ chicago_date('counts.hour_start') }} as hour_date,
    counts.n_fresh_polls,
    longest.longest_gap_s,
    longest.longest_gap_s <= {{ var('max_feed_gap_s') }} as is_usable
from counts
inner join longest
    on longest.mode = counts.mode and longest.hour_start = counts.hour_start
where {{ since(chicago_date('counts.hour_start'), first) }}
