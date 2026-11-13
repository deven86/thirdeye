"""The app's monthly investment list (top 15 by 12-1 month strength in an uptrend, keep while in the top 20),
as monthly values on the same dates the mix is traded. Same rule as research/backtest/a12_buffer.py."""
import numpy as np, pandas as pd, load, sim

def series(start="2012-01-01", size=15, keep=20, pct=0.002225, fixed=70.8, per_stock=20000):
    S = load.stocks()
    cal = load.etf("NIFTY50").index
    C = pd.DataFrame({s: d["close"] for s, d in S.items()}).reindex(cal)
    O = pd.DataFrame({s: d["open"] for s, d in S.items()}).reindex(cal)
    r1 = C.pct_change()
    C = C.where(~(r1.abs() > 0.3))          # the three unadjusted corporate actions
    S50 = C.rolling(50).mean(); S200 = C.rolling(200).mean()
    M12 = C.shift(21) / C.shift(252) - 1
    UP = (C > S200) & (S50 > S200)
    ms = sim.month_starts(cal, start); pos = {d: i for i, d in enumerate(cal)}
    held, val, vals, dates = [], 100.0, [], []
    for k in range(len(ms) - 1):
        d, d2 = ms[k], ms[k + 1]
        m = M12.loc[d].where(UP.loc[d]).dropna().sort_values(ascending=False)
        r = list(m.index); top = set(r[:keep])
        new = [s for s in held if s in top]
        for s in r:
            if len(new) >= size: break
            if s not in new: new.append(s)
        buys = [s for s in new if s not in held]
        i1, i2 = pos[d] + 1, pos[d2] + 1
        if i2 >= len(cal): break
        if k == 0: dates.append(cal[i1]); vals.append(val)
        rr = (O.iloc[i2][new] / O.iloc[i1][new] - 1).dropna()
        gross = rr.mean() if len(rr) else 0.0
        # an empty place earns nothing (cash at 0 %)
        gross *= len(new) / size if len(new) < size else 1
        val *= 1 + gross - len(buys) / size * (pct + fixed / per_stock)
        held = new
        dates.append(cal[i2]); vals.append(val)
    return pd.Series(vals, index=dates)

if __name__ == "__main__":
    s = series()
    st = sim.stats(s)
    print({k: round(v * 100, 1) for k, v in st.items()}, s.index[0].date(), s.index[-1].date())
