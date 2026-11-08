package main

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"net/url"
	"strconv"
	"strings"
	"time"
)

// The PC half of the trade watch: every few hours while the market is open, re-reads the daily chart of each
// open swing/positional trade and compares it with the chart at entry (the baseline the app sends). It uses
// the same indicators, weights and thresholds as the app's TradeWatch (price vs 20/50-bar averages, MACD vs
// signal, RSI, ATR); key support/resistance breaks are already covered by the trade's Levels. Swing structure
// and the overall lean are left to the app. It only notifies when the trade turns weakened or broken.

// WatchBaseline is the trade's daily chart when it was opened (from the app's trade watch).
type WatchBaseline struct {
	Timeframe string   `json:"timeframe"` // "1d" — the PC only checks daily-chart trades
	Vs20      *int     `json:"vs20,omitempty"`
	Vs50      *int     `json:"vs50,omitempty"`
	MACD      *int     `json:"macd,omitempty"`
	RSI       *float64 `json:"rsi,omitempty"`
	ATR       *float64 `json:"atr,omitempty"`
}

type chartParams struct {
	vs20, vs50, macd *int
	rsi, atr         *float64
	price            float64
}

type chartChange struct {
	title, before, now, advice string
	adverse, favourable        bool
	weight                     int
}

const chartEvery = 3 * time.Hour

type bar struct{ H, L, C float64 }

// --- indicators (same definitions as the app's Indicators.swift) ---

func smaLast(c []float64, n int) (float64, bool) {
	if len(c) < n || n <= 0 {
		return 0, false
	}
	s := 0.0
	for _, v := range c[len(c)-n:] {
		s += v
	}
	return s / float64(n), true
}

func emaSeeded(v []float64, period, seedEnd int) []float64 {
	out := make([]float64, len(v))
	for i := range out {
		out[i] = math.NaN()
	}
	if period <= 0 || seedEnd < period-1 || seedEnd >= len(v) {
		return out
	}
	k := 2.0 / float64(period+1)
	prev := 0.0
	for _, x := range v[seedEnd-period+1 : seedEnd+1] {
		prev += x
	}
	prev /= float64(period)
	out[seedEnd] = prev
	for i := seedEnd + 1; i < len(v); i++ {
		prev = v[i]*k + prev*(1-k)
		out[i] = prev
	}
	return out
}

// macdHist is the last MACD histogram (line − signal) with TA-Lib seeding.
func macdHist(c []float64) (float64, bool) {
	const fast, slow, signal = 12, 26, 9
	start := slow - 1
	if len(c) <= start+signal {
		return 0, false
	}
	f, s := emaSeeded(c, fast, start), emaSeeded(c, slow, start)
	line := make([]float64, 0, len(c)-start)
	for i := start; i < len(c); i++ {
		line = append(line, f[i]-s[i])
	}
	sig := emaSeeded(line, signal, signal-1)
	h := line[len(line)-1] - sig[len(sig)-1]
	return h, !math.IsNaN(h)
}

func rsiLast(c []float64, period int) (float64, bool) {
	if len(c) <= period {
		return 0, false
	}
	gain, loss := 0.0, 0.0
	for i := 1; i <= period; i++ {
		d := c[i] - c[i-1]
		if d >= 0 {
			gain += d
		} else {
			loss -= d
		}
	}
	ag, al := gain/float64(period), loss/float64(period)
	for i := period + 1; i < len(c); i++ {
		d := c[i] - c[i-1]
		ag = (ag*float64(period-1) + math.Max(d, 0)) / float64(period)
		al = (al*float64(period-1) + math.Max(-d, 0)) / float64(period)
	}
	if al == 0 {
		if ag == 0 {
			return 50, true
		}
		return 100, true
	}
	return 100 - 100/(1+ag/al), true
}

func atrLast(b []bar, period int) (float64, bool) {
	if len(b) <= period {
		return 0, false
	}
	tr := make([]float64, 0, len(b)-1)
	for i := 1; i < len(b); i++ {
		pc := b[i-1].C
		tr = append(tr, math.Max(b[i].H-b[i].L, math.Max(math.Abs(b[i].H-pc), math.Abs(b[i].L-pc))))
	}
	prev := 0.0
	for _, x := range tr[:period] {
		prev += x
	}
	prev /= float64(period)
	for _, x := range tr[period:] {
		prev = (prev*float64(period-1) + x) / float64(period)
	}
	return prev, true
}

func paramsFrom(b []bar) chartParams {
	closes := make([]float64, len(b))
	for i, x := range b {
		closes[i] = x.C
	}
	p := chartParams{}
	if len(b) == 0 {
		return p
	}
	p.price = closes[len(closes)-1]
	sign := func(above bool) *int {
		v := -1
		if above {
			v = 1
		}
		return &v
	}
	if s, ok := smaLast(closes, 20); ok {
		p.vs20 = sign(p.price > s)
	}
	if s, ok := smaLast(closes, 50); ok {
		p.vs50 = sign(p.price > s)
	}
	if h, ok := macdHist(closes); ok {
		p.macd = sign(h > 0)
	}
	if r, ok := rsiLast(closes, 14); ok {
		p.rsi = &r
	}
	if a, ok := atrLast(b, 14); ok {
		p.atr = &a
	}
	return p
}

