import SwiftUI

/// Value, invested, unrealised, realised (month / all time) and the risk if every stop is hit, for one currency.
/// Used on the Portfolio tab and on the Home dashboard.
struct PortfolioSummaryCard: View {
    @Environment(\.palette) private var palette
    let summary: PortfolioMath.CurrencySummary

    var body: some View {
        let s = summary
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(s.currency).font(.headline)
                Spacer()
                Text("\(s.holdings.count) open").font(.caption).foregroundStyle(palette.textSecondary)
            }
            HStack(alignment: .top) {
                metric("Current value", s.value.map { money($0, s.currency) } ?? "updating…")
                metric("Invested (open)", money(s.cost, s.currency))
            }
            HStack(alignment: .top) {
                metric("Unrealised", s.unrealized.map { money($0, s.currency, signed: true) } ?? "—",
                       color: (s.unrealized ?? 0) >= 0 ? palette.up : palette.down)
                metric("Realised this month", money(s.realizedThisMonth, s.currency, signed: true),
                       color: s.realizedThisMonth >= 0 ? palette.up : palette.down)
            }
            HStack(alignment: .top) {
                metric("Realised all time", money(s.realizedAllTime, s.currency, signed: true),
                       sub: s.openCharges > 0.5 ? "incl. −\(money(s.openCharges, s.currency)) charges on buys still open" : nil,
                       color: s.realizedAllTime >= 0 ? palette.up : palette.down)
                metric("If every stop is hit", s.openRisk > 0 ? "−" + money(s.openRisk, s.currency) : "No open risk",
                       sub: [s.openRiskPercentOfCapital.map { String(format: "%.1f%% of capital", $0) },
                             s.investmentValue > 0 ? "investments (\(money(s.investmentValue, s.currency))) have no stop" : nil]
                           .compactMap { $0 }.joined(separator: " · ").nilIfEmpty,
                       color: (s.openRiskPercentOfCapital ?? 0) > 6 ? palette.warning : palette.textPrimary)
            }
            Text("Realised = closed results minus every charge paid so far, including the charges on buys you still hold. Paper trades are counted only under Paper.")
                .font(.caption2).foregroundStyle(palette.textSecondary)
            if let pct = s.openRiskPercentOfCapital, pct > 6 {
                Label("More than 6% of your capital is at risk across open trades. Consider tightening stops or taking fewer trades.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(palette.warning)
            }
        }
        .dataCard()
    }


    private func metric(_ title: String, _ value: String, sub: String? = nil, color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(palette.textSecondary)
            Text(value).font(.callout.weight(.semibold).monospacedDigit()).foregroundStyle(color ?? palette.textPrimary)
            if let sub { Text(sub).font(.caption2).foregroundStyle(palette.textSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
