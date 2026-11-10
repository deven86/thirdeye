"""Backtest helpers: data loading, a Python port of Third Eye's chart features / hot-trades code score,
and a vectorised trade simulator that mirrors PlanReplay (stop first, gaps fill at the open)."""
import glob
import os
import pickle

import numpy as np
import pandas as pd
from numpy.lib.stride_tricks import sliding_window_view as swv

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, "data", "daily")
INDEXES = {"NIFTY50", "INDIAVIX", "NIFTY500", "NIFTYMID150"}


# ---------------------------------------------------------------- data
def load_all():
    out = {}
    for f in sorted(glob.glob(os.path.join(DATA, "*.csv"))):
        sym = os.path.basename(f)[:-4]
        df = pd.read_csv(f)
        df["date"] = pd.to_datetime(df["date"])
        df = df.dropna(subset=["open", "high", "low", "close"])
        df = df[(df.close > 0) & (df.open > 0)]
        if sym not in INDEXES:
            df = df[~((df.volume.fillna(0) <= 0) & (df.high == df.low))]  # holiday / empty rows
        df["high"] = df[["open", "high", "close"]].max(axis=1)
        df["low"] = df[["open", "low", "close"]].min(axis=1)
        df["volume"] = df["volume"].fillna(0.0)
        df = df.drop_duplicates("date").set_index("date").sort_index()
        out[sym] = df
    return out


# ---------------------------------------------------------------- indicators (same definitions as Indicators.swift)
def sma(x, n):
    out = np.full(len(x), np.nan)
    if len(x) >= n:
        cs = np.cumsum(np.insert(x, 0, 0.0))
        out[n - 1:] = (cs[n:] - cs[:-n]) / n
    return out


def ema(x, n, seed_end=None):
    out = np.full(len(x), np.nan)
    se = n - 1 if seed_end is None else seed_end
    if len(x) <= se or se < n - 1:
        return out
    k = 2.0 / (n + 1)
    prev = x[se - n + 1: se + 1].mean()
    out[se] = prev
    for i in range(se + 1, len(x)):
        prev = x[i] * k + prev * (1 - k)
        out[i] = prev
    return out


def wilder(v, n):
    out = np.full(len(v), np.nan)
    if len(v) < n:
        return out
    prev = v[:n].mean()
    out[n - 1] = prev
    for i in range(n, len(v)):
        prev = (prev * (n - 1) + v[i]) / n
        out[i] = prev
    return out


def rsi(c, n=14):
    out = np.full(len(c), np.nan)
    if len(c) <= n:
        return out
    d = np.diff(c)
    g = np.maximum(d, 0)
    ls = np.maximum(-d, 0)
    ag, al = g[:n].mean(), ls[:n].mean()

    def val(a, b):
        return (50.0 if a == 0 else 100.0) if b == 0 else 100 - 100 / (1 + a / b)
    out[n] = val(ag, al)
    for i in range(n + 1, len(c)):
        ag = (ag * (n - 1) + g[i - 1]) / n
        al = (al * (n - 1) + ls[i - 1]) / n
        out[i] = val(ag, al)
    return out


def true_range(h, l, c):
    tr = h - l
    pc = np.roll(c, 1)
    t2 = np.maximum(tr, np.maximum(np.abs(h - pc), np.abs(l - pc)))
    t2[0] = tr[0]
    return t2


def atr(h, l, c, n=14):
    out = np.full(len(c), np.nan)
    if len(c) <= n:
        return out
    out[1:] = wilder(true_range(h, l, c)[1:], n)
    return out


def adx(h, l, c, n=14):
    N = len(c)
    pdm = np.zeros(N)
    mdm = np.zeros(N)
    up = h[1:] - h[:-1]
    dn = l[:-1] - l[1:]
    pdm[1:] = np.where((up > dn) & (up > 0), up, 0)
    mdm[1:] = np.where((dn > up) & (dn > 0), dn, 0)
    tr = true_range(h, l, c)

    def smoothed(v):
        out = np.full(N, np.nan)
        if N <= n:
            return out
        prev = v[1:n].sum()
        for i in range(n, N):
            prev = prev - prev / n + v[i]
            out[i] = prev
        return out
    a, p, m = smoothed(tr), smoothed(pdm), smoothed(mdm)
    with np.errstate(divide="ignore", invalid="ignore"):
        pdi = 100 * p / a
        mdi = 100 * m / a
        s = pdi + mdi
        dx = np.where(s == 0, 0.0, 100 * np.abs(pdi - mdi) / s)
    out = np.full(N, np.nan)
    ok = np.where(~np.isnan(dx))[0]
    if len(ok):
        f = ok[0]
        out[f:] = wilder(dx[f:], n)
    return out, pdi, mdi


