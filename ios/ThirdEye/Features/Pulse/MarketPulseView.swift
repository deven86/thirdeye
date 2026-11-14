import SwiftUI

// MARK: - Settings → Market Pulse

/// The switch in Settings. Off by default; with it off the Markets block and the screen do not exist.
struct MarketPulseSettingsSection: View {
    @Environment(PulseStore.self) private var pulse: PulseStore?

    var body: some View {
        if let pulse { MarketPulseSwitch(pulse: pulse) }
    }
}

private struct MarketPulseSwitch: View {
    @Bindable var pulse: PulseStore

    var body: some View {
        Section {
            Toggle(isOn: $pulse.enabled.animation()) {
                Label {
                    HStack(spacing: 6) {
                        Text("Market Pulse")
                        ProBadge()
                    }
                } icon: {
                    Image(systemName: "waveform.path.ecg")
                }
            }
            if pulse.enabled {
                NavigationLink {
                    MarketPulseView()
                } label: {
                    LabeledContent {
                        Text(pulse.snapshot.map { "\($0.score) · \($0.mood.title)" } ?? "Not read yet")
                    } label: {
                        Label("Open Market Pulse", systemImage: "gauge.with.dots.needle.50percent")
                    }
                }
            }
        } header: {
            Text("Market Pulse")
        } footer: {
            Text(pulse.enabled
                 ? "The whole NIFTY 200 at a glance: shares rising and falling, the sectors the money moves through, and one 0–100 mood number. Code only — no AI and no cost; one Upstox read when you open or refresh it. It is shown on the Markets tab and changes no score, plan, size or alert. Turn it off at any time."
                 : "Off — Third Eye works exactly as before. Turn on to see the market's breadth, sector moves and mood on the Markets tab.")
        }
    }
}

// MARK: - Markets tab block

/// The Markets tab's pulse block. Shown only while Settings → Market Pulse is on.
struct MarketPulseMarketsSection: View {
    @Environment(PulseStore.self) private var pulse: PulseStore?
    @Environment(\.palette) private var palette

    var body: some View {
        if let pulse, pulse.enabled {
            Section {
                NavigationLink {
                    MarketPulseView()
                } label: {
                    if let s = pulse.snapshot {
                        HStack(spacing: 12) {
                            Text("\(s.score)").font(.title2.weight(.bold).monospacedDigit()).foregroundStyle(PulseColor.of(s.mood, palette))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.mood.title).font(.callout.weight(.semibold))
                                Text("\(s.rising) up · \(s.falling) down · \(s.at.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                            }
                        }
                    } else {
                        Label("Read the market", systemImage: "waveform.path.ecg")
                    }
                }
            } header: {
                ProHeader(title: "Market Pulse")
            }
        }
    }
}

enum PulseColor {
    static func of(_ mood: MarketPulse.Mood, _ palette: Palette) -> Color {
        switch mood {
        case .weak: palette.down
        case .cautious: palette.warning
        case .fair: palette.textPrimary
        case .strong: palette.up
        }
    }
}

// MARK: - The screen

