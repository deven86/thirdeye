import Foundation
import Testing
@testable import ThirdEye

private let trent = Instrument(id: "NSE_EQ|INE849A01020", provider: .upstox, symbol: "TRENT", name: "Trent", exchange: "NSE",
                               segment: "NSE_EQ", kind: .equity, currency: "INR")
private let btc = Instrument(id: "binance:BTCUSDT", provider: .binance, symbol: "BTC/USDT", name: "BTC", exchange: "Binance",
                             segment: "CRYPTO", kind: .crypto, currency: "USDT")

/// 09:15 IST on 2 Nov 2026 (a Monday) — a trading morning.
private let base = Date(timeIntervalSince1970: 1_793_591_100)

private func bar(_ i: Int, _ o: Double, _ h: Double, _ l: Double, _ c: Double, v: Double = 1_000) -> Candle {
    Candle(time: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 86_400), open: o, high: h, low: l, close: c, volume: v)
}

/// A steady climb: every close a little above the last.
private func rising(_ n: Int, start: Double = 100, step: Double = 0.4) -> [Candle] {
    (0..<n).map { i in
        let c = start + Double(i) * step
        return bar(i, c - 0.2, c + 0.5, c - 0.6, c)
    }
}

private func stage(_ n: Int, _ score: Int, confidence: Double = 0.6, status: StageStatus = .done, cost: Double = 0.01,
                   extra: [String: String] = [:]) -> StageResult {
    StageResult(stage: n, name: "S\(n)", status: status, score: score, direction: "neutral", confidence: confidence,
                summary: "run \(score)", reasons: [], sources: [], warnings: [], provider: .anthropic, model: "m",
                usedWebSearch: true, usage: AIUsage(), costUSD: cost, rawOutput: "", extra: extra)
}

private func proposal(stop: Double = 95, days: Int = 20) -> TradePlanner.Proposal {
    .init(side: "long", entryLow: 99.5, entryHigh: 100.5, stopLoss: stop, holdingDays: days, invalidation: "", rationale: "")
}

private func trade(_ instrument: Instrument = trent, tps: [TakeProfit], entry: Double = 100, stop: Double = 95, quantity: Double = 10,
                   now: Date = base) -> Trade {
    var t = Trade(instrument: instrument, mode: .real, side: "long", status: .open, plannedEntryLow: entry - 0.5, plannedEntryHigh: entry + 0.5,
                  stopLoss: stop, initialStop: stop, takeProfits: tps, plannedQuantity: quantity, badge: .swing,
                  completeBy: now.addingTimeInterval(56 * 86_400))
    t.fills.append(Fill(kind: .entry, date: now.addingTimeInterval(-5 * 86_400), price: entry, quantity: quantity))
    return t
}

private let single = [TakeProfit(stage: 1, price: 110, rMultiple: 2, bookPercent: 100, then: "")]
private let classic = (1...3).map { TakeProfit(stage: $0, price: 100 + 5 * Double($0), rMultiple: Double($0), bookPercent: 30, then: "") }

@Suite("Pro mode switch")
struct ProFlagsTests {
    @Test func offByDefaultAndEveryPartFollowsTheMainSwitch() {
        let suite = "pro-flags-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        #expect(ProFlags.stored(d) == .off)
        #expect(!ProFlags.off.any)
        d.set(true, forKey: ProFlags.Key.mode)
        #expect(ProFlags.stored(d) == .all, "turning Pro on switches every part on")
        d.set(false, forKey: ProFlags.Key.ranking)
        d.set(ProLadder.halfTrail.rawValue, forKey: ProFlags.Key.ladder)
        let flags = ProFlags.stored(d)
        #expect(!flags.ranking && flags.charges && flags.ladder == .halfTrail)
        d.set(false, forKey: ProFlags.Key.mode)
        #expect(ProFlags.stored(d) == .off, "the main switch wins")
    }

    @MainActor
    @Test func settingsAgreeWithTheStoredFlags() {
        let suite = "pro-settings-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let s = AppSettings(defaults: d)
        #expect(!s.proMode && s.pro == .off)
        s.proMode = true
        s.proShadow = false
        #expect(s.pro.plan && !s.pro.shadow && s.pro.ladder == .single)
        #expect(ProFlags.stored(d) == s.pro)
        #expect(AppSettings(defaults: d).pro == s.pro, "saved and read back")
    }

