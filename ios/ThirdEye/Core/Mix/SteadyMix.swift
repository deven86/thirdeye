import Foundation
import Observation
import UserNotifications

// MARK: - Steady mix (0.22.0)
//
// A second strategy beside the monthly stock list, chosen because it makes and loses money at different times:
// half in a gold ETF, half in a liquid ETF, checked once a month and put back to half-and-half only when one side
// is more than five points away. Tested on NSE prices from 2012 to Nov 2026 (research branch `research/allweather`).
//
// Everything here is OFF unless Settings → Steady mix is switched on. It is code only (no AI, no cost), it never
// creates trades, and it does not touch the investment list, the swing-trade plans, the scores or the alerts: the
// two ETFs are read straight from the Upstox holdings.

/// One part of the mix.
nonisolated struct MixPart: Hashable, Sendable, Identifiable {
    nonisolated enum Role: String, Sendable { case gold, liquid, us }
    var id: String { symbol }
    /// NSE symbol.
    var symbol: String
    var name: String
    var role: Role
    /// Share of the mix, 0…1.
    var target: Double

    var title: String {
        switch role {
        case .gold: "Gold"
        case .liquid: "Liquid"
        case .us: "US shares"
        }
    }
}

/// What you hold of one part at Upstox (holdings and today's buys added up).
nonisolated struct MixHolding: Hashable, Sendable {
    var symbol: String
    var instrumentKey: String
    var quantity: Double
    var averagePrice: Double
    var lastPrice: Double?
}

/// What the rule says about one part today.
nonisolated struct MixLine: Hashable, Sendable, Identifiable {
    nonisolated enum Action: String, Sendable { case buy, sell, hold }
    var id: String { part.symbol }
    var part: MixPart
    var quantity: Double
    var price: Double?
    var value: Double
    /// Share of the mix now, 0…1 (0 while you hold nothing).
    var share: Double
    var action: Action
    /// Whole units to buy or sell.
    var units: Int
    /// `units` × price.
    var amount: Double
    var reason: String
}

nonisolated struct MixPlan: Hashable, Sendable {
    nonisolated enum State: String, Sendable {
        /// A price is missing.
        case noPrices
        /// You hold neither ETF and typed no amount.
        case empty
        /// First purchase.
        case start
        /// You hold only one of the two: buy the other side.
        case half
        /// New money, inside the band: it goes to the smaller side.
        case add
        /// One side is more than `SteadyMix.band` away from its target.
        case rebalance
        /// Inside the band: do nothing.
        case steady
    }
    var state: State
    var lines: [MixLine]
    /// Value of both ETFs now.
    var value: Double
    /// What you paid for them.
    var cost: Double
    var newMoney: Double
    /// Largest distance of a part from its target, 0…1.
    var drift: Double
    /// New money left over because only whole units can be bought.
    var leftover: Double
    var headline: String

    var gain: Double { value - cost }
    var needsOrders: Bool { lines.contains { $0.action != .hold && $0.units > 0 } }
}

/// The mix next to everything else you hold at Upstox.
nonisolated struct MixSplit: Hashable, Sendable {
    var mixValue: Double
    var otherValue: Double
    /// Share of the mix in the whole, 0…1.
    var mixShare: Double
    /// Your chosen share for the mix, 0…1 (nil = not chosen).
    var target: Double?
    /// New money that would bring the mix to the target without selling anything (nil when at or above it).
    var fresh: Double?
    /// Amount the mix is above (+) or below (−) the target today.
    var over: Double?
}

/// One monthly check you marked as done.
nonisolated struct MixReview: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var at: Date
    var value: Double
    var goldShare: Double
    var state: String
    var note: String
}

