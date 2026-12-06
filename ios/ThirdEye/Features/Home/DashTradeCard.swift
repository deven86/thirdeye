import SwiftUI

/// One trade at a glance, laid out like its Lock Screen card: name, chips and result on top; price, state, R and
/// days left; the stop → next-target bar; stop, entry and target with the whole-trade result at each.
struct DashTradeCard: View {
    @Environment(\.palette) private var palette
    @Environment(\.glassCards) private var glassCards
    let trade: Trade
    let price: Double?
    /// HOLD / WATCH / SELL for an investment, from the list and the daily check.
    var investmentLabel: String? = nil

    private var cur: String { trade.instrument.currency }

    var body: some View {
        let t = trade
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(t.instrument.symbol).font(.callout.weight(.semibold)).foregroundStyle(palette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
                chip(t.isLong ? "LONG" : "SHORT", t.isLong ? palette.up : palette.down)
                chip(t.isInvestment ? "Investment" : t.badge.title, palette.accent)
                if t.mode == .paper { chip("Paper", palette.neutral) }
                Spacer(minLength: 4)
                if let total = TradeMath.summary(t, lastPrice: price).total, t.status == .open {
                    Text(money(total, cur, signed: true)).font(.headline.monospacedDigit())
                        .foregroundStyle(total >= 0 ? palette.up : palette.down).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            if t.isInvestment { investmentBody } else { planBody }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.surface.opacity(glassCards ? 0.22 : 0.9)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(stateColor.opacity(0.35), lineWidth: 1))
    }

    // MARK: Swing / positional trade

    @ViewBuilder
    private var planBody: some View {
        let t = trade
        if let p = price {
            let st = LiveActivityManager.state(t, price: p)
            HStack(spacing: 6) {
                Text("Now \(FeatureEngine.plain(p))").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                Text(stateTitle(st)).font(.caption.weight(.semibold)).foregroundStyle(stateColor)
                Spacer(minLength: 4)
                if let r = st.r {
                    Text(String(format: "%+.2fR", r) + (st.pnlPercent.map { String(format: " · %+.1f%%", $0) } ?? ""))
                        .font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(r >= 0 ? palette.up : palette.down)
                }
                Text(daysLeft).font(.caption).foregroundStyle(t.completeBy < Date() ? palette.warning : palette.textSecondary)
            }
            if t.status == .open { bar(st.progress) }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stop \(FeatureEngine.plain(t.stopLoss))").foregroundStyle(palette.down)
                    if let v = st.stopPnl, t.status == .open {
                        Text(money(v, cur, signed: true)).fontWeight(.bold).foregroundStyle(v >= 0 ? palette.up : palette.down)
                    }
                }
                Spacer(minLength: 4)
                Text(t.status == .upcoming ? "Zone \(FeatureEngine.plain(t.plannedEntryLow))–\(FeatureEngine.plain(t.plannedEntryHigh))"
                                           : "Entry \(FeatureEngine.plain(TradeMath.summary(t, lastPrice: p).averageEntry ?? t.plannedEntryMid))")
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 4)
                if let target = st.nextTarget {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("TP\(st.nextTargetStage ?? 0) \(FeatureEngine.plain(target))").foregroundStyle(palette.up)
                        if let v = st.targetPnl, t.status == .open {
                            Text(money(v, cur, signed: true)).fontWeight(.bold).foregroundStyle(v >= 0 ? palette.up : palette.down)
                        }
                    }
                } else if t.status == .open {
                    Text("Runner · trailing").foregroundStyle(palette.up)
                }
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.75)
        } else {
            Text("Waiting for a price…").font(.caption).foregroundStyle(palette.textSecondary)
        }
    }

    // MARK: Investment

    @ViewBuilder
    private var investmentBody: some View {
        let s = TradeMath.summary(trade, lastPrice: price)
        HStack(spacing: 6) {
            if let p = price { Text("Now \(FeatureEngine.plain(p))").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary) }
            if let label = investmentLabel {
                Text(label).font(.caption.weight(.bold)).foregroundStyle(label == "SELL" ? palette.down : label == "WATCH" ? palette.warning : palette.up)
            }
            Spacer(minLength: 4)
            if let r = s.returnPercent {
                Text(String(format: "%+.2f%%", r)).font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(r >= 0 ? palette.up : palette.down)
            }
        }
        HStack {
            Text("Invested \(money(s.invested, cur))")
            Spacer()
            if let p = price { Text("Value \(money(s.openQuantity * p * trade.instrument.contractSize, cur))") }
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary)
        Text(investmentLabel == "SELL" ? "The monthly list says sell: outside the top 20, or out of its uptrend at the review."
             : investmentLabel == "WATCH" ? "Out of its uptrend since the list. Nothing to do today — decide at the monthly review."
             : "No stop or target: held while it stays in the top 20 and in its uptrend, decided at the monthly review.")
            .font(.caption2).foregroundStyle(palette.textSecondary)
    }

    // MARK: Parts

    private var daysLeft: String {
        let d = Calendar.current.dateComponents([.day], from: Date(), to: trade.completeBy).day ?? 0
        return d >= 0 ? "\(d)d left" : "Overdue"
    }

    private var stateColor: Color {
        guard let p = price, !trade.isInvestment else { return investmentLabel == "SELL" ? palette.down : investmentLabel == "WATCH" ? palette.warning : palette.accent }
        switch LiveActivityManager.state(trade, price: p).status {
        case "stop", "nearStop": return palette.down
        case "target": return palette.up
        case "inZone", "waiting": return palette.accent
        default: return (TradeMath.summary(trade, lastPrice: p).total ?? 0) >= 0 ? palette.up : palette.down
        }
    }

    private func stateTitle(_ s: TradeActivityAttributes.ContentState) -> String {
        switch s.status {
        case "stop": "STOP HIT"
        case "nearStop": "Near stop"
        case "target": "TP\(s.nextTargetStage ?? 0) hit"
        case "inZone": "In entry zone"
        case "waiting": s.note ?? "Waiting"
        default: "Open"
        }
    }

    private func chip(_ text: String, _ c: Color) -> some View {
        Text(text).font(.system(size: 9, weight: .bold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(c.opacity(0.15), in: Capsule())
            .foregroundStyle(c)
    }

    private func bar(_ progress: Double) -> some View {
        GeometryReader { geo in
            let w = geo.size.width, x = min(max(progress, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(LinearGradient(colors: [palette.down.opacity(0.75), palette.neutral.opacity(0.35), palette.up.opacity(0.75)],
                                              startPoint: .leading, endPoint: .trailing))
                    .frame(height: 4)
                Circle().fill(palette.textPrimary).frame(width: 9, height: 9)
                    .overlay(Circle().stroke(palette.surface, lineWidth: 1))
                    .offset(x: max(0, min(w - 9, w * x - 4.5)))
            }
            .frame(height: 9)
        }
        .frame(height: 9)
    }
}
