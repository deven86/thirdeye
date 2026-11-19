import Foundation
import Observation

/// Today's change of one product against the previous close.
nonisolated struct DayChange: Codable, Hashable, Sendable {
    var price: Double
    var previousClose: Double
    var volume: Double?
    var percent: Double { previousClose > 0 ? (price / previousClose - 1) * 100 : 0 }
}

/// One of the day's top gainers, with the AI's reason (from a web search) when it could find one.
nonisolated struct TopMover: Codable, Hashable, Sendable, Identifiable {
    var id: String { symbol }
    var symbol: String
    var name: String
    var instrumentID: String
    var price: Double
    var previousClose: Double
    var percent: Double
    var reason: String?
    /// news · results · sector · broker · block deal · no clear news …
    var category: String?
    var sources: [AISource] = []
}

/// One trading day's top 3 (NIFTY 200), kept for good and exportable.
nonisolated struct TopMoversDay: Codable, Hashable, Sendable, Identifiable {
    var id: String { day }
    var day: String            // IST yyyy-MM-dd
    var at: Date
    var universe: String
    var scanned: Int
    var movers: [TopMover]
    var costUSD: Double = 0
    var aiNote: String?
}

nonisolated enum TopMoversLogic {
    /// The biggest gainers among products with a sensible previous close.
    static func top(_ changes: [String: DayChange], instruments: [Instrument], count: Int = 3) -> [TopMover] {
        instruments.compactMap { i -> TopMover? in
            guard let c = changes[i.providerKey], c.previousClose > 0 else { return nil }
            return TopMover(symbol: i.symbol, name: i.name, instrumentID: i.id, price: c.price, previousClose: c.previousClose, percent: c.percent)
        }
        .sorted { $0.percent > $1.percent }
        .prefix(count).map { $0 }
    }

    static let system = """
    You are a markets researcher for an Indian retail investor. For each NSE stock given, find out why it rose \
    today, using web search (news, results, orders, block deals, brokerage upgrades, sector moves, index changes). \
    Be factual and short. If you find no specific reason, say "No clear news found" and name the likely driver \
    only as a possibility (e.g. sector move), clearly marked. Never invent news, numbers or quotes.
    Answer with one JSON object only: {"movers":[{"symbol":"…","reason":"one or two sentences","category":"results|order|news|broker|sector|block deal|index|no clear news"}]}
    """

    static func user(_ movers: [TopMover], day: String) -> String {
        var lines = ["Date: \(day) (India). Today's top gainers in the NIFTY 200:"]
        for m in movers {
            lines.append("- \(m.symbol) (\(m.name)): \(String(format: "%+.2f", m.percent))% to \(FeatureEngine.plain(m.price)), previous close \(FeatureEngine.plain(m.previousClose))")
        }
        lines.append("Why did each of them rise today?")
        return lines.joined(separator: "\n")
    }

    static func csv(_ days: [TopMoversDay]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        var rows = ["date,rank,symbol,name,change_percent,price,previous_close,category,reason,sources"]
        for d in days.sorted(by: { $0.day < $1.day }) {
            for (n, m) in d.movers.enumerated() {
                rows.append([d.day, "\(n + 1)", m.symbol, q(m.name), String(format: "%.2f", m.percent),
                             String(format: "%.2f", m.price), String(format: "%.2f", m.previousClose),
                             q(m.category ?? ""), q(m.reason ?? ""), q(m.sources.map(\.url).joined(separator: " "))]
                    .joined(separator: ","))
            }
        }
        return rows.joined(separator: "\n") + "\n"
    }
}

/// Runs the end-of-day scan once per trading day (after 15:40 IST, while the app is open) and keeps the history.
@Observable
final class TopMoversStore {
    private(set) var days: [TopMoversDay] = []
    private(set) var running = false
    private(set) var error: String?

    static var fileURL: URL {
        let dir = URL.applicationSupportDirectory.appending(path: "movers", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "days.json")
    }

    init() {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        days = (try? Data(contentsOf: Self.fileURL)).flatMap { try? d.decode([TopMoversDay].self, from: $0) } ?? []
    }

