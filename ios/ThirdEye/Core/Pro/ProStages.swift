import Foundation

/// Extra context for a Pro feature pack (Pro mode → Stage facts). Nil = the classic pack, unchanged.
nonisolated struct ProPack: Sendable {
    /// The last bar is still forming (a scan at 10:17 AM): volume, candle patterns and ATR then use completed bars.
    var lastBarInProgress = false
    var market: ProMarketState? = nil
    /// This stock's 12-month strength among the last scanned list, 0…100.
    var strengthPercentile: Double? = nil
    var tableUniverse: String? = nil
    var tableAt: Date? = nil
}

extension FeatureEngine {
    /// True while the newest bar of `tf` has not closed yet. NSE/BSE daily bars close at 15:30 IST, MCX at 23:30;
    /// everything else when its time span is over.
    nonisolated static func lastBarInProgress(_ last: Candle?, timeframe tf: Timeframe, instrument: Instrument, now: Date = Date()) -> Bool {
        guard let last else { return false }
        guard tf == .d1, instrument.provider == .upstox else { return now < last.time.addingTimeInterval(tf.seconds) }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        guard cal.isDate(last.time, inSameDayAs: now) else { return false }
        let c = cal.dateComponents([.hour, .minute], from: now)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let close = instrument.segment.hasPrefix("MCX") ? 23 * 60 + 30 : 15 * 60 + 30
        return minutes < close
    }
}

extension Patterns {
    /// How often the close was higher `horizon` bars later, over the same bars the pattern statistics use —
    /// the yardstick a "worked 62 % here" has to beat.
    nonisolated static func baseRate(_ c: [Candle], horizon: Int = 5) -> Double? {
        guard c.count > horizon + 3 else { return nil }
        var up = 0, n = 0
        for i in 2..<(c.count - horizon) {
            n += 1
            if c[i + horizon].close > c[i].close { up += 1 }
        }
        return n > 0 ? Double(up) / Double(n) : nil
    }
}

/// The facts that separated winners from losers in the test, added to the daily pack for the stages to cite.
nonisolated enum ProFacts {
    static func features(_ c: [Candle], prefix p: String, zones: [Levels.Zone], atr: Double?, pro: ProPack) -> [FeatureEngine.Feature] {
        guard let last = c.last else { return [] }
        var out: [FeatureEngine.Feature] = []
        func pct(_ v: Double) -> String { String(format: "%+.1f%%", v) }
        func add(_ id: String, _ cat: FeatureEngine.Category, _ label: String, _ value: Double?, _ display: String) {
            out.append(.init(id: "\(p).\(id)", category: cat, label: label, value: value, display: display, signal: 0, note: nil))
        }
        if let s = ProRanking.strength(c) {
            var text = pct(s.mom12)
            if let n = pro.market?.niftyMom12 { text += " (NIFTY 50 \(pct(n)))" }
            if let rank = pro.strengthPercentile {
                text += " · stronger than \(Int(rank.rounded()))% of \(pro.tableUniverse ?? "the scanned list")"
                if let at = pro.tableAt { text += " on \(at.formatted(date: .abbreviated, time: .omitted))" }
            }
            add("MOM12", .trend, "12-month strength (last month skipped)", s.mom12, text)
            if let m6 = s.mom6 { add("MOM6", .trend, "6-month strength (last month skipped)", m6, pct(m6)) }
            if let b = s.belowHigh {
                add("HIGH52", .levels, "Distance from the 52-week high", -b, b < 0.05 ? "At the 52-week high" : "\(pct(-b)) from the 52-week high")
            }
            add("UPTREND", .trend, "Uptrend (above the 200-day average, 50-day above 200-day)", s.uptrend ? 1 : 0, s.uptrend ? "Yes" : "No")
        }
        let closes = c.map(\.close)
        if let a = atr, a > 0, let m = Indicators.sma(closes, 20).last ?? nil {
            let ext = (last.close - m) / a
            add("EXT20", .levels, "Stretch from the 20-day average", ext,
                "\(String(format: "%+.1f", ext)) ATR\(ext > 2.5 ? " — stretched, entries here have been late" : "")")
            if let r = zones.filter({ $0.price > last.close }).map(\.price).min() {
                let room = (r - last.close) / a
                add("ROOM", .levels, "Room to the nearest resistance", room,
                    "\(String(format: "%.1f", room)) ATR to \(FeatureEngine.plain(r)) (\(String(format: "%.1f", room / 2))R for a 2-ATR stop)")
            } else {
                add("ROOM", .levels, "Room to the nearest resistance", nil, "No resistance zone above the price")
            }
        }
        if let m = pro.market, !m.line.isEmpty {
            add("MARKET", .trend, "Market", m.breadth.map { $0 * 100 }, m.line)
        }
        if pro.lastBarInProgress, c.count >= 2 {
            let prev = c[c.count - 2].close
            if prev > 0 {
                add("TODAY", .levels, "Today so far (bar not finished)", (last.close / prev - 1) * 100,
                    "\(pct((last.close / prev - 1) * 100)) vs yesterday's close; volume, patterns and ATR use completed days")
            }
        }
        return out
    }
}

