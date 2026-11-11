import SwiftUI

/// Price chart with a trade's plan drawn on it: entry zone, average entry, stop (and where it started), every
/// take-profit (TP1 to TP5, with the trailing level for a runner), arrows on the bars where you entered and exited,
/// and — on request — support/resistance zones and the strategy in words. Pinch or use the buttons to zoom, drag to
/// move through time, and open it full screen (the iPhone can then be turned sideways).
struct TradeChartView: View {
    @Environment(MarketStore.self) private var market
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    let instrument: Instrument
    let levels: [ChartLevel]
    let markers: [ChartMarker]
    let defaultTimeframe: Timeframe
    var height: CGFloat = 300
    /// The trade or the plan shown, for the trailing level and the strategy text.
    var trade: Trade? = nil
    var plan: TradePlan? = nil
    var fullScreen = false

    @State private var timeframe: Timeframe?
    @State private var candles: [Candle] = []
    @State private var error: String?
    @State private var loading = false
    @State private var command: ChartCommand?
    @State private var showFull = false
    @State private var showPlan = true
    @State private var showZones = false
    @State private var showFills = true
    @State private var showStrategy = false
    @State private var hovered: Candle?
    @Environment(\.dismiss) private var dismiss

    static let choices: [Timeframe] = [.m15, .h1, .d1, .w1]

    private var tf: Timeframe { timeframe ?? defaultTimeframe }

    private var precision: Int {
        if let tick = instrument.tickSize, tick > 0 { return min(max(Int(ceil(-log10(tick))), 0), 6) }
        return FeatureEngine.decimals(candles.last?.close ?? 100)
    }

    /// The runner's trailing level, worked out from the loaded bars (only on the trade's own timeframe).
    private var trailLevel: Double? {
        guard let t = trade, t.status == .open, !t.isInvestment, tf == defaultTimeframe, let last = candles.last?.close else { return nil }
        let entryDate = t.fills.filter { $0.kind == .entry }.map(\.date).min() ?? t.createdAt
        let since = candles.filter { $0.time >= entryDate.addingTimeInterval(-tf.seconds) }
        let atr = Indicators.atr(candles).last ?? nil
        return TradeWatch.trail(t, price: last, candlesSinceEntry: since, atr: atr, pro: settings.pro.plan)?.price
    }

    private var shownLevels: [ChartLevel] {
        var out: [ChartLevel] = showPlan ? levels : []
        if showPlan, let trailLevel {
            out.append(ChartLevel(price: trailLevel, title: "Trail stop", kind: .trail))
        }
        if showZones {
            let atr = Indicators.atr(candles).last ?? nil
            let zones = Levels.zones(candles, atr: atr)
            out += zones.filter { $0.kind == .support }.prefix(2).map { ChartLevel(price: $0.price, title: "S", isSupport: true) }
            out += zones.filter { $0.kind == .resistance }.prefix(2).map { ChartLevel(price: $0.price, title: "R", isSupport: false) }
        }
        return out
    }

    private var strategy: [String] {
        if let trade { return TradeChart.strategy(trade, price: candles.last?.close, trail: trailLevel) }
        if let plan { return TradeChart.strategy(plan) }
        return []
    }

    var body: some View {
        if fullScreen { fullBody } else { cardBody }
    }

