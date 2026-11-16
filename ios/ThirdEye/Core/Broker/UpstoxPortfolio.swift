import Foundation

// Read-only view of your Upstox account: fills, positions, holdings and stop orders. Nothing here can place,
// change or cancel an order (that would need a registered static IP under the April 2026 rules).

nonisolated struct BrokerFill: Hashable, Sendable, Identifiable {
    var id: String              // "upstox:<trade_id>" (exchange trade ID)
    var instrumentKey: String   // NSE_EQ|INE849A01020 — the same key Third Eye uses for the product
    var symbol: String
    var exchange: String
    var isBuy: Bool
    var quantity: Double
    var price: Double
    var date: Date
    var product: String?        // D (delivery) / I (intraday) / CO …
    /// The order this execution belongs to (today's trades only). One order is often filled in many pieces.
    var orderID: String? = nil
    /// After grouping: every exchange trade ID in this fill ("upstox:<trade_id>"), `id` included.
    var pieceIDs: [String] = []
    var pieces: Int { max(1, pieceIDs.count) }
}

nonisolated struct BrokerPosition: Hashable, Sendable, Identifiable {
    var id: String { "\(source):\(instrumentKey):\(product ?? "")" }
    var instrumentKey: String
    var symbol: String
    var exchange: String
    var quantity: Double        // signed: + long, − short
    var averagePrice: Double
    var lastPrice: Double?
    var pnl: Double?
    var product: String?
    var source: String          // position / holding
    /// Holdings only: shares bought on the last trading day that have not reached the demat account yet (T1).
    var t1Quantity: Double = 0
}

nonisolated struct BrokerStop: Hashable, Sendable {
    var instrumentKey: String
    var isBuy: Bool             // a buy stop protects a short
    var trigger: Double
    var quantity: Double
    var kind: String            // SL order / GTT
}

/// A buy/sell order waiting at Upstox (placed, scheduled for the next session, or open) — not a stop-loss.
/// One GTT order at Upstox with every live leg: a stop, a target, or both (OCO).
nonisolated struct BrokerGTT: Hashable, Sendable, Identifiable {
    var id: String
    var instrumentKey: String
    var isBuy: Bool
    var quantity: Double
    var stop: Double?
    var target: Double?

    var kindText: String { stop != nil && target != nil ? "OCO" : stop != nil ? "Stop only" : "Target only" }
}

nonisolated struct BrokerOrder: Hashable, Sendable, Identifiable {
    var id: String
    var instrumentKey: String
    var symbol: String
    var exchange: String
    var isBuy: Bool
    var quantity: Double        // still to fill
    var price: Double?          // nil = market
    var status: String          // "scheduled" (after-market order) / "open" …
}

nonisolated struct BrokerFunds: Hashable, Sendable {
    var available: Double       // cash free to buy with (equity segment)
    var used: Double            // blocked by orders and positions
    var at: Date
}

nonisolated struct BrokerSnapshot: Sendable {
    var fills: [BrokerFill]
    var positions: [BrokerPosition]
    var stops: [BrokerStop]
    var warnings: [String]
    var orders: [BrokerOrder] = []
    var funds: BrokerFunds? = nil
    var gtts: [BrokerGTT] = []
}

nonisolated enum UpstoxPortfolioError: LocalizedError {
    case notLoggedIn
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: "Log in to Upstox first (Settings → Market Data). The session ends every morning around 3:30 AM."
        case .http(let code, let msg): code == 401 ? "Upstox session expired — log in again in Settings → Market Data." : "Upstox \(code): \(msg)"
        }
    }
}

