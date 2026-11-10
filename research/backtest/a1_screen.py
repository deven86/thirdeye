"""A1: does Third Eye's code screen (HotScreener) rank stocks that then do better? Universe-relative, 2011-2026."""
import numpy as np, pandas as pd, bt, panel
pd.set_option("display.width", 200)
P, reg = panel.make()
stocks, idx = bt.build()
# flag rows near extreme one-day moves (bad adjustments / corporate actions)
ext = {}
for s, F in stocks.items():
    c = F["c"]; r = np.abs(c[1:] / c[:-1] - 1)
    ext[s] = np.where(r > 0.30)[0] + 1
def near(sym, i):
    e = ext[sym]
    return len(e) > 0 and bool(((e > i - 130) & (e <= i + 40)).any())
P["glitch"] = [near(s, i) for s, i in zip(P.sym, P.i)]
P["ok"] = P.eligible & ~P.glitch
print("rows", len(P), "eligible", int(P.eligible.sum()), "after glitch filter", int(P.ok.sum()))
P.to_pickle("panel_ok.pkl")

E = P[P.ok].copy()
dates = np.sort(E.date.unique())

def tstat(x):
    x = np.asarray(x, float); x = x[~np.isnan(x)]
    return (x.mean(), x.mean() / (x.std(ddof=1) / np.sqrt(len(x))) if len(x) > 2 else np.nan, len(x))

def ic(factor, H, sub=None, every=None):
    every = every or max(1, H // 5)
    out = []
    for d in dates[::every]:
        g = E[E.date == d] if sub is None else E[(E.date == d) & sub]
        g = g[[factor, f"fwd{H}"]].dropna()
        if len(g) < 30: continue
        out.append(g[factor].rank().corr(g[f"fwd{H}"].rank()))
    return tstat(out)

print("\n== Rank correlation (IC) of each number with the next 10 / 20 trading days' return, all eligible stocks")
print(f"{'factor':28s} {'IC10':>7s} {'t':>6s} {'IC20':>7s} {'t':>6s}")
for f in ["score", "score_raw", "lean", "adx", "relvol", "rs", "roc20", "roc5", "rsi", "ext", "mom126_21", "mom252_21", "hi252", "atrp", "rsi2"]:
    a = ic(f, 10); b = ic(f, 20)
    print(f"{f:28s} {a[0]:7.3f} {a[1]:6.1f} {b[0]:7.3f} {b[1]:6.1f}")

print("\n== Among the long rows only (what the India swing scan ranks)")
L = E.long_row
for f in ["score", "lean", "rs", "ext", "mom126_21", "hi252", "roc5"]:
    a = ic(f, 10, sub=L); b = ic(f, 20, sub=L)
    print(f"{f:28s} {a[0]:7.3f} {a[1]:6.1f} {b[0]:7.3f} {b[1]:6.1f}")

def top_excess(H, n, key="score", sub_long=True, every=None, period=None, asc=False):
    every = every or max(1, H // 5)
    out = []
    for d in dates[::every]:
        if period and not (period[0] <= pd.Timestamp(d).year <= period[1]): continue
        g = E[E.date == d].dropna(subset=[f"fwd{H}"])
        if len(g) < 40: continue
        pool = g[g.long_row] if sub_long else g
        pool = pool.dropna(subset=[key])
        if len(pool) < n: continue
        top = pool.sort_values(key, ascending=asc).head(n)
        out.append(top[f"fwd{H}"].mean() - g[f"fwd{H}"].mean())
    return tstat(out)

print("\n== Top picks of the code screen vs the average stock of the same day (excess return, %)")
print(f"{'pick':22s} {'10d ex%':>8s} {'t':>6s} {'20d ex%':>8s} {'t':>6s} {'dates':>6s}")
for n in (3, 5, 15, 30):
    a = top_excess(10, n); b = top_excess(20, n)
    print(f"top {n:<3d} by app score    {a[0]:8.2f} {a[1]:6.1f} {b[0]:8.2f} {b[1]:6.1f} {a[2]:6d}")
for lab, per in (("2011-2015", (2011, 2015)), ("2016-2020", (2016, 2020)), ("2021-2026", (2021, 2026))):
    a = top_excess(10, 15, period=per); b = top_excess(20, 15, period=per)
    print(f"top 15, {lab}      {a[0]:8.2f} {a[1]:6.1f} {b[0]:8.2f} {b[1]:6.1f} {a[2]:6d}")
a = top_excess(10, 15, asc=True); b = top_excess(20, 15, asc=True)
print(f"bottom 15 (long rows)  {a[0]:8.2f} {a[1]:6.1f} {b[0]:8.2f} {b[1]:6.1f} {a[2]:6d}")

print("\n== Average stock (all eligible): mean forward return per period, % (shows the upward drift of today's index members)")
for H in (10, 20):
    m = E.groupby("date")[f"fwd{H}"].mean()
    print(H, "days:", round(m.mean(), 2), "% ; share of dates positive", round((m > 0).mean() * 100, 1))
