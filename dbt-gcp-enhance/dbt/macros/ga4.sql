{#
  GA4 サンプル（難読化済み）の無効値を NULL にする。
  無効値 = NULL・空文字・'<Other>'・'(not set)'（scripts/data/11_ga4_base.sql と同じ条件）
#}
{% macro ga4_clean(expr) -%}
    if({{ expr }} in ('', '<Other>', '(not set)'), null, {{ expr }})
{%- endmacro %}

{#
  event_params から1つのキーの値を取り出す。
  value_type: string_value / int_value / float_value / double_value
#}
{% macro ga4_event_param(key, value_type='string_value') -%}
    (select ep.value.{{ value_type }} from unnest(event_params) as ep where ep.key = '{{ key }}' limit 1)
{%- endmacro %}
