import XCTest
@testable import CoreDomain

final class SavedDinnerReviewTests: XCTestCase {
    private let workspaceID = UUID()
    private let shop = ShoppingLedger(title: "Dinner groceries")
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let recipe = MealTemplate(title: "Lemon chickpeas", servings: try! Rational(2), ingredients: [
        MealIngredient(name: "Lemon", quantity: Quantity(amount: .one, unit: .count, originalLiteral: "1 lemon")),
        MealIngredient(name: "Chickpeas", quantity: nil, checkedWithoutAmount: true)
    ])
    private var workspace: LedgerWorkspace { LedgerWorkspace(shops: [shop], mealTemplates: [recipe], selectedShopID: shop.id) }
    private var access: DinnerAccessContext {
        DinnerAccessContext(scope: .local(workspaceID: workspaceID), actorID: "adult", receiptOwner: String(repeating: "a", count: 64), shopID: shop.id, assignedShopperID: "adult",
            canPlan: true, canReadBudget: false, hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(120))
    }
    func testScopedDinnerAndGroceriesKeepTheActiveListAndResolveOnlyTheSavedContribution() throws {
        let rice = MealIngredient(name: "Rice", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"))
        let recipe = MealTemplate(title: "Rice bowls", ingredients: [rice])
        let other = ShoppingLedger(title: shop.title)
        for action: SavedDinnerReview.Action in [.groceries([rice.id]), .planTonight] {
            var data = LedgerWorkspace(shops: [other, shop], mealTemplates: [recipe], selectedShopID: other.id)
            let two = Quantity(amount: try Rational(2), unit: .cup, originalLiteral: "2 cups")
            let lineID = try data.shops[1].addManualLine(name: "Rice", quantity: two)
            let initial = data
            let review = try SavedDinnerReview(recipe: recipe, action: action, workspace: data, access: access, phase: .draft, at: now)
            XCTAssertEqual(data, initial)
            var missing = data
            missing.shops.removeLast()
            XCTAssertThrowsError(try review.apply(to: &missing, access: access, phase: .draft, at: now))
            try review.apply(to: &data, access: access, phase: .draft, at: now)
            let saved = data
            try review.apply(to: &data, access: access, phase: .draft, at: now)
            XCTAssertEqual(data, saved)
            data = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
            XCTAssertEqual(data.selectedShopID, other.id)
            XCTAssertEqual(data.shops[0], other)
            func current(_ actor: String = "adult") -> LedgerWorkspace.DinnerGroceryDetail? {
                data.dinnerGroceryDetail(shopID: shop.id, receiptID: review.id, ingredientID: rice.id, workspaceID: workspaceID, actor: actor, owner: access.receiptOwner)
            }
            XCTAssertNil(current("other"))
            XCTAssertEqual(current()?.line?.id, lineID)
            XCTAssertEqual(current()?.saved.added?.amount, .one)
            XCTAssertEqual(current()?.total?.amount, try Rational(3))
            let source = try XCTUnwrap(current()?.contribution)
            try data.shops[1].removeContribution(contributionID: source.id)
            XCTAssertNil(current()?.contribution)
            XCTAssertEqual(current()?.saved.added?.amount, .one)
            XCTAssertEqual(current()?.total?.amount, two.amount)
            try data.shops[1].trash(lineID: lineID)
            XCTAssertNil(current()?.line)
            XCTAssertEqual(current()?.saved.added?.amount, .one)
        }
    }

    func testLiveDinnerContributionFollowsAnExplicitLinkWithinItsOriginalList() throws {
        var data = workspace
        let ingredient = recipe.ingredients[0]
        let amount = try XCTUnwrap(ingredient.quantity)
        let review = try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data, access: access, phase: .draft, at: now)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        let addition = try XCTUnwrap(review.receipt.changes.first?.contributionID)
        let existing = try data.shops[0].addManualLine(name: ingredient.name, quantity: amount)
        let supply = try XCTUnwrap(data.shops[0].contributions(forLineID: existing).first)
        try data.shops[0].linkContribution(contributionID: addition, within: supply.id, quantity: amount)
        let detail = try XCTUnwrap(data.dinnerGroceryDetail(shopID: shop.id, receiptID: review.id,
            ingredientID: ingredient.id, workspaceID: workspaceID, actor: "adult", owner: access.receiptOwner))
        XCTAssertEqual(detail.line?.id, existing)
        XCTAssertNotEqual(detail.saved.lineID, existing)
        XCTAssertEqual(detail.contribution?.id, addition)
        XCTAssertEqual(detail.total?.amount, .one)
    }

