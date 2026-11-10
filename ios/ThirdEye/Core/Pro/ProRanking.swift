import Foundation

/// 12-month price strength (Pro mode → Ranking).
///
/// In the 15-year NIFTY 200 test the top 15 stocks by this number beat the day's average stock by 0.56 % over the
/// next 10 trading days (positive in 2011–15, 2016–20 and 2021–26), while the chart score's top 15 beat it by 0.03 %.
/// It is a tilt, not a promise: NSE's own Nifty200 Momentum 30 index lost about 9 % in the year to October 2026.
nonisolated struct Strength: Codable, Hashable, Sendable {
    /// Return from 12 months ago to one month ago, % (the last month is skipped: short-term moves tend to reverse).
    var mom12: Double
    var mom6: Double?
    /// How far the close is below the highest high of the last 12 months, % (0 = at the high).
    var belowHigh: Double?
    /// Price above the 200-day average and the 50-day average above the 200-day.
    var uptrend: Bool
}

nonisolated enum ProRanking {
    /// Daily bars needed for the 12-month number.
    static let minimumBars = 253

    /// Percent change from `from` bars ago to `to` bars ago.
    static func momentum(_ closes: [Double], from: Int, to: Int) -> Double? {
        let n = closes.count
        guard from > to, n > from, closes[n - 1 - from] > 0 else { return nil }
        return (closes[n - 1 - to] / closes[n - 1 - from] - 1) * 100
    }

    static func strength(_ candles: [Candle]) -> Strength? {
        let closes = candles.map(\.close)
        guard let last = closes.last, let m12 = momentum(closes, from: 252, to: 21) else { return nil }
        let s50 = Indicators.sma(closes, 50).last ?? nil
        let s200 = Indicators.sma(closes, 200).last ?? nil
        let high = candles.suffix(252).map(\.high).max()
        let up: Bool
        if let s50, let s200 { up = last > s200 && s50 > s200 } else { up = false }
        return Strength(mom12: m12, mom6: momentum(closes, from: 126, to: 21),
                        belowHigh: high.flatMap { $0 > 0 ? (1 - last / $0) * 100 : nil }, uptrend: up)
    }

    /// Strongest first; only stocks in an uptrend. Rows without 12 months of history are left out. This is a
    /// long-only list: a strong stock in a pullback (chart lean down for now) still belongs on it, as a long.
    static func ranked(_ rows: [ScreenRow]) -> [ScreenRow] {
        rows.filter { $0.strength?.uptrend == true }
            .sorted { ($0.strength?.mom12 ?? -.infinity) > ($1.strength?.mom12 ?? -.infinity) }
            .map { row in
                var r = row
                r.direction = "long"
                return r
            }
    }

    /// Percentile (0…100) of each symbol's 12-month strength among the rows.
    static func percentiles(_ rows: [ScreenRow]) -> [String: Double] {
        let have = rows.compactMap { r in r.strength.map { (r.instrument.symbol, $0.mom12) } }.sorted { $0.1 < $1.1 }
        guard have.count > 1 else { return [:] }
        var out: [String: Double] = [:]
        for (i, x) in have.enumerated() { out[x.0] = Double(i) / Double(have.count - 1) * 100 }
        return out
    }
}

/// The latest cross-section from a scan: each stock's strength rank and the market's breadth. Single analyses read
/// it so a stage can be told "stronger than 78 % of NIFTY 200 stocks" without downloading 200 charts again.
nonisolated struct ProTable: Codable, Hashable, Sendable {
    var at: Date
    var universe: String
    var count: Int
    var breadth: Double                 // share above the 50-day average, all screened stocks
    var percentile: [String: Double]    // symbol → 0…100

    static let maxAgeDays = 7.0
    private static let key = "pro.table"

    var fresh: Bool { Date().timeIntervalSince(at) < Self.maxAgeDays * 86_400 }

    static func load(_ d: UserDefaults = .standard) -> ProTable? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ProTable.self, from: data)
    }

    func save(_ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { d.set(data, forKey: Self.key) }
    }

    /// Built from every screened row (rising or not).
    static func build(_ all: [ScreenRow], universe: String, now: Date = Date()) -> ProTable? {
        let flags = all.compactMap(\.aboveSMA50)
        guard flags.count >= 20 else { return nil }
        return ProTable(at: now, universe: universe, count: flags.count,
                        breadth: Double(flags.filter { $0 }.count) / Double(flags.count), percentile: ProRanking.percentiles(all))
    }
}
