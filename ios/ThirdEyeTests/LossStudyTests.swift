import Foundation
import Testing
@testable import ThirdEye

@Suite("Loss study and learning note")
struct LossStudyTests {
    private func trade(exitPrice: Double, tp: Int? = nil, exitDate: Date = Date(timeIntervalSince1970: 1_794_100_000)) -> Trade {
        let i = Instrument(id: "NSE_EQ|INE917I01010", provider: .upstox, symbol: "BAJAJ-AUTO", name: "Bajaj Auto", exchange: "NSE",
                           segment: "NSE_EQ", kind: .equity, currency: "INR")
        var t = Trade(instrument: i, mode: .real, side: "long", status: .closed, plannedEntryLow: 10_790, plannedEntryHigh: 10_920,
                      stopLoss: 10_540, initialStop: 10_540,
                      takeProfits: [TakeProfit(stage: 1, price: 11_170, rMultiple: 1, bookPercent: 50, then: "")],
                      plannedQuantity: 2, badge: .swing, completeBy: Date(timeIntervalSince1970: 1_796_000_000))
        t.fills = [Fill(kind: .entry, date: Date(timeIntervalSince1970: 1_794_000_000), price: 10_920, quantity: 2),
                   Fill(kind: .exit, date: exitDate, price: exitPrice, quantity: 2, takeProfitStage: tp)]
        t.closedAt = exitDate
        return t
    }

    @Test func exitKinds() {
        #expect(LossStudy.exitKind(trade(exitPrice: 10_540)) == "stop")
        #expect(LossStudy.exitKind(trade(exitPrice: 10_800)) == "early")
        #expect(LossStudy.exitKind(trade(exitPrice: 11_170, tp: 1)) == "target")
        #expect(trade(exitPrice: 10_540).isLoss)
        #expect(!trade(exitPrice: 11_170, tp: 1).isLoss)
    }

    @Test func stoppedThenRecoveredIsDetected() {
        let t = trade(exitPrice: 10_540)
        let day = 86_400.0
        let candles = (0..<12).map { k -> Candle in
            let time = Date(timeIntervalSince1970: 1_794_000_000 + Double(k) * day)
            let high = k == 8 ? 11_200.0 : 10_950
            return Candle(time: time, open: 10_900, high: high, low: 10_500, close: 10_900, volume: 1)
        }
        let f = LossStudy.facts(t, run: nil, daily: candles, nifty: [], entry: t.fills[0].date, exit: t.fills[1].date)
        #expect(f.exitKind == "stop")
        #expect(f.stopThenRecovered == true)
        #expect(f.entryInZone == true)
        #expect(f.resultR.map { abs($0 + 1) < 0.01 } == true)
    }

    @Test @MainActor func noteListsTheLossAndItsRootCause() {
        var t = trade(exitPrice: 10_540)
        t.postMortem = PostMortem(at: Date(), facts: LossStudy.facts(t, run: nil, daily: [], nifty: [], entry: t.fills[0].date, exit: t.fills[1].date),
                                  rootCause: "stop_too_tight", summary: "Stopped by a normal pullback.", contributing: [], evidence: [],
                                  lessons: ["Keep the stop below the 10,608 swing low"], avoidable: true, wouldHaveHelped: [],
                                  sources: [], model: "test", costUSD: 0)
        let md = LearningNote.markdown(trades: [t], runs: [], outcomes: [:], follows: [], thesis: [:],
                                       settings: AppSettings(defaults: UserDefaults(suiteName: "note-test")!))
        #expect(md.contains("Stop too tight"))
        #expect(md.contains("Keep the stop below the 10,608 swing low"))
        #expect(md.contains("BAJAJ-AUTO"))
    }
}
