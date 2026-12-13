# Raw Vault（`raw_vault`）

C2（Raw Vault の上に直接 Graph）と C3（Raw Vault → Information Mart）で共有する Raw Vault。M5（cafenoctua/notes#125）。
フェーズ A の注文・商品（OMS・PIM）と、端末・セッション・イベント（GA4）。C3 は「すべての領域を Vault に通す」構成なので、GA4 も Vault に入れる。
フェーズ B の会員（CRM）は M9（cafenoctua/notes#129）で足した（下の「会員（CRM）」）。
C4（選択的 Vault）もフェーズ B（M10、cafenoctua/notes#130）から会員の部分（`hub_member`・`hub_device`・`link_member_device`・`sat_member`・`sal_member`）を読む。C4 のために Vault を複製はしていない（`models/marts/c4_mart/README.md`）。

- [datavault4dbt](https://github.com/ScalefreeCOM/datavault4dbt) 2.4.0（`packages.yml`。2026-12 時点の最新）。dbt Fusion 2.0.14 で確認
- 内部層なので contract は付けない。テストだけ
- 置き場所はすべて `raw_vault`（モデルの `config(schema='raw_vault')`）。タグは `raw_vault`
- 入力は c1_star の staging（`stg_oms_*`・`stg_pim_*`・`stg_ga4_*`・`stg_crm_*`）。`src` と GA4 は staging を通して読む（GA4 の staging は c1_star にテーブルとしてあるので、公開データセットを読み直さない）

```sh
cd dbt-gcp-enhance/dbt
$DBT deps                                   # datavault4dbt を入れる（dbt_packages/ は git に入れない）
$DBT build -s tag:raw_vault                 # stage（view）→ Hub・Link・Satellite（incremental）→ テスト
$DBT build -s tag:raw_vault --full-refresh  # 列を変えたとき
```

## モデル

```text
注文・商品（OMS・PIM）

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

GA4（端末・セッション・イベント）

   hub_device <── link_device_session ──> hub_session <── link_order_session ──> hub_order
       ^                                    ^
       │                                    │
       └────────── nh_link_ga4_event ───────┘
                          ^
                          │
                 nh_link_ga4_event_item ──────────────────────────────────────> hub_product

会員（CRM。フェーズ B）

   sat_member ──> hub_member <── link_member_device ──> hub_device
                   ^      ^             ^
     （本人）      │      │（代表）      │
                   sal_member      sat_member_device（linked_at）
```

| モデル | 種類 | grain（1行 =） | 入力（stage） |
|---|---|---|---|
| `hub_order` | Hub | 1注文 ID | 注文・明細・返品、GA4 の transaction_id |
| `hub_product` | Hub | 1商品 ID | PIM の商品・履歴、OMS の明細・返品、GA4 の items の item_id |
| `hub_device` | Hub | 1端末（`user_pseudo_id`） | 注文、GA4 のイベント、CRM の会員と端末の紐づけ |
| `hub_session` | Hub | 1セッション（`user_pseudo_id` × `ga_session_id`） | GA4 のセッション |
| `hub_member` | Hub | 1会員 ID（`member_id`） | CRM の会員、会員と端末の紐づけ |
| `link_order_product` | Link | 1明細（注文 × 商品 × `line_number`） | 明細 |
| `link_order_device` | Link | 1注文 × 注文した端末 | 注文 |
| `nh_link_return` | non-historized link | 1返品 | 返品 |
| `link_device_session` | Link | 1セッション × その端末 | GA4 のセッション |
| `link_order_session` | Link | GA4 で transaction_id が現れた注文 × セッションの組 | GA4 の transaction_id があるイベント |
| `nh_link_ga4_event` | non-historized link | 1イベント（端末・セッションと GA4 の値） | GA4 のイベント |
| `nh_link_ga4_event_item` | non-historized link | 1イベントの items の1要素（イベント・商品と GA4 の値） | GA4 のイベントの items |
| `link_member_device` | Link | 1会員 ID × 1端末 | CRM の会員と端末の紐づけ |
| `sal_member` | Same-As Link（手書き。table） | 1会員 ID と、その代表の会員 ID | `hub_member`・`sat_member`（Raw Vault） |
| `sat_order` | Satellite（`hub_order`） | 1注文 × 届いた時点 | 注文 |
| `sat_order_line` | Satellite（`link_order_product`） | 1明細 × 届いた時点 | 明細 |
| `sat_product` | Satellite（`hub_product`） | PIM の履歴の届いた1行（版 × 届いた時点） | PIM の履歴 |
| `sat_product_state` | Satellite（`hub_product`） | 1商品 × 届いた時点 | PIM の商品（`pim_products`） |
| `sat_member` | Satellite（`hub_member`） | 1会員 ID × 届いた時点 | CRM の会員 |
| `sat_member_device` | Satellite（`link_member_device`） | 1会員 × 1端末 × 届いた時点（`linked_at`） | CRM の会員と端末の紐づけ |

stage（`stage/`。view）

| モデル | 入力 | 付けるもの |
|---|---|---|
| `stg_dv_oms_orders` | `stg_oms_orders` | `hk_order_h`・`hk_device_h`・`hk_order_device_l`・`hd_order_s` |
| `stg_dv_oms_order_lines_prep` | `stg_oms_order_lines` + `stg_oms_orders.ordered_at` | （ldts 用に `ordered_at` を付けるだけ） |
| `stg_dv_oms_order_lines` | `stg_dv_oms_order_lines_prep` | `hk_order_h`・`hk_product_h`・`hk_order_product_l`・`hd_order_line_s` |
| `stg_dv_oms_returns` | `stg_oms_returns` | `hk_return_nl`・`hk_order_h`・`hk_product_h`・`hk_order_product_l` |
| `stg_dv_pim_products` | `stg_pim_products` | `hk_product_h`・`hd_product_state_s` |
| `stg_dv_pim_product_history` | `stg_pim_product_history` | `hk_product_h`・`hd_product_s` |
| `stg_dv_ga4_events` | `stg_ga4_events` | `hk_ga4_event_nl`・`hk_device_h`・`hk_session_h` |
| `stg_dv_ga4_sessions` | `stg_ga4_sessions`（キーと `session_start_at` だけを使う） | `hk_session_h`・`hk_device_h`・`hk_device_session_l` |
| `stg_dv_ga4_event_items` | `stg_ga4_event_items` | `hk_ga4_event_item_nl`・`hk_ga4_event_nl`・`hk_product_h` |
| `stg_dv_ga4_item_ids_prep` | `stg_ga4_event_items` の `item_id` がある要素 | （Hub に NULL を入れないために絞るだけ） |
| `stg_dv_ga4_item_ids` | `stg_dv_ga4_item_ids_prep` | `hk_product_h` |
| `stg_dv_ga4_purchases_prep` | `stg_ga4_events` の `transaction_id` があるイベント | （Hub・Link に NULL を入れないために絞るだけ） |
| `stg_dv_ga4_purchases` | `stg_dv_ga4_purchases_prep` | `hk_order_h`・`hk_session_h`・`hk_order_session_l` |
| `stg_dv_crm_members` | `stg_crm_members` | `hk_member_h`・`hd_member_s` |
| `stg_dv_crm_member_devices` | `stg_crm_member_devices` | `hk_member_h`・`hk_device_h`・`hk_member_device_l`・`hd_member_device_s` |

## 決めたこと

### ハッシュ・ldts・rsrc

- ハッシュは datavault4dbt の既定のまま（`dbt_project.yml` に vars を足していない）
  - MD5 の16進文字列（`TO_HEX(MD5(...))`）。複数列は `||` でつなぐ
  - ハッシュキーの入力は大文字にそろえ、前後の空白を除く（`hashkey_input_case_sensitive: false`）。hashdiff は大文字小文字を区別する
  - 名前は `hk_<名>_h`（Hub）、`hk_<名>_l`（Link）、`hk_<名>_nl`（non-historized link）、`hd_<名>_s`（hashdiff）
- `hk_order_product_l` は `order_id`・`product_id`・`line_number` の順。明細の stage と返品の stage で同じ列・同じ順にしてあるので、返品から明細を指せる
- ldts（load date timestamp）は、ソースで行ができた・届いた時刻にした
  - ダミーは一度に投入するので、本当の取り込みの時刻を使うと全行が同じ時刻になり、あとから届いた訂正を ldts で区別できない。取り込みの時刻の代わりに、ソースの時刻で「届いた順」を表す
  - 注文 `ordered_at`、明細 注文の `ordered_at`、返品 `returned_at`、PIM の商品 `updated_at`、PIM の履歴 `recorded_at`、GA4 のイベント・items `event_at`、GA4 のセッション 最初のイベントの `event_at`（`session_start_at`）、CRM の会員 `registered_at`、CRM の紐づけ `linked_at`
  - `dim_product_scd2`（snapshot）の `updated_at: recorded_at` と同じ考え方
  - 決定的なので、作り直しても同じ ldts になる（`current_timestamp()` を使わない）
- rsrc は source のテーブル名（`src.oms_orders`、GA4 は `ga4.events`）の固定値
- Hub の ldts・rsrc は「最初に現れた行」のもの。ダミーの OMS の注文は GA4 の purchase から作ってあるので、`ordered_at` と GA4 の purchase の `event_at` が同じ時刻になる（GA4 で計測された注文 4,429 件すべて）。同じ時刻のときにどちらの rsrc になるかは datavault4dbt の `ROW_NUMBER() OVER (PARTITION BY ハッシュキー ORDER BY ldts)` しだいで、決まっていない（ldts は同じ）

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

### GA4（端末・セッション・イベント）

- GA4 の staging（`stg_ga4_*`）がしていること（端末の ID が無効なイベントを除く、無効値を NULL にする、`event_key` を作る）はそのまま。Vault ではそれ以上に絞らない（イベント名でも絞らない）
- `hub_device` は OMS の注文と GA4 のイベントから積む（270,154 端末。注文のない端末も入る）。OMS の注文の端末はすべて GA4 にもある
- セッションは `hub_session`（ビジネスキー `user_pseudo_id` × `ga_session_id`）にした
  - GA4 の `ga_session_id` は端末の中でだけ一意なので、端末と組にする。`session_key`（`user_pseudo_id-ga_session_id`）は staging で作る文字列なので Vault には入れない。Mart で同じ式で作る
  - 入力は `stg_ga4_sessions` のキーだけ（ga_session_id があるイベントの組）。staging で集計した列（イベント数、最初のイベントの端末の種類など）は使わない
  - 端末への辺は `link_device_session`。セッションのビジネスキーに端末が含まれるので、組のハッシュキーは `hk_session_h` と同じ値になる
- セッションの Satellite は作らなかった
  - GA4 にはセッションの行がない。端末の種類・国・流入元・`ga_session_number` も、GA4 ではイベントごとの値
  - セッションの属性（開始・終了の時刻、イベント数、最初のイベントの端末の種類など）はイベントの集計で、集め方が規則になる。Raw Vault には入れず、Mart（C3）や C2 の view で作る
- イベントは起きたら変わらない出来事なので、Satellite に分けずに non-historized link（`nh_link_ga4_event`）にした
  - 端末・セッションのハッシュキーと、`stg_ga4_events` の列のうち GA4 にある値（`event_name`・`event_at`・`device_category`・`transaction_id` など）を持つ
  - GA4 にはイベントの ID がないので、staging の `event_key` をハッシュの入力にし、列としても持つ（`fct_item_views` の `event_key`・`event_item_key` を作るため）
- items は `nh_link_ga4_event_item`（1行 = 1イベントの items の1要素）。イベント（`hk_ga4_event_nl`）と商品（`hk_product_h`）を指す
  - すべてのイベント名の items を持つ（view_item 2,748,246・add_to_cart・purchase など）。閲覧だけに絞るのは Mart
  - 端末・セッションは items を持つイベントからたどる。`stg_ga4_event_items` には `ga_session_id` がなく、items に同じキーを持たせるには staging の `session_key` を分解することになるため
  - `item_id` が無効値（NULL）の要素（130,641 行。ほとんどが view_promotion）も残す。そのときの `hk_product_h` は datavault4dbt の unknown key（`'0'` が 32 個）で、`hub_product` にはない（ghost record を作らないので）。`relationships` のテストはこのキーを除いて見る
- 注文と GA4 は `link_order_session`（注文 × セッション）でつなぐ
  - GA4 の `transaction_id` を注文のビジネスキー（OMS の `order_id` と同じ値）としてハッシュする。`hub_order` にも GA4 を入力として足した（Link の外部キーが必ず Hub にあるようにするため）
  - GA4 にだけある `transaction_id`（テスト注文 22 件）も `hub_order` と `link_order_session` に入る。`sat_order` はないので、OMS の注文は `sat_order` があるもの
  - 同じ組のイベントが複数あっても1行（4,786 イベント → 4,466 組 / 4,451 注文）。ldts はその組で transaction_id が最初に現れたイベントの時刻
  - `transaction_id` は `nh_link_ga4_event` にも GA4 の値のまま残している（どのイベントに付いていたか）
- datavault4dbt の Hub・Link は NULL のビジネスキーを除かない（unknown key の行ができる）。`transaction_id`・`item_id` が NULL のイベント・要素は、Hub と `link_order_session` の入力からだけ前の層（`*_prep`）で除いた。items の Link には残す

### Hub と Link

- Hub は、そのビジネスキーが現れるソースすべてから積む（例: `hub_product` は PIM の商品・履歴と OMS の明細・返品）。Link の外部キーが必ず Hub にあるようにするため。ldts と rsrc は最初に現れた行のもの
- `hub_device` は OMS の注文、GA4 のイベント、CRM の会員と端末の紐づけから積む（CRM はフェーズ B で source_models に足しただけ）
- 明細は `link_order_product` に `line_number` を dependent child key として持たせた（ハッシュの入力にも入れ、列としても持つ）。同じ注文に同じ商品の明細が複数あっても1行ずつになる
- 返品は起きたら変わらない出来事なので、Satellite に分けずに non-historized link（`nh_link_return`）にした。返品した明細を指す `hk_order_product_l` も持つ
- ghost record（未知・誤りのダミー行）は作らない（stage の `enable_ghost_records: false`）。PIT を作らないので要らず、Hub・Satellite の件数がソースとそのまま合う

### 会員（CRM。フェーズ B、M9 = cafenoctua/notes#129）

今ある Hub・Link・Satellite は変えずに、`hub_device` の source_models に CRM の紐づけの stage を足し、次を足した。

- `hub_member`（ビジネスキー `member_id`）・`sat_member`（`email_hash`・`member_rank`・`registered_at`。ldts は `registered_at`）
- `link_member_device`（会員 × 端末）と、その Satellite `sat_member_device`（`linked_at`）
- `sal_member`（Same-As Link。下）

`hub_device` は incremental のまま流した（作り直していない）。CRM の端末はすべて GA4 にもあるので新しいキーは入らず、どの端末の ldts・rsrc も変わらない（270,154 端末、rsrc が `src.crm_member_devices` の行 0）。
- `linked_at` が `hub_device` の ldts より前の紐づけは 0、同じ時刻の紐づけは 64,340（あとから判明したものでない紐づけの `linked_at` は、端末の最初のイベントの時刻）
- なので `--full-refresh` で作り直しても ldts は変わらないが、同じ時刻の端末の rsrc が `ga4.events` と `src.crm_member_devices` のどちらになるかは決まらない（注文と GA4 の purchase が同じ時刻のときと同じ。上の「ハッシュ・ldts・rsrc」）

#### あとから判明する紐づけ（`linked_at`）

- 紐づけが判明した時刻は、Link の ldts と `sat_member_device.linked_at` に持つ。Link は「その組がいつ分かったか」を ldts で持つだけで、紐づけを `linked_at` で切ることはしない
  - 「紐づけを過去の行動にさかのぼって効かせるか」は業務の規則なので、Raw Vault では決めない。C3 の Mart（`person_key`）は、`linked_at` によらずすべての紐づけを使う（問いの「人物」の定義と同じ）
  - `linked_at` で絞りたい使い方（その時点で分かっていた紐づけだけを見る）は、`sat_member_device` を JOIN すれば書ける
- `linked_at` が端末の最後のイベントより後の紐づけ（あとから判明した紐づけ）は 17,203 / 81,587
- datavault4dbt の `eff_sat_v0`（Effectivity Satellite）は使わなかった。`eff_sat_v0` は「その Link が各ロードで届いたか（`is_active`）」を追うもので、`linked_at` のような属性は持たない。
  ダミーは一度に投入するので、すべての Link がずっと有効になるだけ。`linked_at` は Link の Satellite（`sat_member_device`）の属性にした

#### Same-As Link（`sal_member`）

datavault4dbt には SAL のマクロがないので手で書いた（`sal_member.sql`。ハッシュは datavault4dbt の `hash` マクロ）。

- 1行 = 1会員 ID。列は `hk_member_sal`・`hk_member_h`（本人）・`hk_master_member_h`（代表）・`ldts`・`rsrc`
- 代表（master）の決め方: 同じ `email_hash` を持つ会員 ID の中で、`registered_at` が最も早い会員 ID。同時刻なら `member_id` の小さいほう
  - 代表は自分自身を指す行も持つ。どの会員 ID からも `hk_master_member_h` を1回引けば人物に届く（代表かどうかで場合分けしなくてよい）
  - `email_hash` が NULL の会員 ID は、ほかとまとめず自分自身を代表にする（このデータでは 0 件）
  - 「最初に登録した会員 ID を代表にする」は、CRM の生成の決め方（`scripts/data/40_crm.sql` の `is_primary_member`）と同じ。正解の人物（`truth.gen_crm_members`）と突き合わせて、54,991 会員 ID すべてで代表が一致し、1つの代表に2人物が混ざることも、1人物が2つの代表に分かれることもない
- ldts は、本人と代表の `sat_member` の ldts の遅いほう（その組が分かった時刻）
- materialization は `table`（毎回作り直す）。あとから届いた会員 ID のほうが `registered_at` が早いと代表が入れ替わるので、insert だけの incremental にできない
- 名寄せ（同じ `email_hash` を同じ人物とみなす）は業務の規則なので、本来は Business Vault のもの。このプロジェクトには Business Vault のデータセットがないので `raw_vault` に置き、名前（`sal_`）で区別した
- 件数: 54,991 行（`hub_member` の全件）、代表 53,924（= 人物）、自分以外を指す行 1,067（同じ人物の2つ目の会員 ID）

### incremental

- Hub・Link・Satellite は datavault4dbt の既定どおり incremental（insert だけ）。初回は全件、2回目以降は Hub・Link は新しいキーだけ、Satellite は内容が変わった行だけを足す
- 同じデータで2回 build しても件数は変わらない（確かめた）
- 列を変えたら `--full-refresh` で作り直す。Hub に入力を足したときも、ldts・rsrc を「最初に現れた行」にそろえるために作り直す（GA4 を足したときもそうした）
- `nh_link_ga4_event` は `event_date` で分割し `event_name` でクラスタ、`nh_link_ga4_event_item` は `hk_product_h` でクラスタした（400 万行規模なので）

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
| `hub_order` vs 注文・明細・返品の `order_id` と GA4 の `transaction_id` の distinct | 4,703 | 4,681 + GA4 にだけある 22 = 4,703 |
| `hub_product` vs PIM の商品・履歴、明細・返品の `product_id`、GA4 の `item_id` の distinct | 1,393 | 1,393（GA4 の item_id はすべて PIM にある） |
| `hub_device` vs 注文と GA4 のイベントの `user_pseudo_id` の distinct | 270,154 | 270,154（注文の 3,682 はすべて GA4 にもある） |
| `hub_session` vs `stg_ga4_sessions`（= イベントの `session_key` の distinct） | 360,129 | 360,129 |
| `link_device_session` vs セッション | 360,129 | 360,129 |
| `nh_link_ga4_event` vs `stg_ga4_events` | 4,295,584 | 4,295,584 |
| `nh_link_ga4_event_item` vs `stg_ga4_event_items`（うち view_item） | 3,982,732（2,748,246） | 3,982,732（2,748,246） |
| `nh_link_ga4_event_item` の unknown key vs `item_id` が NULL の要素 | 130,641 | 130,641 |
| `link_order_session` vs transaction_id があるイベントの（transaction_id × session_key）の distinct | 4,466 | 4,466（4,451 注文。うち OMS にある 4,429） |
| `link_order_product` vs 明細 | 13,908 | 13,908 |
| `link_order_device` vs 端末のある注文 | 4,681 | 4,681 |
| `nh_link_return` vs 返品 | 396 | 396 |
| `sat_order` vs 注文（うち `cancelled`） | 4,681（16） | 4,681（16）。`hub_order` のうち `sat_order` がないのは GA4 にだけある 22 |
| `sat_order_line` vs 明細 | 13,908 | 13,908 |
| `sat_product` vs PIM の履歴の全行 | 1,791 | 1,791 |
| `sat_product` の版（`hk_product_h` × `valid_from`）vs `stg_pim_product_versions` | 1,759 | 1,759 |
| 訂正のある版・訂正の行 | 32・32 | 1,791 − 1,759 = 32 |
| 版ごとに ldts が最大の行 vs `stg_pim_product_versions`（定価・カテゴリ・期間・`recorded_at`） | 1,759 行すべて一致 | |
| `sat_product_state` vs `pim_products` | 1,393 | 1,393 |
| `hub_member` vs `crm_members` | 54,991 | 54,991 |
| `sat_member` vs `crm_members` | 54,991 | 54,991 |
| `link_member_device`・`sat_member_device` vs `crm_member_devices` | 81,587・81,587 | 81,587（80,520 端末。2会員 ID に紐づく端末 1,067） |
| `hub_device`（CRM を足したあと） | 270,154 | 変わらない（CRM の 80,520 端末はすべて GA4 にある） |
| `sal_member` の代表 vs `email_hash` の distinct | 53,924 | 53,924（`truth.gen_crm_members` の人物とも一致） |

C3 の Information Mart で C1 のスターを組み直せるか（Vault だけから組んだ SQL を `c1_star` と `EXCEPT DISTINCT` で両方向に比べた）

| C1 のモデル | 行数 | 片方にしかない行 |
|---|---|---|
| `fct_order_lines`（`product_version_key` も） | 13,908 | 0 / 0（GA4 を足したあとにも確かめた） |
| `fct_orders`（`session_key`・`is_measured_in_ga4` も） | 4,681 | 0 / 0 |
| `fct_returns` | 396 | 0 / 0（M5 で確認） |
| `dim_product` | 1,393 | 0 / 0（M5 で確認） |
| `dim_product_version`（`previous_list_price` も） | 1,759 | 0 / 0（M5 で確認） |
| `fct_sessions` | 360,129 | 0 / 0 |
| `fct_item_views` | 2,748,246 | 0 / 0 |
| `fct_category_device_activity` | 276,430 | 0 / 0 |

- 2回目の incremental の build（GA4 を足したあと）でも、すべての Hub・Link・Satellite の件数が変わらない
- 組み直しの SQL は下の「C3（Information Mart）」。`raw_vault` だけを読む

## C2・C3 への引き継ぎ

C3（Information Mart）

- 上の突き合わせで使った組み方
  - 版: `sat_product` を `hk_product_h`・`valid_from` ごとに ldts が最大の行に絞る。`product_version_key` は `stg_pim_product_history` と同じ式（`product_id|valid_from の America/Los_Angeles の日付`）で作る
  - 明細: `link_order_product` + `sat_order_line` + `hub_order`・`hub_product`。注文の時刻・端末は `sat_order` と `link_order_device` → `hub_device`。版は `valid_from <= ordered_at < valid_to` で引く
  - `order_line_id`（`order_id-line_number`）・`is_cancelled`・`return_date` は Mart で作る（staging と同じ式）
  - Satellite は今は1キー1行だが、組むときは「キーごとに ldts が最大の行」に絞っておく（内容が変わる行が届いたときに壊れない）
- GA4 の部分の組み方（下の SQL。どれも `raw_vault` だけを読み、`c1_star` と行の過不足 0）
  - `session_key` は `hub_session` の `user_pseudo_id`・`ga_session_id` から staging と同じ式（`user_pseudo_id-ga_session_id`）で作る
  - セッションの属性は `nh_link_ga4_event` を `hk_session_h` ごとに集計する。端末の種類などは「最初のイベントの NULL でない値」（staging と同じ規則）
  - `fct_orders.session_key` は `link_order_session` で ldts が最も早い組のセッション、`is_measured_in_ga4` は `link_order_session` に組があるか
    - `link_order_session` は transaction_id があるイベントすべてから作る。C1 は purchase のイベントだけを見るが、このデータでは transaction_id があるのは purchase だけ（4,786 = 4,786）。厳密に purchase だけにするなら、`nh_link_ga4_event` の `event_name = 'purchase'` かつ `transaction_id` = `hub_order.order_id` で引く
  - カテゴリは `sat_product_state`（今の値。C1 の `dim_product`）。閲覧・GA4 の購入は `nh_link_ga4_event_item` を `nh_link_ga4_event` の `event_name` で分ける

`fct_sessions`

```sql
-- fct_sessions: GA4 のイベント（nh_link_ga4_event）をセッション（hub_session）ごとに集計する
with events as (
    select
        concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key,
        s.user_pseudo_id,
        e.*
    from raw_vault.nh_link_ga4_event as e
    inner join raw_vault.hub_session as s using (hk_session_h)
)

select
    session_key,
    user_pseudo_id,
    max(ga_session_number) as ga_session_number,
    min(event_date) as session_date,
    min(event_at) as session_start_at,
    max(event_at) as session_end_at,
    count(*) as event_count,
    countif(event_name = 'page_view') as page_view_count,
    countif(event_name = 'view_item') as view_item_count,
    countif(event_name = 'add_to_cart') as add_to_cart_count,
    countif(event_name = 'purchase') as purchase_event_count,
    countif(event_name = 'purchase') > 0 as has_purchase,
    array_agg(device_category ignore nulls order by event_at limit 1)[safe_offset(0)] as device_category,
    array_agg(country ignore nulls order by event_at limit 1)[safe_offset(0)] as country,
    array_agg(traffic_source ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_source,
    array_agg(traffic_medium ignore nulls order by event_at limit 1)[safe_offset(0)] as traffic_medium
from events
group by session_key, user_pseudo_id
```

`fct_item_views`

```sql
-- fct_item_views: items（nh_link_ga4_event_item）のうち、イベント名が view_item のもの
select
    concat(e.event_key, '-', cast(i.item_index as string)) as event_item_key,
    e.event_key,
    d.user_pseudo_id,
    concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key,
    p.product_id,  -- item_id が NULL の要素は unknown key なので hub_product に当たらず NULL
    e.event_at as viewed_at,
    e.event_date as view_date
from raw_vault.nh_link_ga4_event_item as i
inner join raw_vault.nh_link_ga4_event as e using (hk_ga4_event_nl)
inner join raw_vault.hub_device as d on d.hk_device_h = e.hk_device_h
left join raw_vault.hub_session as s on s.hk_session_h = e.hk_session_h
left join raw_vault.hub_product as p on p.hk_product_h = i.hk_product_h
where e.event_name = 'view_item'
```

`fct_orders`

```sql
-- fct_orders: OMS の注文（sat_order）に、明細の数と、GA4 で transaction_id が現れた最初のセッション（link_order_session）を付ける
with orders as (
    select h.order_id, s.*
    from raw_vault.sat_order as s
    inner join raw_vault.hub_order as h using (hk_order_h)
    qualify row_number() over (partition by s.hk_order_h order by s.ldts desc) = 1
),

devices as (
    select l.hk_order_h, d.user_pseudo_id
    from raw_vault.link_order_device as l
    inner join raw_vault.hub_device as d using (hk_device_h)
),

lines as (
    select l.hk_order_h, s.quantity
    from raw_vault.link_order_product as l
    inner join raw_vault.sat_order_line as s using (hk_order_product_l)
    qualify row_number() over (partition by s.hk_order_product_l order by s.ldts desc) = 1
),

lines_agg as (
    select hk_order_h, count(*) as line_count, sum(quantity) as item_quantity
    from lines
    group by hk_order_h
),

-- 同じ注文に組が複数あれば、ldts（その組で transaction_id が最初に現れたイベントの時刻）が最も早い組のセッション
ga4_sessions as (
    select
        l.hk_order_h,
        concat(s.user_pseudo_id, '-', cast(s.ga_session_id as string)) as session_key
    from raw_vault.link_order_session as l
    inner join raw_vault.hub_session as s using (hk_session_h)
    qualify row_number() over (partition by l.hk_order_h order by l.ldts) = 1
)

select
    o.order_id,
    d.user_pseudo_id,
    g.session_key,
    o.ordered_at,
    o.order_date,
    o.order_status,
    o.order_status = 'cancelled' as is_cancelled,
    g.hk_order_h is not null as is_measured_in_ga4,
    coalesce(l.line_count, 0) as line_count,
    coalesce(l.item_quantity, 0) as item_quantity,
    o.merchandise_amount,
    o.shipping_fee,
    o.tax_amount,
    o.total_amount
from orders as o
left join devices as d using (hk_order_h)
left join lines_agg as l using (hk_order_h)
left join ga4_sessions as g using (hk_order_h)
```

`fct_category_device_activity`

```sql
-- fct_category_device_activity: カテゴリ（sat_product_state の今の値）× 端末で、GA4 の view_item・purchase の items と OMS の明細を数える
with products as (
    select p.hk_product_h, p.product_id, s.category
    from raw_vault.hub_product as p
    inner join raw_vault.sat_product_state as s using (hk_product_h)
    qualify row_number() over (partition by s.hk_product_h order by s.ldts desc) = 1
),

ga4_items as (
    select e.event_name, e.event_at, e.event_date, d.user_pseudo_id, p.category
    from raw_vault.nh_link_ga4_event_item as i
    inner join raw_vault.nh_link_ga4_event as e using (hk_ga4_event_nl)
    inner join raw_vault.hub_device as d on d.hk_device_h = e.hk_device_h
    inner join products as p on p.hk_product_h = i.hk_product_h
    where e.event_name in ('view_item', 'purchase')
),

item_views as (
    select
        category,
        user_pseudo_id,
        count(*) as view_item_count,
        min(event_at) as first_viewed_at,
        min(event_date) as first_viewed_date
    from ga4_items
    where event_name = 'view_item'
    group by category, user_pseudo_id
),

ga4_purchase_items as (
    select category, user_pseudo_id, count(*) as ga4_purchase_item_count
    from ga4_items
    where event_name = 'purchase'
    group by category, user_pseudo_id
),

orders as (
    select s.hk_order_h, s.ordered_at, s.order_status
    from raw_vault.sat_order as s
    qualify row_number() over (partition by s.hk_order_h order by s.ldts desc) = 1
),

lines as (
    select l.hk_order_h, l.hk_product_h
    from raw_vault.link_order_product as l
    inner join raw_vault.sat_order_line as s using (hk_order_product_l)
    qualify row_number() over (partition by s.hk_order_product_l order by s.ldts desc) = 1
),

order_lines as (
    select
        p.category,
        d.user_pseudo_id,
        count(*) as oms_order_line_count,
        countif(o.order_status != 'cancelled') as oms_order_line_count_not_cancelled,
        min(o.ordered_at) as first_ordered_at
    from lines as l
    inner join orders as o using (hk_order_h)
    inner join raw_vault.link_order_device as od on od.hk_order_h = l.hk_order_h
    inner join raw_vault.hub_device as d on d.hk_device_h = od.hk_device_h
    inner join products as p on p.hk_product_h = l.hk_product_h
    group by p.category, d.user_pseudo_id
)

select
    concat(category, '|', user_pseudo_id) as category_device_key,
    category,
    user_pseudo_id,
    coalesce(v.view_item_count, 0) as view_item_count,
    v.first_viewed_at,
    v.first_viewed_date,
    coalesce(g.ga4_purchase_item_count, 0) as ga4_purchase_item_count,
    coalesce(o.oms_order_line_count, 0) as oms_order_line_count,
    coalesce(o.oms_order_line_count_not_cancelled, 0) as oms_order_line_count_not_cancelled,
    o.first_ordered_at
from item_views as v
full outer join ga4_purchase_items as g using (category, user_pseudo_id)
full outer join order_lines as o using (category, user_pseudo_id)
```

- `dim_product_scd2` の `dbt_valid_from` / `dbt_valid_to` に当たるのは、版ごとの ldts と次の ldts（下の C2 の例の `ledts`）。snapshot は訂正の前の内容を見ていないので、Vault のほうが誤りの行の分だけ情報が多い

C2（Raw Vault の上に直接 Graph）

- Hub と Link をノードにし、Link から Hub へ多対一のエッジを張る。`link_order_product` は `hk_order_h`・`hk_product_h`、`link_order_device` は `hk_order_h`・`hk_device_h`、`nh_link_return` は `hk_order_h`・`hk_product_h`・`hk_order_product_l`
- GA4: `link_device_session` は `hk_device_h`・`hk_session_h`、`link_order_session` は `hk_order_h`・`hk_session_h`、`nh_link_ga4_event` は `hk_device_h`・`hk_session_h`、`nh_link_ga4_event_item` は `hk_ga4_event_nl`・`hk_product_h`（unknown key の行は商品へのエッジを張らない）
  - 端末をまたぐ問い（R1・R2）は、フェーズ B の会員 → 端末 → セッション（`link_device_session`）→ 注文（`link_order_session`）でたどる
  - セッションには Satellite がないので、開始の時刻・端末の種類などは `nh_link_ga4_event` を集計する view を `c2_graph` に置く（上の `fct_sessions` の SQL と同じ）
  - `nh_link_ga4_event`（約 430 万行）・`nh_link_ga4_event_item`（約 400 万行）をノードにするかは C2 で決める。閲覧の問い（K2）だけなら、items をイベント名で絞った view をエッジにする手もある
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

- 予定どおり、今ある Hub・Link・Satellite は変えずに済んだ（`hub_device` の source_models に1つ足しただけ）。会員の部分の使い方は上の「会員（CRM）」と、`models/c2_graph/README.md`・`models/marts/c3_mart/README.md`
