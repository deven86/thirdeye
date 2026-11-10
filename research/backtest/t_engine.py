"""Sanity checks of the simulator: (1) on a driftless random walk every exit rule must average ~0R before costs;
(2) hand-checked trades."""
import numpy as np, pandas as pd, bt
rng = np.random.default_rng(7)
def walk(n=4000, steps=75, vol=0.02):
    r = rng.normal(0, vol / np.sqrt(steps), size=(n, steps))
    logp = np.log(100) + np.cumsum(r.reshape(-1)).reshape(n, steps)
    p = np.exp(logp)
    prev_close = np.concatenate([[100.0], p[:-1, -1]])
    o = prev_close * np.exp(rng.normal(0, vol * 0.3, n))     # overnight gap
    # shift the day's path so it starts at the open
    p = p * (o / prev_close)[:, None]
    # recompute so closes chain: next day's prev_close uses shifted close
    return o, np.maximum(o, p.max(1)), np.minimum(o, p.min(1)), p[:, -1]
tot = {k: [] for k in bt.LADDERS}
for rep in range(60):
    n = 3000
    # build a consistent path: generate per-day intraday increments and gaps in one go
    steps = 75; vol = 0.02
    intr = rng.normal(0, vol * 0.85 / np.sqrt(steps), size=(n, steps))
    gap = rng.normal(0, vol * 0.5, n)
    o = np.empty(n); h = np.empty(n); l = np.empty(n); c = np.empty(n)
    last = np.log(100.0)
    for d in range(n):
        op = last + gap[d]
        path = op + np.cumsum(intr[d])
        o[d] = np.exp(op); h[d] = np.exp(max(op, path.max())); l[d] = np.exp(min(op, path.min())); c[d] = np.exp(path[-1])
        last = path[-1]
    F = {"o": o, "h": h, "l": l, "c": c, "n": n, "atr": bt.atr(h, l, c)}
    e = np.arange(30, n - 25, 5)
    for H in (20,):
        O, Hh, L, C, A, valid = bt.forward(F, e, H)
        risk = 1.5 * F["atr"][e - 1]
        for name, (tg, sa, tr, be) in bt.LADDERS.items():
            tot[name].append(bt.simulate(O, Hh, L, C, A, valid, risk, tg, sa, tr, be)["r"])
print("Driftless random walk (no edge by construction): average R per exit rule, should be about 0")
for k, v in tot.items():
    x = np.concatenate(v)
    print(f"  {k:40s} n={len(x):6d} avgR {x.mean():7.4f}  (standard error {x.std()/np.sqrt(len(x)):.4f})  win {100*(x>0).mean():4.1f}%")

# hand-checked trades
def one(o, h, l, c, risk, name):
    O = np.array([o], float); Hh = np.array([h], float); L = np.array([l], float); C = np.array([c], float)
    A = np.full_like(O, 1.0); tg, sa, tr, be = bt.LADDERS[name]
    return bt.simulate(O, Hh, L, C, A, np.array([len(o)]), np.array([risk], float), tg, sa, tr, be)
# entry 100, risk 10 (stop 90). Day1 high 111 (TP1 100->110: +0.3R, stop to 100). Day2 low 99 -> rest (0.7) out at 100 = 0. Total +0.30R
r = one([100, 105, 104], [103, 111, 105], [98, 104, 99], [102, 108, 100], 10, "app 5-step (30/25/20/15 +10% runner)")
print("TP1 then breakeven:", r["r"], r["orders"], r["selldays"], "expected 0.30, 2 orders")
# gap down through the stop: open 85 -> -1.5R
r = one([100, 85], [103, 86], [98, 80], [102, 82], 10, "all out at 2R")
print("gap through stop:", r["r"], "expected -1.5")
# both stop and target in one bar -> stop first
r = one([100, 100], [101, 125], [99, 89], [100, 120], 10, "all out at 2R")
print("same bar stop+target:", r["r"], "expected -1.0")
# time exit at close: 2 bars, no stop/target, close 104 -> +0.4R
r = one([100, 101], [103, 105], [98, 100], [102, 104], 10, "all out at 2R")
print("time exit:", r["r"], "expected 0.4")
# all four targets on a gap day: open 145 -> fills at 145 each: 0.3*4.5+0.25*4.5+0.2*4.5+0.15*4.5 = 4.05 ; runner 10% exits at close 150 -> +0.5 => 4.55
r = one([100, 145], [101, 152], [99, 144], [100, 150], 10, "app 5-step (30/25/20/15 +10% runner)")
print("gap above all targets:", r["r"], "expected 4.55")
