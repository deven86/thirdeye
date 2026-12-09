import Foundation

// MARK: - Dashboard (0.21.0)
//
// Everything on the Home dashboard that is a decision, worked out in code from what the app already knows:
// open trades and live prices, the Upstox stop orders, the daily investment check and NIFTY, the PC monitor.
// Urgent items turn the app red until they are fixed (or acknowledged for the day).

nonisolated struct DashItem: Identifiable, Hashable, Sendable {
    nonisolated enum Level: Int, Comparable, Sendable {
        case urgent = 0, important, action
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    nonisolated enum Link: Hashable, Sendable {
        case trade(UUID), upstox, alerts, investments, marketData, mix, none
    }

    var id: String
    var level: Level
    var title: String
    var detail: String
    var systemImage: String
    var link: Link = .none
}

nonisolated enum DashboardBuilder {
    nonisolated struct Inputs: Sendable {
        var trades: [Trade]
        /// Instrument id → last price.
        var prices: [String: Double]
        var stops: [UpstoxReconciler.StopCheck] = []
        var mismatches: Int = 0
        /// Upstox fills held back by the quantity check.
        var toCheck: Int = 0
        /// Symbols of held investments the daily check found out of their uptrend.
        var lostUptrend: [String] = []
        var market: InvestmentWatch.Market?
        var upstoxLoggedIn: Bool
        var monitorPaired = false
        var monitorOnline = true
        /// BUY labels on the latest investment list (places free and not held).
        var listBuys: [String] = []
        /// SELL labels on the latest investment list (out of the top 20, or out of its uptrend at the review).
        var listSells: [String] = []
        var listDue = false
        /// The Steady mix is on and this month's check is not recorded yet.
        var mixDue = false
        /// Cash free to buy with at Upstox (investment list on, nothing to sell or buy on it).
        var topUpCash: Double?
        /// Product key → shares not settled yet (bought today or on the last trading day).
        var unsettled: [String: Double] = [:]
        var now = Date()
    }

    static func items(_ i: Inputs) -> [DashItem] {
        var out: [DashItem] = []
        let real = i.trades.filter { $0.mode == .real }
        let openSwing = real.filter { $0.status == .open && !$0.isInvestment }

        // --- Urgent
        for t in openSwing {
            guard let p = i.prices[t.instrument.id], t.stopLoss > 0 else { continue }
            let st = LiveActivityManager.state(t, price: p, now: i.now)
            if st.status == "stop" {
                out.append(DashItem(id: "stop.\(t.id)", level: .urgent, title: "\(t.instrument.symbol): stop hit, trade still open",
                                    detail: "Price \(FeatureEngine.plain(p)) is past your stop \(FeatureEngine.plain(t.stopLoss)). Exit what is left (check whether Upstox already sold it) and record the exit.",
                                    systemImage: "exclamationmark.octagon.fill", link: .trade(t.id)))
            }
        }
        for s in i.stops {
            if s.brokerStop == nil {
                out.append(DashItem(id: "nostop.\(s.tradeID)", level: .urgent, title: "\(s.name): no stop order at Upstox",
                                    detail: "You hold \(fmt(s.held)) and nothing sells them if the price falls to \(FeatureEngine.plain(s.appStop)). Place a GTT stop (OCO with the target) now.",
                                    systemImage: "shield.slash.fill", link: .trade(s.tradeID)))
            } else if s.overCovered {
                out.append(DashItem(id: "over.\(s.tradeID)", level: .urgent, title: "\(s.name): stop orders for \(fmt(s.orderQuantity)) shares, you hold \(fmt(s.held))",
                                    detail: "If the price falls, several orders fire and try to sell more than you own. Cut the GTT quantities so they add up to \(fmt(s.held)).",
                                    systemImage: "square.stack.3d.down.right.fill", link: .trade(s.tradeID)))
            }
        }

        // --- Important
        if !i.upstoxLoggedIn, real.contains(where: { ($0.status == .open || $0.status == .upcoming) && $0.instrument.provider == .upstox }) {
            out.append(DashItem(id: "login", level: .important, title: "Upstox login needed",
                                detail: "Without it there are no prices, no stop checks and no sync for your open trades. Log in for today.",
                                systemImage: "key.slash.fill", link: .marketData))
        }
        for sym in i.lostUptrend.sorted() {
            out.append(DashItem(id: "lost.\(sym)", level: .important, title: "\(sym): out of its uptrend — watch",
                                detail: "Nothing to do today. Keep it until the monthly review and sell it then if it is still out of its uptrend.",
                                systemImage: "eye.circle.fill", link: .investments))
        }
        if let m = i.market, m.depth == 2 {
            out.append(DashItem(id: "market.bear", level: .important, title: "Bear market: NIFTY 20% below its high",
                                detail: "Do not sell in a panic: investments are decided at the monthly review, swing trades keep their stops.",
                                systemImage: "chart.line.downtrend.xyaxis", link: .investments))
        }
        for s in i.stops where s.brokerStop != nil && !s.overCovered {
            if let b = s.brokerStop, abs(b - s.appStop) > max(0.5, s.appStop * 0.001) {
                out.append(DashItem(id: "differ.\(s.tradeID)", level: .important, title: "\(s.name): stops disagree",
                                    detail: "Third Eye \(FeatureEngine.plain(s.appStop)), Upstox \(FeatureEngine.plain(b)). Decide which is right and change the other.",
                                    systemImage: "arrow.left.arrow.right", link: .trade(s.tradeID)))
            }
        }
        for t in openSwing {
            if t.completeBy < i.now {
                out.append(DashItem(id: "time.\(t.id)", level: .important, title: "\(t.instrument.symbol): time limit reached",
                                    detail: "The plan's time is up. Exit, or decide on purpose to keep it.", systemImage: "hourglass.bottomhalf.filled",
                                    link: .trade(t.id)))
            }
            if let p = i.prices[t.instrument.id], t.stopLoss > 0, LiveActivityManager.state(t, price: p, now: i.now).status == "nearStop" {
                out.append(DashItem(id: "near.\(t.id)", level: .important, title: "\(t.instrument.symbol): close to the stop",
                                    detail: "Price \(FeatureEngine.plain(p)), stop \(FeatureEngine.plain(t.stopLoss)). Make sure the Upstox stop is in place; don't move it lower.",
                                    systemImage: "exclamationmark.triangle.fill", link: .trade(t.id)))
            }
        }
        for t in openSwing {
            guard let n = i.unsettled[UpstoxReconciler.productKey(t.instrument.id)], n > 1e-9 else { continue }
            out.append(DashItem(id: "t1.\(t.id)", level: .important, title: "\(t.instrument.symbol): \(GTTAdvisor.q(n)) shares settle next trading day",
                                detail: "Bought today or on the last trading day. A GTT may not sell them until they reach your demat account — watch the stop yourself today and check the GTT tomorrow morning.",
                                systemImage: "clock.badge.exclamationmark", link: .trade(t.id)))
        }
        if i.toCheck > 0 {
            out.append(DashItem(id: "check", level: .important, title: "\(i.toCheck) Upstox fill\(i.toCheck == 1 ? "" : "s") to check",
                                detail: "Not added: they would make Third Eye hold more or less than Upstox. Usually shares already counted — open the Upstox check to ignore or add them.",
                                systemImage: "checklist.unchecked", link: .upstox))
        }
        if i.mismatches > 0 {
            out.append(DashItem(id: "qty", level: .important, title: "\(i.mismatches) quantity difference\(i.mismatches == 1 ? "" : "s") with Upstox",
                                detail: "Third Eye and Upstox hold different quantities. Open the Upstox check to fix them.",
                                systemImage: "number.circle", link: .upstox))
        }
        if let m = i.market, m.depth < 2, m.below200 {
            out.append(DashItem(id: "market.weak", level: .important, title: "NIFTY is below its 200-day average",
                                detail: "The tested rule keeps buying the list. Pausing new BUYs now is the cautious choice: about 3 points a year less in the test, with a smaller worst fall.",
                                systemImage: "chart.line.downtrend.xyaxis", link: .investments))
        }
        if i.monitorPaired && !i.monitorOnline && !openSwing.isEmpty {
            out.append(DashItem(id: "pc", level: .important, title: "PC monitor offline",
                                detail: "No stop or target alerts while the app is closed. Wake the PC and check Tailscale.",
                                systemImage: "desktopcomputer.trianglebadge.exclamationmark", link: .alerts))
        }

        // --- Actions
        for t in openSwing {
            guard let p = i.prices[t.instrument.id] else { continue }
            let st = LiveActivityManager.state(t, price: p, now: i.now)
            if st.status == "target", let n = st.nextTargetStage {
                let pct = t.takeProfits.first { $0.stage == n }.map { Int($0.bookPercent) } ?? 0
                out.append(DashItem(id: "tp.\(t.id).\(n)", level: .action, title: "\(t.instrument.symbol): TP\(n) reached — book \(pct)%",
                                    detail: "If your Upstox target GTT hasn't sold yet, sell \(pct)% now and record it.",
                                    systemImage: "flag.checkered", link: .trade(t.id)))
            }
        }
        for t in real where t.status == .upcoming {
            guard let p = i.prices[t.instrument.id], p >= t.plannedEntryLow, p <= t.plannedEntryHigh else { continue }
            out.append(DashItem(id: "zone.\(t.id)", level: .action, title: "\(t.instrument.symbol): in the entry zone",
                                detail: "Price \(FeatureEngine.plain(p)) is inside \(FeatureEngine.plain(t.plannedEntryLow))–\(FeatureEngine.plain(t.plannedEntryHigh)). Buy if the plan still holds, then set the stop.",
                                systemImage: "cart.fill", link: .trade(t.id)))
        }
        if i.listDue {
            out.append(DashItem(id: "list.due", level: .action, title: "Build this month's investment list",
                                detail: "It then shows each SELL beside the BUY its money goes into. The rest is HOLD.", systemImage: "list.star", link: .investments))
        } else if !i.listBuys.isEmpty || !i.listSells.isEmpty {
            func names(_ word: String, _ list: [String]) -> String? {
                list.isEmpty ? nil : word + " " + list.prefix(5).joined(separator: ", ") + (list.count > 5 ? " …" : "")
            }
            out.append(DashItem(id: "list.buy", level: .action,
                                title: "Investment list: \(i.listSells.count) to sell, \(i.listBuys.count) to buy",
                                detail: [names("Sell", i.listSells), names("Buy", i.listBuys)].compactMap { $0 }.joined(separator: ". ") + ". The rest is HOLD.",
                                systemImage: "arrow.left.arrow.right.circle.fill", link: .investments))
        }
        if let cash = i.topUpCash, cash >= InvestmentTopUp.minimum, i.listSells.isEmpty, i.listBuys.isEmpty, !i.listDue {
            out.append(DashItem(id: "topup", level: .action, title: "Top up: \(GTTAdvisor.p(cash.rounded(.down))) cash at Upstox",
                                detail: "The investment list shows where it goes: the Steady mix up to your split, then your smallest HOLD stocks.",
                                systemImage: "plus.circle.fill", link: .investments))
        }
        if i.mixDue {
            out.append(DashItem(id: "mix", level: .action, title: "Steady mix: monthly check due",
                                detail: "Open it, read your Upstox holdings and record the check. Most months the answer is: do nothing.",
                                systemImage: "chart.pie.fill", link: .mix))
        }
        return out.sorted { $0.level < $1.level }
    }

    private static func fmt(_ q: Double) -> String { q.formatted(.number.precision(.fractionLength(0...2))) }
}

// MARK: - Market clock (NSE, IST)

nonisolated enum MarketClock {
    nonisolated enum Phase: Sendable, Equatable { case closedDay, beforeOpen, preOpen, open, closingAuction, closed }

    /// Weekday sessions only; exchange holidays are not known here.
    static func phase(_ now: Date = Date()) -> Phase {
        let c = ist.dateComponents([.weekday, .hour, .minute], from: now)
        if c.weekday == 1 || c.weekday == 7 { return .closedDay }
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        switch m {
        case ..<(9 * 60): return .beforeOpen
        case ..<(9 * 60 + 15): return .preOpen
        case ..<(15 * 60 + 15): return .open
        case ..<(15 * 60 + 30): return .closingAuction
        default: return .closed
        }
    }

    /// "Opens in 1h 05m" · "Closes in 2h 10m" · …
    static func line(_ now: Date = Date()) -> String {
        func at(_ h: Int, _ m: Int) -> Date { ist.date(bySettingHour: h, minute: m, second: 0, of: now) ?? now }
        func left(_ to: Date) -> String {
            let s = max(0, Int(to.timeIntervalSince(now)))
            return s >= 3600 ? "\(s / 3600)h \(String(format: "%02d", s % 3600 / 60))m" : "\(s / 60)m"
        }
        switch phase(now) {
        case .closedDay: return "Market closed today (weekend) · opens Monday 09:15"
        case .beforeOpen: return "Pre-open at 09:00 · trading starts in \(left(at(9, 15)))"
        case .preOpen: return "Pre-open auction · trading starts in \(left(at(9, 15)))"
        case .open: return "Market open · trading ends in \(left(at(15, 15))) (15:15), closing auction to 15:30"
        case .closingAuction: return "Closing auction until 15:30 — stop and target triggers are off"
        case .closed: return "Market closed · the daily checks run after 15:40"
        }
    }

    static var ist: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        return cal
    }
}

