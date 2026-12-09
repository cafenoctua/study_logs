# C2: Raw Vault の上に直接張る Graph（`c2_graph`）

M6（cafenoctua/notes#126）。Business Vault も Mart も作らず、Raw Vault（`raw_vault`。`models/raw_vault/README.md`）に直接 Property Graph を張る。

- Graph の DDL は手で書いた（Mart がないので semantic model からは生成しない）。ノードとエッジの定義は `macros/c2_graph.sql` の1か所
- 置き場所はすべて `c2_graph`（モデルの `config(schema='c2_graph')`）。タグは `c2_graph`（公開層は `public` も）
- Gemini のエージェントに渡す C2 の公開層は、この Graph と `c2_graph` の view だけ。Hub・Link は Graph のノードとしてだけ見せる（`raw_vault` のテーブルを直接は渡さない）

```sh
cd dbt-gcp-enhance/dbt
$DBT build -s tag:c2_graph         # view（5）→ テスト → Graph（3）。raw_vault は作り直さない
$DBT compile -s path:analyses/c2   # 問いを解く SQL（analyses/c2/）の展開
```

## モデル

| モデル | 実体 | 中身 |
|---|---|---|
| `c2_graph` | property_graph | すべてのノード（16）とエッジ（18）。GQL 用。ノードが 10 を超えるので `GRAPH_EXPAND` には使えない（下の「GRAPH_EXPAND の上限」） |
| `c2_graph_orders` | property_graph | 注文・商品の部分（10 ノード・9 エッジ）。`GRAPH_EXPAND` 用 |
| `c2_graph_ga4` | property_graph | 端末・セッション・イベントの部分（9 ノード・9 エッジ）。`GRAPH_EXPAND` 用 |
| `c2_sat_order_history` | view | `sat_order` の履歴（1注文 × 届いた時点。`ldts`・`ledts`） |
| `c2_sat_order_line_history` | view | `sat_order_line` の履歴（1明細 × 届いた時点） |
| `c2_sat_product_history` | view | `sat_product` の履歴（PIM の履歴の届いた1行）。`effective_from`/`effective_to`（版の有効期間）と `ldts`/`ledts`（届いた・置き換えられた時刻）の2つの時間の軸 |
| `c2_sat_product_state_history` | view | `sat_product_state` の履歴（1商品 × 届いた時点） |
| `c2_session_attributes` | view | セッションの属性（1セッション）。`nh_link_ga4_event` を `hk_session_h` ごとに集計する（c1_star の `fct_sessions` と同じ規則） |
| `c2_graph_link_as_edge` | property_graph | 比べるための Graph（Link をエッジにした版）。既定では無効。確かめたあと BigQuery からは消した（下の「Link をそのままエッジにした版」） |

- view は `raw_vault` だけを読む。公開層なので contract を enforced にした（view なので制約は付けない）
- `ledts` は「同じキーの次の行の `ldts`」。最新の行（あとから届いた行で置き換えられていない行）は NULL。Satellite は今は1キー1行だが（`sat_product` を除く）、行が増えても壊れないように `ledts is null` で絞って使う

## Graph の形

```text
注文・商品（c2_graph_orders）

  sat_order_history ──> hub_order <── link_order_device ──> hub_device
                           ^
                           │
  sat_order_line_history ──> link_order_product ──> hub_product <── sat_product_history
                           ^                            ^
                           │                            └────────── sat_product_state_history
                    nh_link_return

端末・セッション・イベント（c2_graph_ga4）

  link_order_session ──> hub_order
          │
          v
      hub_session <── link_device_session ──> hub_device
       ^   ^                                    ^
       │   └─────────── nh_link_ga4_event ──────┘
       │                       ^
  session_attributes           │
                     nh_link_ga4_event_item ──> hub_product

c2_graph = 上の2つを合わせたもの（hub_order・hub_product・hub_device は共通）
```

