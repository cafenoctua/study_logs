# dbt-gcp-enhance

dbt project を Google Cloud 製品（BigQuery Graph / Measures・Knowledge Catalog・Gemini）でエンハンスする検証。
GA4 公開データ + 罠入りダミー3ソース（OMS / PIM / CRM）で、5つの構成を同じ8問で比べる。

- 設計: [cafenoctua/notes の設計ノート](https://github.com/cafenoctua/notes/blob/main/00_inbox/blog-validation-design-dbt-x-google-cloud.md)
- タスク: [Epic cafenoctua/notes#106](https://github.com/cafenoctua/notes/issues/106)
- 記事: dbt Advent Calendar 2026（Qiita）

## 構成

| ディレクトリ | 中身 | 関連 issue |
|---|---|---|
| `terraform/` | 検証用の Google Cloud リソース（プロジェクト・データセット・SA・IAM・予約・予算アラート） | インフラ（notes#107） |
| `scripts/data/` | GA4 のプロファイリング、ダミーデータと正解テーブルを作る SQL | データ（notes#108） |
| `scripts/gen_graph/` | MetricFlow の `semantic_manifest.json` から Property Graph（Measures 付き）の dbt モデルを生成する | モデリング（notes#124） |
| `dbt/` | dbt Fusion のプロジェクト（C0〜C4 の5構成、`property_graph` materialization、Graph の生成） | モデリング（notes#109） |
| `eval/` | 採点、Gemini（Conversational Analytics API）の試行、集計 | データ活用（notes#110） |

## 比べる構成

| 構成 | 中身 |
|---|---|
| C0 | ベーシックなスター + 素の SQL（対照群） |
| C1 | スター + Measures |
| C2 | Raw Vault の上に直接 Graph |
| C3 | Raw Vault（全部）→ Information Mart + Measures + Graph |
| C4 | 選択的 Vault（会員だけ）→ Mart + Measures + Graph |

## 方針

- Google Cloud のリソースはすべて `terraform/` で作り、`terraform destroy` で消す。コンソールや `gcloud` での手作業はしない
- dbt はデータセットを作らない（dbt の SA にはデータセット単位の権限だけを渡す）
- サービスアカウントの鍵は作らない。ローカルからは ADC + impersonation で実行する
- Terraform の state はローカルに置き、git には入れない

## 作る・消す

手順は各ディレクトリの README に書く（`terraform/` の作成と、クリーンアップ手順 A・B）。
