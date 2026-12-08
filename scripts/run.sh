#!/usr/bin/env bash
# Полный прогон: Postgres → raw → reporting → DQ → выгрузка данных для дашборда.
# Идемпотентен: можно запускать сколько угодно раз.
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose up -d --wait postgres

PSQL=(docker exec -i risk-pg psql -U postgres -d risk -v ON_ERROR_STOP=1 -q)
# SQL передаётся через stdin с хоста, а не читается из примонтированной /sql:
# Docker Desktop на macOS отдаёт только что изменённый файл в контейнер с
# задержкой, и psql мог прочитать его обрезанным или старым.

echo "== raw"
"${PSQL[@]}" < sql/01_raw.sql
echo "== reporting"
"${PSQL[@]}" < sql/02_reporting.sql

echo "== tests (искусственные данные, ROLLBACK)"
"${PSQL[@]}" < sql/tests.sql > /dev/null \
  || { echo "Тесты не прошли — таблица результатов: ./scripts/test.sh" >&2; exit 1; }
echo "  все тесты прошли"

echo "== DQ"
"${PSQL[@]}" -c "SELECT * FROM reporting.v_dq_checks"
errors=$("${PSQL[@]}" -At -c "SELECT coalesce(sum(value),0) FROM reporting.v_dq_checks WHERE severity='error'")
if [ "$errors" != "0" ]; then echo "DQ errors: $errors" >&2; exit 1; fi

echo "== identities"
"${PSQL[@]}" < sql/03_checks.sql
failed=$("${PSQL[@]}" -At -c "SELECT count(*) FROM ($(grep -v '^--' sql/03_checks.sql | sed 's/;[[:space:]]*$//')) t WHERE NOT ok")
if [ "$failed" != "0" ]; then echo "Identity checks failed: $failed" >&2; exit 1; fi

echo "== metrics"
"${PSQL[@]}" -c "SELECT label, value_base, value_curr, change_abs, change_pp FROM reporting.v_metrics_change ORDER BY ord"

./scripts/export_dashboard_data.sh
