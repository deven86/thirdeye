import SwiftUI

/// The small gold "PRO" mark on everything that belongs to Pro mode.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .kerning(0.6)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(LinearGradient(colors: [Color(hex: 0xEBC96B), Color(hex: 0xC88A1A)], startPoint: .top, endPoint: .bottom),
                        in: Capsule())
            .foregroundStyle(Color(hex: 0x2B1D00))
            .accessibilityLabel("Pro")
    }
}

/// A section or card title with the PRO mark beside it.
struct ProHeader: View {
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            ProBadge()
        }
    }
}

/// One Pro switch: the PRO mark on top, the name, and one line on what it does.
struct ProToggle: View {
    @Environment(\.palette) private var palette
    let title: String
    let detail: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    ProBadge()
                    Text(title)
                    Text(detail).font(.caption).foregroundStyle(palette.textSecondary)
                }
            } icon: {
                Image(systemName: systemImage)
            }
        }
    }
}

/// Pro mode → Charges: the cost of a planned trade next to its risk, as rows for a form or list.
struct ProChargeRows: View {
    @Environment(\.palette) private var palette
    let cost: Charges.PlanCost
    let currency: String
    var sells = 1

    var body: some View {
        let share = Int((cost.shareOfRisk * 100).rounded())
        LabeledContent(cost.exact ? "Charges if the stop is hit" : "Typical costs", value: money(cost.chargesAtStop, currency))
        if cost.netAtTarget != nil {
            LabeledContent(sells > 1 ? "Charges if all \(sells) steps fill" : "Charges at the target", value: money(cost.charges, currency))
        }
        LabeledContent("Share of the money at risk") {
            Text("\(share)%").monospacedDigit().foregroundStyle(cost.tooHigh ? palette.warning : palette.textPrimary)
        }
        if let net = cost.netAtTarget, cost.riskMoney > 0 {
            LabeledContent("After charges, at the target", value: "\(money(net, currency, signed: true)) (\(String(format: "%+.2f", net / cost.riskMoney))R)")
            LabeledContent("After charges, at the stop", value: "\(money(cost.netAtStop, currency, signed: true)) (\(String(format: "%+.2f", cost.netAtStop / cost.riskMoney))R)")
        }
        if cost.tooHigh {
            let limit = Int((Charges.PlanCost.limit * 100).rounded())
            Label {
                if let v = cost.minimumValue, let q = cost.minimumQuantity {
                    Text("Charges are above \(limit)% of the risk. At this stop distance the position needs to be about \(money(v, currency)) (\(Int(q)) shares) to bring them down to \(limit)%.")
                } else {
                    Text("Charges are above \(limit)% of the risk, and no position size brings them under at this stop distance.")
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.caption)
            .foregroundStyle(palette.warning)
        }
    }
}
