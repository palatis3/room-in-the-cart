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

    func testAllLocalAndPublishedPairsWorkWithTwoFoodsOrAnEmptyThirdRow() throws {
        let pairs = DinnerPatternCatalog.patterns.filter { $0.ingredients.count == 2 }
        XCTAssertEqual(Set(pairs.compactMap { DinnerPatternCatalog.shareCode(for: $0) }), ["d25", "d26", "d27", "d28", "d30", "d31", "d32", "d33", "d34", "d35"])
        for pair in pairs {
            let two = try pair.ingredients.map { row in
                ThreeFoods.Food(name: row.name, amount: try XCTUnwrap(row.quantity).amount.description)
            }
            for foods in [two, two + [.init()], [.init(), two[0], two[1]], [two[0], .init(name: " "), two[1]]] {
                XCTAssertTrue(ThreeFoods.canFind(foods))
                let ready = ThreeFoods.ideas(foods, profile: nil, stovetop: true).filter { $0.gap == nil }
                XCTAssertEqual(ready.map(\.recipe), [pair])
                XCTAssertNil(ThreeFoods.unused(foods, for: pair))
            }
        }
    }

    func testTwoNamesGiveAPreviewBeforeCountsAndRespectHoldsEquipmentAndExclusions() throws {
        var foods = [ThreeFoods.Food(name: "Jitomates"), .init(name: "Huevos"), .init()]
        let nameOnly = try XCTUnwrap(ThreeFoods.previews(foods, profile: nil, stovetop: false).first)
        XCTAssertEqual(DinnerPatternCatalog.shareCode(for: nameOnly.recipe), "d26")
        XCTAssertEqual(nameOnly.unchecked.count, 2)
        XCTAssertTrue(nameOnly.needsStove)
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
        foods[0].amount = "2"
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).allSatisfy(\.needsCount))
        foods[1].amount = "6"
        foods[1].held = "3"
        let shortage = try XCTUnwrap(ThreeFoods.ideas(foods, profile: nil, stovetop: true).first { $0.recipe == nameOnly.recipe })
        XCTAssertEqual(shortage.gap?.quantity?.amount, .one)
        XCTAssertFalse(shortage.needsCount)
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: false).isEmpty)
        foods[1].held = "2"
        var settings = MealPreferenceSettings()
        settings.exclusions = ["Eggs"]
        let profile = MealPreferenceProfile(settings: settings)
        XCTAssertTrue(MealEligibilityPolicy.evaluate(profile: profile, template: nameOnly.recipe).blocked.contains(.excluded("Eggs")))
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: profile, stovetop: true).isEmpty)
        XCTAssertTrue(ThreeFoods.previews(foods, profile: profile, stovetop: false).isEmpty)
    }

    func testOptionalThirdFoodNeverCountsAsSupplyOrSurplus() throws {
        let beans = ThreeFoods.Food(name: "Frijoles pintos cocidos", amount: "1")
        let tortillas = ThreeFoods.Food(name: "Tortillas", amount: "4")
        let pair = [beans, tortillas, .init()]
        let ideas = ThreeFoods.ideas(pair, profile: nil, stovetop: false)
        let wraps = try XCTUnwrap(ideas.first { DinnerPatternCatalog.shareCode(for: $0.recipe) == "d03" })
        XCTAssertEqual(wraps.gap?.quantity?.amount, .one)
        XCTAssertTrue(wraps.gap?.formNames?.contains("Shredded cabbage") == true)
        XCTAssertNil(ThreeFoods.unused(pair, for: wraps.recipe))
        XCTAssertEqual(ThreeFoods.unused([beans, tortillas, .init(name: "Pepino")], for: wraps.recipe), "Pepino")
        XCTAssertFalse(ThreeFoods.canFind([beans, .init(), .init()]))
        XCTAssertFalse(ThreeFoods.canFind([beans, tortillas, .init(amount: "1")]))
        XCTAssertFalse(ThreeFoods.canFind([beans, tortillas, .init(), .init()]))
        XCTAssertFalse(ThreeFoods.canFind([beans, tortillas, .init(name: "Cooked beans")]))
        XCTAssertTrue(ThreeFoods.ideas([beans, .init(name: "Frijol cocido")], profile: nil, stovetop: true).isEmpty)
    }

    func testRegionalNamesMatchWithoutChangingRecipeEditions() throws {
        let foods = [ThreeFoods.Food(name: "  ATUN  de lata escurrido  ", amount: "4"),
                     .init(name: "Pan de caja rebanado", amount: "4")]
        let ready = try XCTUnwrap(ThreeFoods.ideas(foods, profile: nil, stovetop: false).first { $0.gap == nil })
        XCTAssertEqual(DinnerPatternCatalog.shareCode(for: ready.recipe), "d28")
        XCTAssertEqual(ThreeFoods.ingredient("Bread slices"), ThreeFoods.ingredient("Pan de molde rebanado"))
        XCTAssertEqual(ThreeFoods.ingredient("Arroz recién cocido"), ThreeFoods.ingredient("Cooked rice"))
        XCTAssertEqual(ThreeFoods.ingredient("Baby spinach"), ThreeFoods.ingredient("Espinacas"))
        XCTAssertEqual(ThreeFoods.receiptNames([("Bread slices", .distantPast), ("Pan rebanado", .now)]), ["Pan rebanado"])
    }

    func testSpellingAndGenericLabelsSuggestButNeverConfirmPreparation() {
        for (query, target) in [("espinacsa", "Spinach"), ("torillas", "Tortillas"), ("atún en lata", "Drained canned tuna"),
                                ("rice", "Cooked rice"), ("arroz crudo", "Cooked rice"), ("ground beef", "Raw ground beef"),
                                ("carne molida", "Raw ground beef"), ("frijoles", "Cooked beans"), ("queso", "Shredded cheese")] {
            XCTAssertNil(ThreeFoods.ingredient(query), query)
            XCTAssertEqual(ThreeFoods.suggestions(for: query).first, ThreeFoods.ingredient(target), query)
        }
        for name in ["Dry rice", "Raw rice", "Beef", "Cooked ground beef", "Res", "Frijoles secos", "Peas in a pod"] {
            XCTAssertNil(ThreeFoods.ingredient(name), name)
        }
        let foods = [ThreeFoods.Food(name: "rice", amount: "2"), .init(name: "Cooked beans", amount: "1")]
        XCTAssertTrue(ThreeFoods.previews(foods, profile: nil, stovetop: false).isEmpty)
        XCTAssertTrue(ThreeFoods.ideas(foods, profile: nil, stovetop: true).isEmpty)
    }

    func testReviewedPhotoNamesFillOnlyEmptyRowsAndNeverSupplyAmounts() {
        let milk = ThreeFoods.Food(name: "Milk", amount: "2")
        XCTAssertEqual(ThreeFoods.addingReviewedNames(["Leche", "Spinach"], to: [milk, .init(), .init()]),
                       [milk, .init(name: "Spinach"), .init()])
        let original = [ThreeFoods.Food(name: "Huevos", amount: "6", held: "2"), .init(), .init()]
        let filled = ThreeFoods.addingReviewedNames(["Eggs", "  Jitomate  ", "Tomatoes", "Espinacas"], to: original)
        XCTAssertEqual(filled, [original[0], .init(name: "Jitomate"), .init(name: "Espinacas")])
        XCTAssertEqual(ThreeFoods.addingReviewedNames(["Tortillas"], to: filled), filled)
        XCTAssertTrue(ThreeFoods.ideas(filled, profile: nil, stovetop: true).allSatisfy(\.needsCount))
        let pending = [original[0], .init(amount: "1"), .init(held: "2")]
        XCTAssertEqual(ThreeFoods.addingReviewedNames(["Spinach", "Tortillas"], to: pending), pending)
        XCTAssertEqual(ThreeFoods.addingReviewedNames([], to: original), original)
    }

    func testDecimalKeyboardsAndPastedAmountsDoNotShrinkThousands() throws {
        let half = try Rational(1, 2)
        for value in ["0.5", "0,5", ",5", ".5", "1/2"] { XCTAssertEqual(ThreeFoods.Food.number(value), half) }
        for value in ["1,000", "1.000", "1,000.50", "1,2,3"] { XCTAssertNil(ThreeFoods.Food.number(value)) }
        XCTAssertEqual(ThreeFoods.Food.number("1000"), try Rational(1000))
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
            XCTAssertEqual(DinnerPatternCatalog.publicCode(for: first.recipe), "d16")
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
