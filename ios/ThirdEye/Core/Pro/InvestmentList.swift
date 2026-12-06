import Foundation
import Observation

/// One stock on the monthly investment list (Pro mode → Investment list).
nonisolated struct InvestmentEntry: Codable, Hashable, Sendable, Identifiable {
    var id: String { instrument.id }
    var instrument: Instrument
    var rank: Int
    var price: Double
    /// 12-month return with the last month skipped, %.
    var mom12: Double
    var mom6: Double?
    /// How far below its 52-week high it was, % (0 = at the high).
    var belowHigh: Double?
    var sector: String?
    // Fundamentals check: one AI call for this stock, only when you ask for it.
    var fundamentals: [String: String]? = nil
    var fundamentalsNote: String? = nil
    var fundamentalsScore: Int? = nil
    var fundamentalsAt: Date? = nil
    var fundamentalsCost: Double? = nil
    var fundamentalsSearched: Bool? = nil
    var sources: [StageSourceRef]? = nil
}

/// The strongest stocks of the list on one day. Built in code from daily prices — no AI.
nonisolated struct InvestmentList: Codable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var at: Date
    var universe: String
    var screened: Int
    var inUptrend: Int
    var niftyClose: Double?
    var entries: [InvestmentEntry]
    /// Rank of every stock in an uptrend on the day (product key → 1, 2, 3 …), for the Hold/Sell rule.
    var ranks: [String: Int]? = nil
    /// Every stock that was screened (product key → symbol): a holding outside this set is not judged.
    var scanned: [String: String]? = nil
}

/// What the monthly rule says about one stock.
nonisolated struct InvestmentAdvice: Hashable, Sendable {
    nonisolated enum Action: String, Sendable {
        /// On the list, you don't hold it, and there is room.
        case buy
        /// On the list, but your 15 places are taken by stocks that still qualify.
        case full
        /// You hold it and it is still among the strongest 20 in an uptrend.
        case hold
        /// You hold it and it fell out of the strongest 20 or out of its uptrend.
        case sell
        /// You hold it, it was in the strongest 20 when the list was made, and it left its uptrend since: decide at the review.
        case watch
        /// You hold it as a swing trade: its own plan decides, not this list.
        case swing
        /// You hold it but it is not in the scanned list (NIFTY 200), so the rule says nothing.
        case outside
    }
    var action: Action
    var reason: String
}

/// One line of this month's changes: a SELL, the BUY its money goes into, or both.
nonisolated struct InvestmentSwap: Hashable, Sendable, Identifiable {
    var id: String { "\(sell ?? "-")>\(buy ?? "-")" }
    var sell: String?
    var sellReason: String?
    var buy: String?
    var buyRank: Int?
    /// The BUY's price when the list was made.
    var buyPrice: Double?
    /// What you paid for the shares being sold, when Third Eye tracks them: about what the sale frees.
    var money: Double?
    /// Whole shares of the BUY that money pays for at the list's price.
    var units: Double? {
        guard let money, let buyPrice, buyPrice > 0 else { return nil }
        let u = (money / buyPrice).rounded(.down)
        return u >= 1 ? u : nil
    }
}

nonisolated struct InvestmentChanges: Hashable, Sendable {
    var swaps: [InvestmentSwap]
    var hold: [String]
    var watch: [String]
    var sells: Int
    var buys: Int
    var nothingToDo: Bool { sells == 0 && buys == 0 }
}

/// How a list has done since it was made (equal amounts in every stock), next to NIFTY 50.
nonisolated struct InvestmentReturn: Hashable, Sendable {
    var at: Date
    var listPct: Double
    var niftyPct: Double?
    var counted: Int
    var byStock: [String: Double]
}

