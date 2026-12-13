# C2: Raw Vault の上に直接張る Graph（`c2_graph`）

M6（cafenoctua/notes#126）。Business Vault も Mart も作らず、Raw Vault（`raw_vault`。`models/raw_vault/README.md`）に直接 Property Graph を張る。
フェーズ B の会員（CRM）は M9（cafenoctua/notes#129）で足した（下の「会員（フェーズ B）」）。

- Graph の DDL は手で書いた（Mart がないので semantic model からは生成しない）。ノードとエッジの定義は `macros/c2_graph.sql` の1か所
- 置き場所はすべて `c2_graph`（モデルの `config(schema='c2_graph')`）。タグは `c2_graph`（公開層は `public` も）
- Gemini のエージェントに渡す C2 の公開層は、この Graph と `c2_graph` の view だけ。Hub・Link は Graph のノードとしてだけ見せる（`raw_vault` のテーブルを直接は渡さない）

```sh
cd dbt-gcp-enhance/dbt
$DBT build -s tag:c2_graph         # view（7）→ テスト → Graph（4）。raw_vault は作り直さない
$DBT compile -s path:analyses/c2   # 問いを解く SQL（analyses/c2/）の展開
```

## モデル

| モデル | 実体 | 中身 |
|---|---|---|
| `c2_graph` | property_graph | すべてのノード（21）とエッジ（24）。GQL 用。ノードが 10 を超えるので `GRAPH_EXPAND` には使えない（下の「GRAPH_EXPAND の上限」） |
| `c2_graph_orders` | property_graph | 注文・商品の部分（10 ノード・9 エッジ）。`GRAPH_EXPAND` 用 |
| `c2_graph_ga4` | property_graph | 端末・セッション・イベントの部分（9 ノード・9 エッジ）。`GRAPH_EXPAND` 用 |
| `c2_graph_members` | property_graph | 会員（CRM）の部分（6 ノード・6 エッジ）。`GRAPH_EXPAND` 用（フェーズ B） |
| `c2_sat_order_history` | view | `sat_order` の履歴（1注文 × 届いた時点。`ldts`・`ledts`） |
| `c2_sat_order_line_history` | view | `sat_order_line` の履歴（1明細 × 届いた時点） |
| `c2_sat_product_history` | view | `sat_product` の履歴（PIM の履歴の届いた1行）。`effective_from`/`effective_to`（版の有効期間）と `ldts`/`ledts`（届いた・置き換えられた時刻）の2つの時間の軸 |
| `c2_sat_product_state_history` | view | `sat_product_state` の履歴（1商品 × 届いた時点） |
| `c2_session_attributes` | view | セッションの属性（1セッション）。`nh_link_ga4_event` を `hk_session_h` ごとに集計する（c1_star の `fct_sessions` と同じ規則） |
| `c2_sat_member_history` | view | `sat_member` の履歴（1会員 ID × 届いた時点）。フェーズ B |
| `c2_sat_member_device_history` | view | `sat_member_device` の履歴（1会員 × 1端末 × 届いた時点。`linked_at`）。フェーズ B |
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

会員（c2_graph_members。フェーズ B）

  sat_member_history ──> hub_member <── link_member_device ──> hub_device
                          ^      ^              ^
              （本人）    │      │（代表）       │
                          sal_member      sat_member_device_history

c2_graph = 上の3つを合わせたもの（hub_order・hub_product・hub_device は共通）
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
| `c2_graph_members` | `link_member_device` | 会員と端末の組（→ 会員・端末） |
| | `sal_member` | 会員と代表の会員の組（→ 本人・代表の `hub_member`。2本のエッジで同じノードに届くので、列は `<エッジ名>_hub_member_*` に分かれる） |
| | `sat_member_history` / `sat_member_device_history` | 会員の属性・紐づけの `linked_at` |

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

### 会員（フェーズ B。M9 = cafenoctua/notes#129）

Raw Vault の `hub_member`・`link_member_device`・`sal_member`（Same-As Link）と、Satellite の履歴 view 2つ（`c2_sat_member_history`・`c2_sat_member_device_history`）をノードに足した（5 ノード・6 エッジ）。

- `sal_member` から `hub_member` へは2本のエッジを張った。`sal_member_to_hub_member`（本人。`hk_member_h`）と `sal_member_to_master_hub_member`（代表。`hk_master_member_h`）
  - GQL では、エッジのラベルで向きを分ける: `(m:hub_member)<-[:sal_member_to_hub_member]-(:sal_member)-[:sal_member_to_master_hub_member]->(pm:hub_member)`。ラベルを書かないと、本人と代表を取り違えたパスも当たる
  - 人物（名寄せ後）は「代表の `hub_member`」。代表は自分自身を指す行も持つので、どの会員 ID からも同じパターンで人物に届く
