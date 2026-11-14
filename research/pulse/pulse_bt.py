import sys, glob, os
import numpy as np, pandas as pd
root = sys.argv[1]
skip = {"INDIAVIX","NIFTY50","NIFTY500","NIFTYMID150"}
C, V = {}, {}
for f in glob.glob(os.path.join(root,"daily","*.csv")):
    s = os.path.basename(f)[:-4]
    d = pd.read_csv(f, parse_dates=["date"]).set_index("date")
    if s in skip: continue
    C[s], V[s] = d["close"], d["volume"]
C = pd.DataFrame(C).sort_index(); V = pd.DataFrame(V).reindex(C.index)
idx = lambda n: pd.read_csv(os.path.join(root,"daily",n+".csv"), parse_dates=["date"]).set_index("date")["close"]
nifty, vix = idx("NIFTY50").reindex(C.index), idx("INDIAVIX").reindex(C.index).ffill()
C = C.loc["2012-01-01":]; V = V.loc[C.index]; nifty = nifty.loc[C.index]; vix = vix.loc[C.index]
R = C.pct_change(fill_method=None)
R = R.where(R.abs() < 0.25)          # drop glitches / splits
valid = R.notna()
up = (R > 0) & valid; dn = (R < 0) & valid
breadth = 100 * up.sum(1) / (up.sum(1) + dn.sum(1))
T = (C * V).where(valid)
money = 100 * T.where(up).sum(1) / (T.where(up).sum(1) + T.where(dn).sum(1))
nr = nifty.pct_change() * 100
nscore = (50 + 25 * nr).clip(0, 100)
vscore = (100 * (25 - vix) / 12).clip(0, 100)
score = 0.40*breadth + 0.25*money + 0.20*nscore + 0.15*vscore
ew = R.mean(1)                        # equal-weight universe daily return
def fwd(n): return (1+ew).rolling(n).apply(np.prod, raw=True).shift(-n) - 1
df = pd.DataFrame({"score":score,"breadth":breadth,"money":money,"vix":vix,"nr":nr}).dropna()
print("days", len(df), df.index[0].date(), df.index[-1].date())
print("score quantiles", df.score.quantile([.05,.25,.5,.75,.95]).round(1).to_dict())
bins = [0,35,50,65,101]; labels = ["Weak <35","Cautious 35-50","Fair 50-65","Strong 65+"]
for name, s in [("today's score", df.score), ("5-day average", df.score.rolling(5).mean())]:
    print("\n==", name)
    for n in (1,5,10,20):
        f = fwd(n).reindex(df.index)
        g = pd.DataFrame({"b":pd.cut(s,bins,labels=labels,right=False),"f":f}).dropna()
        base = g.f.mean()
        out = g.groupby("b",observed=True).f.agg(["mean","count","std"])
        out["t_vs_all"] = (out["mean"]-base)/(out["std"]/np.sqrt(out["count"]/n))   # overlap-adjusted
        out["win%"] = g.groupby("b",observed=True).f.apply(lambda x:(x>0).mean()*100)
        print(f"next {n}d  all={base*100:.2f}%  corr={np.corrcoef(s.reindex(g.index), g.f)[0,1]:+.3f}")
        print((out.assign(mean=out["mean"]*100)[["mean","count","t_vs_all","win%"]]).round(2).to_string())
# by thirds of history, 10d corr
f10 = fwd(10).reindex(df.index)
for a,b in [("2012","2016"),("2017","2021"),("2022","2026")]:
    x = pd.DataFrame({"s":df.score,"f":f10}).loc[a:b].dropna()
    print(a,b,"corr score vs next10d", round(np.corrcoef(x.s,x.f)[0,1],3), " weak-day next10d", round(x.f[x.s<35].mean()*100,2), "strong-day", round(x.f[x.s>=65].mean()*100,2), "all", round(x.f.mean()*100,2))
# volatility after weak vs strong days
absn = ew.abs().rolling(5).mean().shift(-5).reindex(df.index)
print("\navg |daily move| next 5d: weak", round(absn[df.score<35].mean()*100,2), "strong", round(absn[df.score>=65].mean()*100,2), "all", round(absn.mean()*100,2))
# worst 5-day falls: what was the 5d-avg score before
f5 = fwd(5).reindex(df.index); s5 = df.score.rolling(5).mean()
worst = f5.nsmallest(int(len(f5.dropna())*0.05)).index
print("5d-avg score before worst 5% weeks:", round(s5.reindex(worst).mean(),1), " all days:", round(s5.mean(),1))
print("share of worst weeks that started with 5d-avg <45:", round((s5.reindex(worst)<45).mean()*100,1), "% ; share of all days <45:", round((s5<45).mean()*100,1), "%")
