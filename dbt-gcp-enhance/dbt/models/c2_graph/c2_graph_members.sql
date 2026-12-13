{{ config(schema='c2_graph', materialized='property_graph', static_analysis='off', tags=['c2_graph', 'graph', 'public']) }}

-- C2 の Graph のうち、会員（CRM）の部分（6 ノード・6 エッジ。GRAPH_EXPAND 用）
-- 根: link_member_device・sal_member・sat_member_history・sat_member_device_history
-- c2_graph_orders（10 ノード）・c2_graph_ga4（9 ノード・9 エッジ）には会員を足すと 10 を超えるので、別の Graph にした
-- ノードとエッジの定義は macros/c2_graph.sql（c2_graph と同じ）
{{ c2_graph_definition([
    'hub_member',
    'hub_device',
    'link_member_device',
    'sal_member',
    'sat_member_history',
    'sat_member_device_history',
]) }}
