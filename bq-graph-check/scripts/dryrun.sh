#!/bin/sh
# cases/*.sql を BigQuery の dry run に流し、cases/expected/<name>.json（golden）を作る。
# 前提: BQ_PROJECT を指定し、gcloud で認証済み、dataset dbt_graph_verify に stg_* / shop_graph と
#       scripts/setup_bq.sql の graph（ge_* / lb_*）が存在すること。
# golden は project に依存しないよう、エラー文中の project ID を <project> に置き換える。
set -eu
cd "$(dirname "$0")/.."
PROJECT="${BQ_PROJECT:?BQ_PROJECT を設定してください（dataset dbt_graph_verify がある GCP project）}"
# bq はエラー文を端末幅で折り返す（ハイフンでも折れて "my- project" のようになる）ので、折り返しを止める
export COLUMNS=10000
for f in cases/*.sql; do
  name=$(basename "$f" .sql)
  out=$(bq --project_id="$PROJECT" query --dry_run --nouse_legacy_sql --format=json "$(cat "$f")" 2>/dev/null) && rc=0 || rc=$?
  printf '%s' "$out" | python3 -c '
import sys, json
name, rc, project, raw = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.stdin.read()
res = {"case": name, "ok": rc == 0, "error": None, "schema": None}
if rc == 0:
    fields = json.loads(raw).get("statistics", {}).get("query", {}).get("schema", {}).get("fields")
    if fields:
        res["schema"] = [{"name": c["name"], "type": c["type"]} for c in fields]
else:
    res["error"] = raw.strip().replace("Error in query string: ", "").replace("\n", " ").replace(project, "<project>")
print(json.dumps(res, ensure_ascii=False, indent=2))
' "$name" "$rc" "$PROJECT" > "cases/expected/$name.json"
  echo "$name: $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("OK" if d["ok"] else "NG  " + d["error"])' "cases/expected/$name.json")"
done
