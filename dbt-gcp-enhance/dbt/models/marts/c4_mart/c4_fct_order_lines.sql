-- 注文明細。C1 のスターの fct_order_lines を写し、person_key だけを c4_fct_orders（会員の Vault から付けた注文の人物）から付け直す
select l.* replace (o.person_key as person_key)
from {{ ref('fct_order_lines') }} as l
left join {{ ref('c4_fct_orders') }} as o on o.order_id = l.order_id
