{{ config(schema='c2_graph', materialized='property_graph', static_analysis='off', tags=['c2_graph', 'graph', 'public']) }}

-- C2 の Graph（すべてのノード。GQL 用）: Raw Vault（raw_vault）の上に直接張る
-- ノード: Hub・Link（non-historized link・Same-As Link も）・Satellite の履歴 view・セッションの属性 view（21）
-- エッジ: Link → Hub・Link、Satellite の履歴 → 親（Hub・Link）、セッションの属性 → hub_session。どれも多対一（24）
-- ノードが 10 を超えるので GRAPH_EXPAND には使えない。GRAPH_EXPAND は c2_graph_orders・c2_graph_ga4・c2_graph_members を使う
-- ノードとエッジの定義は macros/c2_graph.sql
{{ c2_graph_definition([
    'hub_order',
    'hub_product',
    'hub_device',
    'hub_session',
    'link_order_product',
    'link_order_device',
    'link_device_session',
    'link_order_session',
    'nh_link_return',
    'nh_link_ga4_event',
    'nh_link_ga4_event_item',
    'sat_order_history',
    'sat_order_line_history',
    'sat_product_history',
    'sat_product_state_history',
    'session_attributes',
    'hub_member',
    'link_member_device',
    'sal_member',
    'sat_member_history',
    'sat_member_device_history',
]) }}
