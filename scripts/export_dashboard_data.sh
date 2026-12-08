#!/usr/bin/env bash
# Выгружает вьюхи reporting.* в dashboard/data/*.json для статичного дашборда.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=dashboard/data
# Все файлы пишутся во временную папку и подменяются только вместе, когда
# все запросы прошли: дашборд не останется со смесью старых и новых данных.
TMP=$(mktemp -d "${TMPDIR:-/tmp}/risk-export.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

export_view () {   # $1 = имя файла, $2 = SELECT
  docker exec -i risk-pg psql -U postgres -d risk -v ON_ERROR_STOP=1 -At \
    -c "SELECT coalesce(json_agg(t), '[]'::json) FROM ($2) t" > "$TMP/$1.json"
}

export_view metrics_change  "SELECT * FROM reporting.v_metrics_change ORDER BY ord"
export_view metrics         "SELECT * FROM reporting.v_portfolio_metrics ORDER BY report_date"
export_view by_dimension    "SELECT * FROM reporting.v_metrics_by_dimension ORDER BY dimension, report_date, dimension_value"
export_view top_groups      "SELECT g.*, r.par30_kzt, r.npl_kzt, CASE WHEN r.npl_kzt > 0 THEN 'есть NPL' WHEN r.par30_kzt > 0 THEN 'просрочка > 30' ELSE 'без просрочки > 30' END AS risk_status FROM reporting.v_group_exposure g JOIN (SELECT report_date, group_id, sum(par30_kzt) par30_kzt, sum(npl_kzt) npl_kzt FROM reporting.v_loan_snapshot GROUP BY 1,2) r USING (report_date, group_id) WHERE g.rank <= 10 ORDER BY g.report_date, g.rank"
export_view dpd_buckets     "SELECT report_date, dpd_bucket, is_restructured, sum(principal_kzt) AS portfolio_kzt, count(*) AS loans FROM reporting.v_loan_snapshot GROUP BY 1,2,3 ORDER BY 1,2,3"
export_view dpd_migration   "SELECT * FROM reporting.v_dpd_migration ORDER BY from_bucket, to_bucket"

mkdir -p "$OUT"
for f in "$TMP"/*.json; do
  mv "$f" "$OUT/"
  echo "  $OUT/$(basename "$f")"
done
