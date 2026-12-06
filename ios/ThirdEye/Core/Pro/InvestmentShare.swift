import Foundation

/// Plain text for the share sheet: one stock from the monthly list, or the whole list.
nonisolated enum InvestmentShare {
    static func text(_ e: InvestmentEntry, list: InvestmentList, advice: InvestmentAdvice?, trade: Trade?, analysis: AnalysisRun?,
                     now: Date = Date()) -> String {
        var lines: [String] = []
        let month = list.at.formatted(.dateTime.month(.wide).year())
        lines.append("📈 \(e.instrument.symbol) (\(e.instrument.exchange)) — Third Eye investment list, \(month)")
        var facts = ["Rank \(e.rank) of \(list.entries.count)", String(format: "12-month return %+.0f%%", e.mom12)]
        if let b = e.belowHigh { facts.append(b < 0.05 ? "at its 52-week high" : String(format: "%.1f%% below its high", b)) }
        if let s = e.sector { facts.append(s) }
        lines.append(facts.joined(separator: " · "))
        if let a = advice { lines.append("Action: \(label(a.action)) — \(a.reason)") }

        if let t = trade, !t.isInvestment, t.status == .open || t.status == .upcoming, t.stopLoss > 0 {
            lines.append("")
            lines.append("Trade plan (\(t.badge.title)):")
            lines.append("Entry \(p(t.plannedEntryLow))–\(p(t.plannedEntryHigh))")
            lines.append("Stop-loss \(p(t.stopLoss))")
            lines += tps(t.takeProfits)
            lines.append("Complete by \(t.completeBy.formatted(date: .abbreviated, time: .omitted))")
        } else if let plan = analysis?.plan, plan.issues.isEmpty, plan.stopLoss > 0, let run = analysis {
            lines.append("")
            lines.append("Plan from the analysis of \(run.startedAt.formatted(date: .abbreviated, time: .omitted)) (\(plan.badge.title)):")
            lines.append("Entry \(p(plan.entryLow))–\(p(plan.entryHigh))")
            lines.append("Stop-loss \(p(plan.stopLoss))")
            lines += tps(plan.takeProfits)
            lines.append("Complete by \(plan.completeBy.formatted(date: .abbreviated, time: .omitted))")
        } else {
            lines.append("")
            lines.append("Investment of the month: no stop-loss and no target. Hold it while it stays among the strongest \(InvestmentBuilder.keepRank) in the NIFTY 200 and in its uptrend (checked every trading day); the next review is \(nextReview(now).formatted(date: .long, time: .omitted)).")
        }
        lines.append("")
        lines.append("Price when listed \(p(e.price)). For information only — not investment advice.")
        return lines.joined(separator: "\n")
    }

    static func whole(_ list: InvestmentList, advice: [String: InvestmentAdvice], now: Date = Date()) -> String {
        var lines = ["📋 Third Eye investment list — \(list.universe), \(list.at.formatted(date: .abbreviated, time: .omitted))",
                     "The \(list.entries.count) strongest stocks over 12 months that are in an uptrend. Hold while in the top \(InvestmentBuilder.keepRank) and in the uptrend; next review \(nextReview(now).formatted(date: .abbreviated, time: .omitted)).", ""]
        for e in list.entries {
            let a = advice[e.instrument.id].map { " · \(label($0.action))" } ?? ""
            lines.append(String(format: "%d. %@  12 m %+.0f%%", e.rank, e.instrument.symbol, e.mom12) + a)
        }
        lines.append("")
        lines.append("No stop-loss or target on investments — the monthly rule is the exit. For information only — not investment advice.")
        return lines.joined(separator: "\n")
    }

    static func label(_ a: InvestmentAdvice.Action) -> String {
        switch a {
        case .buy: "BUY"
        case .full: "LIST FULL"
        case .hold: "HOLD"
        case .sell: "SELL"
        case .watch: "WATCH"
        case .swing: "SWING TRADE"
        case .outside: "NOT ON LIST"
        }
    }

    /// The 1st of next month (IST).
    static func nextReview(_ now: Date) -> Date {
        let cal = MarketClock.ist
        let start = cal.dateInterval(of: .month, for: now)?.start ?? now
        return cal.date(byAdding: .month, value: 1, to: start) ?? now
    }

    private static func tps(_ list: [TakeProfit]) -> [String] {
        list.prefix(5).map { tp in
            let at = tp.price.map { p($0) } ?? "trailing stop"
            let r = tp.rMultiple.map { String(format: " (%.1fR)", $0) } ?? ""
            return "TP\(tp.stage) \(at)\(r) — book \(Int(tp.bookPercent))%"
        }
    }

    private static func p(_ v: Double) -> String {
        "₹" + v.formatted(.number.precision(.fractionLength(0...2)).grouping(.automatic).locale(Locale(identifier: "en_IN")))
    }
}
