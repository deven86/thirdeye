import Foundation
import Observation

/// Markets the Hot-trades scanner can cover.
nonisolated enum HotMarket: String, CaseIterable, Identifiable, Codable, Sendable {
    case crypto, usStocks, forexMetals, india

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crypto: "Crypto (top 30 by volume)"
        case .usStocks: "US large caps (30)"
        case .forexMetals: "Forex & metals (12)"
        case .india: "India (NSE — NIFTY 50/100/200)"
        }
    }

    var needs: String? {
        switch self {
        case .crypto: nil
        case .usStocks, .forexMetals: "Needs the free Twelve Data key (Settings → Market Data)."
        case .india: "Needs Upstox logged in today (Settings → Market Data)."
        }
    }

    /// Indian cash shares can only be shorted intraday, so other scans there are long-only. US scans stay
    /// long-only (shorting US shares needs a margin account, which Indian residents generally can't use).
    var allowsShorts: Bool { self == .crypto || self == .forexMetals }

    func allowsShorts(_ profile: HoldingProfile) -> Bool { allowsShorts || (self == .india && profile == .scalpIntraday) }

    /// Daily bars a product needs before it is screened: room for the 200-day average and a real history.
    /// Keeps out new listings — on Binance that includes tokenised US shares (e.g. SOXLB = a 3× leveraged ETF).
    var minimumBars: Int { self == .crypto ? 400 : 250 }

    static let usSymbols = ["AAPL", "MSFT", "NVDA", "AMZN", "GOOGL", "META", "TSLA", "JPM", "V", "MA", "UNH", "XOM", "JNJ", "PG", "HD",
                            "COST", "AVGO", "LLY", "ORCL", "NFLX", "AMD", "CRM", "ADBE", "PEP", "KO", "WMT", "BAC", "DIS", "INTC", "CSCO"]
    static let fxSymbols = ["XAU/USD", "XAG/USD", "EUR/USD", "GBP/USD", "USD/JPY", "USD/INR", "AUD/USD", "USD/CHF", "USD/CAD",
                            "NZD/USD", "EUR/JPY", "GBP/JPY"]
}

nonisolated struct ScreenRow: Codable, Hashable, Sendable, Identifiable {
    var id: String { instrument.id }
    var instrument: Instrument
    var direction: String       // long / short
    var codeScore: Double
    var summary: String         // compact features for the AI shortlist
    var roc20: Double? = nil
    var aboveSMA50: Bool? = nil
    var trend: String? = nil
    /// 20-day return minus the median of the screened list, in points.
    var relativeStrength: Double? = nil
    // Pro mode only (nil otherwise): 12-month strength, and the price and ATR for the shadow record.
    var strength: Strength? = nil
    var price: Double? = nil
    var atr: Double? = nil
}

nonisolated struct HotPick: Codable, Hashable, Sendable {
    var instrument: Instrument
    var direction: String
    var reason: String
    var runID: UUID?
    var composite: Int?
    var verdict: String?
    var grade: String? = nil
    var lean: String? = nil
    /// First blocking check that failed (why it is not a trade).
    var blocker: String? = nil
    var error: String? = nil
    /// Quick check (stages 2, 6 and 9 on the Fast model) — every shortlisted pick gets one.
    var quickScore: Int? = nil
    var quickNote: String? = nil
    /// Quick-checked only; the full 10-stage analysis went to stronger picks.
    var quickOnly: Bool? = nil

    nonisolated enum Status: Int, Comparable, Sendable {
        case hot, watch, wait, failed, pending
        static func < (a: Status, b: Status) -> Bool { a.rawValue < b.rawValue }
    }

    var status: Status {
        if error != nil { return .failed }
        if quickOnly == true { return .wait }
        guard let verdict else { return .pending }
        if (Verdict(rawValue: verdict) ?? .noTrade) != .noTrade { return .hot }
        return lean == nil ? .wait : .watch
    }

    var conviction: Int { abs((composite ?? 505) - 505) }
    var gradeRank: Int { grade == "A+" ? 0 : grade == "A" ? 1 : 2 }
}

