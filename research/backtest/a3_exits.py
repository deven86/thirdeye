"""A3: same entries, different exit rules. Entry = next day's open after the signal day; stop = k x ATR(14) below the entry;
time limit H trading days. Costs: 0.25% of position value per round trip (the app's figure for India delivery) plus
Upstox's fixed charges (Rs 20 + GST per executed order, Rs 20 + GST DP charge per sell day)."""
import sys
import numpy as np, pandas as pd, bt
pd.set_option("display.width", 250)
stocks, idx = bt.build()
E = pd.read_pickle("panel_v2.pkl")

def run(sub, k, H, ladders=None):
    ladders = ladders or bt.LADDERS
    res = {name: [] for name in ladders}
    meta = []
    for s, g in sub.groupby("sym"):
        F = stocks[s]
        e = g.i.to_numpy() + 1
        ok = e < F["n"]
        e = e[ok]; g = g[ok]
        atr = F["atr"][e - 1]
        good = ~np.isnan(atr) & (atr > 0)
        e = e[good]; g = g[good]; atr = atr[good]
        if len(e) == 0: continue
        O, Hh, L, C, A, valid = bt.forward(F, e, H)
        risk = k * atr
        for name, (tg, sa, tr, be) in ladders.items():
            out = bt.simulate(O, Hh, L, C, A, valid, risk, tg, sa, tr, be)
            df = pd.DataFrame({"r": out["r"], "orders": out["orders"], "selldays": out["selldays"], "bars": out["bars"],
                               "tp": out["tp_hit"], "sf": out["stopped_first"], "cost_pct_R": 0.0025 * out["entry"] / risk,
                               "date": g.date.to_numpy(), "sym": s})
            res[name].append(df)
    return {n: pd.concat(v, ignore_index=True) for n, v in res.items() if v}

def table(res, title):
    print(f"\n== {title}")
    print(f"{'exit rule':40s} {'trades':>7s} {'avgR':>6s} {'net%':>6s} {'win%':>5s} {'avgW':>5s} {'avgL':>6s} {'stop1st':>7s} {'TP1%':>5s} {'TP2%':>5s} {'sells':>5s} {'days':>5s} | net R after fixed charges at risk of Rs 200 / 500 / 1000 / 2000")
    rows = []
    for name, d in res.items():
        net = d.r - d.cost_pct_R
        fixed = 23.6 * (1 + d.orders) + 23.6 * d.selldays
        w = net[net > 0]; l = net[net <= 0]
        f = [ (net - fixed / amt).mean() for amt in (200, 500, 1000, 2000) ]
        print(f"{name:40s} {len(d):7d} {d.r.mean():6.3f} {net.mean():6.3f} {100*len(w)/len(net):5.1f} {w.mean():5.2f} {l.mean():6.2f} "
              f"{100*d.sf.mean():7.1f} {100*(d.tp>=1).mean():5.1f} {100*(d.tp>=2).mean():5.1f} {d.orders.mean():5.2f} {d.bars.mean():5.1f} | "
              + "  ".join(f"{x:6.3f}" for x in f))
        rows.append((name, len(d), d.r.mean(), net.mean(), f))
    return rows

if __name__ == "__main__":
    which = sys.argv[1] if len(sys.argv) > 1 else "all"
    base = E
    if which == "uptrend": base = E[E.uptrend]
    for k in (1.5, 2.0):
        for H in (10, 20):
            table(run(base, k, H), f"{which}: stop {k} ATR, time limit {H} trading days")