    func testReceiptsWithoutStoredLinksUseAnExactMealProposalOrHistoricalFacts() throws {
        for action: SavedDinnerReview.Action in [.groceries([recipe.ingredients[0].id]), .planTonight] {
            var data = workspace
            let review = try SavedDinnerReview(recipe: recipe, action: action, workspace: data, access: access, phase: .draft, at: now)
            try review.apply(to: &data, access: access, phase: .draft, at: now)
            var document = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
            var shops = try XCTUnwrap(document["shops"] as? [[String: Any]])
            var revisions = try XCTUnwrap(shops[0]["revisions"] as? [[String: Any]])
            let index = try XCTUnwrap(revisions.indices.last)
            var receipt = try XCTUnwrap(revisions[index]["savedDinnerReceipt"] as? [String: Any])
            var changes = try XCTUnwrap(receipt["changes"] as? [[String: Any]])
            for row in changes.indices {
                changes[row].removeValue(forKey: "lineID")
                changes[row].removeValue(forKey: "contributionID")
            }
            receipt["changes"] = changes
            revisions[index]["savedDinnerReceipt"] = receipt
            shops[0]["revisions"] = revisions
            document["shops"] = shops
            let old = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONSerialization.data(withJSONObject: document))
            try old.validate()
            let detail = try XCTUnwrap(old.dinnerGroceryDetail(shopID: shop.id, receiptID: review.id,
                ingredientID: recipe.ingredients[0].id, workspaceID: workspaceID, actor: "adult", owner: access.receiptOwner))
            XCTAssertEqual(detail.saved.added?.amount, .one)
            XCTAssertEqual(detail.contribution != nil, review.plansDinner)
            XCTAssertEqual(detail.line != nil, review.plansDinner)
        }
    }

    func testProposedNewListCommitsOnlyWithTheDinnerAndKeepsExistingSelection() throws {
        let active = ShoppingLedger(title: shop.title)
        for activeList in [Optional(active), nil] {
            var data = LedgerWorkspace(shops: [activeList].compactMap { $0 }, mealTemplates: [recipe], selectedShopID: activeList?.id)
            let review = try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data, access: access,
                                               phase: .draft, at: now, newList: shop)
            XCTAssertFalse(data.shops.contains { $0.id == shop.id })
            let original = data
            XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .frozen, at: now))
            XCTAssertEqual(original, data)
            try review.apply(to: &data, access: access, phase: .draft, at: now)
            XCTAssertEqual(data.selectedShopID, activeList?.id ?? shop.id)
            XCTAssertEqual(data.shops.last?.mealOccurrences.count, 1)
            try data.validate()
        }
    }

    func testOneLemonOnlyIsAnIdempotentShoppingEditAndDoesNotChangeChosenDemand() throws {
        var data = workspace
        _ = try data.shops[0].chooseMeal(recipe, at: now)
        let supply = try data.shops[0].addManualLine(name: "Lemon", quantity: recipe.ingredients[0].quantity)
        let contribution = try XCTUnwrap(data.shops[0].contributions(forLineID: supply).first)
        _ = try data.shops[0].addProtectedNeed(name: "Lemon", quantity: recipe.ingredients[0].quantity, purpose: "Lunch", within: contribution.id)
        let original = data.shops[0]
        XCTAssertEqual(original.allocations.count, 1)
        let review = try SavedDinnerReview(recipe: recipe, action: .groceries([recipe.ingredients[0].id]), workspace: data,
                                           access: access, phase: .draft, at: now)
        XCTAssertEqual(review.destinationTitle, "Dinner groceries")
        XCTAssertEqual(review.ingredients.map(\.name), ["Lemon"])
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data.shops[0].mealOccurrences, original.mealOccurrences)
        XCTAssertEqual(data.shops[0].allocations, original.allocations)
        XCTAssertEqual(Array(data.shops[0].contributions.dropLast()), original.contributions)
        XCTAssertEqual(data.shops[0].contributions.last?.source, .manual)
        XCTAssertEqual(data.shops[0].contributions.last?.quantity, recipe.ingredients[0].quantity)
        let saved = data
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data, saved)
        try data.validate()
    }
    func testPlanTomorrowThenMoveToTonightForTwoKeepsTemplateAndGroceryFactsAcrossRestore() throws {
        var template = recipe
        template.servings = try Rational(4)
        var data = LedgerWorkspace(shops: [shop], mealTemplates: [template], selectedShopID: shop.id)
        let zone = shop.basis.timeZoneIdentifier
        let today = try MealDay(date: now, timeZoneIdentifier: zone)
        let tomorrow = try MealDay(date: now.addingTimeInterval(86400), timeZoneIdentifier: zone)
        let initial = try SavedDinnerReview(recipe: template, action: .plan(day: tomorrow, servings: template.servings),
            workspace: data, access: access, phase: .draft, at: now)
        try initial.apply(to: &data, access: access, phase: .draft, at: now)
        let original = try XCTUnwrap(data.shops[0].mealOccurrences.first)
        XCTAssertEqual(original.scheduledDay, tomorrow)
        let sources = data.shops[0].contributions
        let adjustment = DinnerAdjustment(occurrenceID: original.id, servings: try Rational(2),
            groups: original.servingGroups, quantities: [], scheduledDay: today)
        let preview = try DinnerPlanningEngine.preview(changes: [.adjust(adjustment)], tool: .manual,
            ledger: data.shops[0], state: data.dinnerPlanning, access: access, phase: .draft, at: now)
        XCTAssertEqual(preview.unchangedGroceriesForScheduleEdit(in: data, workspaceID: workspaceID)?.id, original.id)
        XCTAssertNil(preview.unchangedGroceriesForScheduleEdit(in: data, workspaceID: UUID()))
        var stale = data
        _ = try stale.shops[0].addManualLine(name: "Coffee", quantity: nil)
        XCTAssertNil(preview.unchangedGroceriesForScheduleEdit(in: stale, workspaceID: workspaceID))
        let changed = DinnerAdjustment(occurrenceID: original.id, servings: try Rational(2), groups: [],
            quantities: [.init(contributionID: original.ingredientContributionIDs[0],
                quantity: .init(amount: try Rational(3), unit: .count, originalLiteral: "3"))], scheduledDay: today)
        let foodPreview = try DinnerPlanningEngine.preview(changes: [.adjust(changed)], tool: .manual, ledger: data.shops[0],
            state: data.dinnerPlanning, access: access, phase: .draft, at: now)
        XCTAssertNil(foodPreview.unchangedGroceriesForScheduleEdit(in: data, workspaceID: workspaceID))
        XCTAssertTrue(foodPreview.reviewsGuestPurchases)
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &data.shops[0], state: &data.dinnerPlanning,
            access: access, phase: .draft, at: now)
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(restored.mealTemplates, [template])
        XCTAssertEqual(restored.shops[0].mealOccurrences.count, 1)
        let planned = try XCTUnwrap(restored.shops[0].mealOccurrences.first)
        XCTAssertEqual(planned.id, original.id)
        XCTAssertEqual(planned.servings, try Rational(2))
        XCTAssertEqual(planned.scheduledDay, today)
        XCTAssertEqual(restored.shops[0].contributions, sources)
        XCTAssertEqual(restored.shops[0].contributions.last?.checkedWithoutAmount, true)
    }

    func testReviewedPlanYieldDoesNotChangeTheRecipeOrImplyScaledGroceries() throws {
        var data = workspace
        let tomorrow = try MealDay(date: now.addingTimeInterval(86400), timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        let review = try SavedDinnerReview(recipe: recipe, action: .plan(day: tomorrow, servings: try Rational(4)),
            workspace: data, access: access, phase: .draft, at: now)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data.shops[0].mealOccurrences.first?.servings, try Rational(4))
        XCTAssertEqual(data.mealTemplates, [recipe])
        XCTAssertEqual(data.shops[0].contributions.map(\.quantity), recipe.ingredients.map(\.quantity))
        XCTAssertEqual(data.shops[0].mealOccurrences.first?.scheduledDay, tomorrow)
        try data.validate()
    }

    func testWholeDinnerKeepsBothIngredientsServingsAndDay() throws {
        var data = workspace
        let review = try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data, access: access, phase: .draft, at: now)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        let meal = try XCTUnwrap(data.shops[0].mealOccurrences.first)
        XCTAssertEqual(meal.title, recipe.title)
        XCTAssertEqual(meal.servings, recipe.servings)
        XCTAssertEqual(meal.templateID, recipe.id)
        XCTAssertEqual(meal.scheduledDay, try MealDay(date: now, timeZoneIdentifier: shop.basis.timeZoneIdentifier))
        XCTAssertEqual(meal.ingredientContributionIDs.count, 2)
        XCTAssertTrue(review.isApplied(in: data))
        let saved = data
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data, saved)
    }
    func testStaleMealPickupAndClosedBasketCannotAddGroceries() throws {
        let review = try SavedDinnerReview(recipe: recipe, action: .groceries([recipe.ingredients[0].id]), workspace: workspace,
                                           access: access, phase: .draft, at: now)
        var data = workspace
        data.mealTemplates[0].revision += 1
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .draft, at: now))
        data = workspace
        _ = try data.shops[0].addManualLine(name: "Tea", quantity: nil)
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .draft, at: now))
        data = workspace
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .reportedPlaced, at: now))
        data.selectedShopID = nil
        XCTAssertThrowsError(try review.apply(to: &data, access: access, phase: .draft, at: now))
        XCTAssertTrue(data.shops[0].lines.isEmpty)
    }
    func testChangedActorOrWorkspaceCannotApplyReviewedGroceriesOrReplayAReceipt() throws {
        var data = workspace
        let review = try SavedDinnerReview(recipe: recipe, action: .groceries([recipe.ingredients[0].id]), workspace: data,
                                           access: access, phase: .draft, at: now)
        let changed = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "other", receiptOwner: String(repeating: "a", count: 64), shopID: shop.id, assignedShopperID: "other",
            canPlan: true, canReadBudget: false, hasPaidTools: true, roleRevision: 1, verifiedAt: now, validUntil: now.addingTimeInterval(120))
        XCTAssertThrowsError(try review.apply(to: &data, access: changed, phase: .draft, at: now))
        XCTAssertTrue(data.shops[0].lines.isEmpty)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        let saved = data
        XCTAssertThrowsError(try review.apply(to: &data, access: changed, phase: .draft, at: now))
        XCTAssertEqual(data, saved)
    }

    func testNoSelectionUnknownIDAndNonFreeRecipeRequireReview() throws {
        for ids in [Set<UUID>(), [UUID()]] {
            XCTAssertThrowsError(try SavedDinnerReview(recipe: recipe, action: .groceries(ids), workspace: workspace,
                                                       access: access, phase: .draft, at: now))
        }
        var data = workspace
        for title in ["Dinner 1", "Dinner 2", "Dinner 3"] {
            data.mealTemplates.insert(MealTemplate(title: title), at: 0)
        }
        XCTAssertThrowsError(try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data,
                                                   access: access, phase: .draft, at: now))
    }
}

