import Foundation
import Observation
import UIKit
import UserNotifications

/// What the Windows monitor watches for one trade (mirrors monitor/model.go).
nonisolated struct MonitorWatchTrade: Codable, Hashable, Sendable {
    nonisolated struct Target: Codable, Hashable, Sendable {
        var stage: Int
        var price: Double?
        var r: Double?
        var bookPercent: Double
        var then: String
        var booked: Bool
    }
    var id: String
    var symbol: String
    var provider: String
    var providerKey: String
    var exchange: String
    var segment: String
    var kind: String
    var currency: String
    var side: String
    var status: String
    var mode: String
    var entryLow: Double
    var entryHigh: Double
    var stop: Double
    var initialStop: Double
    var avgEntry: Double?
    var openQuantity: Double
    var contractSize: Double = 1
    var realized: Double = 0
    var targets: [Target]
    var levels: [Level]? = nil
    var baseline: Baseline? = nil
    var completeBy: Date
    var cadenceSeconds: Int
    var updatedAt: Date

    /// The daily chart at entry; the PC re-reads the chart every few hours and alerts when the trade weakens.
    nonisolated struct Baseline: Codable, Hashable, Sendable {
        var timeframe: String
        var vs20: Int?
        var vs50: Int?
        var macd: Int?
        var rsi: Double?
        var atr: Double?
    }

    /// A chart level the trade's reasons rest on (from the analysis); the PC alerts once when it is crossed.
    nonisolated struct Level: Codable, Hashable, Sendable {
        var key: String
        var price: Double
        var above: Bool
        var title: String
        var body: String
        var urgent: Bool
    }

    /// Key support/resistance from the trade watch baseline. Support below a long only matters above the stop
    /// (otherwise the stop alert covers it); the same for resistance above a short.
    ///
    /// `closeOnly` (Pro mode → Close-only breaks): the PC sees the price cross during the day, which is not a break
    /// yet — the alert then says so and is not urgent. The wording is written here, so the PC needs no update.
    static func levels(_ t: Trade, closeOnly: Bool = false) -> [Level]? {
        guard t.status == .open, let b = t.watchBaseline else { return nil }
        var out: [Level] = []
        let sym = t.instrument.symbol
        let bar = b.timeframe == .d1 ? "day" : "bar"
        if t.isLong {
            if let s = b.support, s > t.stopLoss {
                out.append(closeOnly
                    ? Level(key: "support", price: s, above: false, title: "👁 \(sym) · below key support (not confirmed)",
                            body: "Traded below \(FeatureEngine.plain(s)), the support the long case rested on. It only counts if the \(bar) closes below it — about half of such dips close back above. Keep the stop where it is and check Third Eye after the close.",
                            urgent: false)
                    : Level(key: "support", price: s, above: false, title: "⚠️ \(sym) · key support broken",
                            body: "Traded below \(FeatureEngine.plain(s)), the support the long case rested on. Open Third Eye for the trade watch and AI re-check; consider exiting or tightening the stop.",
                            urgent: true))
            }
            if let r = b.resistance {
                out.append(Level(key: "breakout", price: r, above: true, title: "📈 \(sym) · broke above resistance",
                                 body: "Above \(FeatureEngine.plain(r)). Consider trailing the stop rather than exiting early.", urgent: false))
            }
        } else {
            if let r = b.resistance, r < t.stopLoss {
                out.append(closeOnly
                    ? Level(key: "resistance", price: r, above: true, title: "👁 \(sym) · above key resistance (not confirmed)",
                            body: "Traded above \(FeatureEngine.plain(r)), the resistance the short case rested on. It only counts if the \(bar) closes above it — about half of such spikes close back below. Keep the stop where it is and check Third Eye after the close.",
                            urgent: false)
                    : Level(key: "resistance", price: r, above: true, title: "⚠️ \(sym) · key resistance broken",
                            body: "Traded above \(FeatureEngine.plain(r)), the resistance the short case rested on. Open Third Eye for the trade watch and AI re-check; consider exiting or tightening the stop.",
                            urgent: true))
            }
            if let s = b.support {
                out.append(Level(key: "breakout", price: s, above: false, title: "📉 \(sym) · broke below support",
                                 body: "Below \(FeatureEngine.plain(s)). Consider trailing the stop rather than exiting early.", urgent: false))
            }
        }
        return out.isEmpty ? nil : out
    }

    /// How often the PC checks the price while the market is open.
    static func cadence(_ badge: HoldingBadge) -> Int {
        switch badge {
        case .scalp, .intraday: 30
        case .shortTerm, .swing: 300
        case .positional: 1800
        case .longTerm: 3600
        }
    }

    /// Only trades the PC should watch: upcoming (waiting for entry) and open.
    static func from(_ t: Trade) -> MonitorWatchTrade? {
        // Investments have no stop or target to watch; the monthly list decides.
        guard t.status == .upcoming || t.status == .open, !t.isInvestment else { return nil }
        let summary = TradeMath.summary(t, lastPrice: nil)
        let booked = Set(t.fills.compactMap(\.takeProfitStage))
        return MonitorWatchTrade(
            id: t.id.uuidString, symbol: t.instrument.alertName, provider: t.instrument.provider.rawValue,
            providerKey: t.instrument.providerKey, exchange: t.instrument.exchange, segment: t.instrument.segment,
            kind: t.instrument.kind.rawValue, currency: t.instrument.currency, side: t.side, status: t.status.rawValue,
            mode: t.mode.rawValue, entryLow: t.plannedEntryLow, entryHigh: t.plannedEntryHigh, stop: t.stopLoss,
            initialStop: t.initialStop, avgEntry: summary.averageEntry, openQuantity: summary.openQuantity,
            contractSize: t.instrument.contractSize, realized: summary.realized,
            targets: t.takeProfits.map {
                Target(stage: $0.stage, price: $0.price.flatMap { $0 > 0 ? $0 : nil }, r: $0.rMultiple, bookPercent: $0.bookPercent, then: $0.then,
                       booked: booked.contains($0.stage))
            },
            levels: levels(t, closeOnly: ProFlags.stored().watch),
            baseline: t.status == .open ? t.watchBaseline.flatMap { b in
                b.timeframe == .d1 ? Baseline(timeframe: "1d", vs20: b.vs20, vs50: b.vs50, macd: b.macd, rsi: b.rsi, atr: b.atr) : nil
            } : nil,
            completeBy: t.completeBy, cadenceSeconds: cadence(t.badge), updatedAt: t.updatedAt)
    }
}

