-- 届いた履歴の行をそのまま残す（訂正の前後の両方）。どの行が今の正かを is_current_record で示す
select
    to_hex(md5(concat(
        product_id, '|', cast(valid_from as string), '|', cast(recorded_at as string)
    ))) as history_record_id,
    -- 有効期間の版のキー（同じ版に、誤りの行と訂正の行がありうる）
    concat(product_id, '|', format_timestamp('%Y%m%d', valid_from, 'America/Los_Angeles')) as product_version_key,
    product_id,
    list_price,
    category,
    valid_from,
    valid_to,
    recorded_at,
    -- 同じ版のうち最後に届いた行を正とする（あとから届いた訂正が勝つ）
    row_number() over (
        partition by product_id, valid_from
        order by recorded_at desc
    ) = 1 as is_current_record
from {{ source('src', 'pim_product_history') }}