    @Test func savedFlagsSurviveMissingKeys() throws {
        let decoded = try JSONDecoder().decode(ProFlags.self, from: Data(#"{"charges":true}"#.utf8))
        #expect(decoded.charges && !decoded.plan && decoded.ladder == .single)
        let round = try JSONDecoder().decode(ProFlags.self, from: JSONEncoder().encode(ProFlags.all))
        #expect(round == .all)
    }
}

@Suite("Pro charges")
struct ChargesTests {
    @Test func oneDeliveryBuyOrder() {
        let l = Charges.order(value: 10_000, isBuy: true)
        #expect(l.brokerage == 20 && l.dp == 0)
        #expect(abs(l.stt - 10) < 1e-9 && abs(l.stamp - 1.5) < 1e-9)
        #expect(abs(l.total - 35.47406) < 1e-4, "20 + 10 STT + 0.307 exchange + 1.5 stamp + 0.01 SEBI + 18% GST on 20.317")
    }

    @Test func roundTripIsTheFixedPartPlusAShareOfTheValue() {
        let r = Charges.Rates.upstox
        #expect(abs(r.fixedRoundTrip - 70.8) < 1e-9, "two orders and one DP charge, with GST")
        let value = 4_300.0 * 6
        let total = Charges.roundTrip(trent, entry: 4_300, exit: 4_300, quantity: 6)
        #expect(abs(total - (r.fixedRoundTrip + r.percentRoundTrip * value)) < 1e-6)
        let five = Charges.roundTrip(trent, entry: 4_300, exit: 4_300, quantity: 6, sells: 5)
        #expect(abs((five - total) - 4 * 47.2) < 1e-6, "each extra selling day adds an order and a DP charge")
    }

    @Test func smallPositionIsFlaggedAndTheMinimumBringsItUnderTheLimit() throws {
        // ₹4,300 share, stop 5% away: 2 shares risk ₹430 and cost about ₹90.
        let small = try #require(Charges.plan(trent, entry: 4_300, stop: 4_085, target: 4_730, quantity: 2))
        #expect(small.tooHigh && small.shareOfRisk > 0.2)
        #expect(small.netAtStop < -small.riskMoney, "the loss at the stop includes the charges")
        let q = try #require(small.minimumQuantity)
        let enough = try #require(Charges.plan(trent, entry: 4_300, stop: 4_085, target: 4_730, quantity: q))
        #expect(!enough.tooHigh)
        #expect(q >= 3 && q <= 5, "about ₹13,400 at a 5% stop")
        // A stop so close that the percentage charges alone pass 15% of the risk: no size helps.
        let tight = try #require(Charges.plan(trent, entry: 4_300, stop: 4_250, target: nil, quantity: 100))
        #expect(tight.minimumValue == nil && tight.tooHigh)
    }

    @Test func otherMarketsUseTheTypicalPercentage() throws {
        let c = try #require(Charges.plan(btc, entry: 100, stop: 95, target: 110, quantity: 3))
        #expect(!c.exact && c.minimumValue == nil)
        #expect(abs(c.chargesAtStop - PlanReplay.roundTripCostPct(btc) / 100 * 300) < 1e-9)
    }

    @Test func deliveryPaysDPOnceADayAndSameDayTradesAreTaxedAsIntraday() {
        var t = trade(tps: classic)
        let buy = t.fills[0]
        let sell1 = Fill(kind: .exit, date: base, price: 105, quantity: 4)
        let sell2 = Fill(kind: .exit, date: base.addingTimeInterval(1800), price: 106, quantity: 3)
        t.fills += [sell1, sell2]
        let fees = Charges.fees(for: t)
        #expect(fees.count == 3)
        let first = fees[sell1.id] ?? 0, second = fees[sell2.id] ?? 0
        #expect(first - second > 20, "only the first sell of the day carries the ₹20 + GST DP charge")
        #expect(abs((fees[buy.id] ?? 0) - Charges.order(value: 1_000, isBuy: true).total) < 0.01)

        // One order filled in two pieces seconds apart pays brokerage once.
        var split = trade(tps: classic)
        let piece1 = Fill(kind: .exit, date: base, price: 105, quantity: 2)
        let piece2 = Fill(kind: .exit, date: base.addingTimeInterval(10), price: 105, quantity: 2)
        split.fills += [piece1, piece2]
        #expect((Charges.fees(for: split)[piece2.id] ?? 9) < 1)

        // Bought and sold on one day: no DP charge, STT only on the sell at the intraday rate.
        var day = trade(tps: classic)
        day.fills[0].date = base
        let out = Fill(kind: .exit, date: base.addingTimeInterval(3600), price: 101, quantity: 10)
        day.fills.append(out)
        let same = Charges.fees(for: day)
        let expected = Charges.order(value: 1_010, isBuy: false, sameDay: true).total
        #expect(abs((same[out.id] ?? 0) - expected) < 0.01)
        #expect(Charges.fees(for: trade(btc, tps: classic)).isEmpty, "only Indian cash shares have a price list")
    }

    @Test func estimatesFillOnlyEmptyFeesAndGoAwayWhenSwitchedOff() throws {
        var t = trade(tps: classic)
        t.fills.append(Fill(kind: .exit, date: base, price: 105, quantity: 4, fees: 55))   // typed from the contract note
        let on = try #require(Charges.applyEstimates(to: t, on: true))
        #expect(on.fills[0].fees > 20 && on.fills[0].feesAuto == true)
        #expect(on.fills[1].fees == 55 && on.fills[1].feesAuto == nil, "typed fees are never touched")
        #expect(Charges.applyEstimates(to: on, on: true) == nil, "nothing more to do")
        let off = try #require(Charges.applyEstimates(to: on, on: false))
        #expect(off.fills[0].fees == 0 && off.fills[0].feesAuto == nil && off.fills[1].fees == 55)
        #expect(Charges.applyEstimates(to: t, on: false) == nil, "Pro off leaves an untouched trade alone")
        #expect(Charges.applyEstimates(to: trade(btc, tps: classic), on: true) == nil)
    }
}

@Suite("Pro plan shape")
struct ProPlanTests {
    @Test func classicPlanIsUnchangedByTheNewParameters() {
        let a = TradePlanner.build(proposal(), lastPrice: 100, atr: 2, tick: 0.05, now: base)
        #expect(a.takeProfits.count == 5 && a.notes == nil && a.stopLoss == 95)
        #expect(a.badge == HoldingBadge.from(days: 20))
        #expect(ProPlan.shape(a.takeProfits) == nil)
        let three = TradePlanner.build(proposal(), lastPrice: 100, atr: 2, tick: 0.05, stages: 3, now: base)
        #expect(three.takeProfits.count == 3 && ProPlan.shape(three.takeProfits) == nil)
    }

    @Test func oneTargetAtTwiceTheRisk() {
        let p = TradePlanner.build(proposal(), lastPrice: 100, atr: 2, tick: 0.05, stages: 1, now: base,
                                   minStopATR: ProPlan.minStopATR, badge: .swing)
        #expect(p.takeProfits.count == 1)
        #expect(p.takeProfits[0].bookPercent == 100 && p.takeProfits[0].rMultiple == 2)
        #expect(abs((p.takeProfits[0].price ?? 0) - 110) < 1e-9)
        #expect(p.issues.isEmpty && p.notes == nil, "a 2.5-ATR stop is left alone")
        #expect(p.badge == .swing)
        #expect(ProPlan.shape(p.takeProfits) == .single)
        let half = TradePlanner.build(proposal(), lastPrice: 100, atr: 2, tick: 0.05, stages: 2, now: base)
        #expect(half.takeProfits.map(\.bookPercent) == [50, 50] && half.takeProfits[1].price == nil)
        #expect(ProPlan.shape(half.takeProfits) == .halfTrail)
    }

    @Test func aStopInsideTheNoiseIsMovedOutToOneAndAHalfATR() {
        // Stop 1 point from the entry with an ATR of 2 = 0.5 ATR.
        let p = TradePlanner.build(proposal(stop: 99), lastPrice: 100, atr: 2, tick: 0.05, stages: 1, now: base,
                                   minStopATR: ProPlan.minStopATR)
        #expect(abs(p.stopLoss - 97) < 1e-9 && abs(p.riskPerUnit - 3) < 1e-9)
        #expect(abs((p.takeProfits[0].price ?? 0) - 106) < 1e-9, "the target follows the wider stop")
        #expect(p.notes?.first?.hasPrefix("Stop moved") == true)
        #expect(p.issues.isEmpty)
        // A stop on the wrong side is still an error, not something to "widen".
        let wrong = TradePlanner.build(proposal(stop: 100.2), lastPrice: 100, atr: 2, tick: 0.05, stages: 1, now: base,
                                       minStopATR: ProPlan.minStopATR)
        #expect(!wrong.issues.isEmpty && wrong.notes == nil)
    }

    @Test func timeLimitAndWhereItApplies() {
        #expect(ProPlan.holdingDays(ai: 12, profile: .swing) == 56)
        #expect(ProPlan.holdingDays(ai: 500, profile: .positional) == HoldingProfile.positional.maxHoldingDays)
        #expect(ProPlan.badge(profile: .swing, days: 56) == .swing, "the PC keeps watching it as a swing trade")
        #expect(ProPlan.applies(to: .swing) && ProPlan.applies(to: .positional))
        #expect(!ProPlan.applies(to: .scalpIntraday) && !ProPlan.applies(to: .longTerm))
    }

    @Test func onlyAnEventInTheNextTwoWeeksBlocksALongPlan() {
        let plan = TradePlanner.build(proposal(days: 56), lastPrice: 100, atr: 2, tick: 0.05, stages: 1, now: base)
        var stages = (1...10).map { stage($0, 75) }
        stages[1] = stage(2, 75, extra: ["next_major_event_days": "30"])
        let classic = Scoring.evaluate(stages: stages, plan: plan, lastCandleAge: 60, profile: .swing, instrument: trent)
        #expect(classic.checks.first { $0.id == "event" }?.passed == false, "30 days is inside a 56-day hold")
        let pro = Scoring.evaluate(stages: stages, plan: plan, lastCandleAge: 60, profile: .swing, instrument: trent,
                                   eventBlockDays: ProPlan.eventBlockDays)
        let check = pro.checks.first { $0.id == "event" }
        #expect(check?.passed == true && check?.detail.contains("inside the holding period") == true)
        stages[1] = stage(2, 75, extra: ["next_major_event_days": "9"])
        let soon = Scoring.evaluate(stages: stages, plan: plan, lastCandleAge: 60, profile: .swing, instrument: trent,
                                    eventBlockDays: ProPlan.eventBlockDays)
        #expect(soon.checks.first { $0.id == "event" }?.passed == false)
    }

    @Test func roomToResistanceIsANoteNotABlock() {
        let zones = [Levels.Zone(kind: .resistance, price: 104, low: 103.5, high: 104.5, touches: 3, lastTouch: 290),
                     Levels.Zone(kind: .resistance, price: 120, low: 119.5, high: 120.5, touches: 2, lastTouch: 250)]
        let note = ProPlan.roomNote(zones: zones, long: true, entry: 100, risk: 5, target: 110)
        #expect(note?.contains("0.8R") == true && note?.contains("beyond") == true)
        #expect(ProPlan.roomNote(zones: [], long: true, entry: 100, risk: 5, target: 110)?.hasPrefix("No resistance") == true)
    }

    @Test func replayOfTheProShapes() throws {
        // Entry at 100 (close of bar 0), risk 5: bar 2 reaches 110 = 2R.
        let c = [bar(0, 100, 100, 100, 100), bar(1, 100, 104, 99, 103), bar(2, 103, 111, 102, 108), bar(3, 108, 109, 99, 100),
                 bar(4, 100, 101, 96, 97)]
        let rules = ProPlan.replay(.single)
        let one = try #require(PlanReplay.simulate(c, entry: 0, side: 1, risk: 5, horizon: 4, costPct: 0,
                                                   ladder: rules.ladder, stopAfter: rules.stopAfter))
        #expect(abs(one.r - 2) < 1e-9 && one.bars == 2 && one.targetsHit == 1 && !one.stoppedBeforeTP1)
        // Half out at 2R. Without a trail the rest stops at breakeven on bar 3 (low 99 < 100).
        let half = ProPlan.replay(.halfTrail)
        let flat = try #require(PlanReplay.simulate(c, entry: 0, side: 1, risk: 5, horizon: 4, costPct: 0,
                                                    ladder: half.ladder, stopAfter: half.stopAfter))
        #expect(abs(flat.r - 1) < 1e-9, "0.5 × 2R + 0.5 × 0")
        // With a trail 1.5R (7.5) under the high of 111, the rest is stopped at 103.5 = +0.7R.
        let two = try #require(PlanReplay.simulate(c, entry: 0, side: 1, risk: 5, horizon: 4, costPct: 0,
                                                   ladder: half.ladder, stopAfter: half.stopAfter, trailR: 1.5))
        #expect(abs(two.r - 1.35) < 1e-9, "0.5 × 2R + 0.5 × 0.7R")
        // The classic call and the classic rules spelled out are the same thing.
        let series = PlanReplayTests.lcgSeries(120)
        let a = PlanReplay.simulate(series, entry: 30, side: 1, risk: 3, horizon: 20, costPct: 0.25)
        let b = PlanReplay.simulate(series, entry: 30, side: 1, risk: 3, horizon: 20, costPct: 0.25, ladder: PlanReplay.ladder,
                                    stopAfter: nil, trailR: nil)
        #expect(a == b)
        let rate = PlanReplay.baseRate(series, side: "long", stopATR: 2, horizon: 20, costPct: 0.25, shape: .single)
        #expect(rate?.shape == "single" && rate?.tp2Pct == 0)
        #expect(PlanReplay.baseRate(series, side: "long", stopATR: 2, horizon: 20, costPct: 0.25)?.shape == nil)
    }
}

