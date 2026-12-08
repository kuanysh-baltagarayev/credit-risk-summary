#!/usr/bin/env bash
# Полный прогон: Postgres → raw → reporting → DQ → выгрузка данных для дашборда.
# Идемпотентен: можно запускать сколько угодно раз.
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose up -d --wait postgres

PSQL=(docker exec -i risk-pg psql -U postgres -d risk -v ON_ERROR_STOP=1 -q)

echo "== raw"
"${PSQL[@]}" -f /sql/01_raw.sql
echo "== reporting"
"${PSQL[@]}" -f /sql/02_reporting.sql

echo "== DQ"
"${PSQL[@]}" -c "SELECT * FROM reporting.v_dq_checks"
errors=$("${PSQL[@]}" -At -c "SELECT coalesce(sum(value),0) FROM reporting.v_dq_checks WHERE severity='error'")
if [ "$errors" != "0" ]; then echo "DQ errors: $errors" >&2; exit 1; fi

echo "== identities"
"${PSQL[@]}" -f /sql/03_checks.sql

echo "== metrics"
"${PSQL[@]}" -c "SELECT label, value_base, value_curr, change_abs, change_pp FROM reporting.v_metrics_change ORDER BY ord"

./scripts/export_dashboard_data.sh
