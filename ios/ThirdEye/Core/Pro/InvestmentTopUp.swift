import Foundation

// MARK: - Top-up with new money (0.30.0)
//
// Where spare cash goes when every place on the list is already bought. Worked out in code, no AI call:
// 1. the Steady mix first, up to the split you chose (Steady mix → My split), and
// 2. the rest to the list holdings that are smallest now, filling them up towards an equal size.
// The tested rule held equal amounts in each stock and put them back to equal every month, so topping up the
// smallest ones moves the portfolio towards what was tested. Picking stocks for top-ups by AI was not tested:
// in the 2011–2026 test the AI's chart score did not predict returns.

nonisolated struct TopUpHolding: Hashable, Sendable {
    var key: String
    var symbol: String
    var value: Double
    var price: Double
}

nonisolated struct TopUpBuy: Hashable, Sendable, Identifiable {
    var id: String { key }
    var key: String
    var symbol: String
    var price: Double
    var shares: Double
    var amount: Double { shares * price }
    var valueAfter: Double
}

nonisolated struct TopUpPlan: Hashable, Sendable {
    var cash: Double
    /// To the Steady mix (0 when the split is reached, not chosen, or the mix is off).
    var toMix: Double
    var buys: [TopUpBuy]
    /// The equal size the list holdings are filled towards.
    var level: Double
    /// Rupees not placed: less than one share of the next stock.
    var left: Double
    var toShares: Double { buys.reduce(0) { $0 + $1.amount } }
}

nonisolated enum InvestmentTopUp {
    /// Smaller amounts are not worth the charges (about ₹20 a buy).
    static let minimum = 2_000.0

    /// `mixValue`/`otherValue`/`targetPercent`: the Steady mix split (targetPercent 0 = not chosen or mix off).
    /// `holdings`: the list stocks you HOLD (not WATCH, SELL or swing trades), at today's price.
    static func plan(cash: Double, mixValue: Double, otherValue: Double, targetPercent: Int,
                     holdings: [TopUpHolding]) -> TopUpPlan? {
        guard cash >= minimum else { return nil }
        var toMix = 0.0
        if targetPercent > 0, targetPercent < 100,
           let fresh = SteadyMix.split(mixValue: mixValue, otherValue: otherValue, targetPercent: targetPercent)?.fresh {
            toMix = min(cash, fresh.rounded(.down))
        }
        var rest = cash - toMix
        let list = holdings.filter { $0.price > 0 }.sorted { ($0.value, $0.symbol) < ($1.value, $1.symbol) }
        guard !list.isEmpty, rest > 0 else {
            return TopUpPlan(cash: cash, toMix: toMix, buys: [], level: 0, left: rest)
        }
        // Water level L: Σ max(0, L − value) = rest.
        var level = list[0].value
        var spent = 0.0
        for n in 1...list.count {
            let next = n < list.count ? list[n].value : .infinity
            let need = Double(n) * (next - level)
            if spent + need >= rest {
                level += (rest - spent) / Double(n)
                break
            }
            spent += need
            level = next
        }
        // Whole shares under the level, smallest holding first; then the leftover buys more of the smallest.
        var buys: [String: Double] = [:]
        for h in list where h.value < level {
            let n = ((level - h.value) / h.price).rounded(.down)
            if n >= 1, n * h.price <= rest { buys[h.key] = n; rest -= n * h.price }
        }
        var bought = true
        while bought {
            bought = false
            for h in list.sorted(by: { $0.value + (buys[$0.key] ?? 0) * $0.price < $1.value + (buys[$1.key] ?? 0) * $1.price })
            where h.price <= rest {
                buys[h.key, default: 0] += 1
                rest -= h.price
                bought = true
                break
            }
        }
        let out = list.compactMap { h -> TopUpBuy? in
            guard let n = buys[h.key], n >= 1 else { return nil }
            return TopUpBuy(key: h.key, symbol: h.symbol, price: h.price, shares: n, valueAfter: h.value + n * h.price)
        }.sorted { $0.amount > $1.amount }
        return TopUpPlan(cash: cash, toMix: toMix, buys: out, level: level, left: rest)
    }

    /// The list holdings that a top-up may fill, from the latest list, the daily check and Upstox's holdings.
    static func holdings(_ list: InvestmentList, positions: [BrokerPosition], lostUptrend: Set<String>,
                         swing: Set<String>) -> [TopUpHolding] {
        var byKey: [String: TopUpHolding] = [:]
        for p in positions where p.quantity > 0 && p.instrumentKey.contains("_EQ|") && !SteadyMix.isPart(p.symbol) {
            let key = UpstoxReconciler.productKey(p.instrumentKey)
            guard !swing.contains(key),
                  InvestmentBuilder.verdict(list, key: key, lostUptrend: lostUptrend).action == .hold else { continue }
            let price = p.lastPrice ?? p.averagePrice
            var h = byKey[key] ?? TopUpHolding(key: key, symbol: p.symbol, value: 0, price: price)
            h.value += p.quantity * price
            byKey[key] = h
        }
        return Array(byKey.values)
    }
}
