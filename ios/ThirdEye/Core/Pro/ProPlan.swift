import Foundation

/// The state of the Indian market on the day of an analysis or scan (Pro mode → Market line).
nonisolated struct ProMarketState: Codable, Hashable, Sendable {
    var at: Date
    var niftyAbove50: Bool?
    var niftyAbove200: Bool?
    /// NIFTY 50's own 12-month return skipping the last month, % — the yardstick for a stock's strength.
    var niftyMom12: Double? = nil
    /// Share of ALL screened stocks (not only the rising ones) above their own 50-day average, 0…1.
    var breadth: Double? = nil
    var breadthCount: Int? = nil
    var breadthAt: Date? = nil

    /// NIFTY below its 50-day average: swing entries earned about a fifth as much in the test — size is halved.
    var weak: Bool { niftyAbove50 == false }

    var line: String {
        var parts: [String] = []
        if let a = niftyAbove50, let b = niftyAbove200 {
            parts.append("NIFTY 50 is \(a ? "above" : "below") its 50-day average and \(b ? "above" : "below") its 200-day average.")
        } else if let a = niftyAbove50 {
            parts.append("NIFTY 50 is \(a ? "above" : "below") its 50-day average.")
        }
        if let b = breadth, let n = breadthCount, n > 0 {
            let tone = b >= 0.6 ? "broadly rising" : b <= 0.4 ? "broadly falling" : "mixed"
            var text = "\(Int((b * Double(n)).rounded())) of \(n) stocks scanned are above their own 50-day average (\(tone))"
            if let scanned = breadthAt, !Calendar.current.isDate(scanned, inSameDayAs: at) {
                text += ", as of the scan on \(scanned.formatted(date: .abbreviated, time: .omitted))"
            }
            parts.append(text + ".")
        }
        return parts.joined(separator: " ")
    }

    static let nifty = Instrument(id: "NSE_INDEX|Nifty 50", provider: .upstox, symbol: "NIFTY 50", name: "Nifty 50",
                                  exchange: "NSE", segment: "NSE_INDEX", kind: .index, currency: "INR")

    /// Only Indian cash shares are judged against NIFTY.
    static func applies(to i: Instrument) -> Bool { i.provider == .upstox && (i.kind == .equity || i.kind == .etf) }

    /// From NIFTY's daily candles. Uses completed bars only when the last one is still forming.
    static func from(nifty c: [Candle], lastBarInProgress: Bool, now: Date = Date()) -> ProMarketState? {
        let bars = lastBarInProgress ? Array(c.dropLast()) : c
        let closes = bars.map(\.close)
        guard let last = closes.last, closes.count >= 50 else { return nil }
        let s50 = Indicators.sma(closes, 50).last ?? nil
        let s200 = Indicators.sma(closes, 200).last ?? nil
        return ProMarketState(at: now, niftyAbove50: s50.map { last > $0 }, niftyAbove200: s200.map { last > $0 },
                              niftyMom12: ProRanking.momentum(closes, from: 252, to: 21))
    }
}

