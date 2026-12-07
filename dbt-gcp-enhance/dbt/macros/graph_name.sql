{#
  GRAPH_EXPAND の第1引数に渡すグラフ名を、文字列リテラルで返す。
    graph_name('c1_graph')  ->  'my-project.c1_star.c1_graph'

  GRAPH_EXPAND はグラフ名を STRING で受け取るので {{ ref() }}（バッククォートの識別子）をそのまま渡せない。
  中で ref() を呼ぶので、呼んだモデルは Graph のモデルに依存する（DAG と lineage に載る）。

    select ..., AGG(OrderLines_total_quantity)
    from GRAPH_EXPAND({{ graph_name('c1_graph') }})
    group by ...
#}
{% macro graph_name(model_name) -%}
    {%- set relation = ref(model_name) -%}
    '{{ relation.database }}.{{ relation.schema }}.{{ relation.identifier }}'
{%- endmacro %}
