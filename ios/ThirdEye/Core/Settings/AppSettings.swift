import Foundation
import Observation

/// Non-secret preferences. Persisted in UserDefaults for M1; moves to SwiftData + CloudKit in M2.
/// Never store keys or tokens here.
@Observable
final class AppSettings {
    private enum Keys {
        static let theme = "settings.theme"
        static let colorBlindSafe = "settings.colorBlindSafe"
        static let relockSeconds = "settings.relockSeconds"
        static let tierAssignments = "settings.tierAssignments"
        static let paperMode = "settings.paperMode"
        static let redAlerts = "settings.redAlerts"
        static let topMovers = "settings.topMovers"
        static let hideLockScreenPnL = "settings.hideLockScreenPnL"
        static let riskPercent = "settings.riskPercent"
        static let capital = "settings.capitalByCurrency"
        static let hotMarket = "settings.hotMarket"
        static let hotProfile = "settings.hotProfile"
        static let hotCandidates = "settings.hotCandidates"
        static let hotFullAnalyses = "settings.hotFullAnalyses"
        static let hotIndiaUniverse = "settings.hotIndiaUniverse"
        static let stageReuseHours = "settings.stageReuseHours"
        static let weeklyLossLimitR = "settings.weeklyLossLimitR"
        static let maxOpenRiskPercent = "settings.maxOpenRiskPercent"
        static let skippedStages = "settings.skippedStagesByProfile"
        static let autoAIReview = "settings.autoAIReview"
        static let aiMondaysOnly = "settings.aiMondaysOnly"
        static let topMoversAI = "settings.topMoversAI"
        static let watchNotifications = "settings.watchNotifications"
        static let autoImportUpstox = "settings.autoImportUpstox"
        static let skin = "settings.skin"
        static let skinDim = "settings.skinDim"
        static let glassLook = "settings.glassLook"
        static let skinPhotoVersion = "settings.skinPhotoVersion"
        static let extraSearchEnabled = "settings.extraSearch.enabled"
        static let extraSuggestPercent = "settings.extraSearch.suggestPercent"
        static let extraVIXSizing = "settings.extraSearch.vixSizing"
        static let extraConflictWarnings = "settings.extraSearch.conflictWarnings"
    }

    private let defaults: UserDefaults

    var theme: AppTheme {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }

    /// Blue/orange instead of green/red for up/down.
    var colorBlindSafe: Bool {
        didSet { defaults.set(colorBlindSafe, forKey: Keys.colorBlindSafe) }
    }

    var relockSeconds: Int {
        didSet { defaults.set(relockSeconds, forKey: Keys.relockSeconds) }
    }

    /// Paper-trading is the default. Real-money mode requires Face ID to enable (M5).
    var paperMode: Bool {
        didSet { defaults.set(paperMode, forKey: Keys.paperMode) }
    }

    /// Something urgent turns the whole app red until it is fixed or acknowledged (0.21).
    var redAlerts: Bool {
        didSet { defaults.set(redAlerts, forKey: Keys.redAlerts) }
    }

    /// After the close, find the day's top 3 NIFTY 200 gainers and ask the AI why (one call with web search).
    var topMovers: Bool {
        didSet { defaults.set(topMovers, forKey: Keys.topMovers) }
    }

    var hideLockScreenPnL: Bool {
        didSet { defaults.set(hideLockScreenPnL, forKey: Keys.hideLockScreenPnL) }
    }

    /// Risk per trade for position sizing (spec default 1 %, max 2 %).
    var riskPercent: Double {
        didSet { defaults.set(riskPercent, forKey: Keys.riskPercent) }
    }

    /// Trading capital per currency (never converted between currencies).
    var capital: [String: Double] {
        didSet { defaults.set(capital, forKey: Keys.capital) }
    }

    /// Market and holding style for Hot trades.
    var hotMarket: HotMarket {
        didSet { defaults.set(hotMarket.rawValue, forKey: Keys.hotMarket) }
    }

    var hotProfile: HoldingProfile {
        didSet { defaults.set(hotProfile.rawValue, forKey: Keys.hotProfile) }
    }

    /// How many shortlisted products get the full 10-stage analysis (3 or 5).
    var hotCandidates: Int {
        didSet { defaults.set(hotCandidates, forKey: Keys.hotCandidates) }
    }

