{{ config(schema='c2_graph', materialized='property_graph', static_analysis='off', tags=['c2_graph', 'graph', 'public']) }}

-- C2 の Graph のうち、注文・商品（OMS・PIM）の部分（10 ノード・9 エッジ。GRAPH_EXPAND 用）
-- 根: sat_order_line_history・sat_order_history・sat_product_history・sat_product_state_history・nh_link_return・link_order_device
-- ノードとエッジの定義は macros/c2_graph.sql（c2_graph と同じ）
{{ c2_graph_definition([
    'hub_order',
    'hub_product',
    'hub_device',
    'link_order_product',
    'link_order_device',
    'nh_link_return',
    'sat_order_history',
    'sat_order_line_history',
    'sat_product_history',
    'sat_product_state_history',
]) }}
