-- 出どころ: dbt/analyses/c3/r1_sessions_to_first_purchase_c3.sql（dbt compile したもの）
-- R1（C3: Information Mart のテーブル）: 名寄せ後の会員（人物）単位で、最初の購入までの平均セッション数
-- 業務の定義（人物・対象の注文・数えるセッション）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- 人物 = person_key（dim_member）。注文（fct_orders）とセッション（fct_sessions）が person_key を持つので、端末をまたいで数えられる
-- 「最初の注文の時刻以前に始まったセッション」は時刻の比較なので Measures では書けない。テーブルを SQL で JOIN する
with person_first_orders as (
    select person_key, min(ordered_at) as first_ordered_at
    from `${PROJECT_ID}`.`c3_mart`.`fct_orders`
    where person_key is not null and not is_cancelled
    group by person_key
),

per_person as (
    select
        f.person_key,
        count(s.session_key) as sessions_to_first_purchase
    from person_first_orders as f
    left join `${PROJECT_ID}`.`c3_mart`.`fct_sessions` as s
        on s.person_key = f.person_key
        and s.session_start_at <= f.first_ordered_at
    group by f.person_key
)

select
    count(*) as persons,
    sum(sessions_to_first_purchase) as sessions,
    round(avg(sessions_to_first_purchase), 4) as avg_sessions_to_first_purchase
from per_person