- 矢印はエッジの向き（SOURCE = 多の側 → DESTINATION = 一の側）。エッジのテーブルは多の側のノードと同じテーブル（c1_graph と同じ書き方）
- 根（入次数 0）が複数あるので、`GRAPH_EXPAND` には必ず `start_node` を渡す（省くと `The graph has multiple root node tables (6), but no start_node was provided`）

| Graph | 根（`start_node`） | 何を集計するとき |
|---|---|---|
| `c2_graph_orders` | `sat_order_line_history` | 明細の金額・数量（→ 明細 → 注文・商品） |
| | `sat_order_history` | 注文の状態・金額（→ 注文） |
| | `sat_product_history` / `sat_product_state_history` | 商品の版・状態（→ 商品） |
| | `nh_link_return` | 返品（→ 明細 → 注文・商品） |
| | `link_order_device` | 注文と端末の組 |
| `c2_graph_ga4` | `nh_link_ga4_event_item` | items（→ イベント → 端末・セッション、→ 商品） |
| | `session_attributes` | セッション（→ セッション） |
| | `link_device_session` / `link_order_session` | 端末とセッション、注文とセッションの組 |

## 決めたこと

### Link をノードにする

- `GRAPH_EXPAND` は多対多のエッジを無視するので、Link（non-historized link も）はノードにし、Link から Hub へ多対一のエッジを張った
- `nh_link_return` は明細（`link_order_product`）にだけエッジを張った。`hk_order_h`・`hk_product_h` も持つが、張ると根から `hub_order`・`hub_product` に2通りでたどり着き、列がエッジごとに分かれる（c1_graph と同じ理由。`dbt/README.md`「根と start_node」）。注文・商品は明細からたどる
- `nh_link_ga4_event_item` の unknown key（`item_id` が無効値。130,641 行）は `hub_product` に相手がないので、エッジはつながらない。`start_node => 'nh_link_ga4_event_item'` で items 3,982,732 行、届く商品は 1,393（`hub_product` の全件）

### Satellite は履歴 view をノードにする

- Satellite に有効期間（`ledts`。`sat_product` は `effective_from`/`effective_to` も）を付ける view を1枚挟み、ノードにした。キーは `(親のハッシュキー, ldts)`（どれも一意。テストあり）
- エッジは履歴 → 親（Hub・Link）の多対一。履歴のノードは根になる
- `sat_product` の `ledts` は `PARTITION BY hk_product_h, valid_from`（版ごと）。datavault4dbt の `sat_v1` を使わない理由は `models/raw_vault/README.md`
- 今の版の行（`ledts is null`）は 1,759 行（`stg_pim_product_versions` と同じ数）

### セッションの属性は view にする

- セッションの Satellite はないので、`nh_link_ga4_event` を集計する view（`c2_session_attributes`）を置き、`hub_session` へエッジを張った
- `models/raw_vault/README.md` の `fct_sessions` の SQL と同じ規則。`hub_session` の `user_pseudo_id`・`ga_session_id` から `session_key` を作って c1_star の `fct_sessions` と `EXCEPT DISTINCT` で両方向に比べ、360,129 行で過不足 0
- view なので、使うたびに `nh_link_ga4_event` を読む（約 146 MB）

### イベントの Link（400 万行）はノードにする（閲覧の view は作らない）

`nh_link_ga4_event`（4,295,584 行）・`nh_link_ga4_event_item`（3,982,732 行）を、そのままノードにした。K2 の閲覧（`view_item`）を絞った view は `c2_graph` に置かない。

- スキャンの量が変わらない。view は使うたびに items × イベントの JOIN を計算し直すので、絞った view を作っても Graph をたどるのと同じだけ読む
  - `GRAPH_EXPAND(c2_graph_ga4, start_node => 'nh_link_ga4_event_item')` で `event_name = 'view_item'` の端末 × 商品を出すと 600 MB（dry run）。同じことを素の SQL（items と イベントの JOIN を `event_name` で絞る）で書くと 585〜600 MB
  - 減らすにはテーブルにするしかないが、それは閲覧のファクト（Mart）を作ることになり、C2 の前提（Mart を作らない）から外れる
