# C3（Raw Vault → Information Mart）の公開層 `c3_mart`（フェーズ A・B）

cafenoctua/notes#127（M7）、フェーズ B の会員は cafenoctua/notes#129（M9）。C3 は、すべての領域を Raw Vault（`raw_vault`。`models/raw_vault/README.md`）に通し、その上に C1 と同じ形の Information Mart を組む構成。
C3 の Gemini エージェントは `c3_mart` だけを見るので、`c3_mart` に C1 のスター（`c1_star`）と同じテーブル名・列のテーブルと、Graph（`c3_graph`）を置く。

| ファイル | 中身 |
|---|---|
| `c3_<C1 のモデル名>.sql`（10）| `raw_vault` の Hub・Link・Satellite から C1 のモデルと同じ列を組む SQL（`c3_dim_member` はフェーズ B。C1 の `dim_member` は M10 で合わせた） |
| `_c3_mart__models.yml` | テーブル・列の description、contract、テスト（C1 と同じもの）、semantic model と指標（`c3_*`）、`c3_graph` の config |
| `graph/c3_graph.sql` | `scripts/gen_graph` で `c3_*` の semantic model だけから生成した Graph（手で編集しない）。ラベル・MEASURE 名は `c1_graph` と同じ |
| `../../../analyses/c3/` | K1・K2・G2・T1・T2 を `c3_graph` で解く SQL（`analyses/c1/` とはグラフ名だけが違う）。フェーズ B の G1・R1・R2 |

`dbt_project.yml` は変えていない。データセット・タグ・contract などは `_c3_mart__models.yml` の `config:` に書いた（C4 と同じ）。

```sh
cd dbt-gcp-enhance/dbt
$DBT build -s tag:raw_vault   # Raw Vault（先に要る）
$DBT build -s tag:c3_mart     # c3_mart のテーブル 10 + c3_graph + テスト 46
```

## 何を読むか（決めたこと）

- `c3_mart` のモデルが読むのは `raw_vault` と、`c3_mart` の別のモデルだけ。`c1_star`（staging・スター・snapshot）は読まない
  - C1 のモデルが別のモデルを読むところ（`fct_order_lines` → `dim_product_version`、`fct_category_device_activity` → `fct_item_views` など）は、C3 でも `c3_` のモデルを読む
  - `c3_dim_date` は C1 の `dim_date` と同じ式（どのテーブルも読まない日付の列）
- staging で作っていた列（業務の規則）は Mart で作る。式は staging と同じ
  - `order_line_id`（`order_id-line_number`）、`is_cancelled`（`order_status = 'cancelled'`）、`return_date`（`returned_at` の America/Los_Angeles の日付）
  - `product_version_key`（`product_id|valid_from の America/Los_Angeles の日付`）、`session_key`（`user_pseudo_id-ga_session_id`）、`event_item_key`（`event_key-item_index`）
- Satellite は今は1キー1行だが、どれも「キーごとに ldts が最大の行」に絞ってから使う（内容が変わった行が届いても壊れないように）