@Suite("Pro sizing and market")
struct ProSizingTests {
    private func run(grade: String, verdict: Verdict = .buy, weak: Bool? = nil, cautions: [String]? = nil) -> AnalysisRun {
        var r = AnalysisRun(id: UUID(), instrument: trent, profile: .swing, startedAt: base, finishedAt: base, lastPrice: 100,
                            stages: [], composite: 700, verdict: verdict.rawValue, vetoes: [], plan: nil, verifierNotes: [],
                            totalCostUSD: 0, promptVersion: StageSpec.promptVersion, featurePackHash: "")
        r.grade = grade
        r.cautions = cautions
        if let weak { r.proMarket = ProMarketState(at: base, niftyAbove50: !weak, niftyAbove200: true) }
        return r
    }

    @Test func sizeFollowsGradeEventAndMarket() {
        #expect(ProSizing.factors(run(grade: "B"), pro: .off).total == 1, "Pro off: the trade sheet sizes as before")
        #expect(ProSizing.factors(nil, pro: .all).total == 1, "your own idea has no grade")
        #expect(ProSizing.factors(run(grade: "A+"), pro: .all).total == 1)
        #expect(ProSizing.factors(run(grade: "A"), pro: .all).total == 0.75)
        let f = ProSizing.factors(run(grade: "B", weak: true, cautions: ["VIX"]), pro: .all)
        #expect(f.total == 0.125 && f.notes.count == 3)
        var noMarket = ProFlags.all
        noMarket.market = false
        #expect(ProSizing.factors(run(grade: "B", weak: true), pro: noMarket).total == 0.5)
        // The What-to-do card and the trade sheet use the same number.
        let r = run(grade: "A", weak: true)
        #expect(abs(ActionPlanner.riskPercent(r, base: 1, pro: .all) - ProSizing.factors(r, pro: .all).total) < 1e-12)
        #expect(ActionPlanner.riskPercent(r, base: 1) == 0.75, "Pro off: no market halving")
    }

