import Foundation
import Observation

/// One paper pick of the shadow test (Pro mode → Shadow tracking): what a ranking would have chosen on the day
/// of a scan, graded later from daily prices. No money and no AI are involved.
nonisolated struct ShadowPick: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var batch: UUID
    var date: Date
    var universe: String
    /// "chart" = the classic chart score, "strength" = 12-month strength.
    var ranking: String
    var rank: Int
    var instrument: Instrument
    var price: Double
    var atr: Double?
    // Filled in by the grader as the days pass.
    var entry: Double? = nil       // open of the first day after the record
    var ret10: Double? = nil       // % from that open to the close of the 10th day
    var ret20: Double? = nil
    var nifty10: Double? = nil     // NIFTY 50 over the same days
    var nifty20: Double? = nil
    var r: Double? = nil           // stop 2 ATR below the entry, target at 2R, 40 days at most
    var gradedAt: Date? = nil

    /// Nothing left to grade.
    var done: Bool { ret20 != nil && (r != nil || (atr ?? 0) <= 0) }

    /// When the next part can be graded (calendar days after the record: 10, 20 and 40 trading days).
    var nextDue: Date? {
        if ret10 == nil { return date.addingTimeInterval(15 * 86_400) }
        if ret20 == nil { return date.addingTimeInterval(29 * 86_400) }
        if r == nil, (atr ?? 0) > 0 { return date.addingTimeInterval(59 * 86_400) }
        return nil
    }

    /// Ready for the next part now. A pick that still cannot be graded four months on (a suspended share) is left.
    func isDue(_ now: Date) -> Bool {
        guard let due = nextDue, now.timeIntervalSince(date) < 120 * 86_400 else { return false }
        return due <= now
    }
}

nonisolated struct ShadowSummary: Hashable, Sendable {
    var ranking: String
    var recorded = 0
    var graded10 = 0
    var average10: Double?      // average 10-day return, %
    var excess10: Double?       // minus NIFTY 50 over the same days
    var graded20 = 0
    var excess20: Double?
    var gradedR = 0
    var averageR: Double?
    var winPct: Double?
}

/// The rules of the shadow test, in code only.
nonisolated enum ShadowTracker {
    static let picksPerRanking = 5
    /// One batch every three days at most, so the same stocks are not counted day after day.
    static let minimumGapDays = 3.0
    static let stopATR = 2.0
    static let targetR = 2.0
    static let maxBars = 40
    /// Fewer graded picks than this per ranking prove nothing.
    static let minimumForConclusions = 30

    /// Index of the first daily bar that starts after the (Indian) day of `date`.
    static func entryIndex(_ c: [Candle], after date: Date) -> Int? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        guard let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: date)) else { return nil }
        return c.firstIndex { $0.time >= next }
    }

    /// Fills in whatever the finished daily bars already allow. Nil when there is nothing new.
    static func grade(_ pick: ShadowPick, candles: [Candle], nifty: [Candle], now: Date = Date()) -> ShadowPick? {
        let bars = FeatureEngine.lastBarInProgress(candles.last, timeframe: .d1, instrument: pick.instrument, now: now)
            ? Array(candles.dropLast()) : candles
        let index = FeatureEngine.lastBarInProgress(nifty.last, timeframe: .d1, instrument: ProMarketState.nifty, now: now)
            ? Array(nifty.dropLast()) : nifty
        guard let e = entryIndex(bars, after: pick.date), bars[e].open > 0 else { return nil }
        var p = pick
        let open = bars[e].open
        p.entry = open

        func change(_ c: [Candle], from i: Int, days: Int) -> Double? {
            let j = i + days - 1
            guard i >= 0, j < c.count, c[i].open > 0 else { return nil }
            return (c[j].close / c[i].open - 1) * 100
        }
        let n = index.firstIndex { $0.time >= bars[e].time }
        if p.ret10 == nil, let v = change(bars, from: e, days: 10) {
            p.ret10 = v
            p.nifty10 = n.flatMap { change(index, from: $0, days: 10) }
        }
        if p.ret20 == nil, let v = change(bars, from: e, days: 20) {
            p.ret20 = v
            p.nifty20 = n.flatMap { change(index, from: $0, days: 20) }
        }
        if p.r == nil, let atr = pick.atr, atr > 0 {
            let risk = stopATR * atr
            let stop = open - risk, target = open + targetR * risk
            let last = min(e + maxBars - 1, bars.count - 1)
            var result: Double?
            for j in e...last {
                let bar = bars[j]
                // The stop counts first when one day touches both; a gap fills at the open.
                if bar.low <= stop { result = (min(bar.open, stop) - open) / risk; break }
                if bar.high >= target { result = (max(bar.open, target) - open) / risk; break }
            }
            if result == nil, e + maxBars - 1 < bars.count { result = (bars[e + maxBars - 1].close - open) / risk }
            p.r = result
        }
        guard p != pick else { return nil }
        p.gradedAt = now
        return p
    }

    static func summary(_ picks: [ShadowPick], ranking: String) -> ShadowSummary {
        let mine = picks.filter { $0.ranking == ranking }
        var s = ShadowSummary(ranking: ranking, recorded: mine.count)
        func mean(_ v: [Double]) -> Double? { v.isEmpty ? nil : v.reduce(0, +) / Double(v.count) }
        let r10 = mine.compactMap(\.ret10)
        s.graded10 = r10.count
        s.average10 = mean(r10)
        s.excess10 = mean(mine.compactMap { p in p.ret10.flatMap { a in p.nifty10.map { a - $0 } } })
        let x20 = mine.compactMap { p in p.ret20.flatMap { a in p.nifty20.map { a - $0 } } }
        s.graded20 = mine.compactMap(\.ret20).count
        s.excess20 = mean(x20)
        let rs = mine.compactMap(\.r)
        s.gradedR = rs.count
        s.averageR = mean(rs)
        s.winPct = rs.isEmpty ? nil : Double(rs.filter { $0 > 0 }.count) / Double(rs.count) * 100
        return s
    }
}