nonisolated enum SteadyMix {
    /// Rule version: a change to the parts, targets or band gets a new one.
    static var version: String { includeUS ? "m2-2026-11-14" : "m1-2026-11-13" }

    /// Both trade on NSE and are plain exchange-traded funds: about ₹290 crore and ₹260 crore a day in the
    /// 60 sessions to 13 Nov 2026. The liquid one has a growth NAV (no daily dividend units).
    static let baseParts: [MixPart] = [
        MixPart(symbol: "GOLDBEES", name: "Nippon India ETF Gold BeES", role: .gold, target: 0.5),
        MixPart(symbol: "LIQUIDCASE", name: "Zerodha Nifty 1D Rate Liquid ETF", role: .liquid, target: 0.5),
    ]

    /// With US shares (Settings → Steady mix → "Add US shares"): 40 / 40 / 20. Nasdaq 100 through an NSE ETF.
    /// It barely moves with the stock list (monthly correlation 0.23) or with gold (0.02). Tested 2012–Nov 2026.
    static let usParts: [MixPart] = [
        MixPart(symbol: "GOLDBEES", name: "Nippon India ETF Gold BeES", role: .gold, target: 0.4),
        MixPart(symbol: "LIQUIDCASE", name: "Zerodha Nifty 1D Rate Liquid ETF", role: .liquid, target: 0.4),
        MixPart(symbol: "MON100", name: "Motilal Oswal Nasdaq 100 ETF", role: .us, target: 0.2),
    ]

    static let usKey = "mix.us"
    /// Read here (not only in `MixStore`) so the rule, the holdings and the Upstox check agree everywhere.
    static var includeUS: Bool { UserDefaults.standard.bool(forKey: usKey) }

    static var parts: [MixPart] { includeUS ? usParts : baseParts }

    /// Put the mix back to its targets only when a part is further than this from its target. Tested with 0, 3, 5,
    /// 10 and 15 points: 8.3–8.6 % a year in every case; five points meant 0.6 rebalances a year.
    static let band = 0.05

    static var symbols: Set<String> { Set(parts.map(\.symbol)) }

    static func isPart(_ symbol: String) -> Bool { symbols.contains(symbol.uppercased()) }

    /// The two ETFs among your Upstox cash positions, by symbol. Holdings and the day's trades are added up the
    /// way the Upstox check does it (a sale today is a negative line until it settles).
    static func holdings(_ positions: [BrokerPosition]) -> [String: MixHolding] {
        var out: [String: MixHolding] = [:]
        var paid: [String: (cost: Double, quantity: Double)] = [:]
        for p in positions where p.instrumentKey.contains("_EQ|") && isPart(p.symbol) {
            let symbol = p.symbol.uppercased()
            var h = out[symbol] ?? MixHolding(symbol: symbol, instrumentKey: p.instrumentKey, quantity: 0, averagePrice: 0, lastPrice: nil)
            h.quantity += p.quantity
            if h.lastPrice == nil, let last = p.lastPrice, last > 0 { h.lastPrice = last }
            // The NSE line is kept as the one to name.
            if p.instrumentKey.hasPrefix("NSE_") { h.instrumentKey = p.instrumentKey }
            if p.quantity > 0, p.averagePrice > 0 {
                let before = paid[symbol] ?? (0, 0)
                paid[symbol] = (before.cost + p.averagePrice * p.quantity, before.quantity + p.quantity)
            }
            out[symbol] = h
        }
        for (symbol, var h) in out {
            if h.quantity <= 0 { out[symbol] = nil; continue }
            if let b = paid[symbol], b.quantity > 0 { h.averagePrice = b.cost / b.quantity }
            out[symbol] = h
        }
        return out
    }

    /// Value of every other cash holding at Upstox (the stock list, swing trades, anything else); a sale today
    /// counts as a negative line until it settles.
    static func otherValue(_ positions: [BrokerPosition]) -> Double {
        max(0, positions.filter { $0.instrumentKey.contains("_EQ|") && !isPart($0.symbol) }
            .reduce(0.0) { $0 + $1.quantity * ($1.lastPrice ?? $1.averagePrice) })
    }

    /// The rule. `prices`: symbol → price now. `newMoney`: rupees you want to add today (0 = none).
    static func plan(holdings: [String: MixHolding], prices: [String: Double], newMoney: Double = 0,
                     parts: [MixPart] = SteadyMix.parts) -> MixPlan {
        let money = max(0, newMoney)
        var cost = 0.0
        for p in parts { if let h = holdings[p.symbol] { cost += h.quantity * h.averagePrice } }
        func qty(_ p: MixPart) -> Double { holdings[p.symbol]?.quantity ?? 0 }
        func holdLine(_ p: MixPart, value: Double, share: Double, _ reason: String) -> MixLine {
            MixLine(part: p, quantity: qty(p), price: prices[p.symbol], value: value, share: share, action: .hold,
                    units: 0, amount: 0, reason: reason)
        }

        let missing = parts.filter { (prices[$0.symbol] ?? 0) <= 0 }
        if !missing.isEmpty {
            let known = parts.reduce(0.0) { $0 + qty($1) * (prices[$1.symbol] ?? 0) }
            return MixPlan(state: .noPrices, lines: parts.map { holdLine($0, value: qty($0) * (prices[$0.symbol] ?? 0), share: 0, "No price yet.") },
                           value: known, cost: cost, newMoney: money, drift: 0, leftover: 0,
                           headline: "No price for \(missing.map(\.symbol).joined(separator: " and ")) yet. Log in to Upstox today, then update the prices.")
        }

        var value: [String: Double] = [:]
        for p in parts { value[p.symbol] = qty(p) * (prices[p.symbol] ?? 0) }
        let total = value.values.reduce(0, +)
        func share(_ p: MixPart) -> Double { total > 0 ? (value[p.symbol] ?? 0) / total : 0 }
        let drift = total > 0 ? (parts.map { abs(share($0) - $0.target) }.max() ?? 0) : 0
        let heldParts = parts.filter { qty($0) > 0 }
        func pct(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
        let gold = parts.first { $0.role == .gold } ?? parts[0]
        let goldLine = "Gold is \(pct(share(gold))) of the mix"
        let low = pct(gold.target - band)
        let high = pct(gold.target + band)

        if total <= 0 && money <= 0 {
            return MixPlan(state: .empty, lines: parts.map { holdLine($0, value: 0, share: 0, "Not bought yet.") }, value: 0, cost: cost,
                           newMoney: 0, drift: 0, leftover: 0,
                           headline: "You hold neither ETF yet. Type the amount you want to start with to see what to buy.")
        }

        // Rupees to move per part: + buy, − sell.
        var move: [String: Double] = [:]
        let state: MixPlan.State
        let headline: String
        if total > 0, heldParts.count < parts.count, money <= 0 {
            // Only one side bought so far: buy the other side up to the targets, sell nothing.
            state = .half
            let base = heldParts.map { (value[$0.symbol] ?? 0) / $0.target }.max() ?? 0
            for p in parts where qty(p) <= 0 { move[p.symbol] = base * p.target }
            headline = "You hold only \(heldParts.map { $0.title.lowercased() }.joined(separator: " and ")) so far. Buy \(parts.filter { qty($0) <= 0 }.map(\.symbol).joined(separator: " and ")) to finish the mix."
        } else if total > 0, heldParts.count == parts.count, drift > band + 1e-9 {
            // Outside the band: all the way back to the targets (new money included).
            state = .rebalance
            for p in parts { move[p.symbol] = p.target * (total + money) - (value[p.symbol] ?? 0) }
            headline = parts.count == 2
                ? "\(goldLine) — outside \(low)–\(high). Put it back to half and half: sell the bigger side and buy the smaller side on the same day."
                : "A part is more than \(pct(band)) away from its target. Put all three back to their targets on the same day: sell what is above, buy what is below."
        } else if money > 0 {
            // New money (or the first purchase): it goes where the mix is short. Nothing is sold.
            state = total > 0 ? .add : .start
            var need: [String: Double] = [:]
            for p in parts { need[p.symbol] = max(0, p.target * (total + money) - (value[p.symbol] ?? 0)) }
            let sum = need.values.reduce(0, +)
            for p in parts { move[p.symbol] = sum > 0 ? money * (need[p.symbol] ?? 0) / sum : money * p.target }
            headline = total > 0
                ? "New money goes to the smaller side first, so nothing has to be sold."
                : parts.count == 2 ? "First purchase: half in gold, half in the liquid ETF."
                : "First purchase: " + parts.map { "\(pct($0.target)) \($0.title.lowercased())" }.joined(separator: ", ") + "."
        } else {
            state = .steady
            headline = parts.count == 2 ? "\(goldLine) — inside \(low)–\(high). Do nothing this month."
                : "Every part is within \(pct(band)) of its target. Do nothing this month."
        }

        var lines: [MixLine] = []
        var spent = 0.0
        for p in parts {
            let price = prices[p.symbol] ?? 0
            let m = move[p.symbol] ?? 0
            let units = Int((abs(m) / price).rounded(.down))
            let amount = Double(units) * price
            var action: MixLine.Action = .hold
            var reason = state == .steady ? "Inside the band." : "Nothing to do on this side."
            if m > 0, units > 0 {
                action = .buy
                spent += amount
                reason = state == .rebalance ? "The smaller side: \(pct(share(p))) of the mix against a target of \(pct(p.target))."
                    : state == .half ? "Not bought yet."
                    : state == .start ? "\(pct(p.target)) of the starting amount." : "Brings it nearer its \(pct(p.target))."
            } else if m < 0, units > 0 {
                action = .sell
                reason = "The bigger side: \(pct(share(p))) of the mix against a target of \(pct(p.target))."
            } else if m != 0 {
                reason = "Less than one unit — nothing to do."
            } else if state == .add || state == .start {
                reason = "Already at or above its share."
            } else if state == .half {
                reason = "Bought. Keep it."
            }
            lines.append(MixLine(part: p, quantity: qty(p), price: price, value: value[p.symbol] ?? 0, share: share(p), action: action,
                                 units: units, amount: amount, reason: reason))
        }
        let leftover = (state == .add || state == .start) ? max(0, money - spent) : 0
        return MixPlan(state: state, lines: lines, value: total, cost: cost, newMoney: money, drift: drift, leftover: leftover,
                       headline: headline)
    }

    /// The mix against everything else. `targetPercent`: your chosen share for the mix (0 = not chosen).
    static func split(mixValue: Double, otherValue: Double, targetPercent: Int) -> MixSplit? {
        let total = mixValue + otherValue
        guard total > 0 else { return nil }
        let share = mixValue / total
        guard targetPercent > 0, targetPercent < 100 else {
            return MixSplit(mixValue: mixValue, otherValue: otherValue, mixShare: share, target: nil, fresh: nil, over: nil)
        }
        let t = Double(targetPercent) / 100
        let over = mixValue - t * total
        // (mix + m) ÷ (total + m) = t  →  m = (t × total − mix) ÷ (1 − t)
        let fresh = over < 0 ? -over / (1 - t) : nil
        return MixSplit(mixValue: mixValue, otherValue: otherValue, mixShare: share, target: t, fresh: fresh, over: over)
    }

    /// A check is due when there is none yet or the last one is from an earlier month (same day as the stock list).
    static func isDue(_ last: Date?, now: Date = Date()) -> Bool {
        guard let last else { return true }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        return !cal.isDate(last, equalTo: now, toGranularity: .month)
    }

    /// What the test found, shown with the rule so the numbers are never quoted without their limits.
    static var tested: [(String, String)] { includeUS ? testedUS : testedBase }

    /// Gold 40 · liquid 40 · US 20 against gold 50 · liquid 50 in the same test (monthly check, 5-point band, charges;
    /// the liquid side from LIQUIDBEES, so both are lower than the 8.5 % above, which assumed an overnight rate).
    static let testedUS: [(String, String)] = [
        ("Return a year, 2012–Nov 2026", "11.0% against 7.2% for gold and liquid alone in the same test, before tax"),
        ("Worst fall", "−8.2% (gold and liquid alone: −9.3%)"),
        ("Worst 12 months", "−2.3% (gold and liquid alone: −6.0%)"),
        ("Each five years", "6.6% · 11.3% · 15.1% a year (alone: 1.8% · 6.7% · 13.4%)"),
        ("Rebalances", "about one a year"),
        ("US part on its own", "fell 26% in 2022; moves with the stock list 0.23, with gold 0.02"),
    ]

    static let testedBase: [(String, String)] = [
        ("Return a year, 2012–Nov 2026", "8.5% (7.4% after tax at the 30% slab)"),
        ("Worst fall", "−7.3%"),
        ("Worst 12 months", "−4.3%"),
        ("Rebalances", "about one every two years"),
        ("2013–2016", "2.4% a year — gold fell three years running"),
        ("Moves with the stock list", "no (monthly correlation −0.14)"),
        ("In the stock list's worst months", "gold +1.7% on average, the list −5.4%"),
    ]

    /// The mix beside the stock list, put back to the split every January (2012–Nov 2026, before tax).
    /// `share`: percent of the whole kept in the mix; 0 is the stock list alone.
    static let testedSplit: [(share: Int, worstFall: String, worstYear: String)] = [
        (0, "−30%", "−24%"), (30, "−20%", "−11%"), (50, "−13%", "−2%"), (70, "−6%", "+1%"),
    ]
}

/// Settings, prices and the monthly checks of the steady mix.
@Observable
final class MixStore {
    private enum Key {
        static let enabled = "mix.enabled"
        static let shareTarget = "mix.shareTarget"
    }

    /// Third part: US shares (MON100). Changes the targets to 40 / 40 / 20.
    var includeUS: Bool {
        didSet { UserDefaults.standard.set(includeUS, forKey: SteadyMix.usKey) }
    }

    /// Settings → Steady mix. Off: no screen, no Portfolio card, nothing read.
    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Key.enabled) }
    }

    /// Your chosen share of the mix in everything you hold at Upstox, in percent (0 = not chosen).
    var shareTarget: Int {
        didSet { UserDefaults.standard.set(shareTarget, forKey: Key.shareTarget) }
    }

    private(set) var prices: [String: Double] = [:]
    private(set) var pricesAt: Date?
    private(set) var loading = false
    private(set) var error: String?
    private(set) var reviews: [MixReview] = []

    static let keepReviews = 60

    private static var fileURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "mix", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "reviews.json")
    }

    init() {
        enabled = UserDefaults.standard.bool(forKey: Key.enabled)
        includeUS = UserDefaults.standard.bool(forKey: SteadyMix.usKey)
        shareTarget = UserDefaults.standard.integer(forKey: Key.shareTarget)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? decoder.decode([MixReview].self, from: data) {
            reviews = saved.sorted { $0.at > $1.at }
        }
    }

    static let monthlyID = "mix.monthly"

    /// A reminder at 09:25 on the 1st of every month while the Steady mix is on (0.29.0).
    static func scheduleMonthly(_ on: Bool) async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [monthlyID])
        guard on else { return }
        let content = UNMutableNotificationContent()
        content.title = "⚖️ Steady mix: monthly check"
        content.body = "Open Third Eye → Portfolio → Steady mix and read your Upstox holdings. If every part is within 5 points of its target, do nothing; otherwise the screen shows what to sell and buy."
        content.sound = .default
        var when = DateComponents()
        when.day = 1
        when.hour = 9
        when.minute = 25
        try? await center.add(UNNotificationRequest(identifier: monthlyID, content: content,
                                                    trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: true)))
    }

    var lastReview: MixReview? { reviews.first }
    var isDue: Bool { SteadyMix.isDue(lastReview?.at) }

    /// Prices to plan with: a fresh quote first, otherwise the price Upstox sent with the holding.
    func planPrices(_ holdings: [String: MixHolding]) -> [String: Double] {
        var out = prices
        for (symbol, h) in holdings where out[symbol] == nil {
            if let p = h.lastPrice, p > 0 { out[symbol] = p }
        }
        return out
    }

    /// The NSE line of one part in the instrument list.
    func instrument(_ part: MixPart, market: MarketStore) -> Instrument? {
        market.index.search(part.symbol, filter: .indiaStocks, limit: 8)
            .first { $0.symbol.caseInsensitiveCompare(part.symbol) == .orderedSame && $0.exchange == "NSE" }
    }

    /// One quote per part.
    func refresh(market: MarketStore) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        error = nil
        await market.loadUniverse()
        var failed: [String] = []
        for part in SteadyMix.parts {
            guard let i = instrument(part, market: market) else { failed.append(part.symbol); continue }
            do {
                let p = try await market.lastPrice(i)
                if p > 0 { prices[part.symbol] = p }
            } catch {
                failed.append(part.symbol)
                self.error = error.localizedDescription
            }
        }
        if failed.count < SteadyMix.parts.count { pricesAt = Date() }
        if !failed.isEmpty, error == nil {
            error = "\(failed.joined(separator: ", ")) not found in the instrument list yet. Open Markets once, then try again."
        }
    }

    /// The two ETFs belong to this screen, so they are taken off the "not tracked" list of the Upstox check
    /// (and put back when the mix is switched off). Uses the same Ignore the Upstox screen offers.
    func claim(sync: UpstoxSync, trades: TradeStore) {
        let keys = sync.positions.filter { $0.instrumentKey.contains("_EQ|") && SteadyMix.isPart($0.symbol) }.map { "pos:\($0.instrumentKey)" }
        for key in Set(keys) {
            if enabled {
                if !sync.ignored.contains(key) { sync.ignore(key, trades: trades) }
            } else if sync.ignored.contains(key) {
                sync.unignore(key, trades: trades)
            }
        }
    }

    func markReviewed(_ plan: MixPlan, note: String = "") {
        let gold = plan.lines.first { $0.part.role == .gold }?.share ?? 0
        reviews.insert(MixReview(at: Date(), value: plan.value, goldShare: gold, state: plan.state.rawValue, note: note), at: 0)
        reviews = Array(reviews.prefix(Self.keepReviews))
        save()
    }

    func removeReview(_ id: UUID) {
        reviews.removeAll { $0.id == id }
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(reviews) {
            try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        }
    }
}