nonisolated struct MonitorPairRequest: Encodable, Sendable { var code: String; var device: String }

nonisolated struct MonitorLiveActivityRequest: Encodable, Sendable {
    var tradeID: String
    var token: String
    var environment: String
    var bundleID: String
    var teamID: String
}

nonisolated struct MonitorDeviceRequest: Encodable, Sendable {
    var installID: String
    var token: String
    var environment: String
    var name: String
    var teamID: String
    var bundleID: String
}

/// An investment (or NIFTY 50) for the PC's daily check after the close: uptrend for stocks, trend and depth for NIFTY.
nonisolated struct MonitorHolding: Codable, Hashable, Sendable {
    var id: String
    var symbol: String
    var providerKey: String
    /// stock | index
    var kind: String

    /// Open real investments in Third Eye, plus NIFTY 50. Nil while the investment list is off.
    static func from(_ trades: [Trade], invest: Bool) -> [MonitorHolding]? {
        guard invest else { return nil }
        var seen = Set<String>()
        var out: [MonitorHolding] = []
        for t in trades where t.isInvestment && t.status == .open && t.mode == .real && t.instrument.provider == .upstox {
            let key = UpstoxReconciler.productKey(t.instrument.id)
            guard seen.insert(key).inserted else { continue }
            out.append(MonitorHolding(id: key, symbol: t.instrument.symbol, providerKey: t.instrument.providerKey, kind: "stock"))
        }
        let n = ProMarketState.nifty
        out.append(MonitorHolding(id: "nifty", symbol: n.symbol, providerKey: n.providerKey, kind: "index"))
        return out
    }
}

