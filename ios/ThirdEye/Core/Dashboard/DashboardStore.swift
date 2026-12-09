import Foundation
import Observation
import UserNotifications

/// Live prices for the dashboard and the urgent list that turns the app red.
@Observable
final class DashboardStore {
    private(set) var items: [DashItem] = []
    private(set) var updatedAt: Date?
    let prices = PriceBook()
    /// Urgent item id → the IST day it was acknowledged ("yyyy-MM-dd").
    private var acknowledged: [String: String]
    private static let ackKey = "dashboard.acknowledged"

    init() {
        acknowledged = (UserDefaults.standard.dictionary(forKey: Self.ackKey) as? [String: String]) ?? [:]
    }

    var urgent: [DashItem] { items.filter { $0.level == .urgent } }
    var important: [DashItem] { items.filter { $0.level == .important } }
    var actions: [DashItem] { items.filter { $0.level == .action } }

    /// Red while any urgent item is not acknowledged today. Fixed items drop out at the next refresh.
    var red: Bool { urgent.contains { acknowledged[$0.id] != Self.today() } }

    func acknowledgeAll() {
        let day = Self.today()
        for i in urgent { acknowledged[i.id] = day }
        acknowledged = acknowledged.filter { $0.value == day }
        UserDefaults.standard.set(acknowledged, forKey: Self.ackKey)
    }

    func isAcknowledged(_ item: DashItem) -> Bool { acknowledged[item.id] == Self.today() }

    func refresh(trades: [Trade], market: MarketStore, sync: UpstoxSync, watch: InvestmentWatchStore,
                 investments: InvestmentStore, monitor: MonitorStore, settings: AppSettings, mixDue: Bool = false) async {
        let active = trades.filter { $0.mode == .real && ($0.status == .open || $0.status == .upcoming) }
        let instruments = Array(Dictionary(grouping: active.map(\.instrument), by: \.id).compactMap(\.value.first).prefix(25))
        if market.upstoxLoggedIn || instruments.contains(where: { $0.provider != .upstox }) {
            await prices.refresh(instruments, market: market)
        }
        var priceMap: [String: Double] = [:]
        for i in instruments { if let p = prices.price(i) { priceMap[i.id] = p } }

        var buys: [String] = [], sells: [String] = []
        var watching: [String]?
        var due = false
        if settings.pro.invest, let list = investments.latest {
            due = InvestmentBuilder.isDue(list)
            let swing = Set(trades.filter { ($0.status == .open || $0.status == .upcoming) && !$0.isInvestment && !$0.takeProfits.isEmpty }
                .map { UpstoxReconciler.productKey($0.instrument.id) })
            let advice = InvestmentBuilder.advice(list, held: sync.heldShares ?? [:], swing: swing, lostUptrend: watch.lostUptrend)
            let changes = InvestmentBuilder.changes(list, advice: advice)
            buys = changes.swaps.compactMap(\.buy)
            sells = changes.swaps.compactMap(\.sell)
            if list.ranks != nil { watching = changes.watch }
        } else if settings.pro.invest {
            due = true
        }
        let lost = !settings.pro.invest ? [] : watching ?? watch.state.rows.filter { watch.lostUptrend.contains($0.key) }.map(\.symbol)
        let inputs = DashboardBuilder.Inputs(
            trades: trades, prices: priceMap, stops: sync.plan?.stops ?? [], mismatches: sync.plan?.mismatches.count ?? 0, toCheck: sync.plan?.toCheck.count ?? 0,
            lostUptrend: lost, market: settings.pro.invest ? watch.state.market : nil, upstoxLoggedIn: market.upstoxLoggedIn,
            monitorPaired: monitor.isPaired, monitorOnline: monitor.isOnline || monitor.lastStatusAt == nil,
            listBuys: buys, listSells: sells, listDue: due, mixDue: mixDue,
            topUpCash: settings.pro.invest && investments.latest != nil ? sync.funds?.available : nil, unsettled: sync.unsettled)
        items = DashboardBuilder.items(inputs)
        updatedAt = Date()
        await notifyNewUrgent(pcWatchesStops: monitor.isOnline)
        await scheduleSettlementReminder(trades: trades, unsettled: sync.unsettled)
    }

    /// The morning after a buy: "the shares have settled — place or check the GTT". One reminder per settlement day,
    /// at 09:20 IST on the next weekday, scheduled while the shares are still unsettled.
    private func scheduleSettlementReminder(trades: [Trade], unsettled: [String: Double]) async {
        let symbols = trades.filter { $0.mode == .real && $0.status == .open && !$0.isInvestment
            && (unsettled[UpstoxReconciler.productKey($0.instrument.id)] ?? 0) > 1e-9 }.map(\.instrument.symbol).sorted()
        guard !symbols.isEmpty, let when = Self.nextSettlementMorning() else { return }
        let content = UNMutableNotificationContent()
        content.title = "✅ Shares settled — check the GTT stops"
        content.body = "\(symbols.joined(separator: ", ")): bought on the last trading day. Open the trade in Third Eye → “GTT orders at Upstox” and make Upstox match before 09:30."
        content.sound = .default
        let id = "t1.settled.\(Self.today(when))"
        let center = UNUserNotificationCenter.current()
        let s = await center.notificationSettings()
        guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
        try? await center.add(UNNotificationRequest(identifier: id, content: content,
                                                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(60, when.timeIntervalSinceNow), repeats: false)))
    }

    /// 09:20 IST on the next weekday after `now` (exchange holidays are not known).
    nonisolated static func nextSettlementMorning(_ now: Date = Date()) -> Date? {
        let cal = MarketClock.ist
        var day = cal.startOfDay(for: now)
        for _ in 0..<5 {
            guard let next = cal.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
            let w = cal.component(.weekday, from: day)
            if w != 1 && w != 7 { return cal.date(bySettingHour: 9, minute: 20, second: 0, of: day) }
        }
        return nil
    }

    /// One notification per urgent item per day (the PC already alerts a stop being hit while it is online),
    /// and the app icon shows how many are open.
    private func notifyNewUrgent(pcWatchesStops: Bool) async {
        let day = Self.today()
        var sent = (UserDefaults.standard.dictionary(forKey: Self.sentKey) as? [String: String]) ?? [:]
        sent = sent.filter { $0.value == day }
        for i in urgent where sent[i.id] == nil && !(pcWatchesStops && i.id.hasPrefix("stop.")) {
            let content = UNMutableNotificationContent()
            content.title = "🔴 " + i.title
            content.body = i.detail
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            var tradeID: String?
            if case .trade(let id) = i.link { tradeID = id.uuidString }
            await NotificationLog.post(content, id: "urgent.\(i.id).\(day)", kind: "urgent", tradeID: tradeID)
            sent[i.id] = day
        }
        UserDefaults.standard.set(sent, forKey: Self.sentKey)
        try? await UNUserNotificationCenter.current().setBadgeCount(urgent.count)
    }

    private static let sentKey = "dashboard.notified"

    static func today(_ now: Date = Date()) -> String {
        let c = MarketClock.ist.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
