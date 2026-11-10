import Foundation
import Observation
import UserNotifications

/// Two follow-ups that run around the existing analysis (they never change how it scores):
/// 1. **Following** a Hot-trades *Watch* pick: a free chart re-check once a day; when the chart improves, a quick
///    check; when that is strong, one full analysis — and a notification when it turns Buy/Sell, or when the pick is
///    dropped (chart turned, or 15 days with nothing happening).
/// 2. **Weekly thesis check** on open trades: a quick check (stages 2, 6, 9 on the Fast model) once a week that
///    recommends Hold / Reduce / Exit and warns about an event.
nonisolated struct FollowItem: Codable, Hashable, Sendable, Identifiable {
    nonisolated enum State: String, Codable, Sendable { case following, nowValid, dropped }
    var id = UUID()
    var instrument: Instrument
    var direction: String
    var profile: HoldingProfile
    var startedAt = Date()
    var baselineScore: Double?
    var state: State = .following
    var note = "Waiting for the first daily check"
    var lastChecked: Date?
    var lastScore: Double?
    var quickAt: Date?
    var quickScore: Int?
    var fullAt: Date?
    var runID: UUID?
    var costUSD = 0.0
}

nonisolated struct ThesisCheck: Codable, Hashable, Sendable {
    nonisolated enum Advice: String, Codable, Sendable { case hold, reduce, exit }
    var at: Date
    var score: Int?
    var entryScore: Int?
    var advice: Advice
    var note: String
    var costUSD: Double
    /// Concrete action (Reduce/Exit): the stop to move to, how many to sell, and the numbers behind them.
    var price: Double? = nil
    var newStop: Double? = nil
    var oldStop: Double? = nil
    var riskBefore: Double? = nil   // per unit, price − stop
    var riskAfter: Double? = nil
    var sellQuantity: Double? = nil
    var openQuantity: Double? = nil
    /// Like-for-like comparison: the first quick check after entry, and the change since (in the trade's favour).
    var baseline: Int? = nil
    var change: Int? = nil
    var watchStatus: String? = nil

    /// "Tighten the stop to ₹10,730 (risk to stop ₹421 → ₹231 per share) — or sell 1 of 2."
    func actionText(_ t: Trade) -> String? {
        let p = { (v: Double) in t.instrument.currency == "INR" ? "₹" + FeatureEngine.plain(v) : FeatureEngine.plain(v) }
        let q = { (v: Double) in v.formatted(.number.precision(.fractionLength(0...4))) }
        switch advice {
        case .hold: return nil
        case .exit:
            return sellQuantity.map { "Sell all \(q($0)) at the market (limit at the bid) and cancel the stop orders at the broker." }
        case .reduce:
            var parts: [String] = []
            if let s = newStop {
                var line = "Tighten the stop to \(p(s))"
                if let a = riskBefore, let b = riskAfter { line += " (risk to stop \(p(a)) → \(p(b)) per unit)" }
                parts.append(line)
            }
            if let n = sellQuantity, n > 0, let open = openQuantity { parts.append("sell \(q(n)) of \(q(open))") }
            return parts.isEmpty ? "Already tight — keep the stop and don't add." : parts.joined(separator: " — or ") + "."
        }
    }

    var title: String {
        switch advice {
        case .hold: "Hold — the reasons still hold"
        case .reduce: "Reduce or tighten the stop"
        case .exit: "Exit — the reasons no longer hold"
        }
    }
}

@Observable
final class FollowUps {
    private(set) var items: [FollowItem] = []
    private(set) var thesis: [UUID: ThesisCheck] = [:]
    private(set) var running: Set<UUID> = []
    private let analysis = AnalysisEngine()