- 「閲覧 = `view_item`」はイベント名で絞る規則で、Raw Vault の README でも「閲覧だけに絞るのは Mart」とした。C2 では問いの SQL の WHERE に書く（定義は Knowledge Catalog の用語集）
- 閲覧の根（`nh_link_ga4_event_item`）から届くのはイベント・端末・セッション・商品だけ。注文・明細を集計する根からはイベントに届かないので、ほかの問いのスキャンは増えない（注文・商品の問いは 2〜3 MB）

### Measures は生の列だけ

- キーの数（`order_count`・`product_count`・`device_count`・`session_count`・`order_product_count`・`return_count`・`ga4_event_count`・`ga4_event_item_count`）と、生の金額・数量の合計（`line_amount_sum`・`quantity_sum`・`refund_amount_sum`・`return_quantity_sum`）だけを置いた
- CASE で行を絞る Measures（c1_graph の `*_not_cancelled`）は置かない。C2 には semantic model がなく、注文の状態は Hub の側の Satellite にあって明細の根から届かないため。絞るのは `GRAPH_EXPAND` の外の JOIN と WHERE
- 履歴のノードの Measures は「行」の合計なので、`ledts is null` で絞らないと届いた時点の行の数だけ数える

## BigQuery で分かったこと（オンデマンド。2026-12-09）

### GRAPH_EXPAND の上限（ノード・エッジとも 10）

- すべてを1つにした Graph（16 ノード・18 エッジ）を `GRAPH_EXPAND` に渡すと `Property graph has 16 node tables, which exceeds the maximum of 10` で失敗する。エッジも同じで、11 本だと `Property graph has 11 valid edge tables, which exceeds the maximum of 10`
  - Graph の作成（`CREATE PROPERTY GRAPH`）は通る。`start_node` で届く範囲を絞っても、数えるのは Graph の全体
  - BigQuery の quotas のページ（Graph の上限）には書かれていない（2026-12-09 に確認）
- そこで、同じ定義から3つ作った
  - `c2_graph`: すべて。GQL（`GRAPH_TABLE` / `MATCH`）用
  - `c2_graph_orders`・`c2_graph_ga4`: `GRAPH_EXPAND` 用に 10 以下に分けたもの。`link_order_device` は `c2_graph_ga4` に入れると 11 エッジになるので、`c2_graph_orders` にだけ入れた
- c1_graph は 9 ノードで収まっている。Hub・Link・Satellite に分かれる Raw Vault は、同じ領域でもノードが増えるので、この上限に先に当たる（H2 の材料）

### GRAPH_EXPAND では Hub の側の Satellite に届かない

- `GRAPH_EXPAND` は根から多対一のエッジだけを LEFT JOIN でたどる。明細の根（`sat_order_line_history`）からは `link_order_product → hub_order・hub_product` まで届くが、
  `hub_order → sat_order_history`・`hub_product → sat_product_state_history`・`hub_order → link_order_device` は一対多なので届かない
  - 注文の状態・注文日（`sat_order`）、商品のカテゴリ（`sat_product_state`・`sat_product`）、注文した端末（`link_order_device`）は、`GRAPH_EXPAND` の結果に view をハッシュキーで JOIN するか、別の `GRAPH_EXPAND` を JOIN する
- Measures は JOIN のあとも `AGG` できる。`GRAPH_EXPAND` の結果に `c2_sat_order_history` を JOIN して `order_status` で分けても、明細の金額（`AGG(sat_order_line_history_line_amount_sum)`）と注文数（`AGG(hub_order_order_count)`）は fan-out せずに正しい（completed 312,361.8 / 4,665 注文、cancelled 1,460.9 / 16 注文。G2 の正解と一致）
- 版を注文の時刻で引く関係（T1）は、キーの等値ではないのでエッジにできない。view を時刻の範囲で JOIN する

### GQL はオンデマンドで通った

