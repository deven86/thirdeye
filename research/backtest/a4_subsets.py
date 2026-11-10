import numpy as np, pandas as pd, bt
from a3_exits import run, table, E
pd.set_option("display.width", 250)
KEY = ["app 5-step (30/25/20/15 +10% runner)", "all out at 1R", "all out at 2R", "all out at 3R", "half at 2R, rest trails 3 ATR",
       "no targets, 3 ATR trail", "app 5-step, BE only after TP2"]
LAD = {k: bt.LADDERS[k] for k in KEY}

def line(res, label):
    out = []
    for name in KEY:
        d = res[name]; net = d.r - d.cost_pct_R
        out.append(f"{net.mean():6.3f}")
    print(f"{label:46s} n={len(res[KEY[0]]):6d} | " + " ".join(out))

print("Net R per trade after the 0.25% percentage costs (fixed charges not included). Stop 1.5 ATR, time limit 20 trading days.")
print(" " * 56 + " | " + " ".join(f"{n[:6]:>6s}" for n in ["app5", "1R", "2R", "3R", "h2+tr", "trail", "app5b"]))
k, H = 1.5, 20
line(run(E, k, H, LAD), "all eligible stock-days")
line(run(E[E.uptrend], k, H, LAD), "uptrend (above 200d, 50d above 200d)")
line(run(E[~E.uptrend], k, H, LAD), "not in an uptrend")
line(run(E[E.n_above50 == True], k, H, LAD), "NIFTY above its 50-day average")
line(run(E[E.n_above50 == False], k, H, LAD), "NIFTY below its 50-day average")
for lab, a, b in (("2011-2015", 2011, 2015), ("2016-2020", 2016, 2020), ("2021-2026", 2021, 2026)):
    line(run(E[(E.date.dt.year >= a) & (E.date.dt.year <= b)], k, H, LAD), f"all eligible, {lab}")

def topn(key, n, mask=None):
    pool = E if mask is None else E[mask]
    pool = pool.dropna(subset=[key])
    r = pool.groupby("date")[key].rank(ascending=False, method="first")
    return pool[r <= n]
line(run(topn("score", 15, E.long_row), k, H, LAD), "app code score, top 15 each day")
line(run(topn("score", 5, E.long_row), k, H, LAD), "app code score, top 5 each day")
line(run(topn("mom252_21", 15), k, H, LAD), "12-month momentum, top 15 each day")
line(run(topn("mom252_21", 5), k, H, LAD), "12-month momentum, top 5 each day")
line(run(topn("v2", 15, E.uptrend), k, H, LAD), "momentum + pullback in uptrend, top 15")
line(run(topn("v2", 5, E.uptrend), k, H, LAD), "momentum + pullback in uptrend, top 5")
m = (E.n_above50 == True)
line(run(topn("mom252_21", 15, m), k, H, LAD), "12-month momentum top 15, NIFTY above 50d only")
line(run(topn("v2", 15, E.uptrend & m), k, H, LAD), "mom+pullback top 15, NIFTY above 50d only")

print("\nStop distance (all eligible, time limit 20 days): net R after 0.25% costs, and the same in % of position value")
for kk in (1.0, 1.5, 2.0, 2.5, 3.0):
    res = run(E, kk, 20, {n: bt.LADDERS[n] for n in ["app 5-step (30/25/20/15 +10% runner)", "all out at 2R", "no targets, 3 ATR trail"]})
    parts = []
    for n, d in res.items():
        net = d.r - d.cost_pct_R
        riskpct = kk * (E.atrp.mean())  # rough average stop distance in %
        parts.append(f"{n[:22]:22s} netR {net.mean():6.3f} win {100*(net>0).mean():4.1f}% stop-first {100*d.sf.mean():4.1f}%")
    print(f"stop {kk} ATR | " + " | ".join(parts))
