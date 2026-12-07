{{ config(materialized='table', static_analysis='off') }}

-- GRAPH_EXPAND + AGG の動作確認用（--vars '{smoke_property_graph: true}' のときだけ有効）
-- 明細の粒度（数量・金額）と注文の粒度（注文数）を、fan-out させずに同時に集計する
select
  Products_category as category,
  AGG(OrderLines_total_quantity) as total_quantity,
  AGG(OrderLines_total_line_amount) as total_line_amount,
  AGG(Orders_order_count) as order_count
from GRAPH_EXPAND({{ graph_name('smoke_pg_order_lines') }})
group by category