- `GRAPH c2_graph MATCH ...` と `GRAPH_TABLE(c2_graph MATCH ... COLUMNS (...))` は、予約なし（`INFORMATION_SCHEMA.JOBS` の `reservation_id` が NULL）で通った。設計ノートの「GQL は Enterprise 以上の予約が必要」とは違う（予約・Terraform には触れていない）
- GQL の MATCH はエッジを逆向きにもたどれるので、明細 → 注文 ← 注文の Satellite、明細 → 商品 ← 商品の版、を1つのパターンで書ける。`GRAPH_EXPAND` で届かなかった Satellite にも届く
- GQL から Measures は参照できないので、`SUM` と `COUNT(DISTINCT)` で書く
- 課金: 小さな GQL でも 150〜160 MiB が課金された（`total_bytes_processed` は 2〜3 MB）。`GRAPH_EXPAND` は、見た2件（注文・商品の Graph）で 40 MiB。オンデマンドの最小課金（1テーブル 10 MiB）が、GQL では Graph のノードのテーブルすべてにかかっているように見える（16 テーブル × 10 MiB = 160 MiB）。未確認

### Link をそのままエッジにした版

`c2_graph_link_as_edge`（`--vars '{c2_link_as_edge: true}'` のときだけ有効）で、`link_order_product` を `hub_order` → `hub_product` のエッジにした。

- ノードが Hub 2つとそのエッジだけのとき: `GRAPH_EXPAND` は `start_node` の有無によらず失敗する（`Graph must have at least one valid edge if there are multiple node tables. All edges were ignored because they are ambiguous (not clearly many-to-one or one-to-one).`）
- 多対一のエッジ（`sat_order_history → hub_order`）を1本足すと、Link のエッジは**黙って無視される**
  - 根は `hub_product`・`sat_order_history` の2つになり（Link のエッジは数えられない）、`start_node => 'sat_order_history'` の列は注文の Satellite と `hub_order` だけ。商品・`line_number` は出てこず、エラーにもならない
  - `start_node => 'hub_product'` は商品 1,393 行だけ
- Link の Satellite（`sat_order_line`）はエッジにはぶら下げられない（エッジの端はノードだけ）。明細の金額を Measures にする場所がなくなる
- 確かめたあと、BigQuery の Graph は `DROP PROPERTY GRAPH` で消した。モデルは既定で無効のまま残す（C2 の公開層には入れない）

### 公開層と sa-eval の権限

- Terraform（`bigquery.tf`）で `sa-eval` は `raw_vault`・`c2_graph` の両方に dataViewer を持つ。view と Graph（ノードのテーブルは `raw_vault`）は、承認済み view なしで読める
- 裏を返すと、`sa-eval` で動くエージェントは `raw_vault` を直接読める。公開層の外（`raw_vault` のテーブル）を参照した SQL は、採点の混入チェックで拾う
- `raw_vault` の dataViewer を外すなら、view は承認済み view（または承認済みデータセット）にする必要がある。Graph のノードのテーブルを承認で読ませられるかは確かめていない

## 問いを解く SQL（`analyses/c2/`）と正解の突き合わせ

比べ方: キーの列で `truth.truth_*` と FULL OUTER JOIN し、片方にしかない行と値の不一致（金額 0.005、比率 1e-6 の許容）を数えた。

| 問い | `GRAPH_EXPAND`（`*_c2.sql`） | GQL（`*_c2_gql.sql`） |
|---|---|---|
| K1 vs `truth_k1` | 624 行すべて一致 | 624 行すべて一致 |
| K2 vs `truth_k2` | 45 行すべて一致（閲覧者・購入者・CVR） | 45 行すべて一致 |
| G2 vs `truth_g2` | 一致（平均点数 4.4004、平均注文額 66.96） | 一致 |
| T1 vs `truth_t1` | 37 行すべて一致 | 37 行すべて一致 |
| T2 vs `truth_t2` | 294 行すべて一致（改定日・前後の定価・数量） | 294 行すべて一致 |

