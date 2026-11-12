import SwiftUI

/// iPhone: tab bar (gets Liquid Glass automatically on iOS 26).
/// iPad: the same tabs adapt to a sidebar via `.sidebarAdaptable`.
/// A trade to show from a tapped notification.
struct TradeLink: Identifiable, Hashable {
    let id: UUID
}

struct MainTabView: View {
    enum AppTab: Hashable { case home, markets, portfolio, trades, settings }
    @State private var selection: AppTab = .home
    @Environment(MonitorStore.self) private var monitor
    @Environment(DashboardStore.self) private var dash
    @Environment(AppSettings.self) private var settings
    @State private var alertPrices = PriceBook()

    var body: some View {
        TabView(selection: $selection) {
            Tab("Home", systemImage: "gauge.with.dots.needle.67percent", value: AppTab.home) {
                NavigationStack { HomeView() }
            }
            .badge(dash.urgent.count)
            Tab("Markets", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.markets) {
                NavigationStack { MarketsView() }.safeAreaInset(edge: .top, spacing: 0) { urgentBanner }
            }
            Tab("Portfolio", systemImage: "chart.pie", value: AppTab.portfolio) {
                NavigationStack { PortfolioView() }.safeAreaInset(edge: .top, spacing: 0) { urgentBanner }
            }
            Tab("Trades", systemImage: "list.bullet.rectangle", value: AppTab.trades) {
                NavigationStack { TradesView() }.safeAreaInset(edge: .top, spacing: 0) { urgentBanner }
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }.safeAreaInset(edge: .top, spacing: 0) { urgentBanner }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .sheet(item: Binding(get: { monitor.openTradeID.map(TradeLink.init) },
                             set: { monitor.openTradeID = $0?.id })) { link in
            NavigationStack { TradeDetailView(tradeID: link.id, prices: alertPrices) }
        }
    }
}

extension MainTabView {
    /// On every tab but Home (which lists them): a red strip while something urgent is open. Tap → Home.
    @ViewBuilder
    var urgentBanner: some View {
        if settings.redAlerts, let first = dash.urgent.first {
            Button { selection = .home } label: {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.octagon.fill")
                    Text(dash.urgent.count == 1 ? first.title : "\(dash.urgent.count) urgent: \(first.title)")
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text("Open").fontWeight(.bold)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Color(hex: dash.red ? 0xD9534F : 0xB4541E))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Home with the urgent list")
        }
    }
}

struct ComingSoonView: View {
    @Environment(\.palette) private var palette
    let title: String
    let systemImage: String
    let milestone: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(detail)
        } actions: {
            Text("Arrives in \(milestone)")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .floatingGlass(in: Capsule())
        }
        .background(palette.background)
        .navigationTitle(title)
    }
}
