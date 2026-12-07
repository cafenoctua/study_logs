{{ config(materialized='property_graph', static_analysis='off') }}

-- property_graph materialization の動作確認用（--vars '{smoke_property_graph: true}' のときだけ有効）
-- 根のノードは OrderLines。Orders・Products に多対一でつながる
NODE TABLES (
  {{ ref('stg_oms_order_lines') }} AS OrderLines
    KEY (order_line_id)
    PROPERTIES (
      order_line_id,
      order_id,
      product_id,
      quantity,
      line_amount,
      MEASURE(SUM(quantity)) AS total_quantity,
      MEASURE(SUM(line_amount)) AS total_line_amount
    ),
  {{ ref('stg_oms_orders') }} AS Orders
    KEY (order_id)
    PROPERTIES (
      order_id,
      order_date,
      order_status,
      merchandise_amount,
      MEASURE(COUNT(order_id)) AS order_count,
      MEASURE(SUM(merchandise_amount)) AS total_merchandise_amount
    ),
  {{ ref('stg_pim_products') }} AS Products
    KEY (product_id)
    PROPERTIES (product_id, product_name, category)
)
EDGE TABLES (
  {{ ref('stg_oms_order_lines') }} AS OrderLineOrder
    KEY (order_line_id)
    SOURCE KEY (order_id) REFERENCES Orders (order_id)
    DESTINATION KEY (order_line_id) REFERENCES OrderLines (order_line_id)
    NO PROPERTIES,
  {{ ref('stg_oms_order_lines') }} AS OrderLineProduct
    KEY (order_line_id)
    SOURCE KEY (product_id) REFERENCES Products (product_id)
    DESTINATION KEY (order_line_id) REFERENCES OrderLines (order_line_id)
    NO PROPERTIES
)
