package main

import (
	"context"
	"fmt"
	"math"
	"time"
)

// Daily investment check (monitor 0.11). The app sends the investments you hold (Pro mode → Investment list)
// and NIFTY 50. Every trading day after the close the PC checks each stock's uptrend — the same test the
// monthly list uses: price above the 200-day average and the 50-day above the 200-day — and how far NIFTY is
// below its 12-month high and its averages, and alerts when something changes. The app shows the same check
// and leaves these notifications to the PC while the PC is online.

// WatchHolding is one investment (kind "stock") or NIFTY 50 (kind "index").
type WatchHolding struct {
	ID          string `json:"id"`
	Symbol      string `json:"symbol"`
	ProviderKey string `json:"providerKey"`
	Kind        string `json:"kind"`
}

// HoldingMemory is the state at the last daily check.
type HoldingMemory struct {
	Up     *bool        `json:"up,omitempty"`
	Market *MarketState `json:"market,omitempty"`
}

// MarketState is NIFTY at one daily close.
type MarketState struct {
	Close  float64 `json:"close"`
	SMA50  float64 `json:"sma50,omitempty"`
	SMA200 float64 `json:"sma200,omitempty"`
	High   float64 `json:"high"`
}

func (m MarketState) below50() bool  { return m.SMA50 > 0 && m.Close < m.SMA50 }
func (m MarketState) below200() bool { return m.SMA200 > 0 && m.Close < m.SMA200 }

func (m MarketState) drawdown() float64 {
	if m.High <= 0 {
		return 0
	}
	return math.Max(0, (1-m.Close/m.High)*100)
}

// depth: 0 = less than 10 % below the high, 1 = a correction (10 %+), 2 = a bear market (20 %+).
func (m MarketState) depth() int {
	d := m.drawdown()
	switch {
	case d >= 20:
		return 2
	case d >= 10:
		return 1
	}
	return 0
}

func (m MarketState) line() string {
	s := fmt.Sprintf("NIFTY %s · %.1f%% below its 12-month high", money(m.Close, "INR"), m.drawdown())
	if m.SMA200 > 0 {
		if m.below200() {
			s += " · below its 200-day average"
		} else {
			s += " · above its 200-day average"
		}
	}
	return s
}

const holdingCheckMinute = 15*60 + 50 // 15:50 IST, after the closing auction

// stockTrend is the list's uptrend test on daily closes (oldest first).
func stockTrend(closes []float64) (last, s50, s200 float64, ok bool) {
	if len(closes) < 200 {
		return 0, 0, 0, false
	}
	s50, ok50 := smaLast(closes, 50)
	s200, ok200 := smaLast(closes, 200)
	if !ok50 || !ok200 {
		return 0, 0, 0, false
	}
	return closes[len(closes)-1], s50, s200, true
}

func marketFrom(closes []float64) (MarketState, bool) {
	if len(closes) < 50 {
		return MarketState{}, false
	}
	m := MarketState{Close: closes[len(closes)-1]}
	m.SMA50, _ = smaLast(closes, 50)
	m.SMA200, _ = smaLast(closes, 200)
	from := len(closes) - 252
	if from < 0 {
		from = 0
	}
	for _, c := range closes[from:] {
		m.High = math.Max(m.High, c)
	}
	return m, true
}

// stockAlert: a held investment changed state. old nil = first check: only a lost uptrend is worth a word.
func stockAlert(h WatchHolding, old *bool, last, s50, s200 float64, now time.Time) *Alert {
	up := last > s200 && s50 > s200
	switch {
	case !up && (old == nil || *old):
		why := fmt.Sprintf("closed at %s, below its 200-day average %s", money(last, "INR"), money(s200, "INR"))
		if last > s200 {
			why = fmt.Sprintf("its 50-day average %s fell below the 200-day %s", money(s50, "INR"), money(s200, "INR"))
		}
		return &Alert{ID: newID(), Symbol: h.Symbol, Kind: "investment", At: now, Price: last,
			Title: fmt.Sprintf("👀 %s · out of its uptrend — watch", h.Symbol),
			Body: fmt.Sprintf("%s %s. Nothing to do today: keep it until the monthly review and sell it then if it is still out of "+
				"its uptrend. In the 15-year test, selling at once cost about 4 points a year.", h.Symbol, why)}
	case up && old != nil && !*old:
		return &Alert{ID: newID(), Symbol: h.Symbol, Kind: "investment", At: now, Price: last,
			Title: fmt.Sprintf("📈 %s · back in its uptrend", h.Symbol),
			Body: fmt.Sprintf("%s is back above its 200-day average with the 50-day above the 200-day. If you still hold it, it is a HOLD again; "+
				"if you sold it, wait for the monthly list.", h.Symbol)}
	}
	return nil
}

