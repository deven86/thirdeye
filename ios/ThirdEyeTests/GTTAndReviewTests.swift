import Foundation
import Testing
@testable import ThirdEye

@Suite("GTT helper, size guard, settlement, weekly review (0.23)")
struct GTTAndReviewTests {
    private let bharti = Instrument(id: "NSE_EQ|INE397D01024", provider: .upstox, symbol: "BHARTIARTL", name: "Bharti Airtel", exchange: "NSE",
                                    segment: "NSE_EQ", kind: .equity, currency: "INR")
    private var key: String { UpstoxReconciler.productKey(bharti.id) }

    private func ist(_ d: Int, _ h: Int, _ m: Int) -> Date {
        MarketClock.ist.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }

    /// 17 bought at 2,047.87, stop 1,970, TP1 2,125 (40%), TP2 2,200 (35%), then a trailing runner (25%).
    private func trade(sold: Double = 0, stage: Int? = 1) -> Trade {
        var fills = [Fill(kind: .entry, date: ist(10, 10, 0), price: 2_047.87, quantity: 17)]
        if sold > 0 { fills.append(Fill(kind: .exit, date: ist(13, 11, 0), price: 2_125, quantity: sold, takeProfitStage: stage)) }
        return Trade(instrument: bharti, mode: .real, side: "long", status: .open, plannedEntryLow: 2_040, plannedEntryHigh: 2_050,
                     stopLoss: 1_970, initialStop: 1_970,
                     takeProfits: [TakeProfit(stage: 1, price: 2_125, rMultiple: 1, bookPercent: 40, then: ""),
                                   TakeProfit(stage: 2, price: 2_200, rMultiple: 2, bookPercent: 35, then: ""),
                                   TakeProfit(stage: 3, price: nil, rMultiple: nil, bookPercent: 25, then: "")],
                     plannedQuantity: 17, badge: .swing, completeBy: ist(30, 15, 30), fills: fills)
    }

    private func gtt(_ id: String, _ qty: Double, stop: Double? = nil, target: Double? = nil) -> BrokerGTT {
        BrokerGTT(id: id, instrumentKey: bharti.id, isBuy: false, quantity: qty, stop: stop, target: target)
    }

    @Test func wantedSplitsTheSharesHeldAcrossTheOpenTargets() {
        let w = GTTAdvisor.wanted(trade(), held: 17)
        #expect(w.map(\.quantity) == [7, 6, 4])
        #expect(w.map(\.target) == [2_125, 2_200, nil] && w.allSatisfy { $0.stop == 1_970 })
        // After TP1 (7 sold): the two orders left add up to the 10 held.
        let after = GTTAdvisor.wanted(trade(sold: 7), held: 10)
        #expect(after.map(\.quantity) == [6, 4] && after.first?.stage == 2)
        // One share: everything at the next target.
        #expect(GTTAdvisor.wanted(trade(), held: 1).map(\.quantity) == [1])
        // An investment has none.
        #expect(GTTAdvisor.wanted(trade().asInvestment(), held: 17).isEmpty)
    }

    @Test func theUsersCaseTargetOnlyPlusAnOversizedStop() throws {
        // At Upstox: 7 with a target only, 17 with a stop only — 24 shares of orders on 17 held.
        let state = GTTAdvisor.BrokerState(held: 17, unsettled: 0, gtts: [gtt("A", 7, target: 2_125), gtt("B", 17, stop: 1_970)], at: Date())
        let a = try #require(GTTAdvisor.advise(trade(), state: state, price: 2_081))
        #expect(!a.matches)
        #expect(a.notes.contains { $0.contains("cover 24 shares and you hold 17") })
        // The stop-only order is cut to the rest (4); the target-only one cannot become an OCO: cancel, then create two OCOs.
        #expect(a.steps.first?.kind == .cancel && a.steps.first?.text.contains("target only") == true)
        #expect(a.steps.contains { $0.kind == .modify && $0.text.contains("quantity 17 → 4") })
        #expect(a.steps.filter { $0.kind == .create }.count == 2)
        #expect(a.steps.contains { $0.text.contains("OCO") && $0.text.contains("Sell 7 · target ₹2,125 · stop ₹1,970") })
    }

