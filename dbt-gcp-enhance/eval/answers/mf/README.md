# answers/mf

MetricFlow（`mf query`）で解いた回答（U4 cafenoctua/notes#134）。`mf query --explain` が書いた SQL を、そのまま貼って包んだもの。

```sh
# dbt-metricflow は別の venv（dbt/README.md「MetricFlow の検証」）。Fusion が書いた target/semantic_manifest.json を読む
uv run dbt-gcp-eval score --project <PROJECT_ID> --config C1 --question K2 --answerer mf --sql-file answers/mf/C1/K2.sql
uv run dbt-gcp-eval score --project <PROJECT_ID> --config C1 --question T2 --answerer mf --sql-file answers/mf/C1/T2.sql
```

## 結果（C1 の semantic model。dbt-metricflow 0.16.0）

| 問い | 正解 | 人が書いた量 | mf が書いた SQL | 比べる相手: C1 の Measures + SQL |
|---|---|---|---|---|
| K2 | ○ | `mf query` 1本 + 列名をそろえて閲覧 0 を除く SELECT 6行 | 42行・JOIN 1（FULL OUTER）・20.5 MB | 12行・JOIN 0・20.5 MB |
| T2 | ○ | `mf query` 2本 + 前後に分ける SQL 約20行 | 51行（全体）・JOIN 2・0.5 MB | 30行・JOIN 1・0.6 MB |

- K2: metric の定義（ratio）だけで CVR が出る。足りないのは列名と「閲覧 0 のカテゴリを出さない」ことだけ
  - `--where "{{ Metric('viewed_device_count', group_by=[...]) }} > 0"` は、この semantic model ではカテゴリの粒度で書けなかった（entity `category_device` の粒度になる）
- T2: mf だけでは解けない。「改定の前と後」は版と版の比較で、metric の group-by では表せない
  - 版の一覧（dimension だけの query）と版ごとの数量（metric の query）を mf に書かせ、前後に分けるところは外の SQL。Measures（`GRAPH_EXPAND`）と同じ形になる
  - `valid_from` は semantic model の granularity が `day` なので、mf からは日（UTC）までしか取れない（`__second` は指定できない）。このデータでは同じ日に2つの改定がないので結果は変わらない
- 結論: MetricFlow を正本にしても、定義済みの metric をそのまま聞く問い（K2）は短くなるが、時点や版をまたぐ問い（T2）は Measures と同じく外の SQL が要る（H6）