nonisolated enum InvestmentBuilder {
    static let size = 15
    /// Fundamentals older than this are checked again rather than carried over to a new list.
    static let fundamentalsMaxAgeDays = 45.0

    /// The `size` strongest stocks over twelve months among those in an uptrend. `rows` must be every screened
    /// stock (with strength), not only the rising ones.
    static func build(_ rows: [ScreenRow], universe: String, niftyClose: Double?, previous: InvestmentList? = nil,
                      now: Date = Date()) -> InvestmentList? {
        let ranked = ProRanking.ranked(rows)
        var entries: [InvestmentEntry] = []
        for row in ranked {
            guard entries.count < size, let s = row.strength, let price = row.price, price > 0 else { continue }
            var e = InvestmentEntry(instrument: row.instrument, rank: entries.count + 1, price: price, mom12: s.mom12, mom6: s.mom6,
                                    belowHigh: s.belowHigh, sector: HotFilters.sector(row.instrument))
            // A recent fundamentals check of the same stock is kept rather than paid for again.
            if let old = previous?.entries.first(where: { $0.instrument.id == row.instrument.id }), let at = old.fundamentalsAt,
               now.timeIntervalSince(at) < fundamentalsMaxAgeDays * 86_400 {
                e.fundamentals = old.fundamentals
                e.fundamentalsNote = old.fundamentalsNote
                e.fundamentalsScore = old.fundamentalsScore
                e.fundamentalsAt = old.fundamentalsAt
                e.fundamentalsCost = old.fundamentalsCost
                e.fundamentalsSearched = old.fundamentalsSearched
                e.sources = old.sources
            }
            entries.append(e)
        }
        guard !entries.isEmpty else { return nil }
        var ranks: [String: Int] = [:]
        for (i, row) in ranked.enumerated() where row.strength != nil {
            ranks[UpstoxReconciler.productKey(row.instrument.id)] = i + 1
        }
        var scanned: [String: String] = [:]
        for row in rows { scanned[UpstoxReconciler.productKey(row.instrument.id)] = row.instrument.symbol }
        return InvestmentList(at: now, universe: universe, screened: rows.count, inUptrend: ranked.count,
                              niftyClose: niftyClose, entries: entries, ranks: ranks, scanned: scanned)
    }

    /// Keep a stock you hold while it stays among this many strongest (and in its uptrend). Tested on NIFTY 200,
    /// 2012–2026: keeping to the top 20 earned about the same as selling everything that left the top 15, with a
    /// quarter fewer trades and a smaller worst fall; keeping to the top 30 earned about 2 points a year less.
    static let keepRank = 20

    /// The list's word on one stock you hold as an investment. `lostUptrend`: holdings the daily check found out of
    /// their uptrend. One that was in the top 20 when the list was made is WATCH until the next review (0.29.0): in
    /// the 2012–2026 test, selling at once made 32.8 % a year against 37.2 % for waiting for the review.
    static func verdict(_ list: InvestmentList, key: String, lostUptrend: Set<String> = []) -> InvestmentAdvice {
        let ranks = list.ranks ?? [:]
        if let r = ranks[key], r <= keepRank {
            if lostUptrend.contains(key) {
                return .init(action: .watch, reason: "Left its uptrend at the daily check after this list was made. Keep it until the monthly review and sell it then if it is still out of its uptrend. In the 15-year test, selling at once cost about 4 points a year.")
            }
            return .init(action: .hold, reason: "Number \(r) by 12-month strength and still in its uptrend — keep it (the rule keeps anything in the top \(keepRank)).")
        }
        if let r = ranks[key] {
            return .init(action: .sell, reason: "Dropped to number \(r) by 12-month strength — outside the top \(keepRank). Sell this month and use the money for a BUY.")
        }
        if (list.scanned ?? [:])[key] != nil {
            return .init(action: .sell, reason: "No longer in an uptrend (below its 200-day average, or the 50-day below the 200-day). Sell this month.")
        }
        if lostUptrend.contains(key) {
            return .init(action: .watch, reason: "Not in \(list.universe), and out of its uptrend at the daily check. The list says nothing about it; decide at the monthly review.")
        }
        return .init(action: .outside, reason: "Not in \(list.universe), so the list says nothing about it. Judge it with a full analysis.")
    }

    /// The monthly rule. `held`: product key → symbol of the shares you own. `swing`: product keys of stocks you
    /// hold as an open swing trade in Third Eye (their own plan decides). Returns advice for every list entry
    /// (by instrument id) and for every holding that is not on the list (by product key).
    /// A place is taken by every HOLD and WATCH, and by a swing trade in a top-20 stock (so the list does not
    /// tell you to buy a 16th stock beside it).
    static func advice(_ list: InvestmentList, held: [String: String], swing: Set<String>, lostUptrend: Set<String> = [])
        -> (entries: [String: InvestmentAdvice], holdings: [(key: String, symbol: String, advice: InvestmentAdvice)]) {
        let ranks = list.ranks ?? [:]
        var holdingsOut: [(key: String, symbol: String, advice: InvestmentAdvice)] = []
        var kept = 0
        var heldAdvice: [String: InvestmentAdvice] = [:]
        for (key, symbol) in held.sorted(by: { (ranks[$0.key] ?? .max, $0.value) < (ranks[$1.key] ?? .max, $1.value) }) {
            let a: InvestmentAdvice
            if swing.contains(key) {
                if let r = ranks[key], r <= keepRank {
                    kept += 1
                    a = .init(action: .swing, reason: "An open swing trade in Third Eye — its own stop, target and time limit decide. It is number \(r) on the list, so it takes one of your \(size) places. To hold it by the list's rule instead, open the trade and choose Hold as an investment.")
                } else {
                    a = .init(action: .swing, reason: "An open swing trade in Third Eye — follow its own stop, target and time limit.")
                }
            } else {
                a = verdict(list, key: key, lostUptrend: lostUptrend)
                if a.action == .hold || a.action == .watch { kept += 1 }
            }
            heldAdvice[key] = a
            holdingsOut.append((key, symbol, a))
        }
        var entries: [String: InvestmentAdvice] = [:]
        var slots = max(size - kept, 0)
        for e in list.entries.sorted(by: { $0.rank < $1.rank }) {
            let key = UpstoxReconciler.productKey(e.instrument.id)
            if let a = heldAdvice[key] {
                entries[e.instrument.id] = a
            } else if slots > 0 {
                slots -= 1
                entries[e.instrument.id] = .init(action: .buy, reason: "Number \(e.rank) on this month's list and you don't hold it.")
            } else {
                entries[e.instrument.id] = .init(action: .full, reason: "Your \(size) places are taken by stocks that still qualify. Buy it only after one of them is sold.")
            }
        }
        let listKeys = Set(list.entries.map { UpstoxReconciler.productKey($0.instrument.id) })
        return (entries, holdingsOut.filter { !listKeys.contains($0.key) })
    }

    /// This month's changes as pairs: each SELL beside the BUY its money goes into, strongest BUY first; then the
    /// sells and buys left over, and what is simply held. `invested`: product key → what you paid for the shares you
    /// hold (from Trades), to size the BUY.
    static func changes(_ list: InvestmentList,
                        advice: (entries: [String: InvestmentAdvice], holdings: [(key: String, symbol: String, advice: InvestmentAdvice)]),
                        invested: [String: Double] = [:]) -> InvestmentChanges {
        var sells: [(key: String, symbol: String, reason: String)] = []
        var hold: [String] = [], watch: [String] = []
        func take(_ key: String, _ symbol: String, _ a: InvestmentAdvice) {
            switch a.action {
            case .sell: sells.append((key, symbol, a.reason))
            case .hold: hold.append(symbol)
            case .watch: watch.append(symbol)
            case .buy, .full, .swing, .outside: break
            }
        }
        var buys: [InvestmentEntry] = []
        for e in list.entries.sorted(by: { $0.rank < $1.rank }) {
            guard let a = advice.entries[e.instrument.id] else { continue }
            if a.action == .buy { buys.append(e) } else { take(UpstoxReconciler.productKey(e.instrument.id), e.instrument.symbol, a) }
        }
        for h in advice.holdings { take(h.key, h.symbol, h.advice) }
        sells.sort { $0.symbol < $1.symbol }
        var swaps: [InvestmentSwap] = []
        for n in 0..<max(sells.count, buys.count) {
            let s = n < sells.count ? sells[n] : nil
            let b = n < buys.count ? buys[n] : nil
            swaps.append(InvestmentSwap(sell: s?.symbol, sellReason: s?.reason, buy: b?.instrument.symbol, buyRank: b?.rank,
                                        buyPrice: b?.price, money: s.flatMap { invested[$0.key] }))
        }
        return InvestmentChanges(swaps: swaps, hold: hold.sorted(), watch: watch.sorted(), sells: sells.count, buys: buys.count)
    }

    /// Equal amounts in every stock, from the list's prices to `prices` (instrument id → price now).
    static func performance(_ list: InvestmentList, prices: [String: Double], niftyNow: Double?, now: Date = Date()) -> InvestmentReturn? {
        var byStock: [String: Double] = [:]
        for e in list.entries where e.price > 0 {
            if let p = prices[e.instrument.id], p > 0 { byStock[e.instrument.id] = (p / e.price - 1) * 100 }
        }
        guard !byStock.isEmpty else { return nil }
        let average = byStock.values.reduce(0, +) / Double(byStock.count)
        var nifty: Double?
        if let start = list.niftyClose, start > 0, let niftyNow, niftyNow > 0 { nifty = (niftyNow / start - 1) * 100 }
        return InvestmentReturn(at: now, listPct: average, niftyPct: nifty, counted: byStock.count, byStock: byStock)
    }

    /// A new list is due when there is none yet or the latest is from an earlier month.
    static func isDue(_ latest: InvestmentList?, now: Date = Date()) -> Bool {
        guard let latest else { return true }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        return !cal.isDate(latest.at, equalTo: now, toGranularity: .month)
    }
}