    /// India hot-trades scan: NIFTY 50, 100 or 200.
    var hotIndiaUniverse: IndiaUniverse {
        didSet { defaults.set(hotIndiaUniverse.rawValue, forKey: Keys.hotIndiaUniverse) }
    }

    /// How many of the quick-checked picks get the full 10-stage analysis (1–3).
    var hotFullAnalyses: Int {
        didSet { defaults.set(hotFullAnalyses, forKey: Keys.hotFullAnalyses) }
    }

    /// Reuse news/events/context stages from an analysis of the same product within this many hours (0 = off).
    var stageReuseHours: Int {
        didSet { defaults.set(stageReuseHours, forKey: Keys.stageReuseHours) }
    }

    /// Risk guard: pause suggestion after losing this many R in 7 days, and the cap on total open risk (% of capital).
    var weeklyLossLimitR: Double {
        didSet { defaults.set(weeklyLossLimitR, forKey: Keys.weeklyLossLimitR) }
    }

    var maxOpenRiskPercent: Double {
        didSet { defaults.set(maxOpenRiskPercent, forKey: Keys.maxOpenRiskPercent) }
    }

    var tierAssignments: [ModelTier: ModelRef] {
        didSet { saveAssignments() }
    }

    /// Stages the user turned off, per holding profile (stage 10 can't be skipped).
    var skippedStagesByProfile: [String: [Int]] {
        didSet { defaults.set(skippedStagesByProfile, forKey: Keys.skippedStages) }
    }

    func skippedStages(for profile: HoldingProfile) -> Set<Int> {
        Set(skippedStagesByProfile[profile.rawValue] ?? []).intersection(1...9)
    }

    func setSkipped(_ skip: Set<Int>, for profile: HoldingProfile) {
        skippedStagesByProfile[profile.rawValue] = skip.intersection(1...9).sorted()
    }

    /// Trade watch: ask the AI to re-check an open trade automatically when its parameters change.
    var autoAIReview: Bool {
        didSet { defaults.set(autoAIReview, forKey: Keys.autoAIReview) }
    }

    /// Less AI (0.28.0): automatic AI re-checks run at most once a week per trade, on Monday (IST).
    /// The buttons that ask the AI on purpose are not affected.
    var aiMondaysOnly: Bool {
        didSet { defaults.set(aiMondaysOnly, forKey: Keys.aiMondaysOnly) }
    }

    /// Top movers: explain the day's three biggest gainers with one AI call (web search). Off = the list only, free.
    var topMoversAI: Bool {
        didSet { defaults.set(topMoversAI, forKey: Keys.topMoversAI) }
    }

    /// Upstox: add fills that match a Third Eye trade automatically.
    var autoImportUpstox: Bool {
        didSet { defaults.set(autoImportUpstox, forKey: Keys.autoImportUpstox) }
    }

    /// Wallpaper skin behind every screen (Winamp-style); .none = the theme's own background.
    var skin: Skin {
        didSet { defaults.set(skin.rawValue, forKey: Keys.skin) }
    }

    /// 0 … 0.7 black over the wallpaper.
    var skinDim: Double {
        didSet { defaults.set(skinDim, forKey: Keys.skinDim) }
    }

    /// Cards and rows as Liquid Glass over a soft backdrop, on every screen (0.23). A skin always uses glass.
    var glassLook: GlassLook {
        didSet { defaults.set(glassLook.rawValue, forKey: Keys.glassLook) }
    }

    /// Bumped when the user picks a new photo, so cached images refresh.
    var skinPhotoVersion: Int {
        didSet { defaults.set(skinPhotoVersion, forKey: Keys.skinPhotoVersion) }
    }

    /// Trade watch: notify on this iPhone when a trade's parameters change.
    var watchNotifications: Bool {
        didSet { defaults.set(watchNotifications, forKey: Keys.watchNotifications) }
    }

    // MARK: Extra Search (0.15.0) — off by default; when off, nothing below changes anything in the app.

    /// Main switch. Off = Third Eye works exactly as before.
    var extraSearchEnabled: Bool {
        didSet { defaults.set(extraSearchEnabled, forKey: Keys.extraSearchEnabled) }
    }

    /// Suggest an Extra Search when the planned position is at least this % of capital (0 = never suggest).
    var extraSuggestPercent: Double {
        didSet { defaults.set(extraSuggestPercent, forKey: Keys.extraSuggestPercent) }
    }