// MARK: - Monthly pace

nonisolated struct MonthPace: Equatable, Sendable {
    var today: Double
    var month: Double
    var daysElapsed: Int
    var daysInMonth: Int
    /// The month so far, carried to the end of the month at the same average per trading day.
    var pace: Double? { daysElapsed > 0 ? month / Double(daysElapsed) * Double(daysInMonth) : nil }
    var perDay: Double? { daysElapsed > 0 ? month / Double(daysElapsed) : nil }

    /// Real-money INR results; trading days = weekdays (exchange holidays are not known here).
    static func build(_ trades: [Trade], now: Date = Date(), currency: String = "INR") -> MonthPace {
        let cal = MarketClock.ist
        let monthStart = cal.dateInterval(of: .month, for: now)?.start ?? now
        let monthEnd = cal.dateInterval(of: .month, for: now)?.end ?? now
        let dayStart = cal.startOfDay(for: now)
        let events = trades.filter { $0.mode == .real && $0.instrument.currency == currency && $0.status != .cancelled }
            .flatMap(PortfolioMath.realizedEvents)
        func weekdays(_ from: Date, _ to: Date) -> Int {
            var n = 0, d = from
            while d < to {
                let w = cal.component(.weekday, from: d)
                if w != 1 && w != 7 { n += 1 }
                d = cal.date(byAdding: .day, value: 1, to: d) ?? to
            }
            return n
        }
        return MonthPace(today: events.filter { $0.date >= dayStart }.reduce(0) { $0 + $1.amount },
                         month: events.filter { $0.date >= monthStart }.reduce(0) { $0 + $1.amount },
                         daysElapsed: weekdays(monthStart, cal.date(byAdding: .day, value: 1, to: dayStart) ?? now),
                         daysInMonth: weekdays(monthStart, monthEnd))
    }
}

