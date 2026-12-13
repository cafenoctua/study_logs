{{ config(static_analysis='off') }}
-- G1（C2: Raw Vault の上の Graph、GRAPH_EXPAND）: 会員ランク別の、返品を差し引いた純売上（期間全体）
-- 業務の定義（売上・純売上・人物・ランク・会員でない注文の扱い）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- GRAPH_EXPAND は根から多対一のエッジしかたどらないので、端末 → 会員 → 代表の会員 → ランク は根ごとに分けて JOIN する
--   c2_graph_members: link_member_device（端末と会員）、sal_member（会員と代表）。ランクは代表の会員の Satellite の view
--   c2_graph_orders: 明細（sat_order_line_history）、返品（nh_link_return）、注文と端末（link_order_device）。注文の状態は Satellite の view
with device_persons as (
    select distinct md.hub_device_user_pseudo_id as user_pseudo_id, sm.member_rank
    from GRAPH_EXPAND({{ graph_name('c2_graph_members') }}, start_node => 'link_member_device') as md
    inner join GRAPH_EXPAND({{ graph_name('c2_graph_members') }}, start_node => 'sal_member') as sal
        on sal.sal_member_hk_member_h = md.link_member_device_hk_member_h
    inner join {{ ref('c2_sat_member_history') }} as sm
        on sm.hk_member_h = sal.sal_member_hk_master_member_h and sm.ledts is null
),

order_devices as (
    select g.link_order_device_hk_order_h as hk_order_h, g.hub_device_user_pseudo_id as user_pseudo_id
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'link_order_device') as g
    inner join {{ ref('c2_sat_order_history') }} as o
        on o.hk_order_h = g.link_order_device_hk_order_h and o.ledts is null
    where o.order_status != 'cancelled'
),

amounts as (
    select l.hub_order_hk_order_h as hk_order_h, l.sat_order_line_history_line_amount as line_amount, 0 as refund_amount
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'sat_order_line_history') as l
    where l.sat_order_line_history_ledts is null
    union all
    select r.hub_order_hk_order_h, 0, r.nh_link_return_refund_amount
    from GRAPH_EXPAND({{ graph_name('c2_graph_orders') }}, start_node => 'nh_link_return') as r
)

select
    coalesce(p.member_rank, 'non_member') as member_rank,
    sum(a.line_amount) as gross_sales,
    sum(a.refund_amount) as refund_amount,
    sum(a.line_amount) - sum(a.refund_amount) as net_sales
from amounts as a
inner join order_devices as o using (hk_order_h)
left join device_persons as p using (user_pseudo_id)
group by member_rank
order by member_rank
