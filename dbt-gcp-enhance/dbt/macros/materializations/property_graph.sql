{#
  property_graph materialization（BigQuery）

  モデルの SQL 本体は「CREATE PROPERTY GRAPH <name>」に続くグラフの定義そのもの。
  NODE TABLES ( ... ) で始め、必要なら EDGE TABLES ( ... ) を続ける。テーブルは {{ ref('model') }} で参照する。

    {{ config(materialized='property_graph', static_analysis='off') }}
    NODE TABLES (
      {{ ref('fct_order_lines') }} AS OrderLines KEY (order_line_id) PROPERTIES (...),
      ...
    )
    EDGE TABLES ( ... )

  - 実行するのは CREATE OR REPLACE PROPERTY GRAPH {{ this }} <本体> だけ。テーブルのデータは作らない
  - Fusion の静的解析は CREATE PROPERTY GRAPH の構文を知らないので、モデルで static_analysis='off' にする
  - ノード・エッジのテーブルは ref() で参照するので、Graph も DAG と lineage に載る
#}
{% macro property_graph_create_sql(relation, graph_definition) -%}
create or replace property graph {{ relation }}
{{ graph_definition }}
{%- endmacro %}

{% materialization property_graph, adapter='bigquery' -%}
    {%- set target_relation = this -%}

    {{ run_hooks(pre_hooks) }}

    {%- call statement('main') -%}
        {{ property_graph_create_sql(target_relation, sql) }}
    {%- endcall -%}

    {{ run_hooks(post_hooks) }}

    {{ return({'relations': [target_relation]}) }}
{%- endmaterialization %}