struct MarketPulseView: View {
    @Environment(PulseStore.self) private var pulse: PulseStore?
    @Environment(MarketStore.self) private var market
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List { Group {
            if let pulse {
                if let s = pulse.snapshot {
                    moodSection(s, pulse)
                    meaningSection(s)
                    partsSection(s)
                    sectorsSection(s)
                    listSection("At the day's high", s.atHigh, empty: "No rising share is in the top tenth of its day's range.")
                    listSection("At the day's low", s.atLow, empty: "No falling share is in the bottom tenth of its day's range.")
                } else {
                    Section {
                        Text(pulse.loading ? "Reading the NIFTY 200…" : (pulse.error ?? "Pull down to read the market."))
                            .font(.callout).foregroundStyle(pulse.error == nil ? palette.textSecondary : palette.warning)
                    }
                }
                rulesSection
                if !pulse.days.isEmpty { historySection(pulse) }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Market Pulse")
        .refreshable { await pulse?.refresh(market: market) }
        // Reads on opening, then once a minute while the screen is in front and the market is trading.
        .task(id: scenePhase) {
            guard let pulse, scenePhase == .active else { return }
            if !pulse.isFresh { await pulse.refresh(market: market) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                let phase = MarketClock.phase()
                if phase == .open || phase == .closingAuction || phase == .preOpen { await pulse.refresh(market: market) }
            }
        }
    }

    // MARK: Sections

    private func moodSection(_ s: PulseSnapshot, _ pulse: PulseStore) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(s.score)").font(.system(size: 52, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(PulseColor.of(s.mood, palette))
                    Text("/ 100").font(.callout).foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text(s.mood.title).font(.title3.weight(.semibold)).foregroundStyle(PulseColor.of(s.mood, palette))
                }
                ProgressView(value: Double(s.score), total: 100).tint(PulseColor.of(s.mood, palette))
                HStack {
                    Text("Weak").font(.caption2)
                    Spacer()
                    Text("Strong").font(.caption2)
                }
                .foregroundStyle(palette.textSecondary)
                Text(headline(s)).font(.callout.monospacedDigit())
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            if let e = pulse.error { Text(e).font(.caption).foregroundStyle(palette.warning) }
        } header: {
            ProHeader(title: "Market mood")
        } footer: {
            Text("\(s.scanned) NIFTY 200 shares · read \(s.at.formatted(date: .abbreviated, time: .shortened))\(pulse.loading ? " · reading…" : "") · \(MarketClock.line())")
        }
    }

    private func headline(_ s: PulseSnapshot) -> String {
        var parts = ["\(s.rising) up · \(s.falling) down"]
        if let n = s.niftyPercent { parts.append("NIFTY " + String(format: "%+.2f%%", n)) }
        if let v = s.vix { parts.append("VIX " + String(format: "%.1f", v)) }
        return parts.joined(separator: " · ")
    }

    private func meaningSection(_ s: PulseSnapshot) -> some View {
        Section("What it means for your trades") {
            ForEach(s.mood.meaning, id: \.self) { line in
                Text(line).font(.callout)
            }
        }
    }

    private func partsSection(_ s: PulseSnapshot) -> some View {
        Section {
            part("Breadth", "Share of moving shares that rise", s.breadthScore, MarketPulse.breadthWeight)
            part("Money", "Share of traded rupees in rising shares", s.moneyScore, MarketPulse.moneyWeight)
            if let n = s.niftyScore { part("NIFTY 50", "Today's change: −2% is 0, +2% is 100", n, MarketPulse.niftyWeight) }
            if let c = s.calmScore { part("Calm", "India VIX: 13 or lower is 100, 25 is 0", c, MarketPulse.calmWeight) }
            if let above = s.aboveAverage, s.withAverage > 0 {
                LabeledContent("Above their day's average price") {
                    Text("\(above) of \(s.withAverage)").monospacedDigit()
                }
            }
            LabeledContent("Traded in rising shares", value: crore(s.risingTurnoverCr))
            LabeledContent("Traded in falling shares", value: crore(s.fallingTurnoverCr))
        } header: {
            Text("How the number is made")
        } footer: {
            Text("\"Traded\" is volume × the day's average price — where trading happened. Every trade has a buyer and a seller, so it is not money entering or leaving the market.")
        }
    }

    private func part(_ title: String, _ detail: String, _ value: Double, _ weight: Double) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(palette.textSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Int(value.rounded()))").font(.body.weight(.semibold).monospacedDigit())
                Text("weight \(Int((weight * 100).rounded()))%").font(.caption2).foregroundStyle(palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func sectorsSection(_ s: PulseSnapshot) -> some View {
        Section {
            ForEach(s.sectors) { sector in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sector.name)
                        Text("\(sector.rising) of \(sector.stocks) rising · \(crore(sector.turnoverCr)) traded")
                            .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text(String(format: "%+.2f%%", sector.percent)).font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(sector.percent > 0 ? palette.up : sector.percent < 0 ? palette.down : palette.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Sectors, strongest first")
        } footer: {
            Text("Each sector's change is the average of its NIFTY 200 shares, weighted by the rupees traded. A sector with one or two shares says little.")
        }
    }

    private func listSection(_ title: String, _ quotes: [PulseQuote], empty: String) -> some View {
        Section(title) {
            if quotes.isEmpty {
                Text(empty).font(.callout).foregroundStyle(palette.textSecondary)
            } else {
                ForEach(quotes) { q in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(q.symbol).font(.callout.weight(.semibold))
                            Text("\(q.sector) · \(FeatureEngine.plain(q.price))").font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                        }
                        Spacer()
                        Text(String(format: "%+.2f%%", q.percent)).font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(q.percent >= 0 ? palette.up : palette.down)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var rulesSection: some View {
        Section("Read this first") {
            note("This is a weather report, not a signal. It never changes a score, a verdict, a plan, a position size or an alert. Third Eye is a personal analytical tool, not investment advice.")
            note("Tested before it was built, on daily prices of the NIFTY 200 from 2012 to November 2026 (3,630 days): the mood number at the close did not predict the next 5, 10 or 20 days (correlation +0.03, 0.00 and −0.01). After weak days the market moved about 30% more for a week; after strong days the next day was slightly better. That is all it showed.")
            note("The test used closing prices. The number during the day was not tested, because no minute-by-minute history is kept.")
            note("There is no order flow here. True order flow needs every trade and the full order book from the exchange; a broker feed gives five price levels. Sites that draw \"order flow\" or \"order blocks\" from one-minute candles are estimating.")
            note("Its honest uses: see whether a fall in your stock is the whole market or only that stock; see which sector is being bought or sold today; on a Weak day, expect wider swings and size a new swing trade smaller.")
        }
    }

    private func historySection(_ pulse: PulseStore) -> some View {
        Section {
            ForEach(pulse.days.prefix(30)) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(d.at.formatted(.dateTime.weekday(.abbreviated).day().month())).font(.callout)
                        Text("\(d.rising) up · \(d.falling) down" + (d.niftyPercent.map { " · NIFTY " + String(format: "%+.2f%%", $0) } ?? ""))
                            .font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text("\(d.score)").font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(PulseColor.of(MarketPulse.Mood.of(d.score), palette))
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Earlier days")
        } footer: {
            Text("The last reading of each trading day you opened this screen, kept on this iPhone.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(palette.textSecondary)
    }

    private func crore(_ value: Double) -> String {
        "₹" + value.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_IN"))) + " cr"
    }
}
