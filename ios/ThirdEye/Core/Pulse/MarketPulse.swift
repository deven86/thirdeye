import Foundation
import Observation

// MARK: - Market Pulse (0.26.0)
//
// A Pro screen that shows what the whole NIFTY 200 is doing right now: how many shares rise and fall, which
// sectors the money moves through, and one 0–100 mood number. OFF unless Settings → Market Pulse is switched on;
// with it off nothing here runs and the app behaves exactly as 0.25.0.
//
// It is context, not a signal. Tested before coding on daily prices 2012–Nov 2026 (branch `research/market-pulse`):
// the mood number did not predict the next 5, 10 or 20 days. So it never changes a score, a verdict, a plan, a
// size or an alert — it is only shown.

/// One share's quote for the pulse.
nonisolated struct PulseQuote: Codable, Hashable, Sendable, Identifiable {
    var id: String { symbol }
    var symbol: String
    var sector: String
    var price: Double
    var previousClose: Double
    var high: Double?
    var low: Double?
    var volume: Double?
    /// The day's volume-weighted average price, as Upstox reports it.
    var average: Double?

    var percent: Double { previousClose > 0 ? (price / previousClose - 1) * 100 : 0 }

    /// Rupees traded today in crore: volume × the day's average price (the last price when Upstox sends no average).
    var turnoverCr: Double { (volume ?? 0) * (average ?? price) / 1e7 }

    /// Where the price sits in today's range: 0 = the day's low, 1 = the day's high.
    var rangePosition: Double? {
        guard let high, let low, high > low else { return nil }
        return min(1, max(0, (price - low) / (high - low)))
    }
}

/// One sector's day.
nonisolated struct PulseSector: Codable, Hashable, Sendable, Identifiable {
    var id: String { name }
    var name: String
    var stocks: Int
    var rising: Int
    /// Average change of its shares, each weighted by the rupees traded in it.
    var percent: Double
    var turnoverCr: Double
}

/// Everything the screen shows, worked out in code from one set of quotes.
nonisolated struct PulseSnapshot: Codable, Hashable, Sendable {
    var at: Date
    var version: String
    var scanned: Int
    var rising: Int
    var falling: Int
    var unchanged: Int
    /// Shares trading above their own day's average price (nil when Upstox sent no averages).
    var aboveAverage: Int?
    var withAverage: Int
    var turnoverCr: Double
    var risingTurnoverCr: Double
    var fallingTurnoverCr: Double
    var niftyPercent: Double?
    var vix: Double?
    /// 0–100 parts and the total.
    var breadthScore: Double
    var moneyScore: Double
    var niftyScore: Double?
    var calmScore: Double?
    var score: Int
    var sectors: [PulseSector]
    var atHigh: [PulseQuote]
    var atLow: [PulseQuote]

    var mood: MarketPulse.Mood { MarketPulse.Mood.of(score) }
}

/// One line of history: the last reading of a trading day.
nonisolated struct PulseDay: Codable, Hashable, Sendable, Identifiable {
    var id: String { day }
    var day: String            // IST yyyy-MM-dd
    var at: Date
    var score: Int
    var rising: Int
    var falling: Int
    var niftyPercent: Double?
}