| C3 のモデル | 読むもの | 組み方 |
|---|---|---|
| `c3_dim_date` | なし | C1 の `dim_date` と同じ |
| `c3_dim_product` | `hub_product`・`sat_product_state` | 商品ごとに ldts が最大の行 |
| `c3_dim_product_version` | `hub_product`・`sat_product` | 版（`hk_product_h` × `valid_from`）ごとに ldts が最大の行（あとから届いた訂正が勝つ）。`recorded_at` は ldts。`previous_list_price` は C1 と同じ `lag` |
| `c3_fct_orders` | `hub_order`・`sat_order`・`link_order_device`・`hub_device`・`link_order_product`・`sat_order_line`・`link_order_session`・`hub_session` | 明細の数・数量を足す。`session_key` は `link_order_session` で ldts が最も早い組のセッション、`is_measured_in_ga4` はその組があるか |
| `c3_fct_order_lines` | `link_order_product`・`sat_order_line`・`hub_order`・`hub_product`、`c3_fct_orders`・`c3_dim_product_version` | 注文の端末・時刻・キャンセルは `c3_fct_orders`、版は `valid_from <= ordered_at < valid_to` |
| `c3_fct_returns` | `nh_link_return`・`hub_order`・`hub_product`、`c3_fct_orders` | 端末は `c3_fct_orders` |
| `c3_fct_sessions` | `nh_link_ga4_event`・`hub_session` | イベントをセッションごとに集計。端末の種類などは最初のイベントの NULL でない値（staging と同じ規則） |
| `c3_fct_item_views` | `nh_link_ga4_event_item`・`nh_link_ga4_event`・`hub_device`・`hub_session`・`hub_product` | イベント名が `view_item` の items。`item_id` が無効値の要素は unknown key で `hub_product` に当たらず `product_id` が NULL（C1 と同じ） |
| `c3_fct_category_device_activity` | `c3_fct_item_views`・`c3_dim_product`・`c3_fct_order_lines`、GA4 の purchase の items（`nh_link_ga4_event_item`・`nh_link_ga4_event`・`hub_device`・`hub_product`） | C1 と同じ集計 |
| `c3_dim_member`（フェーズ B） | `hub_member`・`sat_member`・`sal_member`・`link_member_device` | 代表の会員 ID（`sal_member`）ごとに1行。属性は代表の会員 ID の `sat_member`（ldts が最大の行） |

- フェーズ B で `c3_fct_orders`・`c3_fct_sessions` に `person_key` を足した（`link_member_device` → `hub_device`、`sal_member` → 代表の `hub_member`）。`c3_fct_order_lines`・`c3_fct_returns` は `c3_fct_orders` から引く

- 組み方は `models/raw_vault/README.md` の「C3（Information Mart）」で `c1_star` と突き合わせた SQL をもとにした
- `fct_orders.session_key`: C1 は GA4 の purchase のイベントのうち最初のもののセッション、C3 は `link_order_session`（transaction_id があるイベントすべて）で ldts が最も早い組のセッション。このデータでは transaction_id があるのは purchase だけなので同じ値になる（下の突き合わせで 0 / 0）
- `dim_product_scd2`（snapshot）に当たるモデルは作らない。C1 の semantic model・Graph が使うのは `dim_product_version` だけ。訂正の前の内容は `raw_vault.sat_product` に残っている
- テストは C1 と同じもの（`unique`・`not_null`・`relationships`。`relationships` の先は `c3_` のモデル）。C4（写し）と違い、中身を自前で組むので値の検査も C3 で持つ

## 名前の付け方

C4（`models/marts/c4_mart/README.md`、PR #74・#76）と同じ決め方。1つの dbt プロジェクトで名前が重複できないものに `c3_` を付け、BigQuery のテーブル名と Graph の中の名前は C1 と同じにする。

| もの | C1 | C3 |
|---|---|---|
| dbt のモデル名 | `fct_orders` | `c3_fct_orders` |
| BigQuery のテーブル（`alias`） | `c1_star.fct_orders` | `c3_mart.fct_orders` |
| semantic model 名 | `fct_orders` | `c3_fct_orders` |
| entity 名 | `sales_order`、`product` など | `c3_sales_order`、`c3_product` など（C1 の semantic model と join できないように） |
| 指標名 | `line_amount_not_cancelled` | `c3_line_amount_not_cancelled` |
| Graph のラベル | `fct_orders` | `fct_orders`（semantic model の `config.meta.gen_graph.label`） |
| Graph の MEASURE 名 | `line_amount_not_cancelled` | `line_amount_not_cancelled`（simple 指標の `config.meta.gen_graph.measure_name`） |
| gen_graph が `ref` するモデル | `fct_orders` | `c3_fct_orders`（semantic model の `config.meta.gen_graph.ref`。alias が C1 と同じなので明示する） |
| Graph | `c1_star.c1_graph` | `c3_mart.c3_graph` |

