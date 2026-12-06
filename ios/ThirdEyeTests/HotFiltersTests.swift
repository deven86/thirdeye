import Foundation
import Testing
@testable import ThirdEye

private func inst(_ sym: String, _ isin: String, exchange: String = "NSE") -> Instrument {
    Instrument(id: "\(exchange)_EQ|\(isin)", provider: .upstox, symbol: sym, name: sym, exchange: exchange,
               segment: "\(exchange)_EQ", kind: .equity, currency: "INR")
}

private let jswNSE = inst("JSWSTEEL", "INE019A01038")
private let jswBSE = inst("JSWSTEEL", "INE019A01038", exchange: "BSE")
private let tata = inst("TATASTEEL", "INE081A01020")
private let hindalco = inst("HINDALCO", "INE038A01020")
private let infy = inst("INFY", "INE009A01021")
private let now = Date(timeIntervalSince1970: 1_794_000_000)

private func trade(_ i: Instrument, status: TradeStatus = .open, entry: Double = 100, stop: Double = 95,
                   qty: Double = 10, exit: Double? = nil, tp1: Bool = false) -> Trade {
    var t = Trade(instrument: i, mode: .real, side: "long", status: status, plannedEntryLow: entry, plannedEntryHigh: entry,
                  stopLoss: stop, initialStop: 95,
                  takeProfits: (1...3).map { TakeProfit(stage: $0, price: entry + 5 * Double($0), rMultiple: Double($0), bookPercent: 30, then: "") },
                  plannedQuantity: qty, badge: .swing, completeBy: now.addingTimeInterval(30 * 86_400))
    if status != .upcoming { t.fills.append(Fill(kind: .entry, date: now.addingTimeInterval(-5 * 86_400), price: entry, quantity: qty)) }
    if tp1 { t.fills.append(Fill(kind: .exit, date: now.addingTimeInterval(-86_400), price: entry + 5, quantity: 3, takeProfitStage: 1)) }
    if let exit {
        t.fills.append(Fill(kind: .exit, date: now.addingTimeInterval(-2 * 86_400), price: exit, quantity: qty))
        t.closedAt = now.addingTimeInterval(-2 * 86_400)
    }
    return t
}

private func row(_ i: Instrument, score: Double, direction: String = "long", above: Bool = true) -> ScreenRow {
    ScreenRow(instrument: i, direction: direction, codeScore: score, summary: "", aboveSMA50: above, trend: "uptrend")
}

@Suite("Hot-trades filters")
struct HotFiltersTests {
    @Test func heldStockIsLeftOutOnEitherExchange() {
        let ex = HotFilters.exclusions(trades: [trade(jswBSE)], now: now)
        #expect(HotFilters.reason(jswNSE, ex)?.contains("already have a trade") == true)
        #expect(HotFilters.reason(infy, ex) == nil)
    }

    @Test func upcomingTradeAlsoCountsAsHeld() {
        let ex = HotFilters.exclusions(trades: [trade(infy, status: .upcoming)], now: now)
        #expect(HotFilters.reason(infy, ex) != nil)
    }

    @Test func lossCoolsOffAWeekButAWinDoesNot() {
        let loss = trade(infy, status: .closed, exit: 96)
        let win = trade(tata, status: .closed, exit: 110)
        let ex = HotFilters.exclusions(trades: [loss, win], now: now)
        #expect(HotFilters.reason(infy, ex)?.contains("cooling off") == true)
        #expect(HotFilters.reason(tata, ex) == nil)
        let later = HotFilters.exclusions(trades: [loss], now: now.addingTimeInterval(8 * 86_400))
        #expect(HotFilters.reason(infy, later) == nil)
    }

    @Test func sectorWithTwoTradesIsFull() {
        let one = HotFilters.exclusions(trades: [trade(jswNSE)], now: now)
        #expect(HotFilters.reason(hindalco, one) == nil)
        let two = HotFilters.exclusions(trades: [trade(jswNSE), trade(tata)], now: now)
        #expect(HotFilters.reason(hindalco, two)?.contains("Metals") == true)
        #expect(HotFilters.reason(infy, two) == nil)
    }

