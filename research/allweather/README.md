# Steady mix — a second strategy beside the monthly stock list (2026-11-13)

Research only — nothing here is part of the app.

**Question.** Which rule, tradable on NSE through Upstox, makes and loses money at different times from the monthly
investment list (15 strongest NIFTY 200 stocks)?

**Data.** Daily candles (split/dividend-adjusted, Yahoo Finance) for NSE ETFs, fetched by
`.github/workflows/research-etf.yml` to the `research-data-etf` branch; the stock list is rebuilt from
`research-data-india` with the rule of `research/backtest/a12_buffer.py`. Glitched rows (the 2019 unit splits of
NIFTYBEES and GOLDBEES, one-day spikes) are removed in `sim.robust`.

**Method.** Decide on the month's first trading day, trade at the next day's close, 0.25 % per round trip.
Tax at FY 2026-27 rates applied to the whole history (equity ETF 20 % / 12.5 %, gold ETF slab rate up to 12 months then
12.5 %, debt and liquid ETFs slab rate; 30 % slab + cess, losses carried forward inside their bucket, tax paid each
April and on selling everything at the end). `a1_mixes.py` compares mixes; `a2_rule.py` tests the chosen one.

**Limits.**
- The liquid ETF's return before 2024 is an assumed yearly overnight rate (`sim.CASH`), not a measured price.
- The long government-bond ETF only trades daily from 2020: seven years, one rate cycle.
- The stock list's own numbers are too high (today's index members only), so the "50/50 with the list" columns show
  how the fall changes, not what to expect.
- 2012–Nov 2026 holds one long dull stretch for gold (2013–2015: −7 %, −10 %, −7 %) and one extreme year (2025: +71 %).

**Results** (`a1_mixes.txt`, `a2_rule.txt`):
- A NIFTY ETF does not diversify the list: monthly correlation 0.69, and −3.5 % on average in the list's worst fifth
  of months (the list itself −5.4 %). Every mix holding the index ETF kept a correlation of 0.43–0.47.
- Gold does: correlation −0.14, +1.7 % on average in those months. Liquid: −0.04, +0.5 %.
- Trend rules (hold a part only above its 200-day average) and "dual momentum" (hold the strongest) traded 2–5 times a
  year, paid more tax and did not fall less than the plain mix; dual momentum made 13.0 % with a 6-month look-back and
  8.2 % with 12 months — too dependent on one setting.
- The long gilt ETF added nothing over liquid in its seven years (gold 50 / gilt 50: 12.5 % a year, worst fall −8.3 %;
  gold 50 / liquid 50: 12.5 %, −7.3 %) and trades about ₹5 crore a day against ₹250–450 crore for the gold and liquid ETFs.
- **Chosen: gold ETF 50 % / liquid ETF 50 %, checked monthly, put back to 50/50 only when a part is 5 points off.**
  2012–Nov 2026: 8.5 % a year (7.4 % after tax), worst fall −7.3 %, worst 12 months −4.3 %, 0.6 rebalances a year.
  2009–2012 13.2 %, 2013–2016 2.4 %, 2017–2020 10.0 %, 2021–2026 11.4 %.
  The band hardly matters (0 / 3 / 5 / 10 / 15 points: 8.3–8.6 %); 5 points is used for few trades.
  Gold share 30 / 40 / 50 / 60 / 70 %: 7.5 / 7.9 / 8.5 / 8.9 / 9.1 % a year with a worst fall of −3.6 / −5.4 / −7.3 / −9.4 / −13.2 %.
- Half in the list, half in this mix, put back every January (before tax): worst fall −13 % against −30 % for the list
  alone; worst 12 months −2 % against −24 %. With a 70/30 split: −20 % and −11 %.