- time spine は C1 の `dim_date` だけ。`c3_dim_date` には付けない
- `_c3_mart__models.yml` の description・semantic model・指標の式は C1 と同じ（C4 の YAML の `c4_` を `c3_` にし、C1 のテストを足した）。
  description を変えたのは、C1 では `c1_star` の別のテーブルを指していた2か所（`dim_product_version` の表の description と、`ga4_purchase_item_count`）だけ。どちらも Graph のプロパティの description には出ない

## Graph の作り直し方

ラベル・MEASURE 名の上書き（`label`・`measure_name`）は PR #76（`feat/dbt-gcp-c4-graph-names`）の gen_graph にしかない。
このブランチの gen_graph（main と同じ）で生成すると、ラベルと MEASURE 名に `c3_` が付き、`--check` も差分ありで終了コード 1 になる。#76 がマージされるまでは #76 のブランチの gen_graph で生成する。

```sh
cd dbt-gcp-enhance/dbt
$DBT parse

cd ../scripts/gen_graph   # #76 のマージ後。それまでは #76 のブランチの scripts/gen_graph で --manifest にこのブランチのパスを渡す
C3=c3_dim_date,c3_dim_product,c3_dim_product_version,c3_dim_member,c3_fct_orders,c3_fct_order_lines,c3_fct_returns,c3_fct_sessions,c3_fct_item_views,c3_fct_category_device_activity
uv run gen-graph --manifest ../../dbt/target/semantic_manifest.json \
  --graph-name c3_graph --out ../../dbt/models/marts/c3_mart/graph --include-semantic-models $C3
# --check を付けると、生成物が最新か確かめる
```

- `c3_graph.sql` は `c1_graph.sql` と `ref()` の先（`ref('fct_orders')` / `ref('c3_fct_orders')`）だけが違う（18 か所。ラベル・プロパティ・description・MEASURE・エッジ名は同じ）。
  `diff <(sed "s/ref('c3_/ref('/" c3_mart/graph/c3_graph.sql) c1_star/graph/c1_graph.sql` で差分なし
  - フェーズ B（M9）で `c3_graph` に `dim_member` と `person_key` が入った。M10（cafenoctua/notes#130）で C1 に同じものを入れ、この diff はまた差分なしになった
- 根と `start_node` は C1 と同じ（`dbt/README.md` の「C1 の Graph」）

## フェーズ B: 会員（M9）と、C1 が合わせる形（M10 へ）

C3 を先に作り、C1（M10）はこの形に合わせる。合わせたあとは、C1 と C3 の同じ名前のテーブルが `EXCEPT DISTINCT` で両方向 0、`c3_graph.sql` と `c1_graph.sql` が `ref()` の先だけ違う、になる。
`EXCEPT DISTINCT` は列の位置で比べるので、列の順番も下の表と同じにする（contract の YAML の順番がテーブルの列の順番になる）。

### 人物（名寄せ）の決め方

- 人物 = 同じ `email_hash` を持つ会員 ID の集まり。代表の会員 ID は、その中で `registered_at` が最も早いもの（同時刻なら `member_id` の小さいほう）。`person_key` = 代表の会員 ID
  - C3 は Raw Vault の `sal_member`（Same-As Link）をそのまま使う。C1 は `stg_crm_members` から同じ規則で組む（`row_number() over (partition by email_hash order by registered_at, member_id) = 1`）
- 端末 → 人物: 端末に紐づくすべての会員 ID（`stg_crm_member_devices` / `link_member_device`）の代表。`linked_at` では絞らない（あとから判明した紐づけも過去にさかのぼって効かせる）
  - 1端末が別々の人物に紐づいたら代表の会員 ID の小さいほう（`min(person_key)`）。このデータでは 0 件
  - 会員に紐づいていない端末の行は `person_key` が NULL
- ファクトに付けるのは `person_key` だけ。会員 ID（`member_key`）は付けない。同じ端末が同じ人物の2つの会員 ID に紐づく（1,067 端末）ので、端末から会員 ID は1つに決まらない

### テーブルと列