    /// Show India VIX size advice when saving a trade (advice only — the quantity is never changed for you).
    var extraVIXSizing: Bool {
        didSet { defaults.set(extraVIXSizing, forKey: Keys.extraVIXSizing) }
    }

    /// Show a free, code-computed warning when stage groups disagree.
    var extraConflictWarnings: Bool {
        didSet { defaults.set(extraConflictWarnings, forKey: Keys.extraConflictWarnings) }
    }

    var showExtraVIX: Bool { extraSearchEnabled && extraVIXSizing }
    var showExtraConflicts: Bool { extraSearchEnabled && extraConflictWarnings }

    // MARK: Pro mode (0.19.0) — off by default; when off, nothing below changes anything in the app.

    /// Main switch. Off = Third Eye works exactly as 0.18.4 did.
    var proMode: Bool {
        didSet { defaults.set(proMode, forKey: ProFlags.Key.mode) }
    }

    /// Charges on every plan and fill, minimum position.
    var proCharges: Bool {
        didSet { defaults.set(proCharges, forKey: ProFlags.Key.charges) }
    }

    /// Stop never under 1.5 ATR, one target at 2R, 8-week limit, one GTT, no half-time exit.
    var proPlan: Bool {
        didSet { defaults.set(proPlan, forKey: ProFlags.Key.plan) }
    }

    var proLadder: ProLadder {
        didSet { defaults.set(proLadder.rawValue, forKey: ProFlags.Key.ladder) }
    }

    /// Grade and market in the suggested quantity; the real Upstox account value as capital.
    var proSizing: Bool {
        didSet { defaults.set(proSizing, forKey: ProFlags.Key.sizing) }
    }

    /// India scans ranked by 12-month strength.
    var proRanking: Bool {
        didSet { defaults.set(proRanking, forKey: ProFlags.Key.ranking) }
    }

    /// Paper-track both rankings and grade them.
    var proShadow: Bool {
        didSet { defaults.set(proShadow, forKey: ProFlags.Key.shadow) }
    }

    /// Market line from every stock plus NIFTY's own trend; half size in a weak market.
    var proMarket: Bool {
        didSet { defaults.set(proMarket, forKey: ProFlags.Key.market) }
    }

    /// Monthly investment list.
    var proInvest: Bool {
        didSet { defaults.set(proInvest, forKey: ProFlags.Key.invest) }
    }

    /// Extra facts for the stages, patterns as information only, completed bars, middle of three runs, fundamentals.
    var proStages: Bool {
        didSet { defaults.set(proStages, forKey: ProFlags.Key.stages) }
    }

    /// Leadership and history reused for a month, the sector for a week.
    var proReuse: Bool {
        didSet { defaults.set(proReuse, forKey: ProFlags.Key.reuse) }
    }

    /// A key level counts as broken only on a close.
    var proWatch: Bool {
        didSet { defaults.set(proWatch, forKey: ProFlags.Key.watch) }
    }

