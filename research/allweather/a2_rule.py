"""The chosen mix (gold + liquid): how much gold, and how often to put it back to target."""
import numpy as np, pandas as pd, sim, mom
P = sim.panel(["GOLDBEES"])
M = mom.series("2012-01-01"); mr = M.pct_change().dropna()
G, C = "GOLDBEES", "CASH"
def line(name, w, start="2012-01-01", end=None, **kw):
    g = sim.run(P, lambda d: w, start, end, tax=False, **kw); t = sim.run(P, lambda d: w, start, end, tax=True, **kw)
    st = sim.stats(g["series"]); after = (t["final"] / 100) ** (1 / t["years"]) - 1
    r = g["series"].pct_change().dropna(); j = pd.concat([r, mr], axis=1, join="inner").dropna()
    print(f"{name:30s} CAGR {st['cagr']*100:5.1f}  after tax {after*100:5.1f}  vol {st['vol']*100:4.1f}  maxDD {st['maxdd']*100:6.1f}  worst 12m {st['worst12']*100:6.1f}  rebalances/yr {g['trades']:4.1f}  corr with list {j.iloc[:,0].corr(j.iloc[:,1]):5.2f}")
print("--- gold share (5-point band), 2012 -> Nov 2026")
for s in (0.3, 0.4, 0.5, 0.6, 0.7, 1.0): line(f"gold {int(s*100)} / liquid {int(100-s*100)}", {G: s, C: 1 - s} if s < 1 else {G: 1.0})
print("--- gold 50: how often to rebalance")
for b in (0.0, 0.03, 0.05, 0.10, 0.15, 9): line(f"band {b*100:.0f} points" if b < 9 else "never", {G: .5, C: .5}, band=b)
print("--- gold 50, 5-point band, by period")
for a, b in [("2009-03-01", "2012-12-31"), ("2013-01-01", "2016-12-31"), ("2017-01-01", "2020-12-31"), ("2021-01-01", None), ("2009-03-01", None)]:
    line(f"{a[:4]}-{(b or '2026')[:4]}", {G: .5, C: .5}, a, b)
print("--- the 5-point band in practice: calendar years with a rebalance")
g = sim.run(P, lambda d: {G: .5, C: .5}, "2012-01-01", tax=False)
print(f"rebalances per year {g['trades']:.2f}; yearly turnover {g['turnover']*100:.1f}% of the mix")
gold = P["GOLDBEES"]; print("gold ETF calendar-year returns:", {y: round((x.iloc[-1]/x.iloc[0]-1)*100) for y, x in gold["2012":].groupby(gold["2012":].index.year)})
