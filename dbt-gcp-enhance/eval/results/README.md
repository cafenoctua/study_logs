# results

プロジェクトを消す前（クリーンアップ手順 B の 1）に書き出した採点の記録。2026-12-15。

| ファイル | 中身 |
|---|---|
| `attempts.csv` | `eval.attempts` の全行（527 行。フェーズ C の 80 行を 2026-12-15 に追記）。同じ `attempt_key` を採点し直した行（R2 の流し直し）も含む。集計では `scored_at` が最新の行を使う |
| `accuracy.csv` | `eval.accuracy`（構成 × 問い × 回答者 × 段階の正答率。混入を除く。202 行。フェーズ C の 40 行を追記） |

- 配列の列（`contamination_refs`）は `|` でつないだ
- Gemini の生の応答（`out/`）は git に入れていない
