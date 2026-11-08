import SwiftUI

/// Settings → Learning note: export everything Third Eye learned (results, root causes, lessons, accuracy) as a
/// Markdown file, and study losing trades that have not been studied yet.
struct LearningNoteView: View {
    @Environment(TradeStore.self) private var trades
    @Environment(AnalysisStore.self) private var analyses
    @Environment(OutcomeStore.self) private var outcomes
    @Environment(FollowUps.self) private var followUps
    @Environment(LossStudy.self) private var study
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @State private var fileURL: URL?
    @State private var preview = ""

    private var closed: [Trade] { trades.trades.filter { $0.status == .closed } }
    private var losses: [Trade] { closed.filter(\.isLoss) }
    private var unstudied: [Trade] { losses.filter { $0.postMortem == nil } }

    var body: some View {
        List { Group {
            Section {
                LabeledContent("Closed trades", value: "\(closed.count)")
                LabeledContent("Losing trades", value: "\(losses.count)")
                LabeledContent("Losses studied", value: "\(losses.count - unstudied.count)")
                LabeledContent("Analyses graded", value: "\(outcomes.outcomes.count)")
                if let fileURL {
                    ShareLink(item: fileURL) {
                        Label("Download / share the learning note (.md)", systemImage: "square.and.arrow.up")
                    }
                } else {
                    ProgressView()
                }
            } footer: {
                Text("One Markdown file with your results, why trades lost (root causes and lessons), how accurate the analysis has been, followed picks, weekly checks and your settings. Save it to Files or send it — then we can plan changes together. It changes nothing in the app.")
            }

            if !unstudied.isEmpty {
                Section {
                    ForEach(unstudied) { t in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(t.instrument.alertName).font(.callout.weight(.semibold))
                                Text("Closed \(t.closedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—") · \(TradeMath.summary(t, lastPrice: nil).rMultiple.map { String(format: "%+.2fR", $0) } ?? "—")")
                                    .font(.caption).foregroundStyle(palette.textSecondary)
                                if let e = study.errors[t.id] { Text(e).font(.caption2).foregroundStyle(palette.warning) }
                            }
                            Spacer()
                            if study.running.contains(t.id) {
                                ProgressView()
                            } else {
                                Button("Study") {
                                    Task {
                                        await study.study(t.id, trades: trades, market: market, analyses: analyses, settings: settings)
                                        rebuild()
                                    }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                } header: {
                    Text("Losses not studied yet")
                } footer: {
                    Text("Losses from the last 30 days are studied by themselves while the app is open (up to \(LossStudy.maxPerDay) a day, Balanced model, about $0.02–0.05 each). Older ones: tap Study.")
                }
            }

            Section("Preview") {
                // Plain text: SwiftUI can't render Markdown headings and tables; the file renders properly in any Markdown viewer.
                Text(verbatim: String(preview.prefix(6_000)))
                    .font(.caption2.monospaced())
                    .textSelection(.enabled)
                if preview.count > 6_000 {
                    Text("… the full note is in the file.").font(.caption2).foregroundStyle(palette.textSecondary)
                }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Learning note")
        .task { rebuild() }
        .onChange(of: trades.trades) { _, _ in rebuild() }
    }

    private func rebuild() {
        let text = LearningNote.markdown(trades: trades.trades, runs: analyses.runs, outcomes: outcomes.outcomes,
                                         follows: followUps.items, thesis: followUps.thesis, settings: settings)
        preview = text
        fileURL = LearningNote.file(text)
    }
}

/// On a closed trade: the loss study (root cause, facts, lessons), or a button to run it.
struct LossStudySection: View {
    let trade: Trade
    @Environment(TradeStore.self) private var trades
    @Environment(AnalysisStore.self) private var analyses
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(LossStudy.self) private var study
    @Environment(\.palette) private var palette

    var body: some View {
        Section {
            if let pm = trade.postMortem {
                VStack(alignment: .leading, spacing: 6) {
                    Label(PostMortem.title(pm.rootCause), systemImage: "magnifyingglass")
                        .font(.callout.weight(.semibold)).foregroundStyle(palette.warning)
                    if let a = pm.avoidable { Text(a ? "Avoidable" : "Not avoidable — within the plan's risk").font(.caption.weight(.semibold)) }
                    Text(pm.summary).font(.callout)
                    let f = pm.facts
                    Text("Held \(f.daysHeld) d · exit \(f.exitKind) · best \(fmt(f.bestR)) · worst \(fmt(f.worstR)) · after exit \(fmt(f.afterExitR))\(f.marketMovePct.map { String(format: " · NIFTY %+.1f%%", $0) } ?? "")\(f.stopThenRecovered == true ? " · stopped, then reached TP1" : "")")
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    ForEach(pm.contributing, id: \.self) { Text("• \($0)").font(.caption).foregroundStyle(palette.textSecondary) }
                    if !pm.lessons.isEmpty {
                        Text("Lessons").font(.caption.weight(.semibold)).padding(.top, 2)
                        ForEach(pm.lessons, id: \.self) { Text("→ \($0)").font(.caption) }
                    }
                    ForEach(pm.sources, id: \.id) { s in
                        if let url = URL(string: s.url) { Link(s.title, destination: url).font(.caption2) }
                    }
                    Text("\(pm.model) · \(String(format: "$%.3f", pm.costUSD)) · \(pm.at.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(palette.textSecondary)
                }
            } else {
                Text("The AI studies why this trade lost: the original analysis, your entry and exits, the chart while it was open and after, the market, and the news. It names the root cause and up to three lessons, saved here and in the learning note.")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
            if let e = study.errors[trade.id] { Text(e).font(.caption).foregroundStyle(palette.warning) }
            Button {
                Task { await study.study(trade.id, trades: trades, market: market, analyses: analyses, settings: settings) }
            } label: {
                Label(study.running.contains(trade.id) ? "Studying…" : trade.postMortem == nil ? "Study this loss" : "Study again",
                      systemImage: "sparkle.magnifyingglass")
            }
            .disabled(study.running.contains(trade.id))
        } header: {
            Text("Why it lost — root cause")
        }
    }

    private func fmt(_ v: Double?) -> String { v.map { String(format: "%+.2fR", $0) } ?? "—" }
}
