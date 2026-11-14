import SwiftUI

// Steady mix screens (0.22.0). Every view here is shown only when Settings → Steady mix is on.

// MARK: - Settings

struct SteadyMixSettingsSection: View {
    @Environment(MixStore.self) private var mix
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(TradeStore.self) private var trades

    var body: some View {
        @Bindable var mix = mix
        Section {
            Toggle(isOn: $mix.enabled.animation()) {
                Label("Steady mix", systemImage: "scalemass")
            }
            .onChange(of: mix.enabled) { _, _ in mix.claim(sync: upstoxSync, trades: trades) }
            if mix.enabled {
                Toggle(isOn: $mix.includeUS.animation()) {
                    Label("Add US shares (MON100, 20%)", systemImage: "globe.americas")
                }
                .onChange(of: mix.includeUS) { _, _ in mix.claim(sync: upstoxSync, trades: trades) }
                NavigationLink {
                    SteadyMixView()
                } label: {
                    LabeledContent {
                        Text(mix.isDue ? "Check due" : "Checked this month")
                    } label: {
                        Label("Open Steady mix", systemImage: "chart.pie")
                    }
                }
            }
        } header: {
            Text("Steady mix")
        } footer: {
            Text(!mix.enabled
                 ? "Off — Third Eye works exactly as before. Turn on for a second, slower strategy (gold ETF + liquid ETF) that was tested to move differently from the stock list."
                 : mix.includeUS
                 ? "A second strategy beside the stock list: 40% gold ETF, 40% liquid ETF, 20% Nasdaq 100 ETF (MON100), checked once a month. In the test the US part raised the return without deepening the falls. MON100 can trade above its real value — the screen explains. Code only, no AI; it reads the three ETFs from your Upstox holdings and changes nothing else."
                 : "A second strategy beside the stock list: half in a gold ETF, half in a liquid ETF, checked once a month. Code only — no AI and no cost. It reads the two ETFs from your Upstox holdings, shows them on Portfolio, and changes nothing else. Turn it off at any time.")
        }
    }
}

// MARK: - The section

/// Settings → Steady mix: what to do this month, what you hold, how it sits beside your shares, and the test.
struct SteadyMixView: View {
    @Environment(MixStore.self) private var mix
    @Environment(MarketStore.self) private var market
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(TradeStore.self) private var trades
    @Environment(AppSettings.self) private var settings
    @Environment(InvestmentStore.self) private var investments
    @Environment(\.palette) private var palette
    @State private var amountText = ""
    @State private var syncing = false

    private var holdings: [String: MixHolding] { SteadyMix.holdings(upstoxSync.positions) }

