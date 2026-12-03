import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor final class ReceiptRestockTests: XCTestCase {
    private func row(_ name: String, _ ordinal: Int, kind: ReviewedReceiptDecision.Kind = .stored) -> ReviewedReceiptDecision {
        .init(id: UUID(), ordinal: ordinal, original: "private printed wording", name: name,
              kind: kind, lotID: kind == .stored ? UUID() : nil, paidMinor: 987)
    }

    func testSelectedNamesOnlySurviveReviewAndReplayAcrossRelaunch() throws {
        let spice = row("5 spice", 0), lunch = row("Hot lunch", 1, kind: .eaten)
        let fee = row("Delivery fee", 2, kind: .chargeOrReturn), stock = row("Beans", 3)
        var list = ShoppingLedger(title: "Mercado")
        let review = try ReceiptRestockPreview.make(rows: [stock, fee, lunch, spice], selected: [spice.id, stock.id], shop: list)
        let draft = try XCTUnwrap(review.draft)
        XCTAssertEqual(review.additions, ["5 spice", "Beans"])
        XCTAssertEqual(draft.originalText, "5 spice\nBeans")
        XCTAssertTrue(draft.lines.allSatisfy { $0.quantity == nil && $0.originalPack == nil && $0.capture == nil && $0.pantryProductLink == nil })
        XCTAssertTrue(list.lines.isEmpty)
        try list.commitImport(draft, decisions: review.decisions)
        var reopened = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(list))
        try reopened.commitImport(draft, decisions: review.decisions)
        XCTAssertEqual(reopened, list)
        XCTAssertEqual(reopened.lines.map(\.name), ["5 spice", "Beans"])
        XCTAssertEqual(reopened.importBatches.count, 1)
        let later = try ReceiptRestockPreview.make(rows: [spice, stock], selected: [spice.id, stock.id], shop: reopened)
        XCTAssertNil(later.draft)
        XCTAssertEqual(later.destination, .init(reopened))
        XCTAssertEqual(later.alreadyListed, ["5 spice", "Beans"])
    }

    func testDuplicateReceiptNamesAndDestinationAreBoundToTheReviewedList() throws {
        let rice = row("ARROZ", 0), otherRice = row("Arroz", 1), oil = row("Aceite", 2)
        var market = ShoppingLedger(title: "Mercado"), other = ShoppingLedger(title: "Mercado")
        try market.commitImport(market.stageImport(text: "arroz"))
        let review = try ReceiptRestockPreview.make(rows: [rice, otherRice, oil], selected: [rice.id, otherRice.id, oil.id], shop: market)
        XCTAssertEqual(review.destination.id, market.id)
        XCTAssertNotEqual(review.destination.id, other.id)
        XCTAssertEqual(review.additions, ["Aceite"])
        XCTAssertEqual(review.alreadyListed, ["ARROZ"])
        let draft = try XCTUnwrap(review.draft)
        XCTAssertThrowsError(try other.commitImport(draft, decisions: review.decisions))
        try market.commitImport(market.stageImport(text: "Mango"))
        XCTAssertThrowsError(try market.commitImport(draft, decisions: review.decisions))
        XCTAssertFalse(market.lines.contains { $0.name == "Aceite" })
    }

    func testPreviouslyPickedGroceryCanBeRequestedAgainWithoutChangingItsHistory() throws {
        var shop = ShoppingLedger(title: "Monday")
        try shop.commitImport(shop.stageImport(text: "Tea"))
        let previous = try XCTUnwrap(shop.lines.first)
        try shop.setChecked(lineID: previous.id, checked: true)
        let tea = row("Tea", 0)
        let review = try ReceiptRestockPreview.make(rows: [tea], selected: [tea.id], shop: shop)
        XCTAssertEqual(review.additions, ["Tea"])
        XCTAssertTrue(review.alreadyListed.isEmpty)
        try shop.commitImport(try XCTUnwrap(review.draft), decisions: review.decisions)
        XCTAssertTrue(try XCTUnwrap(shop.lines.first { $0.id == previous.id }).isChecked)
        XCTAssertEqual(shop.lines.filter { !$0.isChecked && !$0.isTrashed }.map(\.name), ["Tea"])
    }

    func testReceiptOnlyCoffeeCanBeComparedAndDeliberatelyRestockedByName() throws {
        let coffee = row(" Café ", 0, kind: .receiptOnly), fee = row("Delivery", 1, kind: .chargeOrReturn)
        let receipt = [coffee, fee]
        var shop = ShoppingLedger(title: "Market")
        try shop.commitImport(shop.stageImport(text: "Café"))
        let pickedID = try XCTUnwrap(shop.lines.first?.id)
        try shop.setChecked(lineID: pickedID, checked: true)
        let before = shop

        XCTAssertEqual(receipt.compactMap(\.selectableItemName), ["Café"])
        XCTAssertNil(ReceiptRestockPreview.foodName(fee))
        XCTAssertThrowsError(try ReceiptRestockPreview.make(rows: receipt, selected: [], shop: shop))
        let review = try ReceiptRestockPreview.make(rows: receipt, selected: [coffee.id], shop: shop)
        XCTAssertEqual(shop, before)
        let draft = try XCTUnwrap(review.draft)
        XCTAssertEqual(draft.lines.map(\.name), ["Café"])
        try shop.commitImport(draft, decisions: review.decisions)
        XCTAssertEqual(shop.lines.first { $0.id == pickedID }, before.lines.first)
        let added = try XCTUnwrap(shop.lines.first { $0.id != pickedID })
        XCTAssertNil(try shop.quantity(forLineID: added.id))
        XCTAssertNil(added.pickedPrice)
        XCTAssertNil(draft.lines.first?.pantryProductLink)
        XCTAssertNil(receipt[0].lotID)
        XCTAssertEqual(receipt[0].kind, .receiptOnly)
        XCTAssertEqual(receipt[0].paidMinor, 987)
    }

    func testFeesUnselectedAndStaleLinesNeverEnterGroceryPreview() throws {
        let fee = row("Tax", 0, kind: .chargeOrReturn), food = row("Tea", 1)
        let shop = ShoppingLedger(title: "Monday")
        XCTAssertNil(ReceiptRestockPreview.foodName(fee))
        for invalid: Set<UUID> in [[], [fee.id], [UUID()]] {
            XCTAssertThrowsError(try ReceiptRestockPreview.make(rows: [fee, food], selected: invalid, shop: shop))
        }
    }
}
