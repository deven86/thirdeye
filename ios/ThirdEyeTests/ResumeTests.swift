import Foundation
import Testing
@testable import ThirdEye

@Suite("Interrupted analyses")
struct ResumeTests {
    @Test func finishedStagesAreKeptAndTheFinalStageRunsAgain() {
        func stage(_ n: Int, _ status: StageStatus) -> StageResult {
            StageResult(stage: n, name: "S\(n)", status: status, score: 60, direction: "neutral", confidence: 0.6, summary: "",
                        reasons: [], sources: [], warnings: [], provider: .anthropic, model: "m", usedWebSearch: false,
                        usage: AIUsage(), costUSD: 0.04, rawOutput: "")
        }
        let i = Instrument(id: "NSE_EQ|INE849A01020", provider: .upstox, symbol: "TRENT", name: "Trent", exchange: "NSE",
                           segment: "NSE_EQ", kind: .equity, currency: "INR")
        let run = AnalysisRun(id: UUID(), instrument: i, profile: .longTerm, startedAt: Date(), finishedAt: nil, lastPrice: 100,
                              stages: [stage(1, .done), stage(2, .done), stage(3, .unavailable), stage(4, .skipped), stage(10, .done)],
                              composite: nil, verdict: nil, vetoes: [], plan: nil, verifierNotes: [], totalCostUSD: 0.12,
                              promptVersion: StageSpec.promptVersion, featurePackHash: "")
        let kept = AnalysisEngine.carriedStages(run)
        #expect(Set(kept.keys) == [1, 2], "failed and skipped stages run again or stay skipped; stage 10 always reruns")
    }

    @Test func investmentsHaveNoStopNoRAndNoAlerts() {
        let p = BrokerPosition(instrumentKey: "NSE_EQ|INE372C01037", symbol: "APARINDS", exchange: "NSE", quantity: 4, averagePrice: 14_205,
                               lastPrice: 14_400, pnl: nil, product: "D", source: "position")
        let i = UpstoxReconciler.fallbackInstrument(p)
        let t = UpstoxReconciler.investment(for: p, instrument: i)
        #expect(t.isInvestment && t.takeProfits.isEmpty && t.status == .open)
        let s = TradeMath.summary(t, lastPrice: 14_400)
        #expect(s.rMultiple == nil && abs((s.total ?? 0) - 780) < 1e-6)
        #expect(MonitorWatchTrade.from(t) == nil, "the PC watches no stop or target for an investment")
        #expect(TradeMath.signal(t, lastPrice: 1) == .none, "no stop-hit signal for an investment")
    }

    @Test func investmentsAddNoStopRiskAndBuyChargesAreShownApart() {
        let p = BrokerPosition(instrumentKey: "BSE_EQ|INE343H01029", symbol: "SOLARINDS", exchange: "BSE", quantity: 5, averagePrice: 19_024,
                               lastPrice: 19_100, pnl: nil, product: "D", source: "position")
        var t = UpstoxReconciler.investment(for: p, instrument: UpstoxReconciler.fallbackInstrument(p))
        t.fills[0].fees = 130
        let s = PortfolioMath.summaries([t], mode: .real, prices: { _ in 19_100 }, capital: ["INR": 500_000])
        #expect(s.first?.openRisk == 0, "no stop is not the same as losing everything")
        #expect(s.first?.openCharges == 130 && s.first?.realizedAllTime == -130)
        #expect(abs((s.first?.investmentValue ?? 0) - 95_500) < 1e-6)
    }
}