/// Builds, keeps and updates the investment lists.
@Observable
final class InvestmentStore {
    enum Phase: Equatable {
        case idle
        case screening(done: Int, total: Int)
        case failed(String)
    }

    private(set) var lists: [InvestmentList] = []
    private(set) var phase: Phase = .idle
    private(set) var returns: [UUID: InvestmentReturn] = [:]
    private(set) var checking: Set<String> = []
    private(set) var errors: [String: String] = [:]
    private(set) var updatingReturns = false
    private var task: Task<Void, Never>?

    static let keepLists = 24

    private static var fileURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "pro", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "investments.json")
    }

    init() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? decoder.decode([InvestmentList].self, from: data) {
            lists = saved.sorted { $0.at > $1.at }
        }
    }

    var latest: InvestmentList? { lists.first }

    var isBuilding: Bool {
        if case .screening = phase { return true }
        return false
    }

    /// Rough cost of one fundamentals check (Balanced model, up to three searches).
    static func fundamentalsEstimate(settings: AppSettings) -> Double {
        guard let model = settings.tierAssignments[.balanced]?.modelID else { return 0 }
        return Pricing.cost(AIUsage(inputTokens: 3_000 + 12_000 * 3, outputTokens: 1_500, webSearches: 3), model: model)
    }

    func build(universe: IndiaUniverse, market: MarketStore) {
        guard !isBuilding else { return }
        task = Task { await run(universe: universe, market: market) }
    }

    func cancel() {
        task?.cancel()
        phase = .idle
    }

    private func run(universe: IndiaUniverse, market: MarketStore) async {
        phase = .screening(done: 0, total: universe.symbols.count)
        await market.loadUniverse()
        var instruments: [Instrument] = []
        for sym in universe.symbols {
            if let i = market.index.search(sym, filter: .indiaStocks, limit: 5)
                .first(where: { $0.symbol.caseInsensitiveCompare(sym) == .orderedSame && $0.exchange == "NSE" }) {
                instruments.append(i)
            }
        }
        guard !instruments.isEmpty else {
            phase = .failed("The instrument list is not loaded yet. Open Markets once, then try again.")
            return
        }
        var rows: [ScreenRow] = []
        for (n, instrument) in instruments.enumerated() {
            if Task.isCancelled { return }
            phase = .screening(done: n, total: instruments.count)
            do {
                let candles = try await market.candles(for: instrument, timeframe: .d1)
                if let row = await Task.detached(priority: .userInitiated, operation: {
                    HotScreener.row(instrument, candles: candles, allowShorts: true, pro: true)
                }).value { rows.append(row) }
            } catch MarketDataError.loginRequired {
                phase = .failed(MarketDataError.loginRequired.localizedDescription)
                return
            } catch MarketDataError.notConfigured(let what) {
                phase = .failed(MarketDataError.notConfigured(what).localizedDescription)
                return
            } catch {
                continue
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        if Task.isCancelled { return }
        let nifty = (try? await market.candles(for: ProMarketState.nifty, timeframe: .d1))?.last?.close
        guard let list = InvestmentBuilder.build(rows, universe: universe.title, niftyClose: nifty, previous: latest) else {
            phase = .failed("No stock on the list is in an uptrend with twelve months of history right now.")
            return
        }
        // The same cross-section also refreshes the strength table the stage facts read.
        ProTable.build(rows, universe: universe.title)?.save()
        // One list per month: a rebuild in the same month replaces that month's list.
        if let current = latest, !InvestmentBuilder.isDue(current, now: list.at) { lists.removeFirst() }
        lists.insert(list, at: 0)
        lists = Array(lists.prefix(Self.keepLists))
        save()
        phase = .idle
    }

    /// Prices now for the list's stocks and NIFTY (one quote each).
    func refreshReturns(_ list: InvestmentList, market: MarketStore) async {
        guard !updatingReturns else { return }
        updatingReturns = true
        defer { updatingReturns = false }
        var prices: [String: Double] = [:]
        for e in list.entries {
            if let p = try? await market.lastPrice(e.instrument) { prices[e.instrument.id] = p }
        }
        var niftyNow = try? await market.lastPrice(ProMarketState.nifty)
        if niftyNow == nil { niftyNow = (try? await market.candles(for: ProMarketState.nifty, timeframe: .d1))?.last?.close }
        if let r = InvestmentBuilder.performance(list, prices: prices, niftyNow: niftyNow) { returns[list.id] = r }
    }

    /// One AI call (leadership stage with the fundamentals fields, Long-term profile) for one stock of a list.
    func checkFundamentals(listID: UUID, instrumentID: String, settings: AppSettings) async {
        guard !checking.contains(instrumentID),
              let entry = lists.first(where: { $0.id == listID })?.entries.first(where: { $0.instrument.id == instrumentID }) else { return }
        guard let ref = settings.tierAssignments[.balanced] else {
            errors[instrumentID] = "Choose a Balanced model in Settings → Model Tiers."
            return
        }
        checking.insert(instrumentID)
        defer { checking.remove(instrumentID) }
        errors[instrumentID] = nil
        let spec = ProStages.spec(3, profile: .longTerm)
        let prompt = Prompts.user(spec: spec, instrument: entry.instrument, profile: .longTerm, lastPrice: entry.price,
                                  packs: [:], priorStages: [], today: Date())
        let result = await AnalysisEngine.runStage(spec, prompt: prompt, ref: ref, repairRef: settings.tierAssignments[.fast], featureIDs: [])
        guard result.status == .done else {
            errors[instrumentID] = result.summary
            return
        }
        guard let l = lists.firstIndex(where: { $0.id == listID }),
              let e = lists[l].entries.firstIndex(where: { $0.instrument.id == instrumentID }) else { return }
        lists[l].entries[e].fundamentals = result.extra.filter { $0.key.hasPrefix(Fundamentals.prefix) }
        lists[l].entries[e].fundamentalsNote = result.summary
        lists[l].entries[e].fundamentalsScore = result.score
        lists[l].entries[e].fundamentalsAt = Date()
        lists[l].entries[e].fundamentalsCost = result.costUSD
        lists[l].entries[e].fundamentalsSearched = result.usedWebSearch
        lists[l].entries[e].sources = Array(result.sources.prefix(4))
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(lists) {
            try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection])
        }
    }
}
