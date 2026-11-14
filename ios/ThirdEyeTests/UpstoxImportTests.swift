import Foundation
import Testing
@testable import ThirdEye

private let trentKey = "NSE_EQ|INE849A01020"
private let trent = Instrument(id: trentKey, provider: .upstox, symbol: "TRENT", name: "Trent", exchange: "NSE",
                               segment: "NSE_EQ", kind: .equity, currency: "INR")
private let t0 = Date(timeIntervalSince1970: 1_793_900_000)

private func trade(long: Bool = true, open: Bool = true, qty: Double = 10) -> Trade {
    let dir = long ? 1.0 : -1.0
    var t = Trade(instrument: trent, mode: .real, side: long ? "long" : "short", status: open ? .open : .upcoming,
                  plannedEntryLow: 3040, plannedEntryHigh: 3070, stopLoss: long ? 2940 : 3170, initialStop: long ? 2940 : 3170,
                  takeProfits: (1...3).map { TakeProfit(stage: $0, price: 3055 + dir * Double($0) * 115, rMultiple: Double($0), bookPercent: 30, then: "") },
                  plannedQuantity: qty, badge: .swing, completeBy: t0.addingTimeInterval(30 * 86_400))
    if open { t.fills.append(Fill(kind: .entry, date: t0.addingTimeInterval(-86_400), price: 3055, quantity: qty)) }
    return t
}

private func fill(_ id: String, buy: Bool, qty: Double, price: Double) -> BrokerFill {
    BrokerFill(id: "upstox:\(id)", instrumentKey: trentKey, symbol: "TRENT", exchange: "NSE", isBuy: buy, quantity: qty,
               price: price, date: t0, product: "D")
}

private func position(_ qty: Double, key: String = trentKey) -> BrokerPosition {
    BrokerPosition(instrumentKey: key, symbol: "TRENT", exchange: "NSE", quantity: qty, averagePrice: 3055, lastPrice: 3100,
                   pnl: 450, product: "D", source: "position")
}

@Suite("Upstox parsers")
struct UpstoxParserTests {
    @Test func tradesForDay() {
        let json: [String: Any] = ["status": "success", "data": [[
            "trade_id": "50000123", "instrument_token": trentKey, "trading_symbol": "TRENT", "exchange": "NSE",
            "transaction_type": "BUY", "quantity": 5, "average_price": 3052.5, "exchange_timestamp": "2026-11-05 10:12:30", "product": "D",
        ]]]
        let f = UpstoxPortfolioClient.parseTradesToday(json)
        #expect(f.count == 1)
        #expect(f[0].id == "upstox:50000123" && f[0].isBuy && f[0].quantity == 5 && f[0].price == 3052.5)
        #expect(f[0].instrumentKey == trentKey)
    }

    @Test func historyAndPositions() {
        let hist: [String: Any] = ["data": [["trade_id": "9", "instrument_token": trentKey, "symbol": "TRENT", "exchange": "NSE",
                                            "transaction_type": "SELL", "quantity": "3", "price": "3170", "trade_date": "2026-11-03"]]]
        let h = UpstoxPortfolioClient.parseHistory(hist)
        #expect(h.count == 1 && !h[0].isBuy && h[0].quantity == 3 && h[0].price == 3170)
        let pos: [String: Any] = ["data": [["instrument_token": trentKey, "trading_symbol": "TRENT", "exchange": "NSE",
                                           "quantity": -4, "average_price": 3100, "product": "I"],
                                          ["instrument_token": "NSE_EQ|X", "quantity": 0]]]
        let p = UpstoxPortfolioClient.parsePositions(pos)
        #expect(p.count == 1 && p[0].quantity == -4)
        // Delivery bought today: Upstox may send average_price 0 — use the buy price, never 0.
        let today: [String: Any] = ["data": [["instrument_token": "BSE_EQ|INE019A01038", "trading_symbol": "JSWSTEEL", "exchange": "BSE",
                                             "quantity": 2, "average_price": 0, "buy_price": 1336.6, "last_price": 1346.8]]]
        #expect(UpstoxPortfolioClient.parsePositions(today).first?.averagePrice == 1336.6)
    }

