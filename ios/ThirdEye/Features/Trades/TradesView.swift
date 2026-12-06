import SwiftUI

struct TradesView: View {
    @Environment(TradeStore.self) private var store
    @Environment(MarketStore.self) private var market
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @State private var prices = PriceBook()
    @State private var tab: TradeStatus = .open
    @State private var pickInstrument = false

    /// All / Real / Paper (0.29.0): offered only while both kinds exist.
    @AppStorage("trades.show") private var show = "all"
    private var hasBoth: Bool { store.trades.contains { $0.mode == .paper } && store.trades.contains { $0.mode == .real } }
    private var shown: [Trade] {
        guard hasBoth else { return store.trades }
        switch show {
        case "real": return store.trades.filter { $0.mode == .real }
        case "paper": return store.trades.filter { $0.mode == .paper }
        default: return store.trades
        }
    }
    private func listed(_ status: TradeStatus) -> [Trade] {
        shown.filter { $0.status == status }.sorted { $0.updatedAt > $1.updatedAt }
    }

    private var visible: [Trade] {
        tab == .closed ? shown.filter { $0.status == .closed || $0.status == .cancelled }.sorted { ($0.closedAt ?? $0.updatedAt) > ($1.closedAt ?? $1.updatedAt) }
                       : listed(tab)
    }

    private var partlyClosed: [Trade] {
        shown.filter { TradeMath.partial($0) != nil }
            .sorted { ($0.fills.filter { $0.kind == .exit }.map(\.date).max() ?? .distantPast) > ($1.fills.filter { $0.kind == .exit }.map(\.date).max() ?? .distantPast) }
    }