// MARK: - Achievements

nonisolated struct Achievements: Equatable, Sendable {
    var closed = 0
    var wins = 0
    var targetsHit = 0
    var streak = 0
    var best: (symbol: String, amount: Double)?
    var winRate: Double? { closed > 0 ? Double(wins) / Double(closed) * 100 : nil }
    var recentWins: [(symbol: String, amount: Double, date: Date)] = []

    static func == (a: Achievements, b: Achievements) -> Bool {
        a.closed == b.closed && a.wins == b.wins && a.targetsHit == b.targetsHit && a.streak == b.streak
    }

    static func build(_ trades: [Trade]) -> Achievements {
        var a = Achievements()
        let closed = trades.filter { $0.mode == .real && $0.status == .closed && !$0.isInvestment }
            .sorted { ($0.closedAt ?? $0.updatedAt) > ($1.closedAt ?? $1.updatedAt) }
        a.closed = closed.count
        var streakOpen = true
        for t in closed {
            let r = TradeMath.summary(t, lastPrice: nil).realized
            if r > 0 {
                a.wins += 1
                if streakOpen { a.streak += 1 }
                if a.recentWins.count < 5 { a.recentWins.append((t.instrument.symbol, r, t.closedAt ?? t.updatedAt)) }
                if r > (a.best?.amount ?? 0) { a.best = (t.instrument.symbol, r) }
            } else {
                streakOpen = false
            }
        }
        // Targets booked across all real trades, open ones included.
        a.targetsHit = trades.filter { $0.mode == .real }.reduce(0) { $0 + Set($1.fills.compactMap(\.takeProfitStage)).count }
        return a
    }
}