    // MARK: In the page

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                timeframePicker
                Button {
                    showFull = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.callout.weight(.semibold))
                        .frame(width: 34, height: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Full screen")
            }
            chart(interactive: false).frame(height: height)
            HStack(spacing: 6) {
                zoomButtons
                Spacer()
            }
            legend
            if !strategy.isEmpty {
                DisclosureGroup(isExpanded: $showStrategy) {
                    strategyList
                } label: {
                    Label("Strategy on this chart", systemImage: "list.bullet.rectangle").font(.caption.weight(.semibold))
                }
            }
        }
        .task(id: tf) { await load() }
        .fullScreenCover(isPresented: $showFull) {
            TradeChartView(instrument: instrument, levels: levels, markers: markers, defaultTimeframe: tf, trade: trade, plan: plan,
                           fullScreen: true)
        }
    }

    // MARK: Full screen

    private var fullBody: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(instrument.symbol).font(.headline)
                        if let h = hovered {
                            Text("O \(plainPrice(h.open))  H \(plainPrice(h.high))  L \(plainPrice(h.low))  C \(plainPrice(h.close))")
                                .font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary)
                        } else if let last = candles.last {
                            Text("Last \(plainPrice(last.close))").font(.caption2.monospacedDigit()).foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: 4)
                    timeframePicker.frame(maxWidth: wide ? 320 : 220)
                    Button {
                        OrientationLock.allowLandscape(true, rotateTo: wide ? .portrait : .landscapeRight)
                    } label: {
                        Image(systemName: "rotate.right").frame(width: 30, height: 28)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(wide ? "Portrait" : "Landscape")
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark").font(.callout.weight(.semibold)).frame(width: 30, height: 28)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Close")
                }
                ZStack(alignment: .topLeading) {
                    chart(interactive: true)
                    if showStrategy, !strategy.isEmpty {
                        ScrollView {
                            strategyList.padding(10)
                        }
                        .frame(maxWidth: wide ? 360 : .infinity, maxHeight: wide ? geo.size.height * 0.6 : 220)
                        .background(palette.surface.opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(palette.separator))
                        .padding(8)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        zoomButtons
                        Divider().frame(height: 22)
                        layerToggle("Plan", "flag.checkered", $showPlan)
                        layerToggle("Fills", "arrowtriangle.up.fill", $showFills)
                        layerToggle("S/R zones", "line.3.horizontal", $showZones)
                        if !strategy.isEmpty { layerToggle("Strategy", "list.bullet.rectangle", $showStrategy) }
                    }
                }
                Text("Pinch to zoom · drag to move · drag the price or time axis to stretch it · double-tap an axis to reset")
                    .font(.caption2).foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(palette.background.ignoresSafeArea())
        .task(id: tf) { await load() }
        .onAppear { OrientationLock.allowLandscape(true) }
        .onDisappear { OrientationLock.allowLandscape(false) }
    }

    // MARK: Pieces

    private var timeframePicker: some View {
        Picker("Chart", selection: Binding(get: { tf }, set: { timeframe = $0 })) {
            ForEach(Self.choices) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private func chart(interactive: Bool) -> some View {
        ZStack {
            CandleChartView(candles: candles, precision: precision,
                            displayTimeZone: instrument.provider == .upstox ? TimeZone(identifier: "Asia/Kolkata")! : .current,
                            fitToken: "\(instrument.id)|\(tf.rawValue)",
                            locale: instrument.currency == "INR" ? "en-IN" : "en-US",
                            levels: shownLevels, markers: showFills ? markers : [],
                            interactive: interactive, command: command,
                            onCrosshair: { hovered = $0 })
                .opacity(candles.isEmpty ? 0 : 1)
            if candles.isEmpty {
                if let error {
                    Text(error).font(.caption).foregroundStyle(palette.textSecondary).multilineTextAlignment(.center).padding()
                } else if loading {
                    ProgressView()
                }
            }
        }
    }

    private var zoomButtons: some View {
        HStack(spacing: 6) {
            chartButton("plus.magnifyingglass", "Zoom in") { command = ChartCommand(action: .zoomIn) }
            chartButton("minus.magnifyingglass", "Zoom out") { command = ChartCommand(action: .zoomOut) }
            chartButton("arrow.left.and.right.square", "Show all") { command = ChartCommand(action: .fit) }
            chartButton("arrow.right.to.line", "Latest bar") { command = ChartCommand(action: .latest) }
            chartButton("arrow.up.and.down.square", "Fit prices") { command = ChartCommand(action: .autoPrice) }
        }
    }

    private func chartButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.callout).frame(width: 30, height: 26)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel(label)
    }

    private func layerToggle(_ title: String, _ icon: String, _ on: Binding<Bool>) -> some View {
        Button {
            on.wrappedValue.toggle()
        } label: {
            Label(title, systemImage: icon).font(.caption.weight(.semibold)).padding(.horizontal, 2)
        }
        .buttonStyle(.bordered)
        .tint(on.wrappedValue ? palette.accent : palette.neutral)
    }

    private var strategyList: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(strategy.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(palette.textSecondary)
                    Text(line).font(.caption).foregroundStyle(palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            key(palette.accent, "Entry")
            key(palette.down, "Stop")
            key(palette.up, "Targets")
            if trailLevel != nil { key(palette.accent.opacity(0.7), "Trail") }
            if !markers.isEmpty {
                Label("your fills", systemImage: "arrowtriangle.up.fill").font(.caption2).foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(color).frame(width: 14, height: 3)
            Text(text).font(.caption2).foregroundStyle(palette.textSecondary)
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let c = try await market.candles(for: instrument, timeframe: tf)
            candles = c
            error = c.isEmpty ? "No \(tf.label) data for this product." : nil
        } catch {
            candles = []
            self.error = error.localizedDescription
        }
    }
}