    @Test func matchingOrdersNeedNothingAndPartialSaleRecalculates() throws {
        let good = [gtt("A", 7, stop: 1_970, target: 2_125), gtt("B", 6, stop: 1_970, target: 2_200), gtt("C", 4, stop: 1_970)]
        let ok = try #require(GTTAdvisor.advise(trade(), state: .init(held: 17, unsettled: 0, gtts: good, at: Date()), price: 2_081))
        #expect(ok.matches && ok.notes.isEmpty)
        // 10 sold by hand (not at a target): 7 held. The same orders now over-cover.
        let after = try #require(GTTAdvisor.advise(trade(sold: 10, stage: nil), state: .init(held: 7, unsettled: 0, gtts: good, at: Date()), price: 2_115))
        #expect(!after.matches && after.wanted.reduce(0) { $0 + $1.quantity } == 7)
        #expect(after.notes.contains { $0.contains("you hold 7") })
    }

    @Test func noGTTUnsettledAndStopAlreadyPassed() throws {
        let none = try #require(GTTAdvisor.advise(trade(), state: .init(held: 17, unsettled: 17, gtts: [], at: Date()), price: 1_960))
        #expect(none.steps.count == 3 && none.steps.allSatisfy { $0.kind == .create })
        #expect(none.notes.contains { $0.contains("No GTT at Upstox") })
        #expect(none.notes.contains { $0.contains("not settled yet") })
        #expect(none.notes.contains { $0.contains("already past your stop") })
        // Paper trades and other brokers get no card.
        var paper = trade()
        paper.mode = .paper
        #expect(GTTAdvisor.advise(paper, state: .init(held: 17, unsettled: 0, gtts: [], at: Date()), price: nil) == nil)
    }

    @Test func parsesT1HoldingsAndSingleLegGTTs() {
        // "Qty 0 · T1 17": the shares count, and all of them are unsettled.
        let holdings: [String: Any] = ["data": [["instrument_token": bharti.id, "trading_symbol": "BHARTIARTL", "exchange": "NSE",
                                                 "quantity": 0, "t1_quantity": 17, "average_price": 2047.87, "last_price": 2146.7]]]
        let h = UpstoxPortfolioClient.parseHoldings(holdings)
        #expect(h.count == 1 && h[0].quantity == 17 && h[0].t1Quantity == 17)
        // `quantity` is the total with the T1 shares in it: 1,950 bought on Friday are 1,950 on Monday, not 3,900.
        let monday: [String: Any] = ["data": [["instrument_token": "NSE_EQ|INE669E01016", "trading_symbol": "IDEA", "exchange": "NSE",
                                               "quantity": 1950, "t1_quantity": 1950, "average_price": 12.58, "last_price": 12.53]]]
        let m = UpstoxPortfolioClient.parseHoldings(monday)
        #expect(m.count == 1 && m[0].quantity == 1950 && m[0].t1Quantity == 1950)
        let today = BrokerPosition(instrumentKey: "NSE_EQ|INE372A01015", symbol: "APARINDS", exchange: "NSE", quantity: 3, averagePrice: 14_596,
                                   lastPrice: nil, pnl: nil, product: "D", source: "position")
        let snap = BrokerSnapshot(fills: [], positions: h + [today], stops: [], warnings: [])
        let u = GTTAdvisor.unsettled(snap)
        #expect(u[key] == 17 && u[UpstoxReconciler.productKey("NSE_EQ|INE372A01015")] == 3)

        // A single-leg GTT is one ENTRY rule with a trigger side; an OCO has TARGET and STOPLOSS rules.
        let data: [String: Any] = ["data": [
            ["gtt_order_id": "T", "instrument_token": bharti.id, "quantity": 7, "type": "SINGLE", "transaction_type": "SELL",
             "rules": [["strategy": "ENTRY", "trigger_type": "ABOVE", "trigger_price": 2125, "status": "SCHEDULED"]]],
            ["gtt_order_id": "S", "instrument_token": bharti.id, "quantity": 17, "type": "SINGLE", "transaction_type": "SELL",
             "rules": [["strategy": "ENTRY", "trigger_type": "BELOW", "trigger_price": 1970, "status": "SCHEDULED"]]],
            ["gtt_order_id": "O", "instrument_token": bharti.id, "quantity": 2, "type": "MULTIPLE", "transaction_type": "SELL",
             "rules": [["strategy": "TARGET", "trigger_price": 2200, "status": "SCHEDULED"], ["strategy": "STOPLOSS", "trigger_price": 1970, "status": "SCHEDULED"]]],
            ["gtt_order_id": "B", "instrument_token": bharti.id, "quantity": 5, "type": "SINGLE", "transaction_type": "BUY",
             "rules": [["strategy": "ENTRY", "trigger_type": "IMMEDIATE", "trigger_price": 2000, "status": "SCHEDULED"]]],
        ]]
        let g = UpstoxPortfolioClient.parseGTTOrders(data)
        #expect(g.map(\.id) == ["T", "S", "O"])
        #expect(g[0].target == 2125 && g[0].stop == nil && g[1].stop == 1970 && g[1].target == nil && g[2].kindText == "OCO")
        // The stop list (used for "no stop at Upstox") now sees the single-leg stop, and not the target-only order.
        let stops = UpstoxPortfolioClient.parseGTT(data)
        #expect(stops.map(\.quantity).sorted() == [2, 17])
    }

