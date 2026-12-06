import Foundation
import Testing
@testable import ThirdEye

@Suite("Daily investment check")
struct InvestmentWatchTests {
    private func ramp(_ n: Int, from: Double, step: Double) -> [Double] { (0..<n).map { from + Double($0) * step } }

    @Test func uptrendIsTheListsTest() throws {
        #expect(InvestmentWatch.trend(ramp(199, from: 100, step: 1)) == nil, "fewer than 200 closes are not judged")
        let up = try #require(InvestmentWatch.trend(ramp(260, from: 100, step: 1)))
        #expect(up.up)
        // A long rise, then a fall below the 200-day average.
        let fell = try #require(InvestmentWatch.trend(ramp(250, from: 100, step: 1) + [150]))
        #expect(!fell.up && fell.why.contains("below its 200-day average"))
    }

    @Test func aHoldingTurnsSellOnceAndBackOnce() {
        let up = InvestmentWatch.Trend(close: 120, sma50: 110, sma200: 100)
        let down = InvestmentWatch.Trend(close: 95, sma50: 110, sma200: 100)
        #expect(InvestmentWatch.stockNotice(symbol: "ABC", key: "k", old: true, new: up) == nil)
        #expect(InvestmentWatch.stockNotice(symbol: "ABC", key: "k", old: nil, new: up) == nil)
        #expect(InvestmentWatch.stockNotice(symbol: "ABC", key: "k", old: true, new: down)?.title.contains("watch") == true)
        #expect(InvestmentWatch.stockNotice(symbol: "ABC", key: "k", old: false, new: down) == nil, "no repeat")
        #expect(InvestmentWatch.stockNotice(symbol: "ABC", key: "k", old: false, new: up)?.title.contains("back in its uptrend") == true)
        // 50-day under the 200-day with the price above it is also out of the uptrend.
        let cross = InvestmentWatch.Trend(close: 105, sma50: 98, sma200: 100)
        #expect(!cross.up && cross.why.contains("50-day"))
    }

    @Test func niftyStepsAreAnnouncedOnce() {
        let calm = InvestmentWatch.Market(close: 100, sma50: 98, sma200: 95, high: 102)
        #expect(InvestmentWatch.marketNotices(old: calm, new: calm).isEmpty)
        #expect(InvestmentWatch.marketNotices(old: nil, new: calm).isEmpty)
        let below50 = InvestmentWatch.Market(close: 97, sma50: 98, sma200: 95, high: 102)
        #expect(InvestmentWatch.marketNotices(old: calm, new: below50).map(\.key) == ["market.50"])
        let correction = InvestmentWatch.Market(close: 90, sma50: 98, sma200: 95, high: 102)
        #expect(InvestmentWatch.marketNotices(old: below50, new: correction).map(\.key) == ["market.depth", "market.200"])
        let bear = InvestmentWatch.Market(close: 80, sma50: 92, sma200: 95, high: 102)
        let b = InvestmentWatch.marketNotices(old: correction, new: bear)
        #expect(b.count == 1 && b[0].urgent && b[0].title.contains("20%"))
        #expect(InvestmentWatch.marketNotices(old: bear, new: bear).isEmpty)
        let back = InvestmentWatch.Market(close: 97, sma50: 92, sma200: 95, high: 102)
        #expect(InvestmentWatch.marketNotices(old: bear, new: back).map(\.title) == ["✅ NIFTY is back above its 200-day average"])
    }

    @Test func dueOncePerCompletedClose() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        func ist(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))! }
        #expect(InvestmentWatch.isDue(lastCheck: nil, now: ist(12, 10, 0)))
        // Checked yesterday evening: nothing new until 15:40 today.
        #expect(!InvestmentWatch.isDue(lastCheck: ist(11, 16, 0), now: ist(12, 10, 0)))
        #expect(InvestmentWatch.isDue(lastCheck: ist(11, 16, 0), now: ist(12, 15, 45)))
        #expect(!InvestmentWatch.isDue(lastCheck: ist(12, 15, 45), now: ist(12, 21, 0)))
        // Checked yesterday morning (before that close): due.
        #expect(InvestmentWatch.isDue(lastCheck: ist(11, 10, 0), now: ist(12, 9, 0)))
    }

    @Test func aLostUptrendBetweenReviewsIsWatchAndKeepsItsPlace() throws {
        func row(_ n: Int, mom: Double) -> ScreenRow {
            var r = ScreenRow(instrument: Instrument(id: "NSE_EQ|INE\(String(format: "%09d", n))", provider: .upstox, symbol: "S\(n)", name: "S\(n)",
                                                     exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR"),
                              direction: "long", codeScore: 1, summary: "")
            r.strength = Strength(mom12: mom, mom6: nil, belowHigh: 2, uptrend: true)
            r.price = 100
            return r
        }
        let list = try #require(InvestmentBuilder.build((70..<100).map { row($0, mom: Double($0)) }, universe: "NIFTY 200", niftyClose: 25_000))
        let k99 = UpstoxReconciler.productKey("NSE_EQ|INE000000099")
        let held = [k99: "S99"]
        #expect(InvestmentBuilder.advice(list, held: held, swing: []).entries["NSE_EQ|INE000000099"]?.action == .hold)
        let a = InvestmentBuilder.advice(list, held: held, swing: [], lostUptrend: [k99])
        #expect(a.entries["NSE_EQ|INE000000099"]?.action == .watch, "decided at the review: selling at once did worse in the test")
        #expect(a.entries.values.filter { $0.action == .buy }.count == 14, "it keeps its place until then")
        let c = InvestmentBuilder.changes(list, advice: a)
        #expect(c.watch == ["S99"] && c.sells == 0 && c.hold.isEmpty)
        // A holding below the top 20 is a SELL whatever the daily check says.
        let k72 = UpstoxReconciler.productKey("NSE_EQ|INE000000072")
        #expect(InvestmentBuilder.verdict(list, key: k72, lostUptrend: [k72]).action == .sell)
    }

    @Test func thePCGetsInvestmentsAndNiftyOnlyWithTheListOn() {
        let i = Instrument(id: "NSE_EQ|INE849A01020", provider: .upstox, symbol: "TRENT", name: "Trent", exchange: "NSE",
                           segment: "NSE_EQ", kind: .equity, currency: "INR")
        var t = Trade(instrument: i, mode: .real, side: "long", status: .open, plannedEntryLow: 100, plannedEntryHigh: 100,
                      stopLoss: 90, initialStop: 90, takeProfits: [], plannedQuantity: 1, badge: .longTerm,
                      completeBy: Date(), fills: [])
        #expect(MonitorHolding.from([t], invest: true)?.map(\.kind) == ["index"], "a swing trade is not an investment")
        t = t.asInvestment()
        #expect(MonitorHolding.from([t], invest: false) == nil)
        let h = MonitorHolding.from([t, t], invest: true)
        #expect(h?.map(\.kind) == ["stock", "index"] && h?.first?.providerKey == "NSE_EQ|INE849A01020")
    }
}
