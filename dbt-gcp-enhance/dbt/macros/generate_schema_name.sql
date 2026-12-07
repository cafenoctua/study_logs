{#
  schema（BigQuery のデータセット）を、指定した名前のまま使う。
  dbt 既定の「<target.schema>_<custom>」の連結はしない。

  さらに、var('allowed_datasets') にないデータセットを指定したら parse の時点でエラーにする。
  dbt はデータセットを作らない（Terraform で作ったものだけを使う）ことを、権限に加えてここでも担保する。
#}
{% macro generate_schema_name(custom_schema_name, node) -%}
    {%- if custom_schema_name is none -%}
        {%- set dataset = target.schema -%}
    {%- else -%}
        {%- set dataset = custom_schema_name | trim -%}
    {%- endif -%}

    {%- set allowed = var('allowed_datasets') -%}
    {%- if dataset not in allowed -%}
        {%- set node_id = node.unique_id if node is not none else 'unknown' -%}
        {{ exceptions.raise_compiler_error(
            "dataset '" ~ dataset ~ "' (" ~ node_id ~ ") は dbt の書き込み先として許可されていない。"
            ~ " Terraform で作り sa-dbt に dataEditor を渡したデータセットだけを使う: "
            ~ allowed | join(', ')
        ) }}
    {%- endif -%}

    {{ dataset }}
{%- endmacro %}
