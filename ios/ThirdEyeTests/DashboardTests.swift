import Foundation
import Testing
@testable import ThirdEye

@Suite("Dashboard, movers and sharing (0.21)")
struct DashboardTests {
    private let bajaj = Instrument(id: "NSE_EQ|INE917I01010", provider: .upstox, symbol: "BAJAJ-AUTO", name: "Bajaj Auto", exchange: "NSE",
                                   segment: "NSE_EQ", kind: .equity, currency: "INR")

    private func ist(_ d: Int, _ h: Int, _ m: Int) -> Date {
        MarketClock.ist.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }

    private func trade(stop: Double = 10_540, status: TradeStatus = .open, qty: Double = 2, fills: [Fill]? = nil) -> Trade {
        Trade(instrument: bajaj, mode: .real, side: "long", status: status, plannedEntryLow: 10_790, plannedEntryHigh: 10_920,
              stopLoss: stop, initialStop: 10_540,
              takeProfits: [TakeProfit(stage: 1, price: 11_170, rMultiple: 1, bookPercent: 40, then: ""),
                            TakeProfit(stage: 2, price: 11_485, rMultiple: 1.5, bookPercent: 35, then: "")],
              plannedQuantity: qty, badge: .swing, completeBy: ist(22, 15, 30),
              fills: fills ?? [Fill(kind: .entry, date: ist(10, 10, 0), price: 10_920, quantity: qty)])
    }

    @Test func stopHitWhileOpenIsUrgent() {
        let t = trade(stop: 10_920)
        let items = DashboardBuilder.items(.init(trades: [t], prices: [bajaj.id: 10_900], upstoxLoggedIn: true, now: ist(12, 14, 0)))
        #expect(items.first?.level == .urgent && items.first?.id == "stop.\(t.id)")
    }

    @Test func missingAndOverCoveredStopsAreUrgentDifferentStopsImportant() {
        let t = trade()
        let none = UpstoxReconciler.StopCheck(tradeID: t.id, name: "BAJAJ-AUTO (NSE)", appStop: 10_540, brokerStop: nil, held: 1)
        var over = UpstoxReconciler.StopCheck(tradeID: UUID(), name: "BHARTIARTL (NSE)", appStop: 1_970, brokerStop: 1_970, held: 17)
        over.orderQuantity = 24
        let differ = UpstoxReconciler.StopCheck(tradeID: UUID(), name: "X (NSE)", appStop: 10_920, brokerStop: 10_540, orderQuantity: 1, held: 1)
        let items = DashboardBuilder.items(.init(trades: [t], prices: [bajaj.id: 11_000], stops: [none, over, differ], upstoxLoggedIn: true,
                                                 now: ist(12, 14, 0)))
        #expect(items.filter { $0.level == .urgent }.map { String($0.id.prefix(4)) } == ["nost", "over"])
        #expect(items.contains { $0.level == .important && $0.id.hasPrefix("differ.") })
    }

    @Test func targetReachedAndEntryZoneAreActions() {
        let open = trade()
        var waiting = trade(status: .upcoming, fills: [])
        waiting.id = UUID()
        let items = DashboardBuilder.items(.init(trades: [open], prices: [bajaj.id: 11_200], upstoxLoggedIn: true, now: ist(12, 14, 0)))
        #expect(items.contains { $0.level == .action && $0.title.contains("TP1 reached — book 40%") })
        let zone = DashboardBuilder.items(.init(trades: [waiting], prices: [bajaj.id: 10_850], upstoxLoggedIn: true, now: ist(12, 14, 0)))
        #expect(zone.contains { $0.level == .action && $0.id.hasPrefix("zone.") })
    }

    @Test func loginAndBearMarketAreImportantNotRedAndPaperIsIgnored() {
        var paper = trade(stop: 10_920)
        paper.mode = .paper
        #expect(DashboardBuilder.items(.init(trades: [paper], prices: [bajaj.id: 10_000], upstoxLoggedIn: true, now: ist(12, 14, 0))).isEmpty)
        let bear = InvestmentWatch.Market(close: 80, sma50: 90, sma200: 95, high: 102)
        let items = DashboardBuilder.items(.init(trades: [trade()], prices: [:], market: bear, upstoxLoggedIn: false, now: ist(12, 14, 0)))
        #expect(items.filter { $0.level == .urgent }.isEmpty, "red is kept for a stop that is hit, missing or too big")
        #expect(Set(items.filter { $0.level == .important }.map(\.id)).isSuperset(of: ["market.bear", "login"]))
        let review = DashboardBuilder.items(.init(trades: [], prices: [:], lostUptrend: ["IDEA"], upstoxLoggedIn: true,
                                                  listBuys: ["LENSKART"], listSells: ["IDEA", "XYZ"], mixDue: true, now: ist(12, 14, 0)))
        #expect(review.first { $0.id == "lost.IDEA" }?.level == .important)
        #expect(review.first { $0.id == "list.buy" }?.title == "Investment list: 2 to sell, 1 to buy")
        #expect(review.contains { $0.id == "mix" && $0.level == .action })
    }

