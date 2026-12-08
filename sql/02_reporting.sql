-- =====================================================================
-- 02_reporting.sql — очищенная витрина и метрики риска.
-- Идемпотентно: только CREATE SCHEMA IF NOT EXISTS / CREATE OR REPLACE VIEW.
-- Зависит от raw.portfolio, raw.fx (01_raw.sql).
--
-- Определения (из ТЗ):
--   портфель   = Σ principal_outstanding в KZT по курсу НА ДАТУ СРЕЗА, без списанных
--                (списание необратимо: списанный ранее кредит не возвращается);
--   PAR30/90   = доля портфеля с DPD > 30 / > 90;
--   NPL        = доля портфеля с DPD > 90 ИЛИ restructured = 1;
--   провизии   = остаток × ставка: NPL → 50%, DPD 31–90 → 10%, иначе (DPD 0–30) → 1%;
--   концентрация = доля 10 крупнейших group_id в портфеле.
-- =====================================================================

CREATE SCHEMA IF NOT EXISTS reporting;

-- ---------------------------------------------------------------------
-- Курсы: типизация + KZT = 1, чтобы джойн был единым для всех валют.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_fx_rates AS
SELECT DISTINCT
       date::date               AS rate_date,
       upper(trim(currency))    AS currency,
       rate_kzt::numeric(18, 6) AS rate_kzt
FROM raw.fx;

-- ---------------------------------------------------------------------
-- Типизированные строки raw без полных дублей (в исходнике 60 строк —
-- точные копии). Списанные здесь ещё есть — нужны для DQ-проверок.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_loan_rows AS
SELECT DISTINCT
       report_date::date                       AS report_date,
       trim(loan_id)                           AS loan_id,
       trim(borrower_id)                       AS borrower_id,
       trim(group_id)                          AS group_id,
       trim(sector)                            AS sector,
       trim(program)                           AS program,
       upper(trim(currency))                   AS currency,
       issue_date::date                        AS issue_date,
       maturity_date::date                     AS maturity_date,
       principal_outstanding::numeric(20, 2)   AS principal_outstanding,
       days_past_due::int                      AS days_past_due,
       restructured::int = 1                   AS is_restructured,
       written_off::int = 1                    AS is_written_off
FROM raw.portfolio;

-- ---------------------------------------------------------------------
-- Витрина: один кредит на дату среза, без списанных, суммы в KZT,
-- риск-флаги и провизии. Основа для семантической модели и дашборда.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_loan_snapshot AS
WITH base AS (
    SELECT l.*,
           CASE WHEN l.currency = 'KZT' THEN 1::numeric ELSE fx.rate_kzt END AS fx_rate
    FROM reporting.v_loan_rows l
    -- курс строго на дату среза; если её нет — последний известный до неё
    LEFT JOIN LATERAL (
        SELECT r.rate_kzt
        FROM reporting.v_fx_rates r
        WHERE r.currency = l.currency
          AND r.rate_date <= l.report_date
        ORDER BY r.rate_date DESC
        LIMIT 1
    ) fx ON TRUE
    -- Списание необратимо (МСФО 9: прекращение признания): кредит, списанный
    -- на этом ИЛИ любом более раннем срезе, в портфель не входит, даже если
    -- на текущем срезе флаг written_off сброшен (в данных таких 23 кредита).
    WHERE NOT l.is_written_off
      AND NOT EXISTS (
          SELECT 1
          FROM reporting.v_loan_rows w
          WHERE w.loan_id = l.loan_id
            AND w.report_date < l.report_date
            AND w.is_written_off
      )
),
flags AS (
    SELECT b.*,
           round(b.principal_outstanding * b.fx_rate, 2)        AS principal_kzt,
           b.days_past_due > 30                                  AS is_par30,
           b.days_past_due > 90                                  AS is_par90,
           (b.days_past_due > 90 OR b.is_restructured)           AS is_npl
    FROM base b
),
rated AS (
    SELECT f.*,
           CASE
               WHEN f.is_npl              THEN 0.50
               WHEN f.days_past_due > 30  THEN 0.10
               ELSE                            0.01
           END::numeric(5, 4) AS provision_rate
    FROM flags f
)
SELECT report_date,
       loan_id,
       borrower_id,
       group_id,
       sector,
       program,
       currency,
       issue_date,
       maturity_date,
       principal_outstanding,
       fx_rate,
       principal_kzt,
       days_past_due,
       CASE
           WHEN days_past_due = 0  THEN '0'
           WHEN days_past_due <= 30 THEN '1-30'
           WHEN days_past_due <= 90 THEN '31-90'
           ELSE '90+'
       END                                                    AS dpd_bucket,
       is_restructured,
       is_par30,
       is_par90,
       is_npl,
       provision_rate,
       round(principal_kzt * provision_rate, 2)               AS provision_kzt,
       -- «условные суммы» — чтобы доли в семантике считались как sum/sum
       CASE WHEN is_par30 THEN principal_kzt ELSE 0 END       AS par30_kzt,
       CASE WHEN is_par90 THEN principal_kzt ELSE 0 END       AS par90_kzt,
       CASE WHEN is_npl   THEN principal_kzt ELSE 0 END       AS npl_kzt