// --- comparison (mirrors TradeWatch.compare / status in the app) ---

func compareChart(base WatchBaseline, now chartParams, long bool) []chartChange {
	dir := 1
	if !long {
		dir = -1
	}
	side := func(v int) string {
		if v == 1 {
			return "above"
		}
		return "below"
	}
	var out []chartChange
	flip := func(title string, before, n *int, against, with int, adviceAgainst, adviceWith string) {
		if before == nil || n == nil || *before == *n {
			return
		}
		if *n == -dir {
			out = append(out, chartChange{title: title, before: side(*before), now: side(*n), adverse: true, weight: against, advice: adviceAgainst})
		} else if *n == dir {
			out = append(out, chartChange{title: title, before: side(*before), now: side(*n), favourable: true, weight: with, advice: adviceWith})
		}
	}
	flip("Price vs 50-bar average", base.Vs50, now.vs50, 2, 1,
		"The medium trend turned against the trade. Tighten the stop; don't add.", "The medium trend now supports the trade.")
	flip("Price vs 20-bar average", base.Vs20, now.vs20, 1, 1,
		"Short-term momentum faded. Normal in a pullback — watch the stop.", "Short-term trend is back in the trade's favour.")
	flip("MACD vs signal", base.MACD, now.macd, 1, 1, "Momentum crossed against the trade.", "Momentum crossed in the trade's favour.")
	if base.RSI != nil && now.rsi != nil {
		br, nr := *base.RSI, *now.rsi
		weak := (long && nr < 40 && br >= 45) || (!long && nr > 60 && br <= 55)
		if weak {
			out = append(out, chartChange{title: "Momentum weakened", before: fmt.Sprintf("RSI %.0f", br), now: fmt.Sprintf("RSI %.0f", nr),
				adverse: true, weight: 1, advice: "Don't add."})
		}
	}
	if base.ATR != nil && now.atr != nil && *base.ATR > 0 && *now.atr / *base.ATR >= 1.5 {
		out = append(out, chartChange{title: "Volatility jumped", before: ftoa(*base.ATR), now: ftoa(*now.atr), adverse: true, weight: 1,
			advice: "Swings are bigger than when you planned; a normal wiggle may now reach the stop."})
	}
	return out
}

func chartStatus(changes []chartChange) string {
	against, favour := 0, 0
	for _, c := range changes {
		if c.adverse {
			against += c.weight
			if c.weight >= 3 {
				return "broken"
			}
		} else if c.favourable {
			favour += c.weight
		}
	}
	switch {
	case against >= 5:
		return "broken"
	case against >= 2 && against > favour:
		return "weakened"
	case favour >= 2 && against <= 1:
		return "strengthened"
	}
	return "intact"
}

// chartAlert builds the notification when the trade turned weakened/broken; nil otherwise.
func chartAlert(t WatchTrade, status, previous string, changes []chartChange, now time.Time) *Alert {
	if status == previous || (status != "weakened" && status != "broken") {
		return nil
	}
	icon, word := "⚠️", "weakened"
	if status == "broken" {
		icon, word = "⛔", "broken"
	}
	var lines []string
	for _, c := range changes {
		if c.adverse && len(lines) < 2 {
			lines = append(lines, fmt.Sprintf("%s: %s → %s. %s", c.title, c.before, c.now, c.advice))
		}
	}
	lines = append(lines, "Open Third Eye for the AI re-check.")
	return &Alert{ID: newID(), TradeID: t.ID, Symbol: t.Symbol, Kind: "watch",
		Title: fmt.Sprintf("%s %s · trade %s (daily chart, PC)", icon, t.Symbol, word),
		Body:  strings.Join(lines, "\n"), Urgent: status == "broken", At: now}
}

// --- daily candles ---

