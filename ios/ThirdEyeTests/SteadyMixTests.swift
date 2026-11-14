import Foundation
import Testing
@testable import ThirdEye

private let goldKey = "NSE_EQ|INF204KB17I5"
private let liquidKey = "NSE_EQ|INF0R8F01034"

private func position(_ symbol: String, _ key: String, _ quantity: Double, at average: Double, last: Double? = nil,
                      source: String = "holding") -> BrokerPosition {
    BrokerPosition(instrumentKey: key, symbol: symbol, exchange: "NSE", quantity: quantity, averagePrice: average, lastPrice: last,
                   pnl: nil, product: "D", source: source)
}

private func held(gold: Double, liquid: Double, average: Double = 100) -> [String: MixHolding] {
    var out: [String: MixHolding] = [:]
    if gold > 0 { out["GOLDBEES"] = MixHolding(symbol: "GOLDBEES", instrumentKey: goldKey, quantity: gold, averagePrice: average, lastPrice: nil) }
    if liquid > 0 { out["LIQUIDCASE"] = MixHolding(symbol: "LIQUIDCASE", instrumentKey: liquidKey, quantity: liquid, averagePrice: average, lastPrice: nil) }
    return out
}

private let flat = ["GOLDBEES": 100.0, "LIQUIDCASE": 100.0]

private func line(_ plan: MixPlan, _ symbol: String) -> MixLine {
    plan.lines.first { $0.part.symbol == symbol }!
}

@Suite("Steady mix")
struct SteadyMixTests {
    @Test func nothingElseChanged() {
        #expect(StageSpec.promptVersion == "p4-2026-11-04", "the steady mix must not change the stage prompts")
        #expect(Scoring.version == 2)
        #expect(ProStages.promptVersion == "p5-pro-2026-11-10")
        #expect(ExtraPrompts.version == "x1-2026-11-07")
        #expect(InvestmentBuilder.size == 15 && InvestmentBuilder.keepRank == 20, "the stock list's rule is untouched")
    }

    @Test func theRuleIsTheTestedOne() {
        #expect(SteadyMix.version == "m1-2026-11-13")
        #expect(SteadyMix.band == 0.05)
        #expect(SteadyMix.parts.map(\.symbol) == ["GOLDBEES", "LIQUIDCASE"])
        #expect(SteadyMix.parts.map(\.target) == [0.5, 0.5])
        #expect(abs(SteadyMix.parts.reduce(0) { $0 + $1.target } - 1) < 1e-12)
    }

    @Test func holdingsAddUpAndLeaveEverythingElseOut() {
        let positions = [
            position("GOLDBEES", goldKey, 100, at: 110, last: 112),
            position("GOLDBEES", goldKey, 50, at: 113, last: 112, source: "position"),
            position("LIQUIDCASE", liquidKey, 80, at: 116),
            position("TRENT", "NSE_EQ|INE849A01020", 10, at: 5_000, last: 5_200),
            position("GOLDBEES", "NSE_FO|12345", 5, at: 100),
            position("LIQUIDCASE", liquidKey, -3, at: 116, source: "position"),
        ]
        let h = SteadyMix.holdings(positions)
        #expect(h.count == 2)
        #expect(h["GOLDBEES"]?.quantity == 150)
        #expect(abs((h["GOLDBEES"]?.averagePrice ?? 0) - 111) < 1e-9)
        #expect(h["GOLDBEES"]?.lastPrice == 112)
        #expect(h["LIQUIDCASE"]?.quantity == 77, "a sale today is taken off until it settles")
        #expect(h["LIQUIDCASE"]?.averagePrice == 116)
        #expect(SteadyMix.holdings([position("GOLDBEES", goldKey, 40, at: 110), position("GOLDBEES", goldKey, -40, at: 112, source: "position")]).isEmpty)
        // Everything else long in the cash market, at the last price.
        #expect(SteadyMix.otherValue(positions) == 52_000)
    }

    @Test func nothingHeldAndNoAmount() {
        let p = SteadyMix.plan(holdings: [:], prices: flat)
        #expect(p.state == .empty && !p.needsOrders && p.value == 0)
    }

    @Test func firstPurchaseIsHalfAndHalfInWholeUnits() {
        let p = SteadyMix.plan(holdings: [:], prices: ["GOLDBEES": 111.6, "LIQUIDCASE": 116.92], newMoney: 100_000)
        #expect(p.state == .start)
        #expect(line(p, "GOLDBEES").action == .buy && line(p, "GOLDBEES").units == 448)
        #expect(line(p, "LIQUIDCASE").action == .buy && line(p, "LIQUIDCASE").units == 427)
        #expect(abs(p.leftover - (100_000 - 448 * 111.6 - 427 * 116.92)) < 1e-6)
        #expect(p.leftover >= 0 && p.leftover < 111.6 + 116.92)
    }

