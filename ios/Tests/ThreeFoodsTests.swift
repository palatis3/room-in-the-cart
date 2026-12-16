import CoreDomain
import XCTest
@testable import RoomInTheCart

final class ThreeFoodsTests: XCTestCase {
    private var meal: [ThreeFoods.Food] {
        [.init(name: "Eggs", amount: "6", held: "2"), .init(name: "Tortillas", amount: "4"),
         .init(name: "Espinacas", amount: "1")]
    }

    func testReceiptMenuKeepsOnlyLatestNamesAndNoAmounts() {
        let names = ThreeFoods.receiptNames([(" eggs ", .distantPast), ("Eggs", .distantFuture),
                                            ("Oats", .now), (" ", .now)])
        XCTAssertEqual(names, ["Eggs", "Oats"])
        XCTAssertNil(ThreeFoods.Food(name: names[0]).free)
    }

    func testFreeAmountsOfferDinnerAndExactlyOneAlternative() throws {
        let results = ThreeFoods.ideas(meal, profile: nil, stovetop: true)
        XCTAssertTrue(results.contains { $0.gap == nil })
        XCTAssertTrue(results.contains { $0.gap?.formNames?.contains("Shredded cheese") == true && !$0.needsCount })
        XCTAssertTrue(ThreeFoods.ideas(meal, profile: nil, stovetop: false).isEmpty)
    }

    func testNobodyCanSpendTheEggsHeldForLunch() throws {
        var foods = meal
        foods[0].held = "3"
        let results = ThreeFoods.ideas(foods, profile: nil, stovetop: true)
        XCTAssertFalse(results.isEmpty)
        for idea in results {
            XCTAssertEqual(idea.gap?.quantity?.amount, .one)
            XCTAssertTrue(idea.gap?.formNames?.contains("Eggs") == true)
        }
        foods[0].held = "7"
        XCTAssertFalse(foods[0].valid)
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
    }

    func testUncertainNeverBecomesPurchaseOrPermissionToCook() throws {
        var foods = meal
        foods[0] = .init(name: "Huevos")
        let results = ThreeFoods.ideas(foods, profile: nil, stovetop: true)
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.allSatisfy(\.needsCount))
        foods[1].name = "eggs"
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
    }

    func testOnlyReviewedDeficitReachesListAndStalePreviewFails() throws {
        var foods = meal
        foods[2].amount = "1/4"
        let missing = try XCTUnwrap(ThreeFoods.ideas(foods, profile: nil, stovetop: true)
            .first { $0.gap?.formNames?.contains("Spinach") == true }?.gap)
        var workspace = LedgerWorkspace()
        let review = ThreeFoods.Addition(item: missing, shop: nil, revision: 0)
        try review.apply(to: &workspace, canEdit: { _ in true })
        let list = try XCTUnwrap(workspace.shops.first)
        XCTAssertEqual(list.lines.map(\.name), [missing.name])
        XCTAssertEqual(list.contributions(forLineID: list.lines[0].id).first?.quantity?.amount, try Rational(3, 4))
        XCTAssertThrowsError(try review.apply(to: &workspace, canEdit: { _ in true }))
        let existing = ThreeFoods.Addition(item: missing, shop: list, revision: 1)
        XCTAssertTrue(existing.alreadyListed)
        XCTAssertThrowsError(try existing.apply(to: &workspace, canEdit: { _ in false }))
        XCTAssertEqual(workspace.shops, [list])
        let fresh = ThreeFoods.Addition(item: missing, shop: nil, revision: 1, replacingSelection: list.id)
        try fresh.apply(to: &workspace, canEdit: { _ in false })
        XCTAssertEqual(workspace.shops.count, 2)
        XCTAssertEqual(workspace.shops.first, list)
        XCTAssertEqual(workspace.shops.last?.id, workspace.selectedShopID)
        XCTAssertThrowsError(try fresh.apply(to: &workspace, canEdit: { _ in true }))
    }
}
