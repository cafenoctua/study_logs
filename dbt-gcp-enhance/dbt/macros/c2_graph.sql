{#
  C2 の Graph（models/c2_graph/）のノードとエッジの定義（手書き）。cafenoctua/notes#126
  Raw Vault の Hub・Link と、c2_graph の Satellite の履歴 view・セッションの属性 view を、1か所に書いておく。

    {{ c2_graph_definition(['hub_order', 'hub_product', 'link_order_product', ...]) }}

  - 渡したノードの NODE TABLES と、両端のノードがどちらも渡したノードにあるエッジの EDGE TABLES を返す
  - GRAPH_EXPAND は、ノードのテーブルかエッジのテーブルが 10 を超える Graph を受け付けない
    （Property graph has 16 node tables, which exceeds the maximum of 10 / ... 11 valid edge tables, which exceeds the maximum of 10）。
    すべてを持つ c2_graph（GQL 用）と、GRAPH_EXPAND 用の 10 以下の Graph（c2_graph_orders・c2_graph_ga4・c2_graph_members）を、同じ定義から作るため
  - エッジは多対一。エッジのテーブルは多の側のノードと同じテーブルで、SOURCE が多の側、DESTINATION が一の側
  - sal_member（Same-As Link）から hub_member へは2本（本人 = hk_member_h、代表 = hk_master_member_h）。GQL ではエッジのラベルで区別する
#}
{% macro c2_graph_definition(node_names) -%}
{%- set edges = [
    ['link_order_product_to_hub_order', 'link_order_product', 'hub_order'],
    ['link_order_product_to_hub_product', 'link_order_product', 'hub_product'],
    ['link_order_device_to_hub_order', 'link_order_device', 'hub_order'],
    ['link_order_device_to_hub_device', 'link_order_device', 'hub_device'],
    ['link_device_session_to_hub_device', 'link_device_session', 'hub_device'],
    ['link_device_session_to_hub_session', 'link_device_session', 'hub_session'],
    ['link_order_session_to_hub_order', 'link_order_session', 'hub_order'],
    ['link_order_session_to_hub_session', 'link_order_session', 'hub_session'],
    ['nh_link_return_to_link_order_product', 'nh_link_return', 'link_order_product'],
    ['nh_link_ga4_event_to_hub_device', 'nh_link_ga4_event', 'hub_device'],
    ['nh_link_ga4_event_to_hub_session', 'nh_link_ga4_event', 'hub_session'],
    ['nh_link_ga4_event_item_to_nh_link_ga4_event', 'nh_link_ga4_event_item', 'nh_link_ga4_event'],
    ['nh_link_ga4_event_item_to_hub_product', 'nh_link_ga4_event_item', 'hub_product'],
    ['sat_order_history_to_hub_order', 'sat_order_history', 'hub_order'],
    ['sat_order_line_history_to_link_order_product', 'sat_order_line_history', 'link_order_product'],
    ['sat_product_history_to_hub_product', 'sat_product_history', 'hub_product'],
    ['sat_product_state_history_to_hub_product', 'sat_product_state_history', 'hub_product'],
    ['session_attributes_to_hub_session', 'session_attributes', 'hub_session'],
    ['link_member_device_to_hub_member', 'link_member_device', 'hub_member'],
    ['link_member_device_to_hub_device', 'link_member_device', 'hub_device'],
    ['sal_member_to_hub_member', 'sal_member', 'hub_member'],
    ['sal_member_to_master_hub_member', 'sal_member', 'hub_member'],
    ['sat_member_history_to_hub_member', 'sat_member_history', 'hub_member'],
    ['sat_member_device_history_to_link_member_device', 'sat_member_device_history', 'link_member_device']
] -%}
NODE TABLES (
{%- for name in node_names %}
{{ c2_graph_node(name) }}{{ ',' if not loop.last }}
{%- endfor %}
)
EDGE TABLES (
{%- for edge in edges if edge[1] in node_names and edge[2] in node_names %}
{{ c2_graph_edge(edge[0]) }}{{ ',' if not loop.last }}
{%- endfor %}
)
{%- endmacro %}


{% macro c2_graph_node(name) -%}
{%- if name == 'hub_order' %}
  {{ ref('hub_order') }} AS hub_order
    KEY (hk_order_h)
    LABEL hub_order PROPERTIES (
      hk_order_h OPTIONS(description="注文のハッシュキー"),
      order_id OPTIONS(description="注文 ID（OMS の order_id。GA4 の transaction_id と同じ値）"),
      ldts OPTIONS(description="その注文 ID が最初に現れた行の時刻"),
      rsrc OPTIONS(description="その注文 ID が最初に現れたソースのテーブル"),
      MEASURE(COUNT(hk_order_h)) AS order_count OPTIONS(description="hub_order の行の数（注文 ID の数）")
    )
{%- elif name == 'hub_product' %}
  {{ ref('hub_product') }} AS hub_product
    KEY (hk_product_h)
    LABEL hub_product PROPERTIES (
      hk_product_h OPTIONS(description="商品のハッシュキー"),
      product_id OPTIONS(description="商品 ID（PIM の product_id。GA4 の item_id と同じ値）"),
      ldts OPTIONS(description="その商品 ID が最初に現れた行の時刻"),
      rsrc OPTIONS(description="その商品 ID が最初に現れたソースのテーブル"),
      MEASURE(COUNT(hk_product_h)) AS product_count OPTIONS(description="hub_product の行の数（商品 ID の数）")
    )
{%- elif name == 'hub_device' %}
  {{ ref('hub_device') }} AS hub_device
    KEY (hk_device_h)
    LABEL hub_device PROPERTIES (
      hk_device_h OPTIONS(description="端末のハッシュキー"),
      user_pseudo_id OPTIONS(description="端末の ID（GA4 の user_pseudo_id。OMS の注文の ga_client_id と同じ値）"),
      ldts OPTIONS(description="その端末が最初に現れた行の時刻"),
      rsrc OPTIONS(description="その端末が最初に現れたソースのテーブル"),
      MEASURE(COUNT(hk_device_h)) AS device_count OPTIONS(description="hub_device の行の数（端末の数）")
    )
{%- elif name == 'hub_session' %}
  {{ ref('hub_session') }} AS hub_session
    KEY (hk_session_h)
    LABEL hub_session PROPERTIES (
      hk_session_h OPTIONS(description="GA4 のセッションのハッシュキー"),
      user_pseudo_id OPTIONS(description="セッションの端末の ID（GA4 の user_pseudo_id）"),
      ga_session_id OPTIONS(description="GA4 の ga_session_id（端末の中でセッションを区別する値）"),
      ldts OPTIONS(description="セッションの最初のイベントの時刻"),
      rsrc OPTIONS(description="ソースのテーブル"),
      MEASURE(COUNT(hk_session_h)) AS session_count OPTIONS(description="hub_session の行の数（セッションの数）")
    )
{%- elif name == 'link_order_product' %}
  {{ ref('link_order_product') }} AS link_order_product
    KEY (hk_order_product_l)
    LABEL link_order_product PROPERTIES (
      hk_order_product_l OPTIONS(description="明細のハッシュキー（注文 × 商品 × 明細番号）"),
      hk_order_h OPTIONS(description="注文のハッシュキー（hub_order）"),
      hk_product_h OPTIONS(description="商品のハッシュキー（hub_product）"),
      line_number OPTIONS(description="注文の中の明細番号（OMS の line_number）"),
      ldts OPTIONS(description="明細の注文の ordered_at"),
      MEASURE(COUNT(hk_order_product_l)) AS order_product_count OPTIONS(description="link_order_product の行の数（明細の数）")
    )
{%- elif name == 'link_order_device' %}
  {{ ref('link_order_device') }} AS link_order_device
    KEY (hk_order_device_l)
    LABEL link_order_device PROPERTIES (
      hk_order_device_l OPTIONS(description="注文 × 端末のハッシュキー"),
      hk_order_h OPTIONS(description="注文のハッシュキー（hub_order）"),
      hk_device_h OPTIONS(description="注文した端末のハッシュキー（hub_device）"),
      ldts OPTIONS(description="注文の ordered_at")
    )
{%- elif name == 'link_device_session' %}
  {{ ref('link_device_session') }} AS link_device_session
    KEY (hk_device_session_l)
    LABEL link_device_session PROPERTIES (
      hk_device_session_l OPTIONS(description="端末 × セッションのハッシュキー（hk_session_h と同じ値）"),
      hk_device_h OPTIONS(description="端末のハッシュキー（hub_device）"),
      hk_session_h OPTIONS(description="セッションのハッシュキー（hub_session）"),
      ldts OPTIONS(description="セッションの最初のイベントの時刻")
    )
{%- elif name == 'link_order_session' %}
  {{ ref('link_order_session') }} AS link_order_session
    KEY (hk_order_session_l)
    LABEL link_order_session PROPERTIES (
      hk_order_session_l OPTIONS(description="注文 × セッションのハッシュキー"),
      hk_order_h OPTIONS(description="GA4 の transaction_id の注文のハッシュキー（hub_order）"),
      hk_session_h OPTIONS(description="その transaction_id が現れたセッションのハッシュキー（hub_session）"),
      ldts OPTIONS(description="その組で transaction_id が最初に現れたイベントの時刻")
    )
{%- elif name == 'nh_link_return' %}
  {{ ref('nh_link_return') }} AS nh_link_return
    KEY (hk_return_nl)
    LABEL nh_link_return PROPERTIES (
      hk_return_nl OPTIONS(description="返品のハッシュキー"),
      hk_order_h OPTIONS(description="返品の元の注文のハッシュキー（hub_order）"),
      hk_product_h OPTIONS(description="返品した商品のハッシュキー（hub_product）"),
      hk_order_product_l OPTIONS(description="返品した明細のハッシュキー（link_order_product）"),
      return_id OPTIONS(description="返品 ID（OMS の return_id）"),
      line_number OPTIONS(description="返品した明細の明細番号"),
      return_quantity OPTIONS(description="返品した数量"),
      refund_amount OPTIONS(description="返金額（USD）"),
      returned_at OPTIONS(description="返品された時刻（UTC）"),
      ldts OPTIONS(description="returned_at"),
      MEASURE(COUNT(hk_return_nl)) AS return_count OPTIONS(description="nh_link_return の行の数（返品の数）"),
      MEASURE(SUM(return_quantity)) AS return_quantity_sum OPTIONS(description="return_quantity の合計"),
      MEASURE(SUM(refund_amount)) AS refund_amount_sum OPTIONS(description="refund_amount の合計（USD）")
    )
{%- elif name == 'nh_link_ga4_event' %}
  {{ ref('nh_link_ga4_event') }} AS nh_link_ga4_event
    KEY (hk_ga4_event_nl)
    LABEL nh_link_ga4_event PROPERTIES (
      hk_ga4_event_nl OPTIONS(description="GA4 のイベントのハッシュキー"),
      hk_device_h OPTIONS(description="端末のハッシュキー（hub_device）"),
      hk_session_h OPTIONS(description="セッションのハッシュキー（hub_session）"),
      event_key OPTIONS(description="イベントのキー（GA4 にイベントの ID がないので staging で作った文字列）"),
      event_date OPTIONS(description="GA4 の event_date（America/Los_Angeles の日付）"),
      event_at OPTIONS(description="イベントの時刻（GA4 の event_timestamp）"),
      event_name OPTIONS(description="GA4 のイベント名（page_view・view_item・add_to_cart・purchase など）"),
      ga_session_number OPTIONS(description="GA4 の ga_session_number（その端末の何回目のセッションか）"),
      page_location OPTIONS(description="GA4 の page_location"),
      transaction_id OPTIONS(description="GA4 の ecommerce.transaction_id。ないイベントは NULL"),
      purchase_revenue_usd OPTIONS(description="GA4 の ecommerce.purchase_revenue_in_usd"),
      total_item_quantity OPTIONS(description="GA4 の ecommerce.total_item_quantity"),
      device_category OPTIONS(description="GA4 の device.category"),
      country OPTIONS(description="GA4 の geo.country"),
      traffic_source OPTIONS(description="GA4 の traffic_source.source"),
      traffic_medium OPTIONS(description="GA4 の traffic_source.medium"),
      traffic_campaign OPTIONS(description="GA4 の traffic_source.name（流入キャンペーン）"),
      item_count OPTIONS(description="イベントの items の要素の数"),
      ldts OPTIONS(description="event_at"),
      MEASURE(COUNT(hk_ga4_event_nl)) AS ga4_event_count OPTIONS(description="nh_link_ga4_event の行の数（イベントの数）")
    )
{%- elif name == 'nh_link_ga4_event_item' %}
  {{ ref('nh_link_ga4_event_item') }} AS nh_link_ga4_event_item
    KEY (hk_ga4_event_item_nl)
    LABEL nh_link_ga4_event_item PROPERTIES (
      hk_ga4_event_item_nl OPTIONS(description="イベントの items の1要素のハッシュキー"),
      hk_ga4_event_nl OPTIONS(description="イベントのハッシュキー（nh_link_ga4_event）"),
      hk_product_h OPTIONS(description="商品のハッシュキー（hub_product）。item_id が無効値の要素は unknown key（'0' が 32 個）で、hub_product にない"),
      item_index OPTIONS(description="items の中の位置（0 始まり）"),
      item_name OPTIONS(description="GA4 の items.item_name"),
      item_category OPTIONS(description="GA4 の items.item_category"),
      item_variant OPTIONS(description="GA4 の items.item_variant（サイズなどのバリエーション）"),
      price_usd OPTIONS(description="GA4 の items.price_in_usd"),
      quantity OPTIONS(description="GA4 の items.quantity"),
      item_revenue_usd OPTIONS(description="GA4 の items.item_revenue_in_usd"),
      ldts OPTIONS(description="イベントの event_at"),
      MEASURE(COUNT(hk_ga4_event_item_nl)) AS ga4_event_item_count OPTIONS(description="nh_link_ga4_event_item の行の数（items の要素の数）")
    )
{%- elif name == 'sat_order_history' %}
  {{ ref('c2_sat_order_history') }} AS sat_order_history
    KEY (hk_order_h, ldts)
    LABEL sat_order_history PROPERTIES (
      hk_order_h OPTIONS(description="注文のハッシュキー（hub_order）"),
      ldts OPTIONS(description="その行の内容が届いた時刻"),
      ledts OPTIONS(description="同じ注文の次の行の ldts。最新の行は NULL"),
      ordered_at OPTIONS(description="注文の時刻（UTC）"),
      order_date OPTIONS(description="OMS の order_date（America/Los_Angeles の日付）"),
      order_status OPTIONS(description="OMS の注文の状態（completed・cancelled）"),
      currency OPTIONS(description="通貨"),
      merchandise_amount OPTIONS(description="商品の金額"),
      shipping_fee OPTIONS(description="送料"),
      tax_amount OPTIONS(description="税"),
      total_amount OPTIONS(description="支払いの合計（商品 + 送料 + 税）")
    )
{%- elif name == 'sat_order_line_history' %}
  {{ ref('c2_sat_order_line_history') }} AS sat_order_line_history
    KEY (hk_order_product_l, ldts)
    LABEL sat_order_line_history PROPERTIES (
      hk_order_product_l OPTIONS(description="明細のハッシュキー（link_order_product）"),
      ldts OPTIONS(description="その行の内容が届いた時刻"),
      ledts OPTIONS(description="同じ明細の次の行の ldts。最新の行は NULL"),
      quantity OPTIONS(description="数量"),
      unit_price OPTIONS(description="単価（USD）"),
      line_amount OPTIONS(description="明細の金額（unit_price × quantity。USD）"),
      MEASURE(SUM(quantity)) AS quantity_sum OPTIONS(description="quantity の合計（行の粒度）"),
      MEASURE(SUM(line_amount)) AS line_amount_sum OPTIONS(description="line_amount の合計（行の粒度。USD）")
    )
{%- elif name == 'sat_product_history' %}
  {{ ref('c2_sat_product_history') }} AS sat_product_history
    KEY (hk_product_h, ldts)
    LABEL sat_product_history PROPERTIES (
      hk_product_h OPTIONS(description="商品のハッシュキー（hub_product）"),
      effective_from OPTIONS(description="PIM の版が効き始める時刻（valid_from）"),
      effective_to OPTIONS(description="PIM の版が効かなくなる時刻（valid_to）。最新の版は NULL"),
      ldts OPTIONS(description="その行の内容が届いた時刻（PIM の recorded_at）"),
      ledts OPTIONS(description="同じ商品・同じ effective_from の次の行の ldts。最新の行は NULL"),
      list_price OPTIONS(description="その版の定価（USD）"),
      category OPTIONS(description="その版のカテゴリ")
    )
{%- elif name == 'sat_product_state_history' %}
  {{ ref('c2_sat_product_state_history') }} AS sat_product_state_history
    KEY (hk_product_h, ldts)
    LABEL sat_product_state_history PROPERTIES (
      hk_product_h OPTIONS(description="商品のハッシュキー（hub_product）"),
      ldts OPTIONS(description="その行の内容が届いた時刻（PIM の updated_at）"),
      ledts OPTIONS(description="同じ商品の次の行の ldts。最新の行は NULL"),
      product_name OPTIONS(description="商品名"),
      category OPTIONS(description="PIM の商品のカテゴリ"),
      list_price OPTIONS(description="PIM の商品の定価（USD）"),
      updated_at OPTIONS(description="PIM で更新された時刻")
    )
{%- elif name == 'session_attributes' %}
  {{ ref('c2_session_attributes') }} AS session_attributes
    KEY (hk_session_h)
    LABEL session_attributes PROPERTIES (
      hk_session_h OPTIONS(description="セッションのハッシュキー（hub_session）"),
      ga_session_number OPTIONS(description="イベントの ga_session_number の最大"),
      session_date OPTIONS(description="最初のイベントの event_date（America/Los_Angeles の日付）"),
      session_start_at OPTIONS(description="最初のイベントの時刻"),
      session_end_at OPTIONS(description="最後のイベントの時刻"),
      event_count OPTIONS(description="イベントの数"),
      page_view_count OPTIONS(description="event_name = page_view のイベントの数"),
      view_item_count OPTIONS(description="event_name = view_item のイベントの数"),
      add_to_cart_count OPTIONS(description="event_name = add_to_cart のイベントの数"),
      purchase_event_count OPTIONS(description="event_name = purchase のイベントの数"),
      device_category OPTIONS(description="event_at の順で最初の NULL でない device_category"),
      country OPTIONS(description="event_at の順で最初の NULL でない country"),
      traffic_source OPTIONS(description="event_at の順で最初の NULL でない traffic_source"),
      traffic_medium OPTIONS(description="event_at の順で最初の NULL でない traffic_medium"),
      traffic_campaign OPTIONS(description="event_at の順で最初の NULL でない traffic_campaign"),
      landing_page OPTIONS(description="最初の page_view の page_location（? 以降を除く）")
    )
{%- elif name == 'hub_member' %}
  {{ ref('hub_member') }} AS hub_member
    KEY (hk_member_h)
    LABEL hub_member PROPERTIES (
      hk_member_h OPTIONS(description="会員のハッシュキー"),
      member_id OPTIONS(description="会員 ID（CRM の member_id）"),
      ldts OPTIONS(description="その会員 ID が最初に現れた行の時刻"),
      rsrc OPTIONS(description="その会員 ID が最初に現れたソースのテーブル"),
      MEASURE(COUNT(hk_member_h)) AS member_count OPTIONS(description="hub_member の行の数（会員 ID の数）")
    )
{%- elif name == 'link_member_device' %}
  {{ ref('link_member_device') }} AS link_member_device
    KEY (hk_member_device_l)
    LABEL link_member_device PROPERTIES (
      hk_member_device_l OPTIONS(description="会員 × 端末のハッシュキー"),
      hk_member_h OPTIONS(description="会員のハッシュキー（hub_member）"),
      hk_device_h OPTIONS(description="端末のハッシュキー（hub_device）"),
      ldts OPTIONS(description="その組の linked_at（紐づけが判明した時刻）"),
      MEASURE(COUNT(hk_member_device_l)) AS member_device_count OPTIONS(description="link_member_device の行の数（会員 × 端末の組の数）")
    )
{%- elif name == 'sal_member' %}
  {{ ref('sal_member') }} AS sal_member
    KEY (hk_member_sal)
    LABEL sal_member PROPERTIES (
      hk_member_sal OPTIONS(description="会員 ID と代表の会員 ID の組のハッシュキー"),
      hk_member_h OPTIONS(description="会員のハッシュキー（hub_member。エッジ sal_member_to_hub_member）"),
      hk_master_member_h OPTIONS(description="代表の会員のハッシュキー（hub_member。エッジ sal_member_to_master_hub_member）。同じ email_hash の会員 ID のうち registered_at が最も早いもの。代表は自分自身を指す"),
      ldts OPTIONS(description="本人と代表の sat_member の ldts の遅いほう")
    )
{%- elif name == 'sat_member_history' %}
  {{ ref('c2_sat_member_history') }} AS sat_member_history
    KEY (hk_member_h, ldts)
    LABEL sat_member_history PROPERTIES (
      hk_member_h OPTIONS(description="会員のハッシュキー（hub_member）"),
      ldts OPTIONS(description="その行の内容が届いた時刻（CRM の registered_at）"),
      ledts OPTIONS(description="同じ会員 ID の次の行の ldts。最新の行は NULL"),
      email_hash OPTIONS(description="メールアドレスのハッシュ（CRM の email_hash）"),
      member_rank OPTIONS(description="会員ランク（bronze・silver・gold・platinum）"),
      registered_at OPTIONS(description="会員登録の時刻（UTC）")
    )
{%- elif name == 'sat_member_device_history' %}
  {{ ref('c2_sat_member_device_history') }} AS sat_member_device_history
    KEY (hk_member_device_l, ldts)
    LABEL sat_member_device_history PROPERTIES (
      hk_member_device_l OPTIONS(description="会員 × 端末のハッシュキー（link_member_device）"),
      ldts OPTIONS(description="その行の内容が届いた時刻（CRM の linked_at）"),
      ledts OPTIONS(description="同じ組の次の行の ldts。最新の行は NULL"),
      linked_at OPTIONS(description="紐づけが判明した時刻（UTC。CRM の linked_at）")
    )
{%- else %}
{{ exceptions.raise_compiler_error('c2_graph_node: unknown node ' ~ name) }}
{%- endif %}
{%- endmacro %}


{% macro c2_graph_edge(name) -%}
{%- if name == 'link_order_product_to_hub_order' %}
  {{ ref('link_order_product') }} AS link_order_product_to_hub_order
    KEY (hk_order_product_l)
    SOURCE KEY (hk_order_product_l) REFERENCES link_order_product (hk_order_product_l)
    DESTINATION KEY (hk_order_h) REFERENCES hub_order (hk_order_h)
    LABEL link_order_product_to_hub_order NO PROPERTIES
{%- elif name == 'link_order_product_to_hub_product' %}
  {{ ref('link_order_product') }} AS link_order_product_to_hub_product
    KEY (hk_order_product_l)
    SOURCE KEY (hk_order_product_l) REFERENCES link_order_product (hk_order_product_l)
    DESTINATION KEY (hk_product_h) REFERENCES hub_product (hk_product_h)
    LABEL link_order_product_to_hub_product NO PROPERTIES
{%- elif name == 'link_order_device_to_hub_order' %}
  {{ ref('link_order_device') }} AS link_order_device_to_hub_order
    KEY (hk_order_device_l)
    SOURCE KEY (hk_order_device_l) REFERENCES link_order_device (hk_order_device_l)
    DESTINATION KEY (hk_order_h) REFERENCES hub_order (hk_order_h)
    LABEL link_order_device_to_hub_order NO PROPERTIES
{%- elif name == 'link_order_device_to_hub_device' %}
  {{ ref('link_order_device') }} AS link_order_device_to_hub_device
    KEY (hk_order_device_l)
    SOURCE KEY (hk_order_device_l) REFERENCES link_order_device (hk_order_device_l)
    DESTINATION KEY (hk_device_h) REFERENCES hub_device (hk_device_h)
    LABEL link_order_device_to_hub_device NO PROPERTIES
{%- elif name == 'link_device_session_to_hub_device' %}
  {{ ref('link_device_session') }} AS link_device_session_to_hub_device
    KEY (hk_device_session_l)
    SOURCE KEY (hk_device_session_l) REFERENCES link_device_session (hk_device_session_l)
    DESTINATION KEY (hk_device_h) REFERENCES hub_device (hk_device_h)
    LABEL link_device_session_to_hub_device NO PROPERTIES
{%- elif name == 'link_device_session_to_hub_session' %}
  {{ ref('link_device_session') }} AS link_device_session_to_hub_session
    KEY (hk_device_session_l)
    SOURCE KEY (hk_device_session_l) REFERENCES link_device_session (hk_device_session_l)
    DESTINATION KEY (hk_session_h) REFERENCES hub_session (hk_session_h)
    LABEL link_device_session_to_hub_session NO PROPERTIES
{%- elif name == 'link_order_session_to_hub_order' %}
  {{ ref('link_order_session') }} AS link_order_session_to_hub_order
    KEY (hk_order_session_l)
    SOURCE KEY (hk_order_session_l) REFERENCES link_order_session (hk_order_session_l)
    DESTINATION KEY (hk_order_h) REFERENCES hub_order (hk_order_h)
    LABEL link_order_session_to_hub_order NO PROPERTIES
{%- elif name == 'link_order_session_to_hub_session' %}
  {{ ref('link_order_session') }} AS link_order_session_to_hub_session
    KEY (hk_order_session_l)
    SOURCE KEY (hk_order_session_l) REFERENCES link_order_session (hk_order_session_l)
    DESTINATION KEY (hk_session_h) REFERENCES hub_session (hk_session_h)
    LABEL link_order_session_to_hub_session NO PROPERTIES
{%- elif name == 'nh_link_return_to_link_order_product' %}
  {{ ref('nh_link_return') }} AS nh_link_return_to_link_order_product
    KEY (hk_return_nl)
    SOURCE KEY (hk_return_nl) REFERENCES nh_link_return (hk_return_nl)
    DESTINATION KEY (hk_order_product_l) REFERENCES link_order_product (hk_order_product_l)
    LABEL nh_link_return_to_link_order_product NO PROPERTIES
{%- elif name == 'nh_link_ga4_event_to_hub_device' %}
  {{ ref('nh_link_ga4_event') }} AS nh_link_ga4_event_to_hub_device
    KEY (hk_ga4_event_nl)
    SOURCE KEY (hk_ga4_event_nl) REFERENCES nh_link_ga4_event (hk_ga4_event_nl)
    DESTINATION KEY (hk_device_h) REFERENCES hub_device (hk_device_h)
    LABEL nh_link_ga4_event_to_hub_device NO PROPERTIES
{%- elif name == 'nh_link_ga4_event_to_hub_session' %}
  {{ ref('nh_link_ga4_event') }} AS nh_link_ga4_event_to_hub_session
    KEY (hk_ga4_event_nl)
    SOURCE KEY (hk_ga4_event_nl) REFERENCES nh_link_ga4_event (hk_ga4_event_nl)
    DESTINATION KEY (hk_session_h) REFERENCES hub_session (hk_session_h)
    LABEL nh_link_ga4_event_to_hub_session NO PROPERTIES
{%- elif name == 'nh_link_ga4_event_item_to_nh_link_ga4_event' %}
  {{ ref('nh_link_ga4_event_item') }} AS nh_link_ga4_event_item_to_nh_link_ga4_event
    KEY (hk_ga4_event_item_nl)
    SOURCE KEY (hk_ga4_event_item_nl) REFERENCES nh_link_ga4_event_item (hk_ga4_event_item_nl)
    DESTINATION KEY (hk_ga4_event_nl) REFERENCES nh_link_ga4_event (hk_ga4_event_nl)
    LABEL nh_link_ga4_event_item_to_nh_link_ga4_event NO PROPERTIES
{%- elif name == 'nh_link_ga4_event_item_to_hub_product' %}
  {{ ref('nh_link_ga4_event_item') }} AS nh_link_ga4_event_item_to_hub_product
    KEY (hk_ga4_event_item_nl)
    SOURCE KEY (hk_ga4_event_item_nl) REFERENCES nh_link_ga4_event_item (hk_ga4_event_item_nl)
    DESTINATION KEY (hk_product_h) REFERENCES hub_product (hk_product_h)
    LABEL nh_link_ga4_event_item_to_hub_product NO PROPERTIES
{%- elif name == 'sat_order_history_to_hub_order' %}
  {{ ref('c2_sat_order_history') }} AS sat_order_history_to_hub_order
    KEY (hk_order_h, ldts)
    SOURCE KEY (hk_order_h, ldts) REFERENCES sat_order_history (hk_order_h, ldts)
    DESTINATION KEY (hk_order_h) REFERENCES hub_order (hk_order_h)
    LABEL sat_order_history_to_hub_order NO PROPERTIES
{%- elif name == 'sat_order_line_history_to_link_order_product' %}
  {{ ref('c2_sat_order_line_history') }} AS sat_order_line_history_to_link_order_product
    KEY (hk_order_product_l, ldts)
    SOURCE KEY (hk_order_product_l, ldts) REFERENCES sat_order_line_history (hk_order_product_l, ldts)
    DESTINATION KEY (hk_order_product_l) REFERENCES link_order_product (hk_order_product_l)
    LABEL sat_order_line_history_to_link_order_product NO PROPERTIES
{%- elif name == 'sat_product_history_to_hub_product' %}
  {{ ref('c2_sat_product_history') }} AS sat_product_history_to_hub_product
    KEY (hk_product_h, ldts)
    SOURCE KEY (hk_product_h, ldts) REFERENCES sat_product_history (hk_product_h, ldts)
    DESTINATION KEY (hk_product_h) REFERENCES hub_product (hk_product_h)
    LABEL sat_product_history_to_hub_product NO PROPERTIES
{%- elif name == 'sat_product_state_history_to_hub_product' %}
  {{ ref('c2_sat_product_state_history') }} AS sat_product_state_history_to_hub_product
    KEY (hk_product_h, ldts)
    SOURCE KEY (hk_product_h, ldts) REFERENCES sat_product_state_history (hk_product_h, ldts)
    DESTINATION KEY (hk_product_h) REFERENCES hub_product (hk_product_h)
    LABEL sat_product_state_history_to_hub_product NO PROPERTIES
{%- elif name == 'session_attributes_to_hub_session' %}
  {{ ref('c2_session_attributes') }} AS session_attributes_to_hub_session
    KEY (hk_session_h)
    SOURCE KEY (hk_session_h) REFERENCES session_attributes (hk_session_h)
    DESTINATION KEY (hk_session_h) REFERENCES hub_session (hk_session_h)
    LABEL session_attributes_to_hub_session NO PROPERTIES
{%- elif name == 'link_member_device_to_hub_member' %}
  {{ ref('link_member_device') }} AS link_member_device_to_hub_member
    KEY (hk_member_device_l)
    SOURCE KEY (hk_member_device_l) REFERENCES link_member_device (hk_member_device_l)
    DESTINATION KEY (hk_member_h) REFERENCES hub_member (hk_member_h)
    LABEL link_member_device_to_hub_member NO PROPERTIES
{%- elif name == 'link_member_device_to_hub_device' %}
  {{ ref('link_member_device') }} AS link_member_device_to_hub_device
    KEY (hk_member_device_l)
    SOURCE KEY (hk_member_device_l) REFERENCES link_member_device (hk_member_device_l)
    DESTINATION KEY (hk_device_h) REFERENCES hub_device (hk_device_h)
    LABEL link_member_device_to_hub_device NO PROPERTIES
{%- elif name == 'sal_member_to_hub_member' %}
  {{ ref('sal_member') }} AS sal_member_to_hub_member
    KEY (hk_member_sal)
    SOURCE KEY (hk_member_sal) REFERENCES sal_member (hk_member_sal)
    DESTINATION KEY (hk_member_h) REFERENCES hub_member (hk_member_h)
    LABEL sal_member_to_hub_member NO PROPERTIES
{%- elif name == 'sal_member_to_master_hub_member' %}
  {{ ref('sal_member') }} AS sal_member_to_master_hub_member
    KEY (hk_member_sal)
    SOURCE KEY (hk_member_sal) REFERENCES sal_member (hk_member_sal)
    DESTINATION KEY (hk_master_member_h) REFERENCES hub_member (hk_member_h)
    LABEL sal_member_to_master_hub_member NO PROPERTIES
{%- elif name == 'sat_member_history_to_hub_member' %}
  {{ ref('c2_sat_member_history') }} AS sat_member_history_to_hub_member
    KEY (hk_member_h, ldts)
    SOURCE KEY (hk_member_h, ldts) REFERENCES sat_member_history (hk_member_h, ldts)
    DESTINATION KEY (hk_member_h) REFERENCES hub_member (hk_member_h)
    LABEL sat_member_history_to_hub_member NO PROPERTIES
{%- elif name == 'sat_member_device_history_to_link_member_device' %}
  {{ ref('c2_sat_member_device_history') }} AS sat_member_device_history_to_link_member_device
    KEY (hk_member_device_l, ldts)
    SOURCE KEY (hk_member_device_l, ldts) REFERENCES sat_member_device_history (hk_member_device_l, ldts)
    DESTINATION KEY (hk_member_device_l) REFERENCES link_member_device (hk_member_device_l)
    LABEL sat_member_device_history_to_link_member_device NO PROPERTIES
{%- else %}
{{ exceptions.raise_compiler_error('c2_graph_edge: unknown edge ' ~ name) }}
{%- endif %}
{%- endmacro %}