    @Test func accountValueCountsSharesAndCashOnly() {
        let positions = [BrokerPosition(instrumentKey: "NSE_EQ|INE1", symbol: "A", exchange: "NSE", quantity: 10, averagePrice: 90, lastPrice: 100,
                                        pnl: nil, product: "D", source: "holding"),
                         BrokerPosition(instrumentKey: "NSE_FO|123", symbol: "NIFTY FUT", exchange: "NSE", quantity: 75, averagePrice: 25_000,
                                        lastPrice: 25_100, pnl: nil, product: "D", source: "position"),
                         BrokerPosition(instrumentKey: "BSE_EQ|INE2", symbol: "B", exchange: "BSE", quantity: 5, averagePrice: 200, lastPrice: nil,
                                        pnl: nil, product: "D", source: "holding")]
        let a = ProSizing.account(positions: positions, funds: BrokerFunds(available: 500, used: 0, at: base))
        #expect(a?.holdings == 2_000 && a?.total == 2_500)
        #expect(ProSizing.account(positions: positions, funds: nil) == nil)
    }

    @Test func niftyStateFromItsCandles() {
        let up = ProMarketState.from(nifty: rising(260), lastBarInProgress: false, now: base)
        #expect(up?.niftyAbove50 == true && up?.niftyAbove200 == true && up?.weak == false)
        #expect((up?.niftyMom12 ?? 0) > 0)
        // A sharp drop on the last, unfinished day is not counted until it closes.
        var c = rising(260)
        let last = c[259].close
        c.append(bar(260, last, last, last * 0.8, last * 0.8))
        #expect(ProMarketState.from(nifty: c, lastBarInProgress: true, now: base)?.weak == false)
        #expect(ProMarketState.from(nifty: c, lastBarInProgress: false, now: base)?.weak == true)
        var state = ProMarketState(at: base, niftyAbove50: false, niftyAbove200: true)
        state.breadth = 0.25
        state.breadthCount = 200
        state.breadthAt = base
        #expect(state.line.contains("below its 50-day average") && state.line.contains("50 of 200") && state.line.contains("broadly falling"))
    }

    @Test func whatToDoCardHalvesTheSizeInAWeakMarketOnlyInPro() {
        let plan = TradePlanner.build(proposal(), lastPrice: 100, atr: 2, tick: 0.05, stages: 1, now: base)
        var r = run(grade: "A+", weak: true)
        r.plan = plan
        let classic = ActionPlanner.build(r, inputs: .init(capital: 100_000, riskPercent: 1, paperMode: false, now: base))
        let pro = ActionPlanner.build(r, inputs: .init(capital: 100_000, riskPercent: 1, paperMode: false, now: base, pro: .all))
        let text = { (p: ActionPlan) in p.steps.first { $0.id == "size" }?.lines.joined(separator: "\n") ?? "" }
        #expect(text(classic).contains("Risk 1% of your capital") && !text(classic).contains("NIFTY"))
        #expect(text(pro).contains("Risk 0.5% of your capital") && text(pro).contains("NIFTY is below its 50-day average"))
        #expect(text(pro).contains("Charges (Upstox price list)") && !text(classic).contains("Charges"))
        // The plan's own shape decides the wording: one GTT, one target, no half-time exit.
        let all = pro.steps.flatMap(\.lines).joined(separator: "\n")
        #expect(all.contains("Stop-loss and Target") && all.contains("sell everything") && !all.contains("too slow"))
        #expect(pro.headline.contains("(2R)"))
    }
}

@Suite("Pro ranking")
struct ProRankingTests {
    private func row(_ symbol: String, mom: Double?, uptrend: Bool = true, direction: String = "long", above50: Bool = true,
                     score: Double = 10) -> ScreenRow {
        var r = ScreenRow(instrument: Instrument(id: "NSE_EQ|\(symbol)", provider: .upstox, symbol: symbol, name: symbol, exchange: "NSE",
                                                 segment: "NSE_EQ", kind: .equity, currency: "INR"),
                          direction: direction, codeScore: score, summary: "", aboveSMA50: above50)
        if let mom { r.strength = Strength(mom12: mom, mom6: nil, belowHigh: 3, uptrend: uptrend) }
        r.price = 100
        r.atr = 2
        return r
    }

    @Test func strengthSkipsTheLastMonthAndNeedsAYearOfBars() {
        #expect(ProRanking.strength(rising(200)) == nil, "under 253 bars: no 12-month number")
        let c = rising(300)
        let s = ProRanking.strength(c)
        let closes = c.map(\.close)
        let expected = (closes[299 - 21] / closes[299 - 252] - 1) * 100
        #expect(abs((s?.mom12 ?? 0) - expected) < 1e-9)
        #expect(s?.uptrend == true)
        #expect((s?.belowHigh ?? 9) < 1)
    }

    @Test func strongestUptrendsFirstAndPullbacksStayOnTheList() {
        let rows = [row("A", mom: 20), row("B", mom: 55, direction: "short"), row("C", mom: 80, uptrend: false), row("D", mom: nil),
                    row("E", mom: 35)]
        let ranked = ProRanking.ranked(rows)
        #expect(ranked.map(\.instrument.symbol) == ["B", "E", "A"])
        #expect(ranked.allSatisfy { $0.direction == "long" }, "a strong stock in a pullback is still a long candidate")
        let pct = ProRanking.percentiles(rows)
        #expect(pct["C"] == 100 && pct["A"] == 0 && pct["D"] == nil)
    }