| テーブル（C1 / C3 の alias） | grain | 変更 | 列（この順番） |
|---|---|---|---|
| `dim_member` | 1人物（`person_key`） | 新規 | `person_key` STRING（主キー）, `email_hash` STRING, `member_rank` STRING, `registered_at` TIMESTAMP, `member_id_count` INT64, `device_count` INT64 |
| `fct_orders` | 1注文 | 列を足す | `order_id`, `user_pseudo_id`, **`person_key`**, `session_key`, `ordered_at`, …（以降は今と同じ） |
| `fct_order_lines` | 1明細 | 列を足す | `order_line_id`, `order_id`, `line_number`, `product_id`, `product_version_key`, `user_pseudo_id`, **`person_key`**, `ordered_at`, …（以降は今と同じ） |
| `fct_returns` | 1返品 | 列を足す | `return_id`, `order_line_id`, `order_id`, `product_id`, `user_pseudo_id`, **`person_key`**, `returned_at`, …（以降は今と同じ） |
| `fct_sessions` | 1セッション | 列を足す | `session_key`, `user_pseudo_id`, **`person_key`**, `ga_session_number`, …（以降は今と同じ） |
| `fct_item_views`・`fct_category_device_activity`・`dim_date`・`dim_product`・`dim_product_version` | | 変えない | |

- `dim_member` の値: `email_hash`・`member_rank`・`registered_at` は代表の会員 ID の値。`member_id_count` は同じ代表を指す会員 ID の数、`device_count` はそれらの会員 ID に紐づく端末の重複なしの数
- `fct_order_lines.person_key`・`fct_returns.person_key` は `fct_orders.person_key`（注文の端末の人物）と同じ値。`fct_sessions.person_key` は端末の人物
- テスト: `dim_member.person_key` に `unique`、`member_rank` に `not_null`・`accepted_values`（bronze / silver / gold / platinum）。各ファクトの `person_key` に `dim_member.person_key` への `relationships`
- description は `_c3_mart__models.yml` の列の description をそのまま使う（Graph のプロパティの description に出るので、`c3_graph.sql` と `c1_graph.sql` の diff に効く）。
  モデルの description は Graph に出ないので、C1 は `raw_vault.sal_member` の代わりに staging を書いてよい
- BigQuery での件数（C1 で同じになるはず）: `dim_member` 53,924 行（会員 ID 54,991、端末 80,520）。`person_key` がある行は `fct_orders` 1,336 / 4,681、`fct_sessions` 106,922 / 360,129
  - `person_key` は `truth.gen_device_person` の `primary_member_id` と 4,681 注文すべてで一致（NULL も含めて）。`dim_member.member_rank` も正解の人物のランクと 53,924 行すべて一致

### semantic model と Graph（C1 の名前。C3 は `c3_` を付ける）

| semantic model | 変更 | entity | dimension | simple 指標（MEASURE 名） |
|---|---|---|---|---|
| `dim_member` | 新規。`agg_time_dimension: registered_at` | primary `person`（`person_key`） | `member_rank`（categorical）、`registered_at`（time、day） | `person_count`（`count_distinct`、`person_key`） |
| `fct_orders` | `person_key` を足す | foreign `person`（`person_key`）→ `dim_member` のエッジ `fct_orders_to_dim_member` | — | 変えない |
| `fct_order_lines` | `person_key` を足す（`user_pseudo_id` と同じく dimension にしない。Graph のプロパティにも出ない） | — | — | 変えない |
| `fct_returns` | `person_key` を足す | — | `person_key`（categorical） | 変えない |
| `fct_sessions` | `person_key` を足す | — | `person_key`（categorical） | 変えない |

- C3 の名前: semantic model `c3_dim_member`（`config.meta.gen_graph`: `ref: c3_dim_member`、`label: dim_member`）、entity `c3_person`、指標 `c3_person_count`（`measure_name: person_count`）
- `person_key` は `user_pseudo_id` と同じ扱いにした（`fct_orders` だけ entity にしてエッジを張り、ほかは `user_pseudo_id` が dimension なら dimension、そうでなければ素の列）
- エッジは `fct_orders → dim_member` の1本だけ。`fct_sessions → dim_member` は張らない
  - 明細の根から `fct_order_lines → fct_orders → dim_member` と `fct_orders → fct_sessions → dim_member` の2通りで `dim_member` に届き、列がエッジごとに分かれるため（`dbt/README.md` の「根と start_node」）
  - セッションの人物は `fct_sessions_person_key`（プロパティ）で見る
