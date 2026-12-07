# scripts/data

GA4 のプロファイリングと、ダミーデータ・正解テーブルを作る SQL。実装は notes#108 の sub-issue（D1〜D5）。

## ファイル

| ファイル | 中身 | issue |
|---|---|---|
| `run.py` | SQL を順に `bq query` で実行するランナー | — |
| `00_profile_ga4.sql` | GA4 サンプルのキーの品質を調べる（読むだけ） | D1 notes#116 |

## 実行のしかた

前提: `bq` CLI が使えて、ADC でログインしていること。ジョブは `--project` のプロジェクトで実行される。

```sh
cd dbt-gcp-enhance/scripts/data

# GA4 のプロファイリング（読むだけ。合計約 3.2 GB をスキャンする）
python3 run.py --project <PROJECT_ID> 00_profile_ga4.sql

# 何も実行せずにスキャン量だけ見る
python3 run.py --project <PROJECT_ID> --dry-run 00_profile_ga4.sql
```

- `uv run run.py ...` でも動く（標準ライブラリだけ）
- `PROJECT_ID` を環境変数に入れておけば `--project` は省ける

### ランナーの約束

- SQL の中の `${PROJECT_ID}` を `--project` の値に置き換える
- 1ファイルを「行末の `;`」で文に分け、文ごとに `bq query --use_legacy_sql=false` を呼ぶ（結果は文ごとに表示）
- ファイルを省略すると `[1-8][0-9]_*.sql` を番号順に実行する。`00`（プロファイリング）は明示して実行する
- `--dry-run`: `bq` に `--dry_run` を渡す。何も作らない
  - 作成先のデータセットや、前のファイルが作るテーブルがまだないと失敗する
- `--check`: 生成テーブル（`${PROJECT_ID}.src.xxx` など）への参照を、そのテーブルを作る SELECT の CTE に展開してから dry run する
  - データセットがまだなくても、公開データだけで SQL を検証できる。課金はされない
  - `python3 run.py --check --billing-project <dry run を投げるプロジェクト>`
  - テーブルを作る文は `CREATE OR REPLACE TABLE \`${PROJECT_ID}.<dataset>.<table>\` AS` の形で書く（この形を見て展開する）
- `--print-sql`: `bq` に渡す SQL を表示する

## D1 の結果（未実行）

> 検証用プロジェクトができたら `00_profile_ga4.sql` を実行し、ここに貼る。

### キーごとの品質（文4）

| キー | 範囲 | 件数 | NULL | 空文字 | `<Other>` | `(not set)` | 有効な値の種類 |
|---|---|---|---|---|---|---|---|
| `user_pseudo_id` | 全イベント | | | | | | |
| `user_id` | 全イベント | | | | | | |
| `ecommerce.transaction_id` | purchase | | | | | | |
| `items.item_id` | purchase | | | | | | |
| `items.item_id` | view_item | | | | | | |
| `items.item_category` | 全イベント | | | | | | |
| `ga_session_id` | 全イベント | | | | | | |

### 購入イベントと transaction_id（文5・6）

（ここに貼る）

### 数量・価格・カテゴリ（文7・8）

（ここに貼る）

### ダミー生成で使うキーと除外条件（暫定）

結果を見て見直す。今の仮置き:

- 無効値（NULL・空文字・`<Other>`・`(not set)`）のキーは使わない
- `transaction_id`: purchase イベントの有効な値だけを使う。同じ ID が複数イベントにあれば、最初のイベント（時刻 → `user_pseudo_id` 順）を正とする
- `items.item_id`: 有効な値だけを商品として使う。有効な商品がない購入には、代わりの商品を決定的に割り当てる
- `user_id`: 使わない（難読化で中身がない想定）
- 数量が NULL・0 以下なら 1。価格は商品ごとの最頻値（なければ決定的な仮の価格）
- セッションは `event_params` の `ga_session_id` で数える