    @Test func breadthCountsEveryStockNotOnlyTheRisingOnes() {
        var rows = (0..<15).map { row("UP\($0)", mom: 10) }
        rows += (0..<45).map { row("DN\($0)", mom: -10, uptrend: false, direction: "short", above50: false) }
        let table = ProTable.build(rows, universe: "NIFTY 200", now: base)
        #expect(table?.count == 60 && table?.breadth == 0.25)
        // The classic long-only list would have seen only the 15 rising ones: 100% "above".
        let longOnly = rows.filter { $0.direction == "long" }
        #expect(ProTable.build(longOnly, universe: "x")?.breadth == nil, "under 20 rows: no table")
        #expect(HotScreener.regime(rows, benchmark: nil)?.contains("15 of 60") == true)
    }

    @Test func screenerRecordsStrengthOnlyWhenAsked() {
        let c = rising(300)
        let classic = HotScreener.row(trent, candles: c, allowShorts: true)
        let pro = HotScreener.row(trent, candles: c, allowShorts: true, pro: true)
        #expect(classic != nil && classic?.strength == nil && classic?.price == nil)
        #expect(pro?.strength != nil && pro?.price == c.last?.close && (pro?.atr ?? 0) > 0)
        #expect(classic?.codeScore == pro?.codeScore, "the chart score itself is untouched")
    }

    @Test func shortlistPromptNamesTheRanking() {
        let rows = [row("A", mom: 42)]
        let pro = HotPrompts.user(rows, count: 1, profile: .swing, market: .india, regime: nil, byStrength: true)
        let classic = HotPrompts.user(rows, count: 1, profile: .swing, market: .india, regime: nil)
        #expect(pro.contains("12-month strength") && pro.contains("12m +42%"))
        #expect(!classic.contains("12m") && classic.contains("Prefer clean trends"))
    }
}

@Suite("Pro stage facts")
struct ProStagesTests {
    @Test func classicPackIsUntouchedAndTheProPackAddsFactsWithoutSignals() throws {
        let c = rising(300)
        let classic = try #require(FeatureEngine.snapshot(c, timeframe: .d1))
        let again = try #require(FeatureEngine.snapshot(c, timeframe: .d1, pro: nil))
        #expect(classic == again)
        let state = ProMarketState(at: base, niftyAbove50: true, niftyAbove200: true, niftyMom12: 8)
        let pro = try #require(FeatureEngine.snapshot(c, timeframe: .d1, pro: ProPack(market: state, strengthPercentile: 78, tableUniverse: "NIFTY 200")))
        let ids = Set(pro.features.map(\.id))
        #expect(ids.isSuperset(of: ["D.MOM12", "D.UPTREND", "D.HIGH52", "D.EXT20", "D.ROOM", "D.MARKET"]))
        #expect(!Set(classic.features.map(\.id)).contains("D.MOM12"))
        let added = pro.features.filter { ["MOM12", "MOM6", "UPTREND", "HIGH52", "EXT20", "ROOM", "MARKET"].contains(String($0.id.dropFirst(2))) }
        #expect(added.allSatisfy { $0.signal == 0 }, "facts for the stages to weigh, not votes in the code lean")
        #expect(pro.features.first { $0.id == "D.MOM12" }?.display.contains("stronger than 78% of NIFTY 200") == true)
        #expect(pro.features.filter { $0.id.hasPrefix("D.PAT.") }.allSatisfy { $0.signal == 0 }, "patterns are information only")
        let weekly = try #require(FeatureEngine.snapshot(c, timeframe: .w1, pro: ProPack()))
        #expect(!weekly.features.contains { $0.id.hasSuffix(".MOM12") }, "the strength facts belong to the daily pack")
    }

    @Test func anUnfinishedBarStaysOutOfVolumeAndATR() throws {
        var c = rising(300)
        let last = c[299].close
        // 10:17 AM: a tenth of a day's volume so far, and a wild range.
        c.append(bar(300, last, last + 30, last - 30, last + 0.4, v: 100))
        let closed = try #require(FeatureEngine.snapshot(Array(c.dropLast()), timeframe: .d1, pro: ProPack()))
        let live = try #require(FeatureEngine.snapshot(c, timeframe: .d1, pro: ProPack(lastBarInProgress: true)))
        let naive = try #require(FeatureEngine.snapshot(c, timeframe: .d1))
        func value(_ s: FeatureEngine.Snapshot, _ id: String) -> Double? { s.features.first { $0.id == id }?.value }
        #expect(value(live, "D.RELVOL20") == value(closed, "D.RELVOL20"))
        #expect(value(live, "D.ATR14") == value(closed, "D.ATR14"))
        #expect((value(naive, "D.RELVOL20") ?? 1) < 0.2, "the classic pack reads the morning's volume as a collapse")
        #expect(live.features.contains { $0.id == "D.TODAY" })
    }

    @Test func barInProgressFollowsTheExchangeClock() {
        // base = Monday 09:15 IST. Upstox daily bars are stamped at midnight IST.
        let midnight = base.addingTimeInterval(-(9 * 3600 + 15 * 60))
        let today = Candle(time: midnight, open: 1, high: 1, low: 1, close: 1, volume: 1)
        #expect(FeatureEngine.lastBarInProgress(today, timeframe: .d1, instrument: trent, now: base))
        #expect(!FeatureEngine.lastBarInProgress(today, timeframe: .d1, instrument: trent, now: midnight.addingTimeInterval(15.6 * 3600)), "after 15:30")
        let yesterday = Candle(time: midnight.addingTimeInterval(-86_400), open: 1, high: 1, low: 1, close: 1, volume: 1)
        #expect(!FeatureEngine.lastBarInProgress(yesterday, timeframe: .d1, instrument: trent, now: base))
        #expect(FeatureEngine.lastBarInProgress(today, timeframe: .d1, instrument: btc, now: base), "a 24-hour bar is open until it is a day old")
        #expect(!FeatureEngine.lastBarInProgress(yesterday, timeframe: .d1, instrument: btc, now: base.addingTimeInterval(86_400)))
        #expect(!FeatureEngine.lastBarInProgress(nil, timeframe: .d1, instrument: trent, now: base))
    }

