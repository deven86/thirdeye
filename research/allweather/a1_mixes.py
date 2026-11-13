"""Which asset mix sits best beside the monthly stock list? Compared after charges and tax (see sim.py)."""
import sys
import numpy as np, pandas as pd, load, sim, mom

P = sim.panel(["NIFTYBEES", "JUNIORBEES", "GOLDBEES", "LTGILTBEES", "GILT5YBEES", "LOWVOLIETF", "MON100", "SILVERBEES"])
SMA200 = P.rolling(200).mean()
R6 = P / P.shift(126) - 1
R12 = P / P.shift(252) - 1
M = mom.series("2012-01-01")

def static(w): return lambda d: dict(w)
def gated(w, ma=SMA200):
    """Each slice is held only while its ETF closed above its 200-day average; otherwise that slice waits in cash."""
    def f(d):
        out = {"CASH": w.get("CASH", 0.0)}
        for a, x in w.items():
            if a == "CASH": continue
            if P[a].loc[d] > ma[a].loc[d]: out[a] = x
            else: out["CASH"] += x
        return out
    return f
def dual(assets, n=1, look=R6):
    """Hold the n strongest over six months that also beat cash; otherwise cash."""
    def f(d):
        r = look.loc[d][assets].dropna().sort_values(ascending=False)
        c = look.loc[d]["CASH"]
        pick = [a for a in r.index[:n] if r[a] > c]
        out = {a: 1 / n for a in pick}
        if len(pick) < n: out["CASH"] = 1 - len(pick) / n
        return out
    return f

def report(title, start, cands, end=None):
    print(f"\n=== {title}  ({start} -> {end or 'Nov 2026'}) ===")
    print(f"{'mix':34s} {'CAGR':>6s} {'aftTax':>6s} {'vol':>5s} {'maxDD':>6s} {'w12m':>6s} {'trades/y':>8s} {'corr':>5s} {'inBad':>6s} | 50/50 with list: {'CAGR':>5s} {'maxDD':>6s} {'w12m':>6s}")
    m = M[M.index >= pd.Timestamp(start)]
    if end: m = m[m.index <= pd.Timestamp(end)]
    mr = m.pct_change().dropna()
    bad = mr[mr <= mr.quantile(0.2)].index       # the list's worst fifth of months
    rows = {}
    for name, w in cands:
        g = sim.run(P, w, start, end, tax=False)
        t = sim.run(P, w, start, end, tax=True)
        s = g["series"]; st = sim.stats(s)
        after = (t["final"] / 100) ** (1 / t["years"]) - 1
        r = s.pct_change().dropna()
        j = pd.concat([r, mr], axis=1, join="inner").dropna(); j.columns = ["a", "m"]
        corr = j["a"].corr(j["m"]); inbad = j.loc[j.index.intersection(bad), "a"].mean()
        # half in the list, half in the mix, put back to 50/50 every January
        both = []; a = b = 50.0
        for d, row in j.iterrows():
            a *= 1 + row["m"]; b *= 1 + row["a"]
            if d.month == 1: a = b = (a + b) / 2
            both.append(a + b)
        bs = pd.Series([100.0] + both, index=[s.index[0]] + list(j.index)); bst = sim.stats(bs)
        rows[name] = (st, after, corr)
        print(f"{name:34s} {st['cagr']*100:6.1f} {after*100:6.1f} {st['vol']*100:5.1f} {st['maxdd']*100:6.1f} {st['worst12']*100:6.1f} {g['trades']:8.1f} {corr:5.2f} {inbad*100:6.2f} | {'':17s}{bst['cagr']*100:5.1f} {bst['maxdd']*100:6.1f} {bst['worst12']*100:6.1f}")
    lst = sim.stats(m)
    print(f"{'stock list alone (before tax)':34s} {lst['cagr']*100:6.1f} {'':6s} {lst['vol']*100:5.1f} {lst['maxdd']*100:6.1f} {lst['worst12']*100:6.1f}   list's worst-fifth months average {mr[mr <= mr.quantile(0.2)].mean()*100:.2f}%")
    return rows

