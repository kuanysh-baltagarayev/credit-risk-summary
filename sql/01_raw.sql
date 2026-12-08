-- =====================================================================
-- 01_raw.sql — загрузка CSV в схему raw «как есть».
-- Идемпотентно: таблицы создаются один раз, при каждом запуске очищаются
-- и загружаются заново. Все поля — text: raw хранит исходник без
-- интерпретации, типизация и чистка — в reporting.
-- Запуск: через ./scripts/run.sh (SQL идёт в psql через stdin, CSV — из /data в контейнере)
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS raw;

CREATE TABLE IF NOT EXISTS raw.portfolio (
    report_date           text,
    loan_id               text,
    borrower_id           text,
    group_id              text,
    sector                text,
    program               text,
    currency              text,
    issue_date            text,
    maturity_date         text,
    principal_outstanding text,
    days_past_due         text,
    restructured          text,
    written_off           text,
    _loaded_at            timestamptz DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.fx (
    date       text,
    currency   text,
    rate_kzt   text,
    _loaded_at timestamptz DEFAULT now()
);

BEGIN;
TRUNCATE raw.portfolio, raw.fx;

\copy raw.portfolio (report_date, loan_id, borrower_id, group_id, sector, program, currency, issue_date, maturity_date, principal_outstanding, days_past_due, restructured, written_off) FROM '/data/portfolio.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy raw.fx (date, currency, rate_kzt) FROM '/data/fx.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
COMMIT;

SELECT 'raw.portfolio' AS tbl, count(*) AS rows FROM raw.portfolio
UNION ALL
SELECT 'raw.fx', count(*) FROM raw.fx;
