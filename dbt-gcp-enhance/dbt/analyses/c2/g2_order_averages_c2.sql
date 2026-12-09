{{ config(static_analysis='off') }}
-- G2（C2: Raw Vault の上の Graph）: 1注文あたりの平均点数と平均注文額
-- 業務の定義は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細の粒度（sat_order_line_history）と注文の粒度（hub_order）の Measures を、fan-out させずに同じクエリで集計する
-- 注文の状態は hub_order の Satellite（c2_sat_order_history）にあり GRAPH_EXPAND では届かないので、view を JOIN して絞る
select
    round(AGG(g.sat_order_line_history_quantity_sum) / AGG(g.hub_order_order_count), 4) as avg_items_per_order,
    round(AGG(g.sat_order_line_history_line_amount_sum) / AGG(g.hub_order_order_count), 2) as avg_order_value
from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as g
inner join {{ ref('c2_sat_order_history') }} as o
    on o.hk_order_h = g.hub_order_hk_order_h and o.ledts is null
where g.sat_order_line_history_ledts is null
  and o.order_status != 'cancelled'