N, G, B, C, L = "NIFTYBEES", "GOLDBEES", "LTGILTBEES", "CASH", "LOWVOLIETF"
long = [
    ("NIFTYBEES only", static({N: 1})),
    ("Gold only", static({G: 1})),
    ("Cash only", static({C: 1})),
    ("Nifty 50 / Gold 50", static({N: .5, G: .5})),
    ("Nifty 1/3 Gold 1/3 Cash 1/3", static({N: 1/3, G: 1/3, C: 1/3})),
    ("Gold 50 / Cash 50", static({G: .5, C: .5})),
    ("Gold 2/3 Cash 1/3", static({G: 2/3, C: 1/3})),
    ("Trend: Nifty 50 / Gold 50", gated({N: .5, G: .5})),
    ("Trend: Gold only", gated({G: 1})),
    ("Trend: Gold 50 (+Cash 50)", gated({G: .5, C: .5})),
    ("Dual momentum: top 1 of N,G", dual([N, G], 1)),
    ("Dual momentum 12m: top 1 of N,G", dual([N, G], 1, R12)),
]
report("Long window, no bond ETF yet", "2012-01-01", long)
report("First half", "2012-01-01", long, "2019-06-30")
report("Second half", "2019-07-01", long)
short = long + [
    ("Gilt only", static({B: 1})),
    ("Gold 50 / Gilt 50", static({G: .5, B: .5})),
    ("Gold 40 Gilt 40 Cash 20", static({G: .4, B: .4, C: .2})),
    ("Nifty 1/3 Gold 1/3 Gilt 1/3", static({N: 1/3, G: 1/3, B: 1/3})),
    ("Nifty 25 Gold 25 Gilt 25 Cash 25", static({N: .25, G: .25, B: .25, C: .25})),
    ("LowVol 1/3 Gold 1/3 Gilt 1/3", static({L: 1/3, G: 1/3, B: 1/3})),
    ("Trend: Nifty/Gold/Gilt thirds", gated({N: 1/3, G: 1/3, B: 1/3})),
    ("Trend: Gold 50 / Gilt 50", gated({G: .5, B: .5})),
    ("Dual momentum: top 1 of N,G,B", dual([N, G, B], 1)),
    ("Dual momentum: top 2 of N,G,B", dual([N, G, B], 2)),
]
report("With the long gilt ETF (trades from 2020; earlier bars are too thin)", "2020-01-01", short)

# How much to keep in the mix: list share 100/70/50/30 %, put back to the split every January.
print("\n=== Split between the stock list and a mix, 2012 -> Nov 2026 (before tax; the list's own numbers are too high: today's index members only) ===")
mr = M.pct_change().dropna()
for name, w in [("Nifty 1/3 Gold 1/3 Cash 1/3", static({N: 1/3, G: 1/3, C: 1/3})), ("Gold 50 / Cash 50", static({G: .5, C: .5}))]:
    r = sim.run(P, w, "2012-01-01", tax=False)["series"].pct_change().dropna()
    j = pd.concat([r, mr], axis=1, join="inner").dropna(); j.columns = ["a", "m"]
    for share in (1.0, 0.7, 0.5, 0.3, 0.0):
        a, b, out = 100 * share, 100 * (1 - share), []
        for d, row in j.iterrows():
            a *= 1 + row["m"]; b *= 1 + row["a"]
            if d.month == 1: t = a + b; a, b = t * share, t * (1 - share)
            out.append(a + b)
        st = sim.stats(pd.Series([100.0] + out, index=[M.index[0]] + list(j.index)))
        print(f"{name:30s} list {share*100:3.0f}%  CAGR {st['cagr']*100:5.1f}  vol {st['vol']*100:5.1f}  maxDD {st['maxdd']*100:6.1f}  worst 12m {st['worst12']*100:6.1f}  worst month {st['worstm']*100:6.1f}")