nonisolated enum MarketPulse {
    static let version = "mp1-2026-11-14"

    /// Weights of the four parts. When NIFTY or VIX is missing its weight is shared among the others.
    static let breadthWeight = 0.40
    static let moneyWeight = 0.25
    static let niftyWeight = 0.20
    static let calmWeight = 0.15

    nonisolated enum Mood: String, Codable, Sendable {
        case weak, cautious, fair, strong

        static func of(_ score: Int) -> Mood {
            switch score {
            case ..<35: .weak
            case ..<50: .cautious
            case ..<65: .fair
            default: .strong
            }
        }

        var title: String {
            switch self {
            case .weak: "Weak"
            case .cautious: "Cautious"
            case .fair: "Fair"
            case .strong: "Strong"
            }
        }

        /// What the reading means for trades — written from the test, not from hope.
        var meaning: [String] {
            switch self {
            case .weak:
                ["Broad selling: most shares are falling.",
                 "In the test, the five days after a day like this moved about 30% more than usual (1.02% a day against 0.79%). A stop is hit more easily — a smaller position or waiting a day is the cautious choice.",
                 "It did not predict more falls: the ten days after weak days made +1.17% on average, all days +0.93%. Do not sell an investment because of this number; the monthly list decides."]
            case .cautious:
                ["More shares are falling than rising, or the money is going through falling shares.",
                 "In the test this reading said nothing about the next one to four weeks. Check that your own stock is not being pulled down with its sector (below) before buying today."]
            case .fair:
                ["An ordinary day: no broad push either way.",
                 "Nothing to act on here. Your stock's own analysis and plan matter more than the market today."]
            case .strong:
                ["Broad buying: most shares are rising and the money is going through them.",
                 "In the test, the day after a strong day was a little better than usual (+0.25% against +0.09%), and after that there was no difference. A strong reading is not a reason to buy more or to chase a stock that has already run."]
            }
        }
    }

    // MARK: Parts of the score

    /// Share of moving stocks that rise, 0–100 (50 when nothing moved).
    static func breadthScore(rising: Int, falling: Int) -> Double {
        let n = rising + falling
        return n > 0 ? Double(rising) / Double(n) * 100 : 50
    }

    /// Share of the day's traded rupees that went through rising shares, 0–100. This is volume × price —
    /// an estimate of where trading happened, not a count of who bought.
    static func moneyScore(rising: Double, falling: Double) -> Double {
        let t = rising + falling
        return t > 0 ? rising / t * 100 : 50
    }

    /// NIFTY's change today: −2% → 0, flat → 50, +2% → 100.
    static func niftyScore(_ percent: Double) -> Double { min(100, max(0, 50 + 25 * percent)) }

    /// India VIX: 13 or lower → 100 (calm), 25 or higher → 0.
    static func calmScore(_ vix: Double) -> Double { min(100, max(0, (25 - vix) / 12 * 100)) }

    static func total(breadth: Double, money: Double, nifty: Double?, calm: Double?) -> Int {
        var sum = breadth * breadthWeight + money * moneyWeight
        var weight = breadthWeight + moneyWeight
        if let nifty { sum += nifty * niftyWeight; weight += niftyWeight }
        if let calm { sum += calm * calmWeight; weight += calmWeight }
        return Int((sum / weight).rounded())
    }

    // MARK: Snapshot

    /// How many shares the two lists show.
    static let listLength = 8
    /// "At the day's high": in the top tenth of today's range and up on the day (the low list mirrors it).
    static let edge = 0.10

    static func snapshot(_ quotes: [PulseQuote], niftyPercent: Double?, vix: Double?, at: Date = Date()) -> PulseSnapshot? {
        let q = quotes.filter { $0.price > 0 && $0.previousClose > 0 }
        guard !q.isEmpty else { return nil }
        let up = q.filter { $0.percent > 0 }, down = q.filter { $0.percent < 0 }
        let upMoney = up.reduce(0) { $0 + $1.turnoverCr }, downMoney = down.reduce(0) { $0 + $1.turnoverCr }
        let averaged = q.filter { ($0.average ?? 0) > 0 }
        let breadth = breadthScore(rising: up.count, falling: down.count)
        let money = moneyScore(rising: upMoney, falling: downMoney)
        let nifty = niftyPercent.map(niftyScore)
        let calm = vix.flatMap { $0 > 0 ? calmScore($0) : nil }

        let sectors = Dictionary(grouping: q, by: \.sector).map { name, members -> PulseSector in
            let traded = members.reduce(0) { $0 + $1.turnoverCr }
            let weighted = traded > 0
                ? members.reduce(0) { $0 + $1.percent * $1.turnoverCr } / traded
                : members.reduce(0) { $0 + $1.percent } / Double(members.count)
            return PulseSector(name: name, stocks: members.count, rising: members.filter { $0.percent > 0 }.count,
                               percent: weighted, turnoverCr: traded)
        }
        .sorted { ($0.percent, $0.name) > ($1.percent, $1.name) }

        let atHigh = up.filter { ($0.rangePosition ?? 0) >= 1 - edge }.sorted { $0.percent > $1.percent }.prefix(listLength)
        let atLow = down.filter { ($0.rangePosition ?? 1) <= edge }.sorted { $0.percent < $1.percent }.prefix(listLength)

        return PulseSnapshot(
            at: at, version: version, scanned: q.count, rising: up.count, falling: down.count,
            unchanged: q.count - up.count - down.count,
            aboveAverage: averaged.isEmpty ? nil : averaged.filter { $0.price > ($0.average ?? 0) }.count,
            withAverage: averaged.count,
            turnoverCr: q.reduce(0) { $0 + $1.turnoverCr }, risingTurnoverCr: upMoney, fallingTurnoverCr: downMoney,
            niftyPercent: niftyPercent, vix: vix,
            breadthScore: breadth, moneyScore: money, niftyScore: nifty, calmScore: calm,
            score: total(breadth: breadth, money: money, nifty: nifty, calm: calm),
            sectors: sectors, atHigh: Array(atHigh), atLow: Array(atLow))
    }

    // MARK: Upstox

    static let niftyKey = "NSE_INDEX|Nifty 50"
    static let vixKey = "NSE_INDEX|India VIX"

    /// One quote as Upstox sends it, before it is matched to a symbol and sector.
    nonisolated struct Raw: Hashable, Sendable {
        var price: Double
        var previousClose: Double?
        var high: Double?
        var low: Double?
        var volume: Double?
        var average: Double?
    }

    /// `{"data":{"NSE_EQ:RELIANCE":{"last_price":..,"net_change":..,"volume":..,"average_price":..,
    /// "instrument_token":"NSE_EQ|INE…","ohlc":{"open":..,"high":..,"low":..,"close":..}}}}` → by instrument key.
    static func parse(_ data: Data) -> [String: Raw] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any] else { return [:] }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func positive(_ v: Any?) -> Double? { number(v).flatMap { $0 > 0 ? $0 : nil } }
        var out: [String: Raw] = [:]
        for case let q as [String: Any] in payload.values {
            guard let key = q["instrument_token"] as? String, let last = positive(q["last_price"]) else { continue }
            let ohlc = q["ohlc"] as? [String: Any]
            // Same rule as the top-movers scan: the previous close is the last price minus the day's change.
            let previous = number(q["net_change"]).map { last - $0 } ?? positive(ohlc?["close"])
            out[key] = Raw(price: last, previousClose: previous.flatMap { $0 > 0 ? $0 : nil },
                           high: positive(ohlc?["high"]), low: positive(ohlc?["low"]),
                           volume: positive(q["volume"]), average: positive(q["average_price"]))
        }
        return out
    }

    /// Change of an index today in percent, from its raw quote.
    static func percent(_ raw: Raw?) -> Double? {
        guard let raw, let previous = raw.previousClose, previous > 0 else { return nil }
        return (raw.price / previous - 1) * 100
    }
}