FROM rated;

-- ---------------------------------------------------------------------
-- Крупнейшие группы связанных заёмщиков по дате среза.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_group_exposure AS
WITH g AS (
    SELECT report_date,
           group_id,
           count(DISTINCT borrower_id) AS borrowers,
           count(*)                    AS loans,
           sum(principal_kzt)          AS exposure_kzt
    FROM reporting.v_loan_snapshot
    GROUP BY report_date, group_id
)
SELECT report_date,
       row_number() OVER (PARTITION BY report_date ORDER BY exposure_kzt DESC, group_id) AS rank,
       group_id,
       borrowers,
       loans,
       exposure_kzt,
       exposure_kzt / sum(exposure_kzt) OVER (PARTITION BY report_date) AS share_of_portfolio
FROM g;

-- ---------------------------------------------------------------------
-- Метрики портфеля: одна строка на дату среза.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_portfolio_metrics AS
WITH agg AS (
    SELECT report_date,
           count(*)                     AS loans,
           count(DISTINCT borrower_id)  AS borrowers,
           sum(principal_kzt)           AS portfolio_kzt,
           sum(par30_kzt)               AS par30_kzt,
           sum(par90_kzt)               AS par90_kzt,
           sum(npl_kzt)                 AS npl_kzt,
           sum(provision_kzt)           AS provisions_kzt
    FROM reporting.v_loan_snapshot
    GROUP BY report_date
),
top10 AS (
    SELECT report_date, sum(exposure_kzt) AS top10_groups_kzt
    FROM reporting.v_group_exposure
    WHERE rank <= 10
    GROUP BY report_date
)
SELECT a.report_date,
       a.loans,
       a.borrowers,
       a.portfolio_kzt,
       a.par30_kzt,
       a.par30_kzt      / a.portfolio_kzt AS par30_share,
       a.par90_kzt,
       a.par90_kzt      / a.portfolio_kzt AS par90_share,
       a.npl_kzt,
       a.npl_kzt        / a.portfolio_kzt AS npl_share,
       a.provisions_kzt,
       a.provisions_kzt / a.portfolio_kzt AS provisions_share,
       t.top10_groups_kzt,
       t.top10_groups_kzt / a.portfolio_kzt AS top10_concentration,
       -- покрытие NPL резервами (все провизии / NPL) — стандартная метрика комитета
       a.provisions_kzt / nullif(a.npl_kzt, 0) AS npl_coverage
FROM agg a
JOIN top10 t USING (report_date);

-- ---------------------------------------------------------------------
-- Метрики на обе даты и изменение к первому срезу (01.09.2026),
-- в длинном формате: удобно для таблицы, KPI-плиток и README.
-- Для долей change_abs — в процентных пунктах (доли × 100).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_metrics_change AS
WITH bounds AS (
    SELECT min(report_date) AS base_date, max(report_date) AS curr_date
    FROM reporting.v_portfolio_metrics
),
long AS (
    SELECT m.report_date, v.ord, v.metric, v.label, v.unit, v.value
    FROM reporting.v_portfolio_metrics m
    CROSS JOIN LATERAL (VALUES
        (1, 'portfolio_kzt',       'Портфель, ₸',             'kzt',   m.portfolio_kzt),
        (2, 'par30_share',         'PAR30',                   'share', m.par30_share),
        (3, 'par90_share',         'PAR90',                   'share', m.par90_share),
        (4, 'npl_share',           'NPL',                     'share', m.npl_share),
        (5, 'provisions_kzt',      'Провизии, ₸',             'kzt',   m.provisions_kzt),
        (6, 'provisions_share',    'Провизии / портфель',     'share', m.provisions_share),
        (7, 'top10_concentration', 'Концентрация top-10 групп','share', m.top10_concentration),
        (8, 'loans',               'Кредитов, шт.',           'count', m.loans::numeric),
        (9, 'npl_coverage',        'Покрытие NPL резервами',  'share', m.npl_coverage)
    ) AS v(ord, metric, label, unit, value)
)
SELECT p.ord,
       p.metric,
       p.label,
       p.unit,
       b.base_date,
       b.curr_date,
       p.value                                  AS value_base,
       c.value                                  AS value_curr,
       c.value - p.value                        AS change_abs,
       CASE WHEN p.unit = 'share'
            THEN round((c.value - p.value) * 100, 2) END AS change_pp,
       CASE WHEN p.value <> 0
            THEN (c.value - p.value) / p.value END AS change_rel
