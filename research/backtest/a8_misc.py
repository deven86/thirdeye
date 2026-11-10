import numpy as np, pandas as pd, bt
from a3_exits import run, E
pd.set_option("display.width", 250)
stocks, idx = bt.build()
sym = pd.read_csv("data/india_symbols.csv").set_index("symbol")
E = E.copy(); E["grp"] = E.sym.map(sym.group)
E["ex10"] = E.fwd10 - E.groupby("date").fwd10.transform("mean"); E["ex20"] = E.fwd20 - E.groupby("date").fwd20.transform("mean")
dates = np.sort(E.date.unique())

def tstat(x):
    x = np.asarray(x, float); x = x[~np.isnan(x)]
    return x.mean(), x.mean() / (x.std(ddof=1) / np.sqrt(len(x))), len(x)

print("G. Is 12-month momentum also there inside each size group? (top fifth of the group vs the group's average, next 20 days, %)")
for grp in ("n50", "next50", "rest200"):
    out = []
    for d in dates[::4]:
        g = E[(E.date == d) & (E.grp == grp)].dropna(subset=["fwd20", "mom252_21"])
        if len(g) < 20: continue
        n = max(3, len(g) // 5)
        out.append(g.sort_values("mom252_21", ascending=False).head(n).fwd20.mean() - g.fwd20.mean())
    m, t, n = tstat(out)
    print(f"  {grp:8s} excess {m:5.2f}% per 20 days  t {t:4.1f}  ({n} periods)")

print("\nH. Year by year: 12-month momentum top 15 when NIFTY is above its 50-day average; stop 2 ATR, half at 2R then 3-ATR trail, 40-day limit")
def topn(key, n, mask=None):
    pool = E if mask is None else E[mask]
    pool = pool.dropna(subset=[key])
    r = pool.groupby("date")[key].rank(ascending=False, method="first")
    return pool[r <= n]
sub = topn("mom252_21", 15, E.n_above50 == True)
res = run(sub, 2.0, 40, {k: bt.LADDERS[k] for k in ["half at 2R, rest trails 3 ATR", "app 5-step (30/25/20/15 +10% runner)"]})
for name, d in res.items():
    d["net"] = d.r - d.cost_pct_R; d["yr"] = pd.to_datetime(d.date).dt.year
    y = d.groupby("yr").agg(n=("net", "size"), netR=("net", "mean"), win=("net", lambda x: 100 * (x > 0).mean()))
    print(name); print(y.round(3).T.to_string())
allres = run(E, 2.0, 40, {"half at 2R, rest trails 3 ATR": bt.LADDERS["half at 2R, rest trails 3 ATR"]})["half at 2R, rest trails 3 ATR"]
allres["net"] = allres.r - allres.cost_pct_R; allres["yr"] = pd.to_datetime(allres.date).dt.year
print("average stock-day, same exit:"); print(allres.groupby("yr").net.mean().round(3).to_frame().T.to_string())

print("\nI. Stop placement: fixed ATR multiple vs just under the last swing low (kept between 1 and 3 ATR). Exit: all out at 2R, 20-day limit")
def run_custom(sub, risk_fn, H=20, lad="all out at 2R"):
    tg, sa, tr, be = bt.LADDERS[lad]; out = []
    for s, g in sub.groupby("sym"):
        F = stocks[s]; i = g.i.to_numpy(); e = i + 1; ok = e < F["n"]; i = i[ok]; e = e[ok]
        risk = risk_fn(F, i); good = ~np.isnan(risk) & (risk > 0); e = e[good]; risk = risk[good]
        if len(e) == 0: continue
        O, Hh, L, C, A, valid = bt.forward(F, e, H)
        r = bt.simulate(O, Hh, L, C, A, valid, risk, tg, sa, tr, be)
        out.append(pd.DataFrame({"net": r["r"] - 0.0025 * r["entry"] / risk, "sf": r["stopped_first"], "riskpct": 100 * risk / r["entry"]}))
    return pd.concat(out)
samp = E.sample(40000, random_state=2)
def swing_stop(F, i):
    a = F["atr"][i]; d = F["c"][i] - (F["last_sl"][i] - 0.25 * a)
    return np.clip(d, 1.0 * a, 3.0 * a)
for lab, fn in (("1.5 ATR", lambda F, i: 1.5 * F["atr"][i]), ("2.0 ATR", lambda F, i: 2.0 * F["atr"][i]), ("2.5 ATR", lambda F, i: 2.5 * F["atr"][i]),
                ("under last swing low (1-3 ATR)", swing_stop)):
    d = run_custom(samp, fn)
    print(f"  {lab:32s} netR {d.net.mean():6.3f}  win {100*(d.net>0).mean():4.1f}%  stopped first {100*d.sf.mean():4.1f}%  avg stop distance {d.riskpct.mean():4.1f}% of price  -> net % of position {(d.net*d.riskpct).mean():5.2f}")

print("\nJ. Investment style: hold the 15 strongest 12-month-momentum stocks, re-pick every 20 trading days (equal weight), vs all stocks equal weight and NIFTY 50")
m = []
n50 = idx["NIFTY50"]
for d in dates[::4]:
    g = E[E.date == d].dropna(subset=["fwd20", "mom252_21"])
    if len(g) < 60: continue
    top = g.sort_values("mom252_21", ascending=False).head(15)
    top_up = g[g.uptrend].sort_values("mom252_21", ascending=False).head(15)
    j = n50.index.get_indexer([pd.Timestamp(d)])[0]
    nret = (n50.close.iloc[min(j + 20, len(n50) - 1)] / n50.open.iloc[min(j + 1, len(n50) - 1)] - 1) * 100
    m.append((d, top.fwd20.mean(), g.fwd20.mean(), nret, top_up.fwd20.mean() if len(top_up) >= 10 else g.fwd20.mean(), bool(g.n_above200.iloc[0]), set(top.sym)))
M = pd.DataFrame(m, columns=["date", "mom", "all", "nifty", "mom_up", "above200", "names"])
turn = [1.0] + [1 - len(a & b) / 15 for a, b in zip(M.names[1:], M.names[:-1])]
M["turn"] = turn
M["mom_net"] = M.mom - 0.25 * M.turn
M["mom_timed"] = np.where(M.above200, M.mom_net, 0.0)   # in cash when NIFTY is below its 200-day average
yrs = (M.date.iloc[-1] - M.date.iloc[0]).days / 365.25
def perf(x):
    eq = (1 + x / 100).cumprod(); dd = (eq / eq.cummax() - 1).min() * 100
    return f"CAGR {100*(eq.iloc[-1]**(1/yrs)-1):5.1f}%  worst drawdown {dd:6.1f}%  worst 20 days {x.min():6.1f}%"
print(f"  ({len(M)} periods, {yrs:.1f} years; average turnover {100*M.turn.mean():.0f}% of the names per period)")
print("  momentum top 15 (after 0.25% costs on names replaced):", perf(M.mom_net))
print("  same, but in cash while NIFTY is below its 200-day avg:", perf(M.mom_timed))
print("  all stocks, equal weight (today's index members):      ", perf(M["all"]))
print("  NIFTY 50 index (price only, no dividends):             ", perf(M.nifty))
