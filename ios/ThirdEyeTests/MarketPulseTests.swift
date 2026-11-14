import Foundation
import Testing
@testable import ThirdEye

private func quote(_ symbol: String, _ sector: String, _ price: Double, was previous: Double, high: Double? = nil, low: Double? = nil,
                   volume: Double? = 1_000_000, average: Double? = nil) -> PulseQuote {
    PulseQuote(symbol: symbol, sector: sector, price: price, previousClose: previous, high: high, low: low, volume: volume, average: average)
}

@Suite("Market Pulse")
struct MarketPulseTests {
    @Test func nothingElseChanged() {
        #expect(StageSpec.promptVersion == "p4-2026-11-04", "Market Pulse must not change the stage prompts")
        #expect(Scoring.version == 2, "Market Pulse must not change the scoring formula")
        #expect(ProStages.promptVersion == "p5-pro-2026-11-10")
        #expect(ExtraPrompts.version == "x1-2026-11-07")
        #expect(InvestmentBuilder.size == 15 && InvestmentBuilder.keepRank == 20, "the stock list's rule is untouched")
        #expect(SteadyMix.version == "m1-2026-11-13" && SteadyMix.band == 0.05, "the steady mix is untouched")
        #expect(MarketPulse.version == "mp1-2026-11-14")
    }

    @MainActor @Test func offByDefault() {
        UserDefaults.standard.removeObject(forKey: "pulse.enabled")
        let store = PulseStore()
        #expect(!store.enabled)
        #expect(store.snapshot == nil && store.days.isEmpty)
    }

    @Test func weightsAddUpToOne() {
        let sum = MarketPulse.breadthWeight + MarketPulse.moneyWeight + MarketPulse.niftyWeight + MarketPulse.calmWeight
        #expect(abs(sum - 1) < 1e-9)
    }

    @Test func partsOfTheScore() {
        #expect(MarketPulse.breadthScore(rising: 150, falling: 50) == 75)
        #expect(MarketPulse.breadthScore(rising: 0, falling: 0) == 50)
        #expect(MarketPulse.moneyScore(rising: 300, falling: 100) == 75)
        #expect(MarketPulse.moneyScore(rising: 0, falling: 0) == 50)
        #expect(MarketPulse.niftyScore(0) == 50)
        #expect(MarketPulse.niftyScore(1) == 75)
        #expect(MarketPulse.niftyScore(-5) == 0 && MarketPulse.niftyScore(5) == 100)
        #expect(MarketPulse.calmScore(13) == 100 && MarketPulse.calmScore(10) == 100)
        #expect(MarketPulse.calmScore(25) == 0 && MarketPulse.calmScore(40) == 0)
        #expect(abs(MarketPulse.calmScore(19) - 50) < 1e-9)
    }

    @Test func totalUsesTheWeightsAndSharesOutAMissingPart() {
        // 0.40·80 + 0.25·60 + 0.20·50 + 0.15·100 = 72
        #expect(MarketPulse.total(breadth: 80, money: 60, nifty: 50, calm: 100) == 72)
        // Without NIFTY and VIX: (32 + 15) / 0.65 = 72.3
        #expect(MarketPulse.total(breadth: 80, money: 60, nifty: nil, calm: nil) == 72)
        #expect(MarketPulse.total(breadth: 0, money: 0, nifty: 0, calm: 0) == 0)
        #expect(MarketPulse.total(breadth: 100, money: 100, nifty: 100, calm: 100) == 100)
    }