// marketAlerts: only worsening steps and the recovery above the 200-day average are announced.
func marketAlerts(old *MarketState, m MarketState, now time.Time) []Alert {
	var out []Alert
	add := func(title, body string, urgent bool) {
		out = append(out, Alert{ID: newID(), Symbol: "NIFTY 50", Kind: "market", Title: title, Body: body, Urgent: urgent,
			Price: m.Close, At: now})
	}
	oldDepth, was50, was200 := 0, false, false
	if old != nil {
		oldDepth, was50, was200 = old.depth(), old.below50(), old.below200()
	}
	if d := m.depth(); d > oldDepth {
		if d == 2 {
			add("🔻 NIFTY is 20% below its high", m.line()+". This is bear-market territory. Do not sell in a panic: investments "+
				"are decided at the monthly review, and swing trades keep their stops where they are.", true)
		} else {
			add("⚠️ NIFTY is 10% below its high", m.line()+". A correction. No action needed: the monthly review and the "+
				"swing-trade stops do the work. (Pausing BUYs on this signal did worse in the 15-year test.)", false)
		}
	}
	switch {
	case m.below200() && !was200:
		add("⚠️ NIFTY closed below its 200-day average", m.line()+". The long-term trend of the market has turned; new swing "+
			"trades get half size in Pro mode. The tested rule keeps buying the list every month. Pausing new BUYs while NIFTY is "+
			"below this average is the cautious choice: in the 15-year test it cost about 3 points a year and made the worst fall "+
			"smaller (about 25% against 31%).", false)
	case !m.below200() && was200:
		add("✅ NIFTY is back above its 200-day average", m.line()+". The market's long-term trend is up again.", false)
	case m.below50() && !was50 && !m.below200():
		add("NIFTY closed below its 50-day average", m.line()+". A weaker market: Pro mode now halves the size of new trades. "+
			"No action needed on investments.", false)
	}
	return out
}

// holdingTick runs the daily check once per trading day after 15:50 IST (failed reads are retried every 30 minutes).
func (m *Monitor) holdingTick(ctx context.Context, now time.Time) []Alert {
	ist := now.In(istZone)
	if wd := ist.Weekday(); wd == time.Saturday || wd == time.Sunday || ist.Hour()*60+ist.Minute() < holdingCheckMinute {
		return nil
	}
	day := ist.Format("2006-01-02")
	st := m.store
	st.Lock()
	if len(st.S.Holdings) == 0 || st.S.HoldingsCheckedOn == day || now.Sub(st.S.HoldingsTriedAt) < 30*time.Minute {
		st.Unlock()
		return nil
	}
	upstoxToken := st.Secret("upstoxToken")
	if upstoxToken != "" && !st.S.UpstoxIssued.IsZero() && now.After(upstoxExpiry(st.S.UpstoxIssued)) {
		upstoxToken = ""
	}
	if upstoxToken == "" {
		st.Unlock()
		return nil // the 09:00 summary already asks for a fresh Upstox login
	}
	st.S.HoldingsTriedAt = now
	holdings := append([]WatchHolding(nil), st.S.Holdings...)
	st.Unlock()

	var alerts []Alert
	failed := 0
	for _, h := range holdings {
		cctx, cancel := context.WithTimeout(ctx, 30*time.Second)
		bars, err := fetchDaily(cctx, WatchTrade{Provider: "upstox", ProviderKey: h.ProviderKey}, upstoxToken, "", now)
		cancel()
		closes := make([]float64, 0, len(bars))
		for _, b := range bars {
			if b.C > 0 {
				closes = append(closes, b.C)
			}
		}
		st.Lock()
		mem := st.S.HoldingMem[h.ID]
		if mem == nil {
			mem = &HoldingMemory{}
			st.S.HoldingMem[h.ID] = mem
		}
		switch {
		case err != nil:
			failed++
		case h.Kind == "index":
			if ms, ok := marketFrom(closes); ok {
				alerts = append(alerts, marketAlerts(mem.Market, ms, now)...)
				mem.Market = &ms
			} else {
				failed++
			}
		default:
			if last, s50, s200, ok := stockTrend(closes); ok {
				if a := stockAlert(h, mem.Up, last, s50, s200, now); a != nil {
					alerts = append(alerts, *a)
				}
				up := last > s200 && s50 > s200
				mem.Up = &up
			} // fewer than 200 days of prices: nothing to judge, not a failure
		}
		st.Unlock()
	}
	st.Lock()
	if failed < len(holdings) {
		st.S.HoldingsCheckedOn = day
	}
	st.Unlock()
	return alerts
}
