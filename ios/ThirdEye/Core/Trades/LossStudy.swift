import Foundation
import Observation

/// What a closed losing trade teaches. Facts are computed in code; the AI (Balanced model, web search on Claude)
/// reads them with the original analysis and names one root cause and up to three lessons. Saved on the trade and
/// in the downloadable learning note. Nothing here changes how analyses or trades work.
nonisolated struct PostMortem: Codable, Hashable, Sendable {
    nonisolated struct Facts: Codable, Hashable, Sendable {
        var resultR: Double?
        var resultMoney: Double
        var daysHeld: Int
        var entryInZone: Bool?
        var enteredInFirst30Min: Bool?
        var exitKind: String              // stop, target, early, time, mixed
        var bestR: Double?                // best move in the trade's favour while open (MFE), in R
        var worstR: Double?               // worst move against it (MAE), in R
        var afterExitR: Double?           // where price went in the 10 bars after the exit, in R from the exit
        var stopThenRecovered: Bool?      // stopped out, then price reached TP1 within 10 bars
        var marketMovePct: Double?        // NIFTY over the holding period (India)
        var watchWarnings: [String]       // trade-watch statuses before the exit
        var analysisScore: Int?
        var analysisGrade: String?
        var failedChecks: [String]
        var weakStages: [String]          // stages that disagreed with the verdict
        var stopMoves: String?            // initial → final stop
    }

    var at: Date
    var facts: Facts
    var rootCause: String                 // one of PostMortem.causes
    var summary: String
    var contributing: [String]
    var evidence: [String]
    var lessons: [String]
    var avoidable: Bool?
    var wouldHaveHelped: [String]
    var sources: [StageSourceRef]
    var model: String
    var costUSD: Double

    static let causes = ["thesis_wrong", "entry_timing", "stop_too_tight", "late_exit", "news_or_event",
                         "market_wide_move", "sector_move", "execution_or_rule_break", "position_sizing", "normal_variance"]

    static func title(_ cause: String) -> String {
        switch cause {
        case "thesis_wrong": "The reasons for the trade were wrong"
        case "entry_timing": "Entry timing"
        case "stop_too_tight": "Stop too tight"
        case "late_exit": "Exit too late (warnings ignored)"
        case "news_or_event": "News or an event"
        case "market_wide_move": "Whole market fell"
        case "sector_move": "Sector moved against it"
        case "execution_or_rule_break": "Execution / a rule broken"
        case "position_sizing": "Position size"
        default: "Normal variance (a good trade that lost)"
        }
    }
}

extension Trade {
    /// Closed with a loss after costs.
    nonisolated var isLoss: Bool { status == .closed && TradeMath.summary(self, lastPrice: nil).realized < 0 }
}

@Observable
final class LossStudy {
    private(set) var running: Set<UUID> = []
    private(set) var errors: [UUID: String] = [:]
    static let maxPerDay = 3
    private static let logKey = "lossStudy.log"

