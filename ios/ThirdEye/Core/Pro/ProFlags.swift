import Foundation

// MARK: - Pro mode (0.19.0)
//
// Extra safety checks and rules that were tested on 15 years of NIFTY 200 daily prices (research branch
// `research/india-backtest`). Everything here is OFF unless Settings → Pro mode is switched on; with Pro off every
// flag is false and the app behaves exactly as 0.18.4 did. Each part also has its own switch.

/// How a Pro plan takes its profit.
nonisolated enum ProLadder: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Everything out at 2R: one sell order (or one GTT with target and stop together).
    case single
    /// Half out at 2R, stop to breakeven, the rest trails 3 ATR below the highest high.
    case halfTrail

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: "One target at 2R"
        case .halfTrail: "Half at 2R, trail the rest"
        }
    }

    /// The number used by the take-profit picker (3 and 5 are the classic ladders).
    var stages: Int { self == .single ? 1 : 2 }
}

/// Which Pro parts are active right now. A plain value, so code that cannot see the settings object can be
/// handed one — and so tests can run every rule with Pro on or off.
nonisolated struct ProFlags: Hashable, Codable, Sendable {
    /// A1, A3 — charges on every plan and fill, minimum position.
    var charges = false
    /// A2, A4, A5, D2 — stop floor, one target at 2R, 8-week limit, one GTT, no half-time exit.
    var plan = false
    /// A6 — grade and market in the suggested size, real Upstox account value as capital.
    var sizing = false
    /// B1 — rank India scans by 12-month strength.
    var ranking = false
    /// B2 — paper-track both rankings and grade them.
    var shadow = false
    /// B3 — market line from all stocks plus NIFTY's own trend; half size in a weak market.
    var market = false
    /// B4 — monthly investment list.
    var invest = false
    /// C1, C2, C3, C4, C6 — facts and noise control for the ten stages.
    var stages = false
    /// C5 — keep slow-changing stages longer.
    var reuse = false
    /// D1 — a key level counts as broken only on a completed bar's close.
    var watch = false
    var ladder: ProLadder = .single

    private enum CodingKeys: String, CodingKey {
        case charges, plan, sizing, ranking, shadow, market, invest, stages, reuse, watch, ladder
    }

    static let off = ProFlags()
    static let all = ProFlags(charges: true, plan: true, sizing: true, ranking: true, shadow: true, market: true,
                              invest: true, stages: true, reuse: true, watch: true)

    var any: Bool { charges || plan || sizing || ranking || shadow || market || invest || stages || reuse || watch }

    /// Short list for the learning note and the report footer.
    var summary: String {
        var parts: [String] = []
        if charges { parts.append("charges") }
        if plan { parts.append("plan shape (\(ladder.title.lowercased()))") }
        if sizing { parts.append("sizing") }
        if ranking { parts.append("12-month ranking") }
        if shadow { parts.append("shadow tracking") }
        if market { parts.append("market line") }
        if invest { parts.append("investment list") }
        if stages { parts.append("stage facts") }
        if reuse { parts.append("longer reuse") }
        if watch { parts.append("close-only breaks") }
        return parts.isEmpty ? "off" : parts.joined(separator: ", ")
    }

    nonisolated enum Key {
        static let mode = "settings.pro.mode"
        static let charges = "settings.pro.charges"
        static let plan = "settings.pro.plan"
        static let sizing = "settings.pro.sizing"
        static let ranking = "settings.pro.ranking"
        static let shadow = "settings.pro.shadow"
        static let market = "settings.pro.market"
        static let invest = "settings.pro.invest"
        static let stages = "settings.pro.stages"
        static let reuse = "settings.pro.reuse"
        static let watch = "settings.pro.watch"
        static let ladder = "settings.pro.ladder"
    }

    /// The flags as saved in Settings — for the few places that have no settings object (the PC monitor payload).
    static func stored(_ d: UserDefaults = .standard) -> ProFlags {
        guard d.bool(forKey: Key.mode) else { return .off }
        func on(_ k: String) -> Bool { d.object(forKey: k) as? Bool ?? true }
        return ProFlags(charges: on(Key.charges), plan: on(Key.plan), sizing: on(Key.sizing), ranking: on(Key.ranking),
                        shadow: on(Key.shadow), market: on(Key.market), invest: on(Key.invest), stages: on(Key.stages),
                        reuse: on(Key.reuse), watch: on(Key.watch),
                        ladder: ProLadder(rawValue: d.string(forKey: Key.ladder) ?? "") ?? .single)
    }
}

extension ProFlags {
    /// Missing keys read as off, so a later build can add a switch without breaking saved analyses.
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ k: CodingKeys) -> Bool { (try? c.decodeIfPresent(Bool.self, forKey: k)) ?? false }
        self.init(charges: flag(.charges), plan: flag(.plan), sizing: flag(.sizing), ranking: flag(.ranking),
                  shadow: flag(.shadow), market: flag(.market), invest: flag(.invest), stages: flag(.stages),
                  reuse: flag(.reuse), watch: flag(.watch),
                  ladder: (try? c.decodeIfPresent(ProLadder.self, forKey: .ladder)) ?? .single)
    }
}