    var latest: TopMoversDay? { days.first }

    /// Weekdays after 15:40 IST, once per day.
    func isDue(now: Date = Date()) -> Bool {
        let c = MarketClock.ist.dateComponents([.weekday, .hour, .minute], from: now)
        guard c.weekday != 1, c.weekday != 7, (c.hour ?? 0) * 60 + (c.minute ?? 0) >= 15 * 60 + 40 else { return false }
        return latest?.day != DashboardStore.today(now)
    }

    func runDue(market: MarketStore, settings: AppSettings) async {
        guard settings.topMovers, isDue(), market.upstoxLoggedIn else { return }
        await run(market: market, settings: settings)
    }

    func run(market: MarketStore, settings: AppSettings) async {
        guard !running else { return }
        running = true
        error = nil
        defer { running = false }
        await market.loadUniverse()
        let universe = IndiaUniverse.nifty200
        var instruments: [Instrument] = []
        for sym in universe.symbols {
            if let i = market.index.search(sym, filter: .indiaStocks, limit: 5)
                .first(where: { $0.symbol.caseInsensitiveCompare(sym) == .orderedSame && $0.exchange == "NSE" }) {
                instruments.append(i)
            }
        }
        guard !instruments.isEmpty else { error = "The instrument list is not loaded yet. Open Markets once, then try again."; return }
        let changes: [String: DayChange]
        do { changes = try await market.dayChanges(instruments) } catch { self.error = error.localizedDescription; return }
        var movers = TopMoversLogic.top(changes, instruments: instruments)
        guard !movers.isEmpty else { error = "No prices came back for today."; return }
        let today = DashboardStore.today()
        var day = TopMoversDay(day: today, at: Date(), universe: universe.title, scanned: changes.count, movers: movers)

        if !settings.topMoversAI {
            day.aiNote = "AI reasons are off (Top movers → \"Explain with AI\"), so this list cost nothing."
        } else if let ref = settings.tierAssignments[.balanced] ?? settings.tierAssignments[.fast],
           let key = try? KeychainStore().get(ref.provider.keychainAccount) {
            let request = AIRequest(system: TopMoversLogic.system, user: TopMoversLogic.user(movers, day: today), maxTokens: 1500,
                                    webSearch: true, maxSearches: 4)
            do {
                let response = try await ref.provider.chatClient.complete(request, model: ref.modelID, apiKey: key)
                day.costUSD = Pricing.cost(response.usage, model: ref.modelID)
                let obj = try StageParser.extractObject(response.text)
                for item in (obj["movers"] as? [[String: Any]]) ?? [] {
                    guard let sym = item["symbol"] as? String,
                          let n = movers.firstIndex(where: { $0.symbol.caseInsensitiveCompare(sym) == .orderedSame }) else { continue }
                    movers[n].reason = item["reason"] as? String
                    movers[n].category = item["category"] as? String
                    // Only pages the search really returned, and only those that name the company.
                    movers[n].sources = Array(response.searchedSources.filter {
                        ($0.title + $0.url).localizedCaseInsensitiveContains(movers[n].symbol)
                            || ($0.title).localizedCaseInsensitiveContains(movers[n].name.split(separator: " ").first.map(String.init) ?? movers[n].symbol)
                    }.prefix(3))
                }
                if !response.searchAvailable { day.aiNote = "This model could not search the web, so the reasons may be general." }
            } catch {
                day.aiNote = "AI reasons unavailable: \(error.localizedDescription)"
            }
        } else {
            day.aiNote = "No AI model chosen (Settings → Model tiers), so there are no reasons."
        }
        day.movers = movers
        days.removeAll { $0.day == today }
        days.insert(day, at: 0)
        save()
    }

    /// The whole history as a CSV file for the share sheet.
    func exportURL() -> URL? {
        let url = URL.temporaryDirectory.appending(path: "ThirdEye-top-movers.csv")
        do {
            try TopMoversLogic.csv(days).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    private func save() {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        if let data = try? e.encode(days) { try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtection]) }
    }
}
