{{ config(schema='c2_graph', materialized='property_graph', static_analysis='off', tags=['c2_graph', 'graph', 'public']) }}

-- C2 の Graph のうち、端末・セッション・イベント（GA4）の部分（9 ノード・9 エッジ。GRAPH_EXPAND 用）
-- 根: nh_link_ga4_event_item・session_attributes・link_device_session・link_order_session
-- ノードとエッジの定義は macros/c2_graph.sql（c2_graph と同じ）
{{ c2_graph_definition([
    'hub_order',
    'hub_product',
    'hub_device',
    'hub_session',
    'link_device_session',
    'link_order_session',
    'nh_link_ga4_event',
    'nh_link_ga4_event_item',
    'session_attributes',
]) }}
