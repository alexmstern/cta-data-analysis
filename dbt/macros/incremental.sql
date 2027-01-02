{# How large models are built.
   DuckDB: a plain table, rebuilt in full on every run.
   BigQuery: partitioned by date; a run replaces only recent dates.
   Because the local build never takes the shortcut, it can check the cloud one. #}
{% macro by_date(date_col, cluster_by) %}
    {% if target.type == 'bigquery' %}
        {{ config(
            materialized='incremental',
            incremental_strategy='insert_overwrite',
            partition_by={'field': date_col, 'data_type': 'date'},
            cluster_by=cluster_by,
            on_schema_change='fail'
        ) }}
    {% endif %}
{% endmacro %}


{# First date an incremental run rebuilds, as a SQL date literal. Null on a full build.
   A literal, not a subquery, so BigQuery can skip the partitions it doesn't need. #}
{% macro rebuild_from(date_col) %}
    {% if execute and target.type == 'bigquery' and is_incremental() %}
        {% set latest = run_query("select max(" ~ date_col ~ ") from " ~ this).columns[0].values()[0] %}
        {% if latest %}
            {% set first = latest - modules.datetime.timedelta(days=var('rebuild_days') - 1) %}
            {{ return("date '" ~ first ~ "'") }}
        {% endif %}
    {% endif %}
    {{ return(none) }}
{% endmacro %}


{# A condition keeping rows on or after rebuild_from's date, minus some days of lookback. #}
{% macro since(col, first, lookback=0) %}
    {%- if first is none -%} true
    {%- else -%} {{ col }} >= date_sub({{ first }}, interval {{ lookback }} day)
    {%- endif -%}
{% endmacro %}


{# dbt calls this to pick the rows a generic test reads. See test_days in dbt_project.yml. #}
{% macro get_where_subquery(relation) %}
    {% set conditions = [] %}
    {% if config.get('where') %}
        {% do conditions.append('(' ~ config.get('where') ~ ')') %}
    {% endif %}
    {% set date_col = var('tested_by_date').get(relation.identifier) %}
    {% if target.type == 'bigquery' and date_col %}
        {% do conditions.append(recent(date_col)) %}
    {% endif %}
    {% if conditions %}
        (select * from {{ relation }} where {{ conditions | join(' and ') }}) dbt_subquery
    {% else %}
        {{ relation }}
    {% endif %}
{% endmacro %}


{# True on dates when rail didn't run to the published schedule. See dbt_project.yml. #}
{% macro is_rail_off_schedule(date_col) %}
    {{- date_col }} in (
        {%- for d in var('rail_off_schedule_dates') %}date '{{ d }}'{{ ', ' if not loop.last }}{% endfor -%}
    )
{%- endmacro %}


{# The same limit for the hand-written tests. #}
{% macro recent(date_col) %}
    {%- if target.type == 'bigquery' -%}
        {{ date_col }} >= date_sub(current_date('America/Chicago'), interval {{ var('test_days') }} day)
    {%- else -%} true
    {%- endif -%}
{% endmacro %}