// MARK: - Fundamentals (stage 3, Positional and Long-term)

nonisolated enum Fundamentals {
    /// JSON field → label. All numbers; null when not found.
    static let fields: [(key: String, label: String, unit: String)] = [
        ("sales_growth_pct", "Sales growth, year on year", "%"),
        ("profit_growth_pct", "Profit growth, year on year", "%"),
        ("roe_pct", "Return on equity", "%"),
        ("debt_to_equity", "Debt to equity", "×"),
        ("pe", "Price to earnings", "×"),
        ("pe_5y_median", "Its own 5-year median P/E", "×"),
        ("promoter_holding_pct", "Promoter holding", "%"),
        ("promoter_pledge_pct", "Promoter shares pledged", "%"),
    ]
    static let prefix = "f."

    /// Reads the fields out of a stage answer into the stage's `extra` map (keys "f.<field>").
    static func parse(_ obj: [String: Any]) -> [String: String] {
        let source = (obj["fundamentals"] as? [String: Any]) ?? obj
        var out: [String: String] = [:]
        for f in fields {
            if let v = StageParser.number(source[f.key]), v.isFinite, abs(v) < 1_000_000 { out[prefix + f.key] = String(v) }
        }
        if let s = source["fundamentals_as_of"] as? String, !s.isEmpty { out[prefix + "as_of"] = String(s.prefix(60)) }
        return out
    }

    /// Rows for the report: ("Return on equity", "18.4%").
    static func rows(_ extra: [String: String]) -> [(label: String, value: String)] {
        fields.compactMap { f in
            guard let v = extra[prefix + f.key].flatMap(Double.init) else { return nil }
            let text = f.unit == "%" ? String(format: "%.1f%%", v) : String(format: "%.2f×", v)
            return (f.label, text)
        }
    }

    static func asOf(_ extra: [String: String]) -> String? { extra[prefix + "as_of"] }
}

// MARK: - Pro stage prompts

