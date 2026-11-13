"""Monthly asset-mix simulator with charges and Indian capital-gains tax (FY 2026-27 rules, applied to the whole
history so strategies are compared on today's terms). Research only."""
import numpy as np, pandas as pd, load

# Approximate overnight-rate return of a liquid ETF by calendar year, % a year after its expense (the daily-dividend
# liquid ETFs are not usable from price data). From 2024-02 the real LIQUIDCASE price is used instead.
CASH = {2009: 4.0, 2010: 5.0, 2011: 7.5, 2012: 8.0, 2013: 8.0, 2014: 8.0, 2015: 7.0, 2016: 6.3, 2017: 5.9, 2018: 6.0,
        2019: 5.6, 2020: 3.3, 2021: 3.2, 2022: 4.8, 2023: 6.4, 2024: 6.4, 2025: 5.8, 2026: 5.4}

def robust(df):
    """Removes multi-day glitches (price far from its own 20-day median) and one-day spikes that reverse."""
    c = df["close"].copy()
    med = c.rolling(21, center=True, min_periods=5).median()
    ok = (c / med).between(0.6, 1.6)
    df = df[ok]
    df, _ = load.clean(df, 0.09)
    return df

def panel(names, start="2009-01-01"):
    cal = load.etf("NIFTY50").index
    cal = cal[cal >= pd.Timestamp(start)]
    P = pd.DataFrame(index=cal)
    for n in names:
        P[n] = robust(load.etf(n))["close"].reindex(cal).ffill(limit=5)
    # cash index
    lc = robust(load.etf("LIQUIDCASE"))["close"].reindex(cal).ffill()
    daily = pd.Series([CASH[d.year] / 100 / 252 for d in cal], index=cal)
    real = lc.pct_change()
    r = real.where(real.notna() & (cal >= pd.Timestamp("2024-02-01")), daily)
    P["CASH"] = (1 + r.fillna(0)).cumprod()
    return P

def month_starts(cal, start):
    cal = cal[cal >= pd.Timestamp(start)]
    return pd.Series(cal).groupby([cal.year, cal.month]).first().tolist()

KIND = {"NIFTYBEES": "equity", "JUNIORBEES": "equity", "LOWVOLIETF": "equity", "MON100": "other", "GOLDBEES": "gold",
        "SILVERBEES": "gold", "LTGILTBEES": "debt", "GILT5YBEES": "debt", "EBBETF0431": "debt", "CASH": "debt"}
SLAB = 0.312   # 30 % slab + 4 % cess; no surcharge

def bucket(kind, days):
    if kind == "equity": return "e20" if days <= 365 else "l125"
    if kind == "gold": return "slab" if days <= 365 else "l125"
    if kind == "other": return "slab" if days <= 730 else "l125"
    return "slab"
RATE = {"e20": 0.208, "l125": 0.13, "slab": SLAB}

def run(P, weights, start, end=None, band=0.05, cost=0.0025, tax=True, capital=100.0, signal_trade=True):
    """weights(d) -> {asset: target share}. Decided on the month's first trading day from that day's close and
    earlier; traded at the next day's close. Trades when a target changed or any asset is `band` away from target.
    Returns monthly values (after tax paid each April and, at the end, tax on selling everything)."""
    cal = P.index
    ms = [d for d in month_starts(cal, start) if end is None or d <= pd.Timestamp(end)]
    pos = {d: i for i, d in enumerate(cal)}
    lots = {}          # asset -> list of [units, price, date]
    cashless_value = capital
    last_target = None
    gains = {"e20": 0.0, "l125": 0.0, "slab": 0.0}
    values, dates, turnover, ntrades, taxpaid = [], [], 0.0, 0, 0.0

    def value(i):
        return sum(u * P[a].iloc[i] for a, L in lots.items() for u, _, _ in L)

    first = True
    for d in ms:
        i = pos[d] + 1
        if i >= len(cal): break
        day = cal[i]
        tgt = weights(d)
        tgt = {a: w for a, w in tgt.items() if w > 1e-9}
        v = capital if first else value(i)
        # April: pay last financial year's tax
        if tax and not first and day.month == 4:
            due = sum(max(0.0, g) * RATE[b] for b, g in gains.items())
            for b in gains: gains[b] = min(0.0, gains[b])     # losses carried forward inside their bucket
            if due > 0:
                taxpaid += due
                f = due / v
                for a in lots:
                    for L in lots[a]: L[0] *= (1 - f)       # paid pro rata (tax on that small sale ignored)
                v -= due
        cur = {a: sum(u for u, _, _ in L) * P[a].iloc[i] / v for a, L in lots.items()} if not first else {}
        changed = last_target is None or set(tgt) != set(last_target) or any(abs(tgt[a] - last_target[a]) > 1e-9 for a in tgt)
        drift = max([abs(cur.get(a, 0) - tgt.get(a, 0)) for a in set(cur) | set(tgt)] or [0])
        if first or (changed and signal_trade) or drift > band:
            traded = 0.0
            for a in set(cur) | set(tgt):
                price = P[a].iloc[i]
                want = tgt.get(a, 0) * v
                have = cur.get(a, 0) * v
                if have > want + 1e-9:
                    sell = have - want; traded += sell
                    units = sell / price
                    L = lots[a]
                    while units > 1e-12 and L:
                        u = min(units, L[0][0])
                        g = u * (price - L[0][1])
                        gains[bucket(KIND[a], (day - L[0][2]).days)] += g
                        L[0][0] -= u; units -= u
                        if L[0][0] <= 1e-12: L.pop(0)
                elif want > have + 1e-9:
                    buy = want - have; traded += buy
                    lots.setdefault(a, []).append([buy / price, price, day])
            if not first:
                c = traded / 2 * cost
                turnover += traded / 2 / v; ntrades += 1
                f = c / v
                for a in lots:
                    for L in lots[a]: L[0] *= (1 - f)
            last_target = dict(tgt)
            first = False
        dates.append(day); values.append(value(i))
    # final: tax on selling everything
    i = pos[dates[-1]]
    final = values[-1]
    if tax:
        g2 = dict(gains)
        for a, L in lots.items():
            for u, p0, d0 in L:
                g2[bucket(KIND[a], (dates[-1] - d0).days)] += u * (P[a].iloc[i] - p0)
        final -= sum(max(0.0, g) * RATE[b] for b, g in g2.items())
    s = pd.Series(values, index=dates)
    yrs = (dates[-1] - dates[0]).days / 365.25
    return dict(series=s, final=final, years=yrs, turnover=turnover / yrs, trades=ntrades / yrs, taxpaid=taxpaid)

def stats(s, final=None):
    r = s.pct_change().dropna()
    yrs = (s.index[-1] - s.index[0]).days / 365.25
    end = final if final is not None else s.iloc[-1]
    dd = (s / s.cummax() - 1)
    w12 = (s / s.shift(12) - 1).min()
    return dict(cagr=(end / s.iloc[0]) ** (1 / yrs) - 1, vol=r.std() * np.sqrt(12), maxdd=dd.min(), worst12=w12,
                worstm=r.min())