FROM bounds b
JOIN long p ON p.report_date = b.base_date
JOIN long c ON c.report_date = b.curr_date AND c.metric = p.metric;

-- ---------------------------------------------------------------------
-- Разрезы по отрасли, программе и валюте (одна вьюха, dimension = sector|program|currency).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_metrics_by_dimension AS
WITH unioned AS (
    SELECT report_date, 'sector'::text AS dimension, sector AS dimension_value,
           principal_kzt, par30_kzt, par90_kzt, npl_kzt, provision_kzt
    FROM reporting.v_loan_snapshot
    UNION ALL
    SELECT report_date, 'program', program,
           principal_kzt, par30_kzt, par90_kzt, npl_kzt, provision_kzt
    FROM reporting.v_loan_snapshot
    UNION ALL
    SELECT report_date, 'currency', currency,
           principal_kzt, par30_kzt, par90_kzt, npl_kzt, provision_kzt
    FROM reporting.v_loan_snapshot
),
agg AS (
    SELECT report_date, dimension, dimension_value,
           count(*)            AS loans,
           sum(principal_kzt)  AS portfolio_kzt,
           sum(par30_kzt)      AS par30_kzt,
           sum(par90_kzt)      AS par90_kzt,
           sum(npl_kzt)        AS npl_kzt,
           sum(provision_kzt)  AS provisions_kzt
    FROM unioned
    GROUP BY report_date, dimension, dimension_value
)
SELECT a.*,
       a.portfolio_kzt / sum(a.portfolio_kzt) OVER (PARTITION BY report_date, dimension) AS share_of_portfolio,
       a.par30_kzt / a.portfolio_kzt AS par30_share,
       a.par90_kzt / a.portfolio_kzt AS par90_share,
       a.npl_kzt   / a.portfolio_kzt AS npl_share
FROM agg a;

-- ---------------------------------------------------------------------
-- DQ: что было в исходнике и что отброшено. Значение bad > 0 при
-- severity = 'error' означает, что витрине доверять нельзя.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_dq_checks AS
SELECT 'raw_rows' AS check_name, 'info' AS severity, count(*)::bigint AS value
FROM raw.portfolio
UNION ALL
SELECT 'exact_duplicate_rows_removed', 'info',
       (SELECT count(*) FROM raw.portfolio) - (SELECT count(*) FROM reporting.v_loan_rows)
UNION ALL
SELECT 'conflicting_duplicates_loan_date', 'error', count(*)
FROM (SELECT report_date, loan_id FROM reporting.v_loan_rows
      GROUP BY 1, 2 HAVING count(*) > 1) d
UNION ALL
SELECT 'written_off_rows_excluded', 'info', count(*)
FROM reporting.v_loan_rows WHERE is_written_off
UNION ALL
SELECT 'missing_fx_rate', 'error', count(*)
FROM reporting.v_loan_snapshot WHERE fx_rate IS NULL
UNION ALL
SELECT 'fx_rate_not_on_report_date', 'warn', count(*)
FROM reporting.v_loan_snapshot s
WHERE s.currency <> 'KZT'
  AND NOT EXISTS (SELECT 1 FROM reporting.v_fx_rates r
                  WHERE r.currency = s.currency AND r.rate_date = s.report_date)
UNION ALL
SELECT 'negative_or_zero_principal', 'error', count(*)
FROM reporting.v_loan_rows WHERE principal_outstanding <= 0
UNION ALL
SELECT 'negative_dpd', 'error', count(*)
FROM reporting.v_loan_rows WHERE days_past_due < 0
UNION ALL
SELECT 'borrower_in_multiple_groups', 'error', count(*)
FROM (SELECT borrower_id FROM reporting.v_loan_rows
      GROUP BY 1 HAVING count(DISTINCT group_id) > 1) b
UNION ALL
-- пустые обязательные поля: такая строка иначе молча выпала бы из витрины
-- (NOT NULL = NULL) или из флагов риска
SELECT 'null_required_fields', 'error', count(*)
FROM reporting.v_loan_rows
WHERE report_date IS NULL OR loan_id IS NULL OR group_id IS NULL OR currency IS NULL
   OR principal_outstanding IS NULL OR days_past_due IS NULL
   OR is_restructured IS NULL OR is_written_off IS NULL
UNION ALL
-- два разных курса на одну дату: джойн взял бы случайный
SELECT 'fx_conflicting_rates', 'error', count(*)
FROM (SELECT rate_date, currency FROM reporting.v_fx_rates
      GROUP BY 1, 2 HAVING count(*) > 1) f