- 端末 → 人物は `hub_device ← link_member_device → hub_member ← sal_member → 代表の hub_member`（4 ホップ）。注文・セッションの前に足す
  - 同じ端末が同じ人物の2つの会員 ID に紐づく（1,067 端末）と、同じ注文・セッションのパスが2本になる。問いの SQL では `DISTINCT` で除く（罠は C2 でも残る）
- `linked_at`（あとから判明する紐づけ）は `sat_member_device_history` にある。Graph はどの紐づけも同じにつなぐので、`linked_at` で絞らなければ紐づけは過去にさかのぼって効く
- `GRAPH_EXPAND` 用の Graph の分け方（下の「GRAPH_EXPAND の上限」）: 会員の部分を `c2_graph_members`（6 ノード・6 エッジ）に分けた
  - `c2_graph_orders` は 10 ノードで足す余地がない。`c2_graph_ga4` は 9 ノード・9 エッジで、会員の 5 ノード・6 エッジは入らない
  - 会員の部分を注文・GA4 の Graph に入れても、`GRAPH_EXPAND` は根から多対一のエッジしかたどれないので、端末 → 会員（`hub_device` から見て一対多）には届かない。
    どの分け方でも、会員と注文・セッションは別の `GRAPH_EXPAND` をハッシュキーで JOIN することになる。なので領域ごとに分けた
  - `c2_graph`（GQL）は 1つのまま 21 ノード・24 エッジ。GQL には 10 の上限がない（BigQuery で通った）

## BigQuery で分かったこと（オンデマンド。2026-12-09）

### GRAPH_EXPAND の上限（ノード・エッジとも 10）

- すべてを1つにした Graph（16 ノード・18 エッジ）を `GRAPH_EXPAND` に渡すと `Property graph has 16 node tables, which exceeds the maximum of 10` で失敗する。エッジも同じで、11 本だと `Property graph has 11 valid edge tables, which exceeds the maximum of 10`
  - Graph の作成（`CREATE PROPERTY GRAPH`）は通る。`start_node` で届く範囲を絞っても、数えるのは Graph の全体
  - BigQuery の quotas のページ（Graph の上限）には書かれていない（2026-12-09 に確認）
- そこで、同じ定義から3つ作った
  - `c2_graph`: すべて。GQL（`GRAPH_TABLE` / `MATCH`）用
  - `c2_graph_orders`・`c2_graph_ga4`: `GRAPH_EXPAND` 用に 10 以下に分けたもの。`link_order_device` は `c2_graph_ga4` に入れると 11 エッジになるので、`c2_graph_orders` にだけ入れた
  - `c2_graph_members`（フェーズ B）: 会員の部分（上の「会員（フェーズ B）」）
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
  - フェーズ B（21 ノード）では、R2 の GQL（処理 19.5 MB）が 200 MiB 課金された。G1 の `GRAPH_EXPAND`（5回、処理 29.8 MB）は 150 MiB、C3 の G1（`c3_graph` 10 ノード、処理 1.7 MB）は 100 MiB。ノードの数 × 10 MiB と合う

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

### フェーズ B の問い（G1・R1・R2）

フェーズ A で端末を人物の代わりにして書いた R1・R2 の GQL（`r1_device_*`・`r2_device_*`）を、会員 → 端末のパターンを足して人物単位に書き換えた（ファイル名も変えた）。G1 は GQL と `GRAPH_EXPAND` の両方で書いた。
比べ方は上と同じ（G1 は `member_rank` で FULL OUTER JOIN、NULL でも結合できるように置き換えてから、片方にしかない行と、金額の 0.005 を超える差を数えた。R1 は人物数と平均の 1e-6 の差、R2 は順位ごとに X・商品・人数）。

| 問い | SQL | 結果 |
|---|---|---|
| G1 vs `truth_g1` | `g1_member_rank_net_sales_c2_gql.sql` | 5 行すべて一致（bronze 41,867.7・silver 25,740.6・gold 14,363.6・platinum 3,897.1・non_member 216,887.3。純売上の合計 302,756.3） |
| G1 vs `truth_g1` | `g1_member_rank_net_sales_c2.sql`（`GRAPH_EXPAND`） | 5 行すべて一致 |
| R1 vs `truth_r1` | `r1_sessions_to_first_purchase_c2_gql.sql` | 一致（1,038 人・2,985 セッション・平均 2.8757） |
| R2 vs `truth_r2` | `r2_next_order_products_c2_gql.sql` | 一致（X = 9196652、1〜5位の商品・人数とも） |