nonisolated struct HotScan: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var market: HotMarket
    var profile: HoldingProfile
    var startedAt = Date()
    var finishedAt: Date?
    var screened: [ScreenRow] = []
    var skipped: [String] = []
    var picks: [HotPick] = []
    var costUSD = 0.0
    var shortlistNote: String? = nil
    var regime: String? = nil
    /// India scans: which NSE list was covered (nil = the older ~50-name list).
    var indiaUniverse: IndiaUniverse? = nil
    /// Left out before the scan (held, cooling off, sector full), with the reason.
    var excluded: [String]? = nil
    /// Free chart check of the trades you already have in this market.
    var holdings: [HoldingCheck]? = nil
    var fullAnalyses: Int? = nil
    // Pro mode (nil when it was off for this scan)
    var proMarket: ProMarketState? = nil
    /// "strength" when the candidates were ranked by 12-month strength instead of the chart score.
    var ranking: String? = nil
    /// The strength ranking's top 15 (the chart ranking is `screened`).
    var strengthTop: [ScreenRow]? = nil

    /// Picks whose full analysis passed every check (Buy/Strong Buy/Sell/Strong Sell), best first.
    var hotTrades: [HotPick] { ranked.filter { $0.status == .hot } }

    /// Not tradable now, but the score leans clearly one way.
    var watchList: [HotPick] { ranked.filter { $0.status == .watch } }

    /// Hot (by grade, then conviction), then Watch, then the rest.
    var ranked: [HotPick] {
        picks.sorted {
            if $0.status != $1.status { return $0.status < $1.status }
            if $0.gradeRank != $1.gradeRank { return $0.gradeRank < $1.gradeRank }
            return $0.conviction > $1.conviction
        }
    }
}

