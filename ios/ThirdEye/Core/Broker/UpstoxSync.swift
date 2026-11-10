import Foundation
import Observation

/// Pulls your Upstox fills, positions and stop orders and brings Third Eye in line: matched fills are added to
/// their trades (automatically, unless turned off); the rest is listed for you to decide.
@Observable
final class UpstoxSync {
    private(set) var plan: UpstoxReconciler.Plan?
    private(set) var lastSync: Date?
    private(set) var lastAdded: [UpstoxReconciler.Match] = []
    private(set) var removedDuplicates = 0
    private(set) var warnings: [String] = []
    private(set) var error: String?
    private(set) var running = false
    private(set) var ignored: Set<String>
    private var snapshot: BrokerSnapshot?
    /// Cash at Upstox from the last check (kept when a later check couldn't read it, e.g. after midnight).
    private(set) var funds: BrokerFunds?

    private static let ignoredKey = "upstox.ignored"

    init() {
        ignored = Set(UserDefaults.standard.stringArray(forKey: Self.ignoredKey) ?? [])
    }

    /// Cash shares you hold at Upstox from the last check: product key (ISIN) → symbol. Nil before the first check.
    var heldShares: [String: String]? {
        guard let snapshot else { return nil }
        var out: [String: String] = [:]
        for p in snapshot.positions where p.quantity > 0 && p.instrumentKey.contains("_EQ|") {
            out[UpstoxReconciler.productKey(p.instrumentKey)] = p.symbol
        }
        return out
    }

    /// Shares and cash at Upstox from the last check, as one number to size against (Pro mode → Sizing).
    var account: ProSizing.Account? {
        guard let snapshot else { return nil }
        return ProSizing.account(positions: snapshot.positions, funds: funds ?? snapshot.funds)
    }

    var attentionCount: Int {
        guard let plan else { return 0 }
        return plan.matches.count + plan.unmatchedFills.count + plan.untracked.count + plan.mismatches.count
            + plan.stops.filter { $0.brokerStop == nil || $0.overCovered }.count + plan.oversized.count
    }

    /// `auto`: called by the app every few minutes; skipped when run less than 10 minutes ago.
    func sync(trades: TradeStore, market: MarketStore, settings: AppSettings, auto: Bool = false) async {
        guard !running else { return }
        if auto, let lastSync, Date().timeIntervalSince(lastSync) < 600 { return }
        guard market.upstoxLoggedIn, let token = market.monitorCredentials().upstoxToken else {
            if !auto { error = UpstoxPortfolioError.notLoggedIn.localizedDescription }
            return
        }
        running = true
        defer { running = false }
        do {
            let snap = try await UpstoxPortfolioClient(accessToken: token).snapshot()
            snapshot = snap
            if let f = snap.funds { funds = f }
            warnings = snap.warnings
            error = nil
            lastSync = Date()
            // Clean up fills counted twice, and never bring those Upstox reports back.
            let dups = UpstoxReconciler.duplicateFills(trades: trades.trades, snapshot: snap)
            for d in dups {
                if let t = trades.trade(id: d.trade) { trades.deleteFill(t, id: d.fill) }
                if let id = d.brokerID { ignored.insert(id) }
            }
            if !dups.isEmpty {
                removedDuplicates += dups.count
                UserDefaults.standard.set(Array(ignored), forKey: Self.ignoredKey)
            }
            var p = UpstoxReconciler.plan(trades: trades.trades, snapshot: snap, ignored: ignored)
            if settings.autoImportUpstox, !p.matches.isEmpty {
                let matches = p.matches
                if trades.applyBrokerMatches(matches) > 0 { lastAdded = matches + lastAdded.filter { a in !matches.contains { $0.id == a.id } } }
                p = UpstoxReconciler.plan(trades: trades.trades, snapshot: snap, ignored: ignored)
            }
            plan = p
        } catch {
            self.error = error.localizedDescription
        }
    }

    func addMatches(trades: TradeStore) {
        guard let plan, !plan.matches.isEmpty else { return }
        if trades.applyBrokerMatches(plan.matches) > 0 { lastAdded = plan.matches }
        replan(trades)
    }

    func ignore(_ id: String, trades: TradeStore) {
        ignored.insert(id)
        UserDefaults.standard.set(Array(ignored), forKey: Self.ignoredKey)
        replan(trades)
    }

    func track(_ p: BrokerPosition, trades: TradeStore, market: MarketStore) -> UUID? {
        guard p.averagePrice > 0 else { error = "Upstox didn't send a price for \(p.symbol) — try again in a minute."; return nil }
        let instrument = market.index.instrument(id: p.instrumentKey) ?? UpstoxReconciler.fallbackInstrument(p)
        let t = UpstoxReconciler.trade(for: p, instrument: instrument)
        trades.save(t)
        replan(trades)
        return t.id
    }

    func useBrokerStop(_ check: UpstoxReconciler.StopCheck, trades: TradeStore) {
        guard let s = check.brokerStop, var t = trades.trade(id: check.tradeID) else { return }
        t.stopLoss = s
        trades.save(t)
        replan(trades)
    }

    private func replan(_ trades: TradeStore) {
        guard let snapshot else { return }
        plan = UpstoxReconciler.plan(trades: trades.trades, snapshot: snapshot, ignored: ignored)
    }
}