nonisolated struct UpstoxPortfolioClient: Sendable {
    let accessToken: String
    var session: URLSession = .shared

    static let ist = TimeZone(identifier: "Asia/Kolkata")!

    private func get(_ path: String, query: [String: String] = [:]) async throws -> Any {
        var c = URLComponents(string: "https://api.upstox.com\(path)")!
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var r = URLRequest(url: c.url!, timeoutInterval: 20)
        r.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: r)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let obj = try? JSONSerialization.jsonObject(with: data)
        guard code == 200 else {
            let msg = ((obj as? [String: Any])?["errors"] as? [[String: Any]])?.first?["message"] as? String ?? "request failed"
            throw UpstoxPortfolioError.http(code, msg)
        }
        return (obj as? [String: Any])?["data"] ?? []
    }

    /// Everything at once; a part that fails becomes a warning instead of failing the whole sync.
    func snapshot(historyDays: Int = 30, now: Date = Date()) async throws -> BrokerSnapshot {
        var warnings: [String] = []
        var fills: [String: BrokerFill] = [:]
        // Today's fills carry exact times; older ones come from trade history (date only).
        do {
            for f in Self.parseTradesToday(try await get("/v2/order/trades/get-trades-for-day")) { fills[f.id] = f }
        } catch let e as UpstoxPortfolioError {
            if case .http(401, _) = e { throw e }
            warnings.append("Today's trades: \(e.localizedDescription)")
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = Self.ist
        let start = f.string(from: now.addingTimeInterval(-Double(historyDays) * 86_400))
        // History up to yesterday only: today's fills come from the endpoint above (Upstox lists them in both,
        // with different IDs, which would add them twice).
        let end = f.string(from: now.addingTimeInterval(-86_400))
        for segment in ["EQ", "FO"] {
            do {
                let data = try await get("/v2/charges/historical-trades",
                                         query: ["segment": segment, "start_date": start, "end_date": end, "page_number": "1", "page_size": "500"])
                for h in Self.parseHistory(data) where fills[h.id] == nil && !fills.values.contains(where: { Self.sameFill($0, h) }) {
                    fills[h.id] = h
                }
            } catch {
                warnings.append("Trade history (\(segment)): \(error.localizedDescription)")
            }
        }
        var positions: [BrokerPosition] = []
        do { positions += Self.parsePositions(try await get("/v2/portfolio/short-term-positions")) }
        catch { warnings.append("Positions: \(error.localizedDescription)") }
        do { positions += Self.parseHoldings(try await get("/v2/portfolio/long-term-holdings")) }
        catch { warnings.append("Holdings: \(error.localizedDescription)") }
        var stops: [BrokerStop] = []
        var orders: [BrokerOrder] = []
        do {
            let all = try await get("/v2/order/retrieve-all")
            stops += Self.parseStopOrders(all)
            orders = Self.parsePendingOrders(all)
        } catch { warnings.append("Orders: \(error.localizedDescription)") }
        var gtts: [BrokerGTT] = []
        do {
            let g = try await get("/v3/order/gtt")
            stops += Self.parseGTT(g)
            gtts = Self.parseGTTOrders(g)
        } catch { warnings.append("GTT orders: \(error.localizedDescription)") }
        // Upstox doesn't serve funds between midnight and 5:30 AM: no warning for that.
        let funds = try? Self.parseFunds(await get("/v2/user/get-funds-and-margin", query: ["segment": "SEC"]))
        return BrokerSnapshot(fills: fills.values.sorted { $0.date < $1.date }, positions: positions, stops: stops, warnings: warnings,
                              orders: orders, funds: funds, gtts: gtts)
    }

    // MARK: Parsing (tolerant: Upstox uses both trading_symbol and tradingsymbol)

    private static func rows(_ any: Any) -> [[String: Any]] {
        if let a = any as? [[String: Any]] { return a }
        if let d = any as? [String: Any] {
            for k in ["trades", "data", "trade_data"] { if let a = d[k] as? [[String: Any]] { return a } }
        }
        return []
    }

    private static func num(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private static func str(_ d: [String: Any], _ keys: String...) -> String? {
        for k in keys { if let s = d[k] as? String, !s.isEmpty { return s } }
        return nil
    }

    /// The same execution reported twice (today's list and trade history): same share, side, size, price and day.
    static func sameFill(_ a: BrokerFill, _ b: BrokerFill) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = ist
        return UpstoxReconciler.productKey(a.instrumentKey) == UpstoxReconciler.productKey(b.instrumentKey) && a.isBuy == b.isBuy
            && abs(a.quantity - b.quantity) < 1e-9 && abs(a.price - b.price) < 0.01 && cal.isDate(a.date, inSameDayAs: b.date)
    }

    static func parseTimestamp(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = ist
        // Upstox sends today's trades as "13-Nov-2026 14:11:05"; without that format every piece got the sync time.
        for format in ["yyyy-MM-dd HH:mm:ss", "dd-MMM-yyyy HH:mm:ss", "dd-MM-yyyy HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss",
                       "yyyy-MM-dd HH:mm:ss.SSS", "dd-MMM-yyyy", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    static func parseTradesToday(_ data: Any) -> [BrokerFill] {
        rows(data).compactMap { r in
            guard let tradeID = str(r, "trade_id"), let key = str(r, "instrument_token", "instrument_key"),
                  let q = num(r["quantity"]), q > 0, let p = num(r["average_price"] ?? r["price"]), p > 0 else { return nil }
            return BrokerFill(id: "upstox:\(tradeID)", instrumentKey: key, symbol: str(r, "trading_symbol", "tradingsymbol") ?? key,
                              exchange: str(r, "exchange") ?? "", isBuy: (str(r, "transaction_type") ?? "").uppercased() == "BUY",
                              quantity: q, price: p,
                              date: parseTimestamp(str(r, "exchange_timestamp", "order_timestamp")) ?? Date(),
                              product: str(r, "product"), orderID: str(r, "order_id"))
        }
    }

    static func parseHistory(_ data: Any) -> [BrokerFill] {
        rows(data).compactMap { r in
            guard let tradeID = str(r, "trade_id"), let key = str(r, "instrument_token", "instrument_key"),
                  let q = num(r["quantity"]), q > 0, let p = num(r["price"]), p > 0 else { return nil }
            // Date only: place it at the market open (09:15 IST) of that day.
            let day = parseTimestamp(str(r, "trade_date")) ?? Date()
            return BrokerFill(id: "upstox:\(tradeID)", instrumentKey: key, symbol: str(r, "symbol", "scrip_name") ?? key,
                              exchange: str(r, "exchange") ?? "", isBuy: (str(r, "transaction_type") ?? "").uppercased() == "BUY",
                              quantity: q, price: p, date: day.addingTimeInterval(9 * 3600 + 15 * 60), product: nil)
        }
    }

    static func parsePositions(_ data: Any) -> [BrokerPosition] {
        rows(data).compactMap { r in
            guard let key = str(r, "instrument_token", "instrument_key"), let q = num(r["quantity"]), q != 0 else { return nil }
            // Upstox can send average_price 0 for a delivery bought today: fall back to the buy/sell price, then the last price.
            let sideKeys = q > 0 ? ["buy_price", "day_buy_price", "overnight_buy_price"] : ["sell_price", "day_sell_price", "overnight_sell_price"]
            let avg = (["average_price"] + sideKeys + ["last_price", "close_price"]).lazy.compactMap { num(r[$0]) }.first { $0 > 0 } ?? 0
            return BrokerPosition(instrumentKey: key, symbol: str(r, "trading_symbol", "tradingsymbol") ?? key, exchange: str(r, "exchange") ?? "",
                                  quantity: q, averagePrice: avg, lastPrice: num(r["last_price"]), pnl: num(r["pnl"]),
                                  product: str(r, "product"), source: "position")
        }
    }

    static func parseHoldings(_ data: Any) -> [BrokerPosition] {
        rows(data).compactMap { r in
            // Shares bought on the last trading day are also reported in t1_quantity until they settle (Upstox's app
            // shows "Qty 0 · T1 17"). Upstox documents `quantity` as the total holding, T1 included, so the two are not
            // added: that counted Friday's buys twice on Monday (IDEA 3,900 for 1,950, 0.27.0). The larger of the two
            // is right whether or not a reply leaves the T1 shares out of `quantity`.
            let t1 = max(0, num(r["t1_quantity"]) ?? 0)
            guard let key = str(r, "instrument_token", "instrument_key") else { return nil }
            let q = max(max(0, num(r["quantity"]) ?? 0), t1)
            guard q > 0 else { return nil }
            return BrokerPosition(instrumentKey: key, symbol: str(r, "trading_symbol", "tradingsymbol") ?? key, exchange: str(r, "exchange") ?? "",
                                  quantity: q, averagePrice: ["average_price", "last_price", "close_price"].lazy.compactMap { num(r[$0]) }.first { $0 > 0 } ?? 0,
                                  lastPrice: num(r["last_price"]),
                                  pnl: num(r["pnl"]), product: "D", source: "holding", t1Quantity: t1)
        }
    }

    /// Pending stop-loss orders (SL / SL-M with a trigger price).
    static func parseStopOrders(_ data: Any) -> [BrokerStop] {
        rows(data).compactMap { r in
            let type = (str(r, "order_type") ?? "").uppercased()
            let status = (str(r, "status") ?? "").lowercased()
            let pendingStates = ["open", "trigger pending", "pending", "after market order req received", "modified", "put order req received"]
            guard type.hasPrefix("SL"), pendingStates.contains(status), let key = str(r, "instrument_token", "instrument_key"),
                  let trig = num(r["trigger_price"]), trig > 0 else { return nil }
            let q = num(r["pending_quantity"]) ?? num(r["quantity"]) ?? 0
            return BrokerStop(instrumentKey: key, isBuy: (str(r, "transaction_type") ?? "").uppercased() == "BUY",
                              trigger: trig, quantity: q, kind: "SL order")
        }
    }

    /// Buy/sell orders still waiting to fill (including after-market orders scheduled for the next session).
    static func parsePendingOrders(_ data: Any) -> [BrokerOrder] {
        rows(data).compactMap { r in
            let type = (str(r, "order_type") ?? "").uppercased()
            let status = (str(r, "status") ?? "").lowercased()
            let waiting = ["open", "open pending", "validation pending", "put order req received", "after market order req received",
                           "modify pending", "modified", "not modified", "pending"]
            guard !type.hasPrefix("SL"), waiting.contains(status), let key = str(r, "instrument_token", "instrument_key") else { return nil }
            let q = num(r["pending_quantity"]) ?? num(r["quantity"]) ?? 0
            guard q > 0 else { return nil }
            let price = num(r["price"]).flatMap { $0 > 0 ? $0 : nil }
            return BrokerOrder(id: str(r, "order_id") ?? UUID().uuidString, instrumentKey: key,
                               symbol: str(r, "trading_symbol", "tradingsymbol") ?? key, exchange: str(r, "exchange") ?? "",
                               isBuy: (str(r, "transaction_type") ?? "").uppercased() == "BUY", quantity: q,
                               price: type == "MARKET" ? nil : price,
                               status: status.contains("after market") || (r["is_amo"] as? Bool) == true ? "scheduled" : "open")
        }
    }

    /// Active GTT orders with a STOPLOSS leg. Upstox v3 keeps the status and side on each rule (leg), not on the
    /// order: a GTT whose stop leg was cancelled, triggered, completed, expired or failed is not a live stop.
    static let liveGTTLeg: Set<String> = ["scheduled", "pending", "active"]

    static func parseGTT(_ data: Any) -> [BrokerStop] {
        var seen = Set<String>()
        return rows(data).compactMap { r in
            if let top = str(r, "status")?.lowercased(), !["active", "scheduled", "pending"].contains(top) { return nil }
            guard let key = str(r, "instrument_token", "instrument_key"),
                  let rules = r["rules"] as? [[String: Any]] else { return nil }
            let topSide = (str(r, "transaction_type") ?? "").uppercased()
            // A stop leg, or a single-leg GTT that fires on the losing side (sell below / buy above).
            guard let sl = rules.first(where: { ($0["strategy"] as? String)?.uppercased() == "STOPLOSS" })
                    ?? rules.first(where: { gttRole($0, topSide: topSide) == "stop" }),
                  let trig = num(sl["trigger_price"]), trig > 0 else { return nil }
            if let legStatus = (sl["status"] as? String)?.lowercased(), !liveGTTLeg.contains(legStatus) { return nil }
            if let id = str(r, "gtt_order_id"), !seen.insert(id).inserted { return nil }
            let side = (sl["transaction_type"] as? String) ?? str(r, "transaction_type") ?? ""
            return BrokerStop(instrumentKey: key, isBuy: side.uppercased() == "BUY",
                              trigger: trig, quantity: num(r["quantity"]) ?? 0, kind: "GTT")
        }
    }

    /// What one GTT rule does: "stop", "target" or nil (an entry order, or unknown).
    /// A single-leg GTT has one rule with strategy ENTRY and a trigger side: selling BELOW is a stop, selling ABOVE a target.
    static func gttRole(_ rule: [String: Any], topSide: String) -> String? {
        let strategy = (rule["strategy"] as? String)?.uppercased() ?? ""
        if strategy == "STOPLOSS" { return "stop" }
        if strategy == "TARGET" { return "target" }
        guard strategy == "ENTRY" else { return nil }
        let side = ((rule["transaction_type"] as? String) ?? topSide).uppercased()
        switch ((rule["trigger_type"] as? String)?.uppercased() ?? "", side) {
        case ("BELOW", "SELL"), ("ABOVE", "BUY"): return "stop"
        case ("ABOVE", "SELL"), ("BELOW", "BUY"): return "target"
        default: return nil
        }
    }

    /// Every live GTT with its stop and target legs, for the "what should be at Upstox" card.
    static func parseGTTOrders(_ data: Any) -> [BrokerGTT] {
        var seen = Set<String>()
        return rows(data).compactMap { r in
            if let top = str(r, "status")?.lowercased(), !["active", "scheduled", "pending"].contains(top) { return nil }
            guard let key = str(r, "instrument_token", "instrument_key"), let rules = r["rules"] as? [[String: Any]] else { return nil }
            let topSide = (str(r, "transaction_type") ?? "").uppercased()
            var stop: Double?, target: Double?, side = topSide
            for rule in rules {
                if let st = (rule["status"] as? String)?.lowercased(), !liveGTTLeg.contains(st) { continue }
                guard let trig = num(rule["trigger_price"]), trig > 0, let role = gttRole(rule, topSide: topSide) else { continue }
                if role == "stop" { stop = trig } else { target = trig }
                if let s = rule["transaction_type"] as? String { side = s.uppercased() }
            }
            guard stop != nil || target != nil else { return nil }
            let id = str(r, "gtt_order_id") ?? UUID().uuidString
            guard seen.insert(id).inserted else { return nil }
            return BrokerGTT(id: id, instrumentKey: key, isBuy: side == "BUY", quantity: num(r["quantity"]) ?? 0, stop: stop, target: target)
        }
    }

    /// Cash in the equity segment (Upstox: /v2/user/get-funds-and-margin).
    static func parseFunds(_ data: Any) -> BrokerFunds? {
        guard let d = data as? [String: Any], let eq = d["equity"] as? [String: Any],
              let available = num(eq["available_margin"]) else { return nil }
        return BrokerFunds(available: available, used: num(eq["used_margin"]) ?? 0, at: Date())
    }
}

// MARK: - Matching Upstox to Third Eye

nonisolated enum UpstoxReconciler {
    nonisolated struct Match: Hashable, Sendable, Identifiable {
        var id: String { fill.id }
        var fill: BrokerFill
        var tradeID: UUID
        var isEntry: Bool
        var takeProfitStage: Int?
        /// A fill you typed in yourself that this Upstox fill is (same side and size): it gets Upstox's real
        /// price and time instead of a second fill being added.
        var replacesFill: UUID? = nil
    }

    nonisolated struct Mismatch: Hashable, Sendable, Identifiable {
        var id: UUID { tradeID }
        var tradeID: UUID
        var name: String
        var appQuantity: Double
        var brokerQuantity: Double
        var waitingQuantity: Double = 0    // signed, in orders still to fill
        var orderNote: String? = nil       // "Market buy 1 · scheduled for next session · BSE"
    }

    nonisolated struct StopCheck: Hashable, Sendable, Identifiable {
        var id: UUID { tradeID }
        var tradeID: UUID
        var name: String
        var appStop: Double
        var brokerStop: Double?     // nil = no stop order at Upstox
        var kind: String?
        var orderCount = 0          // stop orders at Upstox for this share
        var orderQuantity = 0.0     // shares those orders would sell (buy, for a short)
        var held = 0.0              // shares held at Upstox
        var firstTrigger: Double?   // the one price reaches first (highest for a long)
        var triggers: [Double] = []
        /// More shares in stop orders than you hold: when price falls, several fire.
        var overCovered: Bool { orderQuantity > held + 1e-9 }
    }

    nonisolated struct Plan: Sendable {
        var matches: [Match] = []
        var unmatchedFills: [BrokerFill] = []
        var untracked: [BrokerPosition] = []
        var mismatches: [Mismatch] = []
        var waiting: [Mismatch] = []       // the gap is an order at Upstox that hasn't filled yet
        var stops: [StopCheck] = []
        var oversized: [Oversize] = []
        /// Upstox fills that would make Third Eye hold more (or less) than Upstox: never added on their own.
        var toCheck: [Check] = []
        /// Fills Upstox reports again under new IDs (its trade history) that Third Eye already counts: skipped.
        var alreadyCounted: [BrokerFill] = []
        /// Trades whose quantity differs from Upstox and that can be set to Upstox's quantity and average in one step.
        var resets: [Reset] = []
    }

    /// Third Eye's entries for a share replaced by one entry with exactly what Upstox holds.
    nonisolated struct Reset: Hashable, Sendable, Identifiable {
        var id: UUID { tradeID }
        var tradeID: UUID
        var name: String
        var appQuantity: Double
        var brokerQuantity: Double
        var averagePrice: Double
        /// Every entry came from Upstox (or its position screen) and nothing was sold: done without asking.
        var automatic: Bool
    }

    /// An Upstox fill held back for you: adding it would not bring Third Eye's quantity to Upstox's.
    nonisolated struct Check: Hashable, Sendable, Identifiable {
        var id: String { fill.id }
        var fill: BrokerFill
        var tradeID: UUID
        var isEntry: Bool
        var reason: String
    }

    /// Holding clearly more than the plan's quantity (the risk to the stop grows with it).
    nonisolated struct Oversize: Hashable, Sendable, Identifiable {
        var id: UUID { tradeID }
        var tradeID: UUID
        var name: String
        var planned: Double
        var holding: Double
        var plannedRisk: Double     // planned quantity × (entry − stop)
        var risk: Double            // holding × (average entry − stop)
        var times: Double { planned > 0 ? holding / planned : 0 }
    }

    /// Same share on NSE and BSE: Upstox keys are "NSE_EQ|<ISIN>" / "BSE_EQ|<ISIN>", so cash-market products
    /// are compared by ISIN. Everything else (F&O, MCX) must match exactly.
    static func productKey(_ key: String) -> String {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].hasSuffix("_EQ"), parts[1].count == 12, parts[1].hasPrefix("IN") else { return key }
        return "ISIN:" + parts[1]
    }

    static func importedIDs(_ trades: [Trade]) -> Set<String> {
        Set(trades.flatMap { $0.fills.flatMap { [$0.brokerID].compactMap { $0 } + ($0.otherBrokerIDs ?? []) } })
    }

    /// One Upstox order is often filled in many pieces (IDEA 1,950 came as 3 + 57 + 31 + …). Pieces of one order —
    /// or, in the trade history (no order ID), of one share, side, day and price — become one fill: quantities added,
    /// price weighted, the earliest time, every piece's ID kept so none is ever imported again.
    static func group(_ fills: [BrokerFill]) -> [BrokerFill] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        var groups: [String: [BrokerFill]] = [:]
        var order: [String] = []
        for f in fills.sorted(by: { ($0.date, $0.id) < ($1.date, $1.id) }) {
            let day = cal.dateComponents([.year, .month, .day], from: f.date)
            let key = f.orderID.map { "o:\($0)|\(f.isBuy)" }
                ?? "h:\(productKey(f.instrumentKey))|\(f.isBuy)|\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)|\(Int((f.price * 100).rounded()))"
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(f)
        }
        return order.compactMap { key in
            guard let list = groups[key], var first = list.first else { return nil }
            let qty = list.reduce(0) { $0 + $1.quantity }
            first.price = qty > 0 ? list.reduce(0) { $0 + $1.price * $1.quantity } / qty : first.price
            first.quantity = qty
            first.date = list.map(\.date).min() ?? first.date
            first.pieceIDs = list.flatMap { $0.pieceIDs.isEmpty ? [$0.id] : $0.pieceIDs }
            return first
        }
    }

    /// Product key → net shares at Upstox (holdings, settled and T1, plus today's positions).
    /// `conservative`: when a holding's T1 shares equal a delivery buy in today's positions, they are probably the same
    /// shares reported twice, so they count once. Adding fills uses the conservative number (never add past what
    /// Upstox surely holds); removing duplicates uses the full one (never delete a fill that might be real).
    static func brokerQuantities(_ snap: BrokerSnapshot, conservative: Bool) -> [String: Double] {
        var out: [String: Double] = [:]
        for p in snap.positions { out[productKey(p.instrumentKey), default: 0] += p.quantity }
        guard conservative else { return out }
        for h in snap.positions where h.source == "holding" && h.t1Quantity > 1e-9 {
            let k = productKey(h.instrumentKey)
            let dayBuy = snap.positions.filter { $0.source == "position" && productKey($0.instrumentKey) == k && $0.quantity > 0
                && ($0.product ?? "D").uppercased().hasPrefix("D") }.reduce(0) { $0 + $1.quantity }
            if dayBuy > 1e-9, abs(dayBuy - h.t1Quantity) < 1e-9 { out[k, default: 0] -= h.t1Quantity }
        }
        return out
    }

    /// Positions and holdings both arrived: only then can a fill be checked against what Upstox holds.
    static func quantitiesComplete(_ snap: BrokerSnapshot) -> Bool {
        !snap.warnings.contains { $0.hasPrefix("Positions:") || $0.hasPrefix("Holdings:") }
    }

    static func plan(trades: [Trade], snapshot: BrokerSnapshot, ignored: Set<String> = []) -> Plan {
        var plan = Plan()
        let done = importedIDs(trades).union(ignored)
        // Working copies so several fills on one trade are matched in order (entries before exits).
        var working = Dictionary(uniqueKeysWithValues: trades.map { ($0.id, $0) })
        let indian = trades.filter { $0.instrument.provider == .upstox }
        // What Upstox holds, and what Third Eye's real open trades hold, per product: a new fill is added only when
        // it moves Third Eye towards Upstox without passing it. Anything else waits for you under "To check".
        let complete = quantitiesComplete(snapshot)
        let held = brokerQuantities(snapshot, conservative: true)
        func appQuantity(_ key: String) -> Double {
            working.values.filter { $0.instrument.provider == .upstox && $0.mode == .real && $0.status == .open && productKey($0.instrument.id) == key }
                .reduce(0) { $0 + ($1.isLong ? 1 : -1) * TradeMath.summary($1, lastPrice: nil).openQuantity }
        }
        func check(_ f: BrokerFill, delta: Double, key: String) -> String? {
            guard complete else { return "Upstox's positions or holdings didn't load, so the quantity can't be checked." }
            let gap = (held[key] ?? 0) - appQuantity(key)
            if abs(gap) < 1e-9 {
                return "Third Eye already holds the \(fmtQty(abs(held[key] ?? 0))) shares Upstox shows. Adding this would count them twice."
            }
            if delta * gap < 0 || abs(delta) > abs(gap) + 1e-9 {
                return "Adding \(fmtQty(abs(delta))) would make Third Eye hold \(fmtQty(abs(appQuantity(key) + delta))); Upstox holds \(fmtQty(abs(held[key] ?? 0)))."
            }
            return nil
        }

        let fresh = snapshot.fills.filter { f in !done.contains(f.id) && !f.pieceIDs.contains(where: done.contains) }
        // Upstox lists yesterday's fills in its trade history under different IDs than the day's own list, so a fill
        // imported yesterday comes back as "new" today. Per share, side and day: what Third Eye already holds from
        // Upstox on that day is used up first; only the rest is new. A quantity matched to Upstox ("reset:") counts
        // every fill up to that moment.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        func dayKey(_ product: String, _ buy: Bool, _ d: Date) -> String {
            let c = cal.dateComponents([.year, .month, .day], from: d)
            return "\(product)|\(buy)|\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
        }
        var counted: [String: Double] = [:]
        var resetAt: [String: Date] = [:]
        // Only imported fills Upstox no longer reports under their own ID can come back under a new one.
        let reported = Set(snapshot.fills.flatMap { [$0.id] + $0.pieceIDs })
        for t in indian where t.status != .cancelled {
            let key = productKey(t.instrument.id)
            for x in t.fills {
                let ids = [x.brokerID].compactMap { $0 } + (x.otherBrokerIDs ?? [])
                if let r = x.brokerID, r.hasPrefix("reset:"), let s = Double(r.dropFirst(6)) {
                    resetAt[key] = max(resetAt[key] ?? .distantPast, Date(timeIntervalSince1970: s))
                } else if x.brokerID?.hasPrefix("upstox:") == true, !ids.contains(where: reported.contains) {
                    counted[dayKey(key, (x.kind == .entry) == t.isLong, x.date), default: 0] += x.quantity
                }
            }
        }
        var alreadyCounted: [BrokerFill] = []
        var newFills: [BrokerFill] = []
        for f in group(fresh) {
            let key = productKey(f.instrumentKey)
            if let r = resetAt[key], f.date <= r { alreadyCounted.append(f); continue }
            let k = dayKey(key, f.isBuy, f.date)
            if let left = counted[k], left >= f.quantity - 1e-9 {
                counted[k] = left - f.quantity
                alreadyCounted.append(f)
            } else {
                newFills.append(f)
            }
        }
        plan.alreadyCounted = alreadyCounted
        for f in newFills {
            let product = productKey(f.instrumentKey)
            // First: a fill already recorded — typed in, or the entry added from the position screen ("pos:", which
            // has only Upstox's average) — on the same side and of the same size: it takes the real price and time.
            let linkable = indian.compactMap { working[$0.id] }.filter { productKey($0.instrument.id) == product }
                .sorted { $0.createdAt > $1.createdAt }
            var linked = false
            for t in linkable {
                let kind: Fill.Kind = t.isLong == f.isBuy ? .entry : .exit
                if let i = t.fills.firstIndex(where: { $0.kind == kind && abs($0.quantity - f.quantity) < 1e-9
                    && (($0.brokerID == nil && abs($0.date.timeIntervalSince(f.date)) < 10 * 86_400)
                        || ($0.brokerID?.hasPrefix("pos:") == true && abs($0.date.timeIntervalSince(f.date)) < 31 * 86_400)) }) {
                    plan.matches.append(Match(fill: f, tradeID: t.id, isEntry: kind == .entry, takeProfitStage: t.fills[i].takeProfitStage,
                                              replacesFill: t.fills[i].id))
                    var u = t
                    u.fills[i].brokerID = f.id
                    working[t.id] = u
                    linked = true
                    break
                }
            }
            if linked { continue }
            let candidates = indian.compactMap { working[$0.id] }
                .filter { productKey($0.instrument.id) == product && ($0.status == .open || $0.status == .upcoming) }
                .sorted { $0.createdAt > $1.createdAt }
            // An entry adds to a trade on the fill's side; an exit reduces an open one on the other side.
            let entryTrade = candidates.first { ($0.isLong == f.isBuy) && ($0.status == .upcoming || $0.status == .open) }
            let exitTrade = candidates.first { $0.isLong != f.isBuy && $0.status == .open
                && TradeMath.summary($0, lastPrice: nil).openQuantity + 1e-9 >= f.quantity }
            // Prefer closing an open position over opening a new one in the other direction.
            let target = exitTrade ?? entryTrade
            if let t = target {
                let sign: Double = f.isBuy ? 1 : -1
                // Real money only: a paper trade that takes the fill becomes real, with what it already holds.
                let paperQty = t.mode == .paper ? (t.isLong ? 1 : -1) * TradeMath.summary(t, lastPrice: nil).openQuantity : 0
                if let reason = check(f, delta: sign * f.quantity + paperQty, key: product) {
                    plan.toCheck.append(Check(fill: f, tradeID: t.id, isEntry: exitTrade == nil, reason: reason))
                    continue
                }
            }
            if let t = exitTrade {
                let stage = guessStage(t, price: f.price)
                plan.matches.append(Match(fill: f, tradeID: t.id, isEntry: false, takeProfitStage: stage))
                var u = t
                u.fills.append(Fill(kind: .exit, date: f.date, price: f.price, quantity: f.quantity, takeProfitStage: stage, brokerID: f.id))
                TradeStore.settleStatus(&u)
                working[t.id] = u
            } else if let t = entryTrade {
                plan.matches.append(Match(fill: f, tradeID: t.id, isEntry: true, takeProfitStage: nil))
                var u = t
                u.fills.append(Fill(kind: .entry, date: f.date, price: f.price, quantity: f.quantity, brokerID: f.id))
                TradeStore.settleStatus(&u)
                working[t.id] = u
            } else {
                plan.unmatchedFills.append(f)
            }
        }

        // Positions after the matches: compare quantities, find positions Third Eye doesn't track.
        let brokerQty = brokerQuantities(snapshot, conservative: true)
        var pending: [String: Double] = [:]
        var orderNotes: [String: [String]] = [:]
        for o in snapshot.orders {
            let k = productKey(o.instrumentKey)
            pending[k, default: 0] += o.isBuy ? o.quantity : -o.quantity
            let how = o.price.map { "Limit \(o.isBuy ? "buy" : "sell") \(fmtQty(o.quantity)) @ \($0.formatted(.number.precision(.fractionLength(0...2))))" }
                ?? "Market \(o.isBuy ? "buy" : "sell") \(fmtQty(o.quantity))"
            orderNotes[k, default: []].append("\(how) · \(o.status == "scheduled" ? "scheduled for the next session" : "open") · \(o.exchange)")
        }
        let openAfter = working.values.filter { $0.instrument.provider == .upstox && $0.status == .open }
        var appQty: [String: Double] = [:]
        for t in openAfter {
            let q = TradeMath.summary(t, lastPrice: nil).openQuantity
            appQty[productKey(t.instrument.id), default: 0] += t.isLong ? q : -q
        }
        for t in openAfter.sorted(by: { $0.createdAt < $1.createdAt }) {
            let key = productKey(t.instrument.id)
            let b = brokerQty[key] ?? 0, a = appQty[key] ?? 0, w = pending[key] ?? 0
            let listed = plan.mismatches.contains { $0.name == t.instrument.alertName } || plan.waiting.contains { $0.name == t.instrument.alertName }
            if abs(b - a) > 1e-6, !listed {
                var m = Mismatch(tradeID: t.id, name: t.instrument.alertName, appQuantity: a, brokerQuantity: b, waitingQuantity: w,
                                 orderNote: orderNotes[key]?.joined(separator: "\n"))
                if w != 0, abs(b + w - a) < 1e-6 { plan.waiting.append(m) } else { m.waitingQuantity = w; plan.mismatches.append(m) }
            }
            let sum = TradeMath.summary(t, lastPrice: nil)
            if !t.isInvestment, t.plannedQuantity > 0, sum.openQuantity > t.plannedQuantity * 1.25 + 1e-9,
               !plan.oversized.contains(where: { $0.tradeID == t.id }) {
                let entry = sum.averageEntry ?? t.plannedEntryMid
                let size = t.instrument.contractSize
                plan.oversized.append(Oversize(tradeID: t.id, name: t.instrument.alertName, planned: t.plannedQuantity,
                                               holding: sum.openQuantity,
                                               plannedRisk: abs(t.plannedEntryMid - t.stopLoss) * t.plannedQuantity * size,
                                               risk: abs(entry - t.stopLoss) * sum.openQuantity * size))
            }
            // Nothing held at Upstox yet (order not filled): a stop-loss order can't be placed, so don't nag.
            // An investment has no stop by design.
            if abs(b) < 1e-9 || t.isInvestment { continue }
            let protective = snapshot.stops.filter { productKey($0.instrumentKey) == key && $0.isBuy != t.isLong }
            let nearest = protective.min { abs($0.trigger - t.stopLoss) < abs($1.trigger - t.stopLoss) }
            let first = t.isLong ? protective.map(\.trigger).max() : protective.map(\.trigger).min()
            plan.stops.append(StopCheck(tradeID: t.id, name: t.instrument.alertName, appStop: t.stopLoss,
                                        brokerStop: protective.count > 1 ? first : nearest?.trigger, kind: nearest?.kind,
                                        orderCount: protective.count, orderQuantity: protective.reduce(0) { $0 + $1.quantity },
                                        held: abs(b), firstTrigger: first, triggers: protective.map(\.trigger).sorted(by: >)))
        }
        // Resets: one open real trade for the share, a long position at Upstox, quantities differ, nothing waiting.
        for m in plan.mismatches {
            guard complete, let t = working[m.tradeID], t.mode == .real, t.isLong, m.brokerQuantity > 1e-9,
                  abs(m.waitingQuantity) < 1e-9, !t.fills.contains(where: { $0.kind == .exit }) else { continue }
            let key = productKey(t.instrument.id)
            guard openAfter.filter({ productKey($0.instrument.id) == key && $0.mode == .real }).count == 1,
                  let avg = brokerAverage(snapshot, key: key) else { continue }
            let fromUpstox = t.fills.allSatisfy { $0.brokerID.map { $0.hasPrefix("upstox:") || $0.hasPrefix("pos:") || $0.hasPrefix("reset:") } ?? false }
            plan.resets.append(Reset(tradeID: t.id, name: m.name, appQuantity: m.appQuantity, brokerQuantity: m.brokerQuantity,
                                     averagePrice: avg, automatic: fromUpstox))
        }
        let tracked = Set(working.values.filter { $0.status == .open || $0.status == .upcoming }.map { productKey($0.instrument.id) })
        var seen = Set<String>()
        for p in snapshot.positions where !tracked.contains(productKey(p.instrumentKey)) && !ignored.contains("pos:\(p.instrumentKey)") {
            if seen.insert(productKey(p.instrumentKey)).inserted { plan.untracked.append(p) }
        }
        return plan
    }

    /// Fills counted twice (a duplicate Upstox report, or an Upstox fill added next to the one you typed in), found
    /// only where Third Eye holds more than Upstox. Returns (trade, fill) pairs to remove, never more than the excess.
    /// Fills of positions you tracked from Upstox ("pos:…") are never touched.
    static func duplicateFills(trades: [Trade], snapshot: BrokerSnapshot) -> [(trade: UUID, fill: UUID, brokerID: String?)] {
        // Never on a partial read: without positions and holdings every fill would look like an excess.
        guard quantitiesComplete(snapshot) else { return [] }
        let brokerQty = brokerQuantities(snapshot, conservative: false)
        let todayIDs = Set(snapshot.fills.map(\.id))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        let open = trades.filter { $0.instrument.provider == .upstox && $0.status == .open && $0.mode == .real }
        var out: [(UUID, UUID, String?)] = []
        for key in Set(open.map { productKey($0.instrument.id) }) {
            let group = open.filter { productKey($0.instrument.id) == key }
            let app = group.reduce(0.0) { $0 + ($1.isLong ? 1 : -1) * TradeMath.summary($1, lastPrice: nil).openQuantity }
            let b = brokerQty[key] ?? 0
            guard app * b >= 0 || b == 0 else { continue }   // opposite directions: leave it to you
            var excess = abs(app) - abs(b)
            guard excess > 1e-9 else { continue }
            for t in group.sorted(by: { $0.createdAt < $1.createdAt }) {
                let isUpstox: (Fill) -> Bool = { $0.brokerID?.hasPrefix("upstox:") == true }
                var removed = Set<UUID>()
                // 1) Two fills of the same kind, size, price and day where at least one came from Upstox.
                for f in t.fills where excess > 1e-9 && !removed.contains(f.id) {
                    let twins = t.fills.filter { $0.id != f.id && !removed.contains($0.id) && $0.kind == f.kind
                        && abs($0.quantity - f.quantity) < 1e-9 && abs($0.price - f.price) < 0.01 && cal.isDate($0.date, inSameDayAs: f.date) }
                    guard !twins.isEmpty, isUpstox(f) || twins.contains(where: isUpstox) else { continue }
                    // Only the same execution reported twice: Upstox reports one copy now and not the other. Equal
                    // pieces of one order (8 and 8) are different shares, and on a later day no copy is reported at all.
                    let all = [f] + twins
                    guard all.contains(where: { isUpstox($0) && todayIDs.contains($0.brokerID!) }),
                          let drop = all.first(where: { isUpstox($0) && !todayIDs.contains($0.brokerID!) }),
                          drop.kind == .entry else { continue }
                    removed.insert(drop.id); excess -= drop.quantity
                    out.append((t.id, drop.id, drop.brokerID))
                }
                // 2) A typed-in entry next to an Upstox entry of the same size (added before fills were linked):
                //    the Upstox one has the real price, so the typed one goes.
                //    Also when Upstox filled the order in pieces: the typed entry equals the day's Upstox entries added up.
                //    The same goes for an entry added from the position screen ("pos:"), which carries no exact fill.
                //    A "pos:" entry is dated when it was added, not when the shares were bought, so for it the Upstox
                //    entries count whatever their day.
                for f in t.fills where excess > 1e-9 && f.quantity <= excess + 1e-9 && f.kind == .entry
                    && (f.brokerID == nil || f.brokerID?.hasPrefix("pos:") == true) && !removed.contains(f.id) {
                    let upstoxEntries = t.fills.filter { isUpstox($0) && $0.kind == .entry && !removed.contains($0.id) }
                    let fromPosition = f.brokerID?.hasPrefix("pos:") == true
                    let sameDay = upstoxEntries.filter { fromPosition || cal.isDate($0.date, inSameDayAs: f.date) }.reduce(0.0) { $0 + $1.quantity }
                    if upstoxEntries.contains(where: { abs($0.quantity - f.quantity) < 1e-9 }) || abs(sameDay - f.quantity) < 1e-9 {
                        removed.insert(f.id); excess -= f.quantity
                        out.append((t.id, f.id, nil))
                    }
                }
            }
        }
        return out
    }

    static func fmtQty(_ q: Double) -> String { q.formatted(.number.precision(.fractionLength(0...4))) }

    /// Upstox's average buy price for a share (holdings and today's positions, weighted by quantity).
    static func brokerAverage(_ snap: BrokerSnapshot, key: String) -> Double? {
        let rows = snap.positions.filter { productKey($0.instrumentKey) == key && $0.quantity > 0 && $0.averagePrice > 0 }
        let q = rows.reduce(0) { $0 + $1.quantity }
        guard q > 0 else { return nil }
        return rows.reduce(0) { $0 + $1.quantity * $1.averagePrice } / q
    }

    /// The trade with its entries replaced by one: Upstox's quantity at Upstox's average, dated at the first entry.
    /// Every Upstox ID it had is kept, and "reset:<time>" marks every Upstox fill up to now as counted.
    static func applyReset(_ r: Reset, to t: Trade, now: Date = Date()) -> Trade {
        var u = t
        let entries = t.fills.filter { $0.kind == .entry }
        let ids = entries.flatMap { [$0.brokerID].compactMap { $0 } + ($0.otherBrokerIDs ?? []) }.filter { !$0.hasPrefix("reset:") }
        var f = Fill(kind: .entry, date: entries.map(\.date).min() ?? now, price: r.averagePrice, quantity: r.brokerQuantity,
                     note: "Matched to Upstox on \(now.formatted(date: .abbreviated, time: .shortened)): \(fmtQty(r.brokerQuantity)) at Upstox's average",
                     brokerID: "reset:\(Int(now.timeIntervalSince1970))")
        f.otherBrokerIDs = ids.isEmpty ? nil : ids
        u.fills = [f] + t.fills.filter { $0.kind != .entry }
        TradeStore.settleStatus(&u)
        return u
    }

    /// The pieces of one Upstox order already imported one by one (before 0.24) become one fill: same trade, kind,
    /// day, price and target, all from Upstox. Quantity and fees add up; every Upstox ID is kept. Nil when nothing merges.
    static func mergePieces(_ t: Trade) -> Trade? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        var out: [Fill] = []
        var merged = false
        for f in t.fills.sorted(by: { $0.date < $1.date }) {
            guard f.brokerID?.hasPrefix("upstox:") == true,
                  let i = out.firstIndex(where: { $0.brokerID?.hasPrefix("upstox:") == true && $0.kind == f.kind
                      && $0.takeProfitStage == f.takeProfitStage && abs($0.price - f.price) < 0.005 && cal.isDate($0.date, inSameDayAs: f.date) })
            else { out.append(f); continue }
            var g = out[i]
            g.quantity += f.quantity
            g.fees += f.fees
            g.feesAuto = (g.feesAuto == true && f.feesAuto == true) ? true : (g.fees == 0 ? g.feesAuto : nil)
            g.otherBrokerIDs = (g.otherBrokerIDs ?? []) + [f.brokerID].compactMap { $0 } + (f.otherBrokerIDs ?? [])
            out[i] = g
            merged = true
        }
        guard merged else { return nil }
        var u = t
        u.fills = out
        return u
    }

    /// An exit within 0.3 % of a not-yet-booked target counts as that target.
    static func guessStage(_ t: Trade, price: Double) -> Int? {
        let booked = Set(t.fills.compactMap(\.takeProfitStage))
        return t.takeProfits.first { tp in
            guard let p = tp.price, !booked.contains(tp.stage) else { return false }
            return abs(price / p - 1) <= 0.003
        }?.stage
    }

    /// A trade for a position Third Eye doesn't track yet: entry = Upstox average, stop 5 % away as a
    /// placeholder (the note asks you to set the real one), standard target ladder.
    static func trade(for p: BrokerPosition, instrument: Instrument, now: Date = Date()) -> Trade {
        let long = p.quantity > 0
        let avg = p.averagePrice
        let stop = long ? avg * 0.95 : avg * 1.05
        let risk = abs(avg - stop)
        let tps = TradePlanner.ladder5.enumerated().map { i, step in
            TakeProfit(stage: i + 1, price: step.r.map { long ? avg + $0 * risk : avg - $0 * risk }, rMultiple: step.r,
                       bookPercent: step.pct, then: step.then)
        }
        var t = Trade(instrument: instrument, mode: .real, side: long ? "long" : "short", status: .open,
                      plannedEntryLow: avg, plannedEntryHigh: avg, stopLoss: stop, initialStop: stop, takeProfits: tps,
                      plannedQuantity: abs(p.quantity), badge: p.source == "holding" ? .positional : .swing,
                      completeBy: now.addingTimeInterval(30 * 86_400),
                      notes: "Imported from Upstox (\(p.source)). The stop-loss and targets are placeholders 5% away — tap Edit plan and set your real ones.")
        t.fills = [Fill(kind: .entry, date: now, price: avg, quantity: abs(p.quantity), brokerID: "pos:\(p.instrumentKey)")]
        return t
    }

    /// A holding tracked as an investment from the monthly list: no stop, no targets, a year on the clock.
    static func investment(for p: BrokerPosition, instrument: Instrument, now: Date = Date()) -> Trade {
        let avg = p.averagePrice
        var t = Trade(instrument: instrument, mode: .real, side: "long", status: .open,
                      plannedEntryLow: avg, plannedEntryHigh: avg, stopLoss: 0, initialStop: 0, takeProfits: [],
                      plannedQuantity: abs(p.quantity), badge: .longTerm,
                      completeBy: now.addingTimeInterval(365 * 86_400),
                      notes: "Investment from the monthly list (imported from Upstox). No stop-loss or targets: once a month, rebuild the list — keep it while it says HOLD, sell when it says SELL.")
        t.investment = true
        t.fills = [Fill(kind: .entry, date: now, price: avg, quantity: abs(p.quantity), brokerID: "pos:\(p.instrumentKey)")]
        return t
    }

    /// Minimal product when the instrument list isn't loaded yet.
    static func fallbackInstrument(_ p: BrokerPosition) -> Instrument {
        let segment = String(p.instrumentKey.split(separator: "|").first ?? "NSE_EQ")
        let kind: AssetKind = segment.hasSuffix("_EQ") ? .equity : segment.hasSuffix("_FO") ? .future : .equity
        return Instrument(id: p.instrumentKey, provider: .upstox, symbol: p.symbol, name: p.symbol,
                          exchange: p.exchange.isEmpty ? String(segment.prefix(3)) : p.exchange, segment: segment, kind: kind, currency: "INR")
    }
}