extension SavedDinnerReviewTests {
    func testTwoNightsPlusManualItemRestoreReplayAndRemoveOneNight() throws {
        let cilantro = MealIngredient(name: "Cilantro", quantity: .init(amount: .one, unit: .count, originalLiteral: "1 bunch"))
        let wine = MealIngredient(name: "Wine", quantity: .init(amount: .one, unit: .count, originalLiteral: "1 bottle"), notes: "Wine pairing")
        let tacos = MealTemplate(title: "Tacos", ingredients: [cilantro, wine])
        var data = LedgerWorkspace(shops: [shop], mealTemplates: [tacos], selectedShopID: shop.id)
        let manual = try data.shops[0].addManualLine(name: cilantro.name, quantity: cilantro.quantity)
        let restricted = try data.shops[0].addManualLine(name: cilantro.name, quantity: cilantro.quantity, exclusions: ["different requirement"])
        let mass = try data.shops[0].addManualLine(name: cilantro.name,
            quantity: .init(amount: .one, unit: .gram, originalLiteral: "1 g"))
        let box = try data.shops[0].addManualLine(name: cilantro.name,
            quantity: .init(amount: .one, unit: .count, originalLiteral: "1 box"))
        func review(_ date: Date) throws -> SavedDinnerReview {
            try SavedDinnerReview(recipe: tacos,
                action: .plan(day: MealDay(date: date, timeZoneIdentifier: shop.basis.timeZoneIdentifier), servings: .one),
                workspace: data, access: access, phase: .draft, at: now)
        }
        let first = try review(now)
        XCTAssertEqual(first.receipt.changes.map(\.name), [cilantro.name])
        XCTAssertEqual(first.receipt.changes.first?.before?.amount, .one)
        try first.apply(to: &data, access: access, phase: .draft, at: now)
        let second = try review(now.addingTimeInterval(86400))
        XCTAssertEqual(second.receipt.changes.first?.before?.amount, try Rational(2))
        XCTAssertEqual(second.receipt.changes.first?.after?.amount, try Rational(3))
        try second.apply(to: &data, access: access, phase: .draft, at: now)
        data = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(data.shops[0].revisions.last?.savedDinnerReceipt, second.receipt)
        try second.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(try data.shops[0].quantity(forLineID: manual)?.amount, try Rational(3))
        try data.shops[0].removeMeal(occurrenceID: XCTUnwrap(first.occurrenceID), at: now)
        XCTAssertEqual(try data.shops[0].quantity(forLineID: manual)?.amount, try Rational(2))
        XCTAssertEqual(try data.shops[0].quantity(forLineID: restricted)?.amount, .one)
        XCTAssertEqual(try data.shops[0].quantity(forLineID: mass)?.unit, .gram)
        XCTAssertEqual(try data.shops[0].quantity(forLineID: box)?.amount, .one)
        XCTAssertFalse(data.shops[0].lines.contains { $0.name == wine.name })
        XCTAssertEqual(data.mealTemplates, [tacos])
        try data.validate()
    }

