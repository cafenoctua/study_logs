-- X5（C4: スターのテーブル。注文とセッションの時刻は Graph のプロパティにないので、Graph ではなくテーブルを SQL で JOIN する）: 2回以上注文した人物の、1回目の注文のあとから2回目の注文までのセッション数（ランク別）
-- 注文の順番は person_key で付ける（端末で付けると、別の端末の注文を見落とす）
with numbered as (
    select
        o.person_key,
        o.ordered_at,
        row_number() over (partition by o.person_key order by o.ordered_at, o.order_id) as seq
    from `${PROJECT_ID}`.`c4_mart`.`fct_orders` as o
    where not o.is_cancelled and o.person_key is not null
),

windows as (
    select
        person_key,
        max(if(seq = 1, ordered_at, null)) as first_at,
        max(if(seq = 2, ordered_at, null)) as second_at
    from numbered
    group by person_key
    having second_at is not null
),

per_person as (
    select
        w.person_key,
        count(s.session_key) as sessions_between
    from windows as w
    left join `${PROJECT_ID}`.`c4_mart`.`fct_sessions` as s
        on s.person_key = w.person_key
        and s.session_start_at > w.first_at
        and s.session_start_at <= w.second_at
    group by w.person_key
)

select
    m.member_rank,
    count(*) as persons,
    sum(p.sessions_between) as sessions,
    round(avg(p.sessions_between), 4) as avg_sessions_between
from per_person as p
inner join `${PROJECT_ID}`.`c4_mart`.`dim_member` as m using (person_key)
group by m.member_rank
