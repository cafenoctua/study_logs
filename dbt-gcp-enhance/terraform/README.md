# terraform

Terraform で作る検証用の Google Cloud リソース。実装は notes#112（I2）・#113（I3）・#114（I4）。

- Google Cloud のリソースはすべてここで作り、`terraform destroy` で消す。コンソールや `gcloud` での手作業はしない
- state はローカル（`terraform.tfstate`）。git には入れない
- SA の鍵は作らない。ローカルからは ADC + impersonation で使う

## 作るもの

| ファイル | リソース |
|---|---|
| `main.tf` | 検証専用のプロジェクト（`deletion_policy = "DELETE"`）、API の有効化 |
| `bigquery.tf` | データセット8つ（ロケーション `US`、`delete_contents_on_destroy = true`） |
| `iam.tf` | `sa-dbt`・`sa-eval`、IAM、自分のアカウントへの `serviceAccountTokenCreator` |
| `budget.tf` | 予算アラート（50% / 90% / 100%） |
| `reservation.tf` | Enterprise の autoscale 予約と割り当て（`enable_enterprise_reservation` が `true` のときだけ） |
| `catalog.tf` | Knowledge Catalog の entry group、取り込み用のステージングバケット、dbt メタデータの取り込み（`enable_dbt_catalog_import` が `true` のときだけ） |

## 権限の設計

プロジェクト単位で渡すのは、ジョブの実行権限など最小限だけ。
`roles/bigquery.user`・`dataEditor`・`admin` をプロジェクト単位で渡すとデータセットを作れてしまうので、どの SA にも渡さない。

| | プロジェクト単位 | 書ける（dataEditor） | 読める（dataViewer） |
|---|---|---|---|
| `sa-dbt` | `bigquery.jobUser` | `c1_star`・`raw_vault`・`c2_graph`・`c3_mart`・`c4_mart` | `src` |
| `sa-eval` | `bigquery.jobUser`、`geminidataanalytics.dataAgentStatelessUser` | `eval` | `truth` とモデルの5つ |
| 自分 | Owner（プロジェクトを作った人に自動で付く） | すべて | すべて |

- `src`（ダミーソース）と `truth`（正解）は、データ生成スクリプト（`scripts/data/`）を自分のアカウントで実行して作る。同じ SQL で両方を書くため
- dbt は正解（`truth`）を読めない。採点はモデルと正解を読み、`eval` にだけ書く
- GA4 の公開データセット（`bigquery-public-data`）は誰でも読めるので、追加の権限は要らない
- `sa-eval` には `roles/cloudaicompanion.user` を付けていない（stateful chat 用。今回は stateless chat だけを使う）
- データセットごとの割り当ては `bigquery.tf` の `local.datasets`（`sa_editors` / `sa_viewers`）で変えられる

## 前提

- Terraform 1.9 以上、`gcloud`、`bq`
- 自分のアカウントに次の権限があること
  - プロジェクトを作れる（組織の下なら `resourcemanager.projects.create`）
  - 請求先アカウントに対する `roles/billing.user`（プロジェクトの紐づけ）と `roles/billing.costsManager` 以上（予算アラート）
- ADC でログインしておく

  ```sh
  gcloud auth application-default login
  ```

## 作る

```sh
cd dbt-gcp-enhance/terraform
cp terraform.tfvars.example terraform.tfvars   # project_id・billing_account・operator_email・budget_amount を埋める
terraform init
terraform plan
terraform apply
```

- `project_id` は全世界で一意。消したプロジェクトの ID は30日間再利用できない
- 予算アラートは、Billing Budgets API を呼ぶときのクォータプロジェクトに検証用プロジェクトを使う（`versions.tf` の `google.billing`）

## SA を impersonation で使う

```sh
PROJECT_ID=$(terraform output -raw project_id)
SA_DBT=$(terraform output -raw sa_dbt_email)

# impersonation できるか確かめる
gcloud auth print-access-token --impersonate-service-account="$SA_DBT" > /dev/null && echo ok

# bq も含めて、しばらく SA として動かす
gcloud config set auth/impersonate_service_account "$SA_DBT"
bq query --project_id="$PROJECT_ID" --use_legacy_sql=false 'SELECT 1'
gcloud config unset auth/impersonate_service_account   # 終わったら必ず戻す
```

- `serviceAccountTokenCreator` は付けてから反映まで数分かかることがある

dbt からは `profiles.yml` で指定する。

```yaml
dbt_gcp_enhance:
  target: dev
  outputs:
    dev:
      type: bigquery
      method: oauth
      project: <PROJECT_ID>
      dataset: c1_star
      location: US
      impersonate_service_account: sa-dbt@<PROJECT_ID>.iam.gserviceaccount.com
```

## 権限の境界を確かめる

`sa-dbt` は、Terraform で定義していないデータセットを作れないはず。