    @Test func stopsFromOrdersAndGTT() {
        let orders: [String: Any] = ["data": [
            ["order_type": "SL-M", "status": "trigger pending", "instrument_token": trentKey, "transaction_type": "SELL",
             "trigger_price": 2945, "pending_quantity": 10],
            ["order_type": "LIMIT", "status": "open", "instrument_token": trentKey, "trigger_price": 0],
            ["order_type": "SL", "status": "complete", "instrument_token": trentKey, "trigger_price": 2900],
        ]]
        let s = UpstoxPortfolioClient.parseStopOrders(orders)
        #expect(s.count == 1 && s[0].trigger == 2945 && !s[0].isBuy)
        let gtt: [String: Any] = ["data": [["status": "active", "instrument_token": trentKey, "transaction_type": "SELL", "quantity": 10,
                                           "rules": [["strategy": "ENTRY", "trigger_price": 3000], ["strategy": "STOPLOSS", "trigger_price": 2940]]]]]
        let amo: [String: Any] = ["data": [["order_id": "1", "order_type": "MARKET", "status": "after market order req received",
                                           "instrument_token": "BSE_EQ|INE019A01038", "trading_symbol": "JSWSTEEL", "exchange": "BSE",
                                           "transaction_type": "BUY", "quantity": 2, "pending_quantity": 2, "price": 0]]]
        let o = UpstoxPortfolioClient.parsePendingOrders(amo)
        #expect(o.count == 1 && o[0].status == "scheduled" && o[0].price == nil && o[0].quantity == 2)
        let g = UpstoxPortfolioClient.parseGTT(gtt)
        #expect(g.count == 1 && g[0].trigger == 2940 && g[0].kind == "GTT")
    }

    /// Upstox v3: status and side live on each rule. Cancelled/triggered stop legs are not live stops.
    @Test func gttV3CancelledLegsAreIgnored() {
        func row(_ id: String, _ status: String) -> [String: Any] {
            ["gtt_order_id": id, "instrument_token": trentKey, "quantity": 17, "type": "SINGLE",
             "rules": [["strategy": "STOPLOSS", "status": status, "trigger_price": 1970, "transaction_type": "SELL"]]]
        }
        let data: [String: Any] = ["data": [row("A", "CANCELLED"), row("B", "CANCELLED"), row("C", "TRIGGERED"),
                                            row("D", "SCHEDULED"), row("D", "SCHEDULED")]]
        let g = UpstoxPortfolioClient.parseGTT(data)
        #expect(g.count == 1 && g[0].quantity == 17 && !g[0].isBuy)
        let buy: [String: Any] = ["data": [["gtt_order_id": "E", "instrument_token": trentKey, "quantity": 2,
                                            "rules": [["strategy": "STOPLOSS", "status": "PENDING", "trigger_price": 3200, "transaction_type": "BUY"]]]]]
        #expect(UpstoxPortfolioClient.parseGTT(buy).first?.isBuy == true)
    }

    @Test func fundsParse() {
        let f = UpstoxPortfolioClient.parseFunds(["equity": ["available_margin": 15234.5, "used_margin": 34813.8]])
        #expect(f?.available == 15234.5 && f?.used == 34813.8)
        #expect(UpstoxPortfolioClient.parseFunds([String: Any]()) == nil)
    }
}

