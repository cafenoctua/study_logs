#!/usr/bin/env bash
# フェーズ E4 改: 囮16個に「非推奨。定義が違う」の説明を付ける（e4r_decoys_desc の前に流す）
set -euo pipefail
P="${PROJECT_ID:?PROJECT_ID を設定してください}"
d() { bq update --description "$2" "$P:c1_star.$1" >/dev/null; }
for t in orders order_items products members web_sessions returns; do
  d "$t" "非推奨。旧システム向けの別名。分析には c1_star の fct_* / dim_* を使う"
done
d sales_daily_by_category "非推奨。キャンセルされた注文を含む。売上には fct_order_lines を使う"
d category_funnel "非推奨。購入者にキャンセルされた注文を含む。CVR には fct_category_device_activity を使う"
d member_rank_sales "非推奨。キャンセルされた注文を含み、会員でない注文を含まない"
d order_kpi_daily "非推奨。注文額に税・送料を含む（total_amount）。日別の平均"
d sales_by_category_monthly "非推奨。カテゴリは現在のカテゴリ（購入した時点のカテゴリではない）"
d product_price_changes "非推奨。改定の時刻に、データが届いた時刻を使っている（効き始めの時刻ではない）"
d customer_first_purchase "非推奨。端末単位（名寄せしていない）"
d product_next_purchase "非推奨。端末単位（名寄せしていない）。キャンセルされた注文を含む"
d order_lines_enriched "非推奨。order_date が UTC の日付"
d orders_latest "非推奨。2020-12-15 で更新が止まっている"
