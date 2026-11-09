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
        let snap = BrokerSnapshot(fills: [fill("2", buy: true, qty: 10, price: 3050)], positions: [], stops: [], warnings: [])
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
        let snap = BrokerSnapshot(fills: [f], positions: [], stops: [], warnings: [])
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
}