def macd_hist(c, fast=12, slow=26, sig=9):
    n = len(c)
    out = np.full(n, np.nan)
    start = slow - 1
    if n <= start:
        return out
    line = ema(c, fast, seed_end=start) - ema(c, slow, seed_end=start)
    s = ema(line[start:], sig)
    out[start:] = line[start:] - s
    return out


def shift(x, k):
    out = np.full(len(x), np.nan)
    if k < len(x):
        out[k:] = x[:-k]
    return out


def swing_flags(h, l, span=3):
    n = len(h)
    ih = np.zeros(n, bool)
    il = np.zeros(n, bool)
    if n > 2 * span:
        wh = swv(h, 2 * span + 1)
        ih[span:n - span] = wh[:, span] > np.maximum(wh[:, :span].max(1), wh[:, span + 1:].max(1))
        wl = swv(l, 2 * span + 1)
        il[span:n - span] = wl[:, span] < np.minimum(wl[:, :span].min(1), wl[:, span + 1:].min(1))
    return ih, il


PATTERN_BIAS = {"bullEng": 1, "bearEng": -1, "hammer": 1, "star": -1, "morning": 1, "evening": -1, "soldiers": 1, "crows": -1}


def pattern_flags(o, h, l, c):
    """Directional candle patterns completing at each bar (Patterns.detect)."""
    n = len(c)
    body = np.abs(c - o)
    rng = np.maximum(h - l, 2.2e-16)
    bull = c > o
    bear = c < o
    upper = h - np.maximum(o, c)
    lower = np.minimum(o, c) - l
    p = lambda x: shift(x, 1)
    pp = lambda x: shift(x, 2)
    pc = shift(c, 1)
    start_close = np.full(n, np.nan)
    for i in range(n):
        start_close[i] = c[max(0, i - 5)]
    down_before = pc < start_close
    up_before = pc > start_close
    b = lambda x: np.nan_to_num(x, nan=0).astype(bool)
    f = {}
    f["bullEng"] = b(p(bear.astype(float))) & bull & (o <= p(c)) & (c >= p(o)) & (body > p(body))
    f["bearEng"] = b(p(bull.astype(float))) & bear & (o >= p(c)) & (c <= p(o)) & (body > p(body))
    f["hammer"] = (body <= rng * 0.35) & (lower >= body * 2) & (upper <= body * 0.5 + rng * 0.05) & down_before
    f["star"] = (body <= rng * 0.35) & (upper >= body * 2) & (lower <= body * 0.5 + rng * 0.05) & up_before
    f["morning"] = (b(pp(bear.astype(float))) & (p(body) <= pp(body) * 0.5) & bull & (c > (pp(o) + pp(c)) / 2)
                    & (pp(body) > pp(rng) * 0.5))
    f["evening"] = (b(pp(bull.astype(float))) & (p(body) <= pp(body) * 0.5) & bear & (c < (pp(o) + pp(c)) / 2)
                    & (pp(body) > pp(rng) * 0.5))
    f["soldiers"] = (b(pp(bull.astype(float))) & b(p(bull.astype(float))) & bull & (p(c) > pp(c)) & (c > p(c))
                     & (p(o) > pp(o)) & (o > p(o)) & (body > rng * 0.5))
    f["crows"] = (b(pp(bear.astype(float))) & b(p(bear.astype(float))) & bear & (p(c) < pp(c)) & (c < p(c))
                  & (p(o) < pp(o)) & (o < p(o)) & (body > rng * 0.5))
    for k in f:
        f[k] = np.nan_to_num(f[k], nan=0).astype(bool)
        f[k][:2] = False
    return f


