-- =====================================================================
-- tests.sql — тесты бизнес-правил витрины на искусственных данных.
--
-- Внутри одной транзакции raw.* подменяются маленьким набором кредитов
-- с заранее посчитанным ответом, данные проходят через НАСТОЯЩИЕ вьюхи
-- reporting.*, результат сравнивается с ожидаемым, затем ROLLBACK —
-- реальные данные не меняются. Если хоть один тест не прошёл, скрипт
-- падает с ошибкой (psql с ON_ERROR_STOP вернёт ненулевой код).
--
-- Запуск: ./scripts/test.sh
-- =====================================================================

BEGIN;

CREATE TEMP TABLE t (
    test     text,
    expected numeric,
    actual   numeric
) ON COMMIT DROP;

TRUNCATE raw.portfolio, raw.fx;

-- Курсы: на 31.08 (НЕ должен использоваться для 01.09), на 01.09 и 01.10.
INSERT INTO raw.fx (date, currency, rate_kzt) VALUES
    ('2026-08-31', 'USD', '400.00'),
    ('2026-09-01', 'USD', '500.00'),
    ('2026-10-01', 'USD', '510.00');

-- Кредиты. Все KZT по 1000, если не указано иное.
-- Колонки: report_date, loan_id, borrower_id, group_id, sector, program, currency,
--          issue_date, maturity_date, principal_outstanding, days_past_due, restructured, written_off
INSERT INTO raw.portfolio (report_date, loan_id, borrower_id, group_id, sector, program, currency,
                           issue_date, maturity_date, principal_outstanding, days_past_due,
                           restructured, written_off) VALUES
    -- ---- 01.09.2026 -------------------------------------------------
    ('2026-09-01','T01','B01','G01','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'), -- без просрочки → 1%
    ('2026-09-01','T02','B02','G02','A','P','KZT','2025-01-01','2030-01-01','1000.00','30', '0','0'), -- граница: 30 — ещё не PAR30, 1%
    ('2026-09-01','T03','B03','G03','A','P','KZT','2025-01-01','2030-01-01','1000.00','31', '0','0'), -- 31 → PAR30, 10%
    ('2026-09-01','T04','B04','G04','B','P','KZT','2025-01-01','2030-01-01','1000.00','90', '0','0'), -- граница: 90 — ещё не PAR90/NPL, 10%
    ('2026-09-01','T05','B05','G05','B','P','KZT','2025-01-01','2030-01-01','1000.00','91', '0','0'), -- 91 → PAR90, NPL, 50%
    ('2026-09-01','T06','B06','G06','B','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '1','0'), -- реструктуризирован без просрочки → NPL, 50%
    ('2026-09-01','T07','B07','G07','B','P','USD','2025-01-01','2030-01-01','10.00',  '0',  '0','0'), -- USD 10 × 500 (не 400!) = 5000
    ('2026-09-01','T08','B01','G01','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'), -- та же группа G01, что у T01
    ('2026-09-01','T08','B01','G01','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'), -- точный дубль T08 → учесть один раз
    ('2026-09-01','T09','B09','G09','A','P','KZT','2025-01-01','2030-01-01','1000.00','200','0','1'), -- списан → вне портфеля
    ('2026-09-01','T11','B11','G11','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'), -- мелкие группы для top-10:
    ('2026-09-01','T12','B12','G12','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'), --   всего 11 групп, 11-я (100)
    ('2026-09-01','T13','B13','G13','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'), --   в top-10 не входит
    ('2026-09-01','T14','B14','G14','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'),
    -- ---- 01.10.2026 -------------------------------------------------
    ('2026-10-01','T01','B01','G01','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'),
    ('2026-10-01','T02','B02','G02','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'),
    -- T03 на 01.10 отсутствует → в миграции 'closed'
    ('2026-10-01','T04','B04','G04','B','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'),
    ('2026-10-01','T05','B05','G05','B','P','KZT','2025-01-01','2030-01-01','1000.00','121','0','1'), -- списан на 01.10 → 'written_off'
    ('2026-10-01','T06','B06','G06','B','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '1','0'),
    ('2026-10-01','T07','B07','G07','B','P','USD','2025-01-01','2030-01-01','10.00',  '0',  '0','0'), -- 10 × 510 = 5100
    ('2026-10-01','T08','B01','G01','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'),
    ('2026-10-01','T09','B09','G09','A','P','KZT','2025-01-01','2030-01-01','1000.00','0',  '0','0'), -- флаг сброшен, но списан ранее → вне портфеля
    ('2026-10-01','T11','B11','G11','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'),
    ('2026-10-01','T12','B12','G12','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'),
    ('2026-10-01','T13','B13','G13','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0'),
    ('2026-10-01','T14','B14','G14','A','P','KZT','2025-01-01','2030-01-01','100.00', '0',  '0','0');

-- Ожидаемое на 01.09:
--   портфель = T01..T06 (6×1000) + T07 (5000) + T08 (1000) + 4×100 = 12 400
--   PAR30 = T03+T04+T05 = 3000; PAR90 = T05 = 1000; NPL = T05+T06 = 2000
--   провизии = 10+10+100+100+500+500+50+10+4×1 = 1284
--   top-10 групп: G01=2000, G07=5000, G02..G06 по 1000, G11..G14 по 100 → 11 групп,
--   без одной группы на 100 → 12 300
-- Ожидаемое на 01.10:
--   портфель = T01,T02,T04,T06,T08 (5×1000) + T07 (5100) + 4×100 = 10 500

-- ---- Флаги и ставки по отдельным кредитам (01.09) ----------------------
INSERT INTO t
SELECT 'ставка провизии ' || loan_id || ' (dpd ' || days_past_due || CASE WHEN is_restructured THEN ', реструкт.' ELSE '' END || ')',
       CASE loan_id WHEN 'T01' THEN 0.01 WHEN 'T02' THEN 0.01 WHEN 'T03' THEN 0.10
                    WHEN 'T04' THEN 0.10 WHEN 'T05' THEN 0.50 WHEN 'T06' THEN 0.50 END,
       provision_rate
FROM reporting.v_loan_snapshot
WHERE report_date = '2026-09-01' AND loan_id IN ('T01','T02','T03','T04','T05','T06');

INSERT INTO t
SELECT 'флаги PAR30/PAR90/NPL ' || loan_id || ' (dpd ' || days_past_due || ')',
       CASE loan_id WHEN 'T02' THEN 0 WHEN 'T03' THEN 100 WHEN 'T04' THEN 100
                    WHEN 'T05' THEN 111 WHEN 'T06' THEN 1 END,
       is_par30::int * 100 + is_par90::int * 10 + is_npl::int
FROM reporting.v_loan_snapshot
WHERE report_date = '2026-09-01' AND loan_id IN ('T02','T03','T04','T05','T06');

INSERT INTO t VALUES
    ('USD по курсу на дату среза 01.09 (500, не 400)', 5000,
     (SELECT principal_kzt FROM reporting.v_loan_snapshot WHERE loan_id = 'T07' AND report_date = '2026-09-01')),
    ('USD по курсу на дату среза 01.10 (510)', 5100,
     (SELECT principal_kzt FROM reporting.v_loan_snapshot WHERE loan_id = 'T07' AND report_date = '2026-10-01')),
    ('точный дубль строки учитывается один раз', 1,
     (SELECT count(*) FROM reporting.v_loan_snapshot WHERE loan_id = 'T08' AND report_date = '2026-09-01')),
    ('списанный на дату не входит в портфель', 0,
     (SELECT count(*) FROM reporting.v_loan_snapshot WHERE loan_id = 'T09' AND report_date = '2026-09-01')),
    ('списанный ранее не возвращается при сброшенном флаге', 0,
     (SELECT count(*) FROM reporting.v_loan_snapshot WHERE loan_id = 'T09' AND report_date = '2026-10-01'));

-- ---- Метрики портфеля ---------------------------------------------------
INSERT INTO t
SELECT x.test, x.expected, x.actual
FROM reporting.v_portfolio_metrics m
CROSS JOIN LATERAL (VALUES
    ('01.09 кредитов в портфеле',  12::numeric,        m.loans::numeric),
    ('01.09 портфель, ₸',          12400,              m.portfolio_kzt),
    ('01.09 PAR30',                3000 / 12400.0,     m.par30_share),
    ('01.09 PAR90',                1000 / 12400.0,     m.par90_share),
    ('01.09 NPL',                  2000 / 12400.0,     m.npl_share),
    ('01.09 провизии, ₸',          1284,               m.provisions_kzt),
    ('01.09 концентрация top-10',  12300 / 12400.0,    m.top10_concentration),
    ('01.09 покрытие NPL резервами', 1284 / 2000.0,    m.npl_coverage)
) AS x(test, expected, actual)
WHERE m.report_date = '2026-09-01';

INSERT INTO t VALUES
    ('01.10 портфель, ₸', 10500,
     (SELECT portfolio_kzt FROM reporting.v_portfolio_metrics WHERE report_date = '2026-10-01')),
    ('изменение портфеля к 01.09, ₸', -1900,
     (SELECT change_abs FROM reporting.v_metrics_change WHERE metric = 'portfolio_kzt')),
    ('изменение PAR30 к 01.09, п.п.', round((0 - 3000 / 12400.0) * 100, 2),
     (SELECT change_pp FROM reporting.v_metrics_change WHERE metric = 'par30_share'));

INSERT INTO t VALUES
    ('разрез по валюте: доля USD 01.09', 5000 / 12400.0,
     (SELECT share_of_portfolio FROM reporting.v_metrics_by_dimension
      WHERE dimension = 'currency' AND dimension_value = 'USD' AND report_date = '2026-09-01'));

-- ---- Миграция ----------------------------------------------------------
INSERT INTO t VALUES
    ('миграция: кредит пропал на 01.10 → closed', 1,
     (SELECT sum(loans) FROM reporting.v_dpd_migration WHERE from_bucket = '31-90' AND to_bucket = 'closed')),
    ('миграция: списан на 01.10 → written_off', 1,
     (SELECT sum(loans) FROM reporting.v_dpd_migration WHERE from_bucket = '90+' AND to_bucket = 'written_off')),
    ('миграция покрывает весь портфель 01.09', 12,
     (SELECT sum(loans) FROM reporting.v_dpd_migration));

-- ---- DQ на «чистом» тестовом наборе -----------------------------------
INSERT INTO t VALUES
    ('DQ: ошибок нет на корректных данных', 0,
     (SELECT sum(value) FROM reporting.v_dq_checks WHERE severity = 'error')),
    ('DQ: найден точный дубль', 1,
     (SELECT value FROM reporting.v_dq_checks WHERE check_name = 'exact_duplicate_rows_removed')),
    ('DQ: найден «оживший» списанный кредит', 1,
     (SELECT value FROM reporting.v_dq_checks WHERE check_name = 'written_off_reinstated_excluded'));

-- ---- DQ на испорченных данных (каждый случай — свой SAVEPOINT) --------
-- Значение снимается в переменную psql (\gset) ДО отката к savepoint:
-- строка, вставленная в t до отката, была бы откатом стёрта вместе с порчей.
SAVEPOINT s;
UPDATE raw.portfolio SET written_off = NULL WHERE loan_id = 'T01' AND report_date = '2026-09-01';
SELECT coalesce((SELECT value FROM reporting.v_dq_checks WHERE check_name = 'null_required_fields'), -1) AS v \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES ('DQ: NULL во флаге списания → error', 1, :v);

SAVEPOINT s;
INSERT INTO raw.fx (date, currency, rate_kzt) VALUES ('2026-09-01', 'USD', '505.00');
SELECT coalesce((SELECT value FROM reporting.v_dq_checks WHERE check_name = 'fx_conflicting_rates'), -1) AS v \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES ('DQ: два разных курса на дату → error', 1, :v);

SAVEPOINT s;
UPDATE raw.portfolio SET days_past_due = '45'
WHERE ctid = (SELECT min(ctid) FROM raw.portfolio WHERE loan_id = 'T08' AND report_date = '2026-09-01');
SELECT coalesce((SELECT value FROM reporting.v_dq_checks WHERE check_name = 'conflicting_duplicates_loan_date'), -1) AS v \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES ('DQ: дубль ключа с разными значениями → error', 1, :v);

SAVEPOINT s;
DELETE FROM raw.fx WHERE date = '2026-10-01';
SELECT coalesce((SELECT principal_kzt FROM reporting.v_loan_snapshot WHERE loan_id = 'T07' AND report_date = '2026-10-01'), -1) AS v1,
       coalesce((SELECT value FROM reporting.v_dq_checks WHERE check_name = 'fx_rate_not_on_report_date'), -1) AS v2 \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES
    ('нет курса на дату → берётся последний до неё (500)', 5000, :v1),
    ('нет курса на дату → DQ warn', 1, :v2);

SAVEPOINT s;
DELETE FROM raw.fx;
SELECT coalesce((SELECT value FROM reporting.v_dq_checks WHERE check_name = 'missing_fx_rate'), -1) AS v \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES ('нет курса вовсе → DQ error', 2, :v);

-- Чувствительность: срок T01 истёк 01.05 (123 дня до 01.09), DPD = 0 →
-- в альтернативном счёте это просрочка 90+: PAR90_alt = (T05 + T01) / 12 400.
SAVEPOINT s;
UPDATE raw.portfolio SET maturity_date = '2026-05-01' WHERE loan_id = 'T01';
SELECT coalesce((SELECT par90_share_alt FROM reporting.v_matured_sensitivity WHERE report_date = '2026-09-01'), -1) AS v \gset
ROLLBACK TO SAVEPOINT s;
INSERT INTO t VALUES ('чувствительность: PAR90 при просрочке от даты погашения', 2000 / 12400.0, :v);

-- Защита от «тихо пропавших» тестов: их число должно совпадать с ожидаемым.
INSERT INTO t SELECT 'число выполненных тестов', 42, count(*) + 1 FROM t;

-- ---- Результат ---------------------------------------------------------
\pset footer off
SELECT test,
       expected,
       actual,
       CASE WHEN actual IS NOT NULL AND abs(actual - expected) < 1e-12 THEN 'ok' ELSE 'FAIL' END AS result
FROM t
ORDER BY result, test;

SELECT count(*) AS total,
       count(*) FILTER (WHERE actual IS NULL OR abs(actual - expected) >= 1e-12) AS failed
FROM t;

DO $$
DECLARE n int;
BEGIN
    SELECT count(*) INTO n FROM t WHERE actual IS NULL OR abs(actual - expected) >= 1e-12;
    IF n > 0 THEN
        RAISE EXCEPTION 'tests failed: %', n;
    END IF;
END $$;

ROLLBACK;
