{{
  config(
    partition_by={'field': 'view_date', 'data_type': 'date'},
    cluster_by=['product_id']
  )
}}

-- GA4 の view_item イベントの items（nh_link_ga4_event_item のうち、イベント名が view_item のもの）。1行 = 1イベントの1商品
-- event_item_key（event_key-item_index）・session_key（user_pseudo_id-ga_session_id）は staging と同じ式
select
    concat(e.event_key, '-', cast(i.item_index as string)) as event_item_key,
    e.event_key,
    d.user_pseudo_id,
    concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key,
    -- item_id が無効値の要素は hk_product_h が unknown key で hub_product に当たらないので NULL
    p.product_id,
    e.event_at as viewed_at,
    e.event_date as view_date
from {{ ref('nh_link_ga4_event_item') }} as i
inner join {{ ref('nh_link_ga4_event') }} as e using (hk_ga4_event_nl)
inner join {{ ref('hub_device') }} as d on d.hk_device_h = e.hk_device_h
left join {{ ref('hub_session') }} as s on s.hk_session_h = e.hk_session_h
left join {{ ref('hub_product') }} as p on p.hk_product_h = i.hk_product_h
where e.event_name = 'view_item'
