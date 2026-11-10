"""Cross-sectional panel: one row per (sampled date, stock) with the app's code score, extra factors and forward returns."""
import os
import pickle

import numpy as np
import pandas as pd

import bt

HERE = os.path.dirname(os.path.abspath(__file__))


def regime_table(idx, stocks):
    n50 = idx["NIFTY50"]
    c = n50["close"].to_numpy(float)
    reg = pd.DataFrame(index=n50.index)
    reg["nifty"] = c
    reg["n_sma50"] = bt.sma(c, 50)
    reg["n_sma200"] = bt.sma(c, 200)
    reg["n_roc20"] = (c / bt.shift(c, 20) - 1) * 100
    reg["n_above50"] = c > reg["n_sma50"]
    reg["n_above200"] = c > reg["n_sma200"]
    if "INDIAVIX" in idx:
        reg["vix"] = idx["INDIAVIX"]["close"].reindex(reg.index).ffill()
    # breadth: share of stocks above their own 50-day average
    above = {}
    for s, F in stocks.items():
        ser = pd.Series(np.where(np.isnan(F["sma50"]), np.nan, (F["c"] > F["sma50"]).astype(float)), index=F["dates"])
        above[s] = ser
    A = pd.DataFrame(above).reindex(reg.index)
    reg["breadth50"] = A.mean(axis=1)
    return reg


def make(step=5, start="2011-01-03", horizons=(5, 10, 20), cache=None, force=False):
    cache = cache or os.path.join(HERE, f"panel_{step}.pkl")
    if os.path.exists(cache) and not force:
        return pickle.load(open(cache, "rb"))
    stocks, idx = bt.build()
    reg = regime_table(idx, stocks)
    master = reg.index[reg.index >= pd.Timestamp(start)]
    sample = master[::step]
    rows = []
    keys = ["lean", "score_raw", "roc5", "roc10", "roc20", "rsi", "adx", "relvol", "ext", "atr", "atrp", "vol20", "mom126_21",
            "mom252_21", "hi252", "hi55_prev", "hi20_prev", "sma20", "sma50", "sma200", "rsi2", "rsi5", "struct", "slope",
            "turnover20", "last_sh", "last_sl", "pat_pos", "bull", "bear"]
    for s, F in stocks.items():
        d = F["dates"]
        pos = np.searchsorted(d, sample.to_numpy())
        ok = (pos < len(d)) & (d[np.minimum(pos, len(d) - 1)] == sample.to_numpy())
        ii = pos[ok]
        dts = sample[ok]
        n = F["n"]
        for H in horizons:
            pass
        rec = {"date": dts, "sym": s, "i": ii, "bars": ii + 1}
        for k in keys:
            rec[k] = F[k][ii]
        rec["c"] = F["c"][ii]
        rec["o"] = F["o"][ii]
        rec["h"] = F["h"][ii]
        rec["l"] = F["l"][ii]
        rec["pc"] = F["c"][np.maximum(ii - 1, 0)]
        rec["ph"] = F["h"][np.maximum(ii - 1, 0)]
        nxt = np.minimum(ii + 1, n - 1)
        rec["o_next"] = np.where(ii + 1 < n, F["o"][nxt], np.nan)
        for H in horizons:
            j = ii + H
            rec[f"fwd{H}"] = np.where(j < n, F["c"][np.minimum(j, n - 1)] / rec["o_next"] - 1, np.nan) * 100
        rows.append(pd.DataFrame(rec))
    P = pd.concat(rows, ignore_index=True)
    P = P.merge(reg.rename_axis("date").reset_index(), on="date", how="left")
    P["eligible"] = (P["bars"] >= 250) & P["o_next"].notna() & P["sma200"].notna()
    # the app's code score with its relative-strength adjustment (median over the long rows of that day)
    P["long_row"] = P["eligible"] & (P["lean"] >= 0)
    med = P[P.long_row].groupby("date")["roc20"].median().rename("roc20_med")
    P = P.merge(med, on="date", how="left")
    P["rs"] = P["roc20"] - P["roc20_med"]
    P["score"] = P["score_raw"] + np.clip(P["rs"] * 0.5, -8, 8)
    P["rank"] = P[P.long_row].groupby("date")["score"].rank(ascending=False, method="first")
    pickle.dump((P, reg), open(cache, "wb"))
    return P, reg


if __name__ == "__main__":
    P, reg = make(force=True)
    print(P.shape, P.date.min(), P.date.max(), "dates", P.date.nunique())
    e = P[P.eligible]
    print("eligible rows", len(e), "per date median", e.groupby("date").size().median(), "long rows share", round(P.long_row.sum() / len(e), 3))
    print(e[["lean", "score", "roc20", "rsi", "adx", "relvol", "ext", "atrp", "fwd10"]].describe().round(2).T)