    private var addAmount: Double {
        Double(amountText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
    }

    private var plan: MixPlan {
        SteadyMix.plan(holdings: holdings, prices: mix.planPrices(holdings), newMoney: addAmount)
    }

    var body: some View {
        let current = plan
        List { Group {
            monthSection(current)
            if current.value > 0 { holdingSection(current) }
            splitSection(current)
            testSection
            rulesSection
            if !mix.reviews.isEmpty { reviewsSection }
        }.skinRows()
        }
        .skinScreen()
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Steady mix")
        .task {
            mix.claim(sync: upstoxSync, trades: trades)
            if mix.pricesAt == nil, market.upstoxLoggedIn { await mix.refresh(market: market) }
        }
        .onChange(of: upstoxSync.lastSync) { _, _ in mix.claim(sync: upstoxSync, trades: trades) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(palette.textSecondary)
    }

    private func percent(_ x: Double) -> String { String(format: "%.0f%%", x * 100) }

    private func chip(_ action: MixLine.Action) -> some View {
        let color: Color = action == .buy ? palette.up : action == .sell ? palette.down : palette.textSecondary
        return Text(action.rawValue.uppercased())
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    // MARK: This month

    @ViewBuilder
    private func monthSection(_ plan: MixPlan) -> some View {
        Section {
            Text(plan.headline).font(.callout.weight(.semibold))
            ForEach(plan.lines) { line in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        chip(line.action)
                        Text(line.part.symbol).font(.callout.weight(.semibold))
                        Spacer()
                        if line.action != .hold {
                            Text("\(line.units) units ≈ \(money(line.amount, "INR"))").font(.callout.monospacedDigit())
                        }
                    }
                    Text("\(line.part.name) · \(line.price.map { "₹" + plainPrice($0) } ?? "no price"). \(line.reason)")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
            HStack {
                Label("Money to add", systemImage: "indianrupeesign.circle")
                Spacer()
                TextField("0", text: $amountText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 140)
            }
            if plan.leftover >= 1 {
                Text("\(money(plan.leftover, "INR")) is left over: only whole units can be bought.")
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }
            if upstoxSync.lastSync == nil {
                Text("Read your Upstox holdings first. Until then the mix shows as if you held neither ETF.")
                    .font(.callout).foregroundStyle(palette.textSecondary)
            }
            if let error = mix.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(palette.warning)
            }
            Button {
                syncing = true
                Task {
                    await upstoxSync.sync(trades: trades, market: market, settings: settings, investments: investments.latest)
                    await mix.refresh(market: market)
                    mix.claim(sync: upstoxSync, trades: trades)
                    syncing = false
                }
            } label: {
                Label(syncing || mix.loading ? "Reading…" : "Read my Upstox holdings and prices", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(syncing || mix.loading || !market.upstoxLoggedIn)
            if !market.upstoxLoggedIn {
                Text("Needs Upstox logged in today (Settings → Market Data).").font(.caption).foregroundStyle(palette.textSecondary)
            }
            if plan.state != .noPrices && plan.state != .empty {
                Button {
                    mix.markReviewed(plan)
                    amountText = ""
                } label: {
                    Label(mix.isDue ? "This month's check is done" : "Record another check", systemImage: "checkmark.circle")
                }
            }
        } header: {
            Text(mix.isDue ? "This month · check due" : "This month · checked \(mix.lastReview?.at.formatted(date: .abbreviated, time: .omitted) ?? "")")
        } footer: {
            Text("Third Eye only reads your account: you place these orders yourself in Upstox, as delivery orders with a limit price near the last price. When the rule says SELL one side and BUY the other, do both on the same day. Then tap the check as done.")
        }
    }

    // MARK: What you hold

    @ViewBuilder
    private func holdingSection(_ plan: MixPlan) -> some View {
        Section {
            LabeledContent("Value now") { Text(money(plan.value, "INR")).monospacedDigit() }
            LabeledContent("You paid") { Text(money(plan.cost, "INR")).monospacedDigit() }
            LabeledContent("Gain") {
                Text(money(plan.gain, "INR", signed: true)).monospacedDigit().foregroundStyle(plan.gain >= 0 ? palette.up : palette.down)
            }
            ForEach(plan.lines) { line in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(line.part.title) · \(line.part.symbol)").font(.callout)
                        Spacer()
                        Text("\(percent(line.share)) of the mix").font(.callout.monospacedDigit())
                            .foregroundStyle(abs(line.share - line.part.target) > SteadyMix.band ? palette.warning : palette.textPrimary)
                    }
                    ProgressView(value: min(max(line.share, 0), 1)).tint(line.part.role == .gold ? palette.warning : palette.accent)
                    Text("\(line.quantity.formatted()) units · \(money(line.value, "INR")) · target \(percent(line.part.target)), act outside \(percent(line.part.target - SteadyMix.band))–\(percent(line.part.target + SteadyMix.band))")
                        .font(.caption).foregroundStyle(palette.textSecondary)
                }
            }
        } header: {
            Text("Your mix")
        } footer: {
            Text(mix.pricesAt.map { "Prices from \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "Prices as Upstox sent them with your holdings.")
        }
    }

    // MARK: Beside the shares

    @ViewBuilder
    private func splitSection(_ plan: MixPlan) -> some View {
        @Bindable var mix = mix
        let other = SteadyMix.otherValue(upstoxSync.positions)
        Section {
            if let s = SteadyMix.split(mixValue: plan.value, otherValue: other, targetPercent: mix.shareTarget) {
                LabeledContent("Steady mix") { Text("\(money(s.mixValue, "INR")) · \(percent(s.mixShare))").monospacedDigit() }
                LabeledContent("Shares (stock list, swing trades)") { Text("\(money(s.otherValue, "INR")) · \(percent(1 - s.mixShare))").monospacedDigit() }
                if let fresh = s.fresh, fresh >= 1, let t = s.target {
                    note("To reach \(percent(t)) in the mix without selling a share: add \(money(fresh, "INR")) of new money to the mix.")
                } else if let over = s.over, over > 0, let t = s.target {
                    note("The mix is \(money(over, "INR")) above your \(percent(t)). Leave it: the split is put back once a year, in January.")
                }
            } else {
                note("Nothing read from Upstox yet.")
            }
            Picker(selection: $mix.shareTarget) {
                Text("Not chosen").tag(0)
                ForEach([20, 30, 40, 50, 60, 70], id: \.self) { Text("\($0)% in the mix").tag($0) }
            } label: {
                Label("My split", systemImage: "chart.pie")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("In the test, 2012–Nov 2026").font(.caption.weight(.semibold))
                ForEach(SteadyMix.testedSplit, id: \.share) { row in
                    HStack {
                        Text(row.share == 0 ? "Stock list alone" : "\(row.share)% in the mix").font(.caption)
                        Spacer()
                        Text("worst fall \(row.worstFall) · worst 12 months \(row.worstYear)").font(.caption.monospacedDigit())
                    }
                    .foregroundStyle(palette.textSecondary)
                }
            }
        } header: {
            Text("Beside your shares")
        } footer: {
            Text("The split is yours to choose; Third Eye does not pick it. In the test it was put back once a year, in January. The more sits in the mix, the smaller the falls and the lower the return: the mix earned about 8.5% a year, far less than shares did in those years. The falls of the stock list in this table come from a test on today's NIFTY 200 members only, so read them as a comparison, not as a forecast.")
        }
    }

    // MARK: Test and rules

    private var testSection: some View {
        Section {
            ForEach(SteadyMix.tested, id: \.0) { row in
                LabeledContent(row.0) { Text(row.1).multilineTextAlignment(.trailing) }.font(.callout)
            }
        } header: {
            Text("How it was tested")
        } footer: {
            Text("NSE prices of GOLDBEES from 2012 to Nov 2026, decided on the first trading day of each month and traded the next day, with charges and tax at this year's rates. The liquid ETF only exists since 2024; before that an overnight interest rate was assumed for it. Twenty-two mixes were compared: an index ETF moved with the stock list (0.69), rules that switch with the trend traded more and paid more tax without falling less, and a government-bond ETF added nothing over the liquid one. Rule \(SteadyMix.version).")
        }
    }

    private var rulesSection: some View {
        Section("Read this first") {
            note("This is the brake, not a second engine. It is meant to hold its value when shares fall, not to grow fast. Third Eye is a personal analytical tool, not investment advice.")
            if mix.includeUS {
                note("The rule: 40% GOLDBEES, 40% LIQUIDCASE, 20% MON100. Look once a month, on the day you rebuild the stock list. Do nothing while every part is within 5 points of its target. Outside that, put all three back. New money goes to what is furthest below its target.")
                note("MON100 holds the 100 largest Nasdaq companies, bought in rupees, so it also moves with the dollar. It often trades ABOVE its real value (NAV) because Indian funds have a limit on overseas investing — in 2024 the gap was large for months. Before buying, compare the price with the iNAV Upstox shows on the ETF's page; if it is more than about 2% higher, buy less or wait.")
                note("Tax on an ETF that invests abroad is not the same as on Indian shares and has changed several times. Check the current treatment with your CA before putting in a large amount.")
            } else {
                note("The rule: half in \(SteadyMix.parts[0].symbol), half in \(SteadyMix.parts[1].symbol). Look once a month, on the day you rebuild the stock list. Do nothing while gold is between 45% and 55% of the mix. Outside that, put it back to half and half. New money goes to the smaller side.")
            }
            note("Gold can stand still for years: from 2013 to 2016 this mix made 2.4% a year, less than a fixed deposit. Gold also rose about 71% in 2025, so a first purchase now comes after a large rise. Buying in several parts over some months is a common way to soften that; it was not part of the test.")
            note("Tax, by the rules for 2026-27 (check with your chartered accountant): gold ETF units sold within 12 months are taxed at your slab rate, later at 12.5%. Gains on the liquid ETF are taxed at your slab rate whenever you sell. Rebalancing rarely keeps both small.")
            note("Both are exchange-traded funds regulated by SEBI and bought on NSE like a share. An ETF can trade a little above or below the value of what it holds — use a limit order, not a market order. Each Upstox order costs about ₹24 with GST.")
            note("The two ETFs are not added to Trades: they have no stop, no target and no alerts, and the stock list's Hold/Sell rule does not apply to them. They are left off the “not tracked” list of the Upstox check while this section is on.")
        }
    }

    private var reviewsSection: some View {
        Section("Earlier checks") {
            ForEach(mix.reviews.prefix(24)) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(r.at.formatted(date: .abbreviated, time: .omitted)).font(.callout)
                        Text("Gold \(percent(r.goldShare)) of the mix · \(label(r.state))").font(.caption).foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text(money(r.value, "INR")).font(.callout.monospacedDigit())
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { mix.removeReview(r.id) }
                }
            }
        }
    }

    private func label(_ state: String) -> String {
        switch MixPlan.State(rawValue: state) {
        case .rebalance: mix.includeUS ? "put back to the targets" : "put back to half and half"
        case .start: "first purchase"
        case .half: "second side bought"
        case .add: "money added"
        case .steady: "nothing to do"
        default: "checked"
        }
    }
}

// MARK: - Portfolio

/// The mix on the Portfolio tab (real money only): its value and gain, and its share of everything held at Upstox.
struct SteadyMixPortfolioCard: View {
    let realMoney: Bool
    @Environment(MixStore.self) private var mix
    @Environment(UpstoxSync.self) private var upstoxSync
    @Environment(TradeStore.self) private var trades
    @Environment(\.palette) private var palette

    var body: some View {
        if mix.enabled, realMoney {
            let holdings = SteadyMix.holdings(upstoxSync.positions)
            let plan = SteadyMix.plan(holdings: holdings, prices: mix.planPrices(holdings))
            let split = SteadyMix.split(mixValue: plan.value, otherValue: SteadyMix.otherValue(upstoxSync.positions),
                                        targetPercent: mix.shareTarget)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Steady mix").font(.headline)
                    Spacer()
                    NavigationLink { SteadyMixView() } label: {
                        Text(mix.isDue ? "Check due" : "Open").font(.callout.weight(.semibold))
                    }
                }
                if upstoxSync.lastSync == nil {
                    Text("Read your Upstox holdings to see the gold and liquid ETFs here.")
                        .font(.callout).foregroundStyle(palette.textSecondary)
                } else if plan.value <= 0 {
                    Text("Not started yet. Open Steady mix to see what to buy.")
                        .font(.callout).foregroundStyle(palette.textSecondary)
                } else {
                    HStack(alignment: .top) {
                        metric("Current value", money(plan.value, "INR"))
                        metric("Invested", money(plan.cost, "INR"))
                    }
                    HStack(alignment: .top) {
                        metric("Unrealised", money(plan.gain, "INR", signed: true), color: plan.gain >= 0 ? palette.up : palette.down)
                        metric("Of all you hold at Upstox", split.map { String(format: "%.0f%%", $0.mixShare * 100) } ?? "—",
                               sub: split?.target.map { String(format: "your split: %.0f%%", $0 * 100) })
                    }
                    ForEach(plan.lines) { line in
                        HStack {
                            Text("\(line.part.title) · \(line.part.symbol)").font(.callout)
                            Spacer()
                            Text("\(money(line.value, "INR")) · \(String(format: "%.0f%%", line.share * 100))").font(.callout.monospacedDigit())
                        }
                    }
                    Text(plan.headline).font(.caption)
                        .foregroundStyle(plan.state == .rebalance || plan.state == .half ? palette.warning : palette.textSecondary)
                }
                Text("Read from your Upstox holdings, not from Trades, so it is not part of the numbers above.")
                    .font(.caption2).foregroundStyle(palette.textSecondary)
            }
            .dataCard()
            .task { mix.claim(sync: upstoxSync, trades: trades) }
        }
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
