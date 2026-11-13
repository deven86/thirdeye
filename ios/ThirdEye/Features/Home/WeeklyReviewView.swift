import SwiftUI

/// The week on one page: bought and sold, the result after charges, rules followed and broken, one thing to fix.
struct WeeklyReviewView: View {
    @Environment(TradeStore.self) private var trades
    @Environment(UpstoxSync.self) private var sync
    @Environment(\.palette) private var palette
    @State private var weeksBack = 0

    private var review: WeeklyReview {
        WeeklyReview.build(trades: trades.trades, stops: sync.plan?.stops ?? [], weeksBack: weeksBack)
    }

    var body: some View {
        let r = review
        List { Group {
            Section {
                Picker("Week", selection: $weeksBack) {
                    Text("This week").tag(0)
                    Text("Last week").tag(1)
                    Text("2 weeks ago").tag(2)
                    Text("3 weeks ago").tag(3)
                }
                LabeledContent("Result after charges") {
                    Text(money(r.result, "INR", signed: true)).font(.headline.monospacedDigit())
                        .foregroundStyle(r.result >= 0 ? palette.up : palette.down)
                }
                LabeledContent("Charges paid", value: money(r.charges, "INR"))
                LabeledContent("Bought · sold", value: "\(r.bought.count) · \(r.sold.count)")
                LabeledContent("Targets booked · losing exits", value: "\(r.targetsBooked) · \(r.stopsHit)")
            } header: {
                Text(r.start.formatted(.dateTime.day().month()) + " – " + r.start.addingTimeInterval(6 * 86_400).formatted(.dateTime.day().month().year()))
            } footer: {
                Text("Real-money trades in rupees. The result is what the week's sales made against their average buy price, minus every charge paid in the week — charges on shares you still hold included. Open positions' paper gains are not counted.")
            }

            if let one = r.oneThing {
                Section("One thing to fix next week") {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(one.title, systemImage: one.state == .broken ? "exclamationmark.octagon.fill" : "eye.fill")
                            .font(.callout.weight(.semibold)).foregroundStyle(one.state == .broken ? palette.down : palette.warning)
                        Text(one.detail).font(.callout)
                        if let fix = one.fix { Text(fix).font(.callout.weight(.medium)).foregroundStyle(palette.accent) }
                    }
                }
            } else {
                Section("One thing to fix next week") {
                    Label("Nothing broke this week. Keep doing exactly the same.", systemImage: "checkmark.seal.fill")
                        .font(.callout).foregroundStyle(palette.up)
                }
            }

            Section {
                ForEach(r.rules) { rule in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: rule.state == .ok ? "checkmark.circle.fill" : rule.state == .watch ? "eye.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(rule.state == .ok ? palette.up : rule.state == .watch ? palette.warning : palette.down)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rule.title).font(.callout.weight(.semibold))
                            Text(rule.detail).font(.caption).foregroundStyle(palette.textSecondary)
                            if let fix = rule.fix, rule.id != r.oneThing?.id { Text(fix).font(.caption).foregroundStyle(palette.accent) }
                        }
                    }
                }
            } header: {
                Text("Rules · \(r.followed.count) held, \(r.broken.count) broke")
            } footer: {
                Text(weeksBack == 0 ? "The three Upstox rules use the last Upstox check, so they describe right now."
                                    : "Past weeks leave out the Upstox stop checks: those are only known for today.")
            }

            if !r.bought.isEmpty {
                Section("Bought") {
                    ForEach(r.bought) { l in
                        line(l, value: money(l.quantity * l.price, "INR"), color: palette.textPrimary)
                    }
                }
            }
            if !r.sold.isEmpty {
                Section("Sold") {
                    ForEach(r.sold) { l in
                        line(l, value: l.result.map { money($0, "INR", signed: true) } ?? "", color: (l.result ?? 0) >= 0 ? palette.up : palette.down)
                    }
                }
            }
            if r.bought.isEmpty && r.sold.isEmpty {
                Section { Text("No buys or sells in this week.").font(.callout).foregroundStyle(palette.textSecondary) }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Weekly review")
    }

    private func line(_ l: WeeklyReview.Line, value: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(l.symbol).font(.callout.weight(.semibold))
                    if let label = l.label {
                        Text(label.uppercased()).font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
                    }
                }
                Text("\(GTTAdvisor.q(l.quantity)) @ \(FeatureEngine.plain(l.price)) · \(l.date.formatted(.dateTime.weekday(.abbreviated).day().month()))")
                    .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
            }
            Spacer()
            Text(value).font(.callout.monospacedDigit()).foregroundStyle(color)
        }
    }
}
