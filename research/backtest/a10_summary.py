"""Before / after summary used in the review: today's plan structure vs the suggested one, by ranking method and risk size."""
import numpy as np, pandas as pd, bt
from a3_exits import run, E
A = "app 5-step (30/25/20/15 +10% runner)"; B = "half at 2R, rest trails 3 ATR"; C = "all out at 2R"
def topn(key, n, mask=None):
    pool = E if mask is None else E[mask]
    pool = pool.dropna(subset=[key]); r = pool.groupby("date")[key].rank(ascending=False, method="first"); return pool[r <= n]
sets = {"app screen top 15": topn("score", 15, E.long_row), "12m strength top 15 (uptrend)": topn("mom252_21", 15, E.uptrend),
        "12m strength top 15 (uptrend, NIFTY>200d)": topn("mom252_21", 15, E.uptrend & (E.n_above200 == True)), "average stock": E}
def show(lab, d):
    net = d.r - d.cost_pct_R
    fx = lambda amt: (net - (23.6 * (1 + d.orders) + 23.6 * d.selldays) / amt).mean()
    print(f"  {lab:44s} n={len(d):6d} net {net.mean():+.3f}R win {100*(net>0).mean():2.0f}% avgW {net[net>0].mean():.2f} avgL {net[net<=0].mean():.2f} sells {d.orders.mean():.2f} bars {d.bars.mean():4.1f} | after fixed charges: Rs200 {fx(200):+.2f}  Rs500 {fx(500):+.2f}  Rs800 {fx(800):+.2f}  Rs1500 {fx(1500):+.2f}  Rs3000 {fx(3000):+.2f}")
for cfg_lab, k, H, lad in (("TODAY: stop 1.5 ATR, 5-step ladder, 10 trading days", 1.5, 10, A), ("stop 2 ATR, 5-step ladder, 40 days", 2.0, 40, A),
                           ("stop 2 ATR, all out at 2R, 40 days", 2.0, 40, C), ("stop 2 ATR, half at 2R then trail, 40 days", 2.0, 40, B)):
    print(cfg_lab)
    for lab, sub in sets.items():
        show(lab, run(sub, k, H, {lad: bt.LADDERS[lad]})[lad])
