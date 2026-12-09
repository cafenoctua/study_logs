{{ config(static_analysis='off') }}
-- K1（C2: Raw Vault の上の Graph）: 2020-12 のカテゴリ別日次売上
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 明細の金額は c2_graph_orders の Measures（根 = sat_order_line_history）。注文と商品の Satellite は Hub の側にあり
-- GRAPH_EXPAND では届かない（Hub → Satellite は一対多）ので、履歴 view をハッシュキーで JOIN する。Measures は JOIN のあとも AGG できる
select
    o.order_date,
    p.category,
    AGG(g.sat_order_line_history_line_amount_sum) as sales_amount
from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as g
inner join {{ ref('c2_sat_order_history') }} as o
    on o.hk_order_h = g.hub_order_hk_order_h and o.ledts is null
inner join {{ ref('c2_sat_product_state_history') }} as p
    on p.hk_product_h = g.hub_product_hk_product_h and p.ledts is null
where g.sat_order_line_history_ledts is null
  and o.order_status != 'cancelled'
  and o.order_date between date '2020-12-01' and date '2020-12-31'
group by o.order_date, p.category
order by o.order_date, p.category
