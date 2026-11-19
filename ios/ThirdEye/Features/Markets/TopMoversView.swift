import SwiftUI

/// The Markets tab's top-movers block: today's (or the last) top 3 gainers of the NIFTY 200.
struct TopMoversSection: View {
    @Environment(TopMoversStore.self) private var movers
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette

    var body: some View {
        Section {
            if let day = movers.latest {
                ForEach(day.movers) { m in
                    NavigationLink { TopMoversView() } label: { TopMoverRow(mover: m, lines: 2) }
                }
            } else {
                Text(movers.running ? "Scanning the NIFTY 200…" : "The first scan runs after 15:40 on a trading day.")
                    .font(.callout).foregroundStyle(palette.textSecondary)
            }
            NavigationLink { TopMoversView() } label: {
                Label("History, reasons and export", systemImage: "clock.arrow.circlepath")
            }
        } header: {
            Text("Top 3 movers" + (movers.latest.map { " · " + $0.at.formatted(date: .abbreviated, time: .omitted) } ?? ""))
        } footer: {
            Text("Every trading day after the close: the three biggest gainers in the NIFTY 200 and why, from a web search.")
        }
    }
}

struct TopMoverRow: View {
    @Environment(\.palette) private var palette
    let mover: TopMover
    var lines: Int? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(mover.symbol).font(.callout.weight(.semibold))
                if let c = mover.category, !c.isEmpty {
                    Text(c.uppercased()).font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(palette.accent.opacity(0.15), in: Capsule()).foregroundStyle(palette.accent)
                }
                Spacer()
                Text(String(format: "%+.2f%%", mover.percent)).font(.callout.weight(.bold).monospacedDigit()).foregroundStyle(palette.up)
            }
            Text("\(mover.name) · \(FeatureEngine.plain(mover.previousClose)) → \(FeatureEngine.plain(mover.price))")
                .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
            if let r = mover.reason {
                Text(r).font(.caption).foregroundStyle(palette.textPrimary).lineLimit(lines)
            }
        }
    }
}

/// Every day kept, newest first, with the reasons and their sources; CSV export through the share sheet.
struct TopMoversView: View {
    @Environment(TopMoversStore.self) private var movers
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @State private var exportURL: URL?

    var body: some View {
        @Bindable var settings = settings
        List { Group {
            Section {
                Toggle(isOn: $settings.topMovers) {
                    Label("Scan every trading day after 15:40", systemImage: "clock.badge.checkmark")
                }
                Toggle(isOn: $settings.topMoversAI) {
                    Label("Explain with AI", systemImage: "sparkles")
                }
                Button {
                    Task { await movers.run(market: market, settings: settings) }
                } label: {
                    Label(movers.running ? "Scanning…" : "Scan now", systemImage: "magnifyingglass")
                }
                .disabled(movers.running || !market.upstoxLoggedIn)
                if let e = movers.error { Text(e).font(.caption).foregroundStyle(palette.warning) }
                if let url = exportURL {
                    ShareLink(item: url) { Label("Export all days (CSV)", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text((settings.topMoversAI ? "One AI call with web search a day (about $0.05–0.10 on the Balanced model)." : "AI is off: the gainers are listed free, without reasons.") + " The scan runs while the app is open; before 15:30 \"Scan now\" shows the gainers so far. The CSV has date, rank, symbol, change, prices, category, reason and sources.")
            }
            ForEach(movers.days) { day in
                Section {
                    ForEach(day.movers) { m in
                        VStack(alignment: .leading, spacing: 6) {
                            TopMoverRow(mover: m)
                            ForEach(m.sources, id: \.url) { s in
                                if let u = URL(string: s.url) {
                                    Link(destination: u) {
                                        Label(s.title.isEmpty ? u.host() ?? s.url : s.title, systemImage: "link")
                                            .font(.caption2).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                    if let note = day.aiNote { Text(note).font(.caption2).foregroundStyle(palette.warning) }
                } header: {
                    Text(day.at.formatted(.dateTime.weekday(.abbreviated).day().month().year()) + " · \(day.scanned) scanned")
                } footer: {
                    if day.costUSD > 0 { Text(String(format: "AI cost $%.3f", day.costUSD)) }
                }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Top movers")
        .task(id: movers.days.count) { exportURL = movers.days.isEmpty ? nil : movers.exportURL() }
    }
}
