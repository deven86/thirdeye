"""Monthly investment list: plain top-15 vs a hold buffer (keep while in the top N and in an uptrend)."""
import numpy as np, pandas as pd, bt
stocks, idx = bt.build()
n50 = idx["NIFTY50"]
dates = n50.index[n50.index >= pd.Timestamp("2012-01-01")]
months = pd.Series(dates).groupby([dates.year, dates.month]).first().tolist()

# aligned close / open frames
C = pd.DataFrame({s: pd.Series(F["c"], index=F["dates"]) for s, F in stocks.items()}).reindex(n50.index)
O = pd.DataFrame({s: pd.Series(F["o"], index=F["dates"]) for s, F in stocks.items()}).reindex(n50.index)
S50 = C.rolling(50).mean(); S200 = C.rolling(200).mean()
M12 = C.shift(21) / C.shift(252) - 1
UP = (C > S200) & (S50 > S200)
pos = {d: i for i, d in enumerate(n50.index)}

def ranks(d):
    m = M12.loc[d].where(UP.loc[d]).dropna().sort_values(ascending=False)
    return list(m.index)

def run(keep_rank=None, keep_mode="rank", size=15, fixed=70.8, per_stock=20000, pct=0.002225):
    held = []; rets = []; trades = 0; nifty = []
    for k in range(len(months) - 1):
        d, d2 = months[k], months[k + 1]
        r = ranks(d)
        if keep_rank is None:
            new = r[:size]
        else:
            top = set(r[:keep_rank]) if keep_mode == "rank" else set(r)
            new = [s for s in held if s in top]
            for s in r:
                if len(new) >= size: break
                if s not in new: new.append(s)
        sells = [s for s in held if s not in new]; buys = [s for s in new if s not in held]
        trades += len(buys)
        i1, i2 = pos[d] + 1, pos[d2] + 1
        if i2 >= len(n50.index): break
        a = O.iloc[i1][new]; b = O.iloc[i2][new]
        rr = (b / a - 1).dropna()
        gross = rr.mean() if len(rr) else 0.0
        # cost of the changes, as share of the portfolio: each sell+buy pair is one round trip
        cost = len(buys) / size * (pct + fixed / per_stock)
        rets.append(gross - cost)
        nifty.append(n50["open"].iloc[i2] / n50["open"].iloc[i1] - 1)
        held = new
    rets = np.array(rets); nifty = np.array(nifty)
    yrs = len(rets) / 12
    cagr = np.prod(1 + rets) ** (1 / yrs) - 1
    eq = np.cumprod(1 + rets); dd = (eq / np.maximum.accumulate(eq) - 1).min()
    ncagr = np.prod(1 + nifty) ** (1 / yrs) - 1
    ex = rets - nifty
    t = ex.mean() / (ex.std(ddof=1) / np.sqrt(len(ex)))
    return dict(cagr=cagr, nifty=ncagr, maxdd=dd, buys_per_month=trades / len(rets), excess_t=t,
                worst12=min(np.prod(1 + rets[i:i + 12]) - 1 for i in range(len(rets) - 11)),
                halves=[np.prod(1 + rets[:len(rets)//2]) ** (2/yrs) - 1, np.prod(1 + rets[len(rets)//2:]) ** (2/yrs) - 1])

for name, kw in [("plain top 15", {}), ("buffer top 20", dict(keep_rank=20)), ("buffer top 30", dict(keep_rank=30)),
                 ("buffer top 40", dict(keep_rank=40)), ("keep while uptrend", dict(keep_rank=0, keep_mode="up"))]:
    r = run(**kw)
    print(f"{name:20s} CAGR {r['cagr']*100:5.1f}%  NIFTY {r['nifty']*100:4.1f}%  maxDD {r['maxdd']*100:5.1f}%  worst12m {r['worst12']*100:5.1f}%  buys/month {r['buys_per_month']:.1f}  excess t {r['excess_t']:.2f}  halves {r['halves'][0]*100:.1f}/{r['halves'][1]*100:.1f}%")

print("--- robustness: list size and buffer, thirds of the period")
def thirds(kw):
    global months
    allm = months
    out = []
    n = len(allm)
    for a, b in [(0, n//3), (n//3, 2*n//3), (2*n//3, n)]:
        months = allm[a:b+1]
        out.append(run(**kw)['cagr'] * 100)
    months = allm
    return out
for size in (10, 15, 20):
    for keep in (None, int(size * 4 / 3), size * 2):
        kw = dict(size=size) if keep is None else dict(size=size, keep_rank=keep)
        r = run(**kw); t = thirds(kw)
        print(f"size {size:2d} keep {str(keep):4s} CAGR {r['cagr']*100:5.1f}%  maxDD {r['maxdd']*100:5.1f}%  buys/m {r['buys_per_month']:.1f}  thirds " + "/".join(f"{x:.1f}" for x in t))
