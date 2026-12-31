-- Grain: one row per train trip and scheduled stop it passed (service_date, trip_id, stop_id).
-- When did each train pass each station?
--
-- A rail report's stop_id is the NEXT station, so a train has passed a station once its
-- stop_id moves on. The time is taken halfway between the last report naming the station
-- and the first naming another: about +/-15 s, as reports come every 30 s.
--
-- Trains can pass a station between two reports, so 15-20% of passes are never seen. Left
-- out, each would look like a missing train and double a gap. They are filled in between
-- the seen stations on either side, in proportion to the scheduled running time.
--
-- First and last stops are left out: a train is never seen leaving the first or passing
-- the last. Trips that match no scheduled trip (about 1%) have no stop order, so they
-- are left out too.

{{ by_date('service_date', ['route_id', 'stop_id']) }}
{% set first = rebuild_from('service_date') %}

with reports as (

    select
        service_date,
        trip_id,
        stop_id,
        reported_at,
        lead(stop_id) over (partition by service_date, trip_id order by reported_at) as next_stop_id,
        lead(reported_at) over (partition by service_date, trip_id order by reported_at) as next_reported_at
    from {{ ref('stg_positions') }}
    where mode = 'rail'
        and {{ since('service_date', first) }}

),

seen as (

    select
        service_date,
        trip_id,
        stop_id,
        {{ add_seconds('reported_at', dbt.datediff('reported_at', 'next_reported_at', 'second') ~ ' / 2.0') }} as seen_at
    from reports
    where next_stop_id != stop_id
        -- after a longer silence the time is too vague; treat the pass as not seen
        and {{ dbt.datediff('reported_at', 'next_reported_at', 'second') }} <= 180
    -- if stop_id flickers back and forth, the train passed when it left for good
    qualify row_number() over (
        partition by service_date, trip_id, stop_id order by reported_at desc
    ) = 1

),

planned as (

    select
        t.service_date,
        t.trip_id,
        t.schedule_route_id as route_id,
        st.stop_id,
        st.stop_sequence,
        st.arrival_s,
        st.stop_sequence = min(st.stop_sequence) over (partition by t.service_date, t.trip_id)
        or st.stop_sequence = max(st.stop_sequence) over (partition by t.service_date, t.trip_id)
            as is_terminal,
        seen.seen_at,
        case when seen.seen_at is not null then st.arrival_s end as seen_arrival_s
    from {{ ref('int_trips_matched') }} as t
    inner join {{ ref('stg_schedule_stop_times') }} as st
        on st.schedule_version = t.schedule_version and st.trip_id = t.schedule_trip_id
    left join seen
        on seen.service_date = t.service_date
        and seen.trip_id = t.trip_id
        and seen.stop_id = st.stop_id
    where t.mode = 'rail'
        and {{ since('t.service_date', first) }}

),

bracketed as (

    select
        *,
        last_value(seen_at ignore nulls) over before as prev_at,
        last_value(seen_arrival_s ignore nulls) over before as prev_arrival_s,
        first_value(seen_at ignore nulls) over after as next_at,
        first_value(seen_arrival_s ignore nulls) over after as next_arrival_s
    from planned
    window
        before as (
            partition by service_date, trip_id order by stop_sequence
            rows between unbounded preceding and 1 preceding
        ),
        after as (
            partition by service_date, trip_id order by stop_sequence
            rows between 1 following and unbounded following
        )

)

select
    service_date,
    trip_id,
    route_id,
    stop_id,
    stop_sequence,
    case
        when seen_at is not null then seen_at
        else {{ add_seconds(
            'prev_at',
            dbt.datediff('prev_at', 'next_at', 'second')
            ~ ' * (arrival_s - prev_arrival_s) * 1.0 / nullif(next_arrival_s - prev_arrival_s, 0)'
        ) }}
    end as passed_at,
    seen_at is null as is_estimated
from bracketed
where not is_terminal
    and (
        seen_at is not null
        or (prev_at < next_at and next_arrival_s > prev_arrival_s)
    )