nonisolated struct MonitorWatchPayload: Encodable, Sendable {
    nonisolated struct Settings: Encodable, Sendable {
        var suddenMoveR: Double
        var summaryTimes: [String]
        var timeZone: String
    }
    var trades: [MonitorWatchTrade]
    var settings: Settings
    var holdings: [MonitorHolding]? = nil
}

nonisolated struct MonitorCredentialsPayload: Encodable, Sendable {
    var twelveDataKey: String
    var upstoxToken: String
    var upstoxIssuedAt: Date?
}

/// Go writes times as RFC 3339 with up to 9 fractional digits; ISO8601DateFormatter takes at most 3.
nonisolated func parseMonitorDate(_ s: String) -> Date? {
    var str = s
    if let dot = str.firstIndex(of: "."),
       let zone = str[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
        let digits = str[str.index(after: dot)..<zone]
        let ms = String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
        str = String(str[..<dot]) + "." + ms + String(str[zone...])
    }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: str) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: str)
}

nonisolated struct MonitorAlert: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var tradeID: String?
    var symbol: String?
    var kind: String
    var title: String
    var body: String
    var urgent: Bool
    var at: Date
    var delivered: String?
}

nonisolated struct MonitorStatus: Codable, Sendable {
    nonisolated struct TradeRow: Codable, Sendable, Identifiable {
        var id: String
        var symbol: String
        var lastPrice: Double?
        var lastCheck: Date?
        var marketOpen: Bool
    }
    var version: String
    var startedAt: Date
    var now: Date
    var lastLoopAt: Date
    var watching: Int
    var apns: String
    var devices: Int
    var providers: [String: String]
    var trades: [TradeRow]?
    var alerts: [MonitorAlert]?
    /// What this PC version can do ("holdings": the daily investment and NIFTY check, monitor 0.11+).
    var features: [String]? = nil
    /// IST date of the PC's last daily investment check.
    var holdingsCheckedOn: String? = nil
}

/// Talks to the Third Eye monitor on the user's Windows PC (over Tailscale, HTTPS) and handles push setup.
@Observable
final class MonitorStore {
    static let shared = MonitorStore()

    private(set) var address: String
    private(set) var isPaired: Bool
    private(set) var status: MonitorStatus?
    private(set) var statusError: String?
    private(set) var lastStatusAt: Date?
    private(set) var lastSyncAt: Date?
    private(set) var syncError: String?
    private(set) var notificationsAllowed: Bool?
    var deviceToken: String? {
        didSet { if deviceToken != oldValue { Task { await registerDevice() } } }
    }
    /// Set when a notification is tapped; the main view opens that trade.
    var openTradeID: UUID?
    /// Why iOS refused a push token (normally: the build lacks the Push Notifications capability).
    var pushRegistrationError: String?

    private let keychain = KeychainStore(synchronizable: false)   // this device only
    private static let tokenAccount = "monitor.token"
    private static let addressKey = "monitor.address"
    private var syncTask: Task<Void, Never>?
    private var lastSentCredentials: String?

    private init() {
        address = UserDefaults.standard.string(forKey: Self.addressKey) ?? ""
        isPaired = false
        // A key without an address (the address is lost when the app is reinstalled, the key is not) can't reach
        // anything: start over so the connect boxes show instead of a "Connecting…" that never ends.
        if keychain.contains(Self.tokenAccount) && address.isEmpty {
            try? keychain.delete(Self.tokenAccount)
            SharedStore.delete(SharedStore.tokenAccount)
        }
        isPaired = keychain.contains(Self.tokenAccount) && !address.isEmpty
    }

    /// The PC runs the daily investment and NIFTY check itself (and sends those alerts).
    var checksHoldings: Bool { isOnline && status?.features?.contains("holdings") == true }

    /// Online = it checked prices within the last 15 minutes.
    var isOnline: Bool {
        guard let s = status, statusError == nil else { return false }
        return s.now.timeIntervalSince(s.lastLoopAt) < 15 * 60
    }

    /// A Tailscale address (100.64.0.0/10), typed when the iPhone can't resolve the PC's name.
    nonisolated static func isTailscaleIP(_ s: String) -> Bool {
        let parts = s.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, s.split(separator: ".").count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 100 && (64...127).contains(parts[1])
    }