/// Code-only screening (free, no AI). It finds clean, liquid candidates for the AI to analyse; it does not
/// predict. A walk-forward test (DECISIONS #39) found no simple chart rule with a stable edge.
nonisolated enum HotScreener {
    /// Why a product should not be screened at all, or nil if it is fine.
    static func ineligibility(_ c: [Candle], minimumBars: Int, checkPeg: Bool = true) -> String? {
        if c.count < minimumBars { return "new listing (\(c.count) days of history, needs \(minimumBars))" }
        if checkPeg && isPegged(c) { return "price is pegged (stablecoin-like)" }
        return nil
    }

    /// A coin whose daily changes average under 0.1 % is a stablecoin or fiat token, whatever its name.
    /// (Real coins move 1.5 %+ a day.) Only used for crypto — managed currencies like USD/INR move little too.
    static func isPegged(_ c: [Candle]) -> Bool {
        let closes = Array(c.suffix(31).map(\.close))
        guard closes.count >= 10 else { return false }
        let rets = zip(closes.dropFirst(), closes).map { $0 / $1 - 1 }
        return Indicators.stdev(rets) < 0.001
    }

    /// `pro`: also record 12-month strength, the last price and ATR (Pro mode → Ranking / Shadow tracking).
    static func row(_ instrument: Instrument, candles: [Candle], allowShorts: Bool, pro: Bool = false) -> ScreenRow? {
        guard candles.count >= 60, let snap = FeatureEngine.snapshot(candles, timeframe: .d1) else { return nil }
        let bias = snap.bias
        let lean = bias.bullish - bias.bearish
        let direction = lean >= 0 ? "long" : "short"
        if direction == "short" && !allowShorts { return nil }
        func feature(_ id: String) -> FeatureEngine.Feature? { snap.features.first { $0.id == "D.\(id)" } }
        func v(_ id: String) -> Double? { feature(id)?.value }
        let adx = min(v("ADX14") ?? 15, 45)
        let relVol = min(v("RELVOL20") ?? 1, 3)
        let rsi = v("RSI14") ?? 50
        // Avoid chasing: penalise RSI beyond 75/25 and closes far (> 2.5 ATR) from the 20-day average.
        let stretch = direction == "long" ? max(rsi - 75, 0) : max(25 - rsi, 0)
        let closes = candles.map(\.close)
        var extended = 0.0   // ATRs from the 20-day average, in the trade's direction
        if let a = Indicators.atr(candles).last ?? nil, let m = Indicators.sma(closes, 20).last ?? nil, a > 0, let last = closes.last {
            extended = (last - m) / a * (direction == "long" ? 1 : -1)
        }
        let trendPoints = Double(abs(lean)) * 8 + adx * 0.6
        let volumePoints = (relVol - 1) * 4
        let chasePenalty = stretch * 2 + max(extended - 2.5, 0) * 6
        let score = trendPoints + volumePoints - chasePenalty
        let keys = ["RSI14", "MACD", "ADX14", "SMA50", "SMA200", "CROSS50_200", "RANGE.POS", "ROC20", "RELVOL20", "STRUCTURE"]
        let parts = keys.compactMap { k in feature(k).map { "\(k): \($0.display)" } }

        var trend: String?
        if let s50 = feature("SMA50")?.signal, let cross = feature("CROSS50_200")?.signal {
            switch (s50 > 0, cross > 0) {
            case (true, true): trend = "uptrend (above the 50-day average, 50 above 200)"
            case (false, true): trend = "pullback inside an uptrend"
            case (true, false): trend = "rebound inside a downtrend"
            case (false, false): trend = "downtrend (below the 50-day average, 50 below 200)"
            }
        }
        var row = ScreenRow(instrument: instrument, direction: direction, codeScore: score,
                            summary: "lean \(lean) · " + parts.joined(separator: "; "),
                            roc20: v("ROC20"), aboveSMA50: feature("SMA50").map { $0.signal > 0 }, trend: trend)
        if pro {
            row.strength = ProRanking.strength(candles)
            row.price = closes.last
            row.atr = Indicators.atr(candles).last ?? nil
        }
        return row
    }

    /// Relative strength against the median of the list (market-neutral): strong names for longs, weak for shorts.
    static func applyRelativeStrength(_ rows: [ScreenRow]) -> [ScreenRow] {
        let rocs = rows.compactMap(\.roc20).sorted()
        guard !rocs.isEmpty else { return rows }
        let median = rocs.count % 2 == 1 ? rocs[rocs.count / 2] : (rocs[rocs.count / 2 - 1] + rocs[rocs.count / 2]) / 2
        return rows.map { r in
            guard let roc = r.roc20 else { return r }
            var out = r
            let rs = roc - median
            out.relativeStrength = rs
            out.codeScore += min(max(rs * (r.direction == "long" ? 1 : -1) * 0.5, -8), 8)
            return out
        }
    }

    /// One line of market context for the shortlist and the results screen.
    static func regime(_ rows: [ScreenRow], benchmark: String?) -> String? {
        let flags = rows.compactMap(\.aboveSMA50)
        guard !flags.isEmpty else { return nil }
        let up = flags.filter { $0 }.count
        let share = Double(up) / Double(flags.count)
        let tone = share >= 0.6 ? "broadly rising market" : share <= 0.4 ? "broadly falling market" : "mixed market"
        var text = "\(up) of \(flags.count) products are above their 50-day average (\(tone))."
        if let benchmark, let b = rows.first(where: { $0.instrument.symbol == benchmark }), let t = b.trend {
            text += " \(benchmark): \(t)."
        }
        return text
    }

    /// Matches a symbol the AI wrote ("PEPE", "PEPEUSDT", "pepe/usdt") to a screened row.
    static func match(_ raw: String, in rows: [ScreenRow]) -> ScreenRow? {
        func norm(_ s: String) -> String { s.uppercased().filter { $0.isLetter || $0.isNumber } }
        let k = norm(raw)
        guard !k.isEmpty else { return nil }
        return rows.first { norm($0.instrument.symbol) == k } ?? rows.first { norm($0.instrument.name) == k }
    }
}