    @Test func middleOfThreeRuns() throws {
        let m = try #require(ProStages.middle([stage(6, 71, confidence: 0.9), stage(6, 58, confidence: 0.5), stage(6, 64, confidence: 0.7)]))
        #expect(m.score == 64 && m.confidence == 0.7 && m.summary == "run 64")
        #expect(abs(m.costUSD - 0.03) < 1e-12, "all three runs are paid for")
        #expect(m.extra["runs"] == "71, 58, 64" && m.warnings.first?.hasPrefix("Middle of 3 runs") == true)
        // One failed run: the two usable ones decide, and the more careful (nearer 50) counts.
        let two = try #require(ProStages.middle([stage(6, 80), stage(6, 0, status: .unavailable), stage(6, 62)]))
        #expect(two.score == 62 && two.status == .done)
        let none = try #require(ProStages.middle([stage(6, 0, status: .unavailable, cost: 0)]))
        #expect(none.status == .unavailable)
        #expect(ProStages.middle([]) == nil)
    }

    @Test func proPromptsKeepTheirOwnVersionAndOnlyChangeTheChartStages() {
        #expect(StageSpec.promptVersion == "p4-2026-11-04", "the classic prompts are untouched")
        #expect(ProStages.promptVersion != StageSpec.promptVersion)
        let swing = ProStages.specs(profile: .swing)
        #expect(swing.count == StageSpec.all.count)
        for id in [1, 2, 3, 4, 7, 8] { #expect(swing.first { $0.id == id }?.task == StageSpec.spec(id).task) }
        #expect(swing.first { $0.id == 6 }?.task.contains("D.MOM12") == true)
        #expect(swing.first { $0.id == 3 }?.fundamentals == false)
        let long = ProStages.spec(3, profile: .positional)
        #expect(long.fundamentals && long.task.contains("promoter_pledge_pct"))
        let schema = Prompts.schema(forStage: 3, fundamentals: true)
        #expect("\(schema.foundation)".contains("roe_pct"))
        #expect(Prompts.schema(forStage: 3) == Prompts.schema(forStage: 3, fundamentals: false))
    }

    @Test func fundamentalsAreReadAsNumbersOrLeftOut() {
        let parsed = Fundamentals.parse(["fundamentals": ["roe_pct": 18.4, "pe": "31.2", "debt_to_equity": NSNull(),
                                                          "fundamentals_as_of": "FY2026"] as [String: Any]])
        #expect(parsed["f.roe_pct"] == "18.4" && parsed["f.pe"] == "31.2" && parsed["f.debt_to_equity"] == nil)
        let rows = Fundamentals.rows(parsed)
        #expect(rows.map(\.value) == ["18.4%", "31.20×"])
        #expect(Fundamentals.asOf(parsed) == "FY2026")
        #expect(Fundamentals.rows(["next_major_event_days": "4"]).isEmpty)
    }

    @Test func slowStagesAreKeptLongerOnlyWithTheSwitch() {
        func old(_ hoursAgo: Double, version: String = StageSpec.promptVersion) -> AnalysisRun {
            let at = base.addingTimeInterval(-hoursAgo * 3600)
            return AnalysisRun(id: UUID(), instrument: trent, profile: .swing, startedAt: at, finishedAt: at.addingTimeInterval(300),
                               lastPrice: 100, stages: (1...10).map { stage($0, 60) }, composite: nil, verdict: nil, vetoes: [], plan: nil,
                               verifierNotes: [], totalCostUSD: 0.5, promptVersion: version, featurePackHash: "")
        }
        let tenDays = old(240)
        #expect(AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 12, runs: [tenDays], now: base).isEmpty, "classic: 12 hours")
        let pro = AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 12, runs: [tenDays], now: base, windows: ProStages.reuseHours)
        #expect(Set(pro.keys) == [3, 4], "leadership and history keep for a month; the sector (a week) and the news do not")
        let threeDays = AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 12, runs: [old(72)], now: base, windows: ProStages.reuseHours)
        #expect(Set(threeDays.keys) == [3, 4, 7])
        #expect(AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 0, runs: [old(72)], now: base, windows: ProStages.reuseHours).isEmpty,
                "Reuse set to Off stays off")
        #expect(AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 12, runs: [old(2)], now: base,
                                              promptVersion: ProStages.promptVersion).isEmpty, "classic and Pro stages never mix")
        #expect(AnalysisEngine.reusableStages(for: trent, profile: .swing, hours: 12, runs: [old(2, version: ProStages.promptVersion)], now: base,
                                              promptVersion: ProStages.promptVersion).count == 6)
    }
}

@Suite("Pro trade watch")
struct ProWatchTests {
    private func params(price: Double, support: Double? = 95) -> WatchParams {
        WatchParams(timeframe: .d1, at: base, price: price, vs20: 1, vs50: 1, structure: 1, macd: 1, rsi: 58, adx: 25, atr: 2,
                    support: support, resistance: 120, bias: "Bullish")
    }

    @Test func aDipUnderSupportIsNotABreakUntilTheClose() {
        let t = trade(tps: single, stop: 90)
        let b = params(price: 100)
        let dip = params(price: 94)
        let classic = TradeWatch.compare(baseline: b, now: dip, trade: t, decimals: 2)
        #expect(classic.contains { $0.id == "keylevel" && $0.weight == 3 })
        let waiting = TradeWatch.compare(baseline: b, now: dip, trade: t, decimals: 2, confirmedClose: 96)
        #expect(!waiting.contains { $0.id == "keylevel" })
        #expect(waiting.first { $0.id == "keydip" }?.weight == 1)
        let closed = TradeWatch.compare(baseline: b, now: dip, trade: t, decimals: 2, confirmedClose: 94.5)
        #expect(closed.contains { $0.id == "keylevel" && $0.weight == 3 }, "a close below it is a break")
        #expect(TradeWatch.compare(baseline: b, now: params(price: 97), trade: t, decimals: 2, confirmedClose: 96).allSatisfy { !$0.id.hasPrefix("key") })
    }

    @Test func pcAlertSaysNotConfirmedOnlyWithTheSwitch() {
        var t = trade(tps: single, stop: 90)
        t.watchBaseline = params(price: 100)
        let classic = MonitorWatchTrade.levels(t)?.first { $0.key == "support" }
        #expect(classic?.urgent == true && classic?.title.contains("broken") == true)
        let pro = MonitorWatchTrade.levels(t, closeOnly: true)?.first { $0.key == "support" }
        #expect(pro?.urgent == false && pro?.title.contains("not confirmed") == true && pro?.price == classic?.price)
    }