func fetchDaily(ctx context.Context, t WatchTrade, upstoxToken, twelveKey string, now time.Time) ([]bar, error) {
	switch t.Provider {
	case "binance":
		body, status, err := getJSON(ctx, binanceBase+"/klines?symbol="+url.QueryEscape(t.ProviderKey)+"&interval=1d&limit=200", nil)
		if err != nil {
			return nil, err
		}
		if status != 200 {
			return nil, fmt.Errorf("Binance HTTP %d", status)
		}
		var rows [][]any
		if err := json.Unmarshal(body, &rows); err != nil {
			return nil, err
		}
		out := make([]bar, 0, len(rows))
		for _, r := range rows {
			if len(r) >= 5 {
				out = append(out, bar{H: anyNum(r[2]), L: anyNum(r[3]), C: anyNum(r[4])})
			}
		}
		return out, nil
	case "twelveData":
		if twelveKey == "" {
			return nil, ErrNoKey
		}
		body, status, err := getJSON(ctx, twelveBase+"/time_series?interval=1day&outputsize=200&symbol="+url.QueryEscape(t.ProviderKey),
			map[string]string{"Authorization": "apikey " + twelveKey})
		if err != nil {
			return nil, err
		}
		if status != 200 {
			return nil, fmt.Errorf("Twelve Data HTTP %d", status)
		}
		var resp struct {
			Values []struct{ High, Low, Close string } `json:"values"`
		}
		if err := json.Unmarshal(body, &resp); err != nil {
			return nil, err
		}
		out := make([]bar, 0, len(resp.Values))
		for i := len(resp.Values) - 1; i >= 0; i-- { // newest first → oldest first
			v := resp.Values[i]
			out = append(out, bar{H: anyNum(v.High), L: anyNum(v.Low), C: anyNum(v.Close)})
		}
		return out, nil
	case "upstox":
		if upstoxToken == "" {
			return nil, ErrLoginNeeded
		}
		key := strings.ReplaceAll(url.PathEscape(t.ProviderKey), "|", "%7C")
		h := map[string]string{"Authorization": "Bearer " + upstoxToken}
		ist := now.In(istZone)
		hist := fmt.Sprintf("%s/v3/historical-candle/%s/days/1/%s/%s", upstoxBase, key,
			ist.Format("2006-01-02"), ist.AddDate(0, -10, 0).Format("2006-01-02"))
		past, err := upstoxCandles(ctx, hist, h)
		if err != nil {
			return nil, err
		}
		today, _ := upstoxCandles(ctx, fmt.Sprintf("%s/v3/historical-candle/intraday/%s/days/1", upstoxBase, key), h)
		return append(past, today...), nil
	}
	return nil, fmt.Errorf("unknown provider %s", t.Provider)
}

// upstoxCandles: {"status":"success","data":{"candles":[[ts,o,h,l,c,v,oi],…]}} newest first.
func upstoxCandles(ctx context.Context, u string, h map[string]string) ([]bar, error) {
	body, status, err := getJSON(ctx, u, h)
	if err != nil {
		return nil, err
	}
	if status == 401 {
		return nil, ErrLoginNeeded
	}
	if status != 200 {
		return nil, fmt.Errorf("Upstox HTTP %d: %s", status, snippet(body))
	}
	var resp struct {
		Data struct {
			Candles [][]any `json:"candles"`
		} `json:"data"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, err
	}
	out := make([]bar, 0, len(resp.Data.Candles))
	for i := len(resp.Data.Candles) - 1; i >= 0; i-- {
		r := resp.Data.Candles[i]
		if len(r) >= 5 {
			out = append(out, bar{H: anyNum(r[2]), L: anyNum(r[3]), C: anyNum(r[4])})
		}
	}
	return out, nil
}

func anyNum(v any) float64 {
	switch x := v.(type) {
	case float64:
		return x
	case string:
		f, _ := strconv.ParseFloat(x, 64)
		return f
	}
	return 0
}

// chartTick runs the daily-chart check for open trades that are due (at most 4 per minute tick).
func (m *Monitor) chartTick(ctx context.Context, now time.Time) []Alert {
	st := m.store
	st.Lock()
	var due []WatchTrade
	for _, t := range st.S.Watch {
		if t.Status != "open" || t.Baseline == nil || t.Baseline.Timeframe != "1d" || !MarketOpen(t, now) {
			continue
		}
		if mem := st.S.Memory[t.ID]; mem != nil && now.Sub(mem.ChartAt) < chartEvery {
			continue
		}
		due = append(due, t)
		if len(due) == 4 {
			break
		}
	}
	upstoxToken, twelveKey := st.Secret("upstoxToken"), st.Secret("twelveDataKey")
	if upstoxToken != "" && !st.S.UpstoxIssued.IsZero() && now.After(upstoxExpiry(st.S.UpstoxIssued)) {
		upstoxToken = ""
	}
	st.Unlock()

	var alerts []Alert
	for _, t := range due {
		cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
		bars, err := fetchDaily(cctx, t, upstoxToken, twelveKey, now)
		cancel()
		st.Lock()
		mem := st.S.Memory[t.ID]
		if mem == nil {
			mem = &Memory{}
			st.S.Memory[t.ID] = mem
		}
		mem.ChartAt = now // also on error, so a failing source is retried in 3 hours, not every minute
		if err == nil && len(bars) >= 60 {
			changes := compareChart(*t.Baseline, paramsFrom(bars), t.Long())
			status := chartStatus(changes)
			if a := chartAlert(t, status, mem.ChartStatus, changes, now); a != nil {
				alerts = append(alerts, *a)
			}
			mem.ChartStatus = status
		}
		st.Unlock()
	}
	return alerts
}