    /// The name → HTTPS (Tailscale certificate). A Tailscale IP → plain HTTP on port 8788, which is still
    /// encrypted end to end by Tailscale's WireGuard tunnel and reachable only from your own devices.
    nonisolated static func url(_ target: String, _ path: String) -> URL? {
        isTailscaleIP(target) ? URL(string: "http://\(target):8788\(path)") : URL(string: "https://\(target)\(path)")
    }

    nonisolated static func normalize(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["https://", "http://"] where s.hasPrefix(p) { s.removeFirst(p.count) }
        while s.hasSuffix("/") || s.hasSuffix(".") { s.removeLast() }
        return s
    }

    // MARK: HTTP

    nonisolated enum MonitorError: LocalizedError {
        case unreachable(String), refused(String), notPaired
        var errorDescription: String? {
            switch self {
            case .unreachable(let m): "Can't reach your PC (\(m)). Check that Tailscale is on, on both the iPhone and the PC, and that the PC is awake."
            case .refused(let m): m
            case .notPaired: "Not connected to a PC yet."
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let s = try decoder.singleValueContainer().decode(String.self)
            return parseMonitorDate(s) ?? .distantPast
        }
        return d
    }()

    private func request(_ method: String, _ path: String, body: (any Encodable)? = nil, auth: Bool = true,
                         host: String? = nil) async throws -> Data {
        let target = host ?? address
        guard !target.isEmpty, let url = Self.url(target, path) else { throw MonitorError.notPaired }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if auth {
            guard let token = try? keychain.get(Self.tokenAccount) else { throw MonitorError.notPaired }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body { req.httpBody = try Self.encoder.encode(body) }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw MonitorError.unreachable((error as? URLError)?.localizedDescription ?? error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            if code == 401, auth { forgetPairing() }
            throw MonitorError.refused(message ?? "Your PC answered \(code).")
        }
        return data
    }

    // MARK: Pairing

    func pair(address raw: String, code: String) async throws {
        let host = Self.normalize(raw)
        let body = MonitorPairRequest(code: code.trimmingCharacters(in: .whitespaces), device: UIDevice.current.name)
        let data = try await request("POST", "/v1/pair", body: body, auth: false, host: host)
        guard let token = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["token"] as? String else {
            throw MonitorError.refused("Unexpected answer from the PC.")
        }
        try keychain.set(token, for: Self.tokenAccount)
        SharedStore.write(Data(token.utf8), account: SharedStore.tokenAccount)
        address = host
        UserDefaults.standard.set(host, forKey: Self.addressKey)
        isPaired = true
        lastSentCredentials = nil
    }

    func unpair() async {
        _ = try? await request("DELETE", "/v1/pair")
        forgetPairing()
    }

    private func forgetPairing() {
        try? keychain.delete(Self.tokenAccount)
        SharedStore.delete(SharedStore.tokenAccount)
        isPaired = false
        status = nil
    }

    // MARK: Push notifications

    func requestNotifications() async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        notificationsAllowed = granted
        if granted { UIApplication.shared.registerForRemoteNotifications() }
    }

    func refreshNotificationPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notificationsAllowed = true
        case .denied: notificationsAllowed = false
        default: notificationsAllowed = nil   // never asked yet: show "Allow notifications", not "off"
        }
        if notificationsAllowed == true { UIApplication.shared.registerForRemoteNotifications() }
    }

    func registerDevice() async {
        guard isPaired, let deviceToken else { return }
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        let prefix = (Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String) ?? ""
        let device = MonitorDeviceRequest(installID: UIDevice.current.identifierForVendor?.uuidString ?? deviceToken,
                            token: deviceToken, environment: environment, name: UIDevice.current.name,
                            teamID: prefix.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
                            bundleID: Bundle.main.bundleIdentifier ?? "com.jondhale.thirdeye")
        do { _ = try await request("PUT", "/v1/device", body: device); syncError = nil }
        catch { syncError = error.localizedDescription }
    }

    // MARK: Live Activities

    /// Hands a Lock Screen card's push token to the PC, which then updates the card while the app is closed.
    func registerLiveActivity(tradeID: String, token: String) async {
        guard isPaired else { return }
        #if DEBUG
        let environment = "development"
        #else
        let environment = "production"
        #endif
        let prefix = (Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String) ?? ""
        let body = MonitorLiveActivityRequest(tradeID: tradeID, token: token, environment: environment,
                                              bundleID: Bundle.main.bundleIdentifier ?? "com.jondhale.thirdeye",
                                              teamID: prefix.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        do { _ = try await request("PUT", "/v1/live-activity", body: body) }
        catch { syncError = "Lock Screen card: \(error.localizedDescription)" }
    }

    /// Lets the Home Screen widget ask the PC for prices (copies the pairing token to the shared keychain item).
    func shareTokenWithWidget() {
        guard isPaired, let token = try? keychain.get(Self.tokenAccount) else { return }
        if SharedStore.read(SharedStore.tokenAccount) != Data(token.utf8) {
            SharedStore.write(Data(token.utf8), account: SharedStore.tokenAccount)
        }
    }

    func endLiveActivity(tradeID: String) async {
        guard isPaired else { return }
        _ = try? await request("DELETE", "/v1/live-activity/\(tradeID)")
    }

    // MARK: Sync

    /// Debounced: many quick edits send one update.
    func scheduleSync(_ trades: [Trade]) {
        guard isPaired else { return }
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { return }
            await syncTrades(trades)
        }
    }

    func syncTrades(_ trades: [Trade]) async {
        guard isPaired else { return }
        let payload = MonitorWatchPayload(trades: trades.compactMap(MonitorWatchTrade.from),
                                          settings: .init(suddenMoveR: 1, summaryTimes: ["09:00", "21:00"],
                                                          timeZone: TimeZone.current.identifier),
                                          holdings: MonitorHolding.from(trades, invest: ProFlags.stored().invest))
        do {
            _ = try await request("PUT", "/v1/watch", body: payload)
            lastSyncAt = Date()
            syncError = nil
        } catch {
            syncError = error.localizedDescription
        }
    }

    /// Sends the Twelve Data key and today's Upstox token when they change, so the PC can fetch those prices.
    func syncCredentials(market: MarketStore) async {
        guard isPaired else { return }
        let creds = market.monitorCredentials()
        let fingerprint = "\(creds.twelveDataKey ?? "")|\(creds.upstoxToken ?? "")"
        guard fingerprint != lastSentCredentials else { return }
        do {
            _ = try await request("PUT", "/v1/credentials",
                                  body: MonitorCredentialsPayload(twelveDataKey: creds.twelveDataKey ?? "",
                                                                  upstoxToken: creds.upstoxToken ?? "",
                                                                  upstoxIssuedAt: creds.upstoxIssued))
            lastSentCredentials = fingerprint
        } catch {
            syncError = error.localizedDescription
        }
    }

    func refreshStatus() async {
        guard isPaired else { return }
        do {
            let data = try await request("GET", "/v1/status")
            status = try Self.decoder.decode(MonitorStatus.self, from: data)
            statusError = nil
            if let alerts = status?.alerts { NotificationLog.shared.addPC(alerts) }
        } catch {
            statusError = error.localizedDescription
        }
        lastStatusAt = Date()
    }

    /// The PC's full alert history (monitor 0.10.5+: up to 200), else the 30 in the status, into the log.
    func collectAlerts() async {
        guard isPaired else { return }
        if let data = try? await request("GET", "/v1/alerts"),
           let alerts = try? Self.decoder.decode([MonitorAlert].self, from: data) {
            NotificationLog.shared.addPC(alerts)
        } else {
            await refreshStatus()
        }
    }

    func sendTestAlert() async throws -> String {
        let data = try await request("POST", "/v1/test-alert")
        return ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["delivered"] as? String) ?? "sent"
    }

    /// Everything at once — on launch, on returning to the app, after pairing.
    func refreshAll(trades: [Trade], market: MarketStore) async {
        guard isPaired else { return }
        await refreshNotificationPermission()
        await registerDevice()
        await syncCredentials(market: market)
        await syncTrades(trades)
        await refreshStatus()
    }
}