    @Test func moodBands() {
        #expect(MarketPulse.Mood.of(0) == .weak && MarketPulse.Mood.of(34) == .weak)
        #expect(MarketPulse.Mood.of(35) == .cautious && MarketPulse.Mood.of(49) == .cautious)
        #expect(MarketPulse.Mood.of(50) == .fair && MarketPulse.Mood.of(64) == .fair)
        #expect(MarketPulse.Mood.of(65) == .strong && MarketPulse.Mood.of(100) == .strong)
        for mood in [MarketPulse.Mood.weak, .cautious, .fair, .strong] { #expect(!mood.meaning.isEmpty) }
    }

    @Test func quoteMaths() {
        let q = quote("A", "Banks", 110, was: 100, high: 112, low: 102, volume: 2_000_000, average: 105)
        #expect(abs(q.percent - 10) < 1e-9)
        #expect(abs(q.turnoverCr - 21) < 1e-9)          // 2,000,000 × 105 = ₹21 crore
        #expect(abs((q.rangePosition ?? 0) - 0.8) < 1e-9)
        // No average: the last price is used. No range: no position.
        let plain = quote("B", "Banks", 50, was: 50, volume: 1_000_000)
        #expect(abs(plain.turnoverCr - 5) < 1e-9 && plain.rangePosition == nil && plain.percent == 0)
        #expect(quote("C", "IT", 10, was: 10, high: 10, low: 10).rangePosition == nil)
    }

    @Test func snapshotCountsSectorsAndLists() throws {
        let quotes = [
            quote("BANK1", "Banks", 102, was: 100, high: 102, low: 99, volume: 3_000_000, average: 101),     // up, at high
            quote("BANK2", "Banks", 101, was: 100, high: 104, low: 100, volume: 1_000_000, average: 102),    // up, not at high
            quote("IT1", "IT", 95, was: 100, high: 100, low: 95, volume: 2_000_000, average: 97),            // down, at low
            quote("IT2", "IT", 100, was: 100, high: 101, low: 99, volume: 1_000_000, average: 100),          // unchanged
            quote("BAD", "IT", 0, was: 100),                                                                   // ignored
        ]
        let s = try #require(MarketPulse.snapshot(quotes, niftyPercent: 0.4, vix: 19))
        #expect(s.scanned == 4 && s.rising == 2 && s.falling == 1 && s.unchanged == 1)
        #expect(abs(s.breadthScore - 200.0 / 3) < 1e-9)
        // Rising: 3m × 101 + 1m × 102 = 40.5 cr; falling: 2m × 97 = 19.4 cr.
        #expect(abs(s.risingTurnoverCr - 40.5) < 1e-9 && abs(s.fallingTurnoverCr - 19.4) < 1e-9)
        #expect(abs(s.moneyScore - 40.5 / 59.9 * 100) < 1e-9)
        #expect(abs((s.niftyScore ?? 0) - 60) < 1e-9 && abs((s.calmScore ?? 0) - 50) < 1e-9)
        #expect(s.score == MarketPulse.total(breadth: s.breadthScore, money: s.moneyScore, nifty: s.niftyScore, calm: s.calmScore))
        #expect(s.score == 63 && s.mood == .fair)
        #expect(s.aboveAverage == 1 && s.withAverage == 4)          // only BANK1 is above its average
        #expect(s.sectors.map(\.name) == ["Banks", "IT"])
        let banks = try #require(s.sectors.first)
        #expect(banks.stocks == 2 && banks.rising == 2)
        // Weighted by rupees traded: (2 × 30.3 + 1 × 10.2) / 40.5
        #expect(abs(banks.percent - (2 * 30.3 + 1 * 10.2) / 40.5) < 1e-9)
        #expect(s.atHigh.map(\.symbol) == ["BANK1"])
        #expect(s.atLow.map(\.symbol) == ["IT1"])
        #expect(s.version == MarketPulse.version)
    }

    @Test func snapshotWithoutIndexOrPrices() {
        #expect(MarketPulse.snapshot([], niftyPercent: 1, vix: 12) == nil)
        let s = MarketPulse.snapshot([quote("A", "Banks", 101, was: 100)], niftyPercent: nil, vix: nil)
        #expect(s?.niftyScore == nil && s?.calmScore == nil)
        #expect(s?.score == 100)       // one share, rising: breadth 100, money 100
        #expect(s?.aboveAverage == nil)
    }

    @Test func listsAreCapped() throws {
        let many = (0..<20).map { quote("S\($0)", "Banks", 100 + Double($0) + 1, was: 100, high: 100 + Double($0) + 1, low: 100) }
        let s = try #require(MarketPulse.snapshot(many, niftyPercent: nil, vix: nil))
        #expect(s.atHigh.count == MarketPulse.listLength)
        #expect(s.atHigh.first?.symbol == "S19")                    // biggest rise first
    }

    @Test func parsesUpstoxQuotes() {
        let json = """
        {"status":"success","data":{
          "NSE_EQ:RELIANCE":{"last_price":1324.4,"net_change":4.4,"volume":19734153,"average_price":1318.2,
            "instrument_token":"NSE_EQ|INE002A01018","ohlc":{"open":1317.0,"high":1330.2,"low":1305.5,"close":1324.4}},
          "NSE_INDEX:Nifty 50":{"last_price":24885.0,"net_change":-110.5,"instrument_token":"NSE_INDEX|Nifty 50",
            "ohlc":{"open":24990.0,"high":25010.0,"low":24850.0,"close":24885.0}},
          "NSE_INDEX:India VIX":{"last_price":13.2,"instrument_token":"NSE_INDEX|India VIX","ohlc":{"close":12.9}},
          "NSE_EQ:DEAD":{"last_price":0,"instrument_token":"NSE_EQ|DEAD"}
        }}
        """
        let raw = MarketPulse.parse(Data(json.utf8))
        #expect(raw.count == 3)
        let r = raw["NSE_EQ|INE002A01018"]
        #expect(r?.price == 1324.4 && r?.high == 1330.2 && r?.low == 1305.5 && r?.volume == 19734153 && r?.average == 1318.2)
        #expect(abs((r?.previousClose ?? 0) - 1320.0) < 1e-9)
        let nifty = MarketPulse.percent(raw[MarketPulse.niftyKey])
        #expect(abs((nifty ?? 0) - (24885.0 / 24995.5 - 1) * 100) < 1e-9)
        // No net change: the close in the quote is used.
        #expect(raw[MarketPulse.vixKey]?.price == 13.2 && raw[MarketPulse.vixKey]?.previousClose == 12.9)
        #expect(MarketPulse.percent(nil) == nil)
        #expect(MarketPulse.parse(Data("not json".utf8)).isEmpty)
    }

    @Test func everyNifty200ShareHasASector() {
        let missing = IndiaUniverse.nifty200.symbols.filter { IndiaUniverse.sectors[$0] == nil }
        #expect(missing.isEmpty, "no sector for \(missing)")
    }

    @Test func snapshotSurvivesSavingAndLoading() throws {
        let s = try #require(MarketPulse.snapshot([quote("A", "Banks", 101, was: 100, high: 101, low: 100)], niftyPercent: 0.2, vix: 14))
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let back = try d.decode(PulseSnapshot.self, from: e.encode(s))
        #expect(back.score == s.score && back.sectors == s.sectors && back.atHigh == s.atHigh)
    }
}
