-- 03_checks.sql — тождества, которые должны выполняться на любых данных.
-- Каждая строка — одна проверка; ok = false означает ошибку в логике витрины.
-- run.sh падает, если хоть одна проверка не прошла.
-- Запуск: docker exec -i risk-pg psql -U postgres -d risk < sql/03_checks.sql
SELECT check_name, detail, diff, diff = 0 AS ok
FROM (
    SELECT 'sum by dimension = portfolio' AS check_name,
           d.report_date || ' ' || d.dimension AS detail,
           abs(sum(d.portfolio_kzt) - max(m.portfolio_kzt))
         + abs(sum(d.provisions_kzt) - max(m.provisions_kzt)) AS diff
    FROM reporting.v_metrics_by_dimension d
    JOIN reporting.v_portfolio_metrics m USING (report_date)
    GROUP BY d.report_date, d.dimension

    UNION ALL
    SELECT 'migration covers base portfolio', m.report_date::text,
           abs(coalesce(sum(g.from_portfolio_kzt), 0) - m.portfolio_kzt)
    FROM reporting.v_portfolio_metrics m
    LEFT JOIN reporting.v_dpd_migration g ON g.from_date = m.report_date
    WHERE m.report_date < (SELECT max(report_date) FROM reporting.v_portfolio_metrics)
    GROUP BY m.report_date, m.portfolio_kzt

    UNION ALL
    SELECT 'PAR90 ⊂ PAR30', '', count(*) FILTER (WHERE is_par90 AND NOT is_par30)
    FROM reporting.v_loan_snapshot

    UNION ALL
    SELECT 'PAR90 ⊂ NPL', '', count(*) FILTER (WHERE is_par90 AND NOT is_npl)
    FROM reporting.v_loan_snapshot

    UNION ALL
    SELECT 'one row per loan and date', '', count(*) - count(DISTINCT (report_date, loan_id))
    FROM reporting.v_loan_snapshot

    UNION ALL
    SELECT 'top-10 ≤ portfolio', report_date::text,
           CASE WHEN top10_groups_kzt <= portfolio_kzt THEN 0 ELSE 1 END
    FROM reporting.v_portfolio_metrics
) c
ORDER BY ok, check_name, detail;
