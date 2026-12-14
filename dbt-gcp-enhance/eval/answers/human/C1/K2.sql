-- 出どころ: dbt/analyses/c1/k2_category_view_to_purchase_cvr_c1.sql（dbt compile したもの）
-- K2（C1: Graph の Measures）: カテゴリ別の「閲覧 → 購入」CVR（期間全体）
-- 業務の定義（閲覧者・購入者・CVR の数え方、除外する注文、カテゴリ）は Knowledge Catalog の用語集を見る（README「description の書き方」）
-- fct_category_device_activity（1行 = カテゴリ × 端末）は辺のないノード（根）なので start_node で指定する
select
    fct_category_device_activity_category as category,
    AGG(fct_category_device_activity_viewed_device_count) as viewers,
    AGG(fct_category_device_activity_viewed_ordered_device_count_not_cancelled) as purchasers,
    round(safe_divide(
        AGG(fct_category_device_activity_viewed_ordered_device_count_not_cancelled),
        AGG(fct_category_device_activity_viewed_device_count)
    ), 6) as cvr
from GRAPH_EXPAND('${PROJECT_ID}.c1_star.c1_graph', start_node => 'fct_category_device_activity')
group by category
having viewers > 0
order by category