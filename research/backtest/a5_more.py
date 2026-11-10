import numpy as np, pandas as pd, bt
from a3_exits import run, E
pd.set_option("display.width", 250)
stocks, idx = bt.build()

def topn(key, n, mask=None):
    pool = E if mask is None else E[mask]
    pool = pool.dropna(subset=[key])
    r = pool.groupby("date")[key].rank(ascending=False, method="first")
    return pool[r <= n]

def stats(d):
    net = d.r - d.cost_pct_R
    w = net[net > 0]; l = net[net <= 0]
    return f"n={len(d):6d} netR {net.mean():6.3f} win {100*len(w)/len(net):4.1f}% avgW {w.mean():4.2f} avgL {l.mean():5.2f} stop-first {100*d.sf.mean():4.1f}% target {100*(d.tp>=1).mean():4.1f}% sells {d.orders.mean():4.2f} bars {d.bars.mean():4.1f}"

print("== B. Time limit (12-month momentum top 15, NIFTY above its 50-day average; stop 2 ATR)")
sub = topn("mom252_21", 15, E.n_above50 == True)
for H in (10, 20, 40, 60):
    res = run(sub, 2.0, H, {k: bt.LADDERS[k] for k in ["app 5-step (30/25/20/15 +10% runner)", "all out at 2R", "half at 2R, rest trails 3 ATR", "no targets, 3 ATR trail"]})
    for k, d in res.items():
        print(f"  limit {H:2d}d  {k:38s} {stats(d)}")

print("\n== B2. Same picks, stop 1.5 ATR")
for H in (10, 20, 40):
    res = run(sub, 1.5, H, {k: bt.LADDERS[k] for k in ["app 5-step (30/25/20/15 +10% runner)", "all out at 2R", "half at 2R, rest trails 3 ATR"]})
    for k, d in res.items():
        print(f"  limit {H:2d}d  {k:38s} {stats(d)}")

print("\n== C. 'Key support broken' during the day: how often does the day still CLOSE back above the level?")
tot = pierced = closed_above = 0
small = small_back = 0
next_ok = next_n = 0
for s, F in stocks.items():
    n = F["n"]; l, c, h, a = F["l"], F["c"], F["h"], F["atr"]
    sup = F["last_sl"]            # most recent confirmed swing low (a support the trade watch would use)
    for t in range(260, n - 6):
        S = sup[t - 1]
        if np.isnan(S) or np.isnan(a[t - 1]) or c[t - 1] <= S: continue   # only when yesterday closed above it
        if S < c[t - 1] - 3 * a[t - 1]: continue                          # level too far to matter
        tot += 1
        if l[t] < S:
            pierced += 1
            back = c[t] >= S
            closed_above += back
            if (S - l[t]) <= 0.5 * a[t - 1]:
                small += 1; small_back += back
            if not back:                                                  # a real close below: what happens next 5 days?
                next_n += 1; next_ok += c[t + 5] > c[t]
print(f"  days where the low went under the support: {pierced}")
print(f"  ... of those, closed back above it the same day: {100*closed_above/pierced:.0f}%")
print(f"  ... dips of less than half an ATR under the level: closed back above {100*small_back/small:.0f}% of the time")
print(f"  after a real daily CLOSE below support, price was higher 5 days later only {100*next_ok/next_n:.0f}% of the time (n={next_n})")

print("\n== D. Candle patterns: 'worked N% of the time here' against the stock's own base rate")
rows = []
for s, F in stocks.items():
    c = F["c"]; n = F["n"]
    fwd = np.full(n, np.nan); fwd[:-5] = c[5:] / c[:-5] - 1
    base_up = np.nanmean(fwd[-1235:] > 0)
    for k, bias in bt.PATTERN_BIAS.items():
        fl = F[f"pat_{k}"][-1235:] & ~np.isnan(fwd[-1235:])
        occ = int(fl.sum())
        if occ == 0: continue
        hit = (fwd[-1235:][fl] > 0).mean() if bias > 0 else (fwd[-1235:][fl] < 0).mean()
        rows.append((s, k, bias, occ, hit, base_up if bias > 0 else 1 - base_up))
D = pd.DataFrame(rows, columns=["sym", "pat", "bias", "occ", "hit", "base"])
q = D[(D.occ >= 8) & (D.hit >= 0.55)]
print(f"  stock-pattern pairs (last 5 years): {len(D)}; counted as a signal by the app (8+ cases, 55%+ hit): {len(q)}")
print(f"  bullish patterns that qualify: {len(q[q.bias>0])}; average hit {100*q[q.bias>0].hit.mean():.0f}% vs the same stocks' base rate of rising over any 5 days {100*q[q.bias>0].base.mean():.0f}%")
print(f"  bearish patterns that qualify: {len(q[q.bias<0])}; average hit {100*q[q.bias<0].hit.mean():.0f}% vs base rate of falling {100*q[q.bias<0].base.mean():.0f}%")
allb = D[D.bias > 0]; alls = D[D.bias < 0]
print(f"  ALL bullish patterns pooled: hit {100*np.average(allb.hit, weights=allb.occ):.1f}% vs base {100*np.average(allb.base, weights=allb.occ):.1f}%  (n={allb.occ.sum()})")
print(f"  ALL bearish patterns pooled: hit {100*np.average(alls.hit, weights=alls.occ):.1f}% vs base {100*np.average(alls.base, weights=alls.occ):.1f}%  (n={alls.occ.sum()})")
for k in bt.PATTERN_BIAS:
    x = D[D.pat == k]
    print(f"    {k:9s} n={x.occ.sum():6d} hit {100*np.average(x.hit, weights=x.occ):5.1f}%  base {100*np.average(x.base, weights=x.occ):5.1f}%")
# out-of-sample: does a pattern that 'qualified' on the first half keep working on the second half?
oos = []
for s, F in stocks.items():
    c = F["c"]; n = F["n"]
    if n < 2600: continue
    fwd = np.full(n, np.nan); fwd[:-5] = c[5:] / c[:-5] - 1
    a0, a1, b0, b1 = n - 2470, n - 1235, n - 1235, n - 5
    for k, bias in bt.PATTERN_BIAS.items():
        f1 = F[f"pat_{k}"][a0:a1]; f2 = F[f"pat_{k}"][b0:b1]
        if f1.sum() < 8 or f2.sum() < 5: continue
        h1 = (fwd[a0:a1][f1] > 0).mean() if bias > 0 else (fwd[a0:a1][f1] < 0).mean()
        h2 = (fwd[b0:b1][f2] > 0).mean() if bias > 0 else (fwd[b0:b1][f2] < 0).mean()
        base2 = np.nanmean(fwd[b0:b1] > 0) if bias > 0 else np.nanmean(fwd[b0:b1] < 0)
        oos.append((h1 >= 0.55, h2, base2, int(f2.sum())))
O = pd.DataFrame(oos, columns=["qual", "h2", "base2", "n2"])
for qv, g in O.groupby("qual"):
    print(f"  patterns that {'DID' if qv else 'did NOT'} qualify in the earlier 5 years: next 5 years hit {100*np.average(g.h2, weights=g.n2):.1f}% vs base {100*np.average(g.base2, weights=g.n2):.1f}% ({len(g)} pairs)")
