import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class ReceiptContinuityTests: XCTestCase {
    func testThreePlannedLinesKeepOnePrintedTotalAndExactlySixUnits() throws {
        func q(_ count: Int64, _ unit: UnitOfMeasure = .count) throws -> Quantity {
            .init(amount: try Rational(count), unit: unit, originalLiteral: String(count))
        }
        let plans = try [1, 2, 3].map { count in
            BasketLine(id: UUID(), name: "Cans", quantity: try q(Int64(count)), expectedCost: .exact(.init(minorUnits: 100)))
        }
        let total = try q(6)
        let parts = [ReceiptAdditionalPortion(lineID: plans[1].id, amount: "2"), .init(lineID: plans[2].id, amount: "3")]
        let allocation = try XCTUnwrap(ReceiptAdditionalPortion.allocations(total: total, primary: plans[0].id, others: parts, planned: plans))
        XCTAssertEqual(allocation[plans[0].id]?.amount, .one)
        let id = UUID()
        let link = try XCTUnwrap(ReceiptTripLink(receiptLineID: id, printed: total, portions: allocation, printedTotal: .init(minorUnits: 300)))
        for line in plans { XCTAssertEqual(ReceiptTripLink.compare(line, with: [id: link]), .priceUnknown) }
        let removed = try XCTUnwrap(ReceiptAdditionalPortion.allocations(total: total, primary: plans[0].id, others: Array(parts.suffix(1)), planned: plans))
        XCTAssertEqual(removed[plans[0].id]?.amount, try Rational(3))
        XCTAssertNil(removed[plans[1].id])
        for invalid in [[parts[0], parts[0]], [.init(lineID: plans[1].id, amount: "6")], [.init(lineID: UUID(), amount: "2")]] {
            XCTAssertNil(ReceiptAdditionalPortion.allocations(total: total, primary: plans[0].id, others: invalid, planned: plans))
        }
        let grams = BasketLine(id: UUID(), name: "Flour", quantity: try q(500, .gram), expectedCost: .unknown(reason: ""))
        XCTAssertNil(ReceiptAdditionalPortion.allocations(total: total, primary: plans[0].id, others: [.init(lineID: grams.id, amount: "1")], planned: plans + [grams]))
    }

    func testWalkInComparisonKeepsEarlierPicksAndLimitsStopDecisionsToTheirVisit() throws {
        var shop = ShoppingLedger(title: "Week", basis: .init(branch: "North", mode: .inStore))
        let rice = try shop.addManualLine(name: "Rice", quantity: nil)
        let beans = try shop.addManualLine(name: "Beans", quantity: nil)
        try shop.setChecked(lineID: rice, checked: true)
        try shop.markUnavailable(lineID: beans, expectedRevision: shop.revisionID)
        let snapshot = shop
        let first = WalkInReceiptBasis(shop: shop)
        XCTAssertEqual(first.picked.map(\.id), [rice])
        XCTAssertEqual(first.unresolvedHere.map(\.id), [beans])
        XCTAssertEqual(snapshot, shop)
        try shop.startShoppingStop(named: "South", expectedRevision: shop.revisionID)
        let second = WalkInReceiptBasis(shop: shop)
        XCTAssertEqual(second.picked.map(\.id), [rice])
        XCTAssertTrue(second.unresolvedHere.isEmpty)
        XCTAssertNotEqual(first.stop.id, second.stop.id)
        XCTAssertNotEqual(first.revision, second.revision)
    }
}
