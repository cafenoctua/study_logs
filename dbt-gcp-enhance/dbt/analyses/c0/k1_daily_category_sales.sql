-- K1（C0: 素の SQL）: 2020-12 のカテゴリ別日次売上
-- 売上 = OMS の明細金額の合計（税・送料を含まない）。キャンセル（テスト注文）を除く。カテゴリは現在の値
select
    l.order_date,
    p.category,
    sum(l.line_amount) as sales_amount
from {{ ref('fct_order_lines') }} as l
inner join {{ ref('dim_product') }} as p using (product_id)
where not l.is_cancelled
  and l.order_date between date '2020-12-01' and date '2020-12-31'
group by l.order_date, p.category
order by l.order_date, p.category
