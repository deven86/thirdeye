import Foundation
import UIKit
import Observation

/// Runs one 10-stage analysis: fetch data → compute feature packs → stages 1–9 (≤ 2 at a time)
/// → stage 10 → trade plan (code) → verifier → scoring (code) → save.
@Observable
final class AnalysisEngine {
    enum Phase: Equatable {
        case idle
        case fetchingData
        case runningStages
        case finalStage
        case verifying
        case done
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    private(set) var stageStatus: [Int: StageStatus] = [:]
    private(set) var run: AnalysisRun?
    private(set) var runningCost: Double = 0
    private var task: Task<Void, Never>?

    var isRunning: Bool {
        switch phase {
        case .fetchingData, .runningStages, .finalStage, .verifying: true
        default: false
        }
    }

    struct Context {
        var market: MarketStore
        var settings: AppSettings
        var store: AnalysisStore
    }

    /// Missing setup that blocks a run (e.g. no model for a tier).
    static func blockers(settings: AppSettings) -> [String] {
        var out: [String] = []
        for tier in ModelTier.allCases where settings.tierAssignments[tier] == nil {
            out.append("Choose a \(tier.title) model in Settings → Model Tiers.")
        }
        let keychain = KeychainStore()
        for ref in Set(settings.tierAssignments.values.map(\.provider)) where !keychain.contains(ref.keychainAccount) {
            out.append("Add your \(ref.displayName) key in Settings → AI Providers.")
        }
        return out
    }

    /// Rough per-run estimate from the stage token budgets and current tier models.
    static func estimate(settings: AppSettings, skip: Set<Int> = []) -> Double {
        var total = 0.0
        for s in StageSpec.all where !skip.contains(s.id) || s.id == 10 {
            guard let model = settings.tierAssignments[s.tier]?.modelID else { continue }
            let input = s.packs.isEmpty ? 3_000 : 2_500 + 2_000 * s.packs.count
            let searchTokens = s.webSearch ? 12_000 * s.maxSearches : 0
            // Pro mode → Stage facts: the chart stages run three times and the middle answer counts.
            let runs = settings.pro.stages && ProStages.medianStages.contains(s.id) ? Double(ProStages.medianRuns) : 1
            total += runs * Pricing.cost(AIUsage(inputTokens: input + searchTokens, outputTokens: 1_200,
                                                 webSearches: s.webSearch ? s.maxSearches : 0), model: model)
        }
        if let fast = settings.tierAssignments[.fast]?.modelID {
            total += Pricing.cost(AIUsage(inputTokens: 2_000, outputTokens: 300), model: fast) // verifier
        }
        return total
    }

    /// Stages that can be turned off (stage 10 writes the plan, so it always runs).
    nonisolated static let skippableStageIDs: [Int] = Array(1...9)

    nonisolated static func cleanSkip(_ skip: Set<Int>) -> Set<Int> { skip.intersection(skippableStageIDs) }