```sh
gcloud config set auth/impersonate_service_account "$SA_DBT"

# 成功する: ジョブの実行と、書けるデータセットへの書き込み
bq query --project_id="$PROJECT_ID" --use_legacy_sql=false 'SELECT 1'
bq query --project_id="$PROJECT_ID" --use_legacy_sql=false \
  'CREATE OR REPLACE TABLE c1_star._boundary_check AS SELECT 1 AS x'
bq rm -f -t "$PROJECT_ID:c1_star._boundary_check"

# 失敗する: データセットの作成（Access Denied: bigquery.datasets.create）
bq mk --dataset --location=US "$PROJECT_ID:not_in_terraform"

# 失敗する: 正解（truth）の参照（権限がない）
bq ls "$PROJECT_ID:truth"

gcloud config unset auth/impersonate_service_account
```

- `bq mk` が成功してしまったら、権限の設計がおかしい。`bq rm -d "$PROJECT_ID:not_in_terraform"` で消してから IAM を見直す

## Enterprise 予約（GQL を使う期間だけ）

GQL を使うには Enterprise 以上の予約が要る（オンデマンドではエラーになる）。Measures（`GRAPH_EXPAND`）はオンデマンドでも使える。
課金が一番大きいので、計測する期間だけ ON にする。

- 予約: `edition = "ENTERPRISE"`、`slot_capacity = 0`（ベースラインなし）、autoscale の上限は `reservation_max_slots`（既定 50）
- 割り当て: プロジェクト全体の `QUERY` ジョブ。ON の間は、このプロジェクトのクエリはすべて予約で動く（オンデマンドの課金にはならない）

ON にする:

1. `terraform.tfvars` で `enable_enterprise_reservation = true` にする
2. `terraform plan` で、予約と割り当ての2つだけが増えることを確認する
3. `terraform apply`
4. 確認: `bq ls --reservation --project_id=<PROJECT_ID> --location=US` に `enterprise-gql` が出ること。GQL のクエリが通ること

## Knowledge Catalog に dbt を取り込む

dbt の成果物を Knowledge Catalog（Dataplex）に取り込む。取り込み先の entry group とステージング用バケットは常に作り、取り込みそのものは `enable_dbt_catalog_import` で切り替える。

- 取り込みは `gcloud dataplex dbt metadata-jobs create` を `terraform_data` の `local-exec` で包んでいる（Terraform のリソースがないため）。gcloud 586.0.0 以降が必要
- `manifest.json`・`catalog.json` が変わると、次の apply で取り込み直す
- destroy 時は、取り込んだエントリを `gcloud dataplex entries delete` で消してから entry group を消す

```bash
# 1. dbt の成果物を作る（Fusion。; でつなぐのは、テストが落ちても catalog を書くため）
cd ../dbt
dbt source freshness; dbt build; dbt parse --write-catalog

# 2. 取り込む
cd ../terraform
terraform apply -var enable_dbt_catalog_import=true
```

確認: コンソールの Knowledge Catalog で、entry group `dbt-metadata-ingestion` に dbt のモデル・semantic model・指標が出ていること。

## クリーンアップ

### A. GQL の計測が終わったら、すぐに予約を止める（課金が一番大きいところ）

1. `terraform.tfvars` で `enable_enterprise_reservation = false` にする
2. `terraform plan` を実行し、予約と割り当ての2つだけが消えることを確認する
   - `google_bigquery_reservation.enterprise[0]` と `google_bigquery_reservation_assignment.enterprise[0]` の destroy だけで、ほかに変更がないこと
3. `terraform apply`
4. 確認
   - `bq ls --reservation --project_id=<PROJECT_ID> --location=US` で、予約が残っていないこと
   - `bq ls --reservation_assignment --project_id=<PROJECT_ID> --location=US` で、割り当てが残っていないこと
- 記事を書きながら GQL を再実行したくなったら、`true` に戻して apply し、終わったらまた止める

### B. 検証がすべて終わったら、全部消す

1. 消す前に残すもの
   - 結果の数値（`eval` データセット）を CSV にエクスポートし、ローカルか検証リポジトリに置く
   - 記事用のスクリーンショット（Knowledge Catalog の見え方など）
   - かかった費用（請求レポートのスクリーンショット）
2. `terraform plan -destroy` を実行し、消える対象を目で確認する
3. `terraform destroy`
   - Knowledge Catalog の取り込みエントリ（I4 で追加する `terraform_data` の destroy 時の処理）
   - 予約（手順 A で止めていなければここで消える）
   - データセット（中身のテーブル・view・Graph ごと）
   - IAM とサービスアカウント
   - 予算アラート
   - プロジェクト（30日間の削除待ちに入る。その間、課金はされない）
4. 確認
   - `gcloud projects describe <PROJECT_ID>` の `lifecycleState` が `DELETE_REQUESTED` になっていること
   - `terraform state list` が空であること
   - 翌日、請求レポートでこのプロジェクトの費用が増えていないこと
5. ローカルの後片付け
   - `terraform.tfstate*` と `.terraform/`
   - dbt の `target/` と `logs/`
   - `gcloud auth application-default revoke`（この検証のために login した場合）

### 手順どおりに消えなかったとき

- `terraform destroy` が途中で失敗したら、エラーになったリソースだけを手で直し、もう一度 `terraform destroy` する
  - 例: dbt が作ったものではないオブジェクトがデータセットに残っている
- それでも消えないときの最終手段は `gcloud projects delete <PROJECT_ID>`。検証専用プロジェクトにしておいたのは、この逃げ道を残すため
