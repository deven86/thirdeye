import SwiftUI

struct HomeView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(MarketStore.self) private var market
    @Environment(AnalysisStore.self) private var analyses
    @Environment(TradeStore.self) private var trades
    @Environment(HotScanStore.self) private var hotScans
    @Environment(MonitorStore.self) private var monitor
    @Environment(OutcomeStore.self) private var outcomes
    @Environment(DashboardStore.self) private var dash
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(InvestmentWatchStore.self) private var investWatch
    @Environment(InvestmentStore.self) private var investments
    @Environment(UserProfile.self) private var profile
    @Environment(TopMoversStore.self) private var movers
    @Environment(MixStore.self) private var mix
    @Environment(\.scenePhase) private var scenePhase
    @State private var resume: Instrument?

    private var hotSubtitle: String {
        guard let last = hotScans.scans.first else {
            return "AI scans \(settings.hotMarket.title), quick-checks \(settings.hotCandidates) and fully analyses the best \(min(settings.hotFullAnalyses, settings.hotCandidates))"
        }
        let hot = last.hotTrades.map(\.instrument.symbol)
        let watch = last.watchList.count
        let when = last.startedAt.formatted(.relative(presentation: .named))
        if !hot.isEmpty { return "Last scan: \(hot.joined(separator: ", "))" + (watch > 0 ? " · \(watch) on watch" : "") }
        return "Last scan \(when): no hot trades" + (watch > 0 ? " · \(watch) on watch" : "")
    }

    private var reportCardSummary: String {
        let graded = analyses.runs.filter { outcomes.outcomes[$0.id] != nil }.count
        let waiting = outcomes.pending(analyses.runs)
        if graded == 0 { return waiting > 0 ? "\(waiting) ready to grade" : "grades start after each holding period" }
        let card = ReportCard.build(runs: analyses.runs, outcomes: outcomes.outcomes)
        return "\(graded) graded" + (card.directionRightPct.map { " · \(Int($0.rounded()))% right" } ?? "")
    }

    /// The risk guard's pause suggestion after a losing week.
    private var losingWeek: String? {
        let mode: TradeMode = settings.paperMode ? .paper : .real
        let week = RiskGuard.lastSevenDays(trades.trades, mode: mode, now: Date())
        guard week.count > 0, week.r <= -settings.weeklyLossLimitR else { return nil }
        return "Losing week (\(String(format: "%+.1f", week.r))R) — the risk guard suggests a pause"
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        return profile.firstName.isEmpty ? part : "\(part), \(profile.firstName)"
    }

    private var realOpen: [Trade] { trades.trades.filter { $0.mode == .real && $0.status == .open } }
    private var pending: [Trade] { trades.trades.filter { $0.mode == .real && $0.status == .upcoming } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if settings.paperMode {
                    Label("Paper mode is on for new trades — the dashboard shows your real-money trades", systemImage: "doc.text")
                        .font(.footnote.weight(.semibold)).foregroundStyle(palette.accent)
                        .padding(.horizontal, 12).padding(.vertical, 6).floatingGlass(in: Capsule())
                }
                if !dash.urgent.isEmpty { itemsCard("Urgent — do this now", dash.urgent, color: palette.down, icon: "exclamationmark.octagon.fill", acknowledge: true) }
                if !dash.important.isEmpty { itemsCard("Important", dash.important, color: palette.warning, icon: "exclamationmark.triangle.fill") }
                if !dash.actions.isEmpty { itemsCard("Actions to take", dash.actions, color: palette.accent, icon: "checklist") }
                if dash.items.isEmpty, dash.updatedAt != nil {
                    Label("Nothing needs you right now. Stops are in place and nothing is due.", systemImage: "checkmark.seal.fill")
                        .font(.callout).foregroundStyle(palette.up).dataCard()
                }
                moneyCard
                tradesCard
                pendingCard
                risksCard
                achievementsCard
                weeklyCard
                moversCard
                hotAndAnalyses
            }
            .padding()
        }
        .skinScreen()
        .background(palette.background)
        .navigationTitle("Home")
        .refreshable { await refresh() }
        .sheet(item: $resume) { AnalyseSheet(instrument: $0) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { NotificationHistoryView() } label: {
                    Image(systemName: dash.urgent.isEmpty ? "bell" : "bell.badge.fill")
                        .foregroundStyle(dash.urgent.isEmpty ? palette.accent : palette.down)
                        .symbolEffect(.bounce, value: dash.urgent.count)
                }
                .accessibilityLabel(dash.urgent.isEmpty ? "Notification history" : "Notification history, \(dash.urgent.count) urgent")
            }
        }
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func refresh() async {
        await dash.refresh(trades: trades.trades, market: market, sync: upstoxSync, watch: investWatch, investments: investments,
                           monitor: monitor, settings: settings, mixDue: mix.enabled && mix.isDue)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            NavigationLink { ProfileView() } label: { ProfileAvatar(size: 52) }
                .buttonStyle(.plain)
            TimelineView(.periodic(from: .now, by: 30)) { ctx in
                VStack(alignment: .leading, spacing: 2) {
                    Text(greeting).font(.title3.weight(.semibold)).foregroundStyle(palette.textPrimary)
                    Text(ctx.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) + " · " + ctx.date.formatted(date: .omitted, time: .shortened))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    Label(MarketClock.line(ctx.date), systemImage: clockIcon(ctx.date))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MarketClock.phase(ctx.date) == .open ? palette.up :
                                         MarketClock.phase(ctx.date) == .closingAuction ? palette.warning : palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .dataCard()
    }

    private func clockIcon(_ d: Date) -> String {
        switch MarketClock.phase(d) {
        case .open: "clock.badge.checkmark"
        case .closingAuction, .preOpen: "hourglass"
        default: "moon.zzz"
        }
    }

    // MARK: Urgent / important / actions

    private func itemsCard(_ title: String, _ items: [DashItem], color: Color, icon: String, acknowledge: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon).font(.headline).foregroundStyle(color)
                Spacer()
                Text("\(items.count)").font(.headline.monospacedDigit()).foregroundStyle(color)
            }
            ForEach(items) { item in
                NavigationLink { destination(item.link) } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: item.systemImage).foregroundStyle(color).frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.callout.weight(.semibold)).foregroundStyle(palette.textPrimary)
                                .multilineTextAlignment(.leading)
                            Text(item.detail).font(.caption).foregroundStyle(palette.textSecondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        if item.link != .none { Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.textSecondary) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(item.link == .none)
            }
            if acknowledge {
                if dash.red {
                    Button { withAnimation { dash.acknowledgeAll() } } label: {
                        Label("I've seen these — calm the red for today", systemImage: "hand.raised")
                            .font(.callout.weight(.semibold))
                    }
                    .tint(color)
                } else {
                    Text("Acknowledged for today. These stay here until they are fixed.").font(.caption2).foregroundStyle(palette.textSecondary)
                }
            }
        }
        .dataCard()
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(color.opacity(acknowledge ? 0.6 : 0), lineWidth: 1.5))
    }

    @ViewBuilder
    private func destination(_ link: DashItem.Link) -> some View {
        switch link {
        case .trade(let id): TradeDetailView(tradeID: id, prices: dash.prices)
        case .upstox: UpstoxSyncView()
        case .alerts: AlertsSettingsView()
        case .investments: InvestmentListView()
        case .marketData: MarketDataSettingsView()
        case .mix: SteadyMixView()
        case .none: EmptyView()
        }
    }

    // MARK: Money

    @ViewBuilder
    private var moneyCard: some View {
        let sums = PortfolioMath.summaries(trades.trades, mode: .real, prices: { dash.prices.price($0) }, capital: settings.capital)
        if let s = sums.first(where: { $0.currency == "INR" }) ?? sums.first {
            PortfolioSummaryCard(summary: s)
            let pace = MonthPace.build(trades.trades)
            VStack(alignment: .leading, spacing: 10) {
                Label("This month", systemImage: "calendar").font(.headline)
                HStack(alignment: .top) {
                    metric("Today", money(pace.today, "INR", signed: true), color: pace.today >= 0 ? palette.up : palette.down)
                    metric("Month so far", money(pace.month, "INR", signed: true), color: pace.month >= 0 ? palette.up : palette.down)
                }
                HStack(alignment: .top) {
                    metric("Average per trading day", pace.perDay.map { money($0, "INR", signed: true) } ?? "—",
                           sub: "\(pace.daysElapsed) of \(pace.daysInMonth) trading days")
                    metric("Pace for the month", pace.pace.map { money($0, "INR", signed: true) } ?? "—",
                           color: (pace.pace ?? 0) >= 0 ? palette.up : palette.down)
                }
                Text(pace.month >= 0
                     ? "If the rest of the month goes like the days so far. A pace, not a promise — one big day or loss moves it a lot."
                     : "Below zero so far, mostly charges on new buys. A pace, not a promise: it turns as targets are booked.")
                    .font(.caption2).foregroundStyle(palette.textSecondary)
            }
            .dataCard()
        }
    }

    private func metric(_ title: String, _ value: String, sub: String? = nil, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(palette.textSecondary)
            Text(value).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(color ?? palette.textPrimary)
            if let sub { Text(sub).font(.caption2).foregroundStyle(palette.textSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Trades

    /// The list's word on an investment: HOLD, WATCH (out of its uptrend since the list — decide at the review) or SELL.
    private func investmentLabel(_ t: Trade) -> String? {
        guard t.isInvestment else { return nil }
        let key = UpstoxReconciler.productKey(t.instrument.id)
        guard let list = investments.latest, list.ranks != nil else { return investWatch.lostUptrend.contains(key) ? "WATCH" : "HOLD" }
        switch InvestmentBuilder.verdict(list, key: key, lostUptrend: investWatch.lostUptrend).action {
        case .sell: return "SELL"
        case .watch: return "WATCH"
        case .hold: return "HOLD"
        case .buy, .full, .swing, .outside: return nil
        }
    }

    @ViewBuilder
    private var tradesCard: some View {
        let open = realOpen.sorted { a, b in
            if a.isInvestment != b.isInvestment { return !a.isInvestment }
            return a.instrument.symbol < b.instrument.symbol
        }
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Your trades").font(.headline)
                    Spacer()
                    Text("\(open.filter { !$0.isInvestment }.count) trades · \(open.filter(\.isInvestment).count) investments")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                }
                ForEach(open) { t in
                    NavigationLink { TradeDetailView(tradeID: t.id, prices: dash.prices) } label: {
                        DashTradeCard(trade: t, price: dash.prices.price(t.instrument), investmentLabel: investmentLabel(t))
                    }
                    .buttonStyle(.plain)
                }
            }
            .dataCard()
        }
    }

    @ViewBuilder
    private var pendingCard: some View {
        if !pending.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Label("Waiting to buy", systemImage: "cart").font(.headline)
                ForEach(pending) { t in
                    NavigationLink { TradeDetailView(tradeID: t.id, prices: dash.prices) } label: {
                        DashTradeCard(trade: t, price: dash.prices.price(t.instrument))
                    }
                    .buttonStyle(.plain)
                }
                Text("Buy only inside the entry zone, then place the GTT stop the same day (it works once the shares settle).")
                    .font(.caption2).foregroundStyle(palette.textSecondary)
            }
            .dataCard()
        }
    }

    // MARK: Risks

    @ViewBuilder
    private var risksCard: some View {
        let sums = PortfolioMath.summaries(trades.trades, mode: .real, prices: { dash.prices.price($0) }, capital: settings.capital)
        if let s = sums.first(where: { $0.currency == "INR" }) {
            let total = s.holdings.reduce(0) { $0 + ($1.value ?? $1.cost) }
            let biggest = s.holdings.max { ($0.value ?? $0.cost) < ($1.value ?? $1.cost) }
            VStack(alignment: .leading, spacing: 8) {
                Label("Risks", systemImage: "shield.lefthalf.filled").font(.headline)
                riskRow("If every stop is hit", s.openRisk > 0 ? "−" + money(s.openRisk, "INR") : "No open risk",
                        warn: (s.openRiskPercentOfCapital ?? 0) > 6)
                if s.investmentValue > 0 {
                    riskRow("Investments without a stop", money(s.investmentValue, "INR"), warn: false)
                }
                if let b = biggest, total > 0 {
                    let pct = (b.value ?? b.cost) / total * 100
                    riskRow("Biggest position", "\(b.trade.instrument.symbol) · \(Int(pct.rounded()))% of the money in the market", warn: pct > 25)
                }
                if let m = investWatch.state.market {
                    riskRow("Market", m.line, warn: m.below200 || m.depth > 0)
                }
                if let losing = losingWeek { riskRow("Risk guard", losing, warn: true) }
                if monitor.isPaired, monitor.lastStatusAt != nil, !monitor.isOnline {
                    riskRow("Alerts", "PC monitor offline — no alerts while the app is closed", warn: true)
                }
            }
            .dataCard()
        }
    }

    private func riskRow(_ title: String, _ value: String, warn: Bool) -> some View {
        HStack(alignment: .top) {
            Image(systemName: warn ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(warn ? palette.warning : palette.up).frame(width: 20)
            Text(title).font(.callout).foregroundStyle(palette.textSecondary)
            Spacer(minLength: 8)
            Text(value).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(warn ? palette.warning : palette.textPrimary)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: Achievements

    @ViewBuilder
    private var achievementsCard: some View {
        let a = Achievements.build(trades.trades)
        if a.closed > 0 || a.targetsHit > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Label("Achievements", systemImage: "trophy.fill").font(.headline).foregroundStyle(palette.up)
                HStack(alignment: .top) {
                    metric("Winning trades", "\(a.wins) of \(a.closed)", sub: a.winRate.map { "\(Int($0.rounded()))% won" })
                    metric("Targets booked", "\(a.targetsHit)")
                    metric("Win streak", "\(a.streak)")
                }
                if let best = a.best {
                    Label("Best trade: \(best.symbol) \(money(best.amount, "INR", signed: true))", systemImage: "star.fill")
                        .font(.callout).foregroundStyle(palette.up)
                }
                ForEach(Array(a.recentWins.enumerated()), id: \.offset) { _, w in
                    HStack {
                        Text(w.symbol).font(.callout.weight(.semibold))
                        Text(w.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text(money(w.amount, "INR", signed: true)).font(.callout.monospacedDigit()).foregroundStyle(palette.up)
                    }
                }
            }
            .dataCard()
        }
    }

    // MARK: Weekly review

    private var weeklyCard: some View {
        let r = WeeklyReview.build(trades: trades.trades, stops: upstoxSync.plan?.stops ?? [])
        return NavigationLink { WeeklyReviewView() } label: {
            HStack(spacing: 12) {
                Image(systemName: "list.clipboard.fill").font(.title2).foregroundStyle(r.broken.isEmpty ? palette.up : palette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Weekly review").font(.headline).foregroundStyle(palette.textPrimary)
                    Text("This week \(money(r.result, "INR", signed: true)) after charges · \(r.followed.count) rules held, \(r.broken.count) broke")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                    if let one = r.oneThing, one.state == .broken {
                        Text("Fix: \(one.title)").font(.caption.weight(.semibold)).foregroundStyle(palette.down)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(palette.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .dataCard()
    }

    // MARK: Top movers

    @ViewBuilder
    private var moversCard: some View {
        if settings.topMovers, let day = movers.latest {
            NavigationLink { TopMoversView() } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Top movers · \(day.at.formatted(date: .abbreviated, time: .omitted))", systemImage: "arrow.up.forward.circle.fill")
                            .font(.headline).foregroundStyle(palette.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(palette.textSecondary)
                    }
                    ForEach(day.movers) { m in
                        HStack(alignment: .firstTextBaseline) {
                            Text(m.symbol).font(.callout.weight(.semibold)).foregroundStyle(palette.textPrimary)
                            Text(m.reason ?? "").font(.caption).foregroundStyle(palette.textSecondary).lineLimit(1)
                            Spacer(minLength: 6)
                            Text(String(format: "%+.2f%%", m.percent)).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(palette.up)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .dataCard()
        }
    }

    // MARK: Hot trades and analyses

    @ViewBuilder
    private var hotAndAnalyses: some View {
        NavigationLink {
            HotTradesView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "flame.fill").font(.title2).foregroundStyle(palette.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Hot trades").font(.headline).foregroundStyle(palette.textPrimary)
                    Text(hotSubtitle).font(.caption).foregroundStyle(palette.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(palette.textSecondary)
            }
        }
        .buttonStyle(.plain)
        .dataCard()

        let unfinished = analyses.interrupted.filter { Date().timeIntervalSince($0.startedAt) < AnalysisStore.resumeHours * 3600 }
        if !unfinished.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Unfinished analyses", systemImage: "pause.circle").font(.headline).foregroundStyle(palette.warning)
                ForEach(unfinished) { r in
                    Button { resume = r.instrument } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.instrument.symbol) · \(r.profile.title)").font(.callout.weight(.semibold)).foregroundStyle(palette.textPrimary)
                                Text("\(r.stages.filter { $0.status == .done }.count) stages done · $\(String(format: "%.2f", r.totalCostUSD)) spent · \(r.startedAt.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption).foregroundStyle(palette.textSecondary)
                            }
                            Spacer()
                            Text("Resume").font(.callout.weight(.semibold)).foregroundStyle(palette.accent)
                        }
                    }
                    .buttonStyle(.plain)
                }
                Text("Stopped when the app was closed or left in the background. Resuming keeps the finished stages and runs only the rest.")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
            .dataCard()
        }

        if !analyses.runs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent analyses").font(.headline).foregroundStyle(palette.textPrimary)
                ForEach(Array(analyses.runs.prefix(5))) { run in
                    NavigationLink {
                        AnalysisReportView(run: run).navigationTitle(run.instrument.symbol)
                    } label: { AnalysisRow(run: run) }
                    .buttonStyle(.plain)
                }
                Text("AI spend this month: $\(String(format: "%.2f", analyses.monthToDateCost))")
                    .font(.caption).foregroundStyle(palette.textSecondary)
                NavigationLink { ReportCardView() } label: {
                    HStack {
                        Label("Report card", systemImage: "checkmark.seal")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        Text(reportCardSummary).font(.caption).foregroundStyle(palette.textSecondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(palette.textSecondary)
                    }
                }
                .buttonStyle(.plain)
            }
            .dataCard()
        }
    }
}

/// Score preview and setup checklist (moved from Home to Settings in 0.21).
struct GettingStartedView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(ModelCatalog.self) private var catalog
    @Environment(MarketStore.self) private var market
    @State private var demoScore = 712

    private var connectedCount: Int {
        AIProviderKind.allCases.filter { catalog.hasKey[$0] == true }.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Setup").font(.headline).foregroundStyle(palette.textPrimary)
                    SetupRow(done: connectedCount > 0,
                             title: "Connect an AI provider",
                             detail: connectedCount > 0 ? "\(connectedCount) connected" : "Settings → AI Providers")
                    SetupRow(done: settings.tierAssignments.count == ModelTier.allCases.count,
                             title: "Choose Fast / Balanced / Deep models",
                             detail: "\(settings.tierAssignments.count) of 3 tiers set")
                    SetupRow(done: market.upstoxLoggedIn,
                             title: "Connect Indian markets (Upstox)",
                             detail: market.upstoxLoggedIn ? "Logged in for today"
                                : (market.hasUpstoxKeys ? "Log in today: Settings → Market Data" : "Settings → Market Data"))
                    SetupRow(done: market.hasTwelveDataKey,
                             title: "Connect US stocks, forex & gold",
                             detail: market.hasTwelveDataKey ? "Twelve Data connected" : "Settings → Market Data")
                }
                .dataCard()

                VStack(alignment: .leading, spacing: 12) {
                    Text("Score preview").font(.headline).foregroundStyle(palette.textPrimary)
                    ScoreGauge(score: demoScore, caption: "Sample only — run a real analysis from any product in Markets")
                        .frame(maxWidth: 360)
                        .frame(maxWidth: .infinity)
                    Slider(value: Binding(get: { Double(demoScore) }, set: { demoScore = Int($0) }),
                           in: 10...1000, step: 1)
                        .accessibilityLabel("Sample score")
                    Text("Drag to see how the verdict bands and colours behave in this theme.")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                }
                .dataCard()
            }
            .padding()
        }
        .skinScreen()
        .background(palette.background)
        .navigationTitle("Setup & score preview")
    }
}

private struct SetupRow: View {
    @Environment(\.palette) private var palette
    let done: Bool
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? palette.up : palette.neutral)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(palette.textPrimary)
                Text(detail).font(.caption).foregroundStyle(palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