@Suite("Upstox reconciler")
struct UpstoxReconcilerTests {
    @Test func sellNearTP1IsAnExitAtThatStage() {
        let t = trade()
        let snap = BrokerSnapshot(fills: [fill("1", buy: false, qty: 3, price: 3168)], positions: [position(7)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.count == 1)
        #expect(plan.matches[0].isEntry == false && plan.matches[0].takeProfitStage == 1)
        #expect(plan.mismatches.isEmpty)
    }

    @Test func buyFillsAnUpcomingTrade() {
        let t = trade(open: false)
        let snap = BrokerSnapshot(fills: [fill("2", buy: true, qty: 10, price: 3050)], positions: [position(10)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.first?.isEntry == true)
        #expect(plan.untracked.isEmpty && plan.mismatches.isEmpty)
    }

    @Test func alreadyImportedAndIgnoredAreSkipped() {
        var t = trade()
        t.fills.append(Fill(kind: .exit, date: t0, price: 3170, quantity: 3, takeProfitStage: 1, brokerID: "upstox:1"))
        let snap = BrokerSnapshot(fills: [fill("1", buy: false, qty: 3, price: 3170), fill("3", buy: true, qty: 1, price: 1)],
                                  positions: [position(7), position(5, key: "NSE_EQ|OTHER")], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap, ignored: ["upstox:3", "pos:NSE_EQ|OTHER"])
        #expect(plan.matches.isEmpty && plan.unmatchedFills.isEmpty && plan.untracked.isEmpty)
    }

    @Test func untrackedMismatchAndStops() {
        let t = trade()
        let stop = BrokerStop(instrumentKey: trentKey, isBuy: false, trigger: 2950, quantity: 10, kind: "SL order")
        let snap = BrokerSnapshot(fills: [], positions: [position(12), position(5, key: "NSE_EQ|INFY")], stops: [stop], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.mismatches.first?.appQuantity == 10 && plan.mismatches.first?.brokerQuantity == 12)
        #expect(plan.untracked.map(\.instrumentKey) == ["NSE_EQ|INFY"])
        #expect(plan.stops.first?.brokerStop == 2950)
    }

    @Test func applyingMatchesIsIdempotent() {
        let t = trade(open: false)
        let snap = BrokerSnapshot(fills: [fill("2", buy: true, qty: 10, price: 3050)], positions: [position(10)], stops: [], warnings: [])
        var trades = [t]
        let plan = UpstoxReconciler.plan(trades: trades, snapshot: snap)
        trades[0].fills.append(Fill(kind: .entry, date: t0, price: 3050, quantity: 10, brokerID: plan.matches[0].fill.id))
        #expect(UpstoxReconciler.plan(trades: trades, snapshot: snap).matches.isEmpty)
    }

    @Test func fillYouAlreadyRecordedIsLinkedNotAdded() {
        let t = trade(qty: 1)   // you typed the entry before the order filled
        let snap = BrokerSnapshot(fills: [fill("7", buy: true, qty: 1, price: 3071.5)], positions: [position(1)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.count == 1)
        #expect(plan.matches[0].replacesFill == t.fills[0].id)
        #expect(plan.mismatches.isEmpty)
    }

    @Test func scheduledOrderExplainsTheGapAndNoStopNag() {
        let t = trade(qty: 1)
        let order = BrokerOrder(id: "o1", instrumentKey: trentKey, symbol: "TRENT", exchange: "NSE", isBuy: true, quantity: 1,
                                price: nil, status: "scheduled")
        let snap = BrokerSnapshot(fills: [], positions: [], stops: [], warnings: [], orders: [order])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.mismatches.isEmpty)
        #expect(plan.waiting.count == 1 && plan.waiting[0].waitingQuantity == 1)
        #expect(plan.stops.isEmpty)
    }

    @Test func bseFillMatchesAnNSETradeBySameISIN() {
        let t = trade(open: false)
        var f = fill("8", buy: true, qty: 10, price: 3050)
        f.instrumentKey = "BSE_EQ|INE849A01020"
        var p = position(10)
        p.instrumentKey = "BSE_EQ|INE849A01020"
        let snap = BrokerSnapshot(fills: [f], positions: [p], stops: [], warnings: [])
        #expect(UpstoxReconciler.plan(trades: [t], snapshot: snap).matches.first?.isEntry == true)
        #expect(UpstoxReconciler.productKey("NSE_FO|12345") == "NSE_FO|12345")
    }

    @Test func fillCountedTwiceIsFoundOnlyUpToTheExcess() {
        var t = trade(qty: 1)
        t.fills[0].price = 3029.3; t.fills[0].date = t0; t.fills[0].brokerID = "upstox:A"
        t.fills.append(Fill(kind: .entry, date: t0.addingTimeInterval(60), price: 3029.3, quantity: 1, brokerID: "upstox:B"))
        let snap = BrokerSnapshot(fills: [fill("A", buy: true, qty: 1, price: 3029.3)], positions: [position(1)], stops: [], warnings: [])
        let d = UpstoxReconciler.duplicateFills(trades: [t], snapshot: snap)
        #expect(d.count == 1 && d[0].brokerID == "upstox:B")
        // Nothing to remove when Upstox holds the same amount.
        #expect(UpstoxReconciler.duplicateFills(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(2)], stops: [], warnings: [])).isEmpty)
    }

    @Test func typedEntryNextToUpstoxEntryIsRemoved() {
        var t = trade(qty: 2)   // typed at 3055
        t.fills.append(Fill(kind: .entry, date: t0, price: 3029.3, quantity: 2, brokerID: "upstox:C"))
        let d = UpstoxReconciler.duplicateFills(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(2)], stops: [], warnings: []))
        #expect(d.count == 1 && d[0].fill == t.fills[0].id)
    }

