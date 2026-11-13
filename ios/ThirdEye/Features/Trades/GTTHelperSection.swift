import SwiftUI

/// "What to type in Upstox": the GTT orders this trade should have for the shares held now, what Upstox has, and
/// the steps between the two. Recalculated from every Upstox check (so after each partial sale).
struct GTTHelperSection: View {
    @Environment(UpstoxSync.self) private var sync
    @Environment(TradeStore.self) private var trades
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(InvestmentStore.self) private var investments
    @Environment(\.palette) private var palette
    let trade: Trade
    let price: Double?

    var body: some View {
        if trade.instrument.provider == .upstox, trade.mode == .real, trade.status == .open {
            if let state = sync.brokerState(for: trade.instrument) {
                if let advice = GTTAdvisor.advise(trade, state: state, price: price) {
                    section(advice, at: state.at)
                }
            } else if !trade.isInvestment {
                Section {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label(sync.running ? "Reading Upstox…" : "Read my Upstox orders", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(sync.running || !market.upstoxLoggedIn)
                } header: {
                    Text("GTT orders at Upstox")
                } footer: {
                    Text(market.upstoxLoggedIn ? "Shows the exact GTT orders this trade should have and how they differ from what Upstox has."
                                               : "Log in to Upstox (Settings → Market data) to compare your GTT orders with this plan.")
                }
            }
        }
    }

    private func refresh() async {
        await sync.sync(trades: trades, market: market, settings: settings, investments: investments.latest)
    }

    private func section(_ a: GTTAdvisor.Advice, at: Date) -> some View {
        let side = trade.isLong ? "Sell" : "Buy"
        return Section {
            HStack {
                Label(a.matches ? "Upstox matches the plan" : "\(a.steps.count) change\(a.steps.count == 1 ? "" : "s") needed at Upstox",
                      systemImage: a.matches ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(a.matches ? palette.up : palette.down)
                Spacer()
                Text("\(GTTAdvisor.q(a.held)) held").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
            }
            if a.unsettled > 1e-9 {
                Label("\(GTTAdvisor.q(min(a.unsettled, a.held))) not settled yet — a GTT may not sell them until the next trading morning",
                      systemImage: "clock.badge.exclamationmark")
                    .font(.caption).foregroundStyle(palette.warning)
            }
            if !a.wanted.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Should be at Upstox").font(.caption.weight(.semibold)).foregroundStyle(palette.textSecondary)
                    ForEach(a.wanted) { w in
                        row(kind: w.kindText, text: GTTAdvisor.describe(w, side: side), note: w.stage.map { "TP\($0)" } ?? "the rest", color: palette.accent)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("At Upstox now").font(.caption.weight(.semibold)).foregroundStyle(palette.textSecondary)
                if a.have.isEmpty {
                    Text("No GTT order").font(.callout).foregroundStyle(palette.down)
                } else {
                    ForEach(a.have) { g in
                        row(kind: g.kindText, text: GTTAdvisor.describe(g, side: side), note: nil, color: g.stop == nil ? palette.warning : palette.textSecondary)
                    }
                }
            }
            if !a.steps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("What to do in Upstox (Orders → GTT)").font(.caption.weight(.semibold)).foregroundStyle(palette.textSecondary)
                    ForEach(Array(a.steps.enumerated()), id: \.element.id) { n, s in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(n + 1)").font(.caption.weight(.bold).monospacedDigit())
                                .frame(width: 20, height: 20).background(stepColor(s.kind).opacity(0.18), in: Circle())
                                .foregroundStyle(stepColor(s.kind))
                            Text(s.text).font(.callout).textSelection(.enabled)
                        }
                    }
                }
            }
            ForEach(a.notes, id: \.self) { n in
                Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(palette.textSecondary)
            }
            Button {
                Task { await refresh() }
            } label: {
                Label(sync.running ? "Reading Upstox…" : "Check again", systemImage: "arrow.triangle.2.circlepath").font(.callout)
            }
            .disabled(sync.running || !market.upstoxLoggedIn)
        } header: {
            Text("GTT orders at Upstox")
        } footer: {
            Text("Read \(at.formatted(.relative(presentation: .named))). One OCO (target + stop) for each take-profit still open, and a stop-only order for the remaining shares, adding up to exactly the shares you hold. Upstox can change a GTT's quantity and prices, but not its type — that needs cancel and create. Third Eye never places orders; you type them in Upstox.")
        }
    }

    private func row(kind: String, text: String, note: String?, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(kind.uppercased()).font(.system(size: 9, weight: .bold))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
            Text(text).font(.callout.monospacedDigit())
            Spacer(minLength: 4)
            if let note { Text(note).font(.caption2).foregroundStyle(palette.textSecondary) }
        }
    }

    private func stepColor(_ k: GTTAdvisor.Step.Kind) -> Color {
        switch k {
        case .cancel: palette.down
        case .modify: palette.warning
        case .create: palette.accent
        }
    }
}
