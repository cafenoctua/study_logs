# Raw Vault（`raw_vault`）

C2（Raw Vault の上に直接 Graph）と C3（Raw Vault → Information Mart）で共有する Raw Vault。M5（cafenoctua/notes#125）。
フェーズ A の注文・商品・端末だけ。会員（CRM）はフェーズ B（cafenoctua/notes#129）で足す。

- [datavault4dbt](https://github.com/ScalefreeCOM/datavault4dbt) 2.4.0（`packages.yml`。2026-12 時点の最新）。dbt Fusion 2.0.14 で確認
- 内部層なので contract は付けない。テストだけ
- 置き場所はすべて `raw_vault`（モデルの `config(schema='raw_vault')`）。タグは `raw_vault`
- 入力は c1_star の staging（`stg_oms_*`・`stg_pim_*`）。`src` は staging を通して読む

```sh
cd dbt-gcp-enhance/dbt
$DBT deps                                   # datavault4dbt を入れる（dbt_packages/ は git に入れない）
$DBT build -s tag:raw_vault                 # stage（view）→ Hub・Link・Satellite（incremental）→ テスト
$DBT build -s tag:raw_vault --full-refresh  # 列を変えたとき
```

## モデル

```text
            hub_device
                ^
                │
         link_order_device
                │
                v
            hub_order <──────────── nh_link_return ──────> hub_product
             ^    ^                   │                     ^   ^   ^
             │    │                   v                     │   │   │
     sat_order    └──── link_order_product ─────────────────┘   │   │
                         ^ (line_number)                        │   │
                         │                          sat_product ┘   │
                   sat_order_line                       sat_product_state
```

| モデル | 種類 | grain（1行 =） | 入力（stage） |
|---|---|---|---|
| `hub_order` | Hub | 1注文 ID | 注文・明細・返品 |
| `hub_product` | Hub | 1商品 ID | PIM の商品・履歴、OMS の明細・返品 |
| `hub_device` | Hub | 1端末（`user_pseudo_id`） | 注文 |
| `link_order_product` | Link | 1明細（注文 × 商品 × `line_number`） | 明細 |
| `link_order_device` | Link | 1注文 × 注文した端末 | 注文 |
| `nh_link_return` | non-historized link | 1返品 | 返品 |
| `sat_order` | Satellite（`hub_order`） | 1注文 × 届いた時点 | 注文 |
| `sat_order_line` | Satellite（`link_order_product`） | 1明細 × 届いた時点 | 明細 |
| `sat_product` | Satellite（`hub_product`） | PIM の履歴の届いた1行（版 × 届いた時点） | PIM の履歴 |
| `sat_product_state` | Satellite（`hub_product`） | 1商品 × 届いた時点 | PIM の商品（`pim_products`） |

stage（`stage/`。view）

| モデル | 入力 | 付けるもの |
|---|---|---|
| `stg_dv_oms_orders` | `stg_oms_orders` | `hk_order_h`・`hk_device_h`・`hk_order_device_l`・`hd_order_s` |
| `stg_dv_oms_order_lines_prep` | `stg_oms_order_lines` + `stg_oms_orders.ordered_at` | （ldts 用に `ordered_at` を付けるだけ） |
| `stg_dv_oms_order_lines` | `stg_dv_oms_order_lines_prep` | `hk_order_h`・`hk_product_h`・`hk_order_product_l`・`hd_order_line_s` |
| `stg_dv_oms_returns` | `stg_oms_returns` | `hk_return_nl`・`hk_order_h`・`hk_product_h`・`hk_order_product_l` |
| `stg_dv_pim_products` | `stg_pim_products` | `hk_product_h`・`hd_product_state_s` |
| `stg_dv_pim_product_history` | `stg_pim_product_history` | `hk_product_h`・`hd_product_s` |

## 決めたこと

### ハッシュ・ldts・rsrc

- ハッシュは datavault4dbt の既定のまま（`dbt_project.yml` に vars を足していない）
  - MD5 の16進文字列（`TO_HEX(MD5(...))`）。複数列は `||` でつなぐ
  - ハッシュキーの入力は大文字にそろえ、前後の空白を除く（`hashkey_input_case_sensitive: false`）。hashdiff は大文字小文字を区別する
  - 名前は `hk_<名>_h`（Hub）、`hk_<名>_l`（Link）、`hk_<名>_nl`（non-historized link）、`hd_<名>_s`（hashdiff）
- `hk_order_product_l` は `order_id`・`product_id`・`line_number` の順。明細の stage と返品の stage で同じ列・同じ順にしてあるので、返品から明細を指せる
- ldts（load date timestamp）は、ソースで行ができた・届いた時刻にした
  - ダミーは一度に投入するので、本当の取り込みの時刻を使うと全行が同じ時刻になり、あとから届いた訂正を ldts で区別できない。取り込みの時刻の代わりに、ソースの時刻で「届いた順」を表す
  - 注文 `ordered_at`、明細 注文の `ordered_at`、返品 `returned_at`、PIM の商品 `updated_at`、PIM の履歴 `recorded_at`
  - `dim_product_scd2`（snapshot）の `updated_at: recorded_at` と同じ考え方
  - 決定的なので、作り直しても同じ ldts になる（`current_timestamp()` を使わない）
- rsrc は src のテーブル名（`src.oms_orders` など）の固定値

### 生のデータを残す（業務の規則を入れない）

- Satellite と Link の属性は、src にある列だけ。staging で足した列（`is_cancelled`・`is_current_record`・`history_record_id`・`product_version_key`・`order_line_id`・`return_date`）は入れない。Information Mart（C3）や C2 の view で作る
- テスト注文・キャンセルも、そのまま残す。キャンセルは `sat_order.order_status = 'cancelled'` の行（16件）。GA4 にだけあるテスト注文は OMS にないので Vault にも出てこない
- ソース（OMS）には注文の状態の変更の履歴がないので、`sat_order` は今は1注文1行
- PIM のあとから届く訂正（下）

### PIM の版と、あとから届く訂正（`sat_product`）

- `sat_product` は PIM の履歴の届いた行をすべて持つ（1,791 行 = `pim_product_history` の全行）
- 親は `hub_product`、ldts は `recorded_at`。1商品に版（`valid_from`〜`valid_to`）が複数あるので、hashdiff に `valid_from`・`valid_to` も入れた（版が違えば別の内容として積まれる）
- 訂正は、同じ `valid_from` で ldts が後の行になる。誤りの行も消さない（訂正のある版 32、訂正の行 32）
- 1つの版の今の正は「`hk_product_h` × `valid_from` ごとに ldts が最大の行」。これが `stg_pim_product_versions`・`dim_product_scd2`（`dbt_valid_to IS NULL`）の 1,759 行と一致する（下の突き合わせ）
- datavault4dbt の `sat_v1`（ldts から ledts を出す view）は作らなかった。`sat_v1` は親のハッシュキーごとに ldts を並べるので、1商品に版が複数ある `sat_product` では、別の版の行で ledts が切れてしまう。版ごとの ledts は下の C2 の例のように `PARTITION BY hk_product_h, valid_from` で出す
- `sat_product_state` は `pim_products`（商品名と、その時点のカテゴリ・定価）。商品名は `pim_products` にしかない

### Hub と Link

- Hub は、そのビジネスキーが現れるソースすべてから積む（例: `hub_product` は PIM の商品・履歴と OMS の明細・返品）。Link の外部キーが必ず Hub にあるようにするため。ldts と rsrc は最初に現れた行のもの
- `hub_device` は今は OMS の注文からだけ積む（GA4 の端末・セッションは M5 の範囲の外）
- 明細は `link_order_product` に `line_number` を dependent child key として持たせた（ハッシュの入力にも入れ、列としても持つ）。同じ注文に同じ商品の明細が複数あっても1行ずつになる
- 返品は起きたら変わらない出来事なので、Satellite に分けずに non-historized link（`nh_link_return`）にした。返品した明細を指す `hk_order_product_l` も持つ
- ghost record（未知・誤りのダミー行）は作らない（stage の `enable_ghost_records: false`）。PIT を作らないので要らず、Hub・Satellite の件数がソースとそのまま合う

### incremental

- Hub・Link・Satellite は datavault4dbt の既定どおり incremental（insert だけ）。初回は全件、2回目以降は Hub・Link は新しいキーだけ、Satellite は内容が変わった行だけを足す
- 同じデータで2回 build しても件数は変わらない（確かめた）
- 列を変えたら `--full-refresh` で作り直す

## Fusion で気をつけること（2.0.14 + datavault4dbt 2.4.0）

- datavault4dbt の [Fusion compatibility](https://www.datavault4dbt.com/documentation/general-usage-notes/fusion-compatibility/) では、BigQuery の `stage` と `control_snap_v0` が Fusion の静的解析を通らない
  - マクロが `get_static_analysis_config()` で自動で `static_analysis='off'` にする（`datavault4dbt.enable_static_analysis_overwrite`、既定 true）。念のため、stage のモデルの `config` にも `static_analysis='off'` を書いた
  - Hub・Link・Satellite（`hub`・`link`・`nh_link`・`sat_v0`）はオンのままで通る。静的解析がオフの stage を読んでも build は通った
  - 「stage モデルは seed から読まない」（BigQuery）は、ダミーを SQL で作っているので当たらない
- stage はソースの列を `adapter.get_columns_in_relation` で取りに行く。ネットにつながない compile（`DBT_GCP_PROJECT=dummy-project $DBT compile --static-analysis baseline`）では raw_vault のモデルが失敗する（stage を読む Hub なども失敗した）ので、`--exclude tag:raw_vault` を付ける
- 以下は Fusion ではなく datavault4dbt の仕様
  - stage はソースの列名を大文字にして出力する（`process_columns_to_select`）。BigQuery の列名は大文字小文字を区別しないので、Hub・Satellite 側は小文字の名前で読める。stage の YAML には、マクロが足す列（ldts・rsrc・ハッシュ）の description だけを書いた
  - ldts に列名だけを書くと、その元の列が stage の出力から消える（`copy_rsrc_ldts_input_columns` の既定 false）。`ordered_at` などは Satellite の属性にも使うので、`'timestamp(ordered_at)'` のように式で渡した（`dbt_project.yml` の vars を変えずに済む）
  - stage の prejoin は ldts を計算したあとに効くので、ldts に使う列（明細の `ordered_at`）は prejoin では付けられない。前の層（`stg_dv_oms_order_lines_prep`）で付けた
  - パッケージにも `generate_schema_name` があるが、ルートのプロジェクトのもの（許可したデータセットだけを通す）が優先される（確かめた）

## BigQuery での突き合わせ（オンデマンド）

件数（`dbt build -s tag:raw_vault` のあと）

| 確かめたこと | Vault | staging / src |
|---|---|---|
| `hub_order` vs 注文・明細・返品の `order_id` の distinct | 4,681 | 4,681（全件一致） |
| `hub_product` vs PIM の商品・履歴、明細・返品の `product_id` の distinct | 1,393 | 1,393（全件一致） |
| `hub_device` vs 注文の `user_pseudo_id` の distinct | 3,682 | 3,682 |
| `link_order_product` vs 明細 | 13,908 | 13,908 |
| `link_order_device` vs 端末のある注文 | 4,681 | 4,681 |
| `nh_link_return` vs 返品 | 396 | 396 |
| `sat_order` vs 注文（うち `cancelled`） | 4,681（16） | 4,681（16） |
| `sat_order_line` vs 明細 | 13,908 | 13,908 |
| `sat_product` vs PIM の履歴の全行 | 1,791 | 1,791 |
| `sat_product` の版（`hk_product_h` × `valid_from`）vs `stg_pim_product_versions` | 1,759 | 1,759 |
| 訂正のある版・訂正の行 | 32・32 | 1,791 − 1,759 = 32 |
| 版ごとに ldts が最大の行 vs `stg_pim_product_versions`（定価・カテゴリ・期間・`recorded_at`） | 1,759 行すべて一致 | |
| `sat_product_state` vs `pim_products` | 1,393 | 1,393 |

C3 の Information Mart で C1 のスターを組み直せるか（Vault だけから組んだ SQL を `c1_star` と `EXCEPT DISTINCT` で両方向に比べた）

| C1 のモデル | 行数 | 片方にしかない行 |
|---|---|---|
| `fct_order_lines`（`product_version_key` も） | 13,908 | 0 / 0 |
| `fct_orders`（`session_key`・`is_measured_in_ga4` を除く） | 4,681 | 0 / 0 |
| `fct_returns` | 396 | 0 / 0 |
| `dim_product` | 1,393 | 0 / 0 |
| `dim_product_version`（`previous_list_price` も） | 1,759 | 0 / 0 |

- `fct_orders.session_key`・`is_measured_in_ga4` と、`fct_sessions`・`fct_item_views`・`fct_category_device_activity` は GA4 から作るので、この Vault だけでは組めない（GA4 は M5 の範囲の外）

## C2・C3 への引き継ぎ

C3（Information Mart）

- 上の突き合わせで使った組み方
  - 版: `sat_product` を `hk_product_h`・`valid_from` ごとに ldts が最大の行に絞る。`product_version_key` は `stg_pim_product_history` と同じ式（`product_id|valid_from の America/Los_Angeles の日付`）で作る
  - 明細: `link_order_product` + `sat_order_line` + `hub_order`・`hub_product`。注文の時刻・端末は `sat_order` と `link_order_device` → `hub_device`。版は `valid_from <= ordered_at < valid_to` で引く
  - `order_line_id`（`order_id-line_number`）・`is_cancelled`・`return_date` は Mart で作る（staging と同じ式）
  - Satellite は今は1キー1行だが、組むときは「キーごとに ldts が最大の行」に絞っておく（内容が変わる行が届いたときに壊れない）
- `dim_product_scd2` の `dbt_valid_from` / `dbt_valid_to` に当たるのは、版ごとの ldts と次の ldts（下の C2 の例の `ledts`）。snapshot は訂正の前の内容を見ていないので、Vault のほうが誤りの行の分だけ情報が多い
- GA4 由来の列・ファクトは、GA4 の staging を直接使うか、別に Vault を足す

C2（Raw Vault の上に直接 Graph）

- Hub と Link をノードにし、Link から Hub へ多対一のエッジを張る。`link_order_product` は `hk_order_h`・`hk_product_h`、`link_order_device` は `hk_order_h`・`hk_device_h`、`nh_link_return` は `hk_order_h`・`hk_product_h`・`hk_order_product_l`
- Satellite の有効期間の view は `c2_graph` に置く。`sat_product` は2つの時間軸を持つ
  - 業務の有効期間: `valid_from` / `valid_to`（PIM の版）
  - 知っていた期間: ldts と、同じ版の次の ldts（訂正で置き換えられた時刻）

```sql
select
    hk_product_h,
    valid_from as effective_from,
    valid_to as effective_to,
    ldts,
    lead(ldts) over (partition by hk_product_h, valid_from order by ldts) as ledts,  -- NULL = 今の正
    list_price,
    category
from raw_vault.sat_product
```

- `sat_order`・`sat_order_line`・`sat_product_state` は1キーにつき版が1つなので、`lead(ldts) over (partition by <親のハッシュキー> order by ldts)` で足りる

フェーズ B（cafenoctua/notes#129）

- `hub_device` に CRM の端末の stage を source_models として足し、`hub_member`・`sat_member`・`link_member_device`・Same-As Link を足す。今ある Hub・Link・Satellite は変えずに済むはず
