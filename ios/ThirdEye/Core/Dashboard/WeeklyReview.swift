import Foundation
import UserNotifications

// MARK: - Weekly review (0.23.0)
//
// One page every Friday evening, worked out in code (no AI call): what was bought and sold in the week, the result
// after charges, which of the plan's rules held and which broke, and the one thing to fix next week.

nonisolated struct WeeklyReview: Sendable {
    nonisolated struct Line: Hashable, Sendable, Identifiable {
        var id: UUID
        var tradeID: UUID
        var symbol: String
        var date: Date
        var quantity: Double
        var price: Double
        /// "TP1", "Stop", "Sold" for a sale; nil for a buy.
        var label: String?
        /// A sale's result after its own fee.
        var result: Double?
    }

    nonisolated struct Rule: Hashable, Sendable, Identifiable {
        nonisolated enum State: Int, Sendable { case broken = 0, watch, ok }
        var id: String
        var title: String
        var state: State
        var detail: String
        /// What to do about it; nil while it holds.
        var fix: String?
    }

    var start: Date
    var end: Date
    var bought: [Line] = []
    var sold: [Line] = []
    /// Closed results in the week minus every charge paid in it (buys included).
    var result = 0.0
    var charges = 0.0
    var targetsBooked = 0
    var stopsHit = 0
    var rules: [Rule] = []

    var broken: [Rule] { rules.filter { $0.state == .broken } }
    var followed: [Rule] { rules.filter { $0.state == .ok } }

    /// The first broken rule in order of harm; else the first thing to watch.
    var oneThing: Rule? { rules.first { $0.state == .broken } ?? rules.first { $0.state == .watch } }

    /// Monday 00:00 IST of the week holding `now`, moved back `weeksBack` weeks.
    static func weekStart(_ now: Date = Date(), weeksBack: Int = 0) -> Date {
        var cal = MarketClock.ist
        cal.firstWeekday = 2
        let start = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return cal.date(byAdding: .day, value: -7 * weeksBack, to: start) ?? start
    }

    /// `stops`: the current Upstox stop checks (they describe now, so they are only used for the running week).
    static func build(trades all: [Trade], stops: [UpstoxReconciler.StopCheck] = [], weeksBack: Int = 0, now: Date = Date(),
                      currency: String = "INR") -> WeeklyReview {
        let start = weekStart(now, weeksBack: weeksBack)
        let end = min(now, start.addingTimeInterval(7 * 86_400))
        var r = WeeklyReview(start: start, end: end)
        let trades = all.filter { $0.mode == .real && $0.status != .cancelled && $0.instrument.currency == currency }
        func inWeek(_ d: Date) -> Bool { d >= start && d < start.addingTimeInterval(7 * 86_400) && d <= now }

        for t in trades {
            let entries = t.fills.filter { $0.kind == .entry }
            let qty = entries.reduce(0) { $0 + $1.quantity }
            let avg = qty > 0 ? entries.reduce(0) { $0 + $1.quantity * $1.price } / qty : 0
            let dir: Double = t.isLong ? 1 : -1
            for f in t.fills where inWeek(f.date) {
                r.charges += f.fees
                if f.kind == .entry {
                    r.bought.append(Line(id: f.id, tradeID: t.id, symbol: t.instrument.symbol, date: f.date, quantity: f.quantity, price: f.price))
                    r.result -= f.fees
                } else {
                    let res = dir * (f.price - avg) * f.quantity * t.instrument.contractSize - f.fees
                    let atStop = t.stopLoss > 0 && abs(f.price - t.stopLoss) <= max(t.stopLoss * 0.004, 0.05) && f.takeProfitStage == nil
                    let label = f.takeProfitStage.map { "TP\($0)" } ?? (atStop || res < 0 ? "Stop / loss" : "Sold")
                    r.sold.append(Line(id: f.id, tradeID: t.id, symbol: t.instrument.symbol, date: f.date, quantity: f.quantity, price: f.price,
                                       label: label, result: res))
                    r.result += res
                    if f.takeProfitStage != nil { r.targetsBooked += 1 } else if res < 0 { r.stopsHit += 1 }
                }
            }
        }
        r.bought.sort { $0.date < $1.date }
        r.sold.sort { $0.date < $1.date }

        // Trades the week touched: open now, or with a fill or close in the week.
        let active = trades.filter { t in
            !t.isInvestment && (t.status == .open || t.fills.contains { inWeek($0.date) } || (t.closedAt.map(inWeek) ?? false))
        }
        let open = active.filter { $0.status == .open }
        var rules: [Rule] = []

        if weeksBack == 0 {
            let missing = stops.filter { $0.brokerStop == nil }
            rules.append(Rule(id: "stop", title: "Every position has a stop at Upstox", state: missing.isEmpty ? .ok : .broken,
                              detail: missing.isEmpty ? (stops.isEmpty ? "Nothing to check (no open swing position read from Upstox)." : "All \(stops.count) positions are protected.")
                                                      : "No stop order for " + names(missing.map(\.name)) + ".",
                              fix: missing.isEmpty ? nil : "Place the GTT the same day you buy. The trade page shows exactly what to type."))
            let over = stops.filter(\.overCovered)
            rules.append(Rule(id: "cover", title: "Stop orders match the shares held", state: over.isEmpty ? .ok : .broken,
                              detail: over.isEmpty ? "No order would sell more than you own."
                                                   : names(over.map { "\($0.name) (\(GTTAdvisor.q($0.orderQuantity)) in orders, \(GTTAdvisor.q($0.held)) held)" }) + ".",
                              fix: over.isEmpty ? nil : "After every partial sale, cut the GTT quantities to the shares left."))
            let differ = stops.filter { s in s.brokerStop.map { abs($0 - s.appStop) > max(0.5, s.appStop * 0.001) } ?? false }
            rules.append(Rule(id: "agree", title: "Upstox and Third Eye show the same stop", state: differ.isEmpty ? .ok : .broken,
                              detail: differ.isEmpty ? "The stops agree." : names(differ.map { "\($0.name) (app \(GTTAdvisor.p($0.appStop)), Upstox \(GTTAdvisor.p($0.brokerStop ?? 0)))" }) + ".",
                              fix: differ.isEmpty ? nil : "Decide which stop is right and change the other the same day."))
        }

        // Stop moved towards the price before 2R was reached.
        var movedEarly: [String] = [], breakeven: [String] = []
        for t in active where t.initialStop > 0 && t.stopLoss > 0 {
            let tighter = t.isLong ? t.stopLoss > t.initialStop + 1e-9 : t.stopLoss < t.initialStop - 1e-9
            guard tighter else { continue }
            let booked = Set(t.fills.compactMap(\.takeProfitStage))
            let bestR = t.takeProfits.filter { booked.contains($0.stage) }.compactMap(\.rMultiple).max() ?? 0
            guard bestR < 2 else { continue }
            let entry = TradeMath.summary(t, lastPrice: nil).averageEntry ?? t.plannedEntryMid
            let pastEntry = t.isLong ? t.stopLoss > entry * 1.0005 : t.stopLoss < entry * 0.9995
            if booked.contains(1) && !pastEntry { breakeven.append(t.instrument.symbol) } else { movedEarly.append(t.instrument.symbol) }
        }
        if !movedEarly.isEmpty {
            rules.append(Rule(id: "moved", title: "Stops not tightened before 2R", state: .broken,
                              detail: "Stop moved closer before the trade reached 2R: " + names(movedEarly) + ".",
                              fix: "Leave the stop where the plan put it until 2R. In the 15-year test, tightening early turned winners into small exits."))
        } else if !breakeven.isEmpty {
            rules.append(Rule(id: "moved", title: "Stops not tightened before 2R", state: .watch,
                              detail: "Stop at breakeven after TP1 on " + names(breakeven) + ". That is the classic plan's rule; in the 15-year test it cost results (a small dip closes the trade).",
                              fix: "Consider the Pro plan shape (Settings → Pro settings), which keeps the first stop until 2R."))
        } else {
            rules.append(Rule(id: "moved", title: "Stops not tightened before 2R", state: .ok, detail: "No stop was moved early.", fix: nil))
        }

        // Positions too small for their charges (bought in the week).
        var small: [String] = []
        for t in active where t.fills.contains(where: { $0.kind == .entry && inWeek($0.date) }) && t.initialStop > 0 {
            let s = TradeMath.summary(t, lastPrice: nil)
            guard let entry = s.averageEntry, s.entryQuantity > 0,
                  let w = SizeGuard.check(t.instrument, entry: entry, stop: t.initialStop, quantity: s.entryQuantity) else { continue }
            small.append("\(t.instrument.symbol) (\(GTTAdvisor.q(s.entryQuantity)) shares, charges \(Int((w.share * 100).rounded()))% of the risk)")
        }
        rules.append(Rule(id: "size", title: "Each trade is big enough for its charges", state: small.isEmpty ? .ok : .broken,
                          detail: small.isEmpty ? "No new position lost more than \(Int(SizeGuard.limit * 100))% of its risk to charges." : names(small) + ".",
                          fix: small.isEmpty ? nil : "Take the size the new-trade sheet suggests, or skip the trade. One or two shares cannot cover ₹70 of fixed charges."))

        let overdue = open.filter { $0.completeBy < now }.map(\.instrument.symbol)
        rules.append(Rule(id: "time", title: "No trade past its time limit", state: overdue.isEmpty ? .ok : .broken,
                          detail: overdue.isEmpty ? "Every open trade is inside its time." : "Past the plan's time: " + names(overdue) + ".",
                          fix: overdue.isEmpty ? nil : "Exit, or decide on purpose to keep it and set a new date."))

        // Order of harm: unprotected shares first.
        let order = ["stop", "cover", "moved", "size", "agree", "time"]
        r.rules = rules.sorted {
            ($0.state.rawValue, order.firstIndex(of: $0.id) ?? 9) < ($1.state.rawValue, order.firstIndex(of: $1.id) ?? 9)
        }
        return r
    }

    private static func names(_ list: [String]) -> String {
        list.count <= 4 ? list.joined(separator: ", ") : list.prefix(4).joined(separator: ", ") + " and \(list.count - 4) more"
    }
}

/// The Friday reminder for the weekly review.
enum WeeklyReviewReminder {
    static let id = "weekly.review"

    /// Every Friday at 18:00 (the phone's time).
    static func schedule() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = "📋 Your weekly review is ready"
        content.body = "What you bought and sold, the result after charges, the rules that held and broke, and one thing to fix next week. Open Third Eye → Home → Weekly review."
        content.sound = .default
        var when = DateComponents()
        when.weekday = 6
        when.hour = 18
        when.minute = 0
        try? await center.add(UNNotificationRequest(identifier: id, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)))
    }
}