    private var studiedToday: Int {
        ((UserDefaults.standard.array(forKey: Self.logKey) as? [Double]) ?? [])
            .filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0)) }.count
    }

    /// Studies closed losing trades (last 30 days) that have no post-mortem yet — a few a day, app open only.
    func checkDue(trades: TradeStore, market: MarketStore, analyses: AnalysisStore, settings: AppSettings) async {
        let due = trades.trades.filter { t in
            t.isLoss && !t.isInvestment && t.postMortem == nil && errors[t.id] == nil
                && (t.closedAt.map { Date().timeIntervalSince($0) < 30 * 86_400 } ?? false)
        }
        for t in due.prefix(1) where studiedToday < Self.maxPerDay {
            await study(t.id, trades: trades, market: market, analyses: analyses, settings: settings)
        }
    }

    func study(_ id: UUID, trades: TradeStore, market: MarketStore, analyses: AnalysisStore, settings: AppSettings) async {
        guard !running.contains(id), let t = trades.trade(id: id), t.status == .closed else { return }
        running.insert(id)
        defer { running.remove(id) }
        errors[id] = nil
        let run = t.analysisID.flatMap { rid in analyses.runs.first { $0.id == rid } }
        let entry = t.fills.filter { $0.kind == .entry }.map(\.date).min() ?? t.createdAt
        let exit = t.fills.filter { $0.kind == .exit }.map(\.date).max() ?? t.closedAt ?? Date()
        let daily = (try? await market.candles(for: t.instrument, timeframe: .d1)) ?? []
        var nifty: [Candle] = []
        if t.instrument.provider == .upstox {
            let idx = Instrument(id: "NSE_INDEX|Nifty 50", provider: .upstox, symbol: "NIFTY", name: "Nifty 50",
                                 exchange: "NSE", segment: "NSE_INDEX", kind: .index, currency: "INR")
            nifty = (try? await market.candles(for: idx, timeframe: .d1)) ?? []
        }
        let facts = Self.facts(t, run: run, daily: daily, nifty: nifty, entry: entry, exit: exit)
        guard let ref = settings.tierAssignments[.balanced] ?? settings.tierAssignments[.fast] else {
            errors[id] = "Choose a Balanced model in Settings → Model Tiers."
            return
        }
        guard let key = try? KeychainStore().get(ref.provider.keychainAccount) else {
            errors[id] = "No \(ref.provider.displayName) key."
            return
        }
        let search = ref.provider == .anthropic
        var user = Self.prompt(t, run: run, facts: facts)
        user += search
            ? "\n\nSearch the web once or twice for news about \(t.instrument.symbol) between \(entry.formatted(.iso8601.year().month().day())) and \(exit.formatted(.iso8601.year().month().day())). List pages you rely on in \"sources\"."
            : "\n\nNo web access: judge from the facts only and say so; \"sources\" must be []."
        let request = AIRequest(system: Self.system, user: user, maxTokens: 5000, webSearch: search, maxSearches: 2,
                                jsonSchema: search ? nil : Self.schema)
        do {
            var response = try await ref.provider.chatClient.complete(request, model: ref.modelID, apiKey: key)
            var cost = Pricing.cost(response.usage, model: ref.modelID)
            var obj = try? StageParser.extractObject(response.text)
            if obj == nil {
                // The answer was cut off or not JSON: ask once more without web search, with the JSON schema enforced.
                let retry = AIRequest(system: Self.system,
                                      user: Self.prompt(t, run: run, facts: facts) + "\n\nNo web access this time: judge from the facts only. Keep every list short. \"sources\" must be [].",
                                      maxTokens: 4000, webSearch: false, maxSearches: 0, jsonSchema: Self.schema)
                let second = try await ref.provider.chatClient.complete(retry, model: ref.modelID, apiKey: key)
                cost += Pricing.cost(second.usage, model: ref.modelID)
                obj = try? StageParser.extractObject(second.text)
                response = second
            }
            guard let obj else {
                errors[id] = "The AI's answer was incomplete twice — tap Study to try again."
                return
            }
            let pm = Self.parse(obj, facts: facts, model: ref.modelID, cost: cost, searched: response.searchedSources)
            var log = (UserDefaults.standard.array(forKey: Self.logKey) as? [Double]) ?? []
            log = log.filter { Date().timeIntervalSince1970 - $0 < 7 * 86_400 } + [Date().timeIntervalSince1970]
            UserDefaults.standard.set(log, forKey: Self.logKey)
            if var fresh = trades.trade(id: id) {
                fresh.postMortem = pm
                trades.save(fresh)
            }
        } catch {
            errors[id] = error.localizedDescription
        }
    }

    // MARK: Facts (code)

    nonisolated static func exitKind(_ t: Trade) -> String {
        let exits = t.fills.filter { $0.kind == .exit }
        guard !exits.isEmpty else { return "unknown" }
        var kinds = Set<String>()
        for f in exits {
            if f.takeProfitStage != nil { kinds.insert("target"); continue }
            let nearStop = abs(f.price - t.stopLoss) / max(t.stopLoss, 1e-9) < 0.004
                || abs(f.price - t.initialStop) / max(t.initialStop, 1e-9) < 0.004
                || (t.isLong ? f.price < t.stopLoss : f.price > t.stopLoss)
            if nearStop { kinds.insert("stop") }
            else if f.date > t.completeBy { kinds.insert("time") }
            else { kinds.insert("early") }
        }
        return kinds.count == 1 ? kinds.first! : "mixed (" + kinds.sorted().joined(separator: ", ") + ")"
    }

    nonisolated static func facts(_ t: Trade, run: AnalysisRun?, daily: [Candle], nifty: [Candle], entry: Date, exit: Date) -> PostMortem.Facts {
        let s = TradeMath.summary(t, lastPrice: nil)
        let avg = s.averageEntry ?? t.plannedEntryMid
        let risk = abs(avg - t.initialStop)
        let dir: Double = t.isLong ? 1 : -1
        func r(_ price: Double) -> Double? { risk > 0 ? dir * (price - avg) / risk : nil }
        let held = daily.filter { $0.time >= Calendar.current.startOfDay(for: entry) && $0.time <= exit }
        let best = held.map { t.isLong ? $0.high : $0.low }
        let worst = held.map { t.isLong ? $0.low : $0.high }
        let after = Array(daily.filter { $0.time > exit }.prefix(10))
        let avgExit = s.averageExit
        var stopRecovered: Bool?
        let kind = exitKind(t)
        if kind.contains("stop"), let tp1 = t.takeProfits.first(where: { $0.stage == 1 })?.price, !after.isEmpty {
            stopRecovered = after.contains { t.isLong ? $0.high >= tp1 : $0.low <= tp1 }
        }
        var ist = Calendar(identifier: .gregorian)
        ist.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let firstEntry = t.fills.filter { $0.kind == .entry }.min { $0.date < $1.date }
        var first30: Bool?
        if t.instrument.provider == .upstox, let f = firstEntry {
            let c = ist.dateComponents([.hour, .minute], from: f.date)
            let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            first30 = m >= 9 * 60 + 15 && m < 9 * 60 + 45
        }
        var market: Double?
        let nHeld = nifty.filter { $0.time >= Calendar.current.startOfDay(for: entry) && $0.time <= exit }
        if let a = nHeld.first?.open, let b = nHeld.last?.close, a > 0 { market = (b / a - 1) * 100 }
        let warnings = (t.watchLog ?? []).filter { $0.at <= exit && ($0.status == .weakened || $0.status == .broken) }
            .map { "\($0.at.formatted(date: .abbreviated, time: .shortened)): \($0.status.title.lowercased())\($0.ai.map { " — AI said \($0.actionTitle.lowercased())" } ?? "")" }
        let verdictLong = (run?.composite ?? 500) >= 500
        let weak = (run?.stages ?? []).filter { $0.status == .done && (verdictLong ? $0.score < 45 : $0.score > 55) }
            .map { "\($0.stage). \($0.name) (\($0.score))" }
        return PostMortem.Facts(
            resultR: s.rMultiple, resultMoney: s.realized,
            daysHeld: max(Calendar.current.dateComponents([.day], from: entry, to: exit).day ?? 0, 0),
            entryInZone: avg >= t.plannedEntryLow * 0.999 && avg <= t.plannedEntryHigh * 1.001,
            enteredInFirst30Min: first30, exitKind: kind,
            bestR: (t.isLong ? best.max() : best.min()).flatMap(r), worstR: (t.isLong ? worst.min() : worst.max()).flatMap(r),
            afterExitR: avgExit.flatMap { ex in after.last.map { risk > 0 ? dir * ($0.close - ex) / risk : 0 } },
            stopThenRecovered: stopRecovered, marketMovePct: market, watchWarnings: Array(warnings.prefix(5)),
            analysisScore: run?.composite ?? t.analysisScore, analysisGrade: run?.grade,
            failedChecks: (run?.checks ?? []).filter { !$0.passed }.map { "\($0.title): \($0.detail)" },
            weakStages: weak,
            stopMoves: t.stopLoss != t.initialStop ? "\(FeatureEngine.plain(t.initialStop)) → \(FeatureEngine.plain(t.stopLoss))" : nil)
    }

    // MARK: AI

    static let system = """
    You are a trading coach doing a post-mortem of ONE closed losing trade for its owner. You get facts computed \
    in code (do not contradict them), the original analysis, the plan and the fills. Find the single MAIN root \
    cause, then contributing causes, with evidence. Be fair: a well-planned trade that lost within its risk is \
    "normal_variance", not a mistake. Lessons must be concrete rules the owner or the app can follow next time \
    (numbers, conditions), at most three. Return only JSON: {"root_cause": "\(PostMortem.causes.joined(separator: "|"))", \
    "summary": "<two or three sentences>", "contributing": ["..."], "evidence": ["..."], "lessons": ["..."], \
    "avoidable": true|false, "would_have_helped": ["..."], "sources": [{"title": "<text>", "url": "<url>"}]}
    """

    static let schema: JSONValue = {
        let strings: JSONValue = .object([("type", .string("array")), ("items", .object([("type", .string("string"))]))])
        return .object([
            ("type", .string("object")),
            ("properties", .object([
                ("root_cause", .object([("type", .string("string")), ("enum", .array(PostMortem.causes.map { JSONValue.string($0) }))])),
                ("summary", .object([("type", .string("string"))])),
                ("contributing", strings), ("evidence", strings), ("lessons", strings),
                ("avoidable", .object([("type", .string("boolean"))])),
                ("would_have_helped", strings),
                ("sources", .object([("type", .string("array")), ("items", .object([
                    ("type", .string("object")),
                    ("properties", .object([("title", .object([("type", .string("string"))])), ("url", .object([("type", .string("string"))]))])),
                    ("required", .array([.string("title"), .string("url")])),
                    ("additionalProperties", .bool(false)),
                ]))])),
            ])),
            ("required", .array(["root_cause", "summary", "contributing", "evidence", "lessons", "avoidable", "would_have_helped", "sources"].map { JSONValue.string($0) })),
            ("additionalProperties", .bool(false)),
        ])
    }()

    static func prompt(_ t: Trade, run: AnalysisRun?, facts f: PostMortem.Facts) -> String {
        func p(_ v: Double?) -> String { v.map { FeatureEngine.plain($0) } ?? "—" }
        func rr(_ v: Double?) -> String { v.map { String(format: "%+.2fR", $0) } ?? "—" }
        var l: [String] = []
        l.append("Product: \(t.instrument.symbol) (\(t.instrument.name)) · \(t.instrument.exchange) · \(t.instrument.currency) · \(t.mode.rawValue) money")
        l.append("Plan: \(t.side.uppercased()) · entry zone \(p(t.plannedEntryLow))–\(p(t.plannedEntryHigh)) · initial stop \(p(t.initialStop)) · final stop \(p(t.stopLoss)) · holding \(t.badge.title) · complete by \(t.completeBy.formatted(.iso8601.year().month().day()))")
        l.append("Targets: " + t.takeProfits.map { "TP\($0.stage) \(p($0.price)) book \(Int($0.bookPercent))%" }.joined(separator: "; "))
        l.append("Fills: " + t.fills.map { "\($0.kind.rawValue) \(FeatureEngine.plain($0.quantity)) @ \(p($0.price)) on \($0.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)))\($0.takeProfitStage.map { " (TP\($0))" } ?? "")" }.joined(separator: "; "))
        if !t.notes.isEmpty { l.append("Owner's notes: \(t.notes.prefix(400))") }
        l.append("\nFACTS (code):")
        l.append("- Result \(rr(f.resultR)), money \(p(f.resultMoney)) after recorded fees, held \(f.daysHeld) days, exit type: \(f.exitKind)")
        l.append("- Entry inside the planned zone: \(f.entryInZone.map { $0 ? "yes" : "no" } ?? "—"); entered in the first 30 minutes: \(f.enteredInFirst30Min.map { $0 ? "yes" : "no" } ?? "—")")
        l.append("- Best while open \(rr(f.bestR)), worst \(rr(f.worstR)); 10 bars after the exit price moved \(rr(f.afterExitR)) from the exit")
        if let s = f.stopThenRecovered { l.append("- Stopped out and then price reached TP1 within 10 bars: \(s ? "YES" : "no")") }
        if let m = f.marketMovePct { l.append(String(format: "- NIFTY 50 over the holding period: %+.1f%%", m)) }
        if let s = f.stopMoves { l.append("- Stop moved: \(s)") }
        l.append("- Trade-watch warnings before the exit: " + (f.watchWarnings.isEmpty ? "none" : f.watchWarnings.joined(separator: "; ")))
        if let run {
            l.append("\nORIGINAL ANALYSIS (\(run.startedAt.formatted(.iso8601.year().month().day())), score \(run.composite ?? 0), grade \(run.grade ?? "—"), \(run.verdict ?? "—"), profile \(run.profile.title)):")
            for st in run.stages where st.status == .done { l.append("- \(st.stage). \(st.name): \(st.score) — \(st.summary.prefix(200))") }
            if !f.failedChecks.isEmpty { l.append("Checks that did not pass: " + f.failedChecks.joined(separator: "; ")) }
            if let plan = run.plan {
                l.append("Invalidation: \(plan.invalidation)")
                l.append("Rationale: \(plan.rationale.prefix(500))")
            }
        } else {
            l.append("\nNo saved analysis: the owner's own idea (or tracked from the broker).")
        }
        return l.joined(separator: "\n")
    }

    static func parse(_ o: [String: Any], facts: PostMortem.Facts, model: String, cost: Double, searched: [AISource]) -> PostMortem {
        func list(_ k: String, _ n: Int) -> [String] {
            ((o[k] as? [Any]) ?? []).compactMap { $0 as? String }.prefix(n).map { String($0.prefix(300)) }
        }
        var cause = o["root_cause"] as? String ?? "normal_variance"
        if !PostMortem.causes.contains(cause) { cause = "normal_variance" }
        var sources: [StageSourceRef] = []
        for (i, any) in ((o["sources"] as? [Any]) ?? []).enumerated() {
            guard let d = any as? [String: Any], let url = d["url"] as? String, url.hasPrefix("http") else { continue }
            sources.append(StageSourceRef(id: "src:\(i + 1)", title: (d["title"] as? String) ?? url, url: url, publishedAt: nil))
        }
        if sources.isEmpty {
            sources = searched.prefix(4).enumerated().map { StageSourceRef(id: "src:\($0.offset + 1)", title: $0.element.title, url: $0.element.url, publishedAt: nil) }
        }
        return PostMortem(at: Date(), facts: facts, rootCause: cause, summary: String((o["summary"] as? String ?? "").prefix(600)),
                          contributing: list("contributing", 5), evidence: list("evidence", 6), lessons: list("lessons", 3),
                          avoidable: o["avoidable"] as? Bool, wouldHaveHelped: list("would_have_helped", 4),
                          sources: Array(sources.prefix(4)), model: model, costUSD: cost)
    }
}
