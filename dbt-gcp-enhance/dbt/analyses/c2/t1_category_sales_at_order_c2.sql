{{ config(static_analysis='off') }}
-- T1（C2: Raw Vault の上の Graph）: 2021-01 の売上を、購入した時点のカテゴリで集計
-- 業務の定義（売上の計算・除外する注文・カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 購入した時点のカテゴリは、商品の版の履歴（c2_sat_product_history）を注文の時刻で引く。
-- 時刻で版を選ぶ関係はエッジにできない（キーの等値ではない）ので、view を時刻の範囲で JOIN する
-- ledts is null は、あとから届いた行で置き換えられていない行
select
    v.category,
    AGG(g.sat_order_line_history_line_amount_sum) as sales_amount
from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as g
inner join {{ ref('c2_sat_order_history') }} as o
    on o.hk_order_h = g.hub_order_hk_order_h and o.ledts is null
inner join {{ ref('c2_sat_product_history') }} as v
    on v.hk_product_h = g.hub_product_hk_product_h
    and v.ledts is null
    and o.ordered_at >= v.effective_from
    and (v.effective_to is null or o.ordered_at < v.effective_to)
where g.sat_order_line_history_ledts is null
  and o.order_status != 'cancelled'
  and o.order_date between date '2021-01-01' and date '2021-01-31'
group by v.category
order by v.category