/// Keeps the shadow picks on the device and grades them when their days are up.
@Observable
final class ShadowStore {
    private(set) var picks: [ShadowPick] = []
    private(set) var isGrading = false
    private var lastPass: Date?

    private static var fileURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "pro", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "shadow.json")
    }

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.fileURL), let list = try? decoder.decode([ShadowPick].self, from: data) {
            picks = list
        }
    }

    var batches: Int { Set(picks.map(\.batch)).count }
    var lastRecorded: Date? { picks.map(\.date).max() }

    func pending(now: Date = Date()) -> Int {
        picks.filter { $0.isDue(now) }.count
    }

    /// Records what both rankings would pick now. Skipped when this list was recorded less than three days ago.
    func record(chart: [ScreenRow], strength: [ScreenRow], universe: String, now: Date = Date()) {
        guard !chart.isEmpty, !strength.isEmpty else { return }
        if let last = picks.filter({ $0.universe == universe }).map(\.date).max(),
           now.timeIntervalSince(last) < ShadowTracker.minimumGapDays * 86_400 { return }
        let batch = UUID()
        func make(_ rows: [ScreenRow], _ ranking: String) -> [ShadowPick] {
            var out: [ShadowPick] = []
            for (i, row) in rows.enumerated() {
                guard let price = row.price, price > 0 else { continue }
                out.append(ShadowPick(batch: batch, date: now, universe: universe, ranking: ranking, rank: i + 1,
                                      instrument: row.instrument, price: price, atr: row.atr))
            }
            return out
        }
        picks.append(contentsOf: make(chart, "chart") + make(strength, "strength"))
        save()
    }

    /// Grades the picks whose days are up: one price download per stock, at most `limit` stocks per pass and not
    /// more often than every six hours (unless forced).
    func gradeDue(market: MarketStore, limit: Int = 20, force: Bool = false) async {
        let now = Date()
        guard !isGrading, force || (lastPass.map { now.timeIntervalSince($0) > 6 * 3600 } ?? true) else { return }
        let due = picks.filter { $0.isDue(now) }
        guard !due.isEmpty else { lastPass = now; return }
        isGrading = true
        defer { isGrading = false; lastPass = Date() }
        guard let nifty = try? await market.candles(for: ProMarketState.nifty, timeframe: .d1) else { return }
        var seen = Set<String>()
        let instruments = due.map(\.instrument).filter { seen.insert($0.id).inserted }.prefix(limit)
        var changed = false
        for instrument in instruments {
            guard let candles = try? await market.candles(for: instrument, timeframe: .d1) else { continue }
            for i in picks.indices where picks[i].instrument.id == instrument.id && !picks[i].done {
                if let graded = ShadowTracker.grade(picks[i], candles: candles, nifty: nifty, now: now) {
                    picks[i] = graded
                    changed = true
                }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if changed { save() }
    }

    func clear() {
        picks = []
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(picks) {
            try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        }
    }
}