def features(df, window=1235, horizon=5):
    """Per-bar arrays for one stock. `window` = bars the app loads (5 years) for pattern statistics."""
    o, h, l, c, v = (df[k].to_numpy(float) for k in ("open", "high", "low", "close", "volume"))
    n = len(c)
    F = {"o": o, "h": h, "l": l, "c": c, "v": v, "n": n}
    for k in (20, 50, 100, 200):
        F[f"sma{k}"] = sma(c, k)
    e20 = ema(c, 20)
    F["slope"] = (e20 / shift(e20, 5) - 1) * 100
    F["rsi"] = rsi(c)
    F["atr"] = atr(h, l, c)
    F["adx"], F["pdi"], F["mdi"] = adx(h, l, c)
    F["hist"] = macd_hist(c)
    F["roc5"] = (c / shift(c, 5) - 1) * 100
    F["roc10"] = (c / shift(c, 10) - 1) * 100
    F["roc20"] = (c / shift(c, 20) - 1) * 100
    with np.errstate(divide="ignore", invalid="ignore"):
        F["relvol"] = v / sma(v, 20)
    d = np.sign(np.diff(c, prepend=c[0]))
    obv = np.cumsum(d * v)
    F["obv20"] = obv - shift(obv, 20)

    # market structure from confirmed swings (known 3 bars later)
    ih, il = swing_flags(h, l)
    struct = np.zeros(n)
    hs, ls = [], []
    last_sh = np.full(n, np.nan)   # most recent confirmed swing high / low (for levels)
    last_sl = np.full(n, np.nan)
    for t in range(n):
        j = t - 3
        if j >= 3:
            if ih[j]:
                hs.append(h[j])
            if il[j]:
                ls.append(l[j])
        if len(hs) >= 2 and len(ls) >= 2:
            hh, hl = hs[-1] > hs[-2], ls[-1] > ls[-2]
            struct[t] = 1 if (hh and hl) else (-1 if (not hh and not hl) else 0)
        if hs:
            last_sh[t] = hs[-1]
        if ls:
            last_sl[t] = ls[-1]
    F["struct"] = struct
    F["ih"], F["il"] = ih, il
    F["last_sh"], F["last_sl"] = last_sh, last_sl

    # candle patterns with their own track record on this stock, using only bars up to each date
    pf = pattern_flags(o, h, l, c)
    fwd = np.full(n, np.nan)
    fwd[:-horizon] = c[horizon:] / c[:-horizon] - 1
    pos = np.zeros(n)
    neg = np.zeros(n)
    F["pat_any_bull"] = np.zeros(n, bool)
    for k, flags in pf.items():
        bias = PATTERN_BIAS[k]
        known = flags & ~np.isnan(fwd)
        hit = known & ((fwd > 0) if bias > 0 else (fwd < 0))
        co = np.cumsum(known.astype(float))
        ch = np.cumsum(hit.astype(float))
        occ = np.zeros(n)
        hits = np.zeros(n)
        for t in range(n):
            e = t - horizon                       # last occurrence whose result is known at t
            s = max(t - window + 1, 0) + 2        # first bar the app's backtest loop visits
            if e >= s:
                occ[t] = co[e] - (co[s - 1] if s > 0 else 0)
                hits[t] = ch[e] - (ch[s - 1] if s > 0 else 0)
        recent = flags | np.roll(flags, 1) | np.roll(flags, 2)
        recent[:2] = flags[:2]
        with np.errstate(divide="ignore", invalid="ignore"):
            qualified = (occ >= 8) & (hits / np.maximum(occ, 1) >= 0.55)
        sig = recent & qualified
        if bias > 0:
            pos += sig
            F["pat_any_bull"] |= recent
        else:
            neg += sig
        F[f"pat_{k}"] = flags
        F[f"pat_{k}_occ"], F[f"pat_{k}_hits"] = occ, hits
    F["pat_pos"], F["pat_neg"] = pos, neg

    # --- signals exactly as FeatureEngine.snapshot assigns them
    def sgn_above(x):
        return np.where(np.isnan(x), 0, np.where(c > x, 1, -1))
    sig = []
    for k in (20, 50, 100, 200):
        sig.append(sgn_above(F[f"sma{k}"]))
    sig.append(np.where(np.isnan(F["sma50"]) | np.isnan(F["sma200"]), 0, np.where(F["sma50"] > F["sma200"], 1, -1)))
    sig.append(np.where(np.isnan(F["slope"]), 0, np.where(F["slope"] > 0.2, 1, np.where(F["slope"] < -0.2, -1, 0))))
    sig.append(np.where(np.isnan(F["adx"]) | (F["adx"] < 20), 0, np.where(F["pdi"] > F["mdi"], 1, -1)))
    sig.append(struct)
    r = F["rsi"]
    sig.append(np.where(np.isnan(r), 0, np.where(r >= 70, -1, np.where(r <= 30, 1, np.where(r >= 55, 1, np.where(r <= 45, -1, 0))))))
    sig.append(np.where(np.isnan(F["hist"]), 0, np.where(F["hist"] > 0, 1, -1)))
    for k in ("roc10", "roc20"):
        sig.append(np.where(np.isnan(F[k]), 0, np.sign(F[k])))
    rv = F["relvol"]
    sig.append(np.where(np.isnan(rv) | (rv < 1.5), 0, np.where(c >= o, 1, -1)))
    sig.append(np.where(np.isnan(F["obv20"]), 0, np.sign(F["obv20"])))
    S = np.vstack(sig)
    F["bull"] = (S > 0).sum(0) + pos
    F["bear"] = (S < 0).sum(0) + neg
    F["lean"] = F["bull"] - F["bear"]

    adxc = np.minimum(np.where(np.isnan(F["adx"]), 15, F["adx"]), 45)
    rvc = np.minimum(np.where(np.isnan(rv), 1, rv), 3)
    rs = np.where(np.isnan(r), 50, r)
    stretch = np.maximum(rs - 75, 0)
    with np.errstate(divide="ignore", invalid="ignore"):
        ext = (c - F["sma20"]) / F["atr"]
    F["ext"] = ext
    F["score_raw"] = np.abs(F["lean"]) * 8 + adxc * 0.6 + (rvc - 1) * 4 - (stretch * 2 + np.maximum(np.nan_to_num(ext) - 2.5, 0) * 6)

    # extra, standard factors for comparison
    F["mom126_21"] = (shift(c, 21) / shift(c, 126) - 1) * 100
    F["mom252_21"] = (shift(c, 21) / shift(c, 252) - 1) * 100
    hi252 = pd.Series(h).rolling(252, min_periods=120).max().to_numpy()
    F["hi252"] = c / hi252
    hi55 = pd.Series(h).rolling(55).max().shift(1).to_numpy()
    F["hi55_prev"] = hi55
    hi20 = pd.Series(h).rolling(20).max().shift(1).to_numpy()
    F["hi20_prev"] = hi20
    ret = np.diff(c, prepend=np.nan) / shift(c, 1)
    F["vol20"] = pd.Series(ret).rolling(20).std().to_numpy() * 100
    F["atrp"] = F["atr"] / c * 100
    F["rsi2"] = rsi(c, 2)
    F["rsi5"] = rsi(c, 5)
    F["turnover20"] = sma(c * v, 20)
    return F


