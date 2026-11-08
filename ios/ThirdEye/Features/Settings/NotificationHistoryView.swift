import SwiftUI

/// Every notification Third Eye sent: from the PC monitor and from the app, newest first, searchable.
struct NotificationHistoryView: View {
    @Environment(MonitorStore.self) private var monitor
    @Environment(TradeStore.self) private var trades
    @Environment(\.palette) private var palette
    @State private var log = NotificationLog.shared
    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var confirmClear = false

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", pc = "From PC", app = "From app", urgent = "Urgent"
        var id: String { rawValue }
    }

    private var shown: [NotificationEntry] {
        log.entries.filter { e in
            switch filter {
            case .all: true
            case .pc: e.source == .pc
            case .app: e.source == .app
            case .urgent: e.urgent
            }
        }
        .filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.body.localizedCaseInsensitiveContains(search) }
    }

    private var days: [(Date, [NotificationEntry])] {
        let groups = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.at) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.at > $1.at }) }
    }

    var body: some View {
        List { Group {
            Section {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text("Kept on this iPhone (last \(NotificationLog.keep)). PC alerts are collected whenever the app can reach your PC and from Notification Center, so they stay here even after you clear them there.")
            }
            if shown.isEmpty {
                Section { Text(log.entries.isEmpty ? "No notifications yet." : "Nothing matches.").foregroundStyle(palette.textSecondary) }
            }
            ForEach(days, id: \.0) { day, items in
                Section(day.formatted(date: .complete, time: .omitted)) {
                    ForEach(items) { e in row(e) }
                }
            }
        }.skinRows()
        }
        .skinScreen()
        .navigationTitle("Notifications")
        .searchable(text: $search, prompt: "Search title or text")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear", role: .destructive) { confirmClear = true }.disabled(log.entries.isEmpty)
            }
        }
        .confirmationDialog("Clear the notification history on this iPhone?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear history", role: .destructive) { log.clear() }
        }
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        await log.collectDelivered()
        await monitor.collectAlerts()
    }

    @ViewBuilder
    private func row(_ e: NotificationEntry) -> some View {
        let trade = e.tradeID.flatMap(UUID.init(uuidString:)).flatMap { trades.trade(id: $0) }
        let content = VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: e.source == .pc ? "desktopcomputer" : "iphone")
                    .font(.caption).foregroundStyle(palette.textSecondary)
                Text(e.at.formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit()).foregroundStyle(palette.textSecondary)
                if e.urgent { Chip(text: "URGENT", color: palette.down) }
                Spacer()
            }
            Text(e.title).font(.callout.weight(.semibold))
            Text(e.body).font(.callout).foregroundStyle(palette.textSecondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
        if let trade {
            NavigationLink { TradeDetailView(tradeID: trade.id, prices: PriceBook()) } label: { content }
        } else {
            content
        }
    }
}
