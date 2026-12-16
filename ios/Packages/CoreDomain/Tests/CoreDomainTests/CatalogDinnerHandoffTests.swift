import XCTest
@testable import CoreDomain

final class CatalogDinnerHandoffTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let shop = ShoppingLedger(title: "Groceries")
    private let workspaceID = UUID()
    private let foodID = UUID()
    private let basis = LedgerCanonicalPackStockEvidence.Basis(originID: UUID(), inventoryRevision: 3, sourceHeads: [])
    private let peas = MealIngredient(name: "Peas", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"),
                                      originalWording: "1 cup peas")
    private var recipe: MealTemplate { MealTemplate(id: peas.id, title: "Pea soup", ingredients: [peas], revision: 2) }
    private var workspace: LedgerWorkspace { LedgerWorkspace(shops: [shop], selectedShopID: shop.id) }

    private func access(_ actor: String = "adult", paid: Bool = false) -> DinnerAccessContext {
        .init(scope: .local(workspaceID: workspaceID), actorID: actor, receiptOwner: String(repeating: "a", count: 64), shopID: shop.id, assignedShopperID: actor,
              canPlan: true, canReadBudget: false, hasPaidTools: paid, roleRevision: 0,
              verifiedAt: now, validUntil: now.addingTimeInterval(30))
    }

    private func match(linked: Bool = true, unresolved: Bool = false) throws -> PantryMealMatcher.Review {
        let lot = ConfirmedStockLot(id: UUID(), foodID: foodID, name: peas.name,
            usable: .init(amount: try Rational(3, 4), unit: .cup, originalLiteral: "3/4"), confirmedAt: now)
        return try PantryMealMatcher.review(recipe: recipe, reviewedFoods: linked ? [peas.id: foodID] : [:],
            globallyFreeLots: [lot], unresolvedFoods: unresolved ? [foodID] : [], profile: nil)
    }

    func testCatalogShortfallIsExactlyOneQuarterAndRevalidatesBeforeCommit() throws {
        let stock = DinnerShoppingShortfall(match: try match(), basis: basis, reviewedIngredientIDs: [peas.id])
        var data = workspace
        let preview = try SavedDinnerReview(recipe: recipe, action: .groceries([peas.id]), workspace: data,
            access: access(), phase: .draft, at: now, catalog: [recipe], shortfall: stock)
        let quarter = try Rational(1, 4)
        XCTAssertEqual(preview.ingredients.first?.quantity?.amount, quarter)
        XCTAssertEqual(preview.receipt.changes.first?.added?.amount, quarter)
        XCTAssertEqual(preview.receipt.fromCatalog, true)
        XCTAssertEqual(preview.receipt.reviewedShortfall, true)
        XCTAssertEqual(data, workspace)
        var edited = recipe
        edited.ingredients[0].quantity = .init(amount: try Rational(2), unit: .cup, originalLiteral: "2 cups")
        let later = LedgerCanonicalPackStockEvidence.Basis(originID: basis.originID, inventoryRevision: 4, sourceHeads: [])
        XCTAssertThrowsError(try preview.apply(to: &data, access: access("another adult"), phase: .draft, at: now, catalog: [recipe], pantryBasis: basis))
        XCTAssertThrowsError(try preview.apply(to: &data, access: access(), phase: .draft, at: now, catalog: [edited], pantryBasis: basis))
        XCTAssertThrowsError(try preview.apply(to: &data, access: access(), phase: .draft, at: now, catalog: [recipe], pantryBasis: later))
        XCTAssertThrowsError(try preview.apply(to: &data, access: access(), phase: .draft, at: now, catalog: [recipe]))
        XCTAssertThrowsError(try preview.apply(to: &data, access: access(), phase: .frozen, at: now, catalog: [recipe], pantryBasis: basis))
        XCTAssertEqual(data, workspace)
        try preview.apply(to: &data, access: access(), phase: .draft, at: now, catalog: [recipe], pantryBasis: basis)
        let committed = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(committed.shops[0].contributions.first?.quantity?.amount, quarter)
        XCTAssertNotEqual(committed.shops[0].contributions.first?.originalText, "1 cup peas")
        XCTAssertTrue(committed.mealTemplates.isEmpty)
        XCTAssertTrue(committed.dinnerPlanning.acceptedDinners.isEmpty)
        XCTAssertTrue(preview.isApplied(in: committed))
        try preview.apply(to: &data, access: access(), phase: .draft, at: now, catalog: [recipe], pantryBasis: basis)
        XCTAssertEqual(committed, data)
        try data.validate()
    }

    func testPartialAndFullCountCoverageRequireTheSameReviewedMeasure() throws {
        // The parsed amount can be numeric while the original recipe retains its unit.
        let bunches = MealIngredient(name: "Cilantro", quantity: .init(amount: try Rational(2), unit: .count, originalLiteral: "2"),
                                     originalWording: "2 bunches of Cilantro")
        let meal = MealTemplate(title: "Cilantro dinner", ingredients: [bunches])
        func evidence(_ count: Int64, _ literal: String) throws -> DinnerShoppingShortfall {
            let lots = count == 0 ? [] : [ConfirmedStockLot(id: UUID(), foodID: foodID, name: "Cilantro",
                usable: .init(amount: try Rational(count), unit: .count, originalLiteral: literal), confirmedAt: now)]
            let match = try PantryMealMatcher.review(recipe: meal, reviewedFoods: [bunches.id: foodID],
                globallyFreeLots: lots, unresolvedFoods: [], profile: nil)
            return DinnerShoppingShortfall(match: match, basis: basis, reviewedIngredientIDs: [bunches.id])
        }
        for (n, literal) in [(Int64(1), "1"), (2, "2"), (1, "1 box"), (2, "2 boxes")] {
            let check = try evidence(n, literal)
            let row = try XCTUnwrap(check.match.ingredients.first)
            XCTAssertTrue(row.needsShoppingCountReview)
            XCTAssertFalse(check.match.allIngredientsCovered)
            XCTAssertNil(row.confirmedShoppingShortfall)
            XCTAssertNil(check.ingredient(for: bunches.id))
            XCTAssertThrowsError(try SavedDinnerReview(recipe: meal, action: .groceries([bunches.id]),
                workspace: workspace, access: access(), phase: .draft, at: now, catalog: [meal], shortfall: check))
        }
        let verified = try evidence(1, "1 manojo de cilantro")
        XCTAssertFalse(try XCTUnwrap(verified.match.ingredients.first).needsShoppingCountReview)
        XCTAssertEqual(verified.ingredient(for: bunches.id)?.quantity?.originalLiteral, "1 bunch")
        XCTAssertTrue(try evidence(2, "2 bunches").match.allIngredientsCovered)
        XCTAssertEqual(try evidence(0, "0").ingredient(for: bunches.id)?.quantity?.originalLiteral, "2 bunches")
    }

    func testMissingIdentityNeedsPersonalConfirmationAndAnUnresolvedBindingCannotUseIt() throws {
        let unbound = try match(linked: false)
        let unknown = DinnerShoppingShortfall(match: unbound, basis: basis, reviewedIngredientIDs: [peas.id])
        let confirmed = DinnerShoppingShortfall(match: unbound, basis: basis, reviewedIngredientIDs: [peas.id], confirmedAbsent: [peas.id])
        let ambiguous = DinnerShoppingShortfall(match: try match(unresolved: true), basis: basis, reviewedIngredientIDs: [peas.id], confirmedAbsent: [peas.id])
        let unselected = DinnerShoppingShortfall(match: try match(), basis: basis, reviewedIngredientIDs: [])
        XCTAssertNil(unselected.ingredient(for: peas.id))
        XCTAssertNil(unknown.ingredient(for: peas.id))
        XCTAssertEqual(confirmed.ingredient(for: peas.id)?.quantity, peas.quantity)
        XCTAssertNil(ambiguous.ingredient(for: peas.id))
        for evidence in [unknown, ambiguous, unselected] {
            XCTAssertThrowsError(try SavedDinnerReview(recipe: recipe, action: .groceries([peas.id]), workspace: workspace,
                access: access(), phase: .draft, at: now, catalog: [recipe], shortfall: evidence))
        }
    }

    func testCatalogPlanHasVersionedSourceWithoutOverridingASavedRecipe() throws {
        var data = workspace
        let review = try match()
        let choice = try TonightDinnerSelection.prepare(match: review, destination: shop, createsPickup: false, workspace: data,
            access: access(), phase: .draft, now: now, catalog: [recipe])
        var collision = data
        var changed = recipe
        changed.title = "My version"
        collision.mealTemplates = [changed]
        XCTAssertThrowsError(try choice.apply(to: &collision, access: access(), phase: .draft, now: now, catalog: [recipe]))
        XCTAssertThrowsError(try choice.apply(to: &data, access: access(), phase: .draft, now: now, catalog: []))
        XCTAssertEqual(data, workspace)
        try choice.apply(to: &data, access: access(), phase: .draft, now: now, catalog: [recipe])
        let saved = data
        try choice.apply(to: &data, access: access(), phase: .draft, now: now, catalog: [recipe])
        XCTAssertEqual(data, saved)
        XCTAssertTrue(data.mealTemplates.isEmpty)
        XCTAssertTrue(data.dinnerPlanning.acceptedDinners.isEmpty)
        guard case .choose(let meal) = data.dinnerPlanning.applyReceipts.first?.proposal.changes.first else {
            return XCTFail("Expected one planned occurrence")
        }
        XCTAssertEqual(meal.fromBundledCatalog, true)
        XCTAssertEqual(meal.template, recipe)
        try data.validate()
    }

    func testThirdFavoriteOnNextShopAddsOnlyMissingAmountAndRejectsChangedSelection() throws {
        let previous = ShoppingLedger(title: "Last week")
        let rice = MealIngredient(name: "Rice", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"))
        let riceID = UUID()
        let dinner = MealTemplate(title: "Rice and peas", ingredients: [rice, peas])
        var data = LedgerWorkspace(shops: [previous, shop], selectedShopID: shop.id)
        for template in [MealTemplate(title: "Tacos"), MealTemplate(title: "Soup"), dinner] {
            try data.saveFavoriteTemplate(template)
        }
        data = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        let favorite = try XCTUnwrap(data.dinnerFavorites.last)
        let match = try PantryMealMatcher.review(recipe: favorite.template, reviewedFoods: [rice.id: riceID, peas.id: foodID],
            globallyFreeLots: [
                .init(id: UUID(), foodID: riceID, name: "Rice", usable: try XCTUnwrap(rice.quantity), confirmedAt: now),
                .init(id: UUID(), foodID: foodID, name: "Peas",
                      usable: .init(amount: try Rational(3, 4), unit: .cup, originalLiteral: "3/4 cup"), confirmedAt: now)
            ], unresolvedFoods: [], profile: nil)
        let plan = try RecipeShoppingPlan(original: dinner, saved: true, match: match, basis: basis)
        XCTAssertEqual(plan.missing.map(\.id), [peas.id])
        let review = try SavedDinnerReview(recipe: dinner, action: .groceries([peas.id]), workspace: data, access: access(),
                                           phase: .draft, at: now, shopping: plan)
        var changed = data
        try changed.saveFavoriteTemplate(MealTemplate(title: "Bread"), replacing: favorite)
        XCTAssertThrowsError(try review.apply(to: &changed, access: access(), phase: .draft, at: now, pantryBasis: basis))
        XCTAssertTrue(changed.shops[1].lines.isEmpty)
        XCTAssertThrowsError(try review.apply(to: &data, access: access(), phase: .draft, at: now))
        for _ in 0..<2 {
            try review.apply(to: &data, access: access(), phase: .draft, at: now, pantryBasis: basis)
        }
        XCTAssertEqual(data.shops[0], previous)
        XCTAssertTrue(data.shops[1].mealOccurrences.isEmpty)
        XCTAssertEqual(data.shops[1].lines.map(\.name), ["Peas"])
        XCTAssertEqual(data.shops[1].contributions.first?.quantity?.amount, try Rational(1, 4))
        try data.validate()
    }

    func testRetainedPaidTemplatesAndAcceptedDinnersCannotBePlannedAfterDowngrade() throws {
        let freeRecipe = MealTemplate(title: "My Free dinner", ingredients: [peas])
        let acceptedID = UUID()
        var templates = workspace
        templates.mealTemplates = [freeRecipe, MealTemplate(title: "Dinner 2"), MealTemplate(title: "Dinner 3"), recipe]
        var library = workspace
        for template in templates.mealTemplates.prefix(3) {
            try library.dinnerPlanning.accept(.init(id: UUID(), template: template, acceptedAt: now), access: access(), at: now)
        }
        try library.dinnerPlanning.accept(.init(id: acceptedID, template: recipe, acceptedAt: now), access: access(paid: true), at: now)
        let match = try match()
        for (initial, expectedAcceptedID) in [(templates, nil), (library, Optional(acceptedID))] {
            func prepare(paid: Bool, catalog: [MealTemplate]? = nil) throws -> TonightDinnerSelection {
                try TonightDinnerSelection.prepare(match: match, destination: shop, createsPickup: false,
                    workspace: initial, access: access(paid: paid), phase: .draft, now: now, catalog: catalog)
            }
            XCTAssertThrowsError(try prepare(paid: false)) { XCTAssertEqual($0 as? DinnerPlanningError, .paidAccessRequired) }
            // A caller cannot re-label a retained source as a bundled dinner.
            XCTAssertThrowsError(try prepare(paid: false, catalog: [recipe]))
            var data = initial
            let preview = try prepare(paid: true)
            guard case .choose(let planned) = preview.preview.proposal.changes.first else { return XCTFail("Missing plan") }
            XCTAssertEqual(planned.acceptedDinnerID, expectedAcceptedID)
            XCTAssertEqual(preview.preview.proposal.tool, expectedAcceptedID == nil ? .manual : .reusableDinner)
            XCTAssertThrowsError(try preview.apply(to: &data, access: access(), phase: .draft, now: now)) {
                XCTAssertEqual($0 as? DinnerPlanningError, .paidAccessRequired)
            }
            XCTAssertEqual(data, initial)
            try preview.apply(to: &data, access: access(paid: true), phase: .draft, now: now)
            XCTAssertEqual(data.shops[0].mealOccurrences.count, 1)
            try data.validate()
        }
        try library.selectDinnerFavorite(.accepted(library.dinnerPlanning.acceptedDinners[3]), replacing: library.dinnerFavorites[0], access: access(), at: now)
        let freePreview = try TonightDinnerSelection.prepare(match: match, destination: shop, createsPickup: false,
            workspace: library, access: access(), phase: .draft, now: now)
        try freePreview.apply(to: &library, access: access(), phase: .draft, now: now)
        XCTAssertEqual(library.shops[0].mealOccurrences.count, 1)
    }

}
