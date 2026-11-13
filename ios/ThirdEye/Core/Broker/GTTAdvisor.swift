import Foundation

// MARK: - GTT helper (0.23.0)
//
// "What to type in Upstox": for an open trade, the GTT orders that should exist for the shares held now — one OCO
// (target + stop) per remaining take-profit and a stop-only order for the rest — beside the GTTs Upstox has, and the
// steps that turn one into the other. Recalculated after every sale. Also knows which shares are not settled yet
// (bought today or on the last trading day): a GTT may not sell those until they reach the demat account.

nonisolated enum GTTAdvisor {
    nonisolated struct BrokerState: Hashable, Sendable {
        var held: Double
        /// Of `held`: not settled yet.
        var unsettled: Double
        var gtts: [BrokerGTT]
        var at: Date
    }

    nonisolated struct Wanted: Hashable, Sendable, Identifiable {
        var id: String { "\(stage ?? 0)-\(quantity)-\(stop ?? 0)-\(target ?? 0)" }
        var quantity: Double
        var stop: Double?
        var target: Double?
        /// The take-profit this order books, nil for the stop-only rest.
        var stage: Int?
        var kindText: String { stop != nil && target != nil ? "OCO" : stop != nil ? "Stop only" : "Target only" }
    }

    nonisolated struct Step: Hashable, Sendable, Identifiable {
        nonisolated enum Kind: String, Sendable { case create, modify, cancel }
        var id: String { kind.rawValue + text }
        var kind: Kind
        var text: String
    }

    nonisolated struct Advice: Hashable, Sendable {
        var held: Double
        var unsettled: Double
        var wanted: [Wanted]
        var have: [BrokerGTT]
        var steps: [Step]
        var notes: [String]
        var matches: Bool { steps.isEmpty }
    }

    // MARK: What Upstox has

    /// Product key → shares not settled yet: T1 holdings plus delivery shares bought today.
    static func unsettled(_ snap: BrokerSnapshot) -> [String: Double] {
        var out: [String: Double] = [:]
        for p in snap.positions where p.instrumentKey.contains("_EQ|") {
            let key = UpstoxReconciler.productKey(p.instrumentKey)
            if p.source == "holding" { out[key, default: 0] += p.t1Quantity }
            else if p.quantity > 0, (p.product ?? "D").uppercased().hasPrefix("D") { out[key, default: 0] += p.quantity }
        }
        return out.filter { $0.value > 1e-9 }
    }

    static func brokerState(_ snap: BrokerSnapshot, productKey key: String, at: Date) -> BrokerState {
        let held = snap.positions.filter { UpstoxReconciler.productKey($0.instrumentKey) == key }.reduce(0) { $0 + $1.quantity }
        return BrokerState(held: held, unsettled: min(abs(held), unsettled(snap)[key] ?? 0),
                           gtts: snap.gtts.filter { UpstoxReconciler.productKey($0.instrumentKey) == key }, at: at)
    }

    // MARK: What should exist

    /// One OCO per remaining priced take-profit (its share of the original quantity), the rest under a stop-only order.
    static func wanted(_ t: Trade, held: Double) -> [Wanted] {
        guard !t.isInvestment, t.status == .open, t.stopLoss > 0, held > 1e-9 else { return [] }
        let whole = t.instrument.contractSize == 1
        func round(_ q: Double) -> Double { whole ? (q + 1e-9).rounded() : q }
        let original = max(t.fills.filter { $0.kind == .entry }.reduce(0) { $0 + $1.quantity }, held)
        let booked = Set(t.fills.compactMap(\.takeProfitStage))
        let open = t.takeProfits.filter { !booked.contains($0.stage) }.sorted { $0.stage < $1.stage }
        let priced = open.filter { $0.price != nil }
        var left = held
        var out: [Wanted] = []
        for (n, tp) in priced.enumerated() {
            guard left > 1e-9, let price = tp.price else { break }
            var q = min(left, round(original * tp.bookPercent / 100))
            // The last priced target takes what is left when nothing trails behind it.
            if n == priced.count - 1, open.count == priced.count { q = left }
            guard q > 1e-9 else { continue }
            out.append(Wanted(quantity: q, stop: t.stopLoss, target: price, stage: tp.stage))
            left -= q
        }
        if out.isEmpty, let first = priced.first, let price = first.price {
            // Too few shares to split: all of them at the next target.
            return [Wanted(quantity: held, stop: t.stopLoss, target: price, stage: first.stage)]
        }
        if left > 1e-9 { out.append(Wanted(quantity: left, stop: t.stopLoss, target: nil, stage: nil)) }
        return out
    }

    // MARK: Advice

    static func advise(_ t: Trade, state: BrokerState, price: Double?) -> Advice? {
        guard t.instrument.provider == .upstox, t.mode == .real, t.status == .open else { return nil }
        let held = abs(state.held)
        let exitIsBuy = !t.isLong
        let have = state.gtts.filter { $0.isBuy == exitIsBuy }.sorted { ($0.target ?? .infinity, $0.quantity) < ($1.target ?? .infinity, $1.quantity) }
        let side = t.isLong ? "Sell" : "Buy"
        var notes: [String] = []
        var steps: [Step] = []

        if t.isInvestment {
            if !have.isEmpty {
                notes.append("An investment has no stop or target by design. The \(have.count) GTT\(have.count == 1 ? "" : "s") below would sell it — cancel them unless you put them there on purpose.")
            }
            return have.isEmpty ? nil : Advice(held: held, unsettled: state.unsettled, wanted: [], have: have, steps: [], notes: notes)
        }
        guard held > 1e-9 else {
            for g in have { steps.append(Step(kind: .cancel, text: "Cancel the GTT: \(describe(g, side: side)) — you hold no shares now.")) }
            return have.isEmpty ? nil : Advice(held: 0, unsettled: 0, wanted: [], have: have, steps: steps,
                                               notes: ["Upstox shows no shares for this trade. If you sold them, record the exit; leftover GTTs should be cancelled."])
        }
        let want = wanted(t, held: held)

        // Pair what exists with what should exist: exact first, then the closest of the same kind.
        var free = have
        var pending: [Wanted] = []
        for w in want {
            if let i = free.firstIndex(where: { same($0.quantity, w.quantity) && samePrice($0.stop, w.stop) && samePrice($0.target, w.target) }) {
                free.remove(at: i)
            } else {
                pending.append(w)
            }
        }
        for w in pending {
            let sameKind = free.indices.filter { (free[$0].stop != nil) == (w.stop != nil) && (free[$0].target != nil) == (w.target != nil) }
            let best = sameKind.min { score(free[$0], w) < score(free[$1], w) }
            if let i = best {
                let g = free.remove(at: i)
                var changes: [String] = []
                if !same(g.quantity, w.quantity) { changes.append("quantity \(q(g.quantity)) → \(q(w.quantity))") }
                if !samePrice(g.stop, w.stop), let s = w.stop { changes.append("stop \(g.stop.map(p) ?? "—") → \(p(s))") }
                if !samePrice(g.target, w.target), let tg = w.target { changes.append("target \(g.target.map(p) ?? "—") → \(p(tg))") }
                steps.append(Step(kind: .modify, text: "Modify the GTT “\(describe(g, side: side))”: \(changes.joined(separator: ", "))."))
            } else {
                steps.append(Step(kind: .create, text: "Create a GTT → \(w.kindText == "OCO" ? "OCO (target + stop-loss)" : "single, stop-loss"): \(describe(w, side: side))."))
            }
        }
        for g in free {
            let why = g.stop == nil ? "target only — these shares have no stop" : "more than the shares you hold"
            steps.append(Step(kind: .cancel, text: "Cancel the GTT “\(describe(g, side: side))” (\(why))."))
        }
        // Cancel before create, so the shares are free for the new order.
        steps.sort { order($0.kind) < order($1.kind) }

        let stopQty = have.filter { $0.stop != nil }.reduce(0) { $0 + $1.quantity }
        let allQty = have.reduce(0) { $0 + $1.quantity }
        if have.isEmpty {
            notes.append("No GTT at Upstox: nothing sells these \(q(held)) shares if the price falls.")
        } else {
            if stopQty < held - 1e-9 { notes.append("\(q(held - stopQty)) of your \(q(held)) shares have no stop at Upstox now.") }
            if allQty > held + 1e-9 { notes.append("The GTTs cover \(q(allQty)) shares and you hold \(q(held)): if several fire, Upstox tries to sell more than you own.") }
        }
        if let price, price > 0 {
            let past = t.isLong ? price <= t.stopLoss : price >= t.stopLoss
            if past {
                notes.append("The price (\(p(price))) is already past your stop (\(p(t.stopLoss))). A GTT stop placed there fires at once: exit by hand, or decide a new stop first.")
            }
        }
        if state.unsettled > 1e-9 {
            notes.append("\(q(min(state.unsettled, held))) of these shares are not settled yet (bought today or on the last trading day). A GTT may not sell them until they reach your demat account — normally the next trading morning. Place the GTT now if Upstox accepts it and check it again then.")
        }
        return Advice(held: held, unsettled: state.unsettled, wanted: want, have: have, steps: steps, notes: notes)
    }

    // MARK: Text

    static func describe(_ w: Wanted, side: String) -> String { line(side, w.quantity, w.target, w.stop) }
    static func describe(_ g: BrokerGTT, side: String) -> String { line(side, g.quantity, g.target, g.stop) }

    private static func line(_ side: String, _ qty: Double, _ target: Double?, _ stop: Double?) -> String {
        var parts = ["\(side) \(q(qty))"]
        if let target { parts.append("target \(p(target))") }
        if let stop { parts.append("stop \(p(stop))") }
        return parts.joined(separator: " · ")
    }

    static func q(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }
    static func p(_ v: Double) -> String { "₹" + v.formatted(.number.precision(.fractionLength(0...2)).grouping(.automatic).locale(Locale(identifier: "en_IN"))) }

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
    private static func samePrice(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (x?, y?): abs(x - y) <= max(0.05, y * 0.001)
        default: false
        }
    }
    private static func score(_ g: BrokerGTT, _ w: Wanted) -> Double {
        (samePrice(g.stop, w.stop) ? 0 : 1) + (samePrice(g.target, w.target) ? 0 : 1) + (same(g.quantity, w.quantity) ? 0 : 0.5)
    }
    private static func order(_ k: Step.Kind) -> Int { k == .cancel ? 0 : k == .modify ? 1 : 2 }
}