SQL の大きさ（コメント・空行・`config` を除いた行数、明示の JOIN の数、`GRAPH_EXPAND`/`GRAPH_TABLE` の数、dry run の処理量）。C0・C1 は `analyses/c0/`・`analyses/c1/`

| 問い | C0（素の SQL） | C1（Measures） | C2 `GRAPH_EXPAND` | C2 GQL |
|---|---|---|---|---|
| K1 | 10 行・JOIN 1・0.5 MB | 8 行・JOIN 0・1回・0.6 MB | 14 行・JOIN 2・1回・2.8 MB | 15 行・JOIN 0・1回（MATCH 5 ホップ）・2.6 MB |
| K2 | 20 行・JOIN 3・99 MB | 12 行・JOIN 0・1回・20 MB | 34 行・JOIN 5・3回・588 MB | 31 行・JOIN 1・2回（11 ホップ）・738 MB |
| G2 | — | 4 行・JOIN 0・1回・0.6 MB | 8 行・JOIN 1・1回・2.8 MB | 10 行・JOIN 0・1回（3 ホップ）・2.3 MB |
| T1 | 9 行・JOIN 1・0.7 MB | 7 行・JOIN 0・1回・0.8 MB | 16 行・JOIN 2・1回・2.9 MB | 16 行・JOIN 0・1回（5 ホップ）・2.7 MB |
| T2 | 31 行・JOIN 2・0.4 MB | 30 行・JOIN 1・2回・0.6 MB | 46 行・JOIN 2・2回・2.7 MB | 46 行・JOIN 1・2回（5 ホップ）・2.6 MB |

- どの問いも C2 で正しく解けるが、`GRAPH_EXPAND` では毎回「Satellite の view をハッシュキーで JOIN」「`ledts is null` で今の行に絞る」を書く。C1 は Mart の列（`is_cancelled`・`dim_product_version`）にそれが入っている
- K2 がいちばん重い。閲覧と注文が別の Graph（`c2_graph_ga4`・`c2_graph_orders`）に分かれ、明細の根から注文した端末に届かないので `GRAPH_EXPAND` が3回になる。ハッシュキー（32 文字）を読むのでスキャンも C0 の約6倍、C1 の約30倍
- GQL のほうが C2 には自然。Satellite に逆向きにたどれるので JOIN がほぼ消える。ただし Measures は使えず、`COUNT(DISTINCT)` などで粒度を自分で扱う
- 罠は C2 でも残る（同じ Graph で確かめた）。`c2_sat_product_history` を `ledts is null` で絞らないと、T1 は 2 行多く 3 行の値が合わず、T2 は 13 商品多く（訂正の行を改定と取り違える）定価が合わない行が出る

### 関係をたどる問いの形（GQL）

R1・R2 は会員（CRM。フェーズ B）が要るので、フェーズ A では人物の代わりに端末で同じ形の SQL を書き、c1_star の素の SQL と比べた。

| SQL | パターン | 結果 |
|---|---|---|
| `r1_device_sessions_to_first_order_c2_gql.sql` | 注文の Satellite → 注文 ← link_order_device → 端末、端末 ← link_device_session → セッション ← セッションの属性 | 3,670 端末・8,443 セッション・平均 2.3005。c1_star（`fct_orders`・`fct_sessions`）と一致 |
| `r2_device_next_order_products_c2_gql.sql` | 明細 → 注文 ← 注文の Satellite、注文 ← link_order_device → 端末、明細 → 商品 | X = 9196652、1〜5位とも c1_star（`fct_order_lines`・`fct_orders`）と一致 |

- フェーズ B では、`hub_member`・`link_member_device`・Same-As Link をノードに足し、パターンの前に「会員 → 端末」を足す。`c2_graph` は 16 ノードを超えるが、GQL には 10 の上限がないので1つのままでよい（`GRAPH_EXPAND` 用の Graph は会員の部分を足すと 10 を超えるので、分け方を考え直す）
