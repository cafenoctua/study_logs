-- K2（MetricFlow）: mf query が書いた SQL（--explain）を、列名をそろえる SELECT で包んだもの
-- mf query --metrics viewed_device_count,viewed_ordered_device_count_not_cancelled,viewed_ordered_device_rate_not_cancelled \
--          --group-by category_device__category --explain
-- 包んだ理由: 列名（category_device__category など）を問いの列名にそろえる。閲覧が 0 のカテゴリも行に出るので除く
--   （--where の Metric フィルタは、この semantic model ではカテゴリの粒度で書けなかった）
select
    category_device__category as category,
    viewed_device_count as viewers,
    viewed_ordered_device_count_not_cancelled as purchasers,
    viewed_ordered_device_rate_not_cancelled as cvr
from (
    WITH sma_10019_cte AS (
      SELECT
        category AS category_device__category
        , CASE WHEN case when view_item_count > 0 then category_device_key end IS NOT NULL THEN 1 ELSE 0 END AS __viewed_device_count
        , CASE WHEN case when view_item_count > 0 and oms_order_line_count_not_cancelled > 0 then category_device_key end IS NOT NULL THEN 1 ELSE 0 END AS __viewed_ordered_device_count_not_cancelled
      FROM `${PROJECT_ID}`.`c1_star`.`fct_category_device_activity` fct_category_device_activity_src_10000
    )
    SELECT
      COALESCE(subq_5.category_device__category, subq_10.category_device__category) AS category_device__category
      , MAX(subq_5.viewed_device_count) AS viewed_device_count
      , MAX(subq_5.viewed_ordered_device_count_not_cancelled) AS viewed_ordered_device_count_not_cancelled
      , MAX(CAST(subq_10.viewed_ordered_device_count_not_cancelled AS FLOAT64) / CAST(NULLIF(subq_10.viewed_device_count, 0) AS FLOAT64)) AS viewed_ordered_device_rate_not_cancelled
    FROM (
      SELECT
        category_device__category
        , SUM(__viewed_device_count) AS viewed_device_count
        , SUM(__viewed_ordered_device_count_not_cancelled) AS viewed_ordered_device_count_not_cancelled
      FROM sma_10019_cte
      GROUP BY
        category_device__category
    ) subq_5
    FULL OUTER JOIN (
      SELECT
        category_device__category
        , SUM(__viewed_ordered_device_count_not_cancelled) AS viewed_ordered_device_count_not_cancelled
        , SUM(__viewed_device_count) AS viewed_device_count
      FROM sma_10019_cte
      GROUP BY
        category_device__category
    ) subq_10
    ON
      subq_5.category_device__category = subq_10.category_device__category
    GROUP BY
      category_device__category
    
)
where viewed_device_count > 0
