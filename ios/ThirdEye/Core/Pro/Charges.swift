import Foundation

/// What a trade costs at the broker (Pro mode → Charges).
///
/// NSE/BSE cash shares use Upstox's published price list of 1 March 2026: ₹20 per executed delivery order, STT 0.1 %
/// on each side, exchange charge 0.00307 %, stamp duty 0.015 % on the buy, SEBI ₹10 per crore, 18 % GST on brokerage,
/// exchange, SEBI and DP charges, and a ₹20 DP charge per share name on each day you sell delivered shares. Shares
/// bought and sold on the same day are taxed as intraday (STT 0.025 % on the sell, stamp 0.003 %) and pay no DP charge.
/// Every other product falls back to the round-trip percentage the history check already uses.
/// These are estimates from the price list — the contract note is the final word.
nonisolated enum Charges {
    nonisolated struct Rates: Hashable, Sendable {
        var brokeragePerOrder = 20.0
        var intradayBrokerageRate = 0.001      // Intraday product: 0.1 % or ₹20, whichever is lower
        var sttDelivery = 0.001
        var sttIntradaySell = 0.00025
        var exchange = 0.0000307
        var stampDelivery = 0.00015
        var stampIntraday = 0.00003
        var sebi = 0.000001
        var gst = 0.18
        var dpPerSellDay = 20.0

        static let upstox = Rates()

        /// Charges that do not depend on the size: buy order + sell order + DP, with GST.
        var fixedRoundTrip: Double { (2 * brokeragePerOrder + dpPerSellDay) * (1 + gst) }
        /// Charges that grow with the position value (delivery, both sides).
        var percentRoundTrip: Double { 2 * sttDelivery + stampDelivery + 2 * (exchange + sebi) * (1 + gst) }
    }

    nonisolated struct Leg: Hashable, Sendable {
        var brokerage = 0.0
        var stt = 0.0
        var exchange = 0.0
        var stamp = 0.0
        var sebi = 0.0
        var dp = 0.0
        var gst = 0.0
        var total: Double { brokerage + stt + exchange + stamp + sebi + dp + gst }
    }

    /// Indian cash shares and ETFs at Upstox — the only products with a known price list.
    static func applies(to i: Instrument) -> Bool {
        i.provider == .upstox && (i.kind == .equity || i.kind == .etf) && i.segment.hasSuffix("_EQ")
    }

    /// One executed order. `sameDay`: this value was bought and sold on the same day. `dp`: the first sell of
    /// delivered shares of this name on that day.
    static func order(value: Double, isBuy: Bool, sameDay: Bool = false, intradayProduct: Bool = false, dp: Bool = false,
                      rates: Rates = .upstox) -> Leg {
        guard value > 0 else { return Leg() }
        var l = Leg()
        l.brokerage = intradayProduct ? min(rates.brokeragePerOrder, value * rates.intradayBrokerageRate) : rates.brokeragePerOrder
        l.stt = sameDay ? (isBuy ? 0 : value * rates.sttIntradaySell) : value * rates.sttDelivery
        l.exchange = value * rates.exchange
        l.stamp = isBuy ? value * (sameDay ? rates.stampIntraday : rates.stampDelivery) : 0
        l.sebi = value * rates.sebi
        l.dp = (!isBuy && !sameDay && dp) ? rates.dpPerSellDay : 0
        l.gst = rates.gst * (l.brokerage + l.exchange + l.sebi + l.dp)
        return l
    }

    /// Estimated charges for buying `quantity` at `entry` and selling all of it at `exit` in `sells` orders, each on
    /// its own day.
    static func roundTrip(_ i: Instrument, entry: Double, exit: Double, quantity: Double, sells: Int = 1,
                          rates: Rates = .upstox) -> Double {
        guard quantity > 0, entry > 0, exit > 0 else { return 0 }
        guard applies(to: i) else {
            return PlanReplay.roundTripCostPct(i) / 100 * entry * quantity * i.contractSize
        }
        let n = max(sells, 1)
        var total = order(value: entry * quantity, isBuy: true, rates: rates).total
        for _ in 0..<n { total += order(value: exit * quantity / Double(n), isBuy: false, dp: true, rates: rates).total }
        return total
    }

    /// Charges of a plan next to its risk.
    nonisolated struct PlanCost: Hashable, Sendable {
        var quantity: Double
        var positionValue: Double
        var riskMoney: Double           // quantity × |entry − stop|
        var charges: Double             // buy + the planned sells at the target (at the stop when there is no target)
        var chargesAtStop: Double       // buy + one sell at the stop
        var netAtTarget: Double?        // profit at the target after charges
        var netAtStop: Double           // loss at the stop including charges (negative)
        var minimumValue: Double?       // position value where charges fall to `limit` of the risk; nil = never at this stop
        var minimumQuantity: Double?
        var exact: Bool                 // false = only a percentage is known for this product

        /// Charges should stay under this share of the money at risk.
        static let limit = 0.15

        var shareOfRisk: Double { riskMoney > 0 ? chargesAtStop / riskMoney : 0 }
        var tooHigh: Bool { shareOfRisk > Self.limit + 1e-9 }
    }

    static func plan(_ i: Instrument, entry: Double, stop: Double, target: Double?, quantity: Double, sells: Int = 1,
                     rates: Rates = .upstox) -> PlanCost? {
        let risk = abs(entry - stop)
        guard quantity > 0, entry > 0, stop > 0, risk > 0 else { return nil }
        let size = i.contractSize
        let long = stop < entry
        let riskMoney = risk * quantity * size
        let atStop = roundTrip(i, entry: entry, exit: stop, quantity: quantity, sells: 1, rates: rates)
        let atTarget = target.map { roundTrip(i, entry: entry, exit: $0, quantity: quantity, sells: sells, rates: rates) }
        let netTarget = target.map { t in (long ? t - entry : entry - t) * quantity * size - (atTarget ?? 0) }
        var minValue: Double?
        var minQty: Double?
        if applies(to: i) {
            // fixed + percent × V = limit × (risk ÷ entry) × V
            let denominator = PlanCost.limit * (risk / entry) - rates.percentRoundTrip
            if denominator > 0 {
                let v = rates.fixedRoundTrip / denominator
                minValue = v
                minQty = (v / entry).rounded(.up)
            }
        }
        return PlanCost(quantity: quantity, positionValue: entry * quantity * size, riskMoney: riskMoney,
                        charges: atTarget ?? atStop, chargesAtStop: atStop, netAtTarget: netTarget,
                        netAtStop: -riskMoney - atStop, minimumValue: minValue, minimumQuantity: minQty, exact: applies(to: i))
    }

    /// Estimated charges of every fill of an Indian cash-share trade, worked out from all its fills together: what was
    /// bought and sold on the same day is taxed as intraday, and the DP charge is paid once per day you sell delivered
    /// shares. Empty for other products.
    static func fees(for t: Trade, rates: Rates = .upstox) -> [UUID: Double] {
        guard applies(to: t.instrument) else { return [:] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        var out: [UUID: Double] = [:]
        let days = Dictionary(grouping: t.fills) { cal.startOfDay(for: $0.date) }
        for fills in days.values {
            func isBuy(_ f: Fill) -> Bool { (f.kind == .entry) == t.isLong }
            let bought = fills.filter(isBuy).reduce(0.0) { $0 + $1.quantity }
            let sold = fills.filter { !isBuy($0) }.reduce(0.0) { $0 + $1.quantity }
            let squared = min(bought, sold)
            let buyShare = bought > 0 ? squared / bought : 0
            let sellShare = sold > 0 ? squared / sold : 0
            var dpCharged = false
            // Brokerage is per order, and one order can fill in several pieces: fills on the same side less than a
            // minute apart count as one order.
            var lastBuy: Date?, lastSell: Date?
            for f in fills.sorted(by: { $0.date < $1.date }) where f.quantity > 0 && f.price > 0 {
                let buy = isBuy(f)
                let value = f.price * f.quantity
                let same = value * (buy ? buyShare : sellShare)
                let delivered = value - same
                let previous = buy ? lastBuy : lastSell
                let sameOrder = previous.map { f.date.timeIntervalSince($0) < 60 } ?? false
                if buy { lastBuy = f.date } else { lastSell = f.date }
                var l = Leg()
                l.brokerage = sameOrder ? 0 : rates.brokeragePerOrder
                l.stt = delivered * rates.sttDelivery + (buy ? 0 : same * rates.sttIntradaySell)
                l.exchange = value * rates.exchange
                l.stamp = buy ? delivered * rates.stampDelivery + same * rates.stampIntraday : 0
                l.sebi = value * rates.sebi
                if !buy, delivered > 1e-6, !dpCharged {
                    l.dp = rates.dpPerSellDay
                    dpCharged = true
                }
                l.gst = rates.gst * (l.brokerage + l.exchange + l.sebi + l.dp)
                out[f.id] = (l.total * 100).rounded() / 100
            }
        }
        return out
    }

    /// Brings a trade's fees in line with the switch: with `on`, fills without a fee (or with an earlier estimate)
    /// get the estimate; with it off, earlier estimates are removed. Fees you typed yourself are never touched.
    /// Returns nil when nothing changed.
    static func applyEstimates(to trade: Trade, on: Bool) -> Trade? {
        var t = trade
        var changed = false
        if on {
            guard applies(to: t.instrument) else { return nil }
            let estimates = fees(for: t)
            for i in t.fills.indices {
                guard t.fills[i].fees == 0 || t.fills[i].feesAuto == true, let e = estimates[t.fills[i].id], e > 0 else { continue }
                if abs(t.fills[i].fees - e) > 0.005 || t.fills[i].feesAuto != true {
                    t.fills[i].fees = e
                    t.fills[i].feesAuto = true
                    changed = true
                }
            }
        } else {
            for i in t.fills.indices where t.fills[i].feesAuto == true {
                t.fills[i].fees = 0
                t.fills[i].feesAuto = nil
                changed = true
            }
        }
        return changed ? t : nil
    }
}