    @Test func proShapedTradesLeaveTheStopAloneUntilTwoR() {
        let highs = [bar(0, 100, 107, 99, 106), bar(1, 106, 112, 105, 111)]
        let pro = trade(tps: single)
        // +1.2R: the classic rule already wants breakeven; the Pro shape waits.
        #expect(TradeWatch.trail(pro, price: 106, candlesSinceEntry: highs, atr: 2)?.price == 100)
        #expect(TradeWatch.trail(pro, price: 106, candlesSinceEntry: highs, atr: 2, pro: true) == nil)
        // +2.2R: breakeven, or 3 ATR under the highest high (112 − 6 = 106) if that is higher.
        let later = TradeWatch.trail(pro, price: 111, candlesSinceEntry: highs, atr: 2, pro: true)
        #expect(later?.price == 106 && later?.reason.contains("3 ATR") == true)
        // A classic ladder keeps the classic rule even with Pro on.
        let old = trade(tps: classic)
        #expect(TradeWatch.trail(old, price: 106, candlesSinceEntry: highs, atr: 2, pro: true) == TradeWatch.trail(old, price: 106, candlesSinceEntry: highs, atr: 2))
    }
}

@Suite("Pro shadow tracking and investment list")
struct ProShadowTests {
    private func pick(_ ranking: String, date: Date, atr: Double? = 2) -> ShadowPick {
        ShadowPick(batch: UUID(), date: date, universe: "NIFTY 200", ranking: ranking, rank: 1, instrument: trent, price: 100, atr: atr)
    }

    /// Daily bars stamped at midnight IST, starting 60 days before `base`.
    private func days(_ n: Int, _ make: (Int) -> (Double, Double, Double, Double)) -> [Candle] {
        let midnight = base.addingTimeInterval(-(9 * 3600 + 15 * 60))
        return (0..<n).map { i in
            let (o, h, l, c) = make(i)
            return Candle(time: midnight.addingTimeInterval(Double(i) * 86_400), open: o, high: h, low: l, close: c, volume: 1)
        }
    }

    @Test func gradedFromTheNextDaysOpenAgainstNifty() throws {
        // Recorded on day 0; day 1 opens at 100 and the stock gains 1 a day; NIFTY is flat at 100.
        let stock = days(30) { i in (99 + Double(i), 100.5 + Double(i), 98.5 + Double(i), 100 + Double(i)) }
        let nifty = days(30) { _ in (100, 100, 100, 100) }
        let now = base.addingTimeInterval(40 * 86_400)
        let g = try #require(ShadowTracker.grade(pick("strength", date: base), candles: stock, nifty: nifty, now: now))
        #expect(g.entry == 100)
        #expect(abs((g.ret10 ?? 0) - 10) < 1e-9, "open 100 on day 1 → close 110 on day 10")
        #expect(abs((g.ret20 ?? 0) - 20) < 1e-9 && g.nifty10 == 0 && g.nifty20 == 0)
        #expect(g.r == 2, "stop 96, target 108: reached on day 8 without touching the stop")
        #expect(g.done && ShadowTracker.grade(g, candles: stock, nifty: nifty, now: now) == nil)
        // Too early: only the entry is known.
        let early = ShadowTracker.grade(pick("chart", date: base), candles: Array(stock.prefix(5)), nifty: nifty, now: now)
        #expect(early?.entry == 100 && early?.ret10 == nil && early?.r == nil)
        #expect(ShadowTracker.grade(pick("chart", date: base), candles: Array(stock.prefix(1)), nifty: nifty, now: now) == nil)
        // A fall through the stop is −1R.
        let falling = days(30) { i in (100 - Double(i), 100.5 - Double(i), 99 - Double(i), 99.5 - Double(i)) }
        #expect(ShadowTracker.grade(pick("chart", date: base), candles: falling, nifty: nifty, now: now)?.r == -1)
    }

    @Test func summaryComparesTheTwoRankings() {
        var a = pick("strength", date: base); a.ret10 = 4; a.nifty10 = 1; a.ret20 = 6; a.nifty20 = 2; a.r = 2
        var b = pick("strength", date: base); b.ret10 = -2; b.nifty10 = 1; b.r = -1
        let c = pick("chart", date: base)
        let s = ShadowTracker.summary([a, b, c], ranking: "strength")
        #expect(s.recorded == 2 && s.graded10 == 2 && s.graded20 == 1 && s.gradedR == 2)
        #expect(s.excess10 == 0 && s.excess20 == 4 && s.averageR == 0.5 && s.winPct == 50)
        let empty = ShadowTracker.summary([a, b, c], ranking: "chart")
        #expect(empty.recorded == 1 && empty.excess10 == nil && empty.averageR == nil)
        #expect(!a.isDue(base.addingTimeInterval(86_400)) && pick("chart", date: base).isDue(base.addingTimeInterval(16 * 86_400)))
    }

    @Test func investmentListIsTheStrongestUptrends() throws {
        func row(_ n: Int, mom: Double, uptrend: Bool = true) -> ScreenRow {
            var r = ScreenRow(instrument: Instrument(id: "NSE_EQ|S\(n)", provider: .upstox, symbol: "S\(n)", name: "S\(n)", exchange: "NSE",
                                                     segment: "NSE_EQ", kind: .equity, currency: "INR"),
                              direction: "long", codeScore: 1, summary: "")
            r.strength = Strength(mom12: mom, mom6: nil, belowHigh: 2, uptrend: uptrend)
            r.price = 100
            return r
        }
        var rows = (0..<30).map { row($0, mom: Double($0)) }
        rows.append(row(99, mom: 500, uptrend: false))
        let list = try #require(InvestmentBuilder.build(rows, universe: "NIFTY 200", niftyClose: 25_000, now: base))
        #expect(list.entries.count == InvestmentBuilder.size && list.entries.first?.instrument.symbol == "S29" && list.entries.first?.rank == 1)
        #expect(list.inUptrend == 30 && list.screened == 31)
        #expect(!list.entries.contains { $0.instrument.symbol == "S99" }, "the strongest number does not help a stock out of its uptrend")
        // Equal amounts: one stock +10%, one −4%, the rest unknown → +3% over the two that have a price.
        let perf = try #require(InvestmentBuilder.performance(list, prices: ["NSE_EQ|S29": 110, "NSE_EQ|S28": 96], niftyNow: 25_500, now: base))
        #expect(abs(perf.listPct - 3) < 1e-9 && perf.counted == 2 && abs((perf.niftyPct ?? 0) - 2) < 1e-9)
        #expect(InvestmentBuilder.isDue(nil, now: base) && !InvestmentBuilder.isDue(list, now: base.addingTimeInterval(86_400)))
        #expect(InvestmentBuilder.isDue(list, now: base.addingTimeInterval(40 * 86_400)), "a new month")
        // A recent fundamentals check is carried over to the next list instead of being paid for again.
        var checked = list
        checked.entries[0].fundamentals = ["f.roe_pct": "20"]
        checked.entries[0].fundamentalsAt = base
        let next = try #require(InvestmentBuilder.build(rows, universe: "NIFTY 200", niftyClose: 25_100, previous: checked, now: base.addingTimeInterval(30 * 86_400)))
        #expect(next.entries[0].fundamentals?["f.roe_pct"] == "20")
        let muchLater = try #require(InvestmentBuilder.build(rows, universe: "NIFTY 200", niftyClose: 25_100, previous: checked, now: base.addingTimeInterval(90 * 86_400)))
        #expect(muchLater.entries[0].fundamentals == nil)
    }

