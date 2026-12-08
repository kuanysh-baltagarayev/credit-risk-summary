-- 03_checks.sql — тождества, которые должны выполняться (все diff = 0, все count = 0).
-- Запуск: docker exec -i risk-pg psql -U postgres -d risk -f /sql/03_checks.sql
SELECT 'sum by dimension = portfolio' AS check, d.report_date, d.dimension,
       sum(d.portfolio_kzt)  - max(m.portfolio_kzt)  AS diff_portfolio,
       sum(d.provisions_kzt) - max(m.provisions_kzt) AS diff_provisions
FROM reporting.v_metrics_by_dimension d
JOIN reporting.v_portfolio_metrics m USING (report_date)
GROUP BY d.report_date, d.dimension
ORDER BY 2, 3;

SELECT 'migration covers 01.09 portfolio' AS check,
       sum(from_portfolio_kzt) - (SELECT portfolio_kzt FROM reporting.v_portfolio_metrics
                                  ORDER BY report_date LIMIT 1) AS diff
FROM reporting.v_dpd_migration;

SELECT 'PAR90 ⊂ PAR30, PAR90 ⊂ NPL' AS check,
       count(*) FILTER (WHERE is_par90 AND NOT is_par30) AS par90_not_par30,
       count(*) FILTER (WHERE is_par90 AND NOT is_npl)   AS par90_not_npl
FROM reporting.v_loan_snapshot;