    func testReviewedOptionalChoiceAppliesToOneOccurrenceAndCanBeRememberedWithoutEditingSource() throws {
        let oil = MealIngredient(name: "Aceite", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1"))
        let wine = MealIngredient(name: "Vino (opcional)", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        let bread = MealIngredient(name: "Pan", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        var dinner = MealTemplate(title: "Cena", ingredients: [oil, wine, bread])
        dinner.recipeSteps = [.init("Agregar pan", ingredientIndices: [2])]
        var data = LedgerWorkspace(shops: [shop], mealTemplates: [dinner], selectedShopID: shop.id)
        XCTAssertTrue(wine.suggestedShoppingExtra)
        let review = try SavedDinnerReview(recipe: dinner, action: .planTonight, workspace: data,
            access: access, phase: .draft, at: now, omittedIngredientIDs: [bread.id], rememberChoices: true)
        try review.apply(to: &data, access: access, phase: .draft, at: now)
        let latest = try XCTUnwrap(data.shops[0].revisions.last?.savedDinnerReceipt)
        XCTAssertEqual(latest.rememberedOmissions, [bread.id])
        XCTAssertEqual(latest.changes.map(\.name), [oil.name, wine.name])
        XCTAssertEqual(data.shops[0].mealOccurrences.first?.recipeSteps?.first?.ingredientIndices, [])
        XCTAssertEqual(data.mealTemplates, [dinner])
        let planOnly = try SavedDinnerReview(recipe: dinner, action: .planTonight, workspace: data, access: access,
            phase: .draft, at: now, omittedIngredientIDs: Set(dinner.ingredients.map(\.id)))
        try planOnly.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertTrue(planOnly.receipt.changes.isEmpty)
        XCTAssertEqual(data.shops[0].mealOccurrences.last?.ingredientContributionIDs, [])
        try data.validate()
    }

    func testTomorrowReviewMatchesStoredGroceriesAndStepLinksAfterAnUncommittedShoppingDetour() throws {
        let four = try Rational(4)
        let tortillas = MealIngredient(name: "Tortillas", quantity: .init(amount: four, unit: .count, originalLiteral: "4"))
        let beans = MealIngredient(name: "Frijoles", quantity: nil, checkedWithoutAmount: true)
        let dinner = MealTemplate(title: "Tacos", servings: try Rational(2), ingredients: [tortillas, beans],
                                  recipeSteps: [.init("Preparar", ingredientIndices: [0, 1])])
        let tomorrow = try MealDay(date: now.addingTimeInterval(86_400), timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        let choices: [Set<UUID>] = [[], [tortillas.id], [tortillas.id, beans.id]]
        for omitted in choices {
            var data = LedgerWorkspace(shops: [shop], mealTemplates: [dinner], selectedShopID: shop.id)
            let originalLine = try data.shops[0].addManualLine(name: tortillas.name, quantity: tortillas.quantity, at: now)
            let original = data
            func plan() throws -> SavedDinnerReview {
                try SavedDinnerReview(recipe: dinner, action: .plan(day: tomorrow, servings: four), workspace: data,
                    access: access, phase: .draft, at: now, omittedIngredientIDs: omitted, rememberChoices: true)
            }
            let first = try plan()
            let groceries = try SavedDinnerReview(recipe: dinner, action: .groceries([tortillas.id]), workspace: data,
                                                  access: access, phase: .draft, at: now)
            XCTAssertNil(groceries.plannedDay)
            XCTAssertNil(groceries.occurrenceID)
            var shoppingOnly = original
            try groceries.apply(to: &shoppingOnly, access: access, phase: .draft, at: now)
            XCTAssertTrue(shoppingOnly.shops[0].mealOccurrences.isEmpty)
            XCTAssertEqual(shoppingOnly.dinnerPlanning, original.dinnerPlanning)
            XCTAssertEqual(try shoppingOnly.shops[0].quantity(forLineID: originalLine)?.amount, try Rational(8))

            let reviewed = try plan()
            XCTAssertEqual(data, original)
            XCTAssertNotEqual(first.id, reviewed.id)
            let included = dinner.ingredients.filter { !omitted.contains($0.id) }
            XCTAssertEqual(reviewed.receipt.changes.map(\.id), included.map(\.id))
            XCTAssertEqual(first.receipt.changes.map(\.id), reviewed.receipt.changes.map(\.id))
            XCTAssertEqual(Set(try XCTUnwrap(reviewed.receipt.rememberedOmissions)), omitted)
            if !omitted.contains(tortillas.id) {
                let row = try XCTUnwrap(reviewed.receipt.changes.first)
                XCTAssertEqual(row.lineID, originalLine)
                XCTAssertEqual(row.before?.amount, four)
                XCTAssertEqual(row.added?.amount, four)
                XCTAssertEqual(row.after?.amount, try Rational(8))
            }
            try reviewed.apply(to: &data, access: access, phase: .draft, at: now)
            let saved = data
            try reviewed.apply(to: &data, access: access, phase: .draft, at: now)
            XCTAssertEqual(data, saved)
            let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
            try restored.validate()
            XCTAssertEqual(restored.mealTemplates, [dinner])
            let ledger = restored.shops[0]
            XCTAssertEqual(ledger.revisions.last?.savedDinnerReceipt, reviewed.receipt)
            XCTAssertEqual(ledger.mealOccurrences.count, 1)
            let meal = try XCTUnwrap(ledger.mealOccurrences.first)
            XCTAssertEqual(meal.scheduledDay, tomorrow)
            XCTAssertEqual(meal.servings, four)
            XCTAssertEqual(meal.recipeSteps?.first?.ingredientIndices, Array(included.indices))
            XCTAssertEqual(meal.ingredientContributionIDs, reviewed.receipt.changes.compactMap(\.contributionID))
            XCTAssertEqual(ledger.lines.count, omitted.contains(beans.id) ? 1 : 2)
            let expected = try Rational(omitted.contains(tortillas.id) ? 4 : 8)
            XCTAssertEqual(try ledger.quantity(forLineID: originalLine)?.amount, expected)
            if !omitted.contains(beans.id) {
                XCTAssertNil(reviewed.receipt.changes.last?.added)
                XCTAssertEqual(ledger.contributions.last?.checkedWithoutAmount, true)
            }
        }
    }

    func testRemovingOneMergedDinnerPreservesManualSupplyLunchAndOtherDinnerAfterRestore() throws {
        var data = workspace
        let lemon = recipe.ingredients[0]
        let manual = try data.shops[0].addManualLine(name: lemon.name, quantity: lemon.quantity, at: now)
        let supply = try XCTUnwrap(data.shops[0].contributions(forLineID: manual).first)
        func plan() throws -> SavedDinnerReview {
            try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data, access: access,
                                  phase: .draft, at: now, omittedIngredientIDs: [recipe.ingredients[1].id])
        }
        let first = try plan()
        try first.apply(to: &data, access: access, phase: .draft, at: now)
        let second = try plan()
        try second.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(second.receipt.changes.first?.lineID, manual)
        let remaining = try XCTUnwrap(second.receipt.changes.first?.contributionID)
        let lunch = try data.shops[0].addProtectedNeed(name: lemon.name, quantity: lemon.quantity, purpose: "Lunch",
                                                       within: supply.id, at: now)
        let holds = data.shops[0].allocations
        XCTAssertEqual(holds.count, 1)
        XCTAssertEqual(try data.shops[0].quantity(forLineID: manual)?.amount, try Rational(3))
        try data.shops[0].removeMeal(occurrenceID: XCTUnwrap(first.occurrenceID), at: now)
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        try restored.validate()
        let ledger = restored.shops[0]
        XCTAssertEqual(ledger.allocations, holds)
        XCTAssertEqual(Set(ledger.contributions(forLineID: manual).filter { $0.removedAt == nil }.map(\.id)),
                       Set([supply.id, lunch, remaining]))
        XCTAssertEqual(try ledger.quantity(forLineID: manual)?.amount, try Rational(2))
    }

    func testPlanWithoutGroceriesCreatesOnlyTheReviewedListAndRejectsAChangedSelection() throws {
        let active = ShoppingLedger(title: "Active")
        var data = LedgerWorkspace(shops: [active], mealTemplates: [recipe], selectedShopID: active.id)
        let plan = try SavedDinnerReview(recipe: recipe, action: .planTonight, workspace: data, access: access,
            phase: .draft, at: now, omittedIngredientIDs: Set(recipe.ingredients.map(\.id)), newList: shop)
        XCTAssertTrue(plan.receipt.changes.isEmpty)
        XCTAssertEqual(data.shops, [active])
        var changed = data
        changed.selectedShopID = nil
        XCTAssertThrowsError(try plan.apply(to: &changed, access: access, phase: .draft, at: now))
        XCTAssertEqual(changed.shops, [active])
        try plan.apply(to: &data, access: access, phase: .draft, at: now)
        XCTAssertEqual(data.selectedShopID, active.id)
        XCTAssertEqual(data.shops.map(\.id), [active.id, shop.id])
        XCTAssertEqual(data.shops.first, active)
        XCTAssertTrue(data.shops[1].lines.isEmpty)
        XCTAssertTrue(data.shops[1].contributions.isEmpty)
        XCTAssertEqual(data.shops[1].mealOccurrences.count, 1)
        try data.validate()
    }

    func testReviewedStepPortionsPreserveExactTotalsAcrossResizingAndCommaInput() throws {
        let total = try ListQuantityParser.numericAmount("4,0")
        let byStep = [0: try ListQuantityParser.numericAmount("3"), 1: try ListQuantityParser.numericAmount("1")]
        var amounts = CookingStepAmounts(recipeServings: total, cookingServings: try Rational(2), allocations: [
            .init(ingredient: 0, originalAmount: total, unit: .tablespoons, byStep: byStep)
        ])
        try amounts.validate(stepCount: 2, ingredientCount: 1)
        XCTAssertEqual(try amounts.scaled(byStep[0]!), try ListQuantityParser.numericAmount("1,5"))
        XCTAssertEqual(try amounts.scaled(byStep[1]!), try ListQuantityParser.numericAmount("1/2"))
        for servings in [total, try Rational(1), try Rational(6), try Rational(2)] {
            amounts.cookingServings = servings
            let sum = try byStep.values.reduce(Rational.zero) { try $0.adding(amounts.scaled($1)) }
            XCTAssertEqual(sum, try amounts.scaled(total))
        }
        let invalid = CookingStepAmounts(recipeServings: total, cookingServings: .one, allocations: [
            .init(ingredient: 0, originalAmount: total, unit: .tablespoons, byStep: [0: .one])
        ])
        XCTAssertThrowsError(try invalid.validate(stepCount: 2, ingredientCount: 1))
        XCTAssertThrowsError(try amounts.validate(stepCount: 1, ingredientCount: 1))
    }
}