/// What gets drawn for a trade or a plan.
enum TradeChart {
    static func levels(_ t: Trade) -> [ChartLevel] {
        var out: [ChartLevel] = []
        let s = TradeMath.summary(t, lastPrice: nil)
        if t.status == .upcoming || s.averageEntry == nil {
            out += zone(t.plannedEntryLow, t.plannedEntryHigh)
        }
        if let avg = s.averageEntry { out.append(ChartLevel(price: avg, title: "Avg entry", kind: .entry, dashed: false, width: 2)) }
        // An investment has no stop or targets to draw.
        guard !t.isInvestment else { return out }
        out.append(ChartLevel(price: t.stopLoss, title: t.stopLoss != t.initialStop ? "Stop (moved)" : "Stop", kind: .stop, dashed: false, width: 2))
        if t.stopLoss != t.initialStop { out.append(ChartLevel(price: t.initialStop, title: "First stop", kind: .muted)) }
        let booked = Set(t.fills.compactMap(\.takeProfitStage))
        for tp in t.takeProfits {
            guard let p = tp.price else { continue }
            let r = tp.rMultiple.map { String(format: " · %gR", $0) } ?? ""
            out.append(ChartLevel(price: p, title: "TP\(tp.stage)\(r)\(booked.contains(tp.stage) ? " ✓" : "")",
                                  kind: booked.contains(tp.stage) ? .muted : .target))
        }
        return out
    }

    static func markers(_ t: Trade) -> [ChartMarker] {
        var out = [ChartMarker(time: t.createdAt, kind: .plan, text: "", below: !t.isLong)]
        let avg = TradeMath.summary(t, lastPrice: nil).averageEntry
        for f in t.fills.sorted(by: { $0.date < $1.date }) {
            let qty = f.quantity.formatted(.number.precision(.fractionLength(0...4)))
            if f.kind == .entry {
                out.append(ChartMarker(time: f.date, kind: .entry, text: "\(t.isLong ? "Buy" : "Sell") \(qty) @ \(plainPrice(f.price))",
                                       below: t.isLong))
            } else {
                let loss = t.isLong ? f.price < (avg ?? f.price) : f.price > (avg ?? f.price)
                let label = (f.takeProfitStage.map { "TP\($0)" } ?? (loss ? "Stop/exit" : "Exit")) + " \(qty) @ \(plainPrice(f.price))"
                out.append(ChartMarker(time: f.date, kind: f.takeProfitStage == nil && loss ? .stop : .exit,
                                       text: label, below: !t.isLong))
            }
        }
        return out
    }

    static func levels(_ plan: TradePlan) -> [ChartLevel] {
        var out = zone(plan.entryLow, plan.entryHigh)
        out.append(ChartLevel(price: plan.stopLoss, title: "Stop", kind: .stop, dashed: false, width: 2))
        for tp in plan.takeProfits {
            let r = tp.rMultiple.map { String(format: " · %gR", $0) } ?? ""
            if let p = tp.price { out.append(ChartLevel(price: p, title: "TP\(tp.stage)\(r)", kind: .target)) }
        }
        return out
    }

    // MARK: Strategy in words

    private static func ladderText(_ tps: [TakeProfit]) -> String {
        switch ProPlan.shape(tps) {
        case .single: return "One target at 2R, everything sold there (Pro plan)."
        case .halfTrail: return "Half sold at 2R, the other half on a 3-ATR trailing stop (Pro plan)."
        case nil:
            let steps = tps.map { "\(Int($0.bookPercent))%" }.joined(separator: " / ")
            return "\(tps.count) profit steps — sell \(steps) at TP1…TP\(tps.count)."
        }
    }