nonisolated enum ProStages {
    /// Own version: classic and Pro stages are never mixed when earlier stages are reused.
    static let promptVersion = "p5-pro-2026-11-10"

    /// Chart stages run three times in Pro; the middle score counts.
    static let medianStages: Set<Int> = [5, 6, 9]
    static let medianRuns = 3

    /// How long a reusable stage stays valid in Pro, in hours (others keep the Settings value).
    static let reuseHours: [Int: Int] = [3: 30 * 24, 4: 30 * 24, 7: 7 * 24]

    static func wantsFundamentals(_ profile: HoldingProfile) -> Bool { profile == .positional || profile == .longTerm }

    /// `facts` (Pro → Stage facts) rewrites stages 3, 5, 6 and 9; `plan` (Pro → Plan shape, daily-chart styles)
    /// rewrites the final stage so it asks for the stop and time the Pro plan is built from.
    static func specs(profile: HoldingProfile, facts: Bool = true, plan: Bool = true) -> [StageSpec] {
        StageSpec.all.map { base in
            var s = base
            guard base.id == 10 ? plan : facts else { return s }
            switch base.id {
            case 3 where wantsFundamentals(profile):
                s.maxSearches = 3
                s.maxTokens = 5000
                s.fundamentals = true
                s.task = base.task + """
                 For a company, also find its latest reported fundamentals and return them in a "fundamentals" object: \
                "sales_growth_pct" and "profit_growth_pct" (latest year or trailing twelve months against the year before), \
                "roe_pct", "debt_to_equity", "pe", "pe_5y_median", "promoter_holding_pct", "promoter_pledge_pct" — numbers, \
                or null when you did not find one on a page you retrieved — and "fundamentals_as_of" (the period they refer to). \
                Never estimate a number. Let weak growth, heavy debt, a P/E far above its own median or pledged promoter \
                shares lower the score, and say which.
                """
            case 5:
                s.task = """
                Read the weekly feature pack. Judge the medium-term trend and momentum over roughly the last 6 months and \
                score the outlook. Candlestick patterns are listed for information only: tested on this market they did \
                not predict direction better than chance, so do not base the score on them.
                """
            case 6:
                s.task = """
                Read the daily feature pack. Weigh most what has mattered in tests on this market: 12-month and 6-month \
                strength against the index and the other stocks (D.MOM12, D.MOM6), whether the stock is in an uptrend \
                (D.UPTREND), how far it is from its 52-week high (D.HIGH52), whether it is stretched (D.EXT20) and the state \
                of the market (D.MARKET). Indicators such as MACD, RSI zones and single-bar volume carried little \
                information; candlestick patterns none — they are listed with the stock's own base rate for information \
                only. If D.TODAY is present, today's bar is unfinished. Score the daily technical outlook.
                """
            case 9:
                s.task = """
                Using the hourly, 15-minute and daily feature packs, judge the short-term setup for today and the next \
                weeks: intraday trend, whether the entry would be stretched (D.EXT20), room to resistance (D.ROOM), \
                volatility and the state of the market (D.MARKET). If D.TODAY is present, today's bar is unfinished. Score it.
                """
            case 10:
                s.task = """
                Re-examine everything: the summaries of stages 1–9 and all feature packs from 15-minute to monthly. \
                Use web search only to re-check anything that may have changed in the last day. Give the final \
                directional score for the chosen holding profile, then a trade plan: \
                "side" ("long", "short" or "none"), "entry_low", "entry_high", "stop_loss" (price levels taken from \
                the feature packs), "holding_days" (integer: the time you expect a 2R move to need) and \
                "invalidation" (one sentence: what would prove the plan wrong). Propose a plan whenever your score is \
                60 or more (long) or 40 or less (short) and a sound entry and stop exist: the entry zone near the last \
                price (within about half an ATR — waiting for a deep pullback missed the best trades in tests), the stop \
                about 2 ATR from the entry and beyond the nearest meaningful level, never closer than 1.5 ATR (closer stops \
                were mostly hit by ordinary noise). Use "none" with null prices only when your score is between 41 and 59 \
                or no sound entry/stop exists. Do NOT invent targets — the target (2R) and the time limit are set in code.
                """
            default:
                break
            }
            return s
        }
    }

    static func spec(_ id: Int, profile: HoldingProfile) -> StageSpec { specs(profile: profile).first { $0.id == id }! }

    /// The middle of several runs of one stage: the score in the middle counts and its text is kept; cost is the sum.
    /// With two usable runs the one nearer 50 counts (the more careful one).
    static func middle(_ runs: [StageResult]) -> StageResult? {
        guard let first = runs.first else { return nil }
        let done = runs.filter { $0.status == .done }
        guard !done.isEmpty else {
            var failed = first
            failed.costUSD = runs.reduce(0) { $0 + $1.costUSD }
            failed.usage = runs.reduce(AIUsage()) { $0 + $1.usage }
            return failed
        }
        let sorted = done.sorted { $0.score < $1.score }
        var mid: StageResult
        if sorted.count == 2 {
            mid = abs(sorted[0].score - 50) <= abs(sorted[1].score - 50) ? sorted[0] : sorted[1]
        } else {
            mid = sorted[sorted.count / 2]
        }
        let confidences = done.map(\.confidence).sorted()
        mid.confidence = confidences[confidences.count / 2]
        mid.costUSD = runs.reduce(0) { $0 + $1.costUSD }
        mid.usage = runs.reduce(AIUsage()) { $0 + $1.usage }
        if runs.count > 1 {
            let scores = done.map { String($0.score) }.joined(separator: ", ")
            mid.extra["runs"] = scores
            mid.warnings.insert("Middle of \(done.count) run\(done.count == 1 ? "" : "s") (scores \(scores)) — one answer alone can swing by several points.", at: 0)
        }
        return mid
    }
}
