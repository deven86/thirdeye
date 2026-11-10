"""A2: a candidate screen built from well-known effects (6-12 month momentum, nearness to the 52-week high, short pullback)
and regime splits. Reported by sub-period so nothing rests on one stretch of the market."""
import numpy as np, pandas as pd
pd.set_option("display.width", 220)
P = pd.read_pickle("panel_ok.pkl")
E = P[P.ok].copy()
dates = np.sort(E.date.unique())

def pr(g, col, asc=True):
    return g[col].rank(pct=True, ascending=asc)

parts = []
for d, g in E.groupby("date"):
    g = g.copy()
    g["m12"] = pr(g, "mom252_21"); g["m6"] = pr(g, "mom126_21"); g["h52"] = pr(g, "hi252")
    g["pb5"] = pr(g, "roc5", asc=False); g["pbx"] = pr(g, "ext", asc=False)
    g["mom"] = g[["m12", "m6", "h52"]].mean(axis=1)
    g["pull"] = g[["pb5", "pbx"]].mean(axis=1)
    g["v2"] = g["mom"] + 0.5 * g["pull"]
    parts.append(g)
E = pd.concat(parts)
E["uptrend"] = (E.c > E.sma200) & (E.sma50 > E.sma200)
E.to_pickle("panel_v2.pkl")

def tstat(x):
    x = np.asarray(x, float); x = x[~np.isnan(x)]
    return (x.mean(), x.mean() / (x.std(ddof=1) / np.sqrt(len(x))) if len(x) > 2 else np.nan, len(x))

def top_excess(H, n, key, pool_mask=None, period=None, every=None):
    every = every or max(1, H // 5)
    out = []
    for d in dates[::every]:
        if period and not (period[0] <= pd.Timestamp(d).year <= period[1]): continue
        g = E[E.date == d].dropna(subset=[f"fwd{H}"])
        if len(g) < 40: continue
        pool = g if pool_mask is None else g[pool_mask.loc[g.index]]
        pool = pool.dropna(subset=[key])
        if len(pool) < n: continue
        out.append(pool.sort_values(key, ascending=False).head(n)[f"fwd{H}"].mean() - g[f"fwd{H}"].mean())
    return tstat(out)

periods = [("2011-2026", None), ("2011-2015", (2011, 2015)), ("2016-2020", (2016, 2020)), ("2021-2026", (2021, 2026))]
print("Excess return of the top picks over the average stock of the same day (%, and t-statistic)")
print(f"{'screen':44s} {'period':10s} {'10d':>7s} {'t':>5s} {'20d':>7s} {'t':>5s}")
tests = [
    ("app score, top 5 (long rows)", "score", E.long_row, 5),
    ("app score, top 15 (long rows)", "score", E.long_row, 15),
    ("12-month momentum, top 15", "mom252_21", None, 15),
    ("momentum block, top 15", "mom", None, 15),
    ("momentum block, uptrend only, top 15", "mom", E.uptrend, 15),
    ("v2 = momentum + pullback, top 15", "v2", None, 15),
    ("v2, uptrend only, top 15", "v2", E.uptrend, 15),
    ("v2, uptrend only, top 5", "v2", E.uptrend, 5),
    ("pullback only (weakest 5 days), top 15", "pull", None, 15),
    ("pullback inside uptrend, top 15", "pull", E.uptrend, 15),
]
for name, key, mask, n in tests:
    for lab, per in periods:
        a = top_excess(10, n, key, mask, per); b = top_excess(20, n, key, mask, per)
        print(f"{name:44s} {lab:10s} {a[0]:7.2f} {a[1]:5.1f} {b[0]:7.2f} {b[1]:5.1f}")
    print()

print("== Market regime: average stock's next-10-day return (%), by the state of the market on the signal day")
m = E.groupby("date").agg(f10=("fwd10", "mean"), f20=("fwd20", "mean"), a50=("n_above50", "first"), a200=("n_above200", "first"),
                          br=("breadth50", "first"), vix=("vix", "first"), nroc=("n_roc20", "first"))
m2 = m.iloc[::2]
def show(lab, mask):
    x = m2[mask]
    print(f"{lab:46s} n={len(x):3d}  10d {x.f10.mean():6.2f}%  (share of periods up {100*(x.f10>0).mean():4.0f}%)   20d {m.iloc[::4][mask.reindex(m.iloc[::4].index, fill_value=False)].f20.mean():6.2f}%")
show("all", m2.a50.notna())
show("NIFTY above its 50-day average", m2.a50 == True)
show("NIFTY below its 50-day average", m2.a50 == False)
show("NIFTY above its 200-day average", m2.a200 == True)
show("NIFTY below its 200-day average", m2.a200 == False)
show("breadth >= 60% (stocks above 50-day avg)", m2.br >= 0.6)
show("breadth 40-60%", (m2.br < 0.6) & (m2.br > 0.4))
show("breadth <= 40%", m2.br <= 0.4)
show("breadth <= 25%", m2.br <= 0.25)
show("India VIX < 15", m2.vix < 15)
show("India VIX 15-20", (m2.vix >= 15) & (m2.vix < 20))
show("India VIX 20-25", (m2.vix >= 20) & (m2.vix < 25))
show("India VIX >= 25", m2.vix >= 25)
print("\nVolatility of the average stock's 10-day return by regime (std, %):")
for lab, mask in (("NIFTY above 200d", m2.a200 == True), ("NIFTY below 200d", m2.a200 == False), ("VIX < 15", m2.vix < 15), ("VIX >= 20", m2.vix >= 20)):
    print(f"  {lab:20s} std {m2[mask].f10.std():5.2f}  worst {m2[mask].f10.min():6.2f}  best {m2[mask].f10.max():6.2f}")