- `c3_graph`（= C1 の `c1_graph`）は 10 ノード・10 エッジになった。`GRAPH_EXPAND` の上限（ノード・エッジとも 10）にちょうど届いている。これ以上ノードかエッジを足すと `GRAPH_EXPAND` に使えなくなる
- gen_graph の `--include-semantic-models` に `dim_member`（C3 は `c3_dim_member`）を足す（上の「Graph の作り直し方」）
- MetricFlow でも `c3_sales_order__c3_person__member_rank` で明細の金額を会員ランク別に出せた（`mf query`。会員でない注文は NULL の行）。`mf validate-configs` は ERRORS 0 / WARNINGS 0

### フェーズ B の問い（`analyses/c3/`）

比べ方は下の「BigQuery での確認」と同じ（G1 は `member_rank` で FULL OUTER JOIN し、NULL でも結合できるように置き換えた。R1 は人物数と平均、R2 は順位ごとに X・商品・人数）

| 問い | SQL | 結果 | 大きさ |
|---|---|---|---|
| G1 vs `truth.truth_g1` | `g1_member_rank_net_sales_c3.sql`（Measures） | 5 行すべて一致（純売上の合計 302,756.3） | 23 行・JOIN 1・`GRAPH_EXPAND` 2回・1.7 MB |
| R1 vs `truth.truth_r1` | `r1_sessions_to_first_purchase_c3.sql`（テーブル） | 一致（1,038 人・2,985 セッション・平均 2.8757） | 21 行・JOIN 1・0回・15.7 MB |
| R2 vs `truth.truth_r2` | `r2_next_order_products_c3.sql`（テーブル） | 一致（X = 9196652、1〜5位） | 54 行・JOIN 3・0回・0.4 MB |

- G1: 明細と返品は別の根なので2つの `GRAPH_EXPAND` をランクで JOIN する。会員でない注文はランクが NULL なので、JOIN の前に `'non_member'` に置き換える。
  置き換えずに `USING (member_rank)` で JOIN すると、会員でない注文の返金（7,476.6）が引かれず non_member だけが合わない（試した）
- R1・R2 は Graph を使わず、テーブルの SQL で書いた。R1 は「最初の注文の時刻以前に始まったセッション」という時刻の比較、R2 は人物ごとの注文の順番（ウィンドウ関数）で、どちらも Measures では書けない。
  `fct_orders`・`fct_sessions`・`fct_order_lines` が `person_key` を持つので、端末をまたぐ JOIN はいらない
- 罠は C3 でも残る: `fct_*` の `user_pseudo_id`（端末）で数えると人物単位にならない。`person_key` を使うかどうかは用語集の「人物」による

## BigQuery での確認（dbt Fusion 2.0.14・オンデマンド・2026-12-09）

- `dbt build -s tag:c3_mart`: 9テーブル + `c3_graph` + テスト 39 がすべて成功（warning は C1 と同じ、主キーが NOT ENFORCED・NUMERIC の精度）
- `c3_graph` の DDL が参照するテーブルはすべて `c3_mart`。manifest の依存も `raw_vault` と `c3_mart` だけ（`c1_star` はない）
- `mf validate-configs`（dbt-metricflow 0.16.0）: 静的な検証、BigQuery に対する検証（semantic model・dimension・entity・measure・metric）とも ERRORS 0 / WARNINGS 0（C1 と C3 の両方）
  - `mf query --metrics c3_quantity_per_order_not_cancelled,c3_line_amount_per_order_not_cancelled` は 4.40043 / 66.9586（`truth.truth_g2` と同じ）
