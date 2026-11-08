import Foundation
import Observation
import UserNotifications

/// Every notification Third Eye sent you, kept in the app: alerts from the PC monitor (pulled from the PC and
/// picked up from Notification Center) and the app's own (trade watch, follow-ups, weekly thesis check).
nonisolated struct NotificationEntry: Codable, Hashable, Sendable, Identifiable {
    nonisolated enum Source: String, Codable, Sendable { case pc, app }
    var id: String
    var source: Source
    var kind: String
    var title: String
    var body: String
    var at: Date
    var tradeID: String?
    var urgent = false
}

@Observable
final class NotificationLog {
    static let shared = NotificationLog()
    private(set) var entries: [NotificationEntry] = []
    static let keep = 500

    private static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("notification-log.json")
    }

    private init() {
        if let d = try? Data(contentsOf: Self.url),
           let v = try? JSONDecoder().decode([NotificationEntry].self, from: d) { entries = v }
    }

    /// Adds new entries (same id, or same title + body within 2 minutes, counts as the same notification).
    func add(_ new: [NotificationEntry]) {
        var changed = false
        for e in new where !entries.contains(where: { Self.same($0, e) }) {
            entries.append(e)
            changed = true
        }
        guard changed else { return }
        entries.sort { $0.at > $1.at }
        if entries.count > Self.keep { entries = Array(entries.prefix(Self.keep)) }
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: Self.url, options: .atomic) }
    }

    func add(_ e: NotificationEntry) { add([e]) }

    func clear() {
        entries = []
        try? FileManager.default.removeItem(at: Self.url)
    }

    nonisolated static func same(_ a: NotificationEntry, _ b: NotificationEntry) -> Bool {
        a.id == b.id || (a.title == b.title && a.body == b.body && abs(a.at.timeIntervalSince(b.at)) < 120)
    }

    /// The app's own notification: logs it, then shows it.
    static func post(_ content: UNMutableNotificationContent, id: String, kind: String, tradeID: String?) async {
        shared.add(NotificationEntry(id: id, source: .app, kind: kind, title: content.title, body: content.body, at: Date(),
                                     tradeID: tradeID, urgent: content.interruptionLevel == .timeSensitive))
        let center = UNUserNotificationCenter.current()
        let s = await center.notificationSettings()
        guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// One delivered notification (shown or tapped) — from the PC if it carries the PC's alert id.
    nonisolated static func entry(_ n: UNNotification) -> NotificationEntry {
        let info = n.request.content.userInfo
        let alertID = info["alertID"] as? String
        return NotificationEntry(id: alertID ?? n.request.identifier, source: alertID != nil ? .pc : .app,
                                 kind: info["kind"] as? String ?? "alert", title: n.request.content.title,
                                 body: n.request.content.body, at: n.date, tradeID: info["tradeID"] as? String,
                                 urgent: n.request.content.interruptionLevel == .timeSensitive)
    }

    /// Picks up whatever is still in Notification Center (PC alerts that arrived while the app was closed).
    func collectDelivered() async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        add(delivered.map(Self.entry))
    }

    func addPC(_ alerts: [MonitorAlert]) {
        add(alerts.map { a in
            NotificationEntry(id: a.id, source: .pc, kind: a.kind, title: a.title, body: a.body, at: a.at,
                              tradeID: a.tradeID, urgent: a.urgent)
        })
    }
}
