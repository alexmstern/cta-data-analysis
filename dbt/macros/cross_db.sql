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
