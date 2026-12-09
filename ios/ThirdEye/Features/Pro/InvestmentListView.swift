import SwiftUI

/// Pro mode → Investment list: the strongest NIFTY 200 stocks over twelve months, rebuilt once a month in code
/// (no AI), with a fundamentals check per stock when you ask for one, and its result next to NIFTY 50.
struct InvestmentListView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MarketStore.self) private var market
    @Environment(InvestmentStore.self) private var store
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(TradeStore.self) private var trades
    @Environment(AnalysisStore.self) private var analyses
    @Environment(InvestmentWatchStore.self) private var watch
    @Environment(MonitorStore.self) private var monitor
    @Environment(MixStore.self) private var mix
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var confirmCheck: InvestmentEntry?
    @State private var analyse: Instrument?
    @State private var syncing = false
    @State private var topUpText = ""

    /// Open swing trades in Third Eye (their own plan decides, not the list).
    private var swingKeys: Set<String> {
        Set(trades.trades.filter { ($0.status == .open || $0.status == .upcoming) && $0.mode == .real && !$0.isInvestment && !$0.takeProfits.isEmpty }
            .map { UpstoxReconciler.productKey($0.instrument.id) })
    }

    private func advice(_ list: InvestmentList) -> (entries: [String: InvestmentAdvice], holdings: [(key: String, symbol: String, advice: InvestmentAdvice)]) {
        InvestmentBuilder.advice(list, held: upstoxSync.heldShares ?? [:], swing: swingKeys, lostUptrend: watch.lostUptrend)
    }

    private let universe = IndiaUniverse.nifty200
    private var estimate: Double { InvestmentStore.fundamentalsEstimate(settings: settings) }

    var body: some View {
        List { Group {
            buildSection
            if let list = store.latest {
                let a = advice(list)
                changesSection(list, advice: a)
                topUpSection(list)
                actionSection(list, holdings: a.holdings)
                dailySection(list)
                listSection(list, advice: a.entries)
                returnSection(list)
            }
            if store.lists.count > 1 { earlierSection }
            Section("Read this first") {
                note("This is a list to research from, not a recommendation to buy. Third Eye is a personal analytical tool, not investment advice.")
                note("Ranking by 12-month strength worked over 15 years of NIFTY 200 prices: the top 15 beat the average stock in the following weeks, in each third of the period. It is weakest among the 50 largest shares and strongest in the rest of the 200.")
                note("It also has bad years. NSE's own Nifty200 Momentum 30 index, built on the same idea, returned about 16.8% a year since 2005 and about 7% a year over the last five years, and fell about 9% in the year to October 2026.")
                note("Strong stocks fall hardest when the market turns. Spread the money over many names, keep any one of them small, and check the fundamentals before buying.")
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Investment list")
        .confirmationDialog(confirmCheck.map { "Check the fundamentals of \($0.instrument.symbol)? One AI call on your Balanced model with web search, about $\(String(format: "%.2f", estimate)), charged to your AI account." } ?? "",
                            isPresented: Binding(get: { confirmCheck != nil }, set: { if !$0 { confirmCheck = nil } }),
                            titleVisibility: .visible) {
            Button("Check fundamentals") {
                guard let entry = confirmCheck, let list = store.latest else { return }
                Task { await store.checkFundamentals(listID: list.id, instrumentID: entry.instrument.id, settings: settings) }
            }
        }
        .sheet(item: $analyse) { AnalyseSheet(instrument: $0, startProfile: .longTerm) }
        .task {
            if let list = store.latest, store.returns[list.id] == nil { await store.refreshReturns(list, market: market) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(palette.textSecondary)
    }

    // MARK: Build

    private var buildSection: some View {
        Section {
            if case .screening(let done, let total) = store.phase {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Reading charts \(done + 1) of \(total)…")
                }
                Button("Stop", role: .destructive) { store.cancel() }
            } else {
                Button {
                    store.build(universe: universe, market: market)
                } label: {
                    Label(InvestmentBuilder.isDue(store.latest) ? "Build this month's list" : "Rebuild this month's list", systemImage: "list.star")
                        .font(.body.weight(.semibold))
                }
                .disabled(!market.upstoxLoggedIn)
                if !market.upstoxLoggedIn {
                    Text("Needs Upstox logged in today (Settings → Market Data).").font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
            if case .failed(let message) = store.phase {
                Label(message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(palette.warning)
            }
        } header: {
            ProHeader(title: "\(universe.title) · strongest 15")
        } footer: {
            Text("Free: code reads the daily chart of every \(universe.title) share (about two minutes) and keeps the \(InvestmentBuilder.size) with the highest 12-month return (the last month left out) among those above their 200-day average with the 50-day above the 200-day. One list a month is enough — in the test the list was changed monthly.")
        }
    }

    // MARK: Result since the list

    @ViewBuilder
    private func returnSection(_ list: InvestmentList) -> some View {
        Section {
            if let r = store.returns[list.id] {
                LabeledContent("The list (equal amounts)") {
                    Text(String(format: "%+.2f%%", r.listPct)).monospacedDigit().foregroundStyle(r.listPct >= 0 ? palette.up : palette.down)
                }
                LabeledContent("NIFTY 50") {
                    Text(r.niftyPct.map { String(format: "%+.2f%%", $0) } ?? "—").monospacedDigit()
                }
                if let n = r.niftyPct {
                    LabeledContent("Difference") {
                        Text(String(format: "%+.2f points", r.listPct - n)).monospacedDigit()
                            .foregroundStyle(r.listPct - n >= 0 ? palette.up : palette.down)
                    }
                }
            } else {
                Text(store.updatingReturns ? "Reading prices…" : "Prices not read yet.").font(.callout).foregroundStyle(palette.textSecondary)
            }
            Button {
                Task { await store.refreshReturns(list, market: market) }
            } label: {
                Label(store.updatingReturns ? "Updating…" : "Update prices", systemImage: "arrow.clockwise")
            }
            .disabled(store.updatingReturns || !market.upstoxLoggedIn)
        } header: {
            Text("Since \(list.at.formatted(date: .abbreviated, time: .omitted))")
        } footer: {
            Text("Price change only, before charges and dividends, from the prices on the day the list was made. A few weeks say nothing — judge it over many months.")
        }
    }

    // MARK: Daily check

    @ViewBuilder
    private func dailySection(_ list: InvestmentList) -> some View {
        Section {
            if let m = watch.state.market {
                Label {
                    Text(m.line).font(.callout)
                } icon: {
                    Image(systemName: m.depth == 2 ? "exclamationmark.octagon.fill" : (m.below200 || m.depth == 1) ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(m.depth == 2 ? palette.down : (m.below200 || m.depth == 1) ? palette.warning : palette.up)
                }
                Text(marketAdvice(m)).font(.caption).foregroundStyle(palette.textSecondary)
            }
            ForEach(watch.state.rows) { r in
                HStack(spacing: 8) {
                    Image(systemName: r.trend.map { $0.up ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill" } ?? "questionmark.circle")
                        .foregroundStyle(r.trend.map { $0.up ? palette.up : palette.down } ?? palette.textSecondary)
                    Text(r.symbol).font(.callout.weight(.semibold))
                    Spacer()
                    Text(r.trend.map { $0.up ? "in its uptrend" : "out of its uptrend → SELL" } ?? (r.error ?? "—"))
                        .font(.caption).foregroundStyle(r.trend.map { $0.up ? palette.textSecondary : palette.down } ?? palette.textSecondary)
                        .lineLimit(2).multilineTextAlignment(.trailing)
                }
            }
            if watch.state.rows.isEmpty && watch.state.market != nil {
                Text("No investments to check yet. Holdings are added here once they are in Trades as investments (or read from Upstox).")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
            Button {
                Task {
                    await watch.checkDue(trades: trades.trades, list: store.latest, held: upstoxSync.heldShares, market: market,
                                         notify: !monitor.checksHoldings, force: true)
                }
            } label: {
                Label(watch.running ? "Checking…" : "Check now", systemImage: "waveform.path.ecg")
            }
            .disabled(watch.running || !market.upstoxLoggedIn)
            Label(pcLine, systemImage: monitor.checksHoldings ? "desktopcomputer" : "iphone")
                .font(.caption).foregroundStyle(palette.textSecondary)
        } header: {
            ProHeader(title: "Daily check" + (watch.state.lastCheck.map { " · \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""))
        } footer: {
            Text("After every close the uptrend of each investment you hold is checked again — the same test the list uses (above the 200-day average, 50-day above the 200-day). One that fails turns SELL at once, with a notification, instead of waiting for the next list. NIFTY 50 is checked too: below its 50-day average new trades get half size, below its 200-day or 10% under its high new BUYs pause, 20% under its high is a bear market. The rank (top \(InvestmentBuilder.keepRank)) is still judged once a month, when you rebuild the list.")
        }
    }

    private var pcLine: String {
        if monitor.checksHoldings {
            return "Your PC also runs this check at 15:50 every trading day and sends the alerts, even when Third Eye is closed."
        }
        if monitor.isPaired && monitor.isOnline {
            return "Update the PC monitor to 0.11 so it runs this check at 15:50 even when Third Eye is closed. Until then it runs when you open the app."
        }
        return "Runs when you open Third Eye after 15:40. Connect the PC monitor (Settings → Alerts) to get these alerts even when the app is closed."
    }

    private func marketAdvice(_ m: InvestmentWatch.Market) -> String {
        if m.depth == 2 { return "Bear market: no new BUYs. Sell holdings that lost their uptrend now; keep the ones still in it." }
        if m.below200 || m.depth == 1 { return "Pause new BUYs until NIFTY is back above its 200-day average. Holdings follow their own check." }
        if m.below50 { return "A weaker market: new trades at half size in Pro mode. Nothing to do on investments." }
        return "Market in good shape: follow the labels as they are."
    }

    // MARK: The list

    // MARK: What to do this month

    @ViewBuilder
    private func actionSection(_ list: InvestmentList, holdings: [(key: String, symbol: String, advice: InvestmentAdvice)]) -> some View {
        Section {
            if !upstoxSync.addedInvestments.isEmpty {
                Label("Now in Trades as investments: \(upstoxSync.addedInvestments.joined(separator: ", ")).", systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(palette.up)
            }
            if list.ranks == nil {
                Label("This list was built before Buy/Hold/Sell existed. Rebuild it once to get the labels.", systemImage: "arrow.clockwise")
                    .font(.callout).foregroundStyle(palette.warning)
            } else if upstoxSync.heldShares == nil {
                Text("Read your Upstox holdings to see what to hold or sell. Until then every stock on the list shows as if you held none of them.")
                    .font(.callout).foregroundStyle(palette.textSecondary)
            } else if holdings.isEmpty {
                Text("None of your other Upstox holdings needs a decision from this list.").font(.callout).foregroundStyle(palette.textSecondary)
            }
            ForEach(holdings, id: \.key) { h in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        actionChip(h.advice.action)
                        Text(h.symbol).font(.callout.weight(.semibold))
                        Spacer()
                        if let i = instrument(h.symbol) {
                            Button("Analyse") { analyse = i }.font(.caption.weight(.semibold)).buttonStyle(.borderless)
                        }
                    }
                    Text(h.advice.reason).font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
            Button {
                syncing = true
                Task {
                    await upstoxSync.sync(trades: trades, market: market, settings: settings, investments: store.latest)
                    syncing = false
                }
            } label: {
                Label(syncing ? "Reading Upstox…" : "Read my Upstox holdings", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(syncing || !market.upstoxLoggedIn)
        } header: {
            ProHeader(title: "What to do this month")
        } footer: {
            Text("The rule, once a month after rebuilding the list: BUY the list's stocks you don't hold, up to \(InvestmentBuilder.size) stocks in all. HOLD what you own while it stays among the strongest \(InvestmentBuilder.keepRank) and in its uptrend. SELL what falls out of the top \(InvestmentBuilder.keepRank) or out of its uptrend. Nothing in between — no stop-loss and no target; the monthly check is the exit. Your swing trades are left to their own plans. When an order fills, the holding is added to Trades as an investment by itself (checked every 10 minutes while the app is open): it shows in Portfolio, with no stop or target alerts and no AI re-checks. In the 2012–2026 test, keeping to the top 20 earned about the same as replacing everything that left the top 15, with a quarter fewer trades.")
        }
    }

    // MARK: This month's changes (0.29.0)

    /// What you paid for each investment you hold (product key → rupees), to size the BUY against a SELL.
    private var investedByKey: [String: Double] {
        var out: [String: Double] = [:]
        for t in trades.trades where t.isInvestment && t.status == .open && t.mode == .real {
            out[UpstoxReconciler.productKey(t.instrument.id), default: 0] += TradeMath.summary(t, lastPrice: nil).invested
        }
        return out
    }

    @ViewBuilder
    private func changesSection(_ list: InvestmentList,
                                advice: (entries: [String: InvestmentAdvice], holdings: [(key: String, symbol: String, advice: InvestmentAdvice)])) -> some View {
        if list.ranks != nil, upstoxSync.heldShares != nil {
            let c = InvestmentBuilder.changes(list, advice: advice, invested: investedByKey)
            Section {
                if c.nothingToDo {
                    Label("No changes this month. Hold everything.", systemImage: "checkmark.circle.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(palette.up)
                }
                ForEach(c.swaps) { s in swapRow(s) }
                if !c.watch.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Chip(text: "WATCH \(c.watch.count)", color: palette.warning)
                            Text(c.watch.joined(separator: ", ")).font(.callout.weight(.semibold))
                        }
                        Text("Out of its uptrend since the list was made. Nothing to do now; it is decided at the next monthly review.")
                            .font(.caption).foregroundStyle(palette.textSecondary)
                    }
                }
                if !c.hold.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Chip(text: "HOLD \(c.hold.count)", color: palette.accent)
                        Text(c.hold.joined(separator: ", ")).font(.callout).foregroundStyle(palette.textSecondary)
                    }
                }
            } header: {
                ProHeader(title: "This month · sell \(c.sells) · buy \(c.buys) · hold \(c.hold.count + c.watch.count)")
            } footer: {
                Text("Each SELL stands beside the BUY its money goes into (the strongest new stock first). Place the sell and the buy on the same morning, as delivery limit orders near the price, then tap Read my Upstox holdings. Share counts use what you paid for the stock being sold and the BUY's price when the list was made, so they are approximate.")
            }
        }
    }

    // MARK: Top-up (0.30.0)

    @ViewBuilder
    private func topUpSection(_ list: InvestmentList) -> some View {
        if list.ranks != nil, upstoxSync.heldShares != nil {
            let cash = upstoxSync.funds?.available ?? 0
            let amount = Double(topUpText.filter { $0.isNumber || $0 == "." }) ?? cash
            let mixHoldings = SteadyMix.holdings(upstoxSync.positions)
            let mixValue = mix.enabled ? SteadyMix.plan(holdings: mixHoldings, prices: mix.planPrices(mixHoldings)).value : 0
            let held = InvestmentTopUp.holdings(list, positions: upstoxSync.positions, lostUptrend: watch.lostUptrend, swing: swingKeys)
            let plan = InvestmentTopUp.plan(cash: amount, mixValue: mixValue, otherValue: SteadyMix.otherValue(upstoxSync.positions),
                                            targetPercent: mix.enabled ? mix.shareTarget : 0, holdings: held)
            Section {
                HStack {
                    Text("Money to add")
                    Spacer()
                    TextField(cash > 0 ? GTTAdvisor.q(cash.rounded(.down)) : "Amount", text: $topUpText)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit()
                }
                if let plan {
                    if plan.toMix >= 1 {
                        NavigationLink { SteadyMixView() } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Chip(text: "TOP UP", color: palette.accent)
                                    Text("Steady mix").font(.callout.weight(.semibold))
                                    Spacer(minLength: 0)
                                    Text(money(plan.toMix, "INR")).font(.callout.monospacedDigit())
                                }
                                Text("First, to reach your \(mix.shareTarget)% split. Type this amount in Steady mix → Money to add; it splits it between gold, liquid and US shares.")
                                    .font(.caption).foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                    ForEach(plan.buys) { b in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Chip(text: "TOP UP", color: palette.up)
                                Text(b.symbol).font(.callout.weight(.semibold))
                                Spacer(minLength: 0)
                                Text("\(GTTAdvisor.q(b.shares)) × \(plainPrice(b.price))").font(.callout.monospacedDigit())
                            }
                            Text("≈ \(money(b.amount, "INR")); it becomes about \(money(b.valueAfter, "INR")).")
                                .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                        }
                    }
                    if plan.toMix < 1 && plan.buys.isEmpty {
                        Text("Not enough for one share of the smallest holding.").font(.caption).foregroundStyle(palette.textSecondary)
                    } else if plan.left >= 1 {
                        Text("\(money(plan.left, "INR")) left over: less than one share of the next stock. Keep it for the next review.")
                            .font(.caption).foregroundStyle(palette.textSecondary)
                    }
                } else {
                    Text("Under \(money(InvestmentTopUp.minimum, "INR")): keep it until there is more, so charges stay small.")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                }
            } header: {
                ProHeader(title: cash >= InvestmentTopUp.minimum ? "Top up · \(money(cash, "INR")) cash at Upstox" : "Top up with new money")
            } footer: {
                Text("Worked out in code, no AI. New money goes first to the Steady mix up to your chosen split, then to the HOLD stocks that are smallest now, filling them up towards equal sizes. The tested rule kept equal amounts in each stock, so this moves you towards it. WATCH, SELL and swing-trade stocks get nothing. Prices are Upstox's from your last holdings read; place delivery limit orders near the price.")
            }
        }
    }

    private func swapRow(_ s: InvestmentSwap) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if let sell = s.sell {
                    Chip(text: "SELL", color: palette.down)
                    Text(sell).font(.callout.weight(.semibold))
                }
                if s.sell != nil && s.buy != nil {
                    Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(palette.textSecondary)
                }
                if let buy = s.buy {
                    Chip(text: "BUY", color: palette.up)
                    Text(buy).font(.callout.weight(.semibold))
                }
                Spacer(minLength: 0)
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            if let reason = s.sellReason { Text(reason).font(.caption).foregroundStyle(palette.textSecondary) }
            if let buy = s.buy {
                if s.sell == nil {
                    Text("A free place: no sale pays for it. Use new money, about the same amount as your other list stocks.")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                } else if let freed = s.money, let units = s.units, let price = s.buyPrice {
                    Text("The sale frees about \(money(freed, "INR")) → about \(GTTAdvisor.q(units)) shares of \(buy) at \(plainPrice(price)).")
                        .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                } else {
                    Text("Buy \(buy) with the money from this sale.").font(.caption).foregroundStyle(palette.textSecondary)
                }
            } else {
                Text("No new stock to buy against it this month: every place is taken, or fewer than \(InvestmentBuilder.size) stocks qualify. Keep the money for the next review.")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func actionChip(_ a: InvestmentAdvice.Action) -> some View {
        switch a {
        case .buy: Chip(text: "BUY", color: palette.up)
        case .full: Chip(text: "LIST FULL", color: palette.neutral)
        case .hold: Chip(text: "HOLD", color: palette.accent)
        case .sell: Chip(text: "SELL", color: palette.down)
        case .watch: Chip(text: "WATCH", color: palette.warning)
        case .swing: Chip(text: "SWING TRADE", color: palette.neutral)
        case .outside: Chip(text: "NOT ON LIST", color: palette.neutral)
        }
    }

    private func instrument(_ symbol: String) -> Instrument? {
        market.index.search(symbol, filter: .indiaStocks, limit: 5)
            .first { $0.symbol.caseInsensitiveCompare(symbol) == .orderedSame && $0.exchange == "NSE" }
    }

    private func listSection(_ list: InvestmentList, advice: [String: InvestmentAdvice]) -> some View {
        Section {
            ShareLink(item: InvestmentShare.whole(list, advice: list.ranks == nil ? [:] : advice)) {
                Label("Share the whole list", systemImage: "square.and.arrow.up")
            }
            ForEach(list.entries) { e in
                entryRow(e, list: list, change: store.returns[list.id]?.byStock[e.instrument.id], advice: list.ranks == nil ? nil : advice[e.instrument.id])
            }
        } header: {
            Text("\(list.universe) · \(list.at.formatted(date: .abbreviated, time: .omitted))")
        } footer: {
            Text("\(list.inUptrend) of \(list.screened) shares were in an uptrend. “12 m” is the return from twelve months ago to one month ago. A fundamentals check costs about $\(String(format: "%.2f", estimate)) per stock and is kept for \(Int(InvestmentBuilder.fundamentalsMaxAgeDays)) days.")
        }
    }

    private func shareText(_ e: InvestmentEntry, list: InvestmentList, advice: InvestmentAdvice?) -> String {
        let key = UpstoxReconciler.productKey(e.instrument.id)
        let trade = trades.trades.first { UpstoxReconciler.productKey($0.instrument.id) == key && ($0.status == .open || $0.status == .upcoming) }
        let run = analyses.latest(for: e.instrument).flatMap { Date().timeIntervalSince($0.startedAt) < 30 * 86_400 ? $0 : nil }
        return InvestmentShare.text(e, list: list, advice: advice, trade: trade, analysis: run)
    }

    private func entryRow(_ e: InvestmentEntry, list: InvestmentList, change: Double?, advice: InvestmentAdvice?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let advice {
                HStack(spacing: 8) {
                    actionChip(advice.action)
                    Text(advice.reason).font(.caption2).foregroundStyle(palette.textSecondary).lineLimit(2)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(e.rank).").font(.callout.monospacedDigit()).foregroundStyle(palette.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.instrument.symbol).font(.callout.weight(.semibold))
                    Text([e.sector, e.belowHigh.map { $0 < 0.05 ? "at its 52-week high" : String(format: "%.1f%% below its high", $0) }]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(palette.textSecondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "12 m %+.0f%%", e.mom12)).font(.callout.monospacedDigit())
                    if let change {
                        Text(String(format: "since %+.1f%%", change)).font(.caption2.monospacedDigit())
                            .foregroundStyle(change >= 0 ? palette.up : palette.down)
                    } else {
                        Text("at \(plainPrice(e.price))").font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    }
                }
            }
            fundamentals(e)
            if let last = analyses.latest(for: e.instrument), Date().timeIntervalSince(last.startedAt) < 30 * 86_400 {
                // The analysis you already paid for: open it instead of running a new one.
                NavigationLink {
                    AnalysisReportView(run: last).navigationTitle(last.instrument.symbol)
                } label: {
                    let v = Verdict(rawValue: last.verdict ?? "") ?? .noTrade
                    Label("Analysis \(last.startedAt.formatted(date: .abbreviated, time: .omitted)): \(v.title) · \(last.composite ?? 0)\(last.grade.map { " · \($0)" } ?? "") — open",
                          systemImage: "doc.text.magnifyingglass")
                        .font(.caption.weight(.semibold))
                }
            }
            if analyses.resumable(for: e.instrument) != nil {
                Button { analyse = e.instrument } label: {
                    Label("Resume the unfinished analysis", systemImage: "play.circle").font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            } else {
                Button {
                    analyse = e.instrument
                } label: {
                    Label(analyses.latest(for: e.instrument) == nil ? "Full analysis (Long-term)" : "New full analysis", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
            ShareLink(item: shareText(e, list: list, advice: advice)) {
                Label("Share", systemImage: "square.and.arrow.up").font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private func fundamentals(_ e: InvestmentEntry) -> some View {
        let id = e.instrument.id
        if store.checking.contains(id) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking fundamentals…").font(.caption).foregroundStyle(palette.textSecondary)
            }
        } else if let values = e.fundamentals, let at = e.fundamentalsAt {
            DisclosureGroup {
                let rows = Fundamentals.rows(values)
                if rows.isEmpty {
                    Text("No figures were found on the pages read.").font(.caption).foregroundStyle(palette.textSecondary)
                }
                ForEach(rows.indices, id: \.self) { n in
                    HStack {
                        Text(rows[n].label).font(.caption).foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text(rows[n].value).font(.caption.monospacedDigit())
                    }
                }
                if let asOf = Fundamentals.asOf(values) {
                    Text("Figures for \(asOf)").font(.caption2).foregroundStyle(palette.textSecondary)
                }
                if let text = e.fundamentalsNote, !text.isEmpty { Text(text).font(.caption) }
                if e.fundamentalsSearched == false {
                    Label("From the model's memory, not a live search — the figures may be out of date.", systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(palette.warning)
                }
                ForEach(e.sources ?? [], id: \.self) { s in
                    Button {
                        if let url = URL(string: s.url) { openURL(url) }
                    } label: {
                        Text(s.title).font(.caption2).multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.borderless)
                }
                Text("Checked \(at.formatted(date: .abbreviated, time: .omitted))\(e.fundamentalsCost.map { String(format: " · $%.3f", $0) } ?? ""). AI-read figures can be wrong — confirm them in the company's own results.")
                    .font(.caption2).foregroundStyle(palette.textSecondary)
            } label: {
                Text("Fundamentals\(e.fundamentalsScore.map { " · leadership & governance score \($0)" } ?? "")")
                    .font(.caption.weight(.semibold))
            }
        } else {
            Button {
                confirmCheck = e
            } label: {
                Label("Check fundamentals", systemImage: "doc.text.magnifyingglass").font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            if let error = store.errors[id] {
                Text(error).font(.caption2).foregroundStyle(palette.warning)
            }
        }
    }

    // MARK: Earlier lists

    private var earlierSection: some View {
        Section("Earlier lists") {
            ForEach(store.lists.dropFirst()) { list in
                DisclosureGroup {
                    ForEach(list.entries) { e in
                        HStack {
                            Text("\(e.rank). \(e.instrument.symbol)").font(.caption)
                            Spacer()
                            Text(String(format: "12 m %+.0f%% · at %@", e.mom12, plainPrice(e.price))).font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(list.at.formatted(date: .abbreviated, time: .omitted)).font(.callout)
                        Text(list.entries.prefix(5).map(\.instrument.symbol).joined(separator: ", ") + "…")
                            .font(.caption2).foregroundStyle(palette.textSecondary)
                    }
                }
            }
        }
    }
}
