import XCTest
import CoreDomain
@testable import RoomInTheCart

@MainActor final class DinnerTasteTests: XCTestCase {
    private let adult = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private let pantry = UUID()
    private let ledger = UUID()
    private let cup = Quantity(amount: .one, unit: .cup, originalLiteral: "1")
    private var scope: TonightProductMemory.Scope { .init(ledger: ledger, pantry: pantry, owner: adult) }

    private func input(_ workspace: LedgerWorkspace, taste: DinnerTaste?, owner: String? = nil) -> TonightMealModel.Input {
        .init(workspace: workspace, ledgerRevision: 1,
              basis: .init(originID: pantry, inventoryRevision: 1, sourceHeads: []),
              foods: [], freeLots: [], unresolvedFoods: [], sources: [],
              feedbackOwner: owner ?? adult, dinnerTaste: taste)
    }

    func testProtectedChoicesReopenCompareAndEraseWithinBothOrigins() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TonightProductMemory(folder: folder)
        let otherAdult = TonightProductMemory.Scope(ledger: ledger, pantry: pantry, owner: other)
        let otherLedger = TonightProductMemory.Scope(ledger: UUID(), pantry: pantry, owner: adult)
        let otherPantry = TonightProductMemory.Scope(ledger: ledger, pantry: UUID(), owner: adult)
        let initial = try store.taste(scope)
        let id = UUID(), digest = String(repeating: "c", count: 64)
        let change = DinnerTaste.Change.less(id, digest: digest)
        XCTAssertThrowsError(try store.changeTaste(initial, change: change, scope: scope, authorized: { false }))
        XCTAssertThrowsError(try store.changeTaste(initial, change: change, scope: otherAdult, authorized: { true }))
        XCTAssertThrowsError(try store.changeTaste(initial, change: .less(id, digest: "bad"), scope: scope, authorized: { true }))
        let saved = try store.changeTaste(initial, change: change, scope: scope, authorized: { true })
        XCTAssertEqual(try TonightProductMemory(folder: folder).taste(scope), saved)
        XCTAssertThrowsError(try store.changeTaste(initial, change: .reset, scope: scope, authorized: { true }))
        XCTAssertThrowsError(try saved.applying(.restore(id, digest: String(repeating: "d", count: 64))))
        XCTAssertTrue(try saved.applying(.restore(id, digest: digest)).lessOften.isEmpty)
        for origin in [otherAdult, otherLedger, otherPantry] {
            let empty = try store.taste(origin)
            XCTAssertTrue(empty.lessOften.isEmpty)
            try store.changeTaste(empty, change: change, scope: origin, authorized: { true })
        }
        let reset = try store.changeTaste(saved, change: .reset, scope: scope, authorized: { true })
        XCTAssertTrue(reset.lessOften.isEmpty)
        XCTAssertFalse(try store.taste(scope).useSavedChoices)
        XCTAssertEqual(try store.taste(otherAdult).lessOften[id], digest)
        try store.eraseLedger(ledger)
        XCTAssertEqual(try store.taste(scope), initial)
        XCTAssertTrue(try store.taste(otherAdult).lessOften.isEmpty)
        XCTAssertTrue(try store.taste(otherPantry).lessOften.isEmpty)
        XCTAssertEqual(try store.taste(otherLedger).lessOften[id], digest)
        try await store.erasePantry(pantry, whole: true, survivingFoods: { [] })
        XCTAssertTrue(try store.taste(otherLedger).lessOften.isEmpty)
    }

    func testBookmarksLessOftenAndResetLeaveRestrictionsAndOthersAlone() async throws {
        let model = TonightMealModel()
        let baseline = DinnerTaste(scope: scope)
        var workspace = LedgerWorkspace()
        var settings = MealPreferenceSettings()
        settings.availableAppliances = ["Estufa"]
        try workspace.dinnerPlanning.updateMealPreferences(settings, expectedRevision: nil)
        func load(_ taste: DinnerTaste, owner: String? = nil) async {
            await model.refresh(authorize: { true }, load: { self.input(workspace, taste: taste, owner: owner) })
        }
        await load(baseline)
        let original = model.pantryIdeas.map(\.id)
        // Two browse-only originals with the same evidence should trade places.
        let peers = model.pantryIdeas.filter { $0.review.eligibility.eligible && !$0.needsEquipmentCheck &&
            !$0.needsMethod && $0.uncertainIngredients.count == 3 && $0.review.numericIngredients.count == 3 }
        let first = try XCTUnwrap(peers.first), last = try XCTUnwrap(peers.last)
        XCTAssertNotEqual(first.id, last.id)
        try workspace.saveCatalogRecipe(last.review.recipe, owner: adult, currentCatalog: DinnerPatternCatalog.patterns)
        let unchanged = workspace
        await load(baseline)
        func order() -> [UUID] { model.pantryIdeas.map(\.id).filter { $0 == first.id || $0 == last.id } }
        XCTAssertEqual(order(), [last.id, first.id])
        let marked = try XCTUnwrap(model.pantryIdeas.first { $0.id == last.id })
        XCTAssertEqual(marked.tasteReason, .bookmarked)
        XCTAssertFalse(TonightMealModel.IdeaFilter.different.includes(marked))
        await model.refresh(authorize: { true }, load: { self.input(workspace, taste: nil) })
        XCTAssertEqual(model.pantryIdeas.map(\.id), original)
        XCTAssertTrue(model.pantryIdeas.allSatisfy { $0.tasteReason == nil })
        let digest = try model.bindingDigest(last.review.recipe)
        var updated = last.review.recipe
        updated.revision += 1
        let stale = try baseline.applying(.less(last.id, digest: model.bindingDigest(updated)))
        await load(stale)
        XCTAssertEqual(model.pantryIdeas.first { $0.id == last.id }?.tasteReason, .bookmarked)
        let less = try baseline.applying(.less(last.id, digest: digest))
        await load(less)
        XCTAssertEqual(order(), [first.id, last.id])
        XCTAssertEqual(model.pantryIdeas.first { $0.id == last.id }?.tasteReason, .lessOften)
        let reset = try less.applying(.reset)
        await load(reset)
        XCTAssertEqual(model.pantryIdeas.map(\.id), original)
        XCTAssertEqual(model.input?.workspace, unchanged)
        await load(try reset.applying(.useSaved))
        XCTAssertEqual(order(), [last.id, first.id])
        await load(less, owner: other)
        XCTAssertEqual(model.pantryIdeas.map(\.id), original)
        XCTAssertTrue(model.pantryIdeas.allSatisfy { $0.tasteReason == nil })

        let ingredient = try XCTUnwrap(last.review.recipe.ingredients.first)
        settings.exclusions = ["unreviewed ingredient"]
        try workspace.dinnerPlanning.updateMealPreferences(settings, expectedRevision: workspace.dinnerPlanning.privateMealPreferences?.revision)
        await load(less)
        let unresolved = try XCTUnwrap(model.pantryIdeas.first { $0.id == last.id })
        XCTAssertFalse(unresolved.review.eligibility.eligible)
        XCTAssertNil(unresolved.tasteReason)
        for filter in TonightMealModel.IdeaFilter.allCases where filter != .all {
            XCTAssertFalse(filter.includes(unresolved))
        }
        settings.exclusions = [ingredient.name]
        try workspace.dinnerPlanning.updateMealPreferences(settings, expectedRevision: workspace.dinnerPlanning.privateMealPreferences?.revision)
        await load(baseline)
        XCTAssertFalse(model.pantryIdeas.contains { $0.id == last.id })
        await load(reset)
        XCTAssertFalse(model.pantryIdeas.contains { $0.id == last.id })
        XCTAssertEqual(model.input?.workspace.catalogRecipeBookmarks, unchanged.catalogRecipeBookmarks)
    }

    func testConfirmedSupplyWinsOverTasteAndFiltersRequireEvidence() throws {
        let model = TonightMealModel()
        let bean = MealIngredient(name: "Beans", quantity: cup)
        let lot = ConfirmedStockLot(id: UUID(), foodID: UUID(), name: "Beans", usable: cup,
                                    confirmedAt: Date(), useFirst: true)
        func review(_ title: String, minutes: Int?, extra: [MealIngredient] = []) throws -> PantryMealMatcher.Review {
            var meal = MealTemplate(title: title, ingredients: [bean] + extra,
                                    leadTimeMinutes: minutes, recipeSteps: [RecipeStep("Serve.")])
            var evidence = MealEligibilityEvidence()
            evidence.requiredAppliances = []
            meal.eligibilityEvidence = evidence
            return try PantryMealMatcher.review(recipe: meal, reviewedFoods: [bean.id: lot.foodID],
                globallyFreeLots: [lot], unresolvedFoods: [], profile: nil)
        }
        let first = try review("First", minutes: 20)
        let second = try review("Second", minutes: 21)
        let unknown = try review("Other", minutes: nil, extra: [MealIngredient(name: "Rice", quantity: cup)])
        let hand = try review("By hand", minutes: 10, extra: [MealIngredient(name: "Salt", quantity: nil, checkedWithoutAmount: true)])
        var workspace = LedgerWorkspace(mealTemplates: [first.recipe, second.recipe, unknown.recipe, hand.recipe])
        try workspace.updateMealFeedback(for: .recipe(id: second.id, revision: second.recipe.revision), owner: adult,
            expectedRevision: nil, reactions: [.makeAgain], at: Date().addingTimeInterval(-60))
        try workspace.setCookSoon(.init(owner: adult, recipe: .reviewed(unknown.id)), pinned: true)
        let ranked = model.rankPantryIdeas([first, unknown, second, hand], input: input(workspace, taste: .init(scope: scope)))
        let a = try XCTUnwrap(ranked.first { $0.id == first.id })
        let b = try XCTUnwrap(ranked.first { $0.id == second.id })
        let c = try XCTUnwrap(ranked.first { $0.id == unknown.id })
        let d = try XCTUnwrap(ranked.first { $0.id == hand.id })
        XCTAssertEqual(ranked.first?.id, second.id)
        XCTAssertEqual(ranked.last?.id, unknown.id)
        XCTAssertEqual(b.tasteReason, .liked)
        XCTAssertEqual(c.tasteReason, .pinned)
        XCTAssertTrue(TonightMealModel.IdeaFilter.quick.includes(a))
        XCTAssertFalse(TonightMealModel.IdeaFilter.quick.includes(b))
        XCTAssertFalse(TonightMealModel.IdeaFilter.quick.includes(c))
        XCTAssertTrue(TonightMealModel.IdeaFilter.noShopping.includes(a))
        XCTAssertFalse(TonightMealModel.IdeaFilter.noShopping.includes(c))
        XCTAssertFalse(TonightMealModel.IdeaFilter.noShopping.includes(d))
        XCTAssertTrue(TonightMealModel.IdeaFilter.useFirst.includes(a))
        let held = try PantryMealMatcher.review(recipe: first.recipe, reviewedFoods: [bean.id: lot.foodID],
            globallyFreeLots: [], unresolvedFoods: [], profile: nil)
        let absent = try XCTUnwrap(model.rankPantryIdeas([held], input: input(workspace, taste: .init(scope: scope))).first)
        XCTAssertFalse(TonightMealModel.IdeaFilter.useFirst.includes(absent))
        XCTAssertFalse(TonightMealModel.IdeaFilter.noShopping.includes(absent))
        XCTAssertTrue(TonightMealModel.IdeaFilter.different.includes(a))
        XCTAssertFalse(TonightMealModel.IdeaFilter.different.includes(b))
    }
}
