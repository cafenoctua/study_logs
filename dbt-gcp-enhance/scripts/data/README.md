# scripts/data

GA4 のプロファイリングと、ダミーデータ・正解テーブルを作る SQL。実装は notes#108 の sub-issue（D1〜D5）。

## ファイル

| ファイル | 中身 | issue |
|---|---|---|
| `run.py` | SQL を順に `bq query` で実行するランナー | — |
| `00_profile_ga4.sql` | GA4 サンプルのキーの品質を調べる（読むだけ） | D1 notes#116 |
| `10_trap_params.sql` | 罠のパラメータ `src.trap_params` | D2 notes#117 |
| `11_ga4_base.sql` | GA4 の実キーを整えた中間テーブル（`truth.gen_ga4_*`）。キーの除外条件はここだけに書く | D2〜D4 |
| `20_pim.sql` | PIM（商品・履歴） | D3 notes#118 |
| `30_oms.sql` | OMS（受注・明細・返品） | D2 notes#117 |
| `40_crm.sql` | CRM（会員・端末）。truth にだけ作る | D4 notes#119 |
| `45_check_sources.sql` | 一意性・罠の割合・再現性の検査（読むだけ） | D2〜D4 |
| `90_load_crm_phase_b.sql` | フェーズ B で CRM を src に投入する | D4 notes#119 |

## 実行のしかた

前提: `bq` CLI が使えて、ADC でログインしていること。ジョブは `--project` のプロジェクトで実行される。

```sh
cd dbt-gcp-enhance/scripts/data

# GA4 のプロファイリング（読むだけ。合計約 3.2 GB をスキャンする）
python3 run.py --project <PROJECT_ID> 00_profile_ga4.sql

# 何も実行せずにスキャン量だけ見る
python3 run.py --project <PROJECT_ID> --dry-run 00_profile_ga4.sql

# フェーズ A: ダミーソースと正解を作る（10〜89 を番号順に。src と truth のデータセットが必要）
python3 run.py --project <PROJECT_ID>

# フェーズ B: CRM を src に投入する
python3 run.py --project <PROJECT_ID> 90_load_crm_phase_b.sql
```

- `uv run run.py ...` でも動く（標準ライブラリだけ）
- `PROJECT_ID` を環境変数に入れておけば `--project` は省ける

### ランナーの約束

- SQL の中の `${PROJECT_ID}` を `--project` の値に置き換える
- 1ファイルを「行末の `;`」で文に分け、文ごとに `bq query --use_legacy_sql=false` を呼ぶ（結果は文ごとに表示）
- ファイルを省略すると `[1-8][0-9]_*.sql` を番号順に実行する。`00`（プロファイリング）と `90`（フェーズ B）は明示して実行する
- `--dry-run`: `bq` に `--dry_run` を渡す。何も作らない
  - 作成先のデータセットや、前のファイルが作るテーブルがまだないと失敗する
- `--check`: 生成テーブル（`${PROJECT_ID}.src.xxx` など）への参照を、そのテーブルを作る SELECT の CTE に展開してから dry run する
  - データセットがまだなくても、公開データだけで SQL を検証できる。課金はされない
  - `python3 run.py --check --billing-project <dry run を投げるプロジェクト>`
  - テーブルを作る文は `CREATE OR REPLACE TABLE \`${PROJECT_ID}.<dataset>.<table>\` AS` の形で書く（この形を見て展開する）
- `--print-sql`: `bq` に渡す SQL を表示する

## 作るテーブル

dbt が読むのは `src` だけ（Terraform で dbt の SA に `src` の閲覧権限だけを渡している）。罠の答え（フラグ）は `truth` に分けて置く。

| テーブル | 中身 |
|---|---|
| `src.trap_params` | 罠の割合（1行）と `hash_salt` |
| `src.pim_products` | 商品の現在の状態（`product_id`・名前・カテゴリ・定価・更新日時） |
| `src.pim_product_history` | 届いた履歴を積んだもの（`valid_from` / `valid_to` / `recorded_at`）。訂正の前後が両方ある |
| `src.oms_orders` | 注文ヘッダ（`order_id` = GA4 の `transaction_id`、`ga_client_id` = `user_pseudo_id`、状態・金額） |
| `src.oms_order_lines` | 注文明細（商品・数量・単価・金額） |
| `src.oms_returns` | 返品（明細の1行の一部または全部） |
| `src.crm_members` | 会員（フェーズ B で投入）。同じ人物の2つの ID は `email_hash` が同じ |
| `src.crm_member_devices` | 会員と端末（`user_pseudo_id`）の紐づけと `linked_at`（フェーズ B で投入） |
| `truth.gen_ga4_*` | GA4 の実キーを整えた中間テーブル（端末・商品・取引・取引の商品） |
| `truth.gen_pim_history` | 正しい版と誤りの版（`is_true_version` / `is_erroneous` / `is_correction`） |
| `truth.gen_oms_orders` / `_order_lines` / `_returns` | 罠のフラグつきの注文（GA4 にだけあるテスト注文も `in_oms = FALSE` で含む） |
| `truth.gen_crm_members` / `_member_devices` | 人物 ID（`person_id`）と罠のフラグつきの CRM |

### 作り方の決めごと

- 乱数は使わない。各行の抽選は `FARM_FINGERPRINT(hash_salt || 用途 || GA4 の実キー)` で決まる。再実行で同じデータになる
- 日付は America/Los_Angeles で切る（GA4 の `event_date` と合わせる）。PIM の改定は LA の0時に効く
- 金額は NUMERIC（USD）。OMS の単価は、注文した時点の PIM の正しい定価
  - このため、価格改定のあとの注文は GA4 の価格と OMS の単価がずれる（GA4 は固定の公開データなので直せない）
- 売上（正解）は「OMS の明細金額の合計（税・送料を含まない）。cancelled の注文は除く」とする

### 罠の入れ方

| ソース | 罠 | 入れ方 |
|---|---|---|
| CRM | 会員の割合 30% | `user_pseudo_id` ごとに抽選 |
| CRM | 平均 1.5 端末 | 会員の端末を hash 順に並べ、確率 1/1.5 で新しい人物を始める |
| CRM | 同じ人物の2会員 ID 2% | 人物ごとに抽選。2つ目の ID は 10〜60 日後に登録し、人物の最初の端末に紐づく |
| CRM | 後から判明する紐づけ 20% | 紐づけごとに抽選。`linked_at` を端末の最後のイベントの 1〜14 日後にする |
| OMS | 計測漏れ 5% | GA4 の取引を雛形に、1〜3日ずらした9桁 ID の注文を OMS にだけ作る |
| OMS | テスト注文 1% | GA4 の取引ごとに抽選。半分は OMS にない、半分は OMS で `cancelled` |
| OMS | 部分返品 8% | 有効な注文ごとに抽選。明細の1行から数量の一部か全部を返す（3〜20日後） |
| OMS | 金額差 10% | 注文ごとに抽選。送料（4.99 / 7.99 / 9.99）と税 10% が `total_amount` にのる |
| PIM | 価格改定 20% | 商品ごとに抽選。2020-11-15〜2021-01-15 に 0.8 / 0.9 / 1.1 / 1.2 倍 |
| PIM | カテゴリの付け替え 5% | 商品ごとに抽選。2020-11-08〜2021-01-24 に別のカテゴリへ |
| PIM | あとから届く訂正 2% | 商品ごとに抽選。履歴の1行が誤り（価格10倍か別カテゴリ）で届き、7〜60日後に訂正の行が届く |

割合は `45_check_sources.sql` の2つ目の結果で確かめる。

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
