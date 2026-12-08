#!/usr/bin/env bash
# Тесты бизнес-правил на искусственных данных (sql/tests.sql).
# Всё выполняется в транзакции с ROLLBACK — реальные данные не меняются.
# Нужны созданные вьюхи reporting.* (сначала ./scripts/run.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
docker exec -i risk-pg psql -U postgres -d risk -v ON_ERROR_STOP=1 -q < sql/tests.sql