@Observable
final class HotTradesEngine {
    enum Phase: Equatable {
        case idle
        case screening(done: Int, total: Int)
        case shortlisting
        case quickCheck(index: Int, total: Int, symbol: String)
        case analysing(index: Int, total: Int, symbol: String)
        case done
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var scan: HotScan?
    let analysis = AnalysisEngine()
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .screening, .shortlisting, .quickCheck, .analysing: true
        default: false
        }
    }

    static let quickStages: [Int] = [2, 6, 9]

    /// One quick check: stages 2, 6 and 9, all on the Fast model.
    static func quickEstimate(settings: AppSettings) -> Double {
        guard let model = settings.tierAssignments[.fast]?.modelID else { return 0 }
        let median = settings.pro.stages
        return quickStages.map(StageSpec.spec).reduce(0.0) { total, s in
            let input = s.packs.isEmpty ? 3_000 : 2_500 + 2_000 * s.packs.count
            let searchTokens = s.webSearch ? 12_000 * s.maxSearches : 0
            // Pro: the chart stages run three times and the middle answer counts.
            let runs = median && ProStages.medianStages.contains(s.id) ? Double(ProStages.medianRuns) : 1
            return total + runs * Pricing.cost(AIUsage(inputTokens: input + searchTokens, outputTokens: 1_200,
                                                       webSearches: s.webSearch ? s.maxSearches : 0), model: model)
        }
    }

    /// Rough cost: one cheap shortlist call + a quick check per shortlisted pick + full analyses of the best.
    static func estimate(settings: AppSettings, picks: Int? = nil, full: Int? = nil) -> Double {
        let p = picks ?? settings.hotCandidates
        let f = min(full ?? settings.hotFullAnalyses, p)
        return 0.01 + quickEstimate(settings: settings) * Double(p) + AnalysisEngine.estimate(settings: settings) * Double(f)
    }

    func start(market: HotMarket, profile: HoldingProfile, candidates: Int, full: Int, trades: [Trade],
               context: AnalysisEngine.Context, store: HotScanStore, india: IndiaUniverse = .nifty50,
               shadow: ShadowStore? = nil) {
        guard !isRunning else { return }
        task = Task { await run(market: market, profile: profile, count: candidates, full: full, trades: trades, context: context,
                                store: store, india: india, shadow: shadow) }
    }

    func cancel() {
        task?.cancel()
        analysis.cancel()
        phase = .failed("Stopped.")
    }

    private func universe(_ market: HotMarket, store: MarketStore, india: IndiaUniverse) async throws -> (instruments: [Instrument], skipped: [String]) {
        switch market {
        case .crypto:
            // Extra names so that 30 remain after new listings and pegged tokens are screened out.
            return (try await BinanceClient().topByVolume(limit: 45), [])
        case .usStocks:
            return (HotMarket.usSymbols.map { Instrument(id: "twelve:\($0)", provider: .twelveData, symbol: $0, name: $0,
                                                         exchange: "US", segment: "EQUITY", kind: .equity, currency: "USD") }, [])
        case .forexMetals:
            return (HotMarket.fxSymbols.map { s in
                let metal = s.hasPrefix("XAU") || s.hasPrefix("XAG")
                return Instrument(id: "twelve:\(s)", provider: .twelveData, symbol: s, name: s, exchange: "FX",
                                  segment: "FOREX", kind: metal ? .commodity : .forex,
                                  currency: String(s.split(separator: "/").last ?? "USD"))
            }, [])
        case .india:
            await store.loadUniverse()
            var found: [Instrument] = []
            var missing: [String] = []
            for sym in india.symbols {
                if let i = store.index.search(sym, filter: .indiaStocks, limit: 5)
                    .first(where: { $0.symbol.caseInsensitiveCompare(sym) == .orderedSame && $0.exchange == "NSE" }) {
                    found.append(i)
                } else { missing.append("\(sym) — not in the instrument list") }
            }
            return (found, missing)
        }
    }

    private func run(market: HotMarket, profile: HoldingProfile, count: Int, full: Int, trades: [Trade],
                     context: AnalysisEngine.Context, store: HotScanStore, india: IndiaUniverse, shadow: ShadowStore?) async {
        // Pro mode (all false when it is off — then nothing below differs from the classic scan).
        let pro = context.settings.pro
        let allowShorts = market.allowsShorts(profile)
        // Pro: every stock is screened, not only the rising ones — the market line then counts all of them and the
        // strength ranking sees strong stocks that are pulling back.
        let wantAll = pro.market || (market == .india && (pro.ranking || pro.shadow))
        let wantStrength = wantAll && market == .india
        var allRows: [ScreenRow] = []
        var excludedInstruments: [Instrument] = []
        var scan = HotScan(market: market, profile: profile)
        if market == .india { scan.indiaUniverse = india }
        let n = min(max(count, 1), 5)
        let fullCount = min(max(full, 1), 3, n)
        scan.fullAnalyses = fullCount
        self.scan = scan

        // 1. Universe, minus what you already hold, what is cooling off after a loss and full sectors. Then the code screen.
        var list: [Instrument]
        do {
            let u = try await universe(market, store: context.market, india: india)
            list = u.instruments
            scan.skipped = u.skipped
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        let exclusions = HotFilters.exclusions(trades: trades, now: Date())
        var excluded: [String] = []
        list = list.filter { i in
            guard let why = HotFilters.reason(i, exclusions) else { return true }
            excluded.append("\(i.symbol) — \(why)")
            excludedInstruments.append(i)
            return false
        }
        let candidateIDs = Set(list.map(\.id))
        scan.excluded = excluded
        self.scan = scan
        let wanted = market == .crypto ? 30 : list.count
        // Twelve Data's free plan allows 8 requests a minute — pace accordingly.
        let pause: Duration = list.first?.provider == .twelveData ? .milliseconds(7_600) : .milliseconds(120)
        var rows: [ScreenRow] = []
        var eligible = 0
        for (i, instrument) in list.enumerated() {
            if Task.isCancelled { return }
            if eligible >= wanted { break }
            phase = .screening(done: i, total: list.count)
            do {
                let candles = try await context.market.candles(for: instrument, timeframe: .d1)
                if let why = HotScreener.ineligibility(candles, minimumBars: market.minimumBars, checkPeg: market == .crypto) {
                    scan.skipped.append("\(instrument.symbol) — \(why)")
                } else {
                    eligible += 1
                    if let r = await Task.detached(priority: .userInitiated, operation: {
                        HotScreener.row(instrument, candles: candles, allowShorts: wantAll || allowShorts, pro: wantStrength)
                    }).value {
                        if wantAll { allRows.append(r) }
                        if allowShorts || r.direction == "long" { rows.append(r) }
                    }
                }
            } catch MarketDataError.loginRequired {
                phase = .failed(MarketDataError.loginRequired.localizedDescription); return
            } catch MarketDataError.notConfigured(let what) {
                phase = .failed(MarketDataError.notConfigured(what).localizedDescription); return
            } catch {
                scan.skipped.append("\(instrument.symbol) — \(error.localizedDescription)")
            }
            try? await Task.sleep(for: pause)
        }
        if wantStrength {
            // Stocks left out of the scan (held, cooling off) still count for the market line and the strength table.
            for instrument in excludedInstruments {
                if Task.isCancelled { return }
                guard let candles = try? await context.market.candles(for: instrument, timeframe: .d1),
                      HotScreener.ineligibility(candles, minimumBars: market.minimumBars, checkPeg: false) == nil else { continue }
                if let r = await Task.detached(priority: .userInitiated, operation: {
                    HotScreener.row(instrument, candles: candles, allowShorts: true, pro: true)
                }).value { allRows.append(r) }
                try? await Task.sleep(for: pause)
            }
        }
        rows = HotScreener.applyRelativeStrength(rows).sorted { $0.codeScore > $1.codeScore }
        scan.screened = rows
        scan.regime = HotScreener.regime(rows, benchmark: market == .crypto ? "BTC/USDT" : nil)
        if pro.market, wantAll, !allRows.isEmpty {
            // Counted over every screened stock: a long-only list of rising stocks always looked "broadly rising".
            scan.regime = HotScreener.regime(allRows, benchmark: market == .crypto ? "BTC/USDT" : nil)
        }
        if wantStrength {
            let table = ProTable.build(allRows, universe: india.title)
            table?.save()
            if pro.market {
                var state = await AnalysisEngine.niftyState(market: context.market)
                if state == nil, table != nil { state = ProMarketState(at: Date()) }
                if let table {
                    state?.breadth = table.breadth
                    state?.breadthCount = table.count
                    state?.breadthAt = table.at
                }
                scan.proMarket = state
                if let line = state?.line, !line.isEmpty { scan.regime = line }
            }
            if pro.shadow, !allowShorts, let shadow {
                let chartTop = HotScreener.applyRelativeStrength(allRows.filter { $0.direction == "long" })
                    .sorted { $0.codeScore > $1.codeScore }
                shadow.record(chart: Array(chartTop.prefix(ShadowTracker.picksPerRanking)),
                              strength: Array(ProRanking.ranked(allRows).prefix(ShadowTracker.picksPerRanking)),
                              universe: india.title)
            }
        }
        self.scan = scan

        // 1b. Free chart check of the trades you already have in this market (no AI).
        var holdingChecks: [HoldingCheck] = []
        for t in HotFilters.holdings(in: market, trades: trades) {
            if Task.isCancelled { return }
            let candles = (try? await context.market.candles(for: t.instrument, timeframe: .d1)) ?? []
            let row = await Task.detached(priority: .userInitiated) {
                HotScreener.row(t.instrument, candles: candles, allowShorts: true)
            }.value
            if let row { HotFilters.setBaselineIfMissing(t.id, row.codeScore) }
            let currency = t.instrument.currency
            holdingChecks.append(HotFilters.check(t, row: row, price: candles.last?.close, baseline: HotFilters.baseline(t.id),
                                                  trades: trades, capital: context.settings.capital[currency],
                                                  maxOpenRiskPercent: context.settings.maxOpenRiskPercent))
            try? await Task.sleep(for: market == .forexMetals || market == .usStocks ? .milliseconds(7_600) : .milliseconds(120))
        }
        scan.holdings = holdingChecks
        self.scan = scan
        guard !rows.isEmpty else { phase = .failed("No product had enough price history to screen."); return }

        // 2. AI shortlist from the top 15 (Fast tier). Falls back to the chart ranking, and says so.
        phase = .shortlisting
        var top = Array(rows.prefix(15))
        var rankingNote = "Chart ranking"
        if pro.ranking, market == .india, !allowShorts {
            // Pro: candidates are the strongest stocks over 12 months that are in an uptrend (long-only scans).
            let strong = ProRanking.ranked(allRows.filter { candidateIDs.contains($0.instrument.id) })
            scan.strengthTop = Array(strong.prefix(15))
            if strong.count >= 5 {
                top = Array(strong.prefix(15))
                scan.ranking = "strength"
                rankingNote = "12-month strength ranking"
            }
        }
        let byStrength = scan.ranking == "strength"
        var picks = top.prefix(n).map { HotPick(instrument: $0.instrument, direction: $0.direction, reason: rankingNote) }
        if let ref = context.settings.tierAssignments[.fast], let key = try? KeychainStore().get(ref.provider.keychainAccount) {
            let request = AIRequest(system: HotPrompts.system,
                                    user: HotPrompts.user(top, count: n, profile: profile, market: market, regime: scan.regime,
                                                          byStrength: byStrength),
                                    maxTokens: 1500, jsonSchema: HotPrompts.schema(symbols: top.map(\.instrument.symbol)))
            do {
                let response = try await ref.provider.chatClient.complete(request, model: ref.modelID, apiKey: key)
                scan.costUSD += Pricing.cost(response.usage, model: ref.modelID)
                let obj = try StageParser.extractObject(response.text)
                var chosen: [HotPick] = []
                for p in (obj["picks"] as? [[String: Any]]) ?? [] {
                    guard let sym = p["symbol"] as? String, let row = HotScreener.match(sym, in: top),
                          !chosen.contains(where: { $0.instrument.id == row.instrument.id }) else { continue }
                    chosen.append(HotPick(instrument: row.instrument, direction: row.direction, reason: (p["reason"] as? String) ?? ""))
                }
                if chosen.isEmpty {
                    scan.shortlistNote = "The AI shortlist named no product from the list — used the \(rankingNote.lowercased()) instead."
                } else {
                    for row in top where chosen.count < n && !chosen.contains(where: { $0.instrument.id == row.instrument.id }) {
                        chosen.append(HotPick(instrument: row.instrument, direction: row.direction, reason: rankingNote))
                    }
                    picks = Array(chosen.prefix(n))
                }
            } catch {
                scan.shortlistNote = "AI shortlist unavailable (\(error.localizedDescription)) — used the \(rankingNote.lowercased()) instead."
            }
        } else {
            scan.shortlistNote = "No Fast model or key — used the \(rankingNote.lowercased()) instead."
        }
        if pro.ranking, market == .india, !allowShorts, !byStrength {
            scan.shortlistNote = [scan.shortlistNote, "Pro ranking: fewer than 5 stocks are in a 12-month uptrend, so the chart ranking was used."]
                .compactMap { $0 }.joined(separator: " ")
        }
        scan.picks = Array(picks)
        self.scan = scan

        // 3. Quick check on every pick (stages 2, 6, 9 on the Fast model); only the strongest get the full analysis.
        for i in scan.picks.indices {
            if Task.isCancelled { return }
            phase = .quickCheck(index: i + 1, total: scan.picks.count, symbol: scan.picks[i].instrument.symbol)
            let q = await Self.quickCheck(scan.picks[i].instrument, profile: profile, context: context)
            scan.picks[i].quickScore = q.score
            scan.picks[i].quickNote = q.note
            scan.costUSD += q.cost
            self.scan = scan
        }
        let order = scan.picks.indices.sorted { a, b in
            func rank(_ p: HotPick) -> Double {
                guard let s = p.quickScore else { return -1_000 }
                let conviction = Double(p.direction == "short" ? 1_000 - s : s)
                return p.quickNote?.hasPrefix("Event") == true ? conviction - 2_000 : conviction
            }
            return rank(scan.picks[a]) > rank(scan.picks[b])
        }
        let fullSet = Set(order.prefix(fullCount))
        for i in scan.picks.indices where !fullSet.contains(i) { scan.picks[i].quickOnly = true }
        self.scan = scan

        // 4. Full 10-stage analysis on the strongest picks, one at a time.
        var analysed = 0
        for i in order where fullSet.contains(i) {
            if Task.isCancelled { return }
            analysed += 1
            phase = .analysing(index: analysed, total: fullSet.count, symbol: scan.picks[i].instrument.symbol)
            if let run = await analysis.runAndWait(instrument: scan.picks[i].instrument, profile: profile,
                                                    skip: context.settings.skippedStages(for: profile), context: context) {
                scan.picks[i].runID = run.id
                scan.picks[i].composite = run.composite
                scan.picks[i].verdict = run.verdict
                scan.picks[i].grade = run.grade
                scan.picks[i].lean = run.lean
                scan.picks[i].blocker = run.checks?.first { $0.blocking && !$0.passed }.map { "\($0.title): \($0.detail)" }
                    ?? run.vetoes.first
                scan.costUSD += run.totalCostUSD
            } else {
                if case .failed(let message) = analysis.phase { scan.picks[i].error = message }
                else { scan.picks[i].error = "The analysis did not finish." }
                scan.costUSD += analysis.runningCost
            }
            self.scan = scan
        }
        scan.finishedAt = Date()
        self.scan = scan
        store.save(scan)
        phase = .done
    }
}

