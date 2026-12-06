import Foundation
import Observation
import UserNotifications

// MARK: - Daily investment check (0.20.1)
//
// The monthly list decides what to buy and, by rank, what to sell. Between two lists this daily check looks at the
// two things that can change fast: whether each investment you hold is still in its uptrend (the same test the list
// uses), and how NIFTY 50 itself is doing. It runs on completed daily bars only. The Windows PC monitor runs the same
// rules every trading day at 15:50 IST even when the app is closed; while it is online the app leaves the
// notifications to it and only shows the result.

nonisolated enum InvestmentWatch {
    /// The list's uptrend test on one stock's completed daily closes.
    nonisolated struct Trend: Codable, Hashable, Sendable {
        var close: Double
        var sma50: Double
        var sma200: Double
        /// Price above the 200-day average and the 50-day above the 200-day.
        var up: Bool { close > sma200 && sma50 > sma200 }
        var why: String {
            if close <= sma200 { return "closed at \(FeatureEngine.plain(close)), below its 200-day average \(FeatureEngine.plain(sma200))" }
            return "its 50-day average \(FeatureEngine.plain(sma50)) fell below the 200-day \(FeatureEngine.plain(sma200))"
        }
    }

    static func trend(_ closes: [Double]) -> Trend? {
        guard closes.count >= 200, let last = closes.last,
              let s50 = Indicators.sma(closes, 50).last ?? nil, let s200 = Indicators.sma(closes, 200).last ?? nil else { return nil }
        return Trend(close: last, sma50: s50, sma200: s200)
    }

    /// NIFTY 50 on completed daily closes.
    nonisolated struct Market: Codable, Hashable, Sendable {
        var close: Double
        var sma50: Double?
        var sma200: Double?
        /// Highest close of the last 252 sessions.
        var high: Double
        var below50: Bool { sma50.map { close < $0 } ?? false }
        var below200: Bool { sma200.map { close < $0 } ?? false }
        /// % below the 12-month high close.
        var drawdown: Double { high > 0 ? max(0, (1 - close / high) * 100) : 0 }
        /// 0 = less than 10 % off the high, 1 = a correction (10 %+), 2 = a bear market (20 %+).
        var depth: Int { drawdown >= 20 ? 2 : drawdown >= 10 ? 1 : 0 }

        var line: String {
            var parts = ["NIFTY \(FeatureEngine.plain(close))", String(format: "%.1f%% below its 12-month high", drawdown)]
            if let sma200 { parts.append(close < sma200 ? "below its 200-day average" : "above its 200-day average") }
            return parts.joined(separator: " · ")
        }
    }

    static func market(_ closes: [Double]) -> Market? {
        guard closes.count >= 50, let last = closes.last, let high = closes.suffix(252).max() else { return nil }
        return Market(close: last, sma50: Indicators.sma(closes, 50).last ?? nil, sma200: Indicators.sma(closes, 200).last ?? nil, high: high)
    }

    nonisolated struct Notice: Hashable, Sendable {
        var key: String
        var title: String
        var body: String
        var urgent: Bool
    }

    /// A stock you hold as an investment changed state. `old` nil = first check: only a lost uptrend is worth a word.
    static func stockNotice(symbol: String, key: String, old: Bool?, new: Trend) -> Notice? {
        switch (old, new.up) {
        case (true, false), (nil, false):
            return Notice(key: "invest.\(key)", title: "👀 \(symbol) · out of its uptrend — watch",
                          body: "\(symbol) \(new.why). Nothing to do today: keep it until the monthly review and sell it then if it is still out of its uptrend. In the 15-year test, selling at once cost about 4 points a year.",
                          urgent: false)
        case (false, true):
            return Notice(key: "invest.\(key)", title: "📈 \(symbol) · back in its uptrend",
                          body: "\(symbol) is back above its 200-day average with the 50-day above the 200-day. If you still hold it, it is a HOLD again; if you sold it, wait for the monthly list.",
                          urgent: false)
        default:
            return nil
        }
    }

    /// NIFTY changed state. Only worsening steps and the recovery above the 200-day average are announced.
    static func marketNotices(old: Market?, new: Market) -> [Notice] {
        var out: [Notice] = []
        let wasBelow50 = old?.below50 ?? false, wasBelow200 = old?.below200 ?? false, oldDepth = old?.depth ?? 0
        if new.depth > oldDepth {
            out.append(new.depth == 2
                ? Notice(key: "market.depth", title: "🔻 NIFTY is 20% below its high",
                         body: "\(new.line). This is bear-market territory. Do not sell in a panic: investments are decided at the monthly review, and swing trades keep their stops where they are.",
                         urgent: true)
                : Notice(key: "market.depth", title: "⚠️ NIFTY is 10% below its high",
                         body: "\(new.line). A correction. No action needed: the monthly review and the swing-trade stops do the work. (Pausing BUYs on this signal did worse in the 15-year test.)",
                         urgent: false))
        }
        if new.below200 && !wasBelow200 {
            out.append(Notice(key: "market.200", title: "⚠️ NIFTY closed below its 200-day average",
                              body: "\(new.line). The long-term trend of the market has turned; new swing trades get half size in Pro mode. The tested rule keeps buying the list every month. Pausing new BUYs while NIFTY is below this average is the cautious choice: in the 15-year test it cost about 3 points a year and made the worst fall smaller (about 25% against 31%).",
                              urgent: false))
        } else if !new.below200 && wasBelow200 {
            out.append(Notice(key: "market.200", title: "✅ NIFTY is back above its 200-day average",
                              body: "\(new.line). The market's long-term trend is up again.", urgent: false))
        } else if new.below50 && !wasBelow50 && !new.below200 {
            out.append(Notice(key: "market.50", title: "NIFTY closed below its 50-day average",
                              body: "\(new.line). A weaker market: Pro mode now halves the size of new trades. No action needed on investments.",
                              urgent: false))
        }
        return out
    }

    /// The last daily close that is complete at `now`: 15:40 IST today once it has passed, otherwise yesterday's.
    static func lastCut(now: Date = Date()) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        let today = cal.date(bySettingHour: 15, minute: 40, second: 0, of: now) ?? now
        return now >= today ? today : (cal.date(byAdding: .day, value: -1, to: today) ?? today)
    }

    static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return lastCheck < lastCut(now: now)
    }

    /// Completed daily closes (drops today's bar while it is still forming).
    static func completedCloses(_ candles: [Candle], instrument: Instrument, now: Date = Date()) -> [Double] {
        let bars = FeatureEngine.lastBarInProgress(candles.last, timeframe: .d1, instrument: instrument, now: now) ? Array(candles.dropLast()) : candles
        return bars.map(\.close)
    }
}