    @Test func historyCopyOfTodaysFillIsTheSameFill() {
        let a = fill("1", buy: true, qty: 2, price: 1336.6)
        var b = fill("X9", buy: true, qty: 2, price: 1336.6)
        b.instrumentKey = "BSE_EQ|INE849A01020"
        #expect(UpstoxPortfolioClient.sameFill(a, b))
    }

    @Test func moreStopOrdersThanSharesIsFlagged() throws {
        let t = trade(qty: 2)
        let stops = [1300.0, 1355.6, 1355.6].map { BrokerStop(instrumentKey: trentKey, isBuy: false, trigger: $0, quantity: 2, kind: "GTT") }
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(2)], stops: stops, warnings: []))
        let s = try #require(plan.stops.first)
        #expect(s.overCovered && s.orderCount == 3 && s.orderQuantity == 6 && s.firstTrigger == 1355.6)
    }

    @Test func holdingFarMoreThanPlannedIsFlagged() throws {
        var t = trade(qty: 2)
        t.fills[0].quantity = 17
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(17)], stops: [], warnings: []))
        let o = try #require(plan.oversized.first)
        #expect(o.planned == 2 && o.holding == 17 && abs(o.risk - 17 * 115) < 1e-6 && abs(o.plannedRisk - 2 * 115) < 1e-6)
        let ok = UpstoxReconciler.plan(trades: [trade(qty: 2)], snapshot: BrokerSnapshot(fills: [], positions: [position(2)], stops: [], warnings: []))
        #expect(ok.oversized.isEmpty)
    }

    @Test func placeholderTradeForUntrackedPosition() {
        let t = UpstoxReconciler.trade(for: position(-4), instrument: trent, now: t0)
        #expect(!t.isLong && t.stopLoss > 3055 && t.status == .open)
        #expect(TradeMath.summary(t, lastPrice: nil).openQuantity == 4)
    }

    // MARK: 0.24 — pieces of one order, verified before adding

    private func piece(_ id: String, _ qty: Double, order: String = "O1", price: Double = 3050, buy: Bool = true) -> BrokerFill {
        var f = fill(id, buy: buy, qty: qty, price: price)
        f.orderID = order
        return f
    }

    @Test func piecesOfOneOrderBecomeOneFill() throws {
        let g = UpstoxReconciler.group([piece("a", 3), piece("b", 57, price: 3051), piece("c", 31), piece("z", 5, order: "O2")])
        #expect(g.count == 2)
        let one = try #require(g.first { $0.orderID == "O1" })
        #expect(one.quantity == 91)
        #expect(one.pieces == 3)
        let ids: Set<String> = ["upstox:a", "upstox:b", "upstox:c"]
        #expect(Set(one.pieceIDs) == ids)
        let expected: Double = (3.0 * 3050 + 57.0 * 3051 + 31.0 * 3050) / 91.0
        #expect(abs(one.price - expected) < 1e-9)
    }

    @Test func theIDEACasePositionEntryTakesTheOrderInsteadOfAddingItTwice() throws {
        // The trade was added from the position screen with Upstox's 10 shares ("pos:"); then the order's pieces arrive.
        var t = trade(qty: 10)
        t.fills[0].brokerID = "pos:\(trentKey)"
        let snap = BrokerSnapshot(fills: [piece("a", 3), piece("b", 7)], positions: [position(10)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.count == 1 && plan.matches[0].replacesFill == t.fills[0].id && plan.matches[0].fill.quantity == 10)
        #expect(plan.toCheck.isEmpty && plan.mismatches.isEmpty)
        // Applied: still 10 shares, one fill, every piece remembered — nothing comes back on the next check.
        var applied = t
        applied.fills[0].brokerID = plan.matches[0].fill.id
        applied.fills[0].otherBrokerIDs = plan.matches[0].fill.pieceIDs.filter { $0 != plan.matches[0].fill.id }
        let again = UpstoxReconciler.plan(trades: [applied], snapshot: snap)
        #expect(again.matches.isEmpty && again.toCheck.isEmpty)
    }

    @Test func aFillThatWouldPassUpstoxIsHeldBackNotAdded() throws {
        // Third Eye holds the 10 Upstox holds; another buy of 10 (no matching recorded fill) would make 20.
        var t = trade(qty: 10)
        t.fills[0].date = t0.addingTimeInterval(-40 * 86_400)
        let snap = BrokerSnapshot(fills: [piece("x", 10, order: "O9", price: 3060)], positions: [position(10)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.isEmpty)
        let c = try #require(plan.toCheck.first)
        #expect(c.isEntry && c.reason.contains("already holds the 10"))
        // A buy that brings Third Eye up to Upstox is added: Upstox holds 15, Third Eye 10, the fill is 5.
        let ok = UpstoxReconciler.plan(trades: [t], snapshot: BrokerSnapshot(fills: [piece("y", 5, order: "O8", price: 3060)],
                                                                          positions: [position(15)], stops: [], warnings: []))
        #expect(ok.matches.count == 1 && ok.toCheck.isEmpty)
        // One that would pass it (Upstox 12, Third Eye 10, fill 5) waits.
        let over = UpstoxReconciler.plan(trades: [t], snapshot: BrokerSnapshot(fills: [piece("w", 5, order: "O7", price: 3060)],
                                                                            positions: [position(12)], stops: [], warnings: []))
        #expect(over.matches.isEmpty && over.toCheck.first?.reason.contains("Upstox holds 12") == true)
        // Positions didn't load: nothing is added on its own.
        let partial = UpstoxReconciler.plan(trades: [t], snapshot: BrokerSnapshot(fills: [piece("y", 5, order: "O8", price: 3060)],
                                                                               positions: [position(15)], stops: [], warnings: ["Holdings: timeout"]))
        #expect(partial.matches.isEmpty && partial.toCheck.count == 1)
    }

    @Test func positionEntryNextToImportedPiecesIsRemovedAndPiecesJoin() throws {
        // What the user's IDEA trade looked like: a 10-share "pos:" entry plus the order's pieces (3 + 7) added again.
        var t = trade(qty: 10)
        t.fills[0].brokerID = "pos:\(trentKey)"
        t.fills[0].date = t0.addingTimeInterval(3 * 86_400)   // added later than the buy
        t.fills.append(Fill(kind: .entry, date: t0, price: 3050, quantity: 3, fees: 1, brokerID: "upstox:a", feesAuto: true))
        t.fills.append(Fill(kind: .entry, date: t0.addingTimeInterval(5), price: 3050, quantity: 7, fees: 2, brokerID: "upstox:b", feesAuto: true))
        let d = UpstoxReconciler.duplicateFills(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(10)], stops: [], warnings: []))
        #expect(d.count == 1 && d[0].fill == t.fills[0].id && d[0].brokerID == nil)
        // Not on a partial read.
        #expect(UpstoxReconciler.duplicateFills(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(10)], stops: [],
                                                                                       warnings: ["Positions: 500"])).isEmpty)
        var cleaned = t
        cleaned.fills.removeAll { $0.id == d[0].fill }
        let m = try #require(UpstoxReconciler.mergePieces(cleaned))
        #expect(m.fills.count == 1 && m.fills[0].quantity == 10 && m.fills[0].fees == 3 && m.fills[0].feesAuto == true)
        #expect(m.fills[0].brokerID == "upstox:a" && m.fills[0].otherBrokerIDs == ["upstox:b"])
        #expect(UpstoxReconciler.importedIDs([m]) == ["upstox:a", "upstox:b"])
        #expect(UpstoxReconciler.mergePieces(m) == nil)
    }

    @Test func todaysTimestampFormat() {
        let d = UpstoxPortfolioClient.parseTimestamp("13-Nov-2026 14:11:05")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = UpstoxPortfolioClient.ist
        let c = d.map { cal.dateComponents([.day, .hour, .minute], from: $0) }
        #expect(c?.day == 13 && c?.hour == 14 && c?.minute == 11)
    }

    @Test func t1SharesReportedTwiceCountOnceWhenAdding() {
        var h = position(17)
        h.source = "holding"
        h.t1Quantity = 17
        let snap = BrokerSnapshot(fills: [], positions: [h, position(17)], stops: [], warnings: [])
        let key = UpstoxReconciler.productKey(trentKey)
        #expect(UpstoxReconciler.brokerQuantities(snap, conservative: true)[key] == 17)
        #expect(UpstoxReconciler.brokerQuantities(snap, conservative: false)[key] == 34)
    }

    // MARK: 0.25 — fills re-listed under new IDs, equal pieces, matching to Upstox

    private func holding(_ qty: Double, t1: Double = 0, avg: Double = 3055) -> BrokerPosition {
        var h = position(qty, key: trentKey)
        h.source = "holding"
        h.t1Quantity = t1
        h.averagePrice = avg
        return h
    }

    @Test func yesterdaysFillsUnderNewIDsAreAlreadyCounted() {
        // Imported yesterday (today's list IDs a, b, joined); today Upstox's history lists the same shares as h1, h2.
        var t = trade(qty: 10)
        t.fills = [Fill(kind: .entry, date: t0, price: 3050, quantity: 10, brokerID: "upstox:a", otherBrokerIDs: ["upstox:b"])]
        var h1 = fill("h1", buy: true, qty: 4, price: 3050), h2 = fill("h2", buy: true, qty: 6, price: 3050)
        h1.date = t0; h2.date = t0.addingTimeInterval(1)
        let snap = BrokerSnapshot(fills: [h1, h2], positions: [holding(10, t1: 10)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        #expect(plan.matches.isEmpty && plan.toCheck.isEmpty && plan.mismatches.isEmpty)
        #expect(plan.alreadyCounted.reduce(0) { $0 + $1.quantity } == 10)
        // A second, real order the same day that Upstox still reports under its own ID is not swallowed.
        var t2 = t
        t2.fills[0].brokerID = "upstox:c"
        t2.fills[0].otherBrokerIDs = nil
        let today = BrokerSnapshot(fills: [fill("c", buy: true, qty: 10, price: 3050), fill("d", buy: true, qty: 5, price: 3060)],
                                   positions: [position(15)], stops: [], warnings: [])
        let p2 = UpstoxReconciler.plan(trades: [t2], snapshot: today)
        #expect(p2.matches.count == 1 && p2.matches[0].fill.quantity == 5 && p2.alreadyCounted.isEmpty)
    }

    @Test func equalPiecesOfOneOrderAreNotDuplicates() {
        // Two pieces of 8 on the same day and price, neither reported today: different shares, keep both.
        var t = trade(qty: 16)
        t.fills = [Fill(kind: .entry, date: t0, price: 3050, quantity: 8, brokerID: "upstox:p1"),
                   Fill(kind: .entry, date: t0, price: 3050, quantity: 8, brokerID: "upstox:p2")]
        #expect(UpstoxReconciler.duplicateFills(trades: [t], snapshot: BrokerSnapshot(fills: [], positions: [position(8)], stops: [], warnings: [])).isEmpty)
    }

    @Test func aTradeBuiltFromUpstoxFillsIsSetToUpstox() throws {
        // Third Eye 570 from Upstox fills; Upstox holds 1,950 at 3,052.
        var t = trade(qty: 570).asInvestment()
        t.fills = [Fill(kind: .entry, date: t0, price: 3050, quantity: 570, brokerID: "upstox:x", otherBrokerIDs: ["upstox:y"])]
        let snap = BrokerSnapshot(fills: [], positions: [holding(1950, t1: 1950, avg: 3052)], stops: [], warnings: [])
        let plan = UpstoxReconciler.plan(trades: [t], snapshot: snap)
        let r = try #require(plan.resets.first)
        #expect(r.automatic && r.brokerQuantity == 1950 && r.averagePrice == 3052)
        let u = UpstoxReconciler.applyReset(r, to: t, now: t0.addingTimeInterval(86_400))
        #expect(u.fills.count == 1 && u.fills[0].quantity == 1950 && u.fills[0].price == 3052 && u.fills[0].date == t0)
        #expect(u.fills[0].brokerID?.hasPrefix("reset:") == true && u.fills[0].otherBrokerIDs == ["upstox:x", "upstox:y"])
        // Afterwards: no difference, and every Upstox fill up to the reset counts as already in.
        var old = fill("h9", buy: true, qty: 1380, price: 3050)
        old.date = t0
        let after = UpstoxReconciler.plan(trades: [u], snapshot: BrokerSnapshot(fills: [old], positions: [holding(1950, t1: 1950, avg: 3052)],
                                                                               stops: [], warnings: []))
        #expect(after.mismatches.isEmpty && after.resets.isEmpty && after.matches.isEmpty && after.toCheck.isEmpty)
        #expect(after.alreadyCounted.count == 1)
        // A trade with a typed entry is offered the reset, not done on its own; one with a sale isn't offered it.
        var typed = t
        typed.fills[0].brokerID = nil
        #expect(UpstoxReconciler.plan(trades: [typed], snapshot: snap).resets.first?.automatic == false)
        var sold = t
        sold.fills.append(Fill(kind: .exit, date: t0, price: 3100, quantity: 10, brokerID: "upstox:s"))
        #expect(UpstoxReconciler.plan(trades: [sold], snapshot: snap).resets.isEmpty)
    }
}