extension HotTradesEngine {
    /// Stages 2 (events), 6 (daily chart) and 9 (today + 1 week) on the Fast model, scored with the profile's
    /// own weights over just those stages. A filter for which picks deserve the full analysis — not a verdict.
    static func quickCheck(_ instrument: Instrument, profile: HoldingProfile,
                           context: AnalysisEngine.Context) async -> (score: Int?, note: String, cost: Double) {
        guard let fast = context.settings.tierAssignments[.fast] else { return (nil, "No Fast model selected", 0) }
        var packs: [Timeframe: String] = [:]
        var ids = Set<String>()
        var last: Double?
        // Pro mode → Stage facts: the same extra facts, completed bars and middle-of-three runs as the full analysis.
        let pro = context.settings.pro
        let proState = pro.stages ? await AnalysisEngine.proMarket(for: instrument, pro: pro, market: context.market) : nil
        for tf in [Timeframe.d1, .h1, .m15] {
            guard let candles = try? await context.market.candles(for: instrument, timeframe: tf) else { continue }
            if tf == .d1 { last = candles.last?.close }
            let pack: ProPack? = pro.stages ? AnalysisEngine.proPack(candles, timeframe: tf, instrument: instrument, market: proState) : nil
            if let snap = await Task.detached(priority: .userInitiated, operation: { FeatureEngine.snapshot(candles, timeframe: tf, pro: pack) }).value {
                packs[tf] = FeatureEngine.featurePackJSON(snap, instrument: instrument)
                ids.formUnion(snap.features.map(\.id))
            }
        }
        guard !packs.isEmpty else { return (nil, "No price data for a quick check", 0) }
        var results: [StageResult] = []
        var cost = 0.0
        for id in quickStages {
            let spec = pro.stages ? ProStages.spec(id, profile: profile) : StageSpec.spec(id)
            let prompt = Prompts.user(spec: spec, instrument: instrument, profile: profile, lastPrice: last,
                                      packs: packs, priorStages: [], today: Date())
            let runs = pro.stages && ProStages.medianStages.contains(id) ? ProStages.medianRuns : 1
            let r = await AnalysisEngine.runStage(spec, prompt: prompt, ref: fast, repairRef: fast, featureIDs: ids, runs: runs)
            cost += r.costUSD
            results.append(r)
        }
        let done = results.filter { $0.status == .done }
        guard !done.isEmpty else { return (nil, results.first?.summary ?? "Quick check failed", cost) }
        let all = results + StageSpec.all.filter { !quickStages.contains($0.id) }.map { StageResult.skipped($0.id, name: $0.name) }
        let score = Scoring.composite(all, profile: profile).value
        if let days = results.first(where: { $0.stage == 2 && $0.status == .done })?.extra["next_major_event_days"].flatMap(Int.init),
           days >= 0, days <= min(profile.maxHoldingDays, 14) {
            return (score, "Event in \(days) day\(days == 1 ? "" : "s") — quick score \(score)", cost)
        }
        return (score, "Quick score \(score) from events, daily chart and the next week", cost)
    }
}

