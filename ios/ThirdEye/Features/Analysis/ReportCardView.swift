import SwiftUI

/// How the analyses actually did: graded automatically once each holding period is over.
struct ReportCardView: View {
    @Environment(AnalysisStore.self) private var analyses
    @Environment(OutcomeStore.self) private var outcomes
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette

    var body: some View {
        let card = ReportCard.build(runs: analyses.runs, outcomes: outcomes.outcomes)
        let pending = outcomes.pending(analyses.runs)
        List { Group {
            Section {
                HStack {
                    metric("Graded", "\(card.graded)")
                    metric("Waiting", "\(pending)")
                    metric("Direction right", card.directionRightPct.map { pct($0) } ?? "—")
                }
                if card.graded < ReportCard.minimumForConclusions {
                    Text("Too few results to judge yet — about \(ReportCard.minimumForConclusions) graded analyses are needed before these numbers mean much. Coin-flip luck looks like skill in small samples.")
                        .font(.caption).foregroundStyle(palette.warning)
                }
                Button {
                    Task { await outcomes.gradeDue(analyses.runs, market: market, force: true) }
                } label: {
                    Label(outcomes.isGrading ? "Grading…" : "Grade finished analyses now", systemImage: "checkmark.seal")
                }
                .disabled(outcomes.isGrading || pending == 0)
            } footer: {
                Text("An analysis is graded after its holding period (the plan's days, or 10 days for swing without a plan): did the price go the way the score pointed, and what would the plan have made, managed with the same stop and take-profit ladder?")
            }

            Section {
                LabeledContent("Buy/Sell verdicts", value: "\(card.trades)")
                LabeledContent("Entry zone reached", value: "\(card.tradesEntered)")
                LabeledContent("Ended in profit", value: card.tradeWinPct.map { pct($0) } ?? "—")
                LabeledContent("Average result", value: card.tradeAverageR.map { String(format: "%+.2fR", $0) } ?? "—")
            } header: {
                Text("Trades the app recommended")
            } footer: {
                Text("Counts every Buy/Sell plan as if you had followed it — including ones you didn't take.")
            }

            Section {
                ForEach(card.bands) { b in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(b.label).font(.callout)
                            Text("\(b.count) graded").font(.caption2).foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(b.rightPct.map { "\(pct($0)) right" } ?? "—").font(.callout.monospacedDigit())
                            Text(b.avgMovePct.map { String(format: "%+.1f%% avg", $0) } ?? "").font(.caption2.monospacedDigit())
                                .foregroundStyle((b.avgMovePct ?? 0) >= 0 ? palette.up : palette.down)
                        }
                    }
                }
                if let rho = card.scoreReturnCorrelation {
                    LabeledContent("Score ↔ later return", value: String(format: "%.2f", rho))
                }
            } header: {
                Text("By score")
            } footer: {
                Text("A useful score shows higher “right” rates and bigger average moves in the outer bands. A correlation near 0 means the number isn't predicting yet.")
            }

            Section {
                ForEach(card.stages) { s in
                    HStack {
                        Text("\(s.stage). \(s.name)").font(.callout).lineLimit(1)
                        Spacer()
                        Text(s.rightPct.map { "\(pct($0)) of \(s.count)" } ?? "—").font(.callout.monospacedDigit())
                            .foregroundStyle(color(s.rightPct, s.count))
                    }
                }
            } header: {
                Text("Each stage's direction calls")
            } footer: {
                Text("How often a stage that leaned up (score ≥ 55) or down (≤ 45) was right. After about 50 results per stage, the weak ones can be given less weight — that is the calibration step.")
            }
            if settings.extraSearchEnabled {
                ExtraReportCardSection()
            }
            if settings.pro.shadow {
                ShadowReportSection()
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Report card")
        .task { await outcomes.gradeDue(analyses.runs, market: market) }
    }

    private func pct(_ v: Double) -> String { "\(Int(v.rounded()))%" }

    private func color(_ v: Double?, _ n: Int) -> Color {
        guard let v, n >= 10 else { return palette.textSecondary }
        return v >= 55 ? palette.up : v <= 45 ? palette.down : palette.textPrimary
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.bold).monospacedDigit())
            Text(title).font(.caption2).foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Pro mode → Shadow tracking: the paper picks of both rankings, graded against NIFTY.
struct ShadowReportSection: View {
    @Environment(ShadowStore.self) private var shadow
    @Environment(MarketStore.self) private var market
    @Environment(\.palette) private var palette

    var body: some View {
        let chart = ShadowTracker.summary(shadow.picks, ranking: "chart")
        let strength = ShadowTracker.summary(shadow.picks, ranking: "strength")
        Section {
            if shadow.picks.isEmpty {
                Text("Nothing recorded yet. Each India scan of a long-only style records the top \(ShadowTracker.picksPerRanking) of both rankings (at most once every three days), and they are graded 10, 20 and 40 trading days later.")
                    .font(.callout).foregroundStyle(palette.textSecondary)
            } else {
                row("12-month strength", strength)
                row("Chart score (classic)", chart)
                LabeledContent("Recorded", value: "\(shadow.batches) scan\(shadow.batches == 1 ? "" : "s") · \(shadow.picks.count) picks")
                if min(chart.graded10, strength.graded10) < ShadowTracker.minimumForConclusions {
                    Text("Too few results to judge: about \(ShadowTracker.minimumForConclusions) graded picks per ranking are needed before a difference means anything.")
                        .font(.caption).foregroundStyle(palette.warning)
                }
                Button {
                    Task { await shadow.gradeDue(market: market, force: true) }
                } label: {
                    Label(shadow.isGrading ? "Grading…" : "Grade the picks that are due (\(shadow.pending()))", systemImage: "checkmark.seal")
                }
                .disabled(shadow.isGrading || shadow.pending() == 0)
            }
        } header: {
            ProHeader(title: "Shadow tracking")
        } footer: {
            Text("Paper only — no money and no AI. Each pick is bought at the next day's open. “vs NIFTY” is its return minus NIFTY 50 over the same days; R uses a stop 2 ATR below the entry and a target at 2R, 40 trading days at most. This shows on your own scans whether ranking by strength keeps doing better than the chart score.")
        }
    }

    private func row(_ title: String, _ s: ShadowSummary) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.semibold))
            HStack(alignment: .top) {
                stat("10 days vs NIFTY", s.excess10.map { String(format: "%+.2f%%", $0) } ?? "—", "\(s.graded10) graded", s.excess10)
                stat("20 days vs NIFTY", s.excess20.map { String(format: "%+.2f%%", $0) } ?? "—", "\(s.graded20) graded", s.excess20)
                stat("Average result", s.averageR.map { String(format: "%+.2fR", $0) } ?? "—",
                     s.winPct.map { "\(Int($0.rounded()))% won of \(s.gradedR)" } ?? "\(s.gradedR) graded", s.averageR)
            }
        }
    }

    private func stat(_ title: String, _ value: String, _ sub: String, _ sign: Double?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.callout.weight(.semibold).monospacedDigit())
                .foregroundStyle(sign.map { $0 >= 0 ? palette.up : palette.down } ?? palette.textPrimary)
            Text(title).font(.caption2).foregroundStyle(palette.textSecondary)
            Text(sub).font(.caption2).foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
