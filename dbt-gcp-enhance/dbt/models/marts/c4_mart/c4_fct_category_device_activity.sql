-- C1 のスターの fct_category_device_activity をそのまま写す（フェーズ A の C4 は C1 と同じ中身。README.md の「使い回し方」）
select * from {{ ref('fct_category_device_activity') }}