nonisolated enum HotPrompts {
    static let system = "You shortlist trade candidates for a deeper analysis, using only the computed chart summaries given. Output only JSON."

    static func user(_ rows: [ScreenRow], count: Int, profile: HoldingProfile, market: HotMarket, regime: String?,
                     byStrength: Bool = false) -> String {
        let classic = """
        Pick the \(count) best candidates for a full 10-stage analysis. Prefer clean trends or setups with room to the next level, \
        a direction that fits the market context (or clear relative strength for longs / weakness for shorts), and moves that are \
        not stretched far from the 20-day average. Avoid erratic charts and one-candle spikes. Use each symbol exactly as written. \
        Each reason under 20 words.
        """
        // Pro ranking: the list is already the strongest 15 over twelve months, all in an uptrend.
        let strength = """
        Pick the \(count) best candidates for a full 10-stage analysis. The list is ranked by 12-month strength (the last month \
        skipped; "12m" below), and every stock on it is in an uptrend: in tests on this market that strength said more about \
        the next weeks than the short-term chart score did. Prefer the stronger names; pass over one only when its chart is \
        clearly stretched far above the 20-day average or erratic. A strong stock in an orderly pullback is a good candidate. \
        Use each symbol exactly as written. Each reason under 20 words.
        """
        let instructions = byStrength ? strength : classic
        var lines: [String] = []
        lines.append("Holding profile: \(profile.title) (\(profile.subtitle)). Market: \(market.title).")
        lines.append("Market context: \(regime ?? "not available")")
        lines.append("")
        lines.append(instructions)
        lines.append("")
        lines.append("Candidates (direction from the chart screen; RS = 20-day return minus the list's median, in points):")
        for r in rows {
            let rs = r.relativeStrength.map { String(format: "%+.1f", $0) } ?? "n/a"
            let m12 = byStrength ? (r.strength.map { String(format: " · 12m %+.0f%%", $0.mom12) } ?? "") : ""
            lines.append("- \(r.instrument.symbol) [\(r.direction) · score \(Int(r.codeScore.rounded())) · RS \(rs)\(m12)] \(r.trend ?? "") · \(r.summary)")
        }
        return lines.joined(separator: "\n")
    }

    private static func symbolSchema(_ symbols: [String]) -> JSONValue {
        var fields: [(String, JSONValue)] = [("type", JSONValue.string("string"))]
        if !symbols.isEmpty { fields.append(("enum", JSONValue.array(symbols.map { JSONValue.string($0) }))) }
        return JSONValue.object(fields)
    }

    /// Structured-output schema; `enum` makes the model copy a symbol exactly from the list.
    static func schema(symbols: [String]) -> JSONValue {
        .object([
            ("type", .string("object")),
            ("properties", .object([
                ("picks", .object([("type", .string("array")), ("items", .object([
                    ("type", .string("object")),
                    ("properties", .object([
                        ("symbol", symbolSchema(symbols)),
                        ("reason", .object([("type", .string("string"))])),
                    ])),
                    ("required", .array([.string("symbol"), .string("reason")])),
                    ("additionalProperties", .bool(false)),
                ]))])),
            ])),
            ("required", .array([.string("picks")])),
            ("additionalProperties", .bool(false)),
        ])
    }
}

@Observable
final class HotScanStore {
    private(set) var scans: [HotScan] = []

    private static var dir: URL {
        let d = URL.applicationSupportDirectory.appending(path: "hot", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)) ?? []
        scans = files.compactMap { try? decoder.decode(HotScan.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    func save(_ scan: HotScan) {
        scans.removeAll { $0.id == scan.id }
        scans.insert(scan, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(scan) {
            try? data.write(to: Self.dir.appending(path: "\(scan.id.uuidString).json"), options: [.atomic, .completeFileProtection])
        }
    }
}
