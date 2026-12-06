import SwiftUI

struct HotTradesView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MarketStore.self) private var market
    @Environment(AnalysisStore.self) private var analyses
    @Environment(HotScanStore.self) private var scans
    @Environment(TradeStore.self) private var trades
    @Environment(FollowUps.self) private var followUps
    @Environment(ShadowStore.self) private var shadow
    @Environment(InvestmentStore.self) private var investmentLists
    @Environment(InvestmentWatchStore.self) private var investWatch
    @Environment(\.palette) private var palette
    @State private var engine = HotTradesEngine()
    @State private var confirm = false

    private var estimate: String { String(format: "%.2f", HotTradesEngine.estimate(settings: settings)) }

    var body: some View {
        @Bindable var settings = settings
        List { Group {
            Section {
                Picker("Market", selection: $settings.hotMarket) {
                    ForEach(HotMarket.allCases) { Text($0.title).tag($0) }
                }
                if settings.hotMarket == .india {
                    Picker("Stocks to scan", selection: $settings.hotIndiaUniverse) {
                        ForEach(IndiaUniverse.allCases) { Text($0.title).tag($0) }
                    }
                }
                Picker("Holding style", selection: $settings.hotProfile) {
                    ForEach(HoldingProfile.allCases.filter { $0 != .equal }) { Text($0.title).tag($0) }
                }
                Picker("Quick checks", selection: $settings.hotCandidates) {
                    Text("Top 3").tag(3)
                    Text("Top 5").tag(5)
                }
                Picker("Full analyses", selection: $settings.hotFullAnalyses) {
                    Text("Best 1").tag(1)
                    Text("Best 2").tag(2)
                    Text("Best 3").tag(3)
                }
                if let needs = settings.hotMarket.needs { Text(needs).font(.caption).foregroundStyle(palette.textSecondary) }
                if settings.proMode { proRows }
                Button {
                    confirm = true
                } label: {
                    Label(engine.isRunning ? "Scanning…" : "Find hot trades", systemImage: "flame")
                        .font(.body.weight(.semibold))
                }
                .disabled(engine.isRunning || !AnalysisEngine.blockers(settings: settings).isEmpty)
                if engine.isRunning {
                    Button("Stop", role: .destructive) { engine.cancel() }
                }
            } footer: {
                Text("1) Leaves out stocks you already hold, stocks that closed at a loss in the last week and sectors with 2 of your trades. 2) Code screens the rest on their charts (free). 3) A fast AI model shortlists \(settings.hotCandidates). 4) Each gets a quick check (events, daily chart, next week) on the fast model. 5) Only the best \(min(settings.hotFullAnalyses, settings.hotCandidates)) get the full 10-stage analysis. Your holdings get a free chart check. Estimated ≈ $\(estimate) per scan. HOT = passed every blocking check; WATCH = leans clearly one way but failed one.")
            }

            if engine.phase != .idle { progressSection }

            followingSection
            if let scan = engine.phase == .idle ? scans.scans.first : engine.scan {
                if !scan.picks.isEmpty { resultSection(scan) }
                holdingsSection(scan)
                if !scan.picks.isEmpty || !(scan.excluded ?? []).isEmpty { contextSection(scan) }
            }

            if scans.scans.count > 1 {
                Section("Earlier scans") {
                    ForEach(scans.scans.dropFirst().prefix(10)) { s in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.indiaUniverse.map { "India — \($0.title)" } ?? s.market.title).font(.callout)
                                Text("\(s.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(s.hotTrades.count) hot · \(s.watchList.count) watch · $\(String(format: "%.2f", s.costUSD))")
                                    .font(.caption).foregroundStyle(palette.textSecondary)
                            }
                            Spacer()
                            Text(s.hotTrades.map(\.instrument.symbol).joined(separator: ", ")).font(.caption)
                        }
                    }
                }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Hot trades")
        .confirmationDialog("Run a hot-trades scan on \(settings.hotMarket == .india ? settings.hotIndiaUniverse.title + " (NSE)" : settings.hotMarket.title)? \(settings.hotCandidates) quick checks and \(min(settings.hotFullAnalyses, settings.hotCandidates)) full \(settings.hotFullAnalyses == 1 ? "analysis" : "analyses"), estimated cost ≈ $\(estimate), charged to your AI account. Takes a few minutes — keep the app open.",
                            isPresented: $confirm, titleVisibility: .visible) {
            Button("Run scan") {
                engine.start(market: settings.hotMarket, profile: settings.hotProfile, candidates: settings.hotCandidates,
                             full: settings.hotFullAnalyses, trades: trades.trades,
                             context: .init(market: market, settings: settings, store: analyses), store: scans,
                             india: settings.hotIndiaUniverse, shadow: settings.pro.shadow ? shadow : nil)
            }
        }
    }

    /// Pro mode: what is different about this scan, and the way to the investment list.
    @ViewBuilder
    private var proRows: some View {
        let pro = settings.pro
        let india = settings.hotMarket == .india
        let longOnly = !settings.hotMarket.allowsShorts(settings.hotProfile)
        if india, longOnly, pro.ranking {
            proNote("Candidates are the 15 strongest stocks over 12 months that are in an uptrend, not the chart score's top 15.")
        }
        if pro.market, india || longOnly {
            proNote("The market line counts every stock scanned\(india ? " and adds NIFTY's own trend" : "").")
        }
        if pro.stages {
            proNote("Quick checks and analyses ask the chart stages three times and use the middle score — a little slower and dearer.")
        }
        if pro.invest {
            NavigationLink {
                InvestmentListView()
            } label: {
                HStack(spacing: 6) {
                    Label("Monthly investment list", systemImage: "list.star")
                    ProBadge()
                }
            }
        }
    }

    private func proNote(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            ProBadge()
            Text(text).font(.caption).foregroundStyle(palette.textSecondary)
        }
    }

    private var progressSection: some View {
        Section("Progress") {
            HStack(spacing: 12) {
                switch engine.phase {
                case .failed: Image(systemName: "xmark.octagon").foregroundStyle(palette.down)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(palette.up)
                default: ProgressView()
                }
                Text(progressText)
            }
            if case .analysing = engine.phase {
                ForEach(StageSpec.all) { spec in
                    let status = engine.analysis.stageStatus[spec.id] ?? .pending
                    HStack {
                        Image(systemName: status == .done ? "checkmark.circle.fill" : status == .unavailable ? "exclamationmark.circle" : "circle")
                            .foregroundStyle(status == .done ? palette.up : status == .unavailable ? palette.warning : palette.neutral)
                        Text("\(spec.id). \(spec.name)").font(.caption)
                        if status == .running { ProgressView().controlSize(.mini) }
                    }
                }
            }
        }
    }

    private var progressText: String {
        switch engine.phase {
        case .idle: ""
        case .screening(let done, let total): "Screening charts \(done + 1) of \(total)…"
        case .shortlisting: "AI is shortlisting candidates…"
        case .quickCheck(let i, let total, let symbol): "Quick check \(i) of \(total): \(symbol)"
        case .analysing(let i, let total, let symbol): "Full analysis \(i) of \(total): \(symbol)"
        case .done: "Scan complete"
        case .failed(let message): message
        }
    }

    private func resultSection(_ scan: HotScan) -> some View {
        Section {
            let hot = scan.hotTrades
            if scan.finishedAt != nil && hot.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No hot trades right now").font(.headline)
                    Text(scan.watchList.isEmpty
                         ? "The strongest candidates were analysed in full and none passed every blocking check. Waiting is a valid decision — run again later or try another market."
                         : "None passed every blocking check. \(scan.watchList.count) \(scan.watchList.count == 1 ? "leans" : "lean") clearly one way — they are on WATCH with the levels that would strengthen the case.")
                        .font(.callout).foregroundStyle(palette.textSecondary)
                }
            }
            ForEach(scan.ranked, id: \.instrument.id) { pick in
                let run = pick.runID.flatMap { id in analyses.runs.first { $0.id == id } }
                Group {
                    if let run {
                        NavigationLink { AnalysisReportView(run: run).navigationTitle(run.instrument.symbol) } label: { pickRow(pick, run: run) }
                    } else {
                        pickRow(pick, run: nil)
                    }
                }
            }
        } header: {
            Text("\(scan.indiaUniverse.map { "India — \($0.title)" } ?? scan.market.title) · \(scan.profile.title)")
        } footer: {
            Text("Screened \(scan.screened.count) products\(scan.skipped.isEmpty ? "" : ", skipped \(scan.skipped.count)") · cost $\(String(format: "%.2f", scan.costUSD)) · \(scan.startedAt.formatted(date: .abbreviated, time: .shortened))")
        }
    }

    @ViewBuilder
    private var followingSection: some View {
        let list = followUps.items.filter { $0.state != .dropped || Date().timeIntervalSince($0.lastChecked ?? $0.startedAt) < 3 * 86_400 }
        if !list.isEmpty {
            Section {
                ForEach(list) { f in
                    let run = f.runID.flatMap { id in analyses.runs.first { $0.id == id } }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(f.instrument.fullSymbol).font(.callout.weight(.semibold))
                            Chip(text: f.direction == "short" ? "↓" : "↑", color: palette.accent)
                            switch f.state {
                            case .following: Chip(text: "FOLLOWING", color: palette.accent)
                            case .nowValid: Chip(text: "NOW VALID", color: palette.up)
                            case .dropped: Chip(text: "DROPPED", color: palette.neutral)
                            }
                            Spacer()
                            if followUps.running.contains(f.id) { ProgressView().controlSize(.small) }
                        }
                        Text(f.note).font(.caption).foregroundStyle(palette.textSecondary)
                        HStack {
                            Text("Since \(f.startedAt.formatted(date: .abbreviated, time: .omitted))\(f.costUSD > 0 ? String(format: " · AI $%.2f", f.costUSD) : "")")
                                .font(.caption2).foregroundStyle(palette.textSecondary)
                            Spacer()
                            if let run {
                                NavigationLink("Open analysis") { AnalysisReportView(run: run).navigationTitle(run.instrument.symbol) }
                                    .font(.caption2)
                            }
                        }
                    }
                    .swipeActions { Button("Stop following", role: .destructive) { followUps.remove(f.id) } }
                }
            } header: {
                Text("Following")
            } footer: {
                Text("Once a day (India: after 3:35 PM) a free chart check. If the chart gets stronger: a quick check on the Fast model; if that is strong: one full analysis (max 2 a day). You get a notification when it turns Buy/Sell, or when it is dropped (chart turned against the idea, or \(FollowUps.followDays) days with nothing). AI steps run only while the app is open. Swipe to stop following.")
            }
        }
    }

    /// An investment shows the monthly list's own label, so one stock never carries two different verdicts.
    @ViewBuilder
    private func investmentChip(_ h: HoldingCheck) -> some View {
        if let list = investmentLists.latest, list.ranks != nil {
            switch InvestmentBuilder.verdict(list, key: UpstoxReconciler.productKey(h.instrument.id), lostUptrend: investWatch.lostUptrend).action {
            case .hold: Chip(text: "HOLD", color: palette.accent)
            case .watch: Chip(text: "WATCH", color: palette.warning)
            case .sell: Chip(text: "SELL", color: palette.down)
            case .buy, .full, .swing, .outside: Chip(text: "INVESTMENT", color: palette.neutral)
            }
        } else {
            Chip(text: "INVESTMENT", color: palette.neutral)
        }
    }

    @ViewBuilder
    private func holdingsSection(_ scan: HotScan) -> some View {
        if let holdings = scan.holdings, !holdings.isEmpty {
            Section {
                ForEach(holdings) { h in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(h.instrument.fullSymbol).font(.callout.weight(.semibold))
                            Chip(text: h.instrument.exchangeBadge, color: palette.textSecondary)
                            switch h.status {
                            case .intact: Chip(text: "TREND INTACT", color: palette.up)
                            case .weakening: Chip(text: "WEAKENING", color: palette.warning)
                            case .mixed: Chip(text: "MIXED", color: palette.warning)
                            case .investment: investmentChip(h)
                            case .unknown: Chip(text: "NO DATA", color: palette.neutral)
                            }
                            Spacer()
                            if let s = h.codeScore {
                                Text(String(format: "chart %.0f", s)).font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                            }
                        }
                        Text(h.detail).font(.caption).foregroundStyle(palette.textSecondary)
                        if h.addSuggested {
                            NavigationLink {
                                InstrumentDetailView(instrument: h.instrument)
                            } label: {
                                Label("Add to position? Run a fresh analysis first", systemImage: "plus.circle")
                                    .font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                            }
                            if let note = h.addNote { Text(note).font(.caption2).foregroundStyle(palette.textSecondary) }
                        } else if let note = h.addNote {
                            Text(note).font(.caption2).foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            } header: {
                Text("Your holdings — free chart check")
            } footer: {
                Text("Stocks you already hold are left out of the scan, so no AI is spent on them. This check uses the free chart screen only. WEAKENING and MIXED are warnings, not sell signals: a swing trade is sold by its stop, its targets or its time limit. Investments show the monthly list's label. \"Add to position\" appears only when TP1 is booked, the stop is at breakeven, the chart is stronger than when first checked, and the 20% per-stock and open-risk limits allow it.")
            }
        }
    }

    @ViewBuilder
    private func contextSection(_ scan: HotScan) -> some View {
        if scan.regime != nil || scan.shortlistNote != nil || !scan.skipped.isEmpty || !scan.screened.isEmpty || !(scan.excluded ?? []).isEmpty {
            Section("Scan details") {
                if let excluded = scan.excluded, !excluded.isEmpty {
                    DisclosureGroup("Left out before the scan (\(excluded.count))") {
                        ForEach(excluded, id: \.self) { Text($0).font(.caption2).foregroundStyle(palette.textSecondary) }
                    }
                    .font(.caption)
                }
                if let regime = scan.regime {
                    Label(regime, systemImage: "globe").font(.caption).foregroundStyle(palette.textSecondary)
                    if scan.proMarket?.weak == true {
                        proNote("NIFTY is below its 50-day average: the suggested size of new trades is halved.")
                    }
                }
                if let strong = scan.strengthTop, !strong.isEmpty {
                    DisclosureGroup {
                        ForEach(Array(strong.enumerated()), id: \.element.id) { i, row in
                            HStack(spacing: 8) {
                                Text("\(i + 1).").font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary).frame(width: 22, alignment: .trailing)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.instrument.symbol).font(.caption.weight(.semibold))
                                    if let b = row.strength?.belowHigh {
                                        Text(b < 0.05 ? "at its 52-week high" : String(format: "%.1f%% below its 52-week high", b))
                                            .font(.caption2).foregroundStyle(palette.textSecondary)
                                    }
                                }
                                Spacer()
                                if let m = row.strength?.mom12 {
                                    Text(String(format: "%+.0f%%", m)).font(.caption.monospacedDigit())
                                        .foregroundStyle(m >= 0 ? palette.up : palette.down)
                                }
                            }
                        }
                        Text(scan.ranking == "strength"
                             ? "The shortlist for this scan came from this list. Strength = the 12-month return with the last month left out; only stocks above their 200-day average with the 50-day above the 200-day are listed. A tilt that worked over 15 years, not a forecast."
                             : "Shown for comparison — this scan used the chart ranking.")
                            .font(.caption2).foregroundStyle(palette.textSecondary)
                    } label: {
                        HStack(spacing: 6) {
                            Text("12-month strength — top \(strong.count)")
                            ProBadge()
                        }
                    }
                    .font(.caption)
                }
                if let note = scan.shortlistNote {
                    Label(note, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(palette.warning)
                }
                if !scan.screened.isEmpty {
                    DisclosureGroup("Chart screen — top \(min(scan.screened.count, 15)) of \(scan.screened.count)") {
                        ForEach(Array(scan.screened.prefix(15).enumerated()), id: \.element.id) { i, row in
                            HStack(spacing: 8) {
                                Text("\(i + 1).").font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary).frame(width: 22, alignment: .trailing)
                                Image(systemName: row.direction == "long" ? "arrow.up.right" : "arrow.down.right")
                                    .font(.caption2).foregroundStyle(row.direction == "long" ? palette.up : palette.down)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.instrument.symbol).font(.caption.weight(.semibold))
                                    if let t = row.trend { Text(t).font(.caption2).foregroundStyle(palette.textSecondary) }
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(String(format: "%.0f", row.codeScore)).font(.caption.monospacedDigit())
                                    if let rs = row.relativeStrength {
                                        Text(String(format: "RS %+.1f", rs)).font(.caption2.monospacedDigit())
                                            .foregroundStyle(rs >= 0 ? palette.up : palette.down)
                                    }
                                }
                            }
                        }
                        Text("Chart score ranks clean, liquid candidates for the AI — it is not a forecast. RS = 20-day return vs the list's median.")
                            .font(.caption2).foregroundStyle(palette.textSecondary)
                    }
                    .font(.caption)
                }
                if !scan.skipped.isEmpty {
                    DisclosureGroup("Skipped (\(scan.skipped.count))") {
                        ForEach(scan.skipped, id: \.self) { Text($0).font(.caption2).foregroundStyle(palette.textSecondary) }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func pickRow(_ pick: HotPick, run: AnalysisRun?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                let shown = pick.composite ?? pick.quickScore
                Text(shown.map(String.init) ?? "…")
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(shown.map { palette.color(forComposite: $0) } ?? palette.neutral)
                if pick.composite == nil && pick.quickScore != nil {
                    Text("quick").font(.caption2).foregroundStyle(palette.textSecondary)
                }
            }
            .frame(minWidth: 48, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(pick.instrument.fullSymbol).font(.callout.weight(.semibold))
                    Chip(text: pick.instrument.exchangeBadge, color: palette.textSecondary)
                    statusChip(pick)
                    if let v = pick.verdict.flatMap(Verdict.init(rawValue:)), pick.status == .hot {
                        Text(v.title).font(.caption).foregroundStyle(palette.textSecondary)
                    }
                }
                if !pick.reason.isEmpty {
                    Text(pick.reason).font(.caption).foregroundStyle(palette.textSecondary).lineLimit(3)
                }
                if pick.quickOnly == true {
                    Text("Quick check only — the full analysis went to stronger picks. \(pick.quickNote ?? "")")
                        .font(.caption2).foregroundStyle(palette.textSecondary).lineLimit(3)
                } else if let error = pick.error {
                    Text(error).font(.caption2).foregroundStyle(palette.warning).lineLimit(3)
                } else if pick.status == .hot, let grade = pick.grade {
                    Text("Grade \(grade) · passed every blocking check").font(.caption2).foregroundStyle(palette.up)
                } else if let blocker = pick.blocker {
                    Text(blocker).font(.caption2).foregroundStyle(palette.textSecondary).lineLimit(3)
                }
                if pick.status == .watch, let level = run?.watchLevels?.first {
                    Text(level).font(.caption2).foregroundStyle(palette.accent).lineLimit(2)
                }
                if pick.status == .watch || pick.status == .wait {
                    if followUps.isFollowing(pick.instrument) {
                        Label("Following", systemImage: "eye.fill").font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                    } else {
                        Button {
                            let scan = engine.phase == .idle ? scans.scans.first : engine.scan
                            followUps.follow(pick, profile: scan?.profile ?? settings.hotProfile, screen: scan?.screened ?? [])
                        } label: {
                            Label("Follow — tell me when it turns Buy/Sell", systemImage: "eye")
                                .font(.caption.weight(.semibold)).foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusChip(_ pick: HotPick) -> some View {
        switch pick.status {
        case .hot:
            Chip(text: pick.grade.map { "HOT · \($0)" } ?? "HOT", color: palette.up)
        case .watch:
            Chip(text: pick.lean == "short" ? "WATCH ↓" : "WATCH ↑", color: palette.accent)
        case .wait:
            Chip(text: "WAIT", color: palette.neutral)
        case .failed:
            Chip(text: "FAILED", color: palette.warning)
        case .pending:
            EmptyView()
        }
    }
}
