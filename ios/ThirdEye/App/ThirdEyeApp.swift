import SwiftUI

@main
struct ThirdEyeApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var monitor = MonitorStore.shared
    @State private var settings = AppSettings()
    @State private var lock = AppLock()
    @State private var catalog = ModelCatalog()
    @State private var market = MarketStore()
    @State private var analyses = AnalysisStore()
    @State private var trades = TradeStore()
    @State private var hotScans = HotScanStore()
    @State private var outcomes = OutcomeStore()
    @State private var guardian = TradeGuardian()
    @State private var live = LiveActivityManager.shared
    @State private var upstoxSync = UpstoxSync()
    @State private var extraSearches = ExtraSearchStore()
    @State private var followUps = FollowUps()
    @State private var lossStudy = LossStudy()
    @State private var shadow = ShadowStore()
    @State private var investments = InvestmentStore()
    @State private var investWatch = InvestmentWatchStore()
    @State private var dashboard = DashboardStore()
    @State private var movers = TopMoversStore()
    @State private var profile = UserProfile()
    @State private var mix = MixStore()

    var body: some Scene {
        WindowGroup {
            ThemeHost {
                RootView()
            }
            .environment(settings)
            .environment(lock)
            .environment(catalog)
            .environment(market)
            .environment(analyses)
            .environment(trades)
            .environment(hotScans)
            .environment(monitor)
            .environment(outcomes)
            .environment(guardian)
            .environment(live)
            .environment(upstoxSync)
            .environment(extraSearches)
            .environment(followUps)
            .environment(lossStudy)
            .environment(shadow)
            .environment(investments)
            .environment(investWatch)
            .environment(dashboard)
            .environment(movers)
            .environment(profile)
            .environment(mix)
        }
    }
}

/// Decides between the lock screen and the app, and covers content whenever the scene is not active
/// so the app-switcher snapshot never shows trades or keys.
struct RootView: View {
    @Environment(AppLock.self) private var lock
    @Environment(AppSettings.self) private var settings
    @Environment(TradeStore.self) private var trades
    @Environment(MarketStore.self) private var market
    @Environment(MonitorStore.self) private var monitor
    @Environment(OutcomeStore.self) private var outcomes
    @Environment(AnalysisStore.self) private var analyses
    @Environment(TradeGuardian.self) private var guardian
    @Environment(LiveActivityManager.self) private var live
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(FollowUps.self) private var followUps
    @Environment(LossStudy.self) private var lossStudy
    @Environment(ShadowStore.self) private var shadow
    @Environment(InvestmentStore.self) private var investments
    @Environment(InvestmentWatchStore.self) private var investWatch
    @Environment(DashboardStore.self) private var dashboard
    @Environment(TopMoversStore.self) private var movers
    @Environment(MixStore.self) private var mix
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if lock.isUnlocked {
                MainTabView()
                    .transition(.opacity)
            } else {
                LockView()
                    .transition(.opacity)
            }
            if scenePhase != .active {
                PrivacyCover()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: lock.isUnlocked)
        .animation(.easeInOut(duration: 0.2), value: scenePhase)
        .onChange(of: scenePhase) { _, phase in
            lock.relockAfter = TimeInterval(settings.relockSeconds)
            lock.handleScenePhase(phase)
            if phase == .active {
                Task { await monitor.refreshAll(trades: trades.trades, market: market) }
                Task { await outcomes.gradeDue(analyses.runs, market: market) }
                Task { await live.reconcile(trades.trades, prices: nil, monitor: monitor) }
                Task { await NotificationLog.shared.collectDelivered(); await monitor.collectAlerts() }
            } else if phase == .background {
                WidgetPublisher.publish(trades: trades.trades, monitor: monitor, force: true)
            }
        }
        // Keep the PC monitor's watch list in step with every trade change (debounced).
        .onChange(of: trades.trades) { _, all in
            monitor.scheduleSync(all)
            WidgetPublisher.publish(trades: all, monitor: monitor)
            Task { await live.reconcile(all, prices: nil, monitor: monitor) }
        }
        // Pro mode: switching Charges brings every trade's estimated fees in line (off removes them again);
        // switching Close-only breaks re-sends the alert wording to the PC.
        .onChange(of: settings.pro) { old, new in
            if old.charges != new.charges { trades.syncChargeEstimates(on: new.charges) }
            if old.watch != new.watch || old.invest != new.invest { monitor.scheduleSync(trades.trades) }
            if old.invest != new.invest { Task { await InvestmentWatchStore.scheduleMonthly(new.invest) } }
        }
        .onChange(of: mix.enabled) { _, on in Task { await MixStore.scheduleMonthly(on) } }
        .onChange(of: market.upstoxTokenExpiry) { _, _ in Task { await monitor.syncCredentials(market: market) } }
        .onChange(of: market.hasTwelveDataKey) { _, _ in Task { await monitor.syncCredentials(market: market) } }
        .task {
            await InvestmentWatchStore.scheduleMonthly(settings.pro.invest)
            await WeeklyReviewReminder.schedule()
            await MixStore.scheduleMonthly(mix.enabled)
            await monitor.refreshAll(trades: trades.trades, market: market)
            WidgetPublisher.publish(trades: trades.trades, monitor: monitor, force: true)
        }
        // Taps on the widget or the Lock Screen card open that trade.
        .onOpenURL { url in
            guard url.scheme == "thirdeye", url.host() == "trade",
                  let id = UUID(uuidString: url.lastPathComponent) else { return }
            monitor.openTradeID = id
        }
        // Trade watch: re-check open trades' parameters while the app is open (each at its own interval).
        .task(id: scenePhase == .active && lock.isUnlocked) {
            guard scenePhase == .active, lock.isUnlocked else { return }
            while !Task.isCancelled {
                await upstoxSync.sync(trades: trades, market: market, settings: settings, auto: true, investments: investments.latest)
                // Pro mode (both skipped when it is off): fees for fills that arrived without any, and the paper picks.
                if settings.pro.charges { trades.syncChargeEstimates(on: true) }
                if settings.pro.shadow { await shadow.gradeDue(market: market) }
                // Daily investment and NIFTY check after the close; the PC sends these alerts when it can.
                if settings.pro.invest {
                    await investWatch.checkDue(trades: trades.trades, list: investments.latest, held: upstoxSync.heldShares,
                                               market: market, notify: !monitor.checksHoldings)
                }
                await guardian.checkDue(trades: trades, market: market, analyses: analyses, settings: settings)
                // Followed Watch picks (daily) and the weekly thesis check of open trades.
                await followUps.checkDue(trades: trades.trades, context: .init(market: market, settings: settings, store: analyses),
                                         allowAI: scenePhase == .active)
                // Study recent losing trades (root cause + lessons) — a few a day.
                await lossStudy.checkDue(trades: trades, market: market, analyses: analyses, settings: settings)
                await monitor.refreshStatus()
                // Urgent / important items (red mode, the Home dashboard) and the day's top movers after the close.
                await dashboard.refresh(trades: trades.trades, market: market, sync: upstoxSync, watch: investWatch,
                                        investments: investments, monitor: monitor, settings: settings, mixDue: mix.enabled && mix.isDue)
                await movers.runDue(market: market, settings: settings)
                WidgetPublisher.publish(trades: trades.trades, monitor: monitor)
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }
}

struct PrivacyCover: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            VStack(spacing: 12) {
                Image(systemName: "eye")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(palette.accent)
                Text("Third Eye")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
            }
        }
        .accessibilityHidden(true)
    }
}