    @Test func insideTheBandDoesNothing() {
        let p = SteadyMix.plan(holdings: held(gold: 520, liquid: 480), prices: flat)
        #expect(p.state == .steady && !p.needsOrders)
        #expect(abs(p.drift - 0.02) < 1e-9)
        // Exactly five points away is still inside.
        let edge = SteadyMix.plan(holdings: held(gold: 550, liquid: 450), prices: flat)
        #expect(edge.state == .steady && !edge.needsOrders)
    }

    @Test func outsideTheBandGoesBackToHalfAndHalf() {
        let p = SteadyMix.plan(holdings: held(gold: 600, liquid: 400), prices: flat)
        #expect(p.state == .rebalance)
        #expect(line(p, "GOLDBEES").action == .sell && line(p, "GOLDBEES").units == 100)
        #expect(line(p, "LIQUIDCASE").action == .buy && line(p, "LIQUIDCASE").units == 100)
        // The other way round, after a fall in gold.
        let fall = SteadyMix.plan(holdings: held(gold: 500, liquid: 500), prices: ["GOLDBEES": 60, "LIQUIDCASE": 100])
        #expect(fall.state == .rebalance)
        #expect(line(fall, "GOLDBEES").action == .buy && line(fall, "GOLDBEES").units == 166)
        #expect(line(fall, "LIQUIDCASE").action == .sell && line(fall, "LIQUIDCASE").units == 100)
        // New money on a rebalance day reduces what has to be sold.
        let withMoney = SteadyMix.plan(holdings: held(gold: 600, liquid: 400), prices: flat, newMoney: 20_000)
        #expect(withMoney.state == .rebalance)
        #expect(line(withMoney, "GOLDBEES").action == .hold)
        #expect(line(withMoney, "LIQUIDCASE").action == .buy && line(withMoney, "LIQUIDCASE").units == 200)
    }

    @Test func onlyOneSideBoughtAsksForTheOtherAndSellsNothing() {
        let p = SteadyMix.plan(holdings: held(gold: 300, liquid: 0), prices: flat)
        #expect(p.state == .half)
        #expect(line(p, "GOLDBEES").action == .hold)
        #expect(line(p, "LIQUIDCASE").action == .buy && line(p, "LIQUIDCASE").units == 300)
        #expect(!p.lines.contains { $0.action == .sell })
    }

    @Test func newMoneyGoesToTheSmallerSideWithoutSelling() {
        let p = SteadyMix.plan(holdings: held(gold: 520, liquid: 480), prices: flat, newMoney: 10_000)
        #expect(p.state == .add)
        #expect(line(p, "GOLDBEES").action == .buy && line(p, "GOLDBEES").units == 30)
        #expect(line(p, "LIQUIDCASE").action == .buy && line(p, "LIQUIDCASE").units == 70)
        // Too little to reach half and half: all of it goes to the smaller side.
        let small = SteadyMix.plan(holdings: held(gold: 540, liquid: 460), prices: flat, newMoney: 2_000)
        #expect(small.state == .add)
        #expect(line(small, "GOLDBEES").action == .hold)
        #expect(line(small, "LIQUIDCASE").action == .buy && line(small, "LIQUIDCASE").units == 20)
        #expect(!small.lines.contains { $0.action == .sell })
    }

    @Test func aMissingPriceGivesNoOrders() {
        let p = SteadyMix.plan(holdings: held(gold: 600, liquid: 400), prices: ["GOLDBEES": 100], newMoney: 5_000)
        #expect(p.state == .noPrices && !p.needsOrders)
        #expect(p.headline.contains("LIQUIDCASE"))
    }

    @Test func valueCostAndGain() {
        let p = SteadyMix.plan(holdings: held(gold: 500, liquid: 500, average: 90), prices: flat)
        #expect(p.value == 100_000 && p.cost == 90_000 && p.gain == 10_000)
    }

    @Test func splitBesideTheShares() throws {
        let s = try #require(SteadyMix.split(mixValue: 100_000, otherValue: 300_000, targetPercent: 50))
        #expect(s.mixShare == 0.25 && s.target == 0.5)
        #expect(s.over == -100_000)
        // 200,000 of new money: 300,000 of 600,000 is half.
        #expect(abs((s.fresh ?? 0) - 200_000) < 1e-6)
        let above = try #require(SteadyMix.split(mixValue: 300_000, otherValue: 100_000, targetPercent: 50))
        #expect(above.fresh == nil && above.over == 100_000)
        let unset = try #require(SteadyMix.split(mixValue: 100_000, otherValue: 300_000, targetPercent: 0))
        #expect(unset.target == nil && unset.fresh == nil && unset.over == nil)
        #expect(SteadyMix.split(mixValue: 0, otherValue: 0, targetPercent: 50) == nil)
    }

