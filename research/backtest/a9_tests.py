import numpy as np, pandas as pd, bt
from a3_exits import run, E
A = "app 5-step (30/25/20/15 +10% runner)"; B = "half at 2R, rest trails 3 ATR"; C = "all out at 2R"; D1 = "all out at 1R"; Bb = "app 5-step, BE only after TP2"
def tt(x):
    x = np.asarray(x, float); return x.mean(), x.mean() / (x.std(ddof=1) / np.sqrt(len(x))), len(x)
for k, H in ((1.5, 20), (2.0, 20), (2.0, 40)):
    res = run(E, k, H, {n: bt.LADDERS[n] for n in (A, B, C, D1, Bb)})
    base = res[A].copy(); base["netA"] = base.r - base.cost_pct_R
    for other in (B, C, D1, Bb):
        o = res[other]; diff = (o.r - o.cost_pct_R).to_numpy() - base.netA.to_numpy()
        # add fixed-charge difference at Rs 800 risk
        fx = (23.6 * (o.orders + o.selldays) - 23.6 * (base.orders + base.selldays)).to_numpy() / 800.0
        d = pd.DataFrame({"date": base.date, "diff": diff, "diff_fx": diff - fx}).groupby("date").mean()
        step = max(1, H // 5)
        m, t, n = tt(d["diff"].iloc[::step]); m2, t2, _ = tt(d["diff_fx"].iloc[::step])
        print(f"stop {k} ATR, {H}d: '{other}' minus app 5-step = {m:+.3f} R per trade (t {t:4.1f}, {n} independent dates); incl. fixed charges at Rs 800 risk {m2:+.3f} (t {t2:4.1f})")
    # regime difference for the app ladder
    base["above"] = base.merge(E[["date", "n_above50"]].drop_duplicates("date"), on="date", how="left")["n_above50"].to_numpy()
    d = base.groupby("date").agg(net=("netA", "mean"), above=("above", "first")).iloc[::max(1, H // 5)]
    a = d[d.above == True].net; b = d[d.above == False].net
    se = np.sqrt(a.var(ddof=1) / len(a) + b.var(ddof=1) / len(b))
    print(f"   NIFTY above its 50-day avg: {a.mean():+.3f} R ({len(a)} dates) vs below: {b.mean():+.3f} R ({len(b)} dates); difference t = {(a.mean()-b.mean())/se:4.1f}")
