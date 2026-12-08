"""Проверка семантических моделей: формат, существование колонок в source-вьюхе,
и что меры loan_portfolio, собранные «как BI», совпадают с v_portfolio_metrics.
Запуск: python3 scripts/check_semantic.py  (нужен pyyaml и запущенный risk-pg)"""
import json
import subprocess
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
AGG = {"sum": "sum({c})", "avg": "avg({c})", "count": "count({c})"}


def psql(sql: str):
    out = subprocess.run(["docker", "exec", "-i", "risk-pg", "psql", "-U", "postgres",
                          "-d", "risk", "-At", "-c", sql],
                         capture_output=True, text=True, check=True).stdout
    return json.loads(out) if out.strip() else None


ok = True
models = {}
for f in sorted((ROOT / "semantic").glob("*.yml")):
    m = yaml.safe_load(f.read_text(encoding="utf-8"))
    # строго формат команды: никаких лишних ключей
    assert set(m) == {"model", "source", "dimensions", "measures"}, f"{f.name}: ключи {set(m)}"
    models[m["model"]] = m
    schema, view = m["source"].split(".")
    cols = set(psql(f"SELECT json_agg(column_name) FROM information_schema.columns "
                    f"WHERE table_schema='{schema}' AND table_name='{view}'") or [])
    if not cols:
        print(f"BAD {f.name}: source {m['source']} не найден"); ok = False; continue
    for d in m["dimensions"]:
        assert set(d) == {"name", "column", "type", "label"}, d
        if d["column"] not in cols:
            print(f"BAD {f.name}: dimension {d['name']} → нет колонки {d['column']}"); ok = False
    for me in m["measures"]:
        assert set(me) == {"name", "column", "type", "format", "label"}, me
        assert me["type"] in AGG, me
        if me["column"] not in cols:
            print(f"BAD {f.name}: measure {me['name']} → нет колонки {me['column']}"); ok = False
    print(f"OK  {f.name}: {len(m['dimensions'])} dimensions, {len(m['measures'])} measures")

# Собираем меры loan_portfolio по датам и сверяем с готовыми метриками
lp = models["loan_portfolio"]
sel = ", ".join(f"{AGG[x['type']].format(c=x['column'])} AS {x['name']}" for x in lp["measures"])
got = psql(f"SELECT json_agg(t) FROM (SELECT report_date, {sel} FROM {lp['source']} "
           f"GROUP BY report_date) t")
ref = {r["report_date"]: r for r in psql("SELECT json_agg(t) FROM reporting.v_portfolio_metrics t")}
for g in got:
    r = ref[g["report_date"]]
    pairs = [("portfolio_kzt", g["portfolio_kzt"], r["portfolio_kzt"]),
             ("provisions_kzt", g["provisions_kzt"], r["provisions_kzt"]),
             ("loans", g["loans"], r["loans"]),
             ("par30 = par30_kzt/portfolio", g["par30_kzt"] / g["portfolio_kzt"], r["par30_share"]),
             ("par90 = par90_kzt/portfolio", g["par90_kzt"] / g["portfolio_kzt"], r["par90_share"]),
             ("npl = npl_kzt/portfolio", g["npl_kzt"] / g["portfolio_kzt"], r["npl_share"])]
    for name, a, b in pairs:
        good = abs(a - b) < 1e-6 * max(1, abs(b))
        ok &= good
        print(f"{'OK ' if good else 'BAD'} {g['report_date']} {name}: {a} vs {b}")

print("SEMANTIC OK" if ok else "SEMANTIC MISMATCH")
raise SystemExit(0 if ok else 1)
