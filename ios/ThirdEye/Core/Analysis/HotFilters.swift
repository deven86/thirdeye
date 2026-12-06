import Foundation

/// What the Hot-trades scan leaves out before it spends anything, and the free check of what you already hold.
/// None of this changes how a product is scored — it only decides which products reach the AI.
nonisolated enum HotFilters {
    /// Sectors for the India large-cap list (and stocks you may hold), for the "max 2 trades per sector" rule.
    static let indiaSectors: [String: String] = legacySectors.merging(IndiaUniverse.sectors) { _, new in new }

    /// Earlier scan list (kept so trades opened from it still get a sector).
    private static let legacySectors: [String: String] = [
        "RELIANCE": "Energy", "ONGC": "Energy", "COALINDIA": "Energy", "BPCL": "Energy", "IOC": "Energy",
        "HDFCBANK": "Banks", "ICICIBANK": "Banks", "SBIN": "Banks", "KOTAKBANK": "Banks", "AXISBANK": "Banks",
        "INDUSINDBK": "Banks",
        "BAJFINANCE": "Finance", "BAJAJFINSV": "Finance", "SHRIRAMFIN": "Finance",
        "SBILIFE": "Insurance", "HDFCLIFE": "Insurance",
        "INFY": "IT", "TCS": "IT", "HCLTECH": "IT", "WIPRO": "IT", "TECHM": "IT", "LTIM": "IT",
        "BHARTIARTL": "Telecom",
        "ITC": "FMCG", "HINDUNILVR": "FMCG", "NESTLEIND": "FMCG", "BRITANNIA": "FMCG", "TATACONSUM": "FMCG",
        "MARUTI": "Auto", "M&M": "Auto", "EICHERMOT": "Auto", "HEROMOTOCO": "Auto", "BAJAJ-AUTO": "Auto",
        "TATAMOTORS": "Auto",
        "SUNPHARMA": "Pharma", "CIPLA": "Pharma", "DRREDDY": "Pharma", "DIVISLAB": "Pharma",
        "APOLLOHOSP": "Healthcare",
        "TITAN": "Consumer", "ASIANPAINT": "Consumer", "TRENT": "Retail",
        "ULTRACEMCO": "Cement", "GRASIM": "Cement",
        "NTPC": "Power", "POWERGRID": "Power",
        "JSWSTEEL": "Metals", "TATASTEEL": "Metals", "HINDALCO": "Metals",
        "LT": "Infrastructure", "ADANIENT": "Infrastructure", "ADANIPORTS": "Infrastructure",
        "BEL": "Defence",
    ]

    static let maxPerSector = 2
    /// Calendar days a stock stays out after a trade in it closed at a loss (≈ 5 trading days).
    static let coolingDays = 7

    static func sector(_ i: Instrument) -> String? {
        guard i.provider == .upstox else { return nil }
        return indiaSectors[i.symbol.uppercased()]
    }

    /// Same product across exchanges: NSE and BSE listings of one share match by ISIN.
    static func key(_ i: Instrument) -> String { UpstoxReconciler.productKey(i.id) }

    private static func norm(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }

    static func same(_ a: Instrument, _ b: Instrument) -> Bool {
        if key(a) == key(b) { return true }
        return a.provider == b.provider && norm(a.symbol) == norm(b.symbol)
    }

    struct Exclusions: Sendable {
        var held: [Instrument] = []
        var cooling: [(instrument: Instrument, until: Date)] = []
        var fullSectors: [String: [String]] = [:]   // sector → the held symbols filling it
    }

    static func exclusions(trades: [Trade], now: Date) -> Exclusions {
        var ex = Exclusions()
        let active = trades.filter { $0.status == .open || $0.status == .upcoming }
        ex.held = active.map(\.instrument)
        for t in trades where t.status == .closed {
            guard let closed = t.closedAt, now.timeIntervalSince(closed) < Double(coolingDays) * 86_400,
                  TradeMath.summary(t, lastPrice: nil).realized < 0 else { continue }
            ex.cooling.append((t.instrument, closed.addingTimeInterval(Double(coolingDays) * 86_400)))
        }
        var bySector: [String: [String]] = [:]
        for t in active { if let s = sector(t.instrument) { bySector[s, default: []].append(t.instrument.symbol) } }
        ex.fullSectors = bySector.filter { Set($0.value).count >= maxPerSector }.mapValues { Array(Set($0)).sorted() }
        return ex
    }

    /// Why this product is left out of the scan, or nil to scan it.
    static func reason(_ i: Instrument, _ ex: Exclusions) -> String? {
        if ex.held.contains(where: { same($0, i) }) {
            return "you already have a trade in it — see Your holdings"
        }
        if let c = ex.cooling.first(where: { same($0.instrument, i) }) {
            return "closed at a loss recently — cooling off until \(c.until.formatted(date: .abbreviated, time: .omitted))"
        }
        if let s = sector(i), let names = ex.fullSectors[s] {
            return "\(s) already has \(names.count) of your trades (\(names.joined(separator: ", "))) — max \(maxPerSector) per sector"
        }
        return nil
    }

    /// Open trades whose product belongs to this scan's market.
    static func holdings(in market: HotMarket, trades: [Trade]) -> [Trade] {
        trades.filter { t in
            guard t.status == .open else { return false }
            switch market {
            case .india: return t.instrument.provider == .upstox
            case .crypto: return t.instrument.provider == .binance
            case .usStocks: return t.instrument.provider == .twelveData && t.instrument.kind == .equity
            case .forexMetals: return t.instrument.provider == .twelveData && t.instrument.kind != .equity
            }
        }
    }

    // MARK: - Free holdings check and "add to position"

    /// The chart score each open trade had the first time the scan checked it (the comparison point for adding).
    private static let baselineKey = "hot.holdingBaseline"

    static func baseline(_ id: UUID) -> Double? {
        (UserDefaults.standard.dictionary(forKey: baselineKey) as? [String: Double])?[id.uuidString]
    }

    static func setBaselineIfMissing(_ id: UUID, _ score: Double) {
        var all = (UserDefaults.standard.dictionary(forKey: baselineKey) as? [String: Double]) ?? [:]
        guard all[id.uuidString] == nil else { return }
        all[id.uuidString] = score
        UserDefaults.standard.set(all, forKey: baselineKey)
    }

    /// Most of the capital one stock may take (rulebook: 20 %).
    static let maxStockShare = 0.20

    /// Builds the holding row from a free chart screen. `row` is the screen with shorts allowed (so a chart that
    /// turned down still has a direction).
    static func check(_ t: Trade, row: ScreenRow?, price: Double?, baseline: Double?, trades: [Trade],
                      capital: Double?, maxOpenRiskPercent: Double) -> HoldingCheck {
        var h = HoldingCheck(tradeID: t.id, instrument: t.instrument, side: t.side, status: .weakening, detail: "",
                             codeScore: row?.codeScore, baseline: baseline, price: price)
        if t.isInvestment {
            // An investment has no stop or target by design: the monthly list decides, not the swing-trade add rules (0.29.0).
            h.status = .investment
            h.detail = row?.trend ?? "held by the monthly list's rule"
            h.addNote = "An investment: the monthly list decides (top 20 and in its uptrend), not this chart check."
            return h
        }
        guard let row else {
            h.status = .unknown
            h.detail = "not enough chart history to check"
            return h
        }
        let sameSide = row.direction == t.side
        let aboveAverage = row.aboveSMA50 ?? sameSide
        let intact = sameSide && (t.isLong ? aboveAverage : !aboveAverage)
        // Above the 50-day average while the 50-day is still below the 200-day is a rebound, not an intact uptrend.
        let rebound = t.isLong && intact && (row.trend?.hasPrefix("rebound") ?? false)
        h.status = rebound ? .mixed : intact ? .intact : .weakening
        h.detail = rebound ? "above its 50-day average, but the 50-day is still below the 200-day (a rebound inside a downtrend)"
            : intact ? (row.trend ?? "trend still in your direction")
            : !sameSide ? "chart now leans \(row.direction == "long" ? "up" : "down") — against your trade"
            : (row.trend ?? "trend losing strength")

        // Add to position: only for a winner that is already safe and getting stronger, within the caps.
        let s = TradeMath.summary(t, lastPrice: price)
        let tp1 = t.fills.contains { $0.takeProfitStage == 1 }
        let avg = s.averageEntry ?? t.plannedEntryMid
        let breakeven = t.isLong ? t.stopLoss >= avg * 0.999 : t.stopLoss <= avg * 1.001
        let stronger = baseline.map { row.codeScore >= $0 + 5 } ?? false
        var reasons: [String] = []
        if !tp1 { reasons.append("TP1 not booked yet") }
        if !breakeven { reasons.append("stop not at breakeven yet") }
        if !intact { reasons.append("trend not intact") } else if !stronger { reasons.append("chart not stronger than when first checked") }
        if let capital, capital > 0, let price {
            let unit = price * t.instrument.contractSize
            let value = s.openQuantity * unit
            if capital * maxStockShare - value < unit {
                reasons.append("already at the \(Int(maxStockShare * 100))% limit for one stock")
            }
            let openRisk = trades.filter { $0.mode == t.mode && $0.instrument.currency == t.instrument.currency }
                .compactMap { PortfolioMath.holding($0, price: nil)?.openRisk }.reduce(0, +)
            if openRisk / capital * 100 >= maxOpenRiskPercent {
                reasons.append("total open risk is at your \(Int(maxOpenRiskPercent))% cap")
            }
        } else if reasons.isEmpty {
            reasons.append("set your capital in Settings to check the limits")
        }
        h.addSuggested = reasons.isEmpty
        h.addNote = reasons.isEmpty
            ? "TP1 booked, stop at breakeven and the chart is stronger than before — a fresh analysis can size an add-on."
            : "Not for adding: " + reasons.joined(separator: " · ")
        return h
    }
}

nonisolated struct HoldingCheck: Codable, Hashable, Sendable, Identifiable {
    nonisolated enum Status: String, Codable, Sendable { case intact, weakening, unknown, mixed, investment }
    var id: UUID { tradeID }
    var tradeID: UUID
    var instrument: Instrument
    var side: String
    var status: Status
    var detail: String
    var codeScore: Double?
    var baseline: Double?
    var price: Double?
    var addSuggested = false
    var addNote: String?
}
