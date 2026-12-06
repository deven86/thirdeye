package main

import (
	"strings"
	"testing"
	"time"
)

func ramp(n int, from, step float64) []float64 {
	out := make([]float64, n)
	for i := range out {
		out[i] = from + float64(i)*step
	}
	return out
}

func TestStockTrendNeeds200Days(t *testing.T) {
	if _, _, _, ok := stockTrend(ramp(199, 100, 1)); ok {
		t.Fatal("199 closes must not be judged")
	}
	last, s50, s200, ok := stockTrend(ramp(260, 100, 1))
	if !ok || !(last > s200 && s50 > s200) {
		t.Fatalf("a steady rise is an uptrend: %v %v %v", last, s50, s200)
	}
}

func TestStockAlertOnlyOnChange(t *testing.T) {
	h := WatchHolding{ID: "INE1", Symbol: "ABC", Kind: "stock"}
	now := time.Now()
	yes, no := true, false
	// Up and was up: nothing. First check and up: nothing.
	if stockAlert(h, &yes, 120, 110, 100, now) != nil || stockAlert(h, nil, 120, 110, 100, now) != nil {
		t.Fatal("no alert while in the uptrend")
	}
	// Below the 200-day: watch, once.
	a := stockAlert(h, &yes, 95, 110, 100, now)
	if a == nil || !strings.Contains(a.Title, "watch") || !strings.Contains(a.Body, "below its 200-day average") {
		t.Fatalf("lost uptrend must alert: %+v", a)
	}
	if stockAlert(h, &no, 95, 110, 100, now) != nil {
		t.Fatal("still down: no repeat")
	}
	// 50 below 200 while the price is above: also out of the uptrend.
	if a := stockAlert(h, &yes, 105, 98, 100, now); a == nil || !strings.Contains(a.Body, "50-day") {
		t.Fatalf("50 under 200 must alert: %+v", a)
	}
	// Back up.
	if a := stockAlert(h, &no, 120, 110, 100, now); a == nil || !strings.Contains(a.Title, "back in its uptrend") {
		t.Fatalf("recovery must alert: %+v", a)
	}
}

func TestMarketAlertsSteps(t *testing.T) {
	now := time.Now()
	calm := MarketState{Close: 100, SMA50: 98, SMA200: 95, High: 102}
	if len(marketAlerts(&calm, calm, now)) != 0 || len(marketAlerts(nil, calm, now)) != 0 {
		t.Fatal("a calm market says nothing")
	}
	below50 := MarketState{Close: 97, SMA50: 98, SMA200: 95, High: 102}
	if a := marketAlerts(&calm, below50, now); len(a) != 1 || !strings.Contains(a[0].Title, "50-day") {
		t.Fatalf("50-day step: %+v", a)
	}
	correction := MarketState{Close: 90, SMA50: 98, SMA200: 95, High: 102}
	a := marketAlerts(&below50, correction, now)
	if len(a) != 2 || !strings.Contains(a[0].Title, "10%") || !strings.Contains(a[1].Title, "200-day") {
		t.Fatalf("correction and 200-day: %+v", a)
	}
	bear := MarketState{Close: 80, SMA50: 92, SMA200: 95, High: 102}
	if a := marketAlerts(&correction, bear, now); len(a) != 1 || !a[0].Urgent || !strings.Contains(a[0].Title, "20%") {
		t.Fatalf("bear market is urgent and said once: %+v", a)
	}
	if a := marketAlerts(&bear, bear, now); len(a) != 0 {
		t.Fatalf("no repeat: %+v", a)
	}
	back := MarketState{Close: 97, SMA50: 92, SMA200: 95, High: 102}
	if a := marketAlerts(&bear, back, now); len(a) != 1 || !strings.Contains(a[0].Title, "back above") {
		t.Fatalf("recovery: %+v", a)
	}
}

func TestMarketFromHighAndDepth(t *testing.T) {
	closes := append(ramp(200, 100, 0.5), 160, 120) // high 199.5→ then 160 ... last 120
	m, ok := marketFrom(closes)
	if !ok || m.High < 199 || m.depth() != 2 {
		t.Fatalf("depth from the 12-month high: %+v depth %d", m, m.depth())
	}
}

func TestHoldingTickWaitsForTheClose(t *testing.T) {
	store := &Store{path: t.TempDir() + "/state.json"}
	store.S.HoldingMem = map[string]*HoldingMemory{}
	store.S.Holdings = []WatchHolding{{ID: "nifty", Symbol: "NIFTY 50", ProviderKey: "NSE_INDEX|Nifty 50", Kind: "index"}}
	mon := NewMonitor(store, t.TempDir(), t.TempDir())
	// Wednesday 12 Nov 2026, 14:00 IST: too early. Saturday: never. No Upstox token: nothing is tried.
	for _, at := range []time.Time{
		time.Date(2026, 11, 11, 14, 0, 0, 0, istZone),
		time.Date(2026, 11, 14, 17, 0, 0, 0, istZone),
		time.Date(2026, 11, 11, 16, 0, 0, 0, istZone),
	} {
		if a := mon.holdingTick(t.Context(), at); len(a) != 0 {
			t.Fatalf("%v: %+v", at, a)
		}
	}
	if store.S.HoldingsCheckedOn != "" || !store.S.HoldingsTriedAt.IsZero() {
		t.Fatalf("nothing should have run: %q %v", store.S.HoldingsCheckedOn, store.S.HoldingsTriedAt)
	}
}