    /// `resume`: an analysis that was interrupted (the app was closed or iOS stopped it). Its finished stages are
    /// kept — they were already paid for — and only the missing ones run, with fresh prices.
    func start(instrument: Instrument, profile: HoldingProfile, skip: Set<Int> = [], context: Context, resume: AnalysisRun? = nil) {
        guard !isRunning else { return }
        let skip = Self.cleanSkip(skip)
        stageStatus = Dictionary(uniqueKeysWithValues: StageSpec.all.map { ($0.id, skip.contains($0.id) ? .skipped : .pending) })
        runningCost = 0
        run = AnalysisRun(id: resume?.id ?? UUID(), instrument: instrument, profile: profile, startedAt: resume?.startedAt ?? Date(),
                          finishedAt: nil, lastPrice: nil, stages: [], composite: nil, verdict: nil, vetoes: [], plan: nil,
                          verifierNotes: [], totalCostUSD: 0, promptVersion: StageSpec.promptVersion, featurePackHash: "")
        let carried = resume.map { Self.carriedStages($0) } ?? [:]
        // A few extra minutes from iOS if you switch apps while it runs (the rest is kept by the checkpoints).
        let background = UIApplication.shared.beginBackgroundTask(withName: "analysis")
        task = Task {
            await execute(instrument: instrument, profile: profile, skip: skip, context: context, carried: carried)
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    /// The finished stages 1–9 of an interrupted run (stage 10 always runs again: it needs today's price).
    nonisolated static func carriedStages(_ run: AnalysisRun) -> [Int: StageResult] {
        var out: [Int: StageResult] = [:]
        for s in run.stages where s.stage <= 9 && s.status == .done { out[s.stage] = s }
        return out
    }

    /// Runs to completion and returns the saved run (used by Hot trades). Honours task cancellation.
    func runAndWait(instrument: Instrument, profile: HoldingProfile, skip: Set<Int> = [], context: Context) async -> AnalysisRun? {
        guard !isRunning else { return nil }
        let skip = Self.cleanSkip(skip)
        stageStatus = Dictionary(uniqueKeysWithValues: StageSpec.all.map { ($0.id, skip.contains($0.id) ? .skipped : .pending) })
        runningCost = 0
        run = AnalysisRun(id: UUID(), instrument: instrument, profile: profile, startedAt: Date(), finishedAt: nil,
                          lastPrice: nil, stages: [], composite: nil, verdict: nil, vetoes: [], plan: nil,
                          verifierNotes: [], totalCostUSD: 0, promptVersion: StageSpec.promptVersion, featurePackHash: "")
        await execute(instrument: instrument, profile: profile, skip: skip, context: context)
        return phase == .done ? run : nil
    }

    func cancel() {
        task?.cancel()
        phase = .failed("Cancelled.")
    }

    // MARK: - Pipeline

    private func execute(instrument: Instrument, profile: HoldingProfile, skip: Set<Int>, context: Context,
                         carried: [Int: StageResult] = [:]) async {
        // Pro mode: every flag is false when it is off, and then nothing below differs from the classic run.
        let pro = context.settings.pro
        let proPlan = pro.plan && ProPlan.applies(to: profile)
        let stageSpecs = pro.stages || proPlan ? ProStages.specs(profile: profile, facts: pro.stages, plan: proPlan) : StageSpec.all
        let promptVersion = pro.stages ? ProStages.promptVersion : StageSpec.promptVersion
        if pro.any {
            run?.pro = pro
            run?.promptVersion = promptVersion
        }

        // 1. Data → feature packs (computed in code).
        phase = .fetchingData
        let proState = await Self.proMarket(for: instrument, pro: pro, market: context.market)
        run?.proMarket = proState
        var packs: [Timeframe: String] = [:]
        var featureIDs = Set<String>()
        var snapshots: [Timeframe: FeatureEngine.Snapshot] = [:]
        var lastCandle: Candle?
        var planCandles: [Candle] = []
        var dataErrors: [String] = []
        for tf in [Timeframe.mo1, .w1, .d1, .h1, .m15] {
            do {
                let candles = try await context.market.candles(for: instrument, timeframe: tf)
                if tf == profile.planTimeframe { planCandles = candles }
                if tf == .d1 || lastCandle == nil || (candles.last?.time ?? .distantPast) > (lastCandle?.time ?? .distantPast) {
                    if let l = candles.last { lastCandle = l }
                }
                let pack: ProPack? = pro.stages ? Self.proPack(candles, timeframe: tf, instrument: instrument, market: proState) : nil
                if let snap = await Task.detached(priority: .userInitiated, operation: { FeatureEngine.snapshot(candles, timeframe: tf, pro: pack) }).value {
                    snapshots[tf] = snap
                    packs[tf] = FeatureEngine.featurePackJSON(snap, instrument: instrument)
                    featureIDs.formUnion(snap.features.map(\.id))
                }
            } catch {
                dataErrors.append("\(tf.label): \(error.localizedDescription)")
            }
            if Task.isCancelled { return }
        }
        guard !packs.isEmpty, let lastCandle else {
            phase = .failed(dataErrors.first ?? "No price data for this product.")
            return
        }
        run?.lastPrice = lastCandle.close
        run?.featurePackHash = String(packs.values.sorted().joined().hashValue, radix: 16)

        // 2. Stages 1–9, two at a time (keeps within typical new-account rate limits).
        phase = .runningStages
        var results: [StageResult] = StageSpec.all.filter { skip.contains($0.id) }.map { StageResult.skipped($0.id, name: $0.name) }
        let specs = stageSpecs.filter { $0.id <= 9 && !skip.contains($0.id) }
        let settings = context.settings
        // Slow-changing stages (news, events, leadership, history, sector, connected products) are reused from a
        // recent analysis of the same product and profile — cheaper repeat analyses and Hot-trades scans.
        let reused = Self.reusableStages(for: instrument, profile: profile, hours: settings.stageReuseHours,
                                         runs: context.store.runs, now: Date(),
                                         windows: pro.reuse ? ProStages.reuseHours : [:],
                                         promptVersion: promptVersion).filter { !skip.contains($0.key) }
            .merging(carried.filter { !skip.contains($0.key) }) { _, kept in kept }
        for s in reused.values { stageStatus[s.stage] = .done }
        // Stages kept from an interrupted run were paid for in that run, so they count in this one's cost.
        runningCost += carried.values.reduce(0) { $0 + $1.costUSD }
        run?.stages = reused.values.sorted { $0.stage < $1.stage }
        if !carried.isEmpty, let run { context.store.checkpoint(run) }
        // Build every job on the main actor first; child tasks receive only Sendable values.
        let jobs: [(spec: StageSpec, prompt: String, ref: ModelRef?, runs: Int)] = specs.filter { reused[$0.id] == nil }.map { spec in
            (spec,
             Prompts.user(spec: spec, instrument: instrument, profile: profile, lastPrice: lastCandle.close,
                          packs: packs, priorStages: [], today: Date()),
             settings.tierAssignments[spec.tier],
             pro.stages && ProStages.medianStages.contains(spec.id) ? ProStages.medianRuns : 1)
        }
        let ids = featureIDs
        let repairRef = settings.tierAssignments[.fast]
        var abortReason: String?
        await withTaskGroup(of: StageResult.self) { group in
            var next = 0
            while next < min(2, jobs.count) {
                let job = jobs[next]
                stageStatus[job.spec.id] = .running
                group.addTask { await AnalysisEngine.runStage(job.spec, prompt: job.prompt, ref: job.ref, repairRef: repairRef, featureIDs: ids, runs: job.runs) }
                next += 1
            }
            var fresh: [StageResult] = []
            for await result in group {
                results.append(result)
                fresh.append(result)
                stageStatus[result.stage] = result.status
                runningCost += result.costUSD
                run?.stages = (results + reused.values).sorted { $0.stage < $1.stage }
                run?.totalCostUSD = runningCost
                // Saved after every stage, so closing the app never throws paid stages away.
                if let run { context.store.checkpoint(run) }
                // Stop early when the first two stages hit the same request/key error — the rest would too.
                if fresh.count == 2, fresh.allSatisfy({ $0.status == .unavailable }),
                   let reason = fresh.first?.summary, reason == fresh.last?.summary,
                   reason.hasPrefix("Provider error 4") || reason.contains("rejected this key") {
                    abortReason = reason
                }
                if abortReason != nil {
                    while next < jobs.count {
                        let skipped = StageResult.unavailable(jobs[next].spec.id, name: jobs[next].spec.name,
                                                              reason: "Skipped — \(abortReason!)")
                        results.append(skipped)
                        stageStatus[skipped.stage] = .unavailable
                        next += 1
                    }
                    run?.stages = results.sorted { $0.stage < $1.stage }
                    continue
                }
                if next < jobs.count, !Task.isCancelled {
                    let job = jobs[next]
                    stageStatus[job.spec.id] = .running
                    group.addTask { await AnalysisEngine.runStage(job.spec, prompt: job.prompt, ref: job.ref, repairRef: repairRef, featureIDs: ids, runs: job.runs) }
                    next += 1
                }
            }
        }
        if Task.isCancelled { return }
        results.append(contentsOf: reused.values)
        run?.stages = results.sorted { $0.stage < $1.stage }
        if let abortReason {
            results.append(StageResult.unavailable(10, name: StageSpec.spec(10).name, reason: "Skipped — \(abortReason)"))
            stageStatus[10] = .unavailable
            run?.stages = results.sorted { $0.stage < $1.stage }
            run?.composite = 500
            run?.verdict = Verdict.noTrade.rawValue
            run?.scoringVersion = Scoring.version
            run?.vetoes = ["The AI provider rejected the request: \(abortReason)"]
            run?.totalCostUSD = runningCost
            run?.finishedAt = Date()
            if let run { context.store.save(run) }
            phase = .done
            return
        }

        // 3. Stage 10.
        phase = .finalStage
        let spec10 = stageSpecs.first { $0.id == 10 } ?? StageSpec.spec(10)
        stageStatus[10] = .running
        let prompt10 = Prompts.user(spec: spec10, instrument: instrument, profile: profile, lastPrice: lastCandle.close,
                                    packs: packs, priorStages: results, today: Date(),
                                    canShort: !Scoring.cannotHoldShort(instrument, profile: profile))
        let final = await Self.runStage(spec10, prompt: prompt10, ref: settings.tierAssignments[.deep],
                                        repairRef: settings.tierAssignments[.fast], featureIDs: featureIDs)
        results.append(final)
        stageStatus[10] = final.status
        runningCost += final.costUSD
        run?.stages = results.sorted { $0.stage < $1.stage }

        // 4. Trade plan in code, then an independent verifier.
        phase = .verifying
        let planSnap = snapshots[profile.planTimeframe] ?? snapshots[.d1] ?? snapshots.values.first
        let atr = planSnap?.features.first { $0.id.hasSuffix(".ATR14") }?.value
        var plan: TradePlan?
        if final.status == .done, let side = final.extra["side"], side == "long" || side == "short",
           let lo = final.extra["entry_low"].flatMap(Double.init), let hi = final.extra["entry_high"].flatMap(Double.init),
           let stop = final.extra["stop_loss"].flatMap(Double.init) {
            let days = final.extra["holding_days"].flatMap(Double.init).map { Int($0) } ?? profile.maxHoldingDays
            if proPlan {
                // Pro plan shape: stop never closer than 1.5 ATR, one target at 2R (or half there, then a trail),
                // and the full time limit of the holding style.
                let limit = ProPlan.holdingDays(ai: days, profile: profile)
                plan = TradePlanner.build(.init(side: side, entryLow: lo, entryHigh: hi, stopLoss: stop, holdingDays: limit,
                                                invalidation: final.extra["invalidation"] ?? "", rationale: final.summary),
                                          lastPrice: lastCandle.close, atr: atr, tick: instrument.tickSize,
                                          stages: pro.ladder.stages, minStopATR: ProPlan.minStopATR,
                                          badge: ProPlan.badge(profile: profile, days: limit))
                if let p = plan, let room = ProPlan.roomNote(zones: planSnap?.zones ?? [], long: p.side == "long", entry: p.entryMid,
                                                             risk: p.riskPerUnit, target: p.takeProfits.first?.price) {
                    plan?.notes = (p.notes ?? []) + [room]
                }
            } else {
                plan = TradePlanner.build(.init(side: side, entryLow: lo, entryHigh: hi, stopLoss: stop,
                                                holdingDays: min(days, profile.maxHoldingDays),
                                                invalidation: final.extra["invalidation"] ?? "", rationale: final.summary),
                                          lastPrice: lastCandle.close, atr: atr, tick: instrument.tickSize)
            }
        }
        var verifierNotes: [String] = []
        if var p = plan, let fastRef = settings.tierAssignments[.fast] {
            let facts = planSnap.map { FeatureEngine.featurePackJSON($0, instrument: instrument) } ?? ""
            let fixed: String? = proPlan
                ? "Set by the app's fixed rules — do not flag these: the time limit of \(p.holdingDays) days, the target at exactly twice the risk, and a stop exactly \(ProPlan.minStopATR) ATR from the entry (the minimum distance)."
                : nil
            let (ok, issues, cost) = await Self.verify(plan: p, instrument: instrument, lastPrice: lastCandle.close, facts: facts, ref: fastRef,
                                                       note: fixed)
            runningCost += cost
            verifierNotes = issues
            if !ok, !issues.isEmpty {
                p.issues.append(contentsOf: issues.prefix(3).map { "Verifier: \($0)" })
                plan = p
            }
        }

        // 5. Score, checks and verdict (code only), then the plan's history replay (information only), save.
        let evaluation = Scoring.evaluate(stages: results, plan: plan, lastCandleAge: Date().timeIntervalSince(lastCandle.time),
                                          profile: profile, instrument: instrument,
                                          eventBlockDays: proPlan ? ProPlan.eventBlockDays : nil)
        var baseRate: PlanReplay.BaseRate?
        if let plan, let atr, atr > 0, snapshots[profile.planTimeframe] != nil, !planCandles.isEmpty {
            let stopATR = min(max(plan.riskPerUnit / atr, 0.25), 6)
            let horizon = PlanReplay.horizonBars(days: plan.holdingDays, timeframe: profile.planTimeframe, instrument: instrument)
            let cost = PlanReplay.roundTripCostPct(instrument)
            let candles = planCandles
            let side = plan.side
            let shape: ProLadder? = proPlan ? pro.ladder : nil
            baseRate = await Task.detached(priority: .userInitiated) {
                PlanReplay.baseRate(candles, side: side, stopATR: stopATR, horizon: horizon, costPct: cost, shape: shape)
            }.value
        }
        run?.composite = evaluation.composite
        run?.verdict = evaluation.verdict.rawValue
        run?.vetoes = evaluation.vetoes + dataErrors.map { "Data: \($0)" }
        run?.cautions = evaluation.cautions
        run?.scoringVersion = Scoring.version
        run?.checks = evaluation.checks
        run?.grade = evaluation.grade
        run?.lean = evaluation.lean
        run?.evidence = evaluation.consensus.evidence
        run?.baseRate = baseRate
        run?.watchLevels = Scoring.watchLevels(zones: planSnap?.zones ?? [], lastPrice: lastCandle.close,
                                               lean: evaluation.lean ?? evaluation.side, currency: instrument.currency,
                                               includeShort: !Scoring.cannotHoldShort(instrument, profile: profile))
        run?.plan = plan
        run?.atr = atr
        run?.planTimeframe = profile.planTimeframe
        if let planSnap { run?.watchBaseline = WatchParams(planSnap, price: lastCandle.close) }
        run?.verifierNotes = verifierNotes
        run?.totalCostUSD = runningCost
        run?.finishedAt = Date()
        if let run { context.store.save(run) }
        phase = .done
    }

    // MARK: - Stage reuse

    nonisolated static let reusableStageIDs: [Int] = [1, 2, 3, 4, 7, 8]

    /// Completed stages from the newest analysis of the same product and profile within `hours`, made with the
    /// same prompts. Never chains (a reused stage is not reused again) and counts no cost.
    ///
    /// `windows` (Pro mode → Longer reuse): hours per stage for the stages that change slowly — leadership and
    /// long-term history a month, the sector a week; stages not listed keep `hours`. `promptVersion`: only runs
    /// made with the same prompts are reused, so classic and Pro stages never mix.
    nonisolated static func reusableStages(for instrument: Instrument, profile: HoldingProfile, hours: Int,
                                           runs: [AnalysisRun], now: Date, windows: [Int: Int] = [:],
                                           promptVersion: String = StageSpec.promptVersion) -> [Int: StageResult] {
        guard hours > 0 else { return [:] }
        let longest = max(hours, windows.values.max() ?? 0)
        let cutoff = now.addingTimeInterval(-Double(longest) * 3600)
        let recent = runs.filter {
            $0.instrument.id == instrument.id && $0.profile == profile && $0.startedAt >= cutoff && $0.startedAt <= now
                && $0.finishedAt != nil && $0.promptVersion == promptVersion
        }.sorted { $0.startedAt > $1.startedAt }
        var out: [Int: StageResult] = [:]
        for id in reusableStageIDs {
            let limit = now.addingTimeInterval(-Double(windows[id] ?? hours) * 3600)
            for source in recent where source.startedAt >= limit {
                guard var s = source.stages.first(where: { $0.stage == id && $0.status == .done }),
                      s.extra["reusedFrom"] == nil else { continue }
                let elapsedDays = Int(now.timeIntervalSince(source.startedAt) / 86_400)
                for key in ["next_major_event_days", "next_macro_event_days"] {
                    if let d = s.extra[key].flatMap(Int.init) { s.extra[key] = String(max(d - elapsedDays, 0)) }
                }
                s.extra["reusedFrom"] = source.id.uuidString
                s.costUSD = 0
                s.usage = AIUsage()
                s.warnings.insert("Reused from the analysis of \(source.startedAt.formatted(date: .abbreviated, time: .shortened)) — no new AI cost.", at: 0)
                out[id] = s
                break
            }
        }
        return out
    }

    // MARK: - Pro mode helpers

    /// NIFTY 50's own trend from its daily candles (nil when they can't be loaded).
    static func niftyState(market: MarketStore) async -> ProMarketState? {
        guard let nifty = try? await market.candles(for: ProMarketState.nifty, timeframe: .d1) else { return nil }
        let unfinished = FeatureEngine.lastBarInProgress(nifty.last, timeframe: .d1, instrument: ProMarketState.nifty)
        return ProMarketState.from(nifty: nifty, lastBarInProgress: unfinished)
    }

    /// Pro mode → Market line, for one Indian share: NIFTY's trend now, plus how many stocks were above their
    /// 50-day average in the last scan (when that scan is recent). Nil when the part is off or does not apply.
    static func proMarket(for instrument: Instrument, pro: ProFlags, market: MarketStore) async -> ProMarketState? {
        guard pro.market, ProMarketState.applies(to: instrument) else { return nil }
        var state = await niftyState(market: market)
        if let table = ProTable.load(), table.fresh {
            if state == nil { state = ProMarketState(at: Date()) }
            state?.breadth = table.breadth
            state?.breadthCount = table.count
            state?.breadthAt = table.at
        }
        return state
    }

    /// Pro mode → Stage facts: what a feature pack needs to know beyond the candles themselves.
    static func proPack(_ candles: [Candle], timeframe tf: Timeframe, instrument: Instrument, market state: ProMarketState?) -> ProPack {
        var pack = ProPack(lastBarInProgress: FeatureEngine.lastBarInProgress(candles.last, timeframe: tf, instrument: instrument),
                           market: state)
        if tf == .d1, let table = ProTable.load(), table.fresh, let rank = table.percentile[instrument.symbol] {
            pack.strengthPercentile = rank
            pack.tableUniverse = table.universe
            pack.tableAt = table.at
        }
        return pack
    }

    // MARK: - One stage (off the main actor)

    /// Pro mode → Stage facts: the same stage asked `runs` times, one after the other; the middle score counts.
    /// One answer alone moved by several points on identical data.
    nonisolated static func runStage(_ spec: StageSpec, prompt: String, ref: ModelRef?, repairRef: ModelRef?,
                                     featureIDs: Set<String>, runs: Int) async -> StageResult {
        guard runs > 1 else {
            return await runStage(spec, prompt: prompt, ref: ref, repairRef: repairRef, featureIDs: featureIDs)
        }
        var all: [StageResult] = []
        for _ in 0..<runs {
            if Task.isCancelled { break }
            let r = await runStage(spec, prompt: prompt, ref: ref, repairRef: repairRef, featureIDs: featureIDs)
            all.append(r)
            // No model, no key or a rejected request fails the same way every time.
            if r.status == .unavailable, r.costUSD == 0 { break }
        }
        return ProStages.middle(all) ?? .unavailable(spec.id, name: spec.name, reason: "Cancelled.")
    }

    nonisolated static func runStage(_ spec: StageSpec, prompt: String, ref: ModelRef?, repairRef: ModelRef?,
                                     featureIDs: Set<String>) async -> StageResult {
        guard let ref else { return .unavailable(spec.id, name: spec.name, reason: "No \(spec.tier.title) model selected.") }
        guard let key = try? KeychainStore().get(ref.provider.keychainAccount) else {
            return .unavailable(spec.id, name: spec.name, reason: "No \(ref.provider.displayName) key.")
        }
        let useSearch = spec.webSearch && ref.provider == .anthropic
        let request = AIRequest(system: Prompts.system, user: prompt, maxTokens: spec.maxTokens,
                                webSearch: useSearch, maxSearches: spec.maxSearches,
                                jsonSchema: useSearch ? nil : Prompts.schema(forStage: spec.id, fundamentals: spec.fundamentals))
        var usage = AIUsage()
        var costUSD = 0.0
        var notes: [String] = []
        let response: AIResponse
        do {
            response = try await ref.provider.chatClient.complete(request, model: ref.modelID, apiKey: key)
        } catch {
            return .unavailable(spec.id, name: spec.name, reason: error.localizedDescription)
        }
        usage = response.usage
        costUSD = Pricing.cost(usage, model: ref.modelID)
        if response.stopReason == "max_tokens" { notes.append("The model's answer hit the length limit and was cut off.") }

        var obj = try? StageParser.extractObject(response.text)
        if obj == nil || obj?["score"] == nil {
            // Cheap repair: a Fast model reformats the draft with guaranteed JSON — no new searches, no new facts.
            if let repairRef, let repairKey = try? KeychainStore().get(repairRef.provider.keychainAccount) {
                let fix = AIRequest(system: Prompts.repairSystem, user: Prompts.repairUser(stage: spec.id, draft: response.text),
                                    maxTokens: 3000, jsonSchema: Prompts.schema(forStage: spec.id, fundamentals: spec.fundamentals))
                if let repaired = try? await repairRef.provider.chatClient.complete(fix, model: repairRef.modelID, apiKey: repairKey) {
                    costUSD += Pricing.cost(repaired.usage, model: repairRef.modelID)
                    usage = usage + repaired.usage
                    if let o = try? StageParser.extractObject(repaired.text), o["score"] != nil {
                        obj = o
                        notes.append("Answer was reformatted by \(repairRef.modelID) (no new facts added).")
                    }
                }
            }
        }
        guard let obj, obj["score"] != nil else {
            var failed = StageResult.unavailable(spec.id, name: spec.name,
                                                 reason: response.stopReason == "max_tokens"
                                                    ? "The answer was cut off before it finished."
                                                    : "The model did not return a usable answer.")
            failed.provider = ref.provider
            failed.model = ref.modelID
            failed.usage = usage
            failed.costUSD = costUSD
            failed.rawOutput = response.text
            return failed
        }
        let (core, warnings) = StageParser.validate(obj, spec: spec, allowedFeatureIDs: featureIDs,
                                                    searched: response.searchedSources,
                                                    searchAvailable: response.searchAvailable)
        return StageResult(stage: spec.id, name: spec.name, status: .done, score: core.score, direction: core.direction,
                           confidence: core.confidence, summary: core.summary, reasons: core.reasons,
                           sources: core.sources, warnings: notes + warnings, provider: ref.provider, model: ref.modelID,
                           usedWebSearch: useSearch, usage: usage, costUSD: costUSD,
                           rawOutput: response.text, extra: core.extra)
    }

    nonisolated static func verify(plan: TradePlan, instrument: Instrument, lastPrice: Double, facts: String,
                                   ref: ModelRef, note: String? = nil) async -> (ok: Bool, issues: [String], cost: Double) {
        guard let key = try? KeychainStore().get(ref.provider.keychainAccount) else { return (true, [], 0) }
        var user = Prompts.verifierUser(plan: plan, instrument: instrument, lastPrice: lastPrice, facts: facts)
        if let note { user += "\n\n\(note)" }
        let request = AIRequest(system: Prompts.verifierSystem, user: user,
                                maxTokens: 600, jsonSchema: Prompts.verifierSchema)
        do {
            let response = try await ref.provider.chatClient.complete(request, model: ref.modelID, apiKey: key)
            let obj = try StageParser.extractObject(response.text)
            let ok = obj["ok"] as? Bool ?? true
            let issues = ((obj["issues"] as? [Any]) ?? []).compactMap { $0 as? String }
            return (ok, issues, Pricing.cost(response.usage, model: ref.modelID))
        } catch {
            return (true, ["Verifier unavailable: \(error.localizedDescription)"], 0)
        }
    }
}

/// Saves every run (with raw model output) as JSON in Application Support — the audit trail
/// and, from Milestone 8, the data for calibration.
@Observable
final class AnalysisStore {
    private(set) var runs: [AnalysisRun] = []
    /// Analyses that stopped before the end (the app was closed, iOS stopped it, or you pressed Stop), with the
    /// stages that had finished. Newest first.
    private(set) var interrupted: [AnalysisRun] = []

    /// How long an interrupted analysis can be resumed (its chart stages describe that day's prices).
    static let resumeHours = 24.0

    private static var dir: URL {
        let d = URL.applicationSupportDirectory.appending(path: "analyses", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static var partialDir: URL {
        let d = URL.applicationSupportDirectory.appending(path: "analyses-partial", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    init() { load() }

    /// The newest analysis of this product that can still be resumed.
    func resumable(for instrument: Instrument, now: Date = Date()) -> AnalysisRun? {
        interrupted.first {
            $0.instrument.id == instrument.id && now.timeIntervalSince($0.startedAt) < Self.resumeHours * 3600
                && $0.stages.contains { $0.status == .done }
        }
    }

    /// The newest finished analysis of this product.
    func latest(for instrument: Instrument) -> AnalysisRun? { runs.first { $0.instrument.id == instrument.id } }

    /// Keeps an unfinished analysis on disk after each stage.
    func checkpoint(_ run: AnalysisRun) {
        interrupted.removeAll { $0.id == run.id }
        interrupted.insert(run, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(run) {
            try? data.write(to: Self.partialDir.appending(path: "\(run.id.uuidString).json"), options: [.atomic, .completeFileProtection])
        }
    }

    func discardInterrupted(_ run: AnalysisRun) {
        interrupted.removeAll { $0.id == run.id }
        try? FileManager.default.removeItem(at: Self.partialDir.appending(path: "\(run.id.uuidString).json"))
    }

    func runs(for instrument: Instrument) -> [AnalysisRun] {
        runs.filter { $0.instrument.id == instrument.id }
    }

    var monthToDateCost: Double {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? .distantPast
        return runs.filter { $0.startedAt >= start }.reduce(0) { $0 + $1.totalCostUSD }
    }

    func save(_ run: AnalysisRun) {
        discardInterrupted(run)
        runs.removeAll { $0.id == run.id }
        runs.insert(run, at: 0)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(run) {
            try? data.write(to: Self.dir.appending(path: "\(run.id.uuidString).json"), options: [.atomic, .completeFileProtection])
        }
    }

    func delete(_ run: AnalysisRun) {
        runs.removeAll { $0.id == run.id }
        try? FileManager.default.removeItem(at: Self.dir.appending(path: "\(run.id.uuidString).json"))
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)) ?? []
        runs = files.compactMap { try? decoder.decode(AnalysisRun.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
        let partials = (try? FileManager.default.contentsOfDirectory(at: Self.partialDir, includingPropertiesForKeys: nil)) ?? []
        let finished = Set(runs.map(\.id))
        for url in partials {
            guard let r = try? decoder.decode(AnalysisRun.self, from: Data(contentsOf: url)),
                  !finished.contains(r.id), Date().timeIntervalSince(r.startedAt) < 7 * 86_400 else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            interrupted.append(r)
        }
        interrupted.sort { $0.startedAt > $1.startedAt }
    }
}