    @Test func aCheckIsDueOnceAMonth() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 10))! }
        #expect(SteadyMix.isDue(nil))
        #expect(!SteadyMix.isDue(day(2026, 11, 2), now: day(2026, 11, 28)))
        #expect(SteadyMix.isDue(day(2026, 11, 28), now: day(2026, 12, 1)))
    }

    /// The two ETFs get no label from the stock list's rule and no daily uptrend check: they are not trades.
    @MainActor
    @Test func theStockListLeavesTheMixAlone() throws {
        func row(_ n: Int) -> ScreenRow {
            var r = ScreenRow(instrument: Instrument(id: "NSE_EQ|INE\(String(format: "%09d", n))", provider: .upstox, symbol: "S\(n)", name: "S\(n)",
                                                     exchange: "NSE", segment: "NSE_EQ", kind: .equity, currency: "INR"),
                              direction: "long", codeScore: 1, summary: "")
            r.strength = Strength(mom12: Double(n), mom6: nil, belowHigh: 2, uptrend: true)
            r.price = 100
            return r
        }
        let list = try #require(InvestmentBuilder.build((70..<100).map(row), universe: "NIFTY 200", niftyClose: 25_000))
        let heldShares = [UpstoxReconciler.productKey(goldKey): "GOLDBEES", UpstoxReconciler.productKey(liquidKey): "LIQUIDCASE"]
        let advice = InvestmentBuilder.advice(list, held: heldShares, swing: [])
        #expect(advice.holdings.count == 2)
        #expect(advice.holdings.allSatisfy { $0.advice.action == .outside }, "never BUY, HOLD or SELL from the stock rule")
        #expect(InvestmentWatchStore.holdings(trades: [], list: list, held: heldShares).isEmpty)
    }

    // MARK: US shares (0.25.0)

    @Test func usPartsAreFortyFortyTwenty() {
        #expect(SteadyMix.usParts.map(\.symbol) == ["GOLDBEES", "LIQUIDCASE", "MON100"])
        #expect(SteadyMix.usParts.map(\.target) == [0.4, 0.4, 0.2])
        #expect(abs(SteadyMix.usParts.reduce(0) { $0 + $1.target } - 1) < 1e-12)
        #expect(SteadyMix.usParts.last?.title == "US shares")
    }

    @Test func withUSTheRuleUsesAllThree() {
        let prices = ["GOLDBEES": 100.0, "LIQUIDCASE": 100.0, "MON100": 100.0]
        // First purchase of ₹1,00,000: 400 / 400 / 200 units.
        let start = SteadyMix.plan(holdings: [:], prices: prices, newMoney: 100_000, parts: SteadyMix.usParts)
        #expect(start.state == .start)
        #expect(start.lines.map(\.units) == [400, 400, 200])
        // Holding gold and liquid only: buy the US part up to its 20 %, sell nothing.
        let half = SteadyMix.plan(holdings: held(gold: 400, liquid: 400), prices: prices, parts: SteadyMix.usParts)
        #expect(half.state == .half && line(half, "MON100").action == .buy && line(half, "MON100").units == 200)
        #expect(line(half, "GOLDBEES").action == .hold)
        // US grown to 30 % (10 points over): put all three back.
        var h = held(gold: 350, liquid: 350)
        h["MON100"] = MixHolding(symbol: "MON100", instrumentKey: "NSE_EQ|INF247L01AP3", quantity: 300, averagePrice: 100, lastPrice: nil)
        let reb = SteadyMix.plan(holdings: h, prices: prices, parts: SteadyMix.usParts)
        #expect(reb.state == .rebalance && line(reb, "MON100").action == .sell && line(reb, "MON100").units == 100)
        #expect(line(reb, "GOLDBEES").units == 50 && line(reb, "LIQUIDCASE").units == 50)
        // Within 5 points everywhere: nothing.
        var ok = held(gold: 420, liquid: 380)
        ok["MON100"] = MixHolding(symbol: "MON100", instrumentKey: "NSE_EQ|INF247L01AP3", quantity: 200, averagePrice: 100, lastPrice: nil)
        #expect(SteadyMix.plan(holdings: ok, prices: prices, parts: SteadyMix.usParts).state == .steady)
    }
}