- `gen-graph --check`（#76 のブランチの gen_graph）: `c3_graph`・`c1_graph` とも差分なし

`c3_mart` の各テーブルと `c1_star` の同じ名前のテーブルを `EXCEPT DISTINCT` で両方向に比べた（全列）

| テーブル | 行数（C3 / C1） | C3 にだけある行 | C1 にだけある行 |
|---|---:|---:|---:|
| `dim_date` | 731 / 731 | 0 | 0 |
| `dim_product` | 1,393 / 1,393 | 0 | 0 |
| `dim_product_version` | 1,759 / 1,759 | 0 | 0 |
| `fct_orders` | 4,681 / 4,681 | 0 | 0 |
| `fct_order_lines` | 13,908 / 13,908 | 0 | 0 |
| `fct_returns` | 396 / 396 | 0 | 0 |
| `fct_sessions` | 360,129 / 360,129 | 0 | 0 |
| `fct_item_views` | 2,748,246 / 2,748,246 | 0 | 0 |
| `fct_category_device_activity` | 276,430 / 276,430 | 0 | 0 |

フェーズ B（M9）で `person_key` を足したあと、`fct_orders`・`fct_order_lines`・`fct_returns`・`fct_sessions` を `person_key` を除いて同じように比べ、4つとも両方向 0 だった（足した列のほかは変わっていない）。

`analyses/c3/` の結果を正解（`truth.truth_*`）とキーの列で FULL OUTER JOIN し、片方にしかない行と、値の不一致（金額は 0.005、CVR・平均は 1e-6 の許容）を数えた。
キーは NULL も等しいとみなして結合し（キーが NULL の行は 0）、片方にしかない行は各側に足した印の列で数えた。G2 は分析の SQL が丸めているので、正解も同じ桁に丸めて比べた。

| 問い | 結果 |
|---|---|
| K1（`k1_daily_category_sales_c3.sql`）vs `truth.truth_k1` | 624 行すべて一致（過不足 0、値の不一致 0、合計 161,671.1） |
| K2（`k2_category_view_to_purchase_cvr_c3.sql`）vs `truth.truth_k2` | 45 行すべて一致（閲覧者の合計 268,010、購入者の合計 1,185、CVR の不一致 0） |
| G2（`g2_order_averages_c3.sql`）vs `truth.truth_g2` | 一致（平均点数 4.4004、平均注文額 66.96） |
| T1（`t1_category_sales_at_order_c3.sql`）vs `truth.truth_t1` | 37 行すべて一致（合計 56,621.3） |
| T2（`t2_quantity_around_price_change_c3.sql`）vs `truth.truth_t2` | 294 行すべて一致（前後の定価・数量。数量の合計 2,246 / 2,620） |

C1 の結果（`dbt/README.md`）と同じ値（K1 は C1 と同じ）。

## 作る量（C0・C1・C3）

`scripts/count_models/count_models.py` で数えた（`count_models.toml` に Raw Vault・C2・C3 を足した。M9 のあと、フェーズ B の会員を含む）。

| 構成 | モデル | SQL 行 | YAML 行（うち semantic） | semantic model | 指標（simple / ratio など） | Graph（ファイル / 行） | 問いの SQL（ファイル / 行） |
|---|---:|---:|---:|---:|---:|---:|---:|
| 共有 | 11 | 221 | 403（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C0 | 10 | 194 | 553（0） | 0 | 0 / 0 | 0 / 0 | 4 / 70 |
| C1 | 10 | 194 | 868（315） | 9 | 22 / 3 | 1 / 175 | 5 / 66 |
| Raw Vault | 35 | 547 | 922（0） | 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| C3（Information Mart） | 10 | 323 | 1110（479） | 10 | 23 / 3 | 1 / 191 | 8 / 167 |
| C3（Raw Vault を含む） | 45 | 870 | 2032（479） | 10 | 23 / 3 | 1 / 191 | — |

