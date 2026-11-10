# India backtest of the code-only parts (2026-11-10)

Research only — nothing here is part of the app.

**What was tested.** Daily candles (split/dividend-adjusted, Yahoo Finance) for 196 of the NIFTY 200 scan list,
2011-01 → 2026-11, sampled every 5 trading days: 127,774 stock-days. `bt.py` ports Third Eye's chart features and the
Hot-trades code score (`FeatureEngine`, `HotScreener`) to Python and has a trade simulator that mirrors `PlanReplay`
(stop checked before targets, gaps fill at the open). Entry = next day's open; costs = 0.25 % of position value per
round trip plus Upstox's fixed charges (₹20 + GST per executed order, ₹20 + GST DP charge per sell day).

**What cannot be tested.** The AI stages (news, events, sector, final verdict): a model cannot be replayed on past
dates without knowing the future.

**Limits.** Today's index members only (survivorship bias: absolute returns are too high; use the numbers to compare
rules, not to forecast). The period was a strong one for Indian shares. Three stocks have unadjusted corporate actions
(rows near one-day moves above 30 % are dropped).

**How to run.** Unpack `india-daily.tgz` from the `research-data-india` branch into `data/`, then
`python3 build.py && python3 panel.py && python3 a1_screen.py && python3 a2_screen2.py` and the other `a*.py`.
`results.txt` holds the output of every script; `t_engine.py` checks the simulator (hand-worked trades and a random walk).

**Main results** (details in `results.txt`):
- The app's code score does not rank winners: top 15 beat the day's average stock by +0.03 % over 10 days (t 0.3).
  12-month price strength (skipping the last month) does: +0.56 % (t 4.4), positive in all three sub-periods.
- Today's plan shape (stop 1.5 ATR, 5-step ladder, ~10 trading days): stopped before TP1 39 %, TP1 43 %, TP2 16 %,
  TP3 6 %, TP4 2 %; average win 0.90R, average loss −0.92R; −0.006R per trade before fixed charges.
- Fixed charges: at ₹200 of risk per trade they cost about 0.5R per trade; at ₹800 about 0.13R.
- Simpler exits beat the ladder: all out at 2R vs the 5-step ladder +0.02R per trade before fixed charges
  (t 2.8–3.2), +0.06 to +0.10R including them.
- Stops: 1 ATR −0.035R, 1.5 ATR +0.028R, 2 ATR +0.057R, 2.5 ATR +0.069R (5-step ladder, 20 days).
- Candle patterns: bullish ones were followed by a rise 51.7 % of the time against a base rate of 52.3 %; patterns that
  "qualified" in one 5-year window scored 50.4 % vs 50.6 % in the next.
- Intraday dips under a support closed back above it 51 % of the time (68 % for dips under half an ATR).
- The scan's "market context" line counts only long-leaning stocks: when 25 % of stocks were above their 50-day
  average it showed 77 % and said "broadly rising" on 90 % of those days.
