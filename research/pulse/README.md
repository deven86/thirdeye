# Market Pulse test

Does a daily market-mood number (40% breadth, 25% traded rupees in rising shares, 20% NIFTY change, 15% VIX calm) say anything about the following days?

Data: `india-daily.tgz` on branch `research-data-india` (unpack, then `python3 pulse_bt.py <folder>`).
Result: `results.txt`. No predictive value at 5/10/20 days; wider swings after weak days; a small next-day effect after strong days. See docs/DECISIONS.md #93 on the feature branch.

Limits: today's index members only (survivorship), closing prices only (the intraday number is untested), equal-weight forward returns.
