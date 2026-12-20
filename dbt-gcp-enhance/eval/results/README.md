# results

プロジェクトを消す前（クリーンアップ手順 B の 1）に書き出した採点の記録。2026-12-15。

| ファイル | 中身 |
|---|---|
| `attempts.csv` | `eval.attempts` の全行（1,147 行。フェーズ C の 80 行を 2026-12-15 に、フェーズ D の 132 行とフェーズ E の 488 行を 2026-12-20 に追記）。同じ `attempt_key` を採点し直した行（R2 の流し直し）も含む。集計では `scored_at` が最新の行を使う |
| `accuracy.csv` | `eval.accuracy`（構成 × 問い × 回答者 × 段階の正答率。混入を除く。332 行。フェーズ C の 40 行、フェーズ D の 32 行、フェーズ E の 98 行を追記。フェーズ D の gemini の行は試行 1〜6（列を足す前と後）をまとめた値なので、前後を分けるときは attempts.csv の trial で分ける） |

- 配列の列（`contamination_refs`）は `|` でつないだ
- Gemini の生の応答（`out/`）は git に入れていない

## フェーズ E（機能別に効果を測る。cafenoctua/notes#155）

- `context_stage` にバリアントの ID（`e1_tables` など。`specs/phase_e.yaml`）が入る。`config` は採点の正解と混入の判定に使った構成
- 各バリアント × 問い × 5試行。`e4_crowded` だけ 38 行（429 で落ちた2試行は、囮に説明を付けたあとなので流し直していない。K1 の試行1は囮に説明を付ける前の動作確認）

| 実験 | バリアント | 正解 |
|---|---|---|
| E1 Measures（F1〜F6） | e1_tables / e1_graph / e1_both | 30/30 / 25/30 / 20/30（誤りはすべて NULL キーの行が1行多いだけ） |
| E2 Graph（H1〜H6） | e1_tables / e1_graph / e1_both | 30/30 / 30/30 / 30/30 |
| E5 モデリング（A・B の8問） | e5_staging / e5_staging_glossary / e5_mart / e5_mart_glossary | 14/40 / 29/40 / 28/40 / 38/40 |
| E3 定義の置き場（8問） | e5_mart（列の説明だけ）/ e5_mart_glossary / e3_instruction | 28/40 / 38/40 / 40/40 |
| E4 探索（8問。公開層10 + 囮90） | e4_crowded / e4_crowded_desc | 34/38 / 37/40（囮を参照した回答は0） |
| E6 Data Vault（P1〜P3） | e6_star / e6_vault | 5/15（P1 だけ）/ 15/15 |