    @Test func monthlyRuleBuysHoldsAndSellsWithABuffer() throws {
        func key(_ n: Int) -> String { "ISIN:INE\(String(format: "%09d", n))" }
        func row(_ n: Int, mom: Double, uptrend: Bool = true) -> ScreenRow {
            var r = ScreenRow(instrument: Instrument(id: "NSE_EQ|INE\(String(format: "%09d", n))", provider: .upstox, symbol: "S\(n)", name: "S\(n)",
                                                     exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR"),
                              direction: "long", codeScore: 1, summary: "")
            r.strength = Strength(mom12: mom, mom6: nil, belowHigh: 2, uptrend: uptrend)
            r.price = 100
            return r
        }
        // S99 … S70 by strength (S99 strongest); S5 out of its uptrend.
        var rows = (70..<100).map { row($0, mom: Double($0)) }
        rows.append(row(5, mom: 300, uptrend: false))
        let list = try #require(InvestmentBuilder.build(rows, universe: "NIFTY 200", niftyClose: 25_000, now: base))
        #expect(list.ranks?[key(99)] == 1 && list.ranks?[key(5)] == nil)

        // Nothing held: the whole list is BUY.
        let none = InvestmentBuilder.advice(list, held: [:], swing: [])
        #expect(list.entries.allSatisfy { none.entries[$0.instrument.id]?.action == .buy })

        // Held: S99 (rank 1, on the list), S82 (rank 18: outside the 15, inside the 20 → keep),
        // S75 (rank 25 → sell), S5 (no uptrend → sell), S90 (a swing trade), XYZ (not scanned).
        let held = [key(99): "S99", key(82): "S82", key(81): "S81", key(75): "S75", key(5): "S5", key(90): "S90", "ISIN:INE000000XYZ": "XYZ"]
        let a = InvestmentBuilder.advice(list, held: held, swing: [key(90)])
        let byKey = Dictionary(uniqueKeysWithValues: a.holdings.map { ($0.key, $0.advice.action) })
        #expect(byKey[key(82)] == .hold && byKey[key(75)] == .sell && byKey[key(5)] == .sell && byKey["ISIN:INE000000XYZ"] == .outside)
        #expect(byKey[key(99)] == nil && byKey[key(90)] == nil, "held stocks that are on the list show on the list itself")
        let e = { (n: Int) in a.entries["NSE_EQ|INE\(String(format: "%09d", n))"]?.action }
        #expect(e(99) == .hold && e(90) == .swing)
        // Three kept (S99, S82, S81) and the swing trade in a top-20 stock (S90) take 4 places and leave 11;
        // 13 list stocks are not held, so the last two (S86, S85) wait.
        #expect(byKey[key(81)] == .hold)
        #expect(a.entries.values.filter { $0.action == .buy }.count == 11)
        #expect(e(86) == .full && e(85) == .full)

        // This month's changes: the two SELLs stand beside the two strongest BUYs; the rest of the BUYs are free places.
        let c = InvestmentBuilder.changes(list, advice: a, invested: [key(75): 20_000])
        #expect(c.sells == 2 && c.buys == 11 && c.swaps.count == 11)
        #expect(c.swaps[0].sell == "S5" && c.swaps[0].buy == "S98" && c.swaps[0].units == nil)
        #expect(c.swaps[1].sell == "S75" && c.swaps[1].buy == "S97" && c.swaps[1].units == 200, "₹20,000 at the list price of 100")
        #expect(c.swaps[2].sell == nil && c.swaps[2].buy == "S96")
        #expect(c.hold == ["S81", "S82", "S99"] && c.watch.isEmpty && !c.nothingToDo)
    }

    @Test func topUpFillsTheMixThenTheSmallestHoldings() throws {
        let h = [TopUpHolding(key: "a", symbol: "A", value: 40_000, price: 100),
                 TopUpHolding(key: "b", symbol: "B", value: 50_000, price: 1_000),
                 TopUpHolding(key: "c", symbol: "C", value: 60_000, price: 500)]
        // No split chosen: ₹30,000 goes to A and B, lifting them towards C; A first.
        let p = try #require(InvestmentTopUp.plan(cash: 30_000, mixValue: 0, otherValue: 150_000, targetPercent: 0, holdings: h))
        #expect(p.toMix == 0 && p.toShares <= 30_000 && p.left < 100)
        let a = p.buys.first { $0.symbol == "A" }, b = p.buys.first { $0.symbol == "B" }
        #expect((a?.valueAfter ?? 0) >= 59_000 && (b?.valueAfter ?? 0) >= 50_000 && p.buys.allSatisfy { $0.valueAfter <= 62_000 })
        // A 30 % split with the mix at 10 %: the mix takes what it needs first (capped at the cash).
        let m = try #require(InvestmentTopUp.plan(cash: 20_000, mixValue: 10_000, otherValue: 90_000, targetPercent: 30, holdings: h))
        #expect(m.toMix == 20_000 && m.buys.isEmpty)
        #expect(InvestmentTopUp.plan(cash: 1_000, mixValue: 0, otherValue: 1, targetPercent: 0, holdings: h) == nil)
    }

}
