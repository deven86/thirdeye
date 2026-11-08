package main

import (
	"math"
	"testing"
	"time"
)

func ip(v int) *int         { return &v }
func fp(v float64) *float64 { return &v }

func TestIndicatorsOnASteadyRise(t *testing.T) {
	var b []bar
	for i := 0; i < 120; i++ {
		c := 100 + float64(i)
		b = append(b, bar{H: c + 1, L: c - 1, C: c})
	}
	p := paramsFrom(b)
	if p.vs20 == nil || *p.vs20 != 1 || p.vs50 == nil || *p.vs50 != 1 {
		t.Fatalf("price should be above both averages")
	}
	if p.rsi == nil || *p.rsi < 99 {
		t.Fatalf("RSI of a straight rise should be ~100, got %v", p.rsi)
	}
	if p.atr == nil || math.Abs(*p.atr-2) > 0.01 {
		t.Fatalf("ATR should be 2, got %v", p.atr)
	}
}

func TestLongTurnsWeakenedThenBroken(t *testing.T) {
	base := WatchBaseline{Timeframe: "1d", Vs20: ip(1), Vs50: ip(1), MACD: ip(1), RSI: fp(60), ATR: fp(10)}
	weak := compareChart(base, chartParams{vs20: ip(-1), vs50: ip(1), macd: ip(-1), rsi: fp(50), atr: fp(10)}, true)
	if s := chartStatus(weak); s != "weakened" {
		t.Fatalf("want weakened, got %s", s)
	}
	broken := compareChart(base, chartParams{vs20: ip(-1), vs50: ip(-1), macd: ip(-1), rsi: fp(35), atr: fp(16)}, true)
	if s := chartStatus(broken); s != "broken" {
		t.Fatalf("want broken, got %s", s)
	}
	tr := WatchTrade{ID: "x", Symbol: "JSWSTEEL", Side: "long"}
	if a := chartAlert(tr, "broken", "weakened", broken, time.Now()); a == nil || !a.Urgent {
		t.Fatalf("broken should alert urgently")
	}
	if a := chartAlert(tr, "weakened", "weakened", weak, time.Now()); a != nil {
		t.Fatalf("same status must not alert again")
	}
	if a := chartAlert(tr, "intact", "weakened", nil, time.Now()); a != nil {
		t.Fatalf("recovery is not alerted by the PC")
	}
}
