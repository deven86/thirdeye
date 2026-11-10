import Foundation

/// The downloadable learning note: everything Third Eye has learned from your trades and its own analyses, as one
/// Markdown file you can read, keep, and hand over for planning changes. Read-only — it changes nothing.
enum LearningNote {
    static func markdown(trades: [Trade], runs: [AnalysisRun], outcomes: [UUID: AnalysisOutcome], follows: [FollowItem],
                         thesis: [UUID: ThesisCheck], settings: AppSettings, now: Date = Date()) -> String {
        var md: [String] = []
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        func r(_ v: Double?) -> String { v.map { String(format: "%+.2fR", $0) } ?? "—" }
        func pct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0) } ?? "—" }
        func day(_ d: Date?) -> String { d.map { $0.formatted(.iso8601.year().month().day()) } ?? "—" }
        func money(_ v: Double, _ cur: String) -> String { (cur == "INR" ? "₹" : "") + String(format: "%.2f", v) + (cur == "INR" ? "" : " \(cur)") }

        md.append("# Third Eye — learning note")
        md.append("Generated \(now.formatted(date: .long, time: .shortened)) · app \(version)")
        md.append("")
        md.append("> Read-only summary of what happened, for review and planning. It does not change the app.")

        // 1. Trades
        let closed = trades.filter { $0.status == .closed }.sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }
        md.append("\n## 1. Trade results")
        if closed.isEmpty { md.append("No closed trades yet.") }
        for mode in [TradeMode.real, .paper] {
            let set = closed.filter { $0.mode == mode }
            guard !set.isEmpty else { continue }
            let rs = set.compactMap { TradeMath.summary($0, lastPrice: nil).rMultiple }
            let wins = set.filter { TradeMath.summary($0, lastPrice: nil).realized > 0 }.count
            let avg = rs.isEmpty ? nil : rs.reduce(0, +) / Double(rs.count)
            let winsR = rs.filter { $0 > 0 }, lossR = rs.filter { $0 <= 0 }
            md.append("\n**\(mode == .real ? "Real money" : "Paper")** — \(set.count) closed · win rate \(pct(Double(wins) / Double(set.count) * 100)) · average \(r(avg)) · total \(r(rs.reduce(0, +)))")
            md.append("- Average win \(r(winsR.isEmpty ? nil : winsR.reduce(0, +) / Double(winsR.count))), average loss \(r(lossR.isEmpty ? nil : lossR.reduce(0, +) / Double(lossR.count)))")
            var kinds: [String: Int] = [:]
            for t in set { kinds[LossStudy.exitKind(t), default: 0] += 1 }
            md.append("- Exits: " + kinds.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: " · "))
            let earlyWinners = set.filter { LossStudy.exitKind($0) == "early" && (TradeMath.summary($0, lastPrice: nil).rMultiple ?? 0) > 0 && (TradeMath.summary($0, lastPrice: nil).rMultiple ?? 0) < 1 }
            if !earlyWinners.isEmpty { md.append("- Winners closed early, below 1R: \(earlyWinners.count)") }
            var byProfile: [String: [Double]] = [:]
            for t in set { if let x = TradeMath.summary(t, lastPrice: nil).rMultiple { byProfile[t.badge.title, default: []].append(x) } }
            md.append("- By holding profile: " + byProfile.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value.count) (avg \(r($0.value.reduce(0, +) / Double($0.value.count))))" }.joined(separator: " · "))
        }
        if !closed.isEmpty {
            md.append("\n| Closed | Product | Side | Mode | Score | Result | Exit | Root cause |")
            md.append("|---|---|---|---|---|---|---|---|")
            for t in closed.prefix(100) {
                let s = TradeMath.summary(t, lastPrice: nil)
                md.append("| \(day(t.closedAt)) | \(t.instrument.alertName) | \(t.side) | \(t.mode.rawValue) | \(t.analysisScore.map(String.init) ?? "—") | \(r(s.rMultiple)) (\(money(s.realized, t.instrument.currency))) | \(LossStudy.exitKind(t)) | \(t.postMortem.map { PostMortem.title($0.rootCause) } ?? (t.isLoss ? "not studied yet" : "—")) |")
            }
        }
        let open = trades.filter { $0.status == .open }
        if !open.isEmpty {
            md.append("\n**Open now:** " + open.map { t in
                let w = thesis[t.id].map { " · weekly check: \($0.advice.rawValue)" } ?? ""
                return "\(t.instrument.alertName) (\(t.side), \(t.mode.rawValue), stop \(FeatureEngine.plain(t.stopLoss))\(w))"
            }.joined(separator: "; "))
        }

        // 2. Root causes
        let studied = closed.compactMap { t in t.postMortem.map { (t, $0) } }
        md.append("\n## 2. Why trades lost — root causes")
        if studied.isEmpty {
            md.append("No losing trade has been studied yet.")
        } else {
            var counts: [String: Int] = [:]
            for (_, pm) in studied { counts[pm.rootCause, default: 0] += 1 }
            for (c, n) in counts.sorted(by: { $0.value > $1.value }) { md.append("- **\(PostMortem.title(c))**: \(n)") }
            let avoidable = studied.filter { $0.1.avoidable == true }.count
            md.append("- Avoidable: \(avoidable) of \(studied.count)")
            let stopRecovered = studied.filter { $0.1.facts.stopThenRecovered == true }.count
            if stopRecovered > 0 { md.append("- Stopped out, then price reached TP1 within 10 bars: \(stopRecovered)") }
            let first30 = studied.filter { $0.1.facts.enteredInFirst30Min == true }.count
            if first30 > 0 { md.append("- Entered in the first 30 minutes: \(first30)") }
            let outside = studied.filter { $0.1.facts.entryInZone == false }.count
            if outside > 0 { md.append("- Entered outside the planned zone: \(outside)") }
            let ignored = studied.filter { !$0.1.facts.watchWarnings.isEmpty }.count
            if ignored > 0 { md.append("- Trade watch had warned before the exit: \(ignored)") }
            md.append("\n**All lessons (newest first):**")
            for (t, pm) in studied { for l in pm.lessons { md.append("- \(l) _(\(t.instrument.alertName), \(day(t.closedAt)))_") } }
        }

        // 3. Analysis accuracy
        let card = ReportCard.build(runs: runs, outcomes: outcomes)
        md.append("\n## 3. How accurate the analysis has been (Report card)")
        md.append("- Analyses graded: \(card.graded) · direction right: \(pct(card.directionRightPct)) · score vs return correlation: \(card.scoreReturnCorrelation.map { String(format: "%.2f", $0) } ?? "—")")
        md.append("- Buy/Sell plans: \(card.trades) · entered: \(card.tradesEntered) · win rate \(pct(card.tradeWinPct)) · average \(r(card.tradeAverageR))")
        if !card.bands.isEmpty {
            md.append("\n| Score band | Graded | Direction right | Average move |")
            md.append("|---|---|---|---|")
            for b in card.bands { md.append("| \(b.label) | \(b.count) | \(pct(b.rightPct)) | \(b.avgMovePct.map { String(format: "%+.1f%%", $0) } ?? "—") |") }
        }
        if !card.stages.isEmpty {
            md.append("\n| Stage | Graded | Pointed the right way |")
            md.append("|---|---|---|")
            for s in card.stages { md.append("| \(s.stage). \(s.name) | \(s.count) | \(pct(s.rightPct)) |") }
        }

        // 4. Follow-ups and weekly checks
        md.append("\n## 4. Followed picks and weekly checks")
        if follows.isEmpty { md.append("No followed picks.") }
        for f in follows.prefix(30) {
            md.append("- \(f.instrument.alertName) (\(f.direction)) since \(day(f.startedAt)): **\(f.state.rawValue)** — \(f.note)")
        }
        for (id, c) in thesis.sorted(by: { $0.value.at > $1.value.at }).prefix(30) {
            let name = trades.first { $0.id == id }?.instrument.alertName ?? "trade"
            md.append("- Weekly check \(name) \(day(c.at)): \(c.advice.rawValue) — \(c.note)")
        }

        // 5. Loss studies in full
        md.append("\n## 5. Loss studies in full")
        if studied.isEmpty { md.append("None yet.") }
        for (t, pm) in studied {
            let f = pm.facts
            md.append("\n### \(t.instrument.alertName) — closed \(day(t.closedAt)) · \(r(f.resultR))")
            md.append("**Root cause:** \(PostMortem.title(pm.rootCause))\(pm.avoidable.map { $0 ? " (avoidable)" : " (not avoidable)" } ?? "")")
            md.append(pm.summary)
            md.append("- Facts: held \(f.daysHeld) days · exit \(f.exitKind) · best \(r(f.bestR)) · worst \(r(f.worstR)) · after exit \(r(f.afterExitR))\(f.marketMovePct.map { String(format: " · NIFTY %+.1f%%", $0) } ?? "") · entry in zone \(f.entryInZone.map { $0 ? "yes" : "no" } ?? "—")\(f.enteredInFirst30Min == true ? " · entered in the first 30 min" : "")")
            if let s = f.analysisScore { md.append("- Analysis: score \(s)\(f.analysisGrade.map { ", grade \($0)" } ?? "")\(f.failedChecks.isEmpty ? "" : " · checks not passed: " + f.failedChecks.joined(separator: "; "))") }
            if !f.weakStages.isEmpty { md.append("- Stages that disagreed: " + f.weakStages.joined(separator: ", ")) }
            if !f.watchWarnings.isEmpty { md.append("- Trade-watch warnings: " + f.watchWarnings.joined(separator: "; ")) }
            if !pm.contributing.isEmpty { md.append("- Contributing: " + pm.contributing.joined(separator: "; ")) }
            if !pm.evidence.isEmpty { md.append("- Evidence: " + pm.evidence.joined(separator: "; ")) }
            if !pm.wouldHaveHelped.isEmpty { md.append("- Would have helped: " + pm.wouldHaveHelped.joined(separator: "; ")) }
            for l in pm.lessons { md.append("- Lesson: \(l)") }
            if !pm.sources.isEmpty { md.append("- Sources: " + pm.sources.map { "[\($0.title)](\($0.url))" }.joined(separator: ", ")) }
            md.append("_Study by \(pm.model), \(String(format: "$%.3f", pm.costUSD)), \(pm.at.formatted(date: .abbreviated, time: .shortened))_")
        }

        // 6. Settings
        md.append("\n## 6. Settings at the time of this note")
        let tiers = ModelTier.allCases.compactMap { tier in settings.tierAssignments[tier].map { "\(tier.rawValue): \($0.modelID)" } }
        md.append("- Models: " + (tiers.isEmpty ? "—" : tiers.joined(separator: " · ")))
        md.append("- Risk per trade \(settings.riskPercent)% · weekly loss limit \(settings.weeklyLossLimitR)R · max open risk \(settings.maxOpenRiskPercent)%")
        md.append("- Hot trades: \(settings.hotMarket == .india ? "India " + settings.hotIndiaUniverse.title : settings.hotMarket.title), \(settings.hotProfile.title), \(settings.hotCandidates) quick checks, best \(settings.hotFullAnalyses) analysed in full")
        if settings.proMode { md.append("- Pro mode: \(settings.pro.summary)") }
        md.append("\n---\nShare this note to plan improvements. Nothing in it is changed automatically.")
        return md.joined(separator: "\n")
    }

    /// Writes the note to a temporary .md file for sharing.
    static func file(_ text: String, now: Date = Date()) -> URL? {
        let name = "Third-Eye-learning-note-\(now.formatted(.iso8601.year().month().day())).md"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { return nil }
        return url
    }
}
