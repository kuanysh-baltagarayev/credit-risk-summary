"""Проверка самих тестов «мутациями»: в правила витрины по очереди вносятся
намеренные ошибки, и для каждой sql/tests.sql обязан упасть. Если тесты
проходят на сломанном правиле — они его не проверяют.

Вьюхи в БД восстанавливаются из sql/02_reporting.sql после каждой мутации
и в конце, даже при сбое. Реальные данные не меняются: тесты работают в
транзакции с ROLLBACK, а мутации трогают только определения вьюх.

Запуск: python3 scripts/mutation_test.py  (нужен запущенный risk-pg)"""
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SQL = (ROOT / "sql/02_reporting.sql").read_text(encoding="utf-8")
TESTS = (ROOT / "sql/tests.sql").read_text(encoding="utf-8")
PSQL = ["docker", "exec", "-i", "risk-pg", "psql", "-U", "postgres", "-d", "risk",
        "-v", "ON_ERROR_STOP=1", "-q"]

# (описание, точный фрагмент из 02_reporting.sql, на что заменить)
MUTATIONS = [
    ("PAR30 с 30 дней (>= вместо >)",
     "b.days_past_due > 30                                  AS is_par30",
     "b.days_past_due >= 30                                 AS is_par30"),
    ("PAR90 с 90 дней (>= вместо >)",
     "b.days_past_due > 90                                  AS is_par90",
     "b.days_past_due >= 90                                 AS is_par90"),
    ("NPL без реструктуризации",
     "(b.days_past_due > 90 OR b.is_restructured)",
     "(b.days_past_due > 90)"),
    ("провизия 10% с 30 дней",
     "WHEN f.days_past_due > 30  THEN 0.10",
     "WHEN f.days_past_due >= 30 THEN 0.10"),
    ("провизия NPL 10% вместо 50%",
     "WHEN f.is_npl              THEN 0.50",
     "WHEN f.is_npl              THEN 0.10"),
    ("курс накануне даты среза",
     "AND r.rate_date <= l.report_date",
     "AND r.rate_date < l.report_date"),
    ("ранее списанные возвращаются в портфель",
     "AND w.report_date < l.report_date",
     "AND w.report_date > l.report_date"),
    ("дубли не удаляются",
     "CREATE OR REPLACE VIEW reporting.v_loan_rows AS\nSELECT DISTINCT\n",
     "CREATE OR REPLACE VIEW reporting.v_loan_rows AS\nSELECT\n"),
    ("top-11 вместо top-10",
     "WHERE rank <= 10",
     "WHERE rank <= 11"),
    ("миграция теряет выбывшие кредиты (INNER JOIN)",
     "LEFT JOIN reporting.v_loan_rows n ON",
     "JOIN reporting.v_loan_rows n ON"),
    ("покрытие NPL считается от портфеля, а не от NPL",
     "a.provisions_kzt / nullif(a.npl_kzt, 0) AS npl_coverage",
     "a.provisions_kzt / nullif(a.portfolio_kzt, 0) AS npl_coverage"),
    ("чувствительность игнорирует дату погашения",
     "THEN report_date - maturity_date ELSE 0 END) AS dpd_alt",
     "THEN 0 ELSE 0 END) AS dpd_alt"),
    ("DQ не видит NULL во флаге списания",
     "OR is_restructured IS NULL OR is_written_off IS NULL",
     "OR is_restructured IS NULL"),
]


def apply(sql: str) -> None:
    subprocess.run(PSQL, input=sql, text=True, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


def tests_pass() -> bool:
    r = subprocess.run(PSQL, input=TESTS, text=True, capture_output=True)
    return r.returncode == 0


ok = True
try:
    apply(SQL)
    if not tests_pass():
        raise SystemExit("Тесты падают на исходных правилах — сначала почините их (./scripts/test.sh)")
    for name, old, new in MUTATIONS:
        if SQL.count(old) != 1:
            print(f"НЕ ПРИМЕНИЛАСЬ  {name}: фрагмент найден {SQL.count(old)} раз(а)")
            ok = False
            continue
        apply(SQL.replace(old, new))
        if tests_pass():
            print(f"ПРОПУЩЕНА       {name}")
            ok = False
        else:
            print(f"поймана         {name}")
        apply(SQL)
finally:
    apply(SQL)  # восстановить вьюхи в любом случае

print("ALL MUTATIONS CAUGHT" if ok else "MUTATION TEST FAILED")
raise SystemExit(0 if ok else 1)