def build(cache=os.path.join(HERE, "features.pkl"), force=False):
    if os.path.exists(cache) and not force:
        return pickle.load(open(cache, "rb"))
    raw = load_all()
    stocks = {}
    for s, df in raw.items():
        if s in INDEXES or len(df) < 300:
            continue
        F = features(df)
        F["dates"] = df.index.to_numpy()
        stocks[s] = F
    idx = {s: raw[s] for s in INDEXES if s in raw}
    pickle.dump((stocks, idx), open(cache, "wb"))
    return stocks, idx


# ---------------------------------------------------------------- trade simulator
def forward(F, e, H):
    """(N,H) matrices of the bars from each entry bar e (entry at that bar's open)."""
    n = F["n"]
    idx = np.minimum(e[:, None] + np.arange(H)[None, :], n - 1)
    valid = np.minimum(H, n - e)
    return F["o"][idx], F["h"][idx], F["l"][idx], F["c"][idx], F["atr"][idx], valid


def simulate(O, Hh, L, C, A, valid, risk, targets, stop_after, trail=None, be_at=None):
    """Long trades entered at O[:,0]. `targets` = [(R multiple, fraction)], `stop_after` = stop level in R after each
    target (None = leave). `trail` = (ATR multiple, R at which the chandelier trail starts). `be_at` = move the stop to
    breakeven once the high reached this many R (without selling). Stop is checked before targets on every bar and a
    gap through the stop fills at the open — the same conservative order as PlanReplay."""
    N, H = O.shape
    entry = O[:, 0].copy()
    stop = entry - risk
    rem = np.ones(N)
    real = np.zeros(N)
    nxt = np.zeros(N, int)
    orders = np.zeros(N, int)
    selldays = np.zeros(N, int)
    bars = np.zeros(N, int)
    hh = entry.copy()
    alive = np.ones(N, bool)
    stopped_first = np.zeros(N, bool)
    sold_bar = np.full(N, -1)
    for j in range(H):
        act = alive & (j < valid)
        sold = np.zeros(N, bool)
        hit = act & (L[:, j] <= stop)
        fill = stop if j == 0 else np.minimum(O[:, j], stop)
        real[hit] += (rem * (fill - entry) / risk)[hit]
        stopped_first |= hit & (nxt == 0) & (stop < entry)
        rem[hit] = 0
        orders[hit] += 1
        sold |= hit
        alive[hit] = False
        bars[hit] = j + 1
        act &= ~hit
        for k, (tr, frac) in enumerate(targets):
            tp = entry + tr * risk
            m = act & (nxt == k) & (Hh[:, j] >= tp) & (rem > 1e-9)
            if m.any():
                ft = tp if j == 0 else np.maximum(O[:, j], tp)
                f = np.minimum(frac, rem)
                real[m] += (f * (ft - entry) / risk)[m]
                rem[m] -= f[m]
                orders[m] += 1
                sold |= m
                nxt[m] = k + 1
                if stop_after[k] is not None:
                    stop[m] = np.maximum(stop[m], entry[m] + stop_after[k] * risk[m])
        done = act & (rem <= 1e-9)
        alive[done] = False
        bars[done] = j + 1
        a2 = alive & (j < valid)
        hh[a2] = np.maximum(hh[a2], Hh[a2, j])
        if be_at is not None:
            on = a2 & ((hh - entry) / risk >= be_at)
            stop[on] = np.maximum(stop[on], entry[on])
        if trail is not None:
            mult, start = trail
            on = a2 & ((hh - entry) / risk >= start) & ~np.isnan(A[:, j])
            stop[on] = np.maximum(stop[on], hh[on] - mult * A[on, j])
        selldays += sold
        sold_bar[sold] = j
    left = alive & (rem > 1e-9)
    li = np.minimum(valid, H) - 1
    cl = C[np.arange(N), li]
    real[left] += (rem * (cl - entry) / risk)[left]
    orders[left] += 1
    selldays[left & (sold_bar != li)] += 1
    bars[left] = li[left] + 1
    return {"r": real, "orders": orders, "selldays": selldays, "bars": bars, "tp_hit": nxt, "stopped_first": stopped_first,
            "entry": entry}


