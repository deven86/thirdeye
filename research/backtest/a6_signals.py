import numpy as np, pandas as pd, bt
pd.set_option("display.width", 250)
stocks, idx = bt.build()
E = pd.read_pickle("panel_v2.pkl")

# ---- E1: each of the chart signals that feed the 'lean' count: next-10-day return of bullish vs bearish readings, universe-relative
rows = []
for s, g in E.groupby("sym"):
    F = stocks[s]; i = g.i.to_numpy(); c = F["c"][i]
    d = pd.DataFrame({"date": g.date.to_numpy(), "fwd10": g.fwd10.to_numpy(), "fwd20": g.fwd20.to_numpy()})
    def above(x): return np.where(np.isnan(x[i]), 0, np.where(c > x[i], 1, -1))
    d["Price vs 20-day avg"] = above(F["sma20"]); d["Price vs 50-day avg"] = above(F["sma50"])
    d["Price vs 100-day avg"] = above(F["sma100"]); d["Price vs 200-day avg"] = above(F["sma200"])
    d["50 vs 200 avg"] = np.where(F["sma50"][i] > F["sma200"][i], 1, -1)
    sl = F["slope"][i]; d["EMA20 slope"] = np.where(sl > 0.2, 1, np.where(sl < -0.2, -1, 0))
    d["ADX (>=20, who leads)"] = np.where(F["adx"][i] < 20, 0, np.where(F["pdi"][i] > F["mdi"][i], 1, -1))
    d["Swing structure"] = F["struct"][i]
    r = F["rsi"][i]; d["RSI class"] = np.where(r >= 70, -1, np.where(r <= 30, 1, np.where(r >= 55, 1, np.where(r <= 45, -1, 0))))
    d["RSI >= 70 (app: bearish)"] = np.where(r >= 70, -1, 0); d["RSI <= 30 (app: bullish)"] = np.where(r <= 30, 1, 0)
    d["MACD vs signal"] = np.where(F["hist"][i] > 0, 1, -1)
    d["ROC10"] = np.sign(F["roc10"][i]); d["ROC20"] = np.sign(F["roc20"][i])
    rv = F["relvol"][i]; d["Heavy volume bar"] = np.where(rv < 1.5, 0, np.where(c >= F["o"][i], 1, -1))
    d["OBV 20"] = np.sign(F["obv20"][i])
    d["Candle patterns (qualified)"] = np.sign(F["pat_pos"][i] - F["pat_neg"][i])
    rows.append(d)
S = pd.concat(rows, ignore_index=True)
S["ex10"] = S.fwd10 - S.groupby("date").fwd10.transform("mean")
S["ex20"] = S.fwd20 - S.groupby("date").fwd20.transform("mean")
sig_cols = [c for c in S.columns if c not in ("date", "fwd10", "fwd20", "ex10", "ex20")]
print("Each chart signal behind the 'lean' count: next 10 / 20 trading days, return minus that day's average stock (%)")
print(f"{'signal':30s} {'bullish n':>10s} {'10d':>6s} {'20d':>6s} | {'bearish n':>10s} {'10d':>6s} {'20d':>6s} | spread 10d (t)")
dates2 = np.sort(S.date.unique())[::2]
S2 = S[S.date.isin(dates2)]
for col in sig_cols:
    b = S[S[col] > 0]; br = S[S[col] < 0]
    # per-date spread for a t-stat (non-overlapping dates)
    sp = []
    for dt, g in S2.groupby("date"):
        x = g[g[col] > 0].fwd10; y = g[g[col] < 0].fwd10
        if len(x) >= 5 and len(y) >= 5: sp.append(x.mean() - y.mean())
        elif len(x) >= 5 and (g[col] < 0).sum() == 0: sp.append(x.mean() - g.fwd10.mean())
        elif len(y) >= 5 and (g[col] > 0).sum() == 0: sp.append(g.fwd10.mean() - y.mean())
    sp = np.array(sp); t = sp.mean() / (sp.std(ddof=1) / np.sqrt(len(sp))) if len(sp) > 3 else np.nan
    f = lambda x: f"{x:6.2f}" if not np.isnan(x) else "   n/a"
    print(f"{col:30s} {len(b):10d} {f(b.ex10.mean())} {f(b.ex20.mean())} | {len(br):10d} {f(br.ex10.mean())} {f(br.ex20.mean())} | {sp.mean():6.2f} ({t:4.1f})")

print("\nBy lean bucket (bullish minus bearish signals):")
E2 = E.copy(); E2["ex10"] = E2.fwd10 - E2.groupby("date").fwd10.transform("mean"); E2["ex20"] = E2.fwd20 - E2.groupby("date").fwd20.transform("mean")
E2["lb"] = pd.cut(E2.lean, [-20, -9, -4, 0, 4, 8, 11, 20])
print(E2.groupby("lb", observed=True).agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean"), raw10=("fwd10", "mean")).round(3))

print("\nExtension above the 20-day average (in ATRs) — the app only penalises beyond 2.5:")
E2["xb"] = pd.cut(E2.ext, [-20, -2, -1, 0, 1, 2, 2.5, 3.5, 20])
print(E2.groupby("xb", observed=True).agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean")).round(3))

print("\nUptrend stocks only: last 5 days' move (pullback vs run-up):")
U = E2[E2.uptrend].copy(); U["r5"] = pd.cut(U.roc5, [-100, -6, -3, -1, 1, 3, 6, 100])
print(U.groupby("r5", observed=True).agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean")).round(3))

print("\n12-month momentum deciles (all eligible):")
E2["mdec"] = E2.groupby("date").mom252_21.transform(lambda x: pd.qcut(x.rank(method="first"), 10, labels=False) if x.notna().sum() >= 30 else np.nan)
print(E2.groupby("mdec").agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean")).round(3))
