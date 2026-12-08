"""Независимый пересчёт метрик на чистом Python (без SQL и pandas) и сверка с
reporting.v_portfolio_metrics. Запуск: python3 scripts/verify.py
Код намеренно не переиспользует SQL-логику — это второй, независимый расчёт."""
import csv
import json
import subprocess
from collections import defaultdict
from decimal import Decimal, ROUND_HALF_UP
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

fx = {(r["date"], r["currency"]): Decimal(r["rate_kzt"])
      for r in csv.DictReader(open(ROOT / "data/fx.csv", encoding="utf-8"))}

seen, rows = set(), []
for r in csv.DictReader(open(ROOT / "data/portfolio.csv", encoding="utf-8")):
    key = tuple(r.values())
    if key in seen:            # точные дубли
        continue
    seen.add(key)
    rows.append(r)

# Списание необратимо: дата первого списания по каждому кредиту.
first_wo = {}
for r in rows:
    if r["written_off"] == "1":
        d = r["report_date"]
        first_wo[r["loan_id"]] = min(d, first_wo.get(r["loan_id"], d))

calc = {}
for date in sorted({r["report_date"] for r in rows}):
    port = par30 = par90 = npl = prov = Decimal(0)
    groups = defaultdict(Decimal)
    n = 0
    for r in rows:
        if r["report_date"] != date or first_wo.get(r["loan_id"], "9999") <= date:
            continue
        rate = Decimal(1) if r["currency"] == "KZT" else fx[(date, r["currency"])]
        amt = (Decimal(r["principal_outstanding"]) * rate).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        dpd = int(r["days_past_due"])
        is_npl = dpd > 90 or r["restructured"] == "1"
        rate_p = Decimal("0.5") if is_npl else Decimal("0.1") if dpd > 30 else Decimal("0.01")
        n += 1
        port += amt
        par30 += amt if dpd > 30 else 0
        par90 += amt if dpd > 90 else 0
        npl += amt if is_npl else 0
        prov += (amt * rate_p).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        groups[r["group_id"]] += amt
    top10 = sum(sorted(groups.values(), reverse=True)[:10])
    calc[date] = dict(loans=n, portfolio_kzt=port, par30_share=par30 / port,
                      par90_share=par90 / port, npl_share=npl / port,
                      provisions_kzt=prov, top10_concentration=top10 / port,
                      npl_coverage=prov / npl)

out = subprocess.run(
    ["docker", "exec", "-i", "risk-pg", "psql", "-U", "postgres", "-d", "risk", "-At", "-c",
     "SELECT json_agg(t) FROM reporting.v_portfolio_metrics t"],
    capture_output=True, text=True, check=True).stdout
sql = {r["report_date"]: r for r in json.loads(out)}

ok = True
for date, m in calc.items():
    for k, v in m.items():
        s = Decimal(str(sql[date][k]))
        diff = abs(s - v)
        tol = Decimal("0.01") if k.endswith("_kzt") else Decimal("1e-12")
        flag = "OK " if diff <= tol else "BAD"
        ok &= diff <= tol
        print(f"{flag} {date} {k:22} python={v:>22.6f} sql={s:>22.6f}")
print("ALL MATCH" if ok else "MISMATCH")
raise SystemExit(0 if ok else 1)