| 問い | C2 `GRAPH_EXPAND` | C2 GQL |
|---|---|---|
| G1 | 33 行・JOIN 5・5回（`c2_graph_members` 2・`c2_graph_orders` 3）・29.8 MB | 40 行・JOIN 1・3回（15 ホップ）・36.5 MB |
| R1 | — | 37 行・JOIN 1・2回（14 ホップ）・246.8 MB |
| R2 | — | 62 行・JOIN 3・1回（10 ホップ）・19.5 MB |

（行数はコメント・空行・`config` を除いた行、JOIN は明示の JOIN の数、回数は `GRAPH_EXPAND` / `GRAPH_TABLE` の数、処理量は dry run）

- GQL では「端末 → 会員 → 代表の会員」の 4 ホップを、注文・セッションのパターンの後ろに足すだけで、フェーズ A の端末単位の SQL とほぼ同じ形のまま人物単位になる
- `GRAPH_EXPAND` では、端末 → 会員・会員 → 代表・代表 → ランクが別々の根になり、注文側と合わせて 5 回の `GRAPH_EXPAND` をハッシュキーで JOIN した。Measures は使わず、生の列を SUM した（素の SQL とほとんど変わらない）
- R1 がいちばん重い（246.8 MB）。人物の全端末のセッションを出すのに、セッションの属性（`c2_session_attributes`。view で毎回 `nh_link_ga4_event` を集計する）を読むため
- 罠は C2 でも残る（Graph は防がない）
  - 同じ人物の2つの会員 ID に紐づく端末（1,067）では、同じ明細・セッションのパスが2本になる。そうした端末のキャンセルされていない注文は 14 件で、`DISTINCT` を忘れるとその分が2回数えられる
  - `sat_member_device_history.linked_at` で「注文の時点で分かっていた紐づけ」に絞ると、注文より後に判明した紐づけを持つ人物（253 人）の注文が欠けたり別の扱いになったりする

## 作る量

`scripts/count_models/count_models.py`（`count_models.toml` に Raw Vault・C2・C3 を足した）。M9 のあと、フェーズ B の会員を含む。
C2 の Graph は手で書くので、定義のマクロ（`macros/c2_graph.sql`）をモデル1つとして SQL 行に入れた（Graph のファイル 4 は、マクロを呼ぶだけの薄いモデル）

| 構成 | モデル | SQL 行 | YAML 行 | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|
| Raw Vault | 35 | 547 | 922 | 0 / 0 | 0 / 0 |
| C2 | 8 | 527 | 308 | 4 / 58 | 14 / 422 |
| C2（Raw Vault を含む） | 43 | 1,074 | 1,230 | 4 / 58 | — |
| C3（Raw Vault を含む。比べる用） | 45 | 870 | 2,032 | 1 / 191（生成物） | — |

### M9（フェーズ B の会員）で変えた量

`git diff --numstat`（main との差。README を除く）。C3 の行と合わせて `models/marts/c3_mart/README.md` にも同じ表がある

| 部分 | パス | ファイル | 追加 / 削除（行） | 足したモデル | 作り直したモデル |
|---|---|---:|---:|---|---|
| Raw Vault | `models/raw_vault/` | 10 | +340 / −2 | `stg_dv_crm_members`・`stg_dv_crm_member_devices`・`hub_member`・`link_member_device`・`sat_member`・`sat_member_device`・`sal_member`（7） | `hub_device`（source を足しただけ。incremental のまま、行は変わらない） |
| フェーズ B の切り替え | `dbt_project.yml`・`models/staging/` | 5 | +10 / −8 | — | `stg_crm_*`（既定で有効になった） |
| C2 | `models/c2_graph/`・`macros/c2_graph.sql` | 6 | +213 / −7 | `c2_sat_member_history`・`c2_sat_member_device_history`・`c2_graph_members`（3） | `c2_graph` |
| C2 の問い | `analyses/c2/` | 4 | +140 / −45 | — | — |
| C3 | `models/marts/c3_mart/`（`graph/` を除く） | 6 | +212 / −25 | `c3_dim_member`（1） | `c3_fct_orders`・`c3_fct_order_lines`・`c3_fct_returns`・`c3_fct_sessions`、`c3_fct_category_device_activity`（中身は同じ） |
| C3 の Graph（生成物） | `models/marts/c3_mart/graph/` | 1 | +16 / −0 | — | `c3_graph` |
| C3 の問い | `analyses/c3/` | 3 | +123 / −0 | — | — |

- C2 の増分（+213）のうち、マクロのノード・エッジの定義が +96、view 2つの contract の YAML が +77
- C2 の会員は Mart を通らないので、名寄せ（`sal_member`）は問いの SQL のパターン（GQL の 4 ホップ）で毎回たどる。C3 は Mart の `person_key` に入れてあるので、問いの SQL は `person_key` を読むだけ