    var body: some View {
        List { Group {
            Section {
                Picker("Show", selection: $tab) {
                    Text("Upcoming (\(listed(.upcoming).count))").tag(TradeStatus.upcoming)
                    Text("Open (\(listed(.open).count))").tag(TradeStatus.open)
                    Text("Closed").tag(TradeStatus.closed)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                if hasBoth {
                    Picker("Kind", selection: $show) {
                        Text("All").tag("all")
                        Text("Real money").tag("real")
                        Text("Paper").tag("paper")
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                }
            }
            if tab == .closed {
                JournalStats(trades: shown)
                if !partlyClosed.isEmpty {
                    Section {
                        ForEach(partlyClosed) { t in
                            NavigationLink(value: t.id) { PartialRow(trade: t) }
                        }
                    } header: {
                        Text("Partly closed (\(partlyClosed.count))")
                    } footer: {
                        Text("Some shares sold, the rest still held. The amount is what the sold shares made after their charges. The trade moves to Closed when the last share is sold; until then it also stays under Open.")
                    }
                }
            }
            if visible.isEmpty && !(tab == .closed && !partlyClosed.isEmpty) {
                ContentUnavailableView(emptyTitle, systemImage: "tray", description: Text(emptyText))
                    .listRowBackground(Color.clear)
            } else if !visible.isEmpty {
                Section {
                    ForEach(visible) { t in
                        NavigationLink(value: t.id) { TradeRow(trade: t, price: prices.price(t.instrument)) }
                    }
                } header: {
                    if tab == .closed && !partlyClosed.isEmpty { Text("Fully closed") }
                }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Trades")
        .toolbar {
            if market.hasUpstoxKeys {
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink { UpstoxSyncView() } label: {
                        Label("Upstox", systemImage: upstoxSync.attentionCount > 0 ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath")
                    }
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { pickInstrument = true } label: { Label("Add trade", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $pickInstrument) { WatchlistPicker() }
        .navigationDestination(for: UUID.self) { id in
            if let t = store.trade(id: id) { TradeDetailView(tradeID: t.id, prices: prices) }
        }
        .task(id: "\(tab)|\(scenePhase == .active)|\(store.trades.count)") {
            guard scenePhase == .active, tab != .closed else { return }
            while !Task.isCancelled {
                await prices.refresh(Array(visible.prefix(12).map(\.instrument)), market: market)
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    private var emptyTitle: String {
        switch tab {
        case .upcoming: "No upcoming trades"
        case .open: "No open positions"
        default: "No closed trades yet"
        }
    }

    private var emptyText: String {
        switch tab {
        case .upcoming: "Run an analysis, then tap “Save as upcoming trade” on its plan."
        case .open: "Tap + to track a trade, or save one from an analysis. When you buy, open it and tap “I entered”."
        default: "Closed trades and their profit or loss appear here."
        }
    }
}

struct TradeRow: View {
    @Environment(\.palette) private var palette
    let trade: Trade
    let price: Double?

    var body: some View {
        let s = TradeMath.summary(trade, lastPrice: price)
        let signal = TradeMath.signal(trade, lastPrice: price)
        // Line 1: name and result (the amount never wraps). Line 2: chips. Line 3: price, signal, days / R.
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(trade.instrument.fullSymbol).font(.body.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                if trade.status == .open || trade.status == .closed, let total = trade.status == .closed ? s.realized : s.total {
                    Text(money(total, trade.instrument.currency, signed: true))
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(total >= 0 ? palette.up : palette.down)
                        .lineLimit(1).fixedSize()
                        .layoutPriority(2)
                }
            }
            HStack(spacing: 5) {
                Chip(text: trade.instrument.exchangeBadge, color: palette.textSecondary)
                Chip(text: trade.side.uppercased(), color: trade.isLong ? palette.up : palette.down)
                Chip(text: trade.isInvestment ? "Investment" : trade.badge.title, color: palette.accent)
                if trade.mode == .paper { Chip(text: "Paper", color: palette.neutral) }
            }
            HStack(spacing: 8) {
                if let price { Text("Now \(plainPrice(price))").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary).lineLimit(1) }
                SignalLabel(signal: signal, trade: trade)
                Spacer(minLength: 4)
                if trade.status == .cancelled { Text("Cancelled").font(.caption).foregroundStyle(palette.textSecondary) }
                else if trade.isInvestment, trade.status != .closed {
                    Text(s.returnPercent.map { String(format: "%+.1f%%", $0) } ?? "Monthly check").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                } else if trade.status != .closed {
                    let days = Calendar.current.dateComponents([.day], from: Date(), to: trade.completeBy).day ?? 0
                    Text(days >= 0 ? "\(days)d left" : "Overdue").font(.caption).foregroundStyle(days >= 0 ? palette.textSecondary : palette.warning)
                } else if let r = s.rMultiple {
                    Text(String(format: "%+.2fR", r)).font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// A trade with some shares sold and the rest held: what was sold, at what price, and what it made.
struct PartialRow: View {
    @Environment(\.palette) private var palette
    let trade: Trade

    var body: some View {
        if let p = TradeMath.partial(trade) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(trade.instrument.fullSymbol).font(.body.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text(money(p.booked, trade.instrument.currency, signed: true))
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(p.booked >= 0 ? palette.up : palette.down)
                        .lineLimit(1).fixedSize()
                }
                HStack(spacing: 5) {
                    Chip(text: trade.instrument.exchangeBadge, color: palette.textSecondary)
                    Chip(text: trade.side.uppercased(), color: trade.isLong ? palette.up : palette.down)
                    Chip(text: "Partly closed", color: palette.accent)
                    if trade.mode == .paper { Chip(text: "Paper", color: palette.neutral) }
                }
                Text("Sold \(GTTAdvisor.q(p.sold)) at \(plainPrice(p.averageExit)) · \(GTTAdvisor.q(p.held)) still held")
                    .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
            }
            .padding(.vertical, 2)
        }
    }
}

struct SignalLabel: View {
    @Environment(\.palette) private var palette
    let signal: TradeMath.Signal
    let trade: Trade

    var body: some View {
        switch signal {
        case .none: EmptyView()
        case .inEntryZone: Chip(text: "In entry zone", color: palette.accent)
        case .nearEntryZone(let pct): Text(String(format: "%+.1f%% from entry", pct)).font(.caption).foregroundStyle(palette.textSecondary)
        case .stopHit: Chip(text: "Stop hit — close", color: palette.down)
        case .takeProfitReached(let stage): Chip(text: "TP\(stage) reached", color: palette.up)
        case .pastCompleteBy: Chip(text: "Past complete-by", color: palette.warning)
        }
    }
}

struct Chip: View {
    @Environment(\.skinActive) private var skinActive
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 2)
            // On a wallpaper a faint tint disappears: stronger fill, white-ish text.
            .background(color.opacity(skinActive ? 0.32 : 0.14), in: Capsule())
            .foregroundStyle(skinActive ? Color.white.opacity(0.95) : color)
    }
}

private struct JournalStats: View {
    @Environment(\.palette) private var palette
    let trades: [Trade]

    var body: some View {
        ForEach(TradeMode.allCases, id: \.self) { mode in
            let stats = TradeMath.stats(trades, mode: mode)
            if !stats.isEmpty {
                Section("\(mode.title) results") {
                    ForEach(stats.keys.sorted(), id: \.self) { currency in
                        let s = stats[currency]!
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(currency).font(.caption.weight(.semibold)).foregroundStyle(palette.textSecondary)
                                Spacer()
                                Text(money(s.totalPnL, currency, signed: true))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(s.totalPnL >= 0 ? palette.up : palette.down)
                            }
                            Text("\(s.closedCount) closed · win rate \(s.winRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "—") · average \(s.averageR.map { String(format: "%+.2fR", $0) } ?? "—")")
                                .font(.caption).foregroundStyle(palette.textSecondary)
                        }
                    }
                }
            }
        }
    }
}

func money(_ v: Double, _ currency: String, signed: Bool = false) -> String {
    let locale = Locale(identifier: currency == "INR" ? "en_IN" : "en_US")
    let body = abs(v).formatted(.number.precision(.fractionLength(2)).locale(locale))
    let symbol = currency == "INR" ? "₹" : currency == "USD" ? "$" : ""
    let suffix = symbol.isEmpty ? " \(currency)" : ""
    let sign = v < 0 ? "−" : (signed && v > 0 ? "+" : "")
    return "\(sign)\(symbol)\(body)\(suffix)"
}

func plainPrice(_ v: Double) -> String {
    v.formatted(.number.precision(.fractionLength(v < 10 ? 4 : 2)))
}

/// Pick a product from the watchlist, then fill in your own plan.
private struct WatchlistPicker: View {
    @Environment(MarketStore.self) private var market
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Instrument?
    @State private var price: Double?

    var body: some View {
        NavigationStack {
            List(market.watchlist) { i in
                Button {
                    Task {
                        price = try? await market.lastPrice(i)
                        chosen = i
                    }
                } label: { InstrumentRow(instrument: i) }
                .skinRows()
            }
            .skinScreen()
            .navigationTitle("Choose a product")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .sheet(item: $chosen, onDismiss: { dismiss() }) { i in NewTradeSheet(instrument: i, referencePrice: price) }
            .safeAreaInset(edge: .bottom) {
                Text("Not in your watchlist? Open it in Markets and tap “Track a trade”.")
                    .font(.caption).foregroundStyle(.secondary).padding()
            }
        }
    }
}