LADDERS = {
    # name: (targets, stop_after, trail, be_at)
    "app 5-step (30/25/20/15 +10% runner)": ([(1, .30), (2, .25), (3, .20), (4, .15)], [0, 1, 2, 3], None, None),
    "app 3-step (40/35 +25% runner)": ([(1, .40), (2, .35)], [0, 1], None, None),
    "all out at 1R": ([(1, 1.0)], [None], None, None),
    "all out at 1.5R": ([(1.5, 1.0)], [None], None, None),
    "all out at 2R": ([(2, 1.0)], [None], None, None),
    "all out at 3R": ([(3, 1.0)], [None], None, None),
    "half at 2R, rest trails 3 ATR": ([(2, .5)], [0], (3.0, 2.0), None),
    "half at 1.5R (BE), rest at 3R": ([(1.5, .5), (3, .5)], [0, None], None, None),
    "no targets, 3 ATR trail": ([], [], (3.0, 0.0), None),
    "app 5-step, BE only after TP2": ([(1, .30), (2, .25), (3, .20), (4, .15)], [None, 0, 1, 2], None, None),
    "all out at 2R, BE once +1R": ([(2, 1.0)], [None], None, 1.0),
}


def summarize(r):
    r = r[~np.isnan(r)]
    if len(r) == 0:
        return {}
    w = r[r > 0]
    ls = r[r <= 0]
    return {"n": len(r), "avgR": r.mean(), "win%": 100 * len(w) / len(r), "avgWin": w.mean() if len(w) else 0,
            "avgLoss": ls.mean() if len(ls) else 0, "PF": (w.sum() / -ls.sum()) if len(ls) and ls.sum() < 0 else np.nan,
            "medR": np.median(r)}
