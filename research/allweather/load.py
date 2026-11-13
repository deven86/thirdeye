"""Loads the ETF and NIFTY 200 daily candles (unpacked from the research-data-etf / research-data-india branches)."""
import os, glob
import numpy as np, pandas as pd

ETF = os.environ.get("ETF_DATA", "/home/claude/rdata/etf")
IND = os.environ.get("INDIA_DATA", "/home/claude/rdata/india")

def one(path):
    df = pd.read_csv(path, parse_dates=["date"]).set_index("date").sort_index()
    return df[~df.index.duplicated()]

def etf(name, kind="adj"):
    return one(f"{ETF}/{kind}/{name}.csv")

def clean(df, limit=0.12):
    """Drops rows whose close jumps more than `limit` in a day and comes straight back (bad ticks),
    and reports what it dropped."""
    c = df["close"]
    r = c.pct_change()
    back = c.shift(-1) / c - 1
    bad = (r.abs() > limit) & (back.abs() > limit) & (np.sign(r) != np.sign(back))
    return df[~bad], int(bad.sum())

def stocks():
    out = {}
    for p in glob.glob(f"{IND}/daily/*.csv"):
        s = os.path.basename(p)[:-4]
        if s in ("NIFTY50", "INDIAVIX", "NIFTY500", "NIFTYMID150"): continue
        df = one(p)
        if len(df) >= 300: out[s] = df
    return out