/// Pro plan shape: the stop, target, time and size rules that did best in the 15-year NIFTY 200 test.
nonisolated enum ProPlan {
    /// Stops closer than this were mostly hit by ordinary noise (1 ATR lost money; 1.5 and 2 ATR did not).
    static let minStopATR = 1.5
    /// Swing plans get 8 weeks: 2R was reached in 16 % of trades within two weeks and about twice as often in eight.
    static let swingHoldingDays = 56
    /// With a longer time limit only an event in the next two weeks blocks; later ones become a warning.
    static let eventBlockDays = 14
    static let trailATR = 3.0
    /// The stop goes to breakeven only from here on (moving it at +1R cost about a third of the result).
    static let breakevenAtR = 2.0

    static let single: [(r: Double?, pct: Double, then: String)] = [
        (2, 100, "Trade complete — the stop order is cancelled with it"),
    ]
    static let halfTrail: [(r: Double?, pct: Double, then: String)] = [
        (2, 50, "Move stop to breakeven, then trail it 3 ATR below the highest high"),
        (nil, 50, "Runner with a 3-ATR trailing stop"),
    ]

    static func ladder(_ l: ProLadder) -> [(r: Double?, pct: Double, then: String)] {
        l == .single ? single : halfTrail
    }

    /// The Pro shape was tested on daily bars, so it is used for the styles planned on the daily chart
    /// (Swing, Positional, Equal weights). Scalp/Intraday and Long-term keep the classic ladder.
    static func applies(to profile: HoldingProfile) -> Bool { profile.planTimeframe == .d1 }

    /// Which Pro shape a set of take-profits has, or nil for a classic ladder. Texts and the trailing rule follow
    /// the plan's own shape, so an older plan keeps reading correctly whatever the switch says now.
    static func shape(_ tps: [TakeProfit]) -> ProLadder? {
        if tps.count == 1, tps[0].price != nil { return .single }
        if tps.count == 2, tps[0].price != nil, tps[1].price == nil { return .halfTrail }
        return nil
    }

    /// Ladder for the take-profit picker: 1 and 2 are the Pro shapes, 3 and 5 the classic ones.
    static func ladder(stages: Int) -> [(r: Double?, pct: Double, then: String)]? {
        stages == 1 ? single : stages == 2 ? halfTrail : nil
    }

    /// Calendar days until "complete by". Swing gets the full 8 weeks; other styles keep their own limit.
    static func holdingDays(ai days: Int, profile: HoldingProfile) -> Int {
        profile == .swing ? swingHoldingDays : min(days, profile.maxHoldingDays)
    }

    /// The badge stays the holding style's own (a swing plan with an 8-week limit is still a swing trade, so the
    /// PC keeps checking it every 5 minutes).
    static func badge(profile: HoldingProfile, days: Int) -> HoldingBadge {
        profile == .swing ? .swing : HoldingBadge.from(days: days)
    }

    /// Replay rules for the history check: targets, and where the stop steps to after each (in R).
    static func replay(_ l: ProLadder) -> (ladder: [(r: Double, pct: Double)], stopAfter: [Double]) {
        let pct: Double = l == .single ? 1.0 : 0.5
        return (ladder: [(r: 2.0, pct: pct)], stopAfter: [0.0])
    }

    /// "Nearest resistance ₹11,170 is 0.7R above the entry (target at 2R: ₹11,680)". Information only: in the
    /// test, plans with a resistance close above did no worse than plans with room.
    static func roomNote(zones: [Levels.Zone], long: Bool, entry: Double, risk: Double, target: Double?) -> String? {
        guard risk > 0 else { return nil }
        if long {
            guard let r = zones.filter({ $0.price > entry }).map(\.price).min() else {
                return "No resistance zone above the entry in the last five years of this chart."
            }
            let room = (r - entry) / risk
            let beyond = target.map { $0 > r } ?? false
            return "Nearest resistance \(FeatureEngine.plain(r)) is \(String(format: "%.1f", room))R above the entry\(beyond ? " — the target lies beyond it, so expect a pause there" : "")."
        }
        guard let s = zones.filter({ $0.price < entry }).map(\.price).max() else {
            return "No support zone below the entry in the last five years of this chart."
        }
        let room = (entry - s) / risk
        let beyond = target.map { $0 < s } ?? false
        return "Nearest support \(FeatureEngine.plain(s)) is \(String(format: "%.1f", room))R below the entry\(beyond ? " — the target lies beyond it, so expect a pause there" : "")."
    }
}

/// Pro sizing: the same reductions the "What to do" card describes, applied to the suggested quantity.
nonisolated enum ProSizing {
    nonisolated struct Factors: Hashable, Sendable {
        var grade = 1.0
        var event = 1.0
        var market = 1.0
        var notes: [String] = []
        var total: Double { grade * event * market }
    }

    static func factors(_ run: AnalysisRun?, pro: ProFlags) -> Factors {
        var f = Factors()
        guard let run, pro.sizing else { return f }
        let verdict = Verdict(rawValue: run.verdict ?? "") ?? .noTrade
        if verdict != .noTrade {
            f.grade = ActionPlanner.gradeFactor(run.grade)
            if f.grade < 1 { f.notes.append("\(f.grade == 0.75 ? "¾" : "½") for grade \(run.grade ?? "B")") }
        } else {
            f.grade = 0.5
            f.notes.append("½ because the verdict is No trade")
        }
        let eventSoon = run.checks?.contains { $0.id == "event" && !$0.passed } ?? false
        if eventSoon || !(run.cautions ?? []).isEmpty {
            f.event = 0.5
            f.notes.append("½ for the event or volatility warning")
        }
        if pro.market, run.proMarket?.weak == true {
            f.market = 0.5
            f.notes.append("½ because NIFTY is below its 50-day average")
        }
        return f
    }

    /// Shares and cash at Upstox, as one number to size against.
    nonisolated struct Account: Hashable, Sendable {
        var holdings: Double
        var cash: Double
        var at: Date
        var total: Double { holdings + cash }
    }

    static func account(positions: [BrokerPosition], funds: BrokerFunds?) -> Account? {
        guard let funds else { return nil }
        // Cash shares only: a future's or option's quantity × price is not money you hold.
        let held = positions.filter { $0.quantity > 0 && ($0.instrumentKey.hasPrefix("NSE_EQ") || $0.instrumentKey.hasPrefix("BSE_EQ")) }
            .reduce(0.0) { $0 + $1.quantity * ($1.lastPrice ?? $1.averagePrice) }
        return Account(holdings: held, cash: funds.available, at: funds.at)
    }
}
