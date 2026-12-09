{{ config(static_analysis='off') }}
-- T2（C2: Raw Vault の上の Graph）: 定価の改定の前後で、同じ商品の販売数量はどう変わったか（改定がある商品ごと）
-- 業務の定義（販売数量の計算・除外する注文・前後の期間）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 版は c2_graph_orders の根 sat_product_history（→ hub_product の product_id）。1つ前の版の定価は LAG で出す
-- ledts is null は、あとから届いた行で置き換えられていない行
-- 明細は根 sat_order_line_history。明細の数量を、改定の時刻より前か後かで SQL で振り分ける
with versions as (
    select
        hub_product_hk_product_h as hk_product_h,
        hub_product_product_id as product_id,
        sat_product_history_effective_from as effective_from,
        sat_product_history_list_price as list_price,
        lag(sat_product_history_list_price) over (
            partition by hub_product_hk_product_h order by sat_product_history_effective_from
        ) as previous_list_price
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_product_history')
    where sat_product_history_ledts is null
),

price_changes as (
    select
        hk_product_h,
        product_id,
        effective_from as price_changed_at,
        date(effective_from, 'America/Los_Angeles') as price_changed_on,
        previous_list_price as price_before,
        list_price as price_after
    from versions
    where previous_list_price is not null
      and list_price != previous_list_price
),

lines as (
    select
        g.hub_product_hk_product_h as hk_product_h,
        o.ordered_at,
        g.sat_order_line_history_quantity as quantity
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as g
    inner join {{ ref('c2_sat_order_history') }} as o
        on o.hk_order_h = g.hub_order_hk_order_h and o.ledts is null
    where g.sat_order_line_history_ledts is null
      and o.order_status != 'cancelled'
)

select
    c.product_id,
    c.price_changed_on,
    c.price_before,
    c.price_after,
    coalesce(sum(if(l.ordered_at < c.price_changed_at, l.quantity, 0)), 0) as quantity_before,
    coalesce(sum(if(l.ordered_at >= c.price_changed_at, l.quantity, 0)), 0) as quantity_after
from price_changes as c
left join lines as l using (hk_product_h)
group by c.product_id, c.price_changed_on, c.price_before, c.price_after
order by c.product_id