// MARK: - Minimum-size guard

nonisolated enum SizeGuard {
    /// Charges should stay under this share of the money at risk on a swing trade.
    static let limit = 0.10

    nonisolated struct Warning: Hashable, Sendable {
        var charges: Double
        var riskMoney: Double
        var share: Double           // charges ÷ risk
        var quantity: Double
        /// Smallest quantity where charges fall to the limit; nil when no size gets there at this stop distance.
        var minimumQuantity: Double?
        var minimumValue: Double?
    }

    /// Nil when the size is fine, or the charges are not known exactly for this product.
    static func check(_ i: Instrument, entry: Double, stop: Double, quantity: Double, rates: Charges.Rates = .upstox) -> Warning? {
        guard Charges.applies(to: i), let c = Charges.plan(i, entry: entry, stop: stop, target: nil, quantity: quantity, rates: rates),
              c.riskMoney > 0, c.shareOfRisk > limit + 1e-9 else { return nil }
        let risk = abs(entry - stop)
        // fixed + percent × V = limit × (risk ÷ entry) × V
        let denominator = limit * (risk / entry) - rates.percentRoundTrip
        var minQty: Double?, minValue: Double?
        if denominator > 0 {
            let v = rates.fixedRoundTrip / denominator
            minQty = (v / entry).rounded(.up)
            minValue = (minQty ?? 0) * entry
        }
        return Warning(charges: c.chargesAtStop, riskMoney: c.riskMoney, share: c.shareOfRisk, quantity: quantity,
                       minimumQuantity: minQty, minimumValue: minValue)
    }
}
