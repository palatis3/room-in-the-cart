import XCTest
@testable import CoreDomain

final class RecipeShoppingPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let origin = UUID()
    private let basis = LedgerCanonicalPackStockEvidence.Basis(originID: UUID(), inventoryRevision: 2, sourceHeads: [])
    private let shop = ShoppingLedger(title: "Market", basis: ShopBasis(currency: .usd))
    private var access: DinnerAccessContext {
        DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "adult", receiptOwner: String(repeating: "a", count: 64),
            shopID: shop.id, assignedShopperID: "adult", canPlan: true, canReadBudget: true, hasPaidTools: false,
            roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
    }

    private func count(_ n: Int64, label: String? = nil) throws -> Quantity {
        Quantity(amount: try Rational(n), unit: .count, originalLiteral: label ?? String(n))
    }

    func testImportScalesCreditsStockOnceRoundsPacksAndAddsOnlyMissingAmounts() throws {
        let stockID = UUID(), onionID = UUID()
        let a = MealIngredient(name: "Wraps", quantity: try count(2))
        let b = MealIngredient(name: "Wraps", quantity: try count(2))
        let onion = MealIngredient(name: "Onion", quantity: try count(1))
        let lime = MealIngredient(name: "Lime", quantity: try count(1))
        let garnish = MealIngredient(name: "Mint", quantity: try count(2))
        let evidence = try RecipeSourceEvidence(captureID: UUID(), originalText: "Wraps\nServes 2\n2 wraps\n2 wraps", kind: .pasted)
        let original = MealTemplate(title: "Wraps", servings: try Rational(2), ingredients: [a, b, onion, lime, garnish],
                                    sourceEvidence: evidence)
        let scaled = try RecipeShoppingPlan.portions(original, servings: Rational(4), skipping: [garnish.id])
        XCTAssertEqual(scaled.sourceEvidence, evidence)
        XCTAssertEqual(original.ingredients.count, 5)
        XCTAssertEqual(scaled.ingredients.count, 4)
        let match = try PantryMealMatcher.review(recipe: scaled, reviewedFoods: [a.id: stockID, b.id: stockID, onion.id: onionID],
            globallyFreeLots: [
                ConfirmedStockLot(id: UUID(), foodID: stockID, name: "Wraps", usable: try count(3), confirmedAt: now),
                ConfirmedStockLot(id: UUID(), foodID: onionID, name: "Onion", usable: try count(2), confirmedAt: now)
            ], unresolvedFoods: [], profile: nil)
        let plan = try RecipeShoppingPlan(original: original, saved: false, match: match, skipping: [garnish.id], basis: basis)
        XCTAssertTrue(plan.unresolved.isEmpty)
        XCTAssertEqual(plan.missing.map(\.id), [a.id, b.id, lime.id])
        let total = try plan.missing.filter { $0.name == "Wraps" }.reduce(Rational.zero) { try $0.adding(XCTUnwrap($1.quantity).amount) }
        XCTAssertEqual(total, try Rational(5))
        let offer = PackOffer(id: "wraps", label: "Three wraps", usableQuantity: try count(3), price: Money(minorUnits: 199))
        let price = try TonightPurchaseEstimate.ReviewedPack(offer: offer, source: "Shelf", date: now)
        var data = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let estimate = try TonightPurchaseEstimate.estimate(match, workspace: data, workspaceID: origin, shopID: shop.id,
                                                           at: now, reviewedPacks: [stockID: price])
        XCTAssertEqual(estimate.packages.map(\.count), [2])
        XCTAssertEqual(estimate.subtotal?.minorUnits, 398)
        XCTAssertEqual(estimate.omissions.map(\.id), [lime.id])
        XCTAssertFalse(estimate.complete)
        let review = try SavedDinnerReview(recipe: original, action: .groceries(Set(plan.missing.map(\.id))),
                                          workspace: data, access: access, phase: .draft, at: now, shopping: plan)
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .draft, at: now))
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .frozen, at: now, pantryBasis: basis))
        XCTAssertTrue(data.shops[0].lines.isEmpty)
        try review.apply(to: &data, access: access, phase: .draft, at: now, pantryBasis: basis)
        try review.apply(to: &data, access: access, phase: .draft, at: now, pantryBasis: basis)
        XCTAssertTrue(review.isApplied(in: data))
        XCTAssertEqual(data.shops[0].lines.map(\.name), ["Wraps", "Wraps", "Lime"])
        XCTAssertEqual(data.shops[0].contributions.map(\.quantity), plan.missing.map(\.quantity))
        XCTAssertTrue(data.shops[0].mealOccurrences.isEmpty)
        XCTAssertTrue(data.mealTemplates.isEmpty)
        XCTAssertTrue(data.packSelections.isEmpty)
        try data.validate()
    }

    func testUnresolvedStockAndMismatchedSourceCannotBecomeShoppingAmounts() throws {
        let foodID = UUID(), rice = MealIngredient(name: "Rice", quantity: try count(2))
        let original = MealTemplate(title: "Bowl", ingredients: [rice])
        let match = try PantryMealMatcher.review(recipe: original, reviewedFoods: [rice.id: foodID],
                                                  globallyFreeLots: [], unresolvedFoods: [foodID], profile: nil)
        XCTAssertThrowsError(try RecipeShoppingPlan(original: original, saved: false, match: match, basis: nil))
        var changed = original
        changed.ingredients[0].quantity = try count(3)
        XCTAssertThrowsError(try RecipeShoppingPlan(original: changed, saved: false, match: match, basis: basis))
        let plan = try RecipeShoppingPlan(original: original, saved: false, match: match, basis: basis)
        XCTAssertEqual(plan.unresolved, [rice.id])
        XCTAssertTrue(plan.missing.isEmpty)
        let data = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        XCTAssertThrowsError(try SavedDinnerReview(recipe: original, action: .groceries([rice.id]), workspace: data,
                                                   access: access, phase: .draft, at: now, shopping: plan))
        XCTAssertThrowsError(try SavedDinnerReview(recipe: original, action: .planTonight, workspace: data,
                                                   access: access, phase: .draft, at: now, shopping: plan))
    }

    func testUnknownCostAndHandCheckedIngredientDoNotBlockFirstList() throws {
        let rice = MealIngredient(name: "Rice", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"))
        let salt = MealIngredient(name: "Salt", quantity: nil, checkedWithoutAmount: true)
        let original = MealTemplate(title: "Rice", ingredients: [rice, salt])
        let match = try PantryMealMatcher.review(recipe: original, reviewedFoods: [:], globallyFreeLots: [], unresolvedFoods: [], profile: nil)
        let plan = try RecipeShoppingPlan(original: original, saved: false, match: match, basis: nil)
        let projected = LedgerWorkspace(shops: [shop])
        let price = try TonightPurchaseEstimate.estimate(match, workspace: projected, workspaceID: origin, shopID: shop.id, at: now)
        XCTAssertNil(price.subtotal)
        XCTAssertEqual(price.omissions.map(\.reason), [.productMatch, .unmeasured])
        let bag = PackOffer(id: "bag", label: "Rice", usableQuantity: rice.quantity, price: Money(minorUnits: 150))
        let estimate = try TonightPurchaseEstimate.estimate(match, workspace: projected, workspaceID: origin, shopID: shop.id,
            at: now, reviewedPacks: [rice.id: .init(offer: bag, source: "Shelf", date: now)])
        XCTAssertEqual(estimate.subtotal?.minorUnits, 150)
        XCTAssertFalse(estimate.complete)
        var data = LedgerWorkspace()
        let review = try SavedDinnerReview(recipe: original, action: .groceries([rice.id, salt.id]), workspace: data,
                                          access: access, phase: .draft, at: now, newList: shop, shopping: plan)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data.selectedShopID, shop.id)
        XCTAssertEqual(data.shops.first?.contributions.last?.checkedWithoutAmount, true)
        XCTAssertNil(data.shops.first?.contributions.last?.quantity)
        try data.validate()
        var list = try XCTUnwrap(data.shops.first)
        XCTAssertEqual(RecipeShoppingPlan.alreadyListed(original, in: list, access: access), [rice.id])
        let other = DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "other",
            receiptOwner: String(repeating: "b", count: 64), shopID: list.id, assignedShopperID: "other",
            canPlan: true, canReadBudget: true, hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        XCTAssertTrue(RecipeShoppingPlan.alreadyListed(original, in: list, access: other).isEmpty)
        var edited = original
        edited.ingredients[0].quantity = try count(3)
        XCTAssertTrue(RecipeShoppingPlan.alreadyListed(edited, in: list, access: access).isEmpty)
        let lineID = try XCTUnwrap(list.lines.first?.id)
        try list.setChecked(lineID: lineID, checked: true, at: now)
        XCTAssertTrue(RecipeShoppingPlan.alreadyListed(original, in: list, access: access).isEmpty)
    }

    func testNamedMeasuresAndSavedRecipeIdentitySurviveRescaling() throws {
        let bread = MealIngredient(name: "bread", quantity: try count(2, label: "2 slices bread"), originalWording: "2 slices bread")
        let recipe = MealTemplate(title: "Toast", ingredients: [bread])
        let scaled = try RecipeShoppingPlan.portions(recipe, servings: Rational(3))
        XCTAssertEqual(scaled.ingredients[0].reviewedGroceryCountLabel, "6 slices")
        XCTAssertEqual(recipe.ingredients[0].originalWording, "2 slices bread")
        let match = try PantryMealMatcher.review(recipe: scaled, reviewedFoods: [:], globallyFreeLots: [], unresolvedFoods: [], profile: nil)
        var data = LedgerWorkspace(shops: [shop], mealTemplates: [recipe], selectedShopID: shop.id)
        let impostor = try RecipeShoppingPlan(original: recipe, saved: false, match: match, basis: nil)
        XCTAssertThrowsError(try SavedDinnerReview(recipe: recipe, action: .groceries([bread.id]), workspace: data,
                                                   access: access, phase: .draft, at: now, shopping: impostor))
        let saved = try RecipeShoppingPlan(original: recipe, saved: true, match: match, basis: nil)
        let review = try SavedDinnerReview(recipe: recipe, action: .groceries([bread.id]), workspace: data,
                                          access: access, phase: .draft, at: now, shopping: saved)
        var stale = data
        stale.mealTemplates[0].title = "Changed"
        XCTAssertThrowsError(try review.apply(to: &stale, access: access, phase: .draft, at: now))
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data.mealTemplates, [recipe])
        XCTAssertEqual(data.shops[0].contributions.first?.quantity?.originalLiteral, "6 slices")
        try data.validate()
    }
}
