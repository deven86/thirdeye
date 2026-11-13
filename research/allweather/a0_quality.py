import numpy as np, pandas as pd, load
for n in ["NIFTYBEES","JUNIORBEES","GOLDBEES","LIQUIDBEES","LIQUIDCASE","LTGILTBEES","GILT5YBEES","EBBETF0431","MON100","LOWVOLIETF","SILVERBEES","NIFTY50","GOLD_USD","USDINR"]:
    df = load.etf(n); c = df["close"]; r = c.pct_change().dropna()
    cl, bad = load.clean(df)
    big = r[r.abs() > 0.08]
    yrs = (c.index[-1] - c.index[0]).days / 365.25
    v = df["volume"].tail(60).mean() * c.iloc[-1] / 1e7
    print(f"{n:11s} {c.index[0].date()}  cagr {((c.iloc[-1]/c.iloc[0])**(1/yrs)-1)*100:6.2f}%  vol {r.std()*np.sqrt(252)*100:5.1f}%  >8% days {len(big):3d}  badticks {bad:2d}  zero-ret days {(r==0).mean()*100:4.1f}%  60d turnover ~Rs {v:8.1f} cr  last {c.iloc[-1]:.2f}")
    if len(big) and len(big) <= 12: print("     ", [(d.date().isoformat(), round(x*100,1)) for d, x in big.items()])
