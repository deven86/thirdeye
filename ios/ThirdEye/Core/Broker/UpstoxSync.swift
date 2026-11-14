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
    /// What the last checks removed or joined, in words ("IDEA: removed the 1,950 entry added from the position …").
    private(set) var repairs: [String] = []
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
        return plan.matches.count + plan.toCheck.count + plan.unmatchedFills.count + plan.untracked.count + plan.mismatches.count
            + plan.stops.filter { $0.brokerStop == nil || $0.overCovered }.count + plan.oversized.count
    }

    /// `auto`: called by the app every few minutes; skipped when run less than 10 minutes ago.
    /// Holdings added as investments by the last check (shown once on the investment list).
    private(set) var addedInvestments: [String] = []

    /// `investments` (Pro mode → Investment list): Upstox holdings of stocks the latest list still counts
    /// (top 20 by strength, in an uptrend) that Third Eye doesn't track yet are added as investments.
    func sync(trades: TradeStore, market: MarketStore, settings: AppSettings, auto: Bool = false,
              investments: InvestmentList? = nil) async {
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
                if let t = trades.trade(id: d.trade) {
                    if let f = t.fills.first(where: { $0.id == d.fill }) {
                        let what = f.brokerID?.hasPrefix("pos:") == true ? "the entry added from the position screen"
                            : f.brokerID == nil ? "the entry you typed in" : "a second copy of an Upstox fill"
                        repairs.insert("\(t.instrument.symbol): removed \(what) (\(UpstoxReconciler.fmtQty(f.quantity)) @ \(f.price.formatted(.number.precision(.fractionLength(0...2))))) — Upstox's own fills already count those shares.", at: 0)
                    }
                    trades.deleteFill(t, id: d.fill)
                }
                if let id = d.brokerID { ignored.insert(id) }
            }
            // Pieces of one order imported one by one become one fill (no quantity changes).
            for t in trades.trades where t.instrument.provider == .upstox {
                if let m = UpstoxReconciler.mergePieces(t) {
                    repairs.insert("\(t.instrument.symbol): joined \(t.fills.count - m.fills.count + 1) pieces of one Upstox order into one fill.", at: 0)
                    trades.save(m)
                }
            }
            if repairs.count > 30 { repairs = Array(repairs.prefix(30)) }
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
            // Trades built only from Upstox's own fills that still don't match: set to Upstox's quantity and average.
            let auto = p.resets.filter(\.automatic)
            if !auto.isEmpty {
                for r in auto { applyReset(r, trades: trades) }
                p = UpstoxReconciler.plan(trades: trades.trades, snapshot: snap, ignored: ignored)
            }
            plan = p
            if settings.pro.invest, let investments { addListHoldings(investments, trades: trades, market: market) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// One entry with exactly what Upstox holds, at Upstox's average (the trade's other entries are replaced).
    func applyReset(_ r: UpstoxReconciler.Reset, trades: TradeStore) {
        guard let t = trades.trade(id: r.tradeID) else { return }
        trades.save(UpstoxReconciler.applyReset(r, to: t))
        repairs.insert("\(t.instrument.symbol): set to Upstox — \(UpstoxReconciler.fmtQty(r.brokerQuantity)) at \(r.averagePrice.formatted(.number.precision(.fractionLength(0...2)))) (Third Eye had \(UpstoxReconciler.fmtQty(r.appQuantity))).", at: 0)
    }

    func reset(_ r: UpstoxReconciler.Reset, trades: TradeStore) {
        applyReset(r, trades: trades)
        replan(trades)
    }

    /// "Add anyway" for a fill held back by the quantity check.
    func addChecked(_ c: UpstoxReconciler.Check, trades: TradeStore) {
        guard let t = trades.trade(id: c.tradeID) else { return }
        let stage = c.isEntry ? nil : UpstoxReconciler.guessStage(t, price: c.fill.price)
        let m = UpstoxReconciler.Match(fill: c.fill, tradeID: c.tradeID, isEntry: c.isEntry, takeProfitStage: stage)
        if trades.applyBrokerMatches([m]) > 0 { lastAdded = [m] + lastAdded }
        replan(trades)
    }

    /// Ignore every piece of a held-back fill.
    func ignore(_ c: UpstoxReconciler.Check, trades: TradeStore) {
        for id in c.fill.pieceIDs + [c.fill.id] { ignored.insert(id) }
        UserDefaults.standard.set(Array(ignored), forKey: Self.ignoredKey)
        replan(trades)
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

    /// Everything you hold at Upstox from the last check (empty before the first one). Read by the steady mix.
    var positions: [BrokerPosition] { snapshot?.positions ?? [] }

    /// What Upstox has for one product, for the GTT card: shares held, how many are not settled yet, its GTTs.
    /// Nil before the first check.
    func brokerState(for instrument: Instrument) -> GTTAdvisor.BrokerState? {
        guard let snapshot, instrument.provider == .upstox else { return nil }
        return GTTAdvisor.brokerState(snapshot, productKey: UpstoxReconciler.productKey(instrument.id), at: lastSync ?? Date())
    }

    /// Product key → shares not settled yet (bought today or on the last trading day).
    var unsettled: [String: Double] {
        guard let snapshot else { return [:] }
        return GTTAdvisor.unsettled(snapshot)
    }

    /// Takes back an Ignore (the steady mix uses it for its two ETFs when it is switched off).
    func unignore(_ id: String, trades: TradeStore) {
        guard ignored.remove(id) != nil else { return }
        UserDefaults.standard.set(Array(ignored), forKey: Self.ignoredKey)
        replan(trades)
    }

    func trackInvestment(_ p: BrokerPosition, trades: TradeStore, market: MarketStore) -> UUID? {
        guard p.averagePrice > 0, p.quantity > 0 else { error = "Upstox didn't send a price for \(p.symbol) — try again in a minute."; return nil }
        let instrument = market.index.instrument(id: p.instrumentKey) ?? UpstoxReconciler.fallbackInstrument(p)
        let t = UpstoxReconciler.investment(for: p, instrument: instrument)
        trades.save(t)
        replan(trades)
        return t.id
    }

    /// Adds the untracked holdings the list still counts. Returns their symbols.
    @discardableResult
    func addListHoldings(_ list: InvestmentList, trades: TradeStore, market: MarketStore) -> [String] {
        guard let plan, let ranks = list.ranks else { return [] }
        var added: [String] = []
        for p in plan.untracked where p.quantity > 0 && p.instrumentKey.contains("_EQ|") && p.averagePrice > 0 {
            guard let r = ranks[UpstoxReconciler.productKey(p.instrumentKey)], r <= InvestmentBuilder.keepRank else { continue }
            if trackInvestment(p, trades: trades, market: market) != nil { added.append(p.symbol) }
        }
        if !added.isEmpty { addedInvestments = added }
        return added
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