    @Test func sizeGuardWarnsAboveTenPercentAndGivesTheSmallestSize() throws {
        // 2 shares at 10,920 with the stop at 10,540: risk ₹760; charges are far above 10% of it.
        let bajaj = Instrument(id: "NSE_EQ|INE917I01010", provider: .upstox, symbol: "BAJAJ-AUTO", name: "Bajaj Auto", exchange: "NSE",
                               segment: "NSE_EQ", kind: .equity, currency: "INR")
        let w = try #require(SizeGuard.check(bajaj, entry: 10_920, stop: 10_540, quantity: 2))
        #expect(w.share > 0.10)
        let q = try #require(w.minimumQuantity)
        #expect(q > 2)
        // At the smallest size it passes; clearly fewer shares do not.
        #expect(SizeGuard.check(bajaj, entry: 10_920, stop: 10_540, quantity: q) == nil)
        #expect(SizeGuard.check(bajaj, entry: 10_920, stop: 10_540, quantity: q - 2) != nil)
        // A stop so close that the percentage charges alone pass the limit: no size helps.
        let tight = try #require(SizeGuard.check(bajaj, entry: 10_920, stop: 10_900, quantity: 50))
        #expect(tight.minimumQuantity == nil)
        // Not an Indian cash share: charges unknown, no warning.
        let btc = Instrument(id: "binance:BTCUSDT", provider: .binance, symbol: "BTC/USDT", name: "BTC", exchange: "Binance",
                             segment: "CRYPTO", kind: .crypto, currency: "USDT")
        #expect(SizeGuard.check(btc, entry: 100, stop: 99, quantity: 1) == nil)
    }

    @Test func settlementReminderIsTheNextWeekdayMorning() throws {
        // Friday 13 Nov 2026 → Monday 16 Nov 09:20 IST. Thursday → Friday.
        let fri = try #require(DashboardStore.nextSettlementMorning(ist(13, 14, 0)))
        #expect(fri == ist(16, 9, 20))
        #expect(DashboardStore.nextSettlementMorning(ist(12, 14, 0)) == ist(13, 9, 20))
    }

    @Test func unsettledSharesAreAnImportantItem() {
        let t = trade()
        let items = DashboardBuilder.items(.init(trades: [t], prices: [bharti.id: 2_081], upstoxLoggedIn: true, unsettled: [key: 17], now: ist(11, 14, 0)))
        #expect(items.contains { $0.level == .important && $0.id == "t1.\(t.id)" && $0.title.contains("17 shares settle") })
    }

