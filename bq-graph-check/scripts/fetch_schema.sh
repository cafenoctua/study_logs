#!/bin/sh
# dataset 内の全テーブル（TABLE / VIEW / MATERIALIZED_VIEW / EXTERNAL / SNAPSHOT）のスキーマを
# `bq show --schema --format=json` で取得し、<out_dir>/<dataset>/<table>.json に保存する。
# 使い方: BQ_PROJECT=<project> sh scripts/fetch_schema.sh <dataset> [out_dir（既定: schema_cache）]
# 読み取りのみ（bq ls / bq show）。保存するのは列定義だけで、project 名は含まれない。
set -eu
PROJECT="${BQ_PROJECT:?BQ_PROJECT を設定してください（dataset がある GCP project）}"
DATASET="${1:?使い方: BQ_PROJECT=<project> sh scripts/fetch_schema.sh <dataset> [out_dir]}"
OUT="${2:-schema_cache}"
mkdir -p "$OUT/$DATASET"
tables=$(bq ls --format=json --max_results=100000 "$PROJECT:$DATASET" 2>/dev/null | python3 -c '
import sys, json
for t in json.load(sys.stdin):
    if t.get("type") in ("TABLE", "VIEW", "MATERIALIZED_VIEW", "EXTERNAL", "SNAPSHOT"):
        print(t["tableReference"]["tableId"])
')
count=0
for table in $tables; do
  bq show --schema --format=json "$PROJECT:$DATASET.$table" 2>/dev/null > "$OUT/$DATASET/$table.json.tmp"
  mv "$OUT/$DATASET/$table.json.tmp" "$OUT/$DATASET/$table.json"
  count=$((count + 1))
done
echo "$count tables -> $OUT/$DATASET/"