- 共有: staging（`models/staging/`。フェーズ B の CRM を含む）。どの構成の数にも入れない
- Raw Vault: Hub 5・Link 5・Same-As Link 1・non-historized link 3・Satellite 6 と stage 15（`models/raw_vault/`）。C2 と共有するが、C3 の数には全部入る
- この表は M9 の時点（C0・C1 はまだフェーズ A）。M10 のあとの表と、フェーズ B の変更量の5構成の比較は `models/marts/c4_mart/README.md` の「フェーズ B」
- 数え方は C4 の README と同じ（行数は空行とコメントだけの行を除く。Graph は生成物で手で書く量には入らない）

### M9（フェーズ B の会員）で変えた量

`git diff --numstat`（main との差。README を除く）。モデルは「足した」と「作り直した」（中身か DDL が変わり、build し直したもの）

| 部分 | パス | ファイル | 追加 / 削除（行） | 足したモデル | 作り直したモデル |
|---|---|---:|---:|---|---|
| Raw Vault | `models/raw_vault/` | 10 | +340 / −2 | `stg_dv_crm_members`・`stg_dv_crm_member_devices`・`hub_member`・`link_member_device`・`sat_member`・`sat_member_device`・`sal_member`（7） | `hub_device`（source を足しただけ。incremental のまま、行は変わらない） |
| フェーズ B の切り替え | `dbt_project.yml`・`models/staging/` | 5 | +10 / −8 | — | `stg_crm_*`（既定で有効になった） |
| C2 | `models/c2_graph/`・`macros/c2_graph.sql` | 6 | +213 / −7 | `c2_sat_member_history`・`c2_sat_member_device_history`・`c2_graph_members`（3） | `c2_graph` |
| C2 の問い | `analyses/c2/` | 4 | +140 / −45 | — | — |
| C3 | `models/marts/c3_mart/`（`graph/` を除く） | 6 | +212 / −25 | `c3_dim_member`（1） | `c3_fct_orders`・`c3_fct_order_lines`・`c3_fct_returns`・`c3_fct_sessions`（列を足した）、`c3_fct_category_device_activity`（上流が変わったので作り直し。中身は同じ） |
| C3 の Graph（生成物） | `models/marts/c3_mart/graph/` | 1 | +16 / −0 | — | `c3_graph` |
| C3 の問い | `analyses/c3/` | 3 | +123 / −0 | — | — |

- C2 は Graph の定義（マクロ）と view を手で足す。C3 は Mart の SQL と YAML（contract・テスト・semantic model）を手で足し、Graph は生成する
- C2 の YAML（+77）は view 2つの contract。C3 の YAML（+115）は `dim_member` の contract・テスト・semantic model と、ファクト4つの `person_key`
- どちらも Raw Vault（+340）が下に要る。C3 はさらに、ファクトに人物を付けるために Raw Vault の名寄せ（`sal_member`）を2つのモデルで JOIN し直している

## 未解決・あとでやること

- ~~C1（M10）で `dim_member` と `person_key` を足したら、C1 と C3 がそろったかを確かめる~~ → M10 で確かめた（10 テーブルとも `EXCEPT DISTINCT` が両方向 0、`c3_graph.sql` / `c1_graph.sql` の diff は `ref()` の先だけ。`models/marts/c4_mart/README.md` の「フェーズ B」）
- C1 の YAML（description・semantic model・テスト）を変えたら、C3 の YAML も手で合わせる。列のずれは contract で気づけるが、description と指標の式のずれは気づけない（`c3_graph.sql` と `c1_graph.sql` の diff で気づける）
- MetricFlow の名前（semantic model・entity・指標）は `c3_` 付き。C3 のエージェントに `mf query` を使わせるなら、そこの名前は C1 と違う
- `c3_graph` の description は dbt の docs にだけ残る（`property_graph` materialization は persist_docs をしない。`c1_graph` も同じ）
- `c3_graph` は 10 ノード・10 エッジで `GRAPH_EXPAND` の上限に届いている。さらに足すなら Graph を分ける必要がある
- 用語集（Terraform の `glossary.tf`）の公開層への紐づけに `dim_member`・`person_key` はまだない（このブランチでは Terraform に触れていない）