    static let followDays = 15
    static let maxFullPerDay = 2
    private static let itemsKey = "followUps.items"
    private static let thesisKey = "followUps.thesis"
    private static let thesisBaselineKey = "followUps.thesisBaseline"
    private static let thesisVersionKey = "followUps.thesisBaselineVersion"
    /// How much one quick check can differ from the next on the same data (seen: 528 vs 480 an hour apart).
    nonisolated static let quickNoise = 60
    private static let fullLogKey = "followUps.fullLog"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.itemsKey),
           let v = try? JSONDecoder().decode([FollowItem].self, from: d) { items = v }
        if let d = UserDefaults.standard.data(forKey: Self.thesisKey),
           let v = try? JSONDecoder().decode([UUID: ThesisCheck].self, from: d) { thesis = v }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: Self.itemsKey) }
        if let d = try? JSONEncoder().encode(thesis) { UserDefaults.standard.set(d, forKey: Self.thesisKey) }
    }

    // MARK: Following Watch picks

    func isFollowing(_ i: Instrument) -> Bool {
        items.contains { $0.state == .following && HotFilters.same($0.instrument, i) }
    }

    func follow(_ pick: HotPick, profile: HoldingProfile, screen: [ScreenRow]) {
        guard !isFollowing(pick.instrument) else { return }
        let base = screen.first { HotFilters.same($0.instrument, pick.instrument) }?.codeScore
        items.insert(FollowItem(instrument: pick.instrument, direction: pick.direction, profile: profile, baselineScore: base), at: 0)
        save()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    /// Full analyses started by follow-ups today (cap: `maxFullPerDay`).
    private var fullToday: Int {
        let log = (UserDefaults.standard.array(forKey: Self.fullLogKey) as? [Double]) ?? []
        return log.filter { Calendar.current.isDateInToday(Date(timeIntervalSince1970: $0)) }.count
    }

    private func logFull() {
        var log = (UserDefaults.standard.array(forKey: Self.fullLogKey) as? [Double]) ?? []
        log = log.filter { Date().timeIntervalSince1970 - $0 < 7 * 86_400 } + [Date().timeIntervalSince1970]
        UserDefaults.standard.set(log, forKey: Self.fullLogKey)
    }

    /// Once a day per pick (India: after the 15:30 close).
    static func dailyDue(_ item: FollowItem, now: Date) -> Bool {
        if let last = item.lastChecked, Calendar.current.isDate(last, inSameDayAs: now) { return false }
        guard item.instrument.provider == .upstox else { return true }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        let c = cal.dateComponents([.hour, .minute, .weekday], from: now)
        let afterClose = (c.hour ?? 0) * 60 + (c.minute ?? 0) >= 15 * 60 + 35
        return afterClose && c.weekday != 1 && c.weekday != 7
    }

    func checkDue(trades: [Trade], context: AnalysisEngine.Context, allowAI: Bool, now: Date = Date()) async {
        for idx in items.indices where items[idx].state == .following && Self.dailyDue(items[idx], now: now) {
            await checkFollow(items[idx].id, trades: trades, context: context, allowAI: allowAI, now: now)
        }
        guard allowAI else { return }
        for t in trades where t.status == .open && t.mode == .real && !t.isInvestment {  // real money only: paper trades would add AI cost
            if let last = thesis[t.id]?.at, now.timeIntervalSince(last) < 7 * 86_400 { continue }
            await checkThesis(t, context: context)
        }
    }

    func checkFollow(_ id: UUID, trades: [Trade], context: AnalysisEngine.Context, allowAI: Bool, now: Date = Date()) async {
        guard var item = items.first(where: { $0.id == id }), !running.contains(id) else { return }
        running.insert(id)
        defer { running.remove(id) }
        // Bought it meanwhile: nothing left to follow.
        if trades.contains(where: { ($0.status == .open || $0.status == .upcoming) && HotFilters.same($0.instrument, item.instrument) }) {
            item.state = .dropped
            item.note = "You have a trade in it now — stopped following"
            return store(item)
        }
        let candles = (try? await context.market.candles(for: item.instrument, timeframe: .d1)) ?? []
        let instrument = item.instrument
        let row = await Task.detached(priority: .utility) { HotScreener.row(instrument, candles: candles, allowShorts: true) }.value
        item.lastChecked = now
        item.lastScore = row?.codeScore
        if item.baselineScore == nil { item.baselineScore = row?.codeScore }
        let days = Calendar.current.dateComponents([.day], from: item.startedAt, to: now).day ?? 0

        guard let row, row.direction == item.direction else {
            item.state = .dropped
            item.note = row == nil ? "Not enough chart data any more" : "The chart turned \(row!.direction == "long" ? "up" : "down") — against the idea"
            await Self.notify(title: "👁 \(item.instrument.alertName) · no longer worth watching",
                              body: "\(item.note). Dropped from your follow list.", id: item.id)
            return store(item)
        }
        if days >= Self.followDays {
            item.state = .dropped
            item.note = "\(Self.followDays) days with no valid setup"
            await Self.notify(title: "👁 \(item.instrument.alertName) · no longer worth watching",
                              body: "\(item.note). Dropped from your follow list.", id: item.id)
            return store(item)
        }
        let improved = item.baselineScore.map { row.codeScore >= $0 + 5 } ?? false
        guard improved else {
            item.note = "Chart \(Int(row.codeScore)) (was \(Int(item.baselineScore ?? row.codeScore))) — not stronger yet · day \(days + 1) of \(Self.followDays)"
            return store(item)
        }
        guard allowAI else {
            item.note = "Chart stronger — quick check runs when the app is open"
            item.lastChecked = nil   // retry when the AI can run
            return store(item)
        }
        if let q = item.quickAt, now.timeIntervalSince(q) < 3 * 86_400 {
            item.note = "Chart stronger; quick check \(item.quickScore.map(String.init) ?? "—") \(q.formatted(date: .abbreviated, time: .omitted)) — not strong enough yet"
            return store(item)
        }
        let quick = await HotTradesEngine.quickCheck(item.instrument, profile: item.profile, context: context)
        item.quickAt = now
        item.quickScore = quick.score
        item.costUSD += quick.cost
        let conviction = quick.score.map { item.direction == "short" ? 1_000 - $0 : $0 } ?? 0
        guard conviction >= 620, !quick.note.hasPrefix("Event") else {
            item.note = "Quick check: \(quick.note) — not strong enough for a full analysis"
            return store(item)
        }
        if let f = item.fullAt, now.timeIntervalSince(f) < 5 * 86_400 {
            item.note = "Quick check strong; full analysis already ran \(f.formatted(date: .abbreviated, time: .omitted))"
            return store(item)
        }
        guard fullToday < Self.maxFullPerDay else {
            item.note = "Quick check strong — full analysis waits for tomorrow (max \(Self.maxFullPerDay) a day)"
            return store(item)
        }
        logFull()
        item.fullAt = now
        store(item)
        guard let run = await analysis.runAndWait(instrument: item.instrument, profile: item.profile,
                                                  skip: context.settings.skippedStages(for: item.profile), context: context) else {
            item.note = "The full analysis did not finish — will retry"
            item.fullAt = nil
            return store(item)
        }
        item.costUSD += run.totalCostUSD
        item.runID = run.id
        var pick = HotPick(instrument: item.instrument, direction: item.direction, reason: "")
        pick.verdict = run.verdict
        pick.lean = run.lean
        if pick.status == .hot, let plan = run.plan {
            item.state = .nowValid
            let verdict = (Verdict(rawValue: run.verdict ?? "") ?? .noTrade).title
            item.note = "\(verdict) · score \(run.composite ?? 0)"
            let p = { (v: Double) in FeatureEngine.plain(v) }
            await Self.notify(title: "🔥 \(item.instrument.alertName) is now \(verdict.uppercased())",
                              body: "Score \(run.composite ?? 0). Entry \(p(plan.entryLow))–\(p(plan.entryHigh)), stop \(p(plan.stopLoss)). Open Third Eye to review the plan before trading.",
                              id: item.id, urgent: true)
        } else {
            item.note = "Full analysis \(run.composite ?? 0): not a trade yet — \(run.checks?.first { $0.blocking && !$0.passed }?.title ?? "a check failed")"
        }
        store(item)
    }

    private func store(_ item: FollowItem) {
        if let i = items.firstIndex(where: { $0.id == item.id }) { items[i] = item }
        save()
    }

    // MARK: Weekly thesis check on open trades

    /// The first quick-check score after entry, per trade — what later checks are compared with. A baseline made
    /// with other prompts (classic stages vs Pro stage facts) is not like-for-like, so the comparison starts again.
    private func thesisBaseline(_ id: UUID, version: String) -> Int? {
        let versions = (UserDefaults.standard.dictionary(forKey: Self.thesisVersionKey) as? [String: String]) ?? [:]
        guard (versions[id.uuidString] ?? StageSpec.promptVersion) == version else { return nil }
        return (UserDefaults.standard.dictionary(forKey: Self.thesisBaselineKey) as? [String: Int])?[id.uuidString]
    }

    private func setThesisBaseline(_ id: UUID, _ score: Int, version: String) {
        var all = (UserDefaults.standard.dictionary(forKey: Self.thesisBaselineKey) as? [String: Int]) ?? [:]
        all[id.uuidString] = score
        UserDefaults.standard.set(all, forKey: Self.thesisBaselineKey)
        var versions = (UserDefaults.standard.dictionary(forKey: Self.thesisVersionKey) as? [String: String]) ?? [:]
        let stored: String? = version == StageSpec.promptVersion ? nil : version
        if versions[id.uuidString] != stored {
            versions[id.uuidString] = stored
            UserDefaults.standard.set(versions, forKey: Self.thesisVersionKey)
        }
    }

    /// Decides Hold / Reduce / Exit from like-for-like evidence. A single quick check moves by up to
    /// `quickNoise`, so: a change inside the noise is no change; Exit needs a clearly lower score *and* a chart
    /// that the trade watch already sees as weakened or broken; one number alone gives Reduce at most.
    nonisolated static func advise(conviction: Int, baseline: Int?, event: Bool, watch: WatchStatus?)
        -> (advice: ThesisCheck.Advice, change: Int?, reason: String) {
        let chartBad = watch == .weakened || watch == .broken
        guard let baseline else {
            if watch == .broken { return (.reduce, nil, "first check (now the baseline); the trade watch sees the chart as broken") }
            if event { return (.reduce, nil, "first check (now the baseline); an event is close") }
            return (.hold, nil, "first check — recorded as the baseline for next week")
        }
        let change = conviction - baseline
        let clearlyLower = change <= -quickNoise
        if clearlyLower && chartBad {
            return (.exit, change, "score clearly lower and the trade watch sees the chart as \(watch!.title.lowercased())")
        }
        if clearlyLower { return (.reduce, change, "score clearly lower, but the chart has not turned — reduce, don't exit") }
        if watch == .broken { return (.reduce, change, "score within the noise, but the trade watch sees the chart as broken") }
        if event { return (.reduce, change, "an event is close") }
        return (.hold, change, abs(change) < quickNoise ? "change within the normal ±\(quickNoise) noise" : "score higher than at the first check")
    }

    func checkThesis(_ t: Trade, context: AnalysisEngine.Context, watch: WatchStatus? = nil) async {
        guard !running.contains(t.id) else { return }
        running.insert(t.id)
        defer { running.remove(t.id) }
        let run = t.analysisID.flatMap { id in context.store.runs.first { $0.id == id } }
        let profile = run?.profile ?? .swing
        let q = await HotTradesEngine.quickCheck(t.instrument, profile: profile, context: context)
        guard let score = q.score else {
            thesis[t.id] = ThesisCheck(at: Date(), score: nil, entryScore: run?.composite, advice: .hold,
                                       note: "Quick check could not run: \(q.note). Will try again next week.", costUSD: q.cost)
            return save()
        }
        let conviction = t.isLong ? score : 1_000 - score
        let event = q.note.hasPrefix("Event")
        let watchNow = watch ?? t.watchLog?.first?.status
        let version = context.settings.pro.stages ? ProStages.promptVersion : StageSpec.promptVersion
        let base = thesisBaseline(t.id, version: version)
        let decision = Self.advise(conviction: conviction, baseline: base.map { t.isLong ? $0 : 1_000 - $0 }, event: event, watch: watchNow)
        if base == nil { setThesisBaseline(t.id, score, version: version) }
        let advice = decision.advice
        var note = "Quick score \(score) (±\(Self.quickNoise))"
        if let b = base, let c = decision.change { note += " · first check \(b) · change \(c >= 0 ? "+" : "")\(c)" }
        if let w = watchNow { note += " · trade watch: \(w.title.lowercased())" }
        note += ". \(decision.reason.prefix(1).uppercased() + decision.reason.dropFirst())."
        if let e = run?.composite { note += " (Full analysis at entry: \(e) — a different, 10-stage score.)" }
        var check = ThesisCheck(at: Date(), score: score, entryScore: run?.composite, advice: advice, note: note, costUSD: q.cost)
        check.baseline = base
        check.change = decision.change
        check.watchStatus = watchNow?.rawValue
        let price = (try? await context.market.candles(for: t.instrument, timeframe: .d1))?.last?.close
        Self.action(&check, trade: t, price: price)
        thesis[t.id] = check
        save()
        if advice != .hold {
            await Self.notify(title: "\(advice == .exit ? "⛔" : "⚠️") \(t.instrument.alertName) · weekly check: \(check.title.lowercased())",
                              body: ([check.actionText(t)].compactMap { $0 } + [note]).joined(separator: "\n"),
                              id: t.id, urgent: advice == .exit, trade: true)
        }
    }

    /// Fills in the concrete numbers. Reduce: stop halfway between the current stop and your average entry (risk
    /// halved), kept at least 1.5 % from the price; or sell half the open quantity. Exit: sell everything.
    nonisolated static func action(_ c: inout ThesisCheck, trade t: Trade, price: Double?) {
        let s = TradeMath.summary(t, lastPrice: price)
        c.price = price
        c.oldStop = t.stopLoss
        c.openQuantity = s.openQuantity
        guard c.advice != .hold, s.openQuantity > 0 else { return }
        if c.advice == .exit {
            c.sellQuantity = s.openQuantity
            return
        }
        if s.openQuantity >= 2 { c.sellQuantity = (s.openQuantity / 2).rounded(.down) }
        guard let avg = s.averageEntry, let price else { return }
        let dir: Double = t.isLong ? 1 : -1
        var stop = (t.stopLoss + avg) / 2
        let limit = price * (1 - dir * 0.015)                     // not closer than 1.5 % to the price
        if dir * (stop - limit) > 0 { stop = limit }
        if let tick = t.instrument.tickSize, tick > 0 { stop = (stop / tick).rounded(t.isLong ? .down : .up) * tick }
        guard dir * (stop - t.stopLoss) > 0 else { return }          // only ever tighter
        c.newStop = stop
        c.riskBefore = dir * (price - t.stopLoss)
        c.riskAfter = dir * (price - stop)
    }

    // MARK: Notifications

    private static func notify(title: String, body: String, id: UUID, urgent: Bool = false, trade: Bool = false) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = id.uuidString
        if urgent { content.interruptionLevel = .timeSensitive }
        if trade { content.userInfo = ["tradeID": id.uuidString] }
        await NotificationLog.post(content, id: "follow.\(id.uuidString).\(Int(Date().timeIntervalSince1970))",
                                   kind: trade ? "thesis" : "follow", tradeID: trade ? id.uuidString : nil)
    }
}
