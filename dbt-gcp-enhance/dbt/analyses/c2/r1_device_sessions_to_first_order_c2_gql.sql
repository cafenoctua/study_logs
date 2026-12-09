{{ config(static_analysis='off') }}
-- R1 の形（C2: Raw Vault の上の Graph、GQL）: 端末単位で、最初の注文までのセッション数の平均
-- フェーズ A には会員（CRM）がないので、人物の代わりに端末で数える。フェーズ B（cafenoctua/notes#129）で、会員 → 端末のパターンを前に足す
-- 業務の定義（対象の注文・数えるセッション）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 注文 → 端末（link_order_device）と、端末 → セッション（link_device_session）→ セッションの属性を、MATCH でたどる
with device_first_orders as (
    select user_pseudo_id, min(ordered_at) as first_ordered_at
    from GRAPH_TABLE(
        {{ ref('c2_graph') }}
        MATCH (so:sat_order_history)-[]->(o:hub_order)<-[]-(od:link_order_device)-[]->(d:hub_device)
        WHERE so.ledts IS NULL AND so.order_status != 'cancelled'
        COLUMNS (d.user_pseudo_id, so.ordered_at)
    )
    group by user_pseudo_id
),

device_sessions as (
    select user_pseudo_id, hk_session_h, session_start_at
    from GRAPH_TABLE(
        {{ ref('c2_graph') }}
        MATCH (d:hub_device)<-[]-(ds:link_device_session)-[]->(s:hub_session)<-[]-(sa:session_attributes)
        COLUMNS (d.user_pseudo_id, s.hk_session_h, sa.session_start_at)
    )
),

per_device as (
    select
        f.user_pseudo_id,
        count(s.hk_session_h) as sessions_to_first_purchase
    from device_first_orders as f
    left join device_sessions as s
        on s.user_pseudo_id = f.user_pseudo_id
        and s.session_start_at <= f.first_ordered_at
    group by f.user_pseudo_id
)

select
    count(*) as devices,
    sum(sessions_to_first_purchase) as sessions,
    round(avg(sessions_to_first_purchase), 4) as avg_sessions_to_first_purchase
from per_device
