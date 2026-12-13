-- 返品。C1 のスターの fct_returns を写し、person_key だけを c4_fct_orders（会員の Vault から付けた注文の人物）から付け直す
select r.* replace (o.person_key as person_key)
from {{ ref('fct_returns') }} as r
left join {{ ref('c4_fct_orders') }} as o on o.order_id = r.order_id