// MARK: - Connection self-test (0.22.0)

/// One link of the chain iPhone → Tailscale → PC monitor → prices → alerts.
nonisolated struct MonitorCheck: Identifiable, Hashable, Sendable {
    nonisolated enum State: Sendable { case ok, failed, warning, skipped }
    var id: Int
    var title: String
    var state: State
    var detail: String
    /// What to do when it failed.
    var fix: String?
}

extension MonitorStore {
    /// Runs the checks in order; after the first failure the rest are marked "not checked".
    func selfTest(typedAddress: String? = nil) async -> [MonitorCheck] {
        var out: [MonitorCheck] = []
        var stopped = false
        func add(_ title: String, _ state: MonitorCheck.State, _ detail: String, fix: String? = nil) {
            out.append(MonitorCheck(id: out.count + 1, title: title, state: stopped ? .skipped : state,
                                    detail: stopped ? "Not checked — fix the step above first." : detail, fix: stopped ? nil : fix))
            if state == .failed { stopped = true }
        }
        let target = address.isEmpty ? Self.normalize(typedAddress ?? "") : address
        let token = try? keychain.get(Self.tokenAccount)

        // 1. Address
        if target.isEmpty {
            add("PC address", .failed, "No PC address on this iPhone.",
                fix: "On the PC, in C:\\ThirdEye, run  .\\thirdeye-monitor pair  (PowerShell as administrator) and type the address it shows into the box above, then run the test again.")
        } else {
            add("PC address", .ok, Self.isTailscaleIP(target) ? "\(target) (Tailscale IP, port 8788)" : "\(target) (Tailscale name, HTTPS)")
        }

        // 2. Reach the PC  3. The monitor answers
        var reached = false
        if !stopped, let url = Self.url(target, "/healthz") {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                reached = true
                add("iPhone reaches the PC", .ok, "The PC answered over Tailscale.")
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" {
                    add("Third Eye monitor is running", .ok, "The monitor answered “ok”.")
                } else {
                    add("Third Eye monitor is running", .failed, "Something answered at this address (HTTP \(code)), but not the Third Eye monitor.",
                        fix: "On the PC run  .\\thirdeye-monitor install  again (PowerShell as administrator, in C:\\ThirdEye) so Tailscale publishes the monitor.")
                }
            } catch {
                let e = error as? URLError
                var why = "", fix = ""
                switch e?.code {
                case .cannotFindHost, .dnsLookupFailed:
                    (why, fix) = ("The name “\(target)” can't be found.",
                                  "Turn Tailscale ON on this iPhone (same account as the PC). If it is on, use the PC's 100.x.y.z address instead of the name — .\\thirdeye-monitor pair  prints it.")
                case .notConnectedToInternet:
                    (why, fix) = ("This iPhone is offline.", "Connect to Wi-Fi or mobile data, turn Tailscale on, then test again.")
                case .timedOut, .cannotConnectToHost, .networkConnectionLost:
                    (why, fix) = ("No answer from the PC.",
                                  "Check, in this order: Tailscale is ON on this iPhone; the PC is awake and Tailscale shows “Connected” there, on the same account; on the PC  .\\thirdeye-monitor status  works — if not, run  .\\thirdeye-monitor install.")
                case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                     .serverCertificateHasUnknownRoot, .appTransportSecurityRequiresSecureConnection:
                    (why, fix) = ("The secure connection to the name failed (HTTPS is not set up for your Tailscale network).",
                                  "Connect with the PC's 100.x.y.z address instead of the name, or run  .\\thirdeye-monitor install  on the PC and open the link it shows to allow HTTPS.")
                default:
                    (why, fix) = (e?.localizedDescription ?? error.localizedDescription,
                                  "Check Tailscale on both devices and that the PC is awake, then test again.")
                }
                add("iPhone reaches the PC", .failed, why, fix: fix)
            }
        } else if !stopped {
            add("iPhone reaches the PC", .failed, "“\(target)” is not a usable address.", fix: "Type the name or the 100.x.y.z address exactly as  .\\thirdeye-monitor pair  prints it.")
        }
        if stopped && out.count < 3 {
            if out.count < 2 { add("iPhone reaches the PC", .skipped, "") }
            add("Third Eye monitor is running", .skipped, "")
        }

        // 4. Pairing key
        var status: MonitorStatus?
        if !stopped, reached {
            if let token, !address.isEmpty, let url = Self.url(target, "/v1/status") {
                var req = URLRequest(url: url, timeoutInterval: 10)
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                do {
                    let (data, response) = try await URLSession.shared.data(for: req)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if code == 200, let s = try? Self.decoder.decode(MonitorStatus.self, from: data) {
                        status = s
                        add("The PC knows this iPhone", .ok, "The pairing key was accepted.")
                    } else if code == 401 || code == 403 {
                        add("The PC knows this iPhone", .failed, "The PC refused this iPhone's key (it was paired with another install, or the PC's data was reset).",
                            fix: "Tap “Disconnect this iPhone”, run  .\\thirdeye-monitor pair  on the PC, and connect with the new 6-digit code.")
                    } else {
                        add("The PC knows this iPhone", .failed, "The PC answered \(code).", fix: "Update the monitor on the PC to the latest version, then pair again.")
                    }
                } catch {
                    add("The PC knows this iPhone", .failed, error.localizedDescription, fix: "Run the test again; if it repeats, pair again with a new code.")
                }
            } else {
                add("The PC knows this iPhone", .failed, "This iPhone is not paired yet.",
                    fix: "The PC is reachable. Run  .\\thirdeye-monitor pair  on the PC and enter the 6-digit code above within the time it shows.")
            }
        } else {
            add("The PC knows this iPhone", .skipped, "")
        }

        // 5. Version and price loop  6. Prices  7. Alerts
        if let s = status, !stopped {
            let fresh = s.now.timeIntervalSince(s.lastLoopAt) < 15 * 60
            let current = s.features?.contains("holdings") == true
            if !fresh {
                add("Monitor is checking prices", .failed, "Version \(s.version). Its last price check was \(Int(s.now.timeIntervalSince(s.lastLoopAt) / 60)) minutes ago.",
                    fix: "Restart it on the PC:  .\\thirdeye-monitor install  (PowerShell as administrator).")
            } else {
                add("Monitor is checking prices", current ? .ok : .warning,
                    "Version \(s.version), watching \(s.watching) trade\(s.watching == 1 ? "" : "s"), last check under 15 minutes ago."
                        + (current ? "" : " An older version: it has no daily investment check."),
                    fix: current ? nil : "Update the monitor (docs → Updating the monitor) to 0.11 or later.")
            }
            let bad = s.providers.filter { $0.value.localizedCaseInsensitiveContains("login needed") || $0.value.localizedCaseInsensitiveContains("no key")
                || $0.value.localizedCaseInsensitiveContains("error") || $0.value.localizedCaseInsensitiveContains("fail") }
            if bad.isEmpty {
                add("The PC can read prices", .ok, s.providers.isEmpty ? "No price source in use yet (no trades to watch)."
                    : s.providers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "))
            } else {
                add("The PC can read prices", .warning, bad.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "),
                    fix: "Log in to Upstox in Third Eye today (Settings → Market data); the app passes the login to the PC by itself.")
            }
            await refreshNotificationPermission()
            if notificationsAllowed == false {
                add("Alerts can reach this iPhone", .failed, "Notifications are off for Third Eye.", fix: "iPhone Settings → Third Eye → Notifications → Allow.")
            } else if let e = pushRegistrationError {
                add("Alerts can reach this iPhone", .failed, "iOS gave no push address: \(e)", fix: "Install the latest TestFlight build and open it once while online.")
            } else if s.apns != "ready" {
                add("Alerts can reach this iPhone", .warning, "Apple push on the PC: \(s.apns).",
                    fix: s.apns.contains("no key") ? "Put the AuthKey_….p8 file next to thirdeye-monitor.exe on the PC (see the alerts guide)." : "Open Third Eye once while connected, then tap “Send a test alert”.")
            } else {
                add("Alerts can reach this iPhone", .ok, "Notifications allowed and Apple push ready (\(s.devices) device\(s.devices == 1 ? "" : "s")). Tap “Send a test alert” to see one arrive.")
            }
        } else {
            add("Monitor is checking prices", .skipped, "")
            add("The PC can read prices", .skipped, "")
            add("Alerts can reach this iPhone", .skipped, "")
        }
        return out
    }
}

