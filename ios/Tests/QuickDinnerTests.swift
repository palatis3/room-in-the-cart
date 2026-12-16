import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class QuickDinnerTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func catalog(_ code: String) throws -> MealTemplate {
        try XCTUnwrap(DinnerPatternCatalog.patterns.first { DinnerPatternCatalog.publicCode(for: $0) == code })
    }

    private func pantry(_ recipes: [MealTemplate], workspace: LedgerWorkspace = .init(),
                        unknown: Set<String> = [], held: Set<String> = [], frozen: Set<String> = [],
                        origin: UUID = UUID(), revision: Int64 = 1) throws -> TonightMealModel.Input {
        var foods: [TonightMealModel.Food] = [], lots: [ConfirmedStockLot] = [], checks: [InventoryLot] = []
        for ingredient in recipes.flatMap(\.ingredients) where !foods.contains(where: { $0.name == ingredient.name }) {
            let amount = try XCTUnwrap(ingredient.quantity)
            let id = ingredient.id
            foods.append(.init(id: id, name: ingredient.name, detail: "", productUnit: amount.unit))
            if unknown.contains(ingredient.name) {
                checks.append(.init(id: id, foodID: id, name: ingredient.name, source: .manual(originID: origin, sourceID: id),
                    revision: 1, location: .fridge, unit: amount.unit, count: .unknown, observationID: UUID(),
                    confirmedAt: now, updatedAt: now))
            } else if !held.contains(ingredient.name) {
                lots.append(.init(id: id, foodID: id, name: ingredient.name, usable: amount, confirmedAt: now,
                    source: frozen.contains(ingredient.name) ? .freezer : .pantry))
            }
        }
        let reserved = Set(foods.filter { held.contains($0.name) }.map(\.id))
        return .init(workspace: workspace, ledgerRevision: 1,
            basis: .init(originID: origin, inventoryRevision: revision, sourceHeads: []),
            foods: foods, freeLots: lots, unresolvedFoods: Set(checks.map(\.foodID)), sources: [],
            reservedFoods: reserved, confirmedZeroFoods: reserved, reviewLots: checks)
    }

    private func confirm(_ recipe: MealTemplate, in model: TonightMealModel) throws {
        var links: [UUID: UUID] = [:]
        for line in recipe.ingredients where line.quantity != nil {
            links[line.id] = try XCTUnwrap(model.suggestedFoods(for: line, in: recipe).first?.id)
        }
        try model.confirmSuggestions(links, for: recipe)
        if model.requiresEquipmentCheck(for: recipe) { try model.confirmEquipment(for: recipe) }
    }

    func testCatalogAlternativesUseOneBalanceAndNeverChangeTheOriginalPlan() async throws {
        let bowl = try catalog("d01"), tacos = try catalog("d07"), salsa = try catalog("d11"), pasta = try catalog("d02")
        let stock = try pantry([bowl, tacos, salsa, pasta])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        for recipe in [bowl, tacos, salsa, pasta] { try confirm(recipe, in: model) }
        let choices = model.quickDinners(hasPaidTools: false)
        XCTAssertEqual(choices.map(\.id), [bowl.id, tacos.id])
        XCTAssertTrue(choices.allSatisfy { $0.action == .cook && $0.source == .bundled })
        XCTAssertTrue(choices.allSatisfy { model.canStartQuickDinner($0, from: stock, hasPaidTools: false) })
        XCTAssertEqual(model.input, stock)
        XCTAssertTrue(model.savedRecipes.isEmpty)
        XCTAssertNil(model.firstRecipeID)
    }

    func testExactNamesAndStovetopNeedConfirmationBeforeCooking() async throws {
        let bowl = try catalog("d01")
        let stock = try pantry([bowl])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        let suggestion = try XCTUnwrap(model.quickDinners(hasPaidTools: false).first)
        guard case let .confirm(links, equipment) = suggestion.action else { return XCTFail() }
        XCTAssertEqual(links.count, 3)
        XCTAssertEqual(equipment, bowl.eligibilityEvidence?.requiredAppliances)
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertFalse(model.canStartQuickDinner(suggestion, from: stock, hasPaidTools: false))
        try model.confirmQuickDinner(suggestion, hasPaidTools: false)
        XCTAssertEqual(model.quickDinners(hasPaidTools: false).map(\.action), [.cook])
        XCTAssertThrowsError(try model.confirmQuickDinner(suggestion, hasPaidTools: false))
        XCTAssertEqual(model.input, stock)
    }

    func testOnlyOneUnknownCountCanResumeWithFreshCoverage() async throws {
        let bowl = try catalog("d01")
        let bean = bowl.ingredients[1]
        let unknown = try pantry([bowl], unknown: [bean.name])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { unknown })
        try confirm(bowl, in: model)
        let option = try XCTUnwrap(model.quickDinners(hasPaidTools: false).first)
        XCTAssertEqual(option.action, .recount(try XCTUnwrap(unknown.reviewLots.first), bean))
        XCTAssertFalse(model.canStartQuickDinner(option, from: unknown, hasPaidTools: false))
        let links = try XCTUnwrap(model.recountLinks(for: bowl))
        let measured = try pantry([bowl], origin: unknown.basis.originID, revision: 2)
        await model.refresh(authorize: { true }, load: { measured })
        try model.restoreAfterRecount(links, savedRevision: 2)
        XCTAssertEqual(model.quickDinners(hasPaidTools: false).map(\.action), [.cook])
        let two = try pantry([bowl], unknown: [bean.name, bowl.ingredients[2].name])
        await model.refresh(authorize: { true }, load: { two })
        try confirm(bowl, in: model)
        XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
    }

    func testHeldFoodFreezerAndUnresolvedCountsNeverAuthorizeAStart() async throws {
        let wraps = try catalog("d03")
        let first = wraps.ingredients[0].name
        let stock = try pantry([wraps])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        try confirm(wraps, in: model)
        let ready = try XCTUnwrap(model.quickDinners(hasPaidTools: false).first)
        XCTAssertEqual(ready.action, .cook)
        for changed in [try pantry([wraps], held: [first]), try pantry([wraps], frozen: [first]),
                        try pantry([wraps], unknown: [first], held: [first])] {
            await model.refresh(authorize: { true }, load: { changed })
            try confirm(wraps, in: model)
            XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
            XCTAssertFalse(model.canStartQuickDinner(ready, from: stock, hasPaidTools: false))
        }
        model.invalidate()
        XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
    }

    func testOnlyTheUnreservedRemainderCountsEvenWithAnExactName() async throws {
        let wraps = try catalog("d03")
        let stock = try pantry([wraps])
        let tortillas = try XCTUnwrap(stock.freeLots.first)
        let model = TonightMealModel()
        for count in [3, 4] {
            let free = ConfirmedStockLot(id: tortillas.id, foodID: tortillas.foodID, name: tortillas.name,
                usable: Quantity(amount: try Rational(Int64(count)), unit: .count, originalLiteral: String(count)),
                confirmedAt: now)
            let input = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
                foods: stock.foods, freeLots: [free] + stock.freeLots.dropFirst(), unresolvedFoods: [], sources: [],
                reservedFoods: [tortillas.foodID])
            await model.refresh(authorize: { true }, load: { input })
            XCTAssertEqual(model.quickDinners(hasPaidTools: false).isEmpty, count == 3)
            try confirm(wraps, in: model)
            XCTAssertEqual(model.quickDinners(hasPaidTools: false).map(\.action), count == 4 ? [.cook] : [])
        }
    }

    func testReviewedTimeMethodEquipmentAndRestrictionsAreRequired() async throws {
        let pasta = try catalog("d02"), bowl = try catalog("d01")
        var rules = MealPreferenceSettings()
        rules.availableAppliances = []
        var workspace = LedgerWorkspace()
        try workspace.dinnerPlanning.updateMealPreferences(rules, expectedRevision: nil)
        let model = TonightMealModel()
        let stock = try pantry([bowl], workspace: workspace)
        await model.refresh(authorize: { true }, load: { stock })
        XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
        let slow = try pantry([pasta])
        await model.refresh(authorize: { true }, load: { slow })
        try confirm(pasta, in: model)
        XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
        var recipe = MealTemplate(title: "Quick bowl", ingredients: [bowl.ingredients[0]], recipeSteps: [.init("Serve.")])
        var evidence = MealEligibilityEvidence()
        evidence.requiredAppliances = []
        recipe.eligibilityEvidence = evidence
        var noMethod = recipe
        noMethod.leadTimeMinutes = 10
        noMethod.recipeSteps = nil
        var unmeasured = recipe
        unmeasured.leadTimeMinutes = 10
        let extra = MealIngredient(name: "Pepper", quantity: nil, checkedWithoutAmount: true)
        unmeasured.ingredients.append(extra)
        for invalid in [recipe, noMethod, unmeasured] {
            let input = try pantry([recipe], workspace: .init(mealTemplates: [invalid]))
            await model.refresh(authorize: { true }, load: { input })
            try confirm(invalid, in: model)
            XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
        }
    }

    func testAFreeSavedDinnerRespectsStricterTimeLimitsAndCurrentOwner() async throws {
        let wraps = try catalog("d03")
        var recipe = MealTemplate(title: "Weeknight wraps", ingredients: [wraps.ingredients[0]],
                                  leadTimeMinutes: 12, recipeSteps: [.init("Serve.")])
        recipe.eligibilityEvidence = wraps.eligibilityEvidence
        var workspace = LedgerWorkspace(mealTemplates: [recipe])
        let stock = try pantry([recipe], workspace: workspace)
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        try confirm(recipe, in: model)
        let ready = try XCTUnwrap(model.quickDinners(hasPaidTools: false).first)
        XCTAssertEqual(ready.source, .savedTemplate)
        XCTAssertTrue(model.canStartQuickDinner(ready, from: stock, hasPaidTools: false))
        var other = stock
        other.feedbackOwner = "other"
        XCTAssertFalse(model.canStartQuickDinner(ready, from: other, hasPaidTools: false))
        var rules = MealPreferenceSettings()
        rules.timeLimit = .init(maximumMinutes: 10, strict: true)
        try workspace.dinnerPlanning.updateMealPreferences(rules, expectedRevision: nil)
        let restricted = try pantry([recipe], workspace: workspace)
        await model.refresh(authorize: { true }, load: { restricted })
        XCTAssertTrue(model.quickDinners(hasPaidTools: false).isEmpty)
    }
}