/// One holding's result at the last daily check, for the Investment list.
nonisolated struct InvestmentCheckRow: Codable, Hashable, Sendable, Identifiable {
    var id: String { key }
    var key: String
    var symbol: String
    var trend: InvestmentWatch.Trend?
    var error: String?
}

nonisolated struct InvestmentWatchState: Codable, Sendable {
    var lastCheck: Date?
    var rows: [InvestmentCheckRow] = []
    var market: InvestmentWatch.Market?
    /// Product key → in uptrend at the last check.
    var up: [String: Bool] = [:]
    /// Product key → when it lost its uptrend (kept until it is back up or no longer held).
    var lostAt: [String: Date] = [:]
}

/// Runs the daily check while the app is open and the monthly reminder.
@Observable
final class InvestmentWatchStore {
    private(set) var state: InvestmentWatchState
    private(set) var running = false

    private static let key = "pro.investWatch"
    static let monthlyID = "invest.monthly"

    init() {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        state = UserDefaults.standard.data(forKey: Self.key).flatMap { try? d.decode(InvestmentWatchState.self, from: $0) } ?? InvestmentWatchState()
    }

    /// Product keys of held investments that lost their uptrend at the daily check: their label shows WATCH.
    var lostUptrend: Set<String> { Set(state.lostAt.keys) }

