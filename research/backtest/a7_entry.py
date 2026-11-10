import numpy as np, pandas as pd, bt
pd.set_option("display.width", 250)
stocks, idx = bt.build()
E = pd.read_pickle("panel_v2.pkl")
E["ex10"] = E.fwd10 - E.groupby("date").fwd10.transform("mean")
E["ex20"] = E.fwd20 - E.groupby("date").fwd20.transform("mean")

# ---- E. Room to the nearest resistance (lowest confirmed swing high above the close in the last 250 bars), in ATRs
head = np.full(len(E), np.nan); none_above = np.zeros(len(E), bool)
pos = {s: g.index.to_numpy() for s, g in E.groupby("sym")}
loc = {ix: k for k, ix in enumerate(E.index)}
for s, ixs in pos.items():
    F = stocks[s]; h = F["h"]; ih = F["ih"]; c = F["c"]; a = F["atr"]
    sw = np.where(ih)[0]
    for ix in ixs:
        i = int(E.at[ix, "i"])
        cand = sw[(sw <= i - 3) & (sw >= i - 250)]
        above = h[cand][h[cand] > c[i]]
        k = loc[ix]
        if len(above) == 0: none_above[k] = True
        else: head[k] = (above.min() - c[i]) / a[i]
E["head"] = head; E["none_above"] = none_above
E["hb"] = np.where(E.none_above, "no swing high above (at highs)", pd.cut(E["head"], [0, 0.5, 1, 2, 4, 100], labels=["<0.5 ATR", "0.5-1", "1-2", "2-4", ">4"]).astype(str))
print("E. Room to the nearest resistance above the price (ATRs) vs what followed, universe-relative %:")
print(E.groupby("hb").agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean"), raw10=("fwd10", "mean")).round(3))
U = E[E.uptrend]
print("\nSame, uptrend stocks only:")
print(U.groupby("hb").agg(n=("ex10", "size"), ex10=("ex10", "mean"), ex20=("ex20", "mean"), raw10=("fwd10", "mean")).round(3))

# ---- F. Entry: buy at the next open vs wait for a pullback with a limit order (same stop price, same target price)
def entry_test(sub, k_stop=1.5, k_tgt=3.0, pull=0.5, wait=5, H=20, label=""):
    res_mkt, res_lim = [], []
    for s, g in sub.groupby("sym"):
        F = stocks[s]; o, h, l, c, a, n = F["o"], F["h"], F["l"], F["c"], F["atr"], F["n"]
        for i in g.i.to_numpy():
            if i + 2 >= n or np.isnan(a[i]): continue
            ref = c[i]; stop = ref - k_stop * a[i]; tgt = ref + k_tgt * a[i]
            # market entry at next open
            def manage(e, entry, first_bar_targets=True):
                risk = entry - stop
                if risk <= 0: return None
                last = min(e + H - 1, n - 1)
                for j in range(e, last + 1):
                    if l[j] <= stop:
                        fill = stop if (j == e) else min(o[j], stop)
                        return (fill - entry) / risk, risk / entry
                    if (j > e or first_bar_targets) and h[j] >= tgt:
                        fill = tgt if j == e else max(o[j], tgt)
                        return (fill - entry) / risk, risk / entry
                return (c[last] - entry) / risk, risk / entry
            e = i + 1
            if o[e] > stop and o[e] < tgt:
                r = manage(e, o[e])
                if r: res_mkt.append(r)
            # limit entry: ref - pull*ATR, valid `wait` bars
            lim = ref - pull * a[i]
            filled = None
            for j in range(i + 1, min(i + 1 + wait, n)):
                if o[j] <= stop: break                       # gapped under the stop before filling: plan invalid
                if l[j] <= lim:
                    filled = (j, min(o[j], lim)); break
                if h[j] >= tgt: break                        # ran to the target without us: cancel
            if filled:
                j, px = filled
                r = manage(j, px, first_bar_targets=False)
                if r: res_lim.append(r)
            else:
                res_lim.append((np.nan, np.nan))
    m = np.array(res_mkt); L = np.array(res_lim)
    fill = ~np.isnan(L[:, 0])
    cost_m = 0.0025 / m[:, 1]; cost_l = 0.0025 / L[fill, 1]
    nm = m[:, 0] - cost_m; nl = L[fill, 0] - cost_l
    print(f"{label:42s} market: n={len(m):6d} netR {nm.mean():6.3f} win {100*(nm>0).mean():4.1f}% | limit -{pull} ATR: filled {100*fill.mean():4.1f}%  netR per fill {nl.mean():6.3f} win {100*(nl>0).mean():4.1f}%  netR per signal {nl.sum()/len(L):6.3f}")

def topn(key, n, mask=None):
    pool = E if mask is None else E[mask]
    pool = pool.dropna(subset=[key])
    r = pool.groupby("date")[key].rank(ascending=False, method="first")
    return pool[r <= n]
print("\nF. Entry method. Stop = signal close - 1.5 ATR, target = signal close + 3 ATR (2R for a buy at the close), 20-day limit.")
rng = np.random.default_rng(1)
samp = E.sample(30000, random_state=1)
entry_test(samp, label="random 30,000 eligible stock-days")
entry_test(samp, pull=1.0, label="  same, limit 1 ATR lower")
mom = topn("mom252_21", 15, E.n_above50 == True)
entry_test(mom, label="12m momentum top 15, NIFTY above 50d")
entry_test(mom, pull=1.0, label="  same, limit 1 ATR lower")
entry_test(mom, pull=0.25, label="  same, limit 0.25 ATR lower")
app = topn("score", 15, E.long_row)
entry_test(app, label="app code score top 15")