    @Test func marketClockPhases() {
        #expect(MarketClock.phase(ist(12, 8, 30)) == .beforeOpen)
        #expect(MarketClock.phase(ist(12, 9, 5)) == .preOpen)
        #expect(MarketClock.phase(ist(12, 11, 0)) == .open)
        #expect(MarketClock.phase(ist(12, 15, 20)) == .closingAuction)
        #expect(MarketClock.phase(ist(12, 16, 0)) == .closed)
        #expect(MarketClock.phase(ist(14, 11, 0)) == .closedDay)
        #expect(MarketClock.line(ist(12, 13, 0)).contains("2h 15m"))
    }

    @Test func paceUsesTradingDaysSoFar() {
        // Thursday 12 Nov 2026: 9 weekdays so far (2–6, 9–12), 21 in November.
        var t = trade(qty: 2)
        t.fills.append(Fill(kind: .exit, date: ist(12, 11, 0), price: 11_170, quantity: 1, fees: 108.32, takeProfitStage: 1))
        let p = MonthPace.build([t], now: ist(12, 20, 0))
        #expect(p.daysElapsed == 9 && p.daysInMonth == 21)
        #expect(abs(p.month - 141.68) < 0.01 && abs(p.today - 141.68) < 0.01)
        #expect(abs((p.pace ?? 0) - 141.68 / 9 * 21) < 0.01)
    }

    @Test func topThreeAndCSV() throws {
        let a = Instrument(id: "NSE_EQ|A", provider: .upstox, symbol: "AAA", name: "Aaa Ltd", exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR")
        let b = Instrument(id: "NSE_EQ|B", provider: .upstox, symbol: "BBB", name: "Bbb, \"Big\"", exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR")
        let c = Instrument(id: "NSE_EQ|C", provider: .upstox, symbol: "CCC", name: "Ccc", exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR")
        let d = Instrument(id: "NSE_EQ|D", provider: .upstox, symbol: "DDD", name: "Ddd", exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR")
        let changes = ["NSE_EQ|A": DayChange(price: 110, previousClose: 100), "NSE_EQ|B": DayChange(price: 105, previousClose: 100),
                       "NSE_EQ|C": DayChange(price: 99, previousClose: 100), "NSE_EQ|D": DayChange(price: 120, previousClose: 100)]
        let top = TopMoversLogic.top(changes, instruments: [a, b, c, d])
        #expect(top.map(\.symbol) == ["DDD", "AAA", "BBB"])
        var day = TopMoversDay(day: "2026-11-12", at: Date(), universe: "NIFTY 200", scanned: 4, movers: top)
        day.movers[2].reason = "Won an order, \"big\" one"
        let csv = TopMoversLogic.csv([day])
        #expect(csv.contains("2026-11-12,3,BBB,\"Bbb, \"\"Big\"\"\",5.00"))
        #expect(csv.split(separator: "\n").count == 4)
    }

    @Test func parsesUpstoxFullQuotes() {
        let json = #"{"status":"success","data":{"NSE_EQ:TRENT":{"last_price":5100.5,"net_change":100.5,"instrument_token":"NSE_EQ|INE849A01020","volume":12345,"ohlc":{"open":5000,"high":5120,"low":4990,"close":5100.5}},"NSE_EQ:X":{"last_price":0,"instrument_token":"NSE_EQ|X"}}}"#
        let out = UpstoxCandleClient.parseDayChanges(Data(json.utf8))
        #expect(out.count == 1)
        #expect(abs((out["NSE_EQ|INE849A01020"]?.percent ?? 0) - 2.01) < 0.01)
    }

    @Test func shareTextCarriesThePlanOrTheHoldRule() throws {
        let e = InvestmentEntry(instrument: bajaj, rank: 4, price: 10_900, mom12: 63, mom6: nil, belowHigh: 0, sector: "Auto")
        let list = InvestmentList(at: ist(10, 18, 0), universe: "NIFTY 200", screened: 196, inUptrend: 90, niftyClose: 25_000, entries: [e])
        let hold = InvestmentShare.text(e, list: list, advice: InvestmentAdvice(action: .hold, reason: "Number 4"), trade: nil, analysis: nil,
                                        now: ist(12, 12, 0))
        #expect(hold.contains("Action: HOLD") && hold.contains("no stop-loss and no target") && hold.contains("the next review is"))
        let swing = InvestmentShare.text(e, list: list, advice: nil, trade: trade(), analysis: nil)
        #expect(swing.contains("Stop-loss ₹10,540") && swing.contains("TP1 ₹11,170 (1.0R) — book 40%") && swing.contains("TP2"))
        #expect(InvestmentShare.whole(list, advice: [:]).contains("4. BAJAJ-AUTO  12 m +63%"))
    }
}