    @Test func holdingStatusFollowsTheChart() {
        let t = trade(infy)
        let ok = HotFilters.check(t, row: row(infy, score: 30), price: 101, baseline: 30, trades: [t], capital: 250_000, maxOpenRiskPercent: 3)
        #expect(ok.status == .intact && !ok.addSuggested)   // TP1 not booked
        let bad = HotFilters.check(t, row: row(infy, score: 30, direction: "short", above: false), price: 98, baseline: 30,
                                   trades: [t], capital: 250_000, maxOpenRiskPercent: 3)
        #expect(bad.status == .weakening)
    }

    @Test func investmentsAndReboundsGetTheirOwnLabels() {
        // An investment has no stop or target: the swing-trade add rules say nothing about it.
        let inv = trade(infy).asInvestment()
        let h = HotFilters.check(inv, row: row(infy, score: 30), price: 101, baseline: 30, trades: [inv], capital: nil, maxOpenRiskPercent: 3)
        #expect(h.status == .investment && !h.addSuggested && h.addNote?.contains("TP1") == false)
        // Above the 50-day average with the 50-day below the 200-day is MIXED, not TREND INTACT.
        var r = row(infy, score: 30)
        r.trend = "rebound inside a downtrend"
        let t = trade(infy)
        let m = HotFilters.check(t, row: r, price: 101, baseline: 30, trades: [t], capital: nil, maxOpenRiskPercent: 3)
        #expect(m.status == .mixed && m.addNote?.contains("capital") == false, "the capital hint only when nothing else blocks an add")
    }

    @Test func addOnlyForASafeStrongerWinnerWithinLimits() {
        let t = trade(infy, stop: 100, tp1: true)    // TP1 booked, stop at breakeven
        let add = HotFilters.check(t, row: row(infy, score: 40), price: 104, baseline: 30, trades: [t], capital: 250_000, maxOpenRiskPercent: 3)
        #expect(add.addSuggested)
        let notStronger = HotFilters.check(t, row: row(infy, score: 32), price: 104, baseline: 30, trades: [t], capital: 250_000, maxOpenRiskPercent: 3)
        #expect(!notStronger.addSuggested)
        let tooBig = HotFilters.check(t, row: row(infy, score: 40), price: 104, baseline: 30, trades: [t], capital: 3_000, maxOpenRiskPercent: 3)
        #expect(!tooBig.addSuggested && tooBig.addNote?.contains("20%") == true)
    }

    @Test func quickOnlyPicksAreWait() {
        var p = HotPick(instrument: infy, direction: "long", reason: "")
        p.quickScore = 610
        p.quickOnly = true
        #expect(p.status == .wait)
    }
}