    /// The Pro parts that are active right now — everything false while Pro mode is off.
    var pro: ProFlags {
        guard proMode else { return .off }
        return ProFlags(charges: proCharges, plan: proPlan, sizing: proSizing, ranking: proRanking, shadow: proShadow,
                        market: proMarket, invest: proInvest, stages: proStages, reuse: proReuse, watch: proWatch,
                        ladder: proLadder)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        theme = AppTheme(rawValue: defaults.string(forKey: Keys.theme) ?? "") ?? .liquidGlass
        colorBlindSafe = defaults.bool(forKey: Keys.colorBlindSafe)
        let relock = defaults.integer(forKey: Keys.relockSeconds)
        relockSeconds = relock == 0 ? 30 : relock
        paperMode = defaults.object(forKey: Keys.paperMode) as? Bool ?? true
        redAlerts = defaults.object(forKey: Keys.redAlerts) as? Bool ?? true
        topMovers = defaults.object(forKey: Keys.topMovers) as? Bool ?? true
        hideLockScreenPnL = defaults.object(forKey: Keys.hideLockScreenPnL) as? Bool ?? false
        let risk = defaults.double(forKey: Keys.riskPercent)
        riskPercent = risk > 0 ? risk : 1
        capital = defaults.dictionary(forKey: Keys.capital) as? [String: Double] ?? [:]
        hotMarket = HotMarket(rawValue: defaults.string(forKey: Keys.hotMarket) ?? "") ?? .crypto
        hotProfile = HoldingProfile(rawValue: defaults.string(forKey: Keys.hotProfile) ?? "") ?? .swing
        let candidates = defaults.integer(forKey: Keys.hotCandidates)
        hotCandidates = candidates == 5 ? 5 : 3
        let full = defaults.integer(forKey: Keys.hotFullAnalyses)
        hotFullAnalyses = (1...3).contains(full) ? full : 2
        hotIndiaUniverse = IndiaUniverse(rawValue: defaults.string(forKey: Keys.hotIndiaUniverse) ?? "") ?? .nifty50
        stageReuseHours = defaults.object(forKey: Keys.stageReuseHours) as? Int ?? 12
        let lossLimit = defaults.double(forKey: Keys.weeklyLossLimitR)
        weeklyLossLimitR = lossLimit > 0 ? lossLimit : 3
        let openCap = defaults.double(forKey: Keys.maxOpenRiskPercent)
        maxOpenRiskPercent = openCap > 0 ? openCap : 6
        skippedStagesByProfile = defaults.dictionary(forKey: Keys.skippedStages) as? [String: [Int]] ?? [:]
        autoAIReview = defaults.object(forKey: Keys.autoAIReview) as? Bool ?? true
        aiMondaysOnly = defaults.object(forKey: Keys.aiMondaysOnly) as? Bool ?? true
        topMoversAI = defaults.object(forKey: Keys.topMoversAI) as? Bool ?? true
        watchNotifications = defaults.object(forKey: Keys.watchNotifications) as? Bool ?? true
        autoImportUpstox = defaults.object(forKey: Keys.autoImportUpstox) as? Bool ?? true
        skin = Skin(rawValue: defaults.string(forKey: Keys.skin) ?? "") ?? .none
        skinDim = defaults.object(forKey: Keys.skinDim) as? Double ?? 0.25
        glassLook = defaults.string(forKey: Keys.glassLook).flatMap(GlassLook.init(rawValue:)) ?? .clear
        skinPhotoVersion = defaults.integer(forKey: Keys.skinPhotoVersion)
        extraSearchEnabled = defaults.object(forKey: Keys.extraSearchEnabled) as? Bool ?? false
        extraSuggestPercent = defaults.object(forKey: Keys.extraSuggestPercent) as? Double ?? 10
        extraVIXSizing = defaults.object(forKey: Keys.extraVIXSizing) as? Bool ?? true
        extraConflictWarnings = defaults.object(forKey: Keys.extraConflictWarnings) as? Bool ?? true
        // Pro mode: the main switch is off until you turn it on; its parts are all on when you do.
        let proPart = { (key: String) in defaults.object(forKey: key) as? Bool ?? true }
        proMode = defaults.bool(forKey: ProFlags.Key.mode)
        proCharges = proPart(ProFlags.Key.charges)
        proPlan = proPart(ProFlags.Key.plan)
        proLadder = ProLadder(rawValue: defaults.string(forKey: ProFlags.Key.ladder) ?? "") ?? .single
        proSizing = proPart(ProFlags.Key.sizing)
        proRanking = proPart(ProFlags.Key.ranking)
        proShadow = proPart(ProFlags.Key.shadow)
        proMarket = proPart(ProFlags.Key.market)
        proInvest = proPart(ProFlags.Key.invest)
        proStages = proPart(ProFlags.Key.stages)
        proReuse = proPart(ProFlags.Key.reuse)
        proWatch = proPart(ProFlags.Key.watch)
        if let data = defaults.data(forKey: Keys.tierAssignments),
           let decoded = try? JSONDecoder().decode([String: ModelRef].self, from: data) {
            var map: [ModelTier: ModelRef] = [:]
            for (key, value) in decoded {
                if let tier = ModelTier(rawValue: key) { map[tier] = value }
            }
            tierAssignments = map
        } else {
            tierAssignments = [:]
        }
    }

    private func saveAssignments() {
        let encodable = Dictionary(uniqueKeysWithValues: tierAssignments.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(encodable) {
            defaults.set(data, forKey: Keys.tierAssignments)
        }
    }

    /// Fills only the tiers the user has not chosen yet.
    func fillMissingTiers(from models: [AIModelInfo]) {
        let suggestions = TierSuggester.defaultAssignments(from: models)
        var updated = tierAssignments
        for (tier, ref) in suggestions where updated[tier] == nil {
            updated[tier] = ref
        }
        if updated != tierAssignments { tierAssignments = updated }
    }
}