    /// What to check: investments you track in Third Eye, plus list stocks you hold at Upstox (not swing trades).
    static func holdings(trades: [Trade], list: InvestmentList?, held: [String: String]?) -> [(key: String, instrument: Instrument)] {
        var out: [String: Instrument] = [:]
        for t in trades where t.isInvestment && t.status == .open && t.mode == .real {
            out[UpstoxReconciler.productKey(t.instrument.id)] = t.instrument
        }
        if let list, let held {
            let swing = Set(trades.filter { ($0.status == .open || $0.status == .upcoming) && !$0.isInvestment && !$0.takeProfits.isEmpty }
                .map { UpstoxReconciler.productKey($0.instrument.id) })
            for e in list.entries {
                let k = UpstoxReconciler.productKey(e.instrument.id)
                if held[k] != nil, !swing.contains(k), out[k] == nil { out[k] = e.instrument }
            }
        }
        return out.map { (key: $0.key, instrument: $0.value) }.sorted { $0.instrument.symbol < $1.instrument.symbol }
    }

    /// Once per completed trading day. `notify` false while the PC monitor sends the same alerts.
    func checkDue(trades: [Trade], list: InvestmentList?, held: [String: String]?, market: MarketStore, notify: Bool,
                  force: Bool = false) async {
        guard !running, force || InvestmentWatch.isDue(lastCheck: state.lastCheck), market.upstoxLoggedIn else { return }
        running = true
        defer { running = false }
        let now = Date()
        var next = state
        var notices: [InvestmentWatch.Notice] = []
        var rows: [InvestmentCheckRow] = []
        var failed = 0
        let holdings = Self.holdings(trades: trades, list: list, held: held)
        for (key, instrument) in holdings {
            do {
                let candles = try await market.candles(for: instrument, timeframe: .d1)
                guard let t = InvestmentWatch.trend(InvestmentWatch.completedCloses(candles, instrument: instrument, now: now)) else {
                    rows.append(.init(key: key, symbol: instrument.symbol, trend: nil, error: "Less than 200 days of prices"))
                    continue
                }
                rows.append(.init(key: key, symbol: instrument.symbol, trend: t))
                if let n = InvestmentWatch.stockNotice(symbol: instrument.symbol, key: key, old: state.up[key], new: t) { notices.append(n) }
                next.up[key] = t.up
                if t.up { next.lostAt[key] = nil } else if next.lostAt[key] == nil { next.lostAt[key] = now }
            } catch {
                failed += 1
                rows.append(.init(key: key, symbol: instrument.symbol, trend: nil, error: error.localizedDescription))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        // Holdings you no longer have are forgotten, so a later buy starts fresh.
        let keys = Set(holdings.map(\.key))
        next.up = next.up.filter { keys.contains($0.key) }
        next.lostAt = next.lostAt.filter { keys.contains($0.key) }
        if let c = try? await market.candles(for: ProMarketState.nifty, timeframe: .d1),
           let m = InvestmentWatch.market(InvestmentWatch.completedCloses(c, instrument: ProMarketState.nifty, now: now)) {
            notices += InvestmentWatch.marketNotices(old: state.market, new: m)
            next.market = m
        } else {
            failed += 1
        }
        next.rows = rows
        // A check where nothing could be read is tried again on the next pass rather than counted as done.
        if failed < holdings.count + 1 { next.lastCheck = now }
        state = next
        save()
        guard notify else { return }
        let day = Self.dayString(now)
        for n in notices {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            if n.urgent { content.interruptionLevel = .timeSensitive }
            await NotificationLog.post(content, id: "\(n.key).\(day)", kind: "investment", tradeID: nil)
        }
    }

    /// A reminder at 09:20 on the 1st of every month (while the investment list is on).
    static func scheduleMonthly(_ on: Bool) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [monthlyID])
        guard on else { return }
        let content = UNMutableNotificationContent()
        content.title = "🗓 New investment list due"
        content.body = "Open Third Eye → Portfolio → Investment list and build this month's list. The top of the list then shows each SELL beside the BUY its money goes into. Everything else is HOLD: do nothing."
        content.sound = .default
        var when = DateComponents()
        when.day = 1
        when.hour = 9
        when.minute = 20
        try? await center.add(UNNotificationRequest(identifier: monthlyID, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)))
    }

    private static func dayString(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(state) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