    private static func stopRule(_ tps: [TakeProfit]) -> String {
        ProPlan.shape(tps) != nil
            ? "Stop rule: leave the stop alone until 2R. Then breakeven, and a 3-ATR trail for anything left."
            : "Stop rule: after TP1 → breakeven; after TP2 → TP1; after each later target → the previous one; runner trails 2.5 ATR."
    }

    static func strategy(_ t: Trade, price: Double?, trail: Double?, now: Date = Date()) -> [String] {
        var out: [String] = []
        let s = TradeMath.summary(t, lastPrice: price)
        if t.isInvestment {
            out.append("Investment from the monthly list: no stop-loss and no targets.")
            out.append("Keep it while the list says HOLD (top 20 by 12-month strength, in an uptrend); sell when it says SELL.")
            if let avg = s.averageEntry, let price { out.append("Bought at \(plainPrice(avg)) · now \(plainPrice(price)) (\(String(format: "%+.1f%%", (price / avg - 1) * 100))).") }
            return out
        }
        let risk = abs((s.averageEntry ?? t.plannedEntryMid) - t.initialStop)
        out.append("\(t.isLong ? "Long" : "Short") · \(t.badge.title) · \(t.mode.title). Entry \(plainPrice(t.plannedEntryLow))–\(plainPrice(t.plannedEntryHigh)), first stop \(plainPrice(t.initialStop)) — 1R = \(plainPrice(risk)) per share.")
        out.append(ladderText(t.takeProfits))
        out.append(stopRule(t.takeProfits))
        let booked = Set(t.fills.compactMap(\.takeProfitStage))
        if !booked.isEmpty { out.append("Booked: \(booked.sorted().map { "TP\($0) ✓" }.joined(separator: ", ")).") }
        if t.status == .open, let price {
            if let r = s.rMultiple { out.append("Now \(plainPrice(price)) · \(String(format: "%+.2fR", r)) on the trade.") }
            let toStop = abs(price / t.stopLoss - 1) * 100
            out.append("Stop \(plainPrice(t.stopLoss)) is \(String(format: "%.1f%%", toStop)) away.")
            if let next = t.takeProfits.first(where: { !booked.contains($0.stage) && $0.price != nil }), let p = next.price {
                out.append("Next: TP\(next.stage) \(plainPrice(p)), \(String(format: "%.1f%%", abs(p / price - 1) * 100)) away.")
            }
            if let trail { out.append("Trailing level from the rules today: \(plainPrice(trail)) — move the stop there only if it is above the current stop.") }
        }
        if t.status == .open || t.status == .upcoming {
            let days = Calendar.current.dateComponents([.day], from: now, to: t.completeBy).day ?? 0
            out.append("Time limit: \(t.completeBy.formatted(date: .abbreviated, time: .omitted)) (\(days >= 0 ? "\(days) days left" : "overdue")).")
        }
        return out
    }

    static func strategy(_ plan: TradePlan) -> [String] {
        var out: [String] = []
        out.append("\(plan.side == "long" ? "Buy" : "Sell") in \(plainPrice(plan.entryLow))–\(plainPrice(plan.entryHigh)), stop \(plainPrice(plan.stopLoss)) — 1R = \(plainPrice(plan.riskPerUnit)) per share.")
        out.append(ladderText(plan.takeProfits))
        out.append(stopRule(plan.takeProfits))
        out.append("Time limit \(plan.holdingDays) days (\(plan.completeBy.formatted(date: .abbreviated, time: .omitted))).")
        out.append(contentsOf: plan.notes ?? [])
        return out
    }

    private static func zone(_ lo: Double, _ hi: Double) -> [ChartLevel] {
        if abs(hi - lo) < 1e-12 { return [ChartLevel(price: lo, title: "Entry", kind: .entry)] }
        return [ChartLevel(price: hi, title: "Entry top", kind: .entry), ChartLevel(price: lo, title: "Entry low", kind: .entry)]
    }
}