    @Test func weeklyReviewAddsUpTheWeekAndRanksTheBrokenRules() throws {
        // Week of Mon 9 Nov 2026. Bought 17 on Tue with ₹60 fees; sold 7 at TP1 on Fri with ₹45 fees.
        var t = trade()
        t.fills[0].fees = 60
        t.fills.append(Fill(kind: .exit, date: ist(13, 11, 0), price: 2_125, quantity: 7, fees: 45, takeProfitStage: 1))
        // A one-share trade bought this week, stop moved up with no target booked.
        let jsw = Instrument(id: "NSE_EQ|INE019A01038", provider: .upstox, symbol: "JSWSTEEL", name: "JSW Steel", exchange: "NSE",
                             segment: "NSE_EQ", kind: .equity, currency: "INR")
        let small = Trade(instrument: jsw, mode: .real, side: "long", status: .open, plannedEntryLow: 1_330, plannedEntryHigh: 1_340,
                          stopLoss: 1_320, initialStop: 1_270,
                          takeProfits: [TakeProfit(stage: 1, price: 1_470, rMultiple: 2, bookPercent: 100, then: "")],
                          plannedQuantity: 1, badge: .swing, completeBy: ist(30, 15, 30),
                          fills: [Fill(kind: .entry, date: ist(11, 10, 0), price: 1_336.6, quantity: 1, fees: 25)])
        let noStop = UpstoxReconciler.StopCheck(tradeID: small.id, name: "JSWSTEEL (NSE)", appStop: 1_320, brokerStop: nil, held: 1)
        let r = WeeklyReview.build(trades: [t, small], stops: [noStop], now: ist(13, 18, 0))
        #expect(WeeklyReview.weekStart(ist(13, 18, 0)) == ist(9, 0, 0))
        #expect(r.bought.count == 2 && r.sold.count == 1 && r.targetsBooked == 1)
        #expect(abs(r.charges - 130) < 0.001)
        // (2,125 − 2,047.87) × 7 − 45 − 60 − 25
        #expect(abs(r.result - ((2_125 - 2_047.87) * 7 - 130)) < 0.01)
        #expect(Set(r.broken.map(\.id)) == ["stop", "moved", "size"])
        #expect(r.oneThing?.id == "stop", "unprotected shares come first")
        #expect(r.followed.contains { $0.id == "time" } && r.followed.contains { $0.id == "cover" })
        // Last week: nothing happened, and the Upstox rules (which describe today) are left out.
        let last = WeeklyReview.build(trades: [t, small], stops: [noStop], weeksBack: 1, now: ist(13, 18, 0))
        #expect(last.bought.isEmpty && last.sold.isEmpty && !last.rules.contains { $0.id == "stop" })
        // Paper trades never count.
        var paper = small
        paper.mode = .paper
        #expect(WeeklyReview.build(trades: [paper], now: ist(13, 18, 0)).bought.isEmpty)
    }

    @Test func breakevenAfterTP1IsAWatchNotABreak() {
        var t = trade(sold: 7)
        t.stopLoss = 2_047.87
        let r = WeeklyReview.build(trades: [t], now: ist(13, 18, 0))
        #expect(r.rules.first { $0.id == "moved" }?.state == .watch)
        #expect(!r.broken.contains { $0.id == "moved" })
    }

    @Test func lessAIRunsOnlyOnMonday() throws {
        let cal = MarketClock.ist
        func at(_ d: Int, _ h: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h))! }
        let longAgo = at(1, 10)
        // Thursday 19 Nov: no automatic AI with Less AI on; the usual 12-hour cooldown without it.
        #expect(!TradeGuardian.autoAIAllowed(mondaysOnly: true, lastAI: longAgo, cooldown: 12 * 3600, now: at(19, 16)))
        #expect(TradeGuardian.autoAIAllowed(mondaysOnly: false, lastAI: longAgo, cooldown: 12 * 3600, now: at(19, 16)))
        // Monday 23 Nov: once; not again the same Monday.
        #expect(TradeGuardian.autoAIAllowed(mondaysOnly: true, lastAI: longAgo, cooldown: 12 * 3600, now: at(23, 10)))
        #expect(!TradeGuardian.autoAIAllowed(mondaysOnly: true, lastAI: at(23, 10), cooldown: 12 * 3600, now: at(23, 16)))
    }

}
