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
}