extension UpstoxCandleClient {
    /// Full market quotes for the pulse (up to 500 keys a call). Read-only, like every other call here.
    nonisolated func pulseQuotes(_ keys: [String]) async throws -> [String: MarketPulse.Raw] {
        var out: [String: MarketPulse.Raw] = [:]
        for chunk in stride(from: 0, to: keys.count, by: 450).map({ Array(keys[$0..<min($0 + 450, keys.count)]) }) {
            var c = URLComponents(string: "https://api.upstox.com/v2/market-quote/quotes")!
            c.queryItems = [URLQueryItem(name: "instrument_key", value: chunk.joined(separator: ","))]
            var request = URLRequest(url: c.url!)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            let (data, status) = try await MarketHTTP.data(for: request)
            switch status {
            case 200: out.merge(MarketPulse.parse(data)) { a, _ in a }
            case 401: throw MarketDataError.loginRequired
            case 429: throw MarketDataError.rateLimited
            default: throw MarketDataError.http(status, ProviderHTTP.errorMessage(from: data))
            }
        }
        return out
    }
}

// MARK: - Store

/// Settings → Market Pulse. Off: no screen, no Markets block, no network call.
@Observable
final class PulseStore {
    private enum Key {
        static let enabled = "pulse.enabled"
    }

    var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Key.enabled) }
    }

    private(set) var snapshot: PulseSnapshot?
    private(set) var days: [PulseDay] = []
    private(set) var loading = false
    private(set) var error: String?
    private var instruments: [Instrument] = []

    static let keepDays = 120
    /// A reading older than this is refreshed when the screen is opened.
    static let freshFor: TimeInterval = 60

    private static var directory: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "pulse", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        enabled = UserDefaults.standard.bool(forKey: Key.enabled)
        guard enabled else { return }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        snapshot = (try? Data(contentsOf: Self.directory.appending(path: "latest.json"))).flatMap { try? d.decode(PulseSnapshot.self, from: $0) }
        days = (try? Data(contentsOf: Self.directory.appending(path: "days.json"))).flatMap { try? d.decode([PulseDay].self, from: $0) } ?? []
    }

    var isFresh: Bool { snapshot.map { Date().timeIntervalSince($0.at) < Self.freshFor } ?? false }

    /// One Upstox call for the NIFTY 200, NIFTY 50 and India VIX. No AI and no cost.
    func refresh(market: MarketStore) async {
        guard enabled, !loading else { return }
        guard market.upstoxLoggedIn else { error = "Log in to Upstox (Settings → Market data) to read the market."; return }
        loading = true
        error = nil
        defer { loading = false }
        if instruments.isEmpty {
            await market.loadUniverse()
            for sym in IndiaUniverse.nifty200.symbols {
                if let i = market.index.search(sym, filter: .indiaStocks, limit: 5)
                    .first(where: { $0.symbol.caseInsensitiveCompare(sym) == .orderedSame && $0.exchange == "NSE" }) {
                    instruments.append(i)
                }
            }
        }
        guard !instruments.isEmpty else { error = "The instrument list is not loaded yet. Open Markets once, then try again."; return }
        do {
            let raw = try await market.pulseQuotes(instruments.map(\.providerKey) + [MarketPulse.niftyKey, MarketPulse.vixKey])
            let quotes = instruments.compactMap { i -> PulseQuote? in
                guard let r = raw[i.providerKey], let previous = r.previousClose else { return nil }
                return PulseQuote(symbol: i.symbol, sector: IndiaUniverse.sectors[i.symbol.uppercased()] ?? "Other", price: r.price,
                                  previousClose: previous, high: r.high, low: r.low, volume: r.volume, average: r.average)
            }
            guard let fresh = MarketPulse.snapshot(quotes, niftyPercent: MarketPulse.percent(raw[MarketPulse.niftyKey]),
                                                   vix: raw[MarketPulse.vixKey]?.price) else {
                error = "No prices came back."
                return
            }
            snapshot = fresh
            record(fresh)
            save()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Keeps the day's last reading taken on a trading day, so the number can be judged later.
    private func record(_ s: PulseSnapshot) {
        guard MarketClock.phase(s.at) != .closedDay, MarketClock.phase(s.at) != .beforeOpen else { return }
        let day = DashboardStore.today(s.at)
        days.removeAll { $0.day == day }
        days.insert(PulseDay(day: day, at: s.at, score: s.score, rising: s.rising, falling: s.falling, niftyPercent: s.niftyPercent), at: 0)
        if days.count > Self.keepDays { days.removeLast(days.count - Self.keepDays) }
    }

    private func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let snapshot, let data = try? e.encode(snapshot) {
            try? data.write(to: Self.directory.appending(path: "latest.json"), options: [.atomic, .completeFileProtection])
        }
        if let data = try? e.encode(days) {
            try? data.write(to: Self.directory.appending(path: "days.json"), options: [.atomic, .completeFileProtection])
        }
    }
}
