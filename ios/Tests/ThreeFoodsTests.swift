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

    func testFreeAmountsOfferDinnerAndStovetopFreeAlternativesOnlyWithEnoughFood() throws {
        let results = ThreeFoods.ideas(meal, profile: nil, stovetop: true)
        XCTAssertTrue(results.contains { $0.gap == nil })
        XCTAssertTrue(results.contains { $0.gap?.formNames?.contains("Shredded cheese") == true && !$0.needsCount })
        let cold = ThreeFoods.ideas(meal, profile: nil, stovetop: false)
        XCTAssertTrue(cold.allSatisfy { $0.recipe.eligibilityEvidence?.requiredAppliances == [] && $0.gap != nil })
        XCTAssertTrue(cold.contains { $0.gap?.formNames?.contains("Drained canned tuna") == true })
    }

    func testNobodyCanSpendTheEggsHeldForLunch() throws {
        var foods = meal
        foods[0].held = "3"
        let results = ThreeFoods.ideas(foods, profile: nil, stovetop: true)
        let withEggs = results.filter { $0.recipe.ingredients.contains { $0.formNames?.contains("Eggs") == true } }
        XCTAssertFalse(withEggs.isEmpty)
        for idea in withEggs {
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
        XCTAssertTrue(results.contains(where: \.needsCount))
        XCTAssertTrue(results.allSatisfy { $0.needsCount ||
            !$0.recipe.ingredients.contains { $0.formNames?.contains("Eggs") == true } })
        foods[1].name = "eggs"
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
    }

    func testBlankAmountsSuggestTheMatchingDishBeforeEquipmentAndNeverPermitShopping() throws {
        for names in [["Huevos", "Espinacas", "Tortillas"], ["eggs", "spinach", "tortillas"]] {
            let foods = names.map { ThreeFoods.Food(name: $0) }
            let first = try XCTUnwrap(ThreeFoods.previews(foods, profile: nil, stovetop: false).first)
            XCTAssertEqual(DinnerPatternCatalog.shareCode(for: first.recipe), "d16")
            XCTAssertNil(DinnerPatternCatalog.publicCode(for: first.recipe))
            XCTAssertTrue(first.needsStove)
            XCTAssertEqual(Set(first.unchecked.map(\.name)), Set(names))
            XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
            XCTAssertFalse(try XCTUnwrap(ThreeFoods.previews(foods, profile: nil, stovetop: true).first).needsStove)
        }
    }

    func testTwoFoodDishesAlwaysUseBothFoodsAndCallOutTheUnusedOne() throws {
        let foods = [ThreeFoods.Food(name: "Pan rebanado", amount: "4"), .init(name: "Atún enlatado escurrido", amount: "4"),
                     .init(name: "Cilantro")]
        let ready = ThreeFoods.ideas(foods, profile: nil, stovetop: false).filter { $0.gap == nil }
        let dish = try XCTUnwrap(ready.first?.recipe)
        XCTAssertEqual(DinnerPatternCatalog.shareCode(for: dish), "d28")
        XCTAssertEqual(ThreeFoods.unused(foods, for: dish), "Cilantro")
        var changed = foods
        changed[1] = .init(name: "Lechuga")
        XCTAssertTrue(ThreeFoods.ideas(changed, profile: nil, stovetop: false).isEmpty)
        XCTAssertTrue(ThreeFoods.previews(changed, profile: nil, stovetop: false).isEmpty)
    }

    func testUnpreparedPeasAreNeverAnAutomaticColdSalad() {
        let foods = [ThreeFoods.Food(name: "Peas", amount: "1"), .init(name: "Cooked beans", amount: "1"),
                     .init(name: "Shredded cheese", amount: "1")]
        let results = ThreeFoods.ideas(foods, profile: nil, stovetop: false)
        XCTAssertTrue(results.contains { $0.gap?.formNames?.contains("Ready-to-eat peas") == true })
        XCTAssertFalse(results.contains { $0.gap == nil })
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
