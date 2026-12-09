{{ config(
    schema='c2_graph',
    materialized='property_graph',
    static_analysis='off',
    tags=['c2_graph', 'graph', 'experiment'],
    enabled=var('c2_link_as_edge', false)
) }}

-- 比べるための Graph: Link（link_order_product）をノードにせず、hub_order と hub_product のあいだのエッジにした版
-- 多対一のエッジ（sat_order_history → hub_order）も1本置き、ほかに有効なエッジがあるときの GRAPH_EXPAND の振る舞いも見る
-- C2 の公開層には入れない。既定では無効で、確かめるときだけ作り、確かめたら消す（README「Link をそのままエッジにした版」）
--   dbt build -s c2_graph_link_as_edge --vars '{c2_link_as_edge: true}'
NODE TABLES (
{{ c2_graph_node('hub_order') }},
{{ c2_graph_node('hub_product') }},
{{ c2_graph_node('sat_order_history') }}
)
EDGE TABLES (
  {{ ref('link_order_product') }} AS link_order_product
    KEY (hk_order_product_l)
    SOURCE KEY (hk_order_h) REFERENCES hub_order (hk_order_h)
    DESTINATION KEY (hk_product_h) REFERENCES hub_product (hk_product_h)
    LABEL link_order_product PROPERTIES (line_number),
{{ c2_graph_edge('sat_order_history_to_hub_order') }}
)
