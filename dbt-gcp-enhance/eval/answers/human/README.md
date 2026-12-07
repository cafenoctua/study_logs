# answers/human

人が書いた回答 SQL を置く。1構成 × 1問 = 1ファイル。

```
answers/human/<構成>/<問い>.sql
例: answers/human/C0/K1.sql, answers/human/C4/R2.sql
```

- 構成: `C0` `C1` `C2` `C3` `C4`（大文字）
- 問い: `K1` `K2` `G1` `G2` `T1` `T2` `R1` `R2`（大文字）
- 構成のフォルダは、最初の回答を置くときに作る
- 1ファイルに SELECT を1本。プロジェクト ID は `${PROJECT_ID}` と書く（採点時に置き換える）
- 読んでよいのは、その構成の公開層（Mart と Graph。C2 は Graph と履歴 view）だけ。`src`・`truth`・staging・Vault は読まない
- 問いの文は Gemini と同じ `specs/prompts_ja.yaml`。列名はそこの `output_columns` にそろえる（大文字小文字は問わない）
- 人の回答は試行1回・段階 `n/a` として記録する

採点:

```sh
uv run dbt-gcp-eval score-human --project <PROJECT_ID>              # 全部
uv run dbt-gcp-eval score-human --project <PROJECT_ID> --config C0  # 構成を絞る
```
