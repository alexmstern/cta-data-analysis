{# SQL that differs between DuckDB (local) and BigQuery.
   Models call these instead of database-specific functions. #}

{% macro epoch_to_timestamp(col) %}
    {{ return(adapter.dispatch('epoch_to_timestamp')(col)) }}
{% endmacro %}

{% macro default__epoch_to_timestamp(col) %}
    to_timestamp({{ col }})
{% endmacro %}

{% macro bigquery__epoch_to_timestamp(col) %}
    timestamp_seconds({{ col }})
{% endmacro %}


{% macro yyyymmdd_to_date(col) %}
    {{ return(adapter.dispatch('yyyymmdd_to_date')(col)) }}
{% endmacro %}

{% macro default__yyyymmdd_to_date(col) %}
    cast(strptime({{ col }}, '%Y%m%d') as date)
{% endmacro %}

{% macro bigquery__yyyymmdd_to_date(col) %}
    parse_date('%Y%m%d', {{ col }})
{% endmacro %}


{# 'fetched=20261227T215408Z' in a file path -> '20261227T215408Z' #}
{% macro schedule_version(path_col) %}
    {{ return(adapter.dispatch('schedule_version')(path_col)) }}
{% endmacro %}

{% macro default__schedule_version(path_col) %}
    regexp_extract({{ path_col }}, 'fetched=([0-9]{8}T[0-9]{6}Z)', 1)
{% endmacro %}

{% macro bigquery__schedule_version(path_col) %}
    regexp_extract({{ path_col }}, r'fetched=([0-9]{8}T[0-9]{6}Z)')
{% endmacro %}


{# GTFS 'HH:MM:SS' -> seconds after the start of the service day.
   Hours can pass 24 ('25:30:00' = 1:30am the next calendar day, same service day),
   so this can't be parsed as a time of day. #}
{% macro gtfs_time_to_seconds(col) %}
    {{ return(adapter.dispatch('gtfs_time_to_seconds')(col)) }}
{% endmacro %}

{% macro default__gtfs_time_to_seconds(col) %}
    (
        cast(split_part({{ col }}, ':', 1) as integer) * 3600
        + cast(split_part({{ col }}, ':', 2) as integer) * 60
        + cast(split_part({{ col }}, ':', 3) as integer)
    )
{% endmacro %}

{% macro bigquery__gtfs_time_to_seconds(col) %}
    (
        cast(split({{ col }}, ':')[offset(0)] as int64) * 3600
        + cast(split({{ col }}, ':')[offset(1)] as int64) * 60
        + cast(split({{ col }}, ':')[offset(2)] as int64)
    )
{% endmacro %}


{# Day of week as ISO numbers: Monday = 1 ... Sunday = 7. #}
{% macro iso_weekday(col) %}
    {{ return(adapter.dispatch('iso_weekday')(col)) }}
{% endmacro %}

{% macro default__iso_weekday(col) %}
    isodow({{ col }})
{% endmacro %}

{% macro bigquery__iso_weekday(col) %}
    {#- BigQuery's dayofweek is Sunday = 1 ... Saturday = 7; shift it to ISO. -#}
    (mod(extract(dayofweek from {{ col }}) + 5, 7) + 1)
{% endmacro %}
