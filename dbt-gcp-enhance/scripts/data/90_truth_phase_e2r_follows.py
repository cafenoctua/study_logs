"""フェーズ E2 改（cafenoctua/notes#165）の正解 truth_n9〜truth_n12。循環のあるフォローをたどる問い。

起点 A = 登録順で最初の会員。e2a_follows を読み、幅優先探索（訪れた会員は二度たどらない）で A からの最短の段数を出す。
SQL で書かないのは、BigQuery の再帰 CTE が再帰の中で DISTINCT・IN を使えず、循環のある関係で訪れた会員を除けないため
（段ごとに CTE を展開すると、クエリが複雑すぎて計画できない）。

    uv run --project ../../eval python 90_truth_phase_e2r_follows.py --project <PROJECT_ID>
"""

import argparse
from collections import deque

from google.cloud import bigquery

ap = argparse.ArgumentParser()
ap.add_argument("--project", required=True)
args = ap.parse_args()
bq = bigquery.Client(project=args.project)
P = args.project

a = list(bq.query(f"SELECT person_key FROM `{P}.c1_star.e2a_members` ORDER BY registered_at, person_key LIMIT 1").result())[0][0]
adj: dict[str, set[str]] = {}
nodes: set[str] = set()
for f, t in bq.query(f"SELECT follower_person_key, followee_person_key FROM `{P}.c1_star.e2a_follows`").result():
    adj.setdefault(f, set()).add(t)
    nodes |= {f, t}

dist = {a: 0}
q = deque([a])
while q:
    u = q.popleft()
    for v in adj.get(u, ()):
        if v not in dist:
            dist[v] = dist[u] + 1
            q.append(v)
reach = {k: d for k, d in dist.items() if k != a}
far = max(reach.values())
b = min(k for k, d in reach.items() if d == far)

tables = {
    # N9: A から B（A から最も遠い会員のうち person_key が最小の人）への最短の段数
    "truth_n9": ("shortest_hops INT64", [(reach[b],)]),
    # N10: A から1〜3段で行き着く会員の数
    "truth_n10": ("members INT64", [(sum(1 for d in reach.values() if d <= 3),)]),
    # N11: A から行き着く会員を、最短の段数別に数える
    "truth_n11": ("hops INT64, members INT64", sorted({(d, sum(1 for x in reach.values() if x == d)) for d in reach.values()})),
    # N12: フォローの関係がある会員のうち、A から何段たどっても行き着かない会員の数（A は除く）
    "truth_n12": ("members INT64", [(len(nodes - set(dist)),)]),
}
for name, (schema, rows) in tables.items():
    cols = [c.split()[0] for c in schema.split(", ")]
    values = ", ".join("(" + ", ".join(str(v) for v in r) + ")" for r in rows)
    bq.query(f"CREATE OR REPLACE TABLE `{P}.truth.{name}` ({schema}) AS SELECT * FROM UNNEST([STRUCT<{schema.replace(' INT64', ' INT64')}>{values}])").result()
    print(f"Created {P}.truth.{name}: {rows}")
print(f"A = {a}, B = {b}")