@Suite("Follow-ups")
struct FollowUpsTests {
    private func ist(_ s: String) -> Date {
        let f = DateFormatter(); f.timeZone = TimeZone(identifier: "Asia/Kolkata"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    @Test func indiaFollowChecksOncePerTradingDayAfterTheClose() {
        var item = FollowItem(instrument: infy, direction: "long", profile: .swing)
        #expect(!FollowUps.dailyDue(item, now: ist("2026-11-09 14:00")))   // Monday, market open
        #expect(FollowUps.dailyDue(item, now: ist("2026-11-09 15:40")))    // after the close
        #expect(!FollowUps.dailyDue(item, now: ist("2026-11-08 16:00")))   // Sunday
        item.lastChecked = ist("2026-11-09 15:40")
        #expect(!FollowUps.dailyDue(item, now: ist("2026-11-09 18:00")))   // already checked today
        #expect(FollowUps.dailyDue(item, now: ist("2026-11-10 15:36")))
    }
}

@Suite("Weekly thesis action")
struct ThesisActionTests {
    private func bajaj() -> Trade {
        let i = Instrument(id: "NSE_EQ|INE917I01010", provider: .upstox, symbol: "BAJAJ-AUTO", name: "Bajaj Auto", exchange: "NSE",
                           segment: "NSE_EQ", kind: .equity, currency: "INR")
        var t = Trade(instrument: i, mode: .real, side: "long", status: .open, plannedEntryLow: 10_790, plannedEntryHigh: 10_920,
                      stopLoss: 10_540, initialStop: 10_540,
                      takeProfits: [TakeProfit(stage: 1, price: 11_170, rMultiple: 1, bookPercent: 30, then: "")],
                      plannedQuantity: 2, badge: .swing, completeBy: Date().addingTimeInterval(20 * 86_400))
        t.fills.append(Fill(kind: .entry, date: Date(), price: 10_920, quantity: 2))
        return t
    }

    @Test func reduceGivesHalfwayStopAndHalfTheShares() {
        var c = ThesisCheck(at: Date(), score: 528, entryScore: 626, advice: .reduce, note: "", costUSD: 0)
        FollowUps.action(&c, trade: bajaj(), price: 10_961)
        #expect(c.newStop == 10_730)
        #expect(c.sellQuantity == 1)
        #expect(c.actionText(bajaj())?.contains("10,730") == true || c.actionText(bajaj())?.contains("10730") == true)
    }

    @Test func stopStaysAtLeastOneAndAHalfPercentFromPrice() throws {
        var c = ThesisCheck(at: Date(), score: 528, entryScore: 626, advice: .reduce, note: "", costUSD: 0)
        FollowUps.action(&c, trade: bajaj(), price: 10_780)
        let s = try #require(c.newStop)
        #expect(s <= 10_780 * 0.985 + 1e-6 && s > 10_540)
    }

    @Test func exitSellsEverything() {
        var c = ThesisCheck(at: Date(), score: 430, entryScore: 626, advice: .exit, note: "", costUSD: 0)
        FollowUps.action(&c, trade: bajaj(), price: 10_600)
        #expect(c.sellQuantity == 2 && c.newStop == nil)
    }
}

@Suite("Weekly thesis advice")
struct ThesisAdviceTests {
    @Test func firstCheckIsTheBaseline() {
        #expect(FollowUps.advise(conviction: 480, baseline: nil, event: false, watch: .intact).advice == .hold)
        #expect(FollowUps.advise(conviction: 480, baseline: nil, event: false, watch: .broken).advice == .reduce)
    }

    @Test func noiseIsNotAChange() {
        // 528 then 480 on the same data: inside the noise → hold.
        let a = FollowUps.advise(conviction: 480, baseline: 528, event: false, watch: .intact)
        #expect(a.advice == .hold && a.change == -48)
    }

    @Test func exitNeedsALowerScoreAndABadChart() {
        #expect(FollowUps.advise(conviction: 440, baseline: 528, event: false, watch: .intact).advice == .reduce)
        #expect(FollowUps.advise(conviction: 440, baseline: 528, event: false, watch: .weakened).advice == .exit)
        #expect(FollowUps.advise(conviction: 520, baseline: 528, event: false, watch: .broken).advice == .reduce)
        #expect(FollowUps.advise(conviction: 600, baseline: 560, event: true, watch: .intact).advice == .reduce)
    }
}

@Suite("India scan lists")
struct IndiaUniverseTests {
    @Test func listsAreCleanAndNested() {
        #expect(IndiaUniverse.nifty50.symbols.count == 50)
        #expect(IndiaUniverse.nifty100.symbols.count == 100)
        #expect(IndiaUniverse.nifty200.symbols.count >= 195)
        for u in IndiaUniverse.allCases { #expect(Set(u.symbols).count == u.symbols.count, "duplicate in \(u.title)") }
        #expect(Set(IndiaUniverse.nifty50.symbols).isSubset(of: Set(IndiaUniverse.nifty100.symbols)))
        #expect(Set(IndiaUniverse.nifty100.symbols).isSubset(of: Set(IndiaUniverse.nifty200.symbols)))
        for s in IndiaUniverse.nifty200.symbols { #expect(HotFilters.indiaSectors[s] != nil, "no sector for \(s)") }
        // Trades opened from the earlier list keep their sector.
        #expect(HotFilters.indiaSectors["LTIM"] == "IT")
    }
}
