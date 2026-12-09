-- 日付のディメンション。C1 の dim_date と同じ式（どのテーブルも読まない）。期間は PIM の最初の版（2020-01-01）から 2021-12-31 まで
select
    date_day,
    extract(year from date_day) as year,
    extract(quarter from date_day) as quarter,
    extract(month from date_day) as month,
    format_date('%Y-%m', date_day) as year_month,
    date_trunc(date_day, week(monday)) as week_start_date,
    extract(dayofweek from date_day) as day_of_week,
    format_date('%a', date_day) as day_of_week_name,
    extract(dayofweek from date_day) in (1, 7) as is_weekend
from unnest(generate_date_array(date '2020-01-01', date '2021-12-31')) as date_day