UNION ALL
-- списание необратимо, а в данных кредит «оживает» на следующем срезе;
-- витрина такие кредиты исключает (см. v_loan_snapshot)
SELECT 'written_off_reinstated_excluded', 'warn', count(*)
FROM reporting.v_loan_rows a
JOIN reporting.v_loan_rows b
  ON b.loan_id = a.loan_id AND b.report_date > a.report_date
WHERE a.is_written_off AND NOT b.is_written_off
UNION ALL
-- срок погашения прошёл, остаток есть, а просрочки нет
SELECT 'matured_with_zero_dpd', 'warn', count(*)
FROM reporting.v_loan_snapshot
WHERE maturity_date < report_date AND days_past_due = 0
UNION ALL
-- из 90+ сразу в 0 без реструктуризации за один месяц
SELECT 'cure_from_90plus_to_zero', 'warn', count(*)
FROM reporting.v_loan_snapshot a
JOIN reporting.v_loan_snapshot b
  ON b.loan_id = a.loan_id AND b.report_date > a.report_date
WHERE a.days_past_due > 90 AND b.days_past_due = 0 AND NOT b.is_restructured;

-- ---------------------------------------------------------------------
-- Миграция по корзинам просрочки между соседними срезами (roll rates).
-- Списанные на следующем срезе попадают в to_bucket = 'written_off',
-- отсутствующие в следующем срезе (погашены/выбыли) — в 'closed'.
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_dpd_migration AS
WITH dates AS (
    SELECT report_date, lead(report_date) OVER (ORDER BY report_date) AS next_date
    FROM (SELECT DISTINCT report_date FROM reporting.v_loan_rows) d
)
SELECT a.report_date                              AS from_date,
       d.next_date                                AS to_date,
       a.dpd_bucket                               AS from_bucket,
       CASE WHEN n.loan_id IS NULL THEN 'closed'
            WHEN n.is_written_off THEN 'written_off'
            ELSE b.dpd_bucket END                 AS to_bucket,
       count(*)                                   AS loans,
       sum(a.principal_kzt)                       AS from_portfolio_kzt,
       sum(a.principal_kzt) / sum(sum(a.principal_kzt))
           OVER (PARTITION BY a.report_date, a.dpd_bucket) AS roll_share
FROM reporting.v_loan_snapshot a
JOIN dates d ON d.report_date = a.report_date AND d.next_date IS NOT NULL
LEFT JOIN reporting.v_loan_rows n ON n.loan_id = a.loan_id AND n.report_date = d.next_date
LEFT JOIN reporting.v_loan_snapshot b ON b.loan_id = a.loan_id AND b.report_date = d.next_date
GROUP BY 1, 2, 3, 4;

-- ---------------------------------------------------------------------
-- Чувствительность: что если остаток после даты погашения — это просрочка.
-- В данных у ~18% кредитов срок погашения прошёл, остаток есть, а DPD = 0.
-- Официальные метрики считаются по days_past_due (как в определении); эта
-- вьюха показывает, какими они были бы, если считать просрочку от даты
-- погашения: dpd_alt = max(days_past_due, report_date − maturity_date).
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW reporting.v_matured_sensitivity AS
WITH s AS (
    SELECT report_date,
           principal_kzt,
           maturity_date < report_date AND days_past_due = 0 AS is_matured_dpd0,
           greatest(days_past_due,
                    CASE WHEN maturity_date < report_date
                         THEN report_date - maturity_date ELSE 0 END) AS dpd_alt,
           is_restructured,
           par30_kzt, par90_kzt, npl_kzt
    FROM reporting.v_loan_snapshot
)
SELECT report_date,
       count(*) FILTER (WHERE is_matured_dpd0)                       AS matured_dpd0_loans,
       sum(principal_kzt) FILTER (WHERE is_matured_dpd0)             AS matured_dpd0_kzt,
       sum(principal_kzt) FILTER (WHERE is_matured_dpd0) / sum(principal_kzt) AS matured_dpd0_share,
       sum(par30_kzt) / sum(principal_kzt)                           AS par30_share,
       sum(principal_kzt) FILTER (WHERE dpd_alt > 30) / sum(principal_kzt) AS par30_share_alt,
       sum(par90_kzt) / sum(principal_kzt)                           AS par90_share,
       sum(principal_kzt) FILTER (WHERE dpd_alt > 90) / sum(principal_kzt) AS par90_share_alt,
       sum(npl_kzt) / sum(principal_kzt)                             AS npl_share,
       sum(principal_kzt) FILTER (WHERE dpd_alt > 90 OR is_restructured) / sum(principal_kzt) AS npl_share_alt
FROM s
GROUP BY report_date;
