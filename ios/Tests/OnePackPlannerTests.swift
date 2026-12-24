import CoreDomain
import XCTest
@testable import RoomInTheCart

final class OnePackPlannerTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let limit = Money(minorUnits: 200)
    let workspaceID = UUID()
    let shop = ShoppingLedger(title: "Friday", basis: .init(cap: Money(minorUnits: 100), currency: .usd))

    func fixture(beans: Int64, cornAtHome: Rational = .zero, frozen: Bool = false,
                 stew: Bool = false, boundSteps: Bool = false) throws -> OnePackPlanner {
        let recipes = DinnerPatternCatalog.originalLanguagePatterns
        let bowl = boundSteps ? MealTemplate(title: "Bean bowl", servings: recipes[0].servings,
            ingredients: recipes[0].ingredients, recipeSteps: [RecipeStep("Stir together.", ingredientIndices: [0, 1, 2])]) : recipes[0]
        let tacos = recipes[6]
        let corn = bowl.ingredients[2], beansID = bowl.ingredients[1].id
        func lot(_ ingredient: MealIngredient, _ amount: Rational, frozen: Bool = false) -> ConfirmedStockLot {
            .init(id: UUID(), foodID: ingredient.id, name: ingredient.name,
                  usable: .init(amount: amount, unit: ingredient.quantity!.unit, originalLiteral: amount.description),
                  confirmedAt: now, source: frozen ? .freezer : .pantry)
        }
        // This is what remains after all holds, never the physical total.
        var lots = [lot(bowl.ingredients[0], try Rational(2)), lot(tacos.ingredients[2], try Rational(4))]
        if beans > 0 { lots.append(lot(bowl.ingredients[1], try Rational(beans), frozen: frozen)) }
        if cornAtHome > .zero { lots.append(lot(corn, cornAtHome)) }
        let choices = boundSteps ? [bowl] : (stew ? [bowl, tacos, recipes[14]] : [bowl, tacos])
        if stew { lots.append(lot(recipes[14].ingredients[1], .one)) }
        let dishes = try choices.compactMap { recipe -> OnePackPlanner.Dish? in
            var links: [UUID: UUID] = [:]
            for line in recipe.ingredients {
                if line.name == corn.name { links[line.id] = cornAtHome == .zero ? nil : corn.id }
                else if line.name == bowl.ingredients[1].name { links[line.id] = beansID }
                else { links[line.id] = line.id }
            }
            let review = try PantryMealMatcher.review(recipe: recipe, reviewedFoods: links,
                globallyFreeLots: lots, unresolvedFoods: [], profile: nil)
            let gaps = review.ingredients.filter { !$0.covered }
            guard gaps.count == 1, gaps[0].ingredient.name == corn.name else { return nil }
            return .init(review: review, gap: gaps[0], bundled: !boundSteps)
        }
        let key: OnePackPlanner.Key = cornAtHome == .zero ? .absent(corn.name, .volume) : .product(corn.id)
        let workspace = LedgerWorkspace(shops: [shop], mealTemplates: boundSteps ? [bowl] : [], selectedShopID: shop.id)
        return OnePackPlanner(workspace: workspace, workspaceID: workspaceID,
            freeLots: lots, foodEvidence: [:], groups: dishes.isEmpty ? [] : [.init(id: key, name: corn.name, unit: .cup, dishes: dishes)])
    }

    func quote(_ planner: OnePackPlanner, size: Rational = .one, price: Money? = .init(minorUnits: 150),
               offset: TimeInterval = 0) -> [OnePackPlanner.Key: OnePackPlanner.Quote] {
        guard let group = planner.groups.first else { return [:] }
        let offer = PackOffer(id: "shelf", label: "Corn kernels", usableQuantity: .init(amount: size, unit: .cup,
            originalLiteral: size.description), price: price)
        return [group.id: .init(offer: offer, source: "Shelf", observed: now.addingTimeInterval(offset), dishes: group.dishes)]
    }

    func access(paid: Bool) -> DinnerAccessContext {
        .init(scope: .local(workspaceID: workspaceID), actorID: "cook", receiptOwner: String(repeating: "a", count: 64),
              shopID: shop.id, assignedShopperID: "cook", canPlan: true, canReadBudget: false, hasPaidTools: paid,
              roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30))
    }

    func testOneCupOfBeansOpensTwoChoicesButOnlyOneNight() throws {
        for beans in 0...2 {
            let planner = try fixture(beans: Int64(beans))
            let results = planner.ranked(limit: limit, entered: quote(planner), at: now)
            XCTAssertEqual(results.first?.alternatives.count ?? 0, beans == 0 ? 0 : 2)
            XCTAssertEqual(results.first?.nights.count ?? 0, beans)
            if beans == 1 { XCTAssertEqual(results.first?.limiting, ["Cooked beans"]) }
        }
    }

    func testPartialCornCreditIsSpentOnlyOnceAndFrozenBeansDoNotCount() throws {
        let pantry = try fixture(beans: 2, cornAtHome: Rational(1, 4))
        let entered = quote(pantry, size: try Rational(1, 2))
        let result = try XCTUnwrap(pantry.ranked(limit: limit, entered: entered, at: now).first)
        XCTAssertEqual(result.alternatives.count, 2)
        XCTAssertEqual(result.nights.count, 1)
        XCTAssertEqual(result.limiting, ["Corn kernels"])
        let frozen = try fixture(beans: 2, frozen: true)
        XCTAssertEqual(frozen.ranked(limit: limit, entered: quote(frozen), at: now).first?.status, .insufficient)
    }

    func testUnknownStaleFutureAndOtherCurrenciesNeverQualify() throws {
        let planner = try fixture(beans: 2)
        for entered in [[:], quote(planner, price: nil), quote(planner, offset: 1), quote(planner, offset: -86_400),
                        quote(planner, price: .init(minorUnits: 100, currency: .mxn))] {
            XCTAssertEqual(planner.ranked(limit: limit, entered: entered, at: now).first?.status, .unknown)
        }
        XCTAssertEqual(planner.ranked(limit: limit, entered: quote(planner, price: limit), at: now).first?.status, .withinLimit)
        XCTAssertEqual(planner.ranked(limit: limit, entered: quote(planner, price: .init(minorUnits: 201)), at: now).first?.status, .overLimit)
    }

    func testHouseholdSchedulesOnlyFeasibleNightsAndAddsOnePackAtomically() throws {
        let planner = try fixture(beans: 2, stew: true)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        XCTAssertEqual(result.alternatives.count, 3)
        let days = planner.dates(for: result, from: now)
        XCTAssertEqual(days.count, 2)
        func apply(paid: Bool, dates: [MealDay], phase: BasketPhase = .draft) throws -> LedgerWorkspace {
            try planner.applying(result, limit: limit, entered: entered, addPack: true, days: dates,
                                 access: access(paid: paid), phase: phase, now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns)
        }
        XCTAssertThrowsError(try apply(paid: false, dates: days))
        XCTAssertThrowsError(try apply(paid: true, dates: Array(days.reversed())))
        XCTAssertThrowsError(try apply(paid: true, dates: days, phase: .frozen))
        let free = try apply(paid: false, dates: [])
        XCTAssertTrue(free.shops[0].mealOccurrences.isEmpty)
        XCTAssertEqual(free.shops[0].lines.count, 1)
        let saved = try apply(paid: true, dates: days)
        try saved.validate()
        XCTAssertEqual(saved.shops[0].mealOccurrences.compactMap(\.scheduledDay), days)
        XCTAssertEqual(saved.shops[0].lines.count, 1)
        XCTAssertEqual(try saved.shops[0].quantity(forLineID: saved.shops[0].lines[0].id)?.amount, .one)
        XCTAssertTrue(planner.workspace.shops[0].lines.isEmpty)
    }

    func testOnlyTheScheduledPackIsProtectedFromBudgetSuggestions() throws {
        let planner = try fixture(beans: 2)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        let offer = try XCTUnwrap(result.quote?.offer)
        for schedule in [false, true] {
            let days = schedule ? planner.dates(for: result, from: now) : []
            let saved = try planner.applying(result, limit: limit, entered: entered, addPack: true, days: days,
                access: access(paid: schedule), phase: .draft, now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns)
            var restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(saved))
            let destination = restored.shops[0]
            let line = try XCTUnwrap(destination.lines.first)
            XCTAssertEqual(line.notes, offer.label)
            XCTAssertEqual(destination.contributions(forLineID: line.id).first?.source.isProtected, schedule)
            let cost = ListCost(shop: destination, layout: restored.listLayout)
            XCTAssertEqual(cost.rows.first?.estimate, offer.price)
            XCTAssertEqual(cost.rows.first?.usesWholePacks, true)
            XCTAssertEqual(cost.overage, Money(minorUnits: 50))
            XCTAssertEqual(cost.rows.first?.canWait, !schedule)
            XCTAssertEqual(cost.suggestion(flexible: [line.id])?.id, schedule ? nil : line.id)
            let half = try Rational(1, 2)
            try restored.shops[0].pickPart(lineID: line.id, amount: half, expectedRevision: destination.revisionID, at: now)
            let partial = ListCost(shop: restored.shops[0], layout: restored.listLayout)
            XCTAssertEqual(partial.rows.first?.remaining, half)
            XCTAssertNil(partial.rows.first?.estimate)
            XCTAssertEqual(partial.missing, 1)
        }
    }

    func testLaterComparisonCannotSpendTheSameBeansEvenOnAnotherList() throws {
        let planner = try fixture(beans: 1)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        let saved = try planner.applying(result, limit: limit, entered: entered, addPack: true,
            days: planner.dates(for: result, from: now), access: access(paid: true),
            phase: .draft, now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns)
        XCTAssertEqual(saved.ledgerDocumentVersion, 2)
        var restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(saved))
        let other = ShoppingLedger(title: "Saturday", basis: .init(currency: .usd))
        restored.shops.append(other)
        restored.selectedShopID = other.id
        let next = OnePackPlanner(workspace: restored, workspaceID: workspaceID, freeLots: planner.freeLots,
                                  foodEvidence: [:], groups: planner.groups)
        let blocked = try XCTUnwrap(next.ranked(limit: limit, entered: entered, at: now).first)
        XCTAssertTrue(blocked.nights.isEmpty)
        XCTAssertThrowsError(try next.applying(result, limit: limit, entered: entered, addPack: true,
            days: next.dates(for: result, from: now), access: access(paid: true), phase: .draft,
            now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns))
        let first = try XCTUnwrap(restored.shops[0].mealOccurrences.first)
        try restored.shops[0].removeMeal(occurrenceID: first.id, at: now)
        let released = OnePackPlanner(workspace: restored, workspaceID: workspaceID, freeLots: planner.freeLots,
                                      foodEvidence: [:], groups: planner.groups)
        XCTAssertEqual(released.ranked(limit: limit, entered: entered, at: now).first?.nights.count, 1)
    }

    func testReservedAndServedDinnersOccupyDaysAndInvalidateTheOriginalSchedule() throws {
        var planner = try fixture(beans: 2)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        let original = planner.dates(for: result, from: now)
        XCTAssertEqual(original.count, 2)
        func claim(_ day: MealDay, _ state: InventoryReservationState, served: Bool = false, otherShop: Bool = false) -> InventoryReservation {
            var dinner = CookedDinnerReservation(ledgerID: workspaceID, shopID: otherShop ? UUID() : shop.id,
                                                cookID: UUID(), day: day)
            if served { dinner.servedAt = now }
            return InventoryReservation(id: UUID(), originID: workspaceID, revision: 1, foodID: UUID(), lotID: UUID(),
                name: "Soup", amount: .init(amount: .one, unit: .count, originalLiteral: "1"),
                priority: .protected, state: state, cookedDinner: dinner)
        }
        planner.reservations = [claim(original[0], .released), claim(original[1], .active, otherShop: true)]
        XCTAssertEqual(planner.dates(for: result, from: now), original)
        planner.reservations = [claim(original[0], .released, served: true), claim(original[1], .active)]
        let updated = planner.dates(for: result, from: now)
        XCTAssertEqual(updated.count, 2)
        XCTAssertTrue(Set(updated).isDisjoint(with: original))
        XCTAssertThrowsError(try planner.applying(result, limit: limit, entered: entered, addPack: true,
            days: original, access: access(paid: true), phase: .draft,
            now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns))
    }

    @MainActor
    func testScheduledPackPreservesCookingRowsAndUnresolvedDebits() async throws {
        let planner = try fixture(beans: 1, boundSteps: true)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        let recipe = try XCTUnwrap(result.nights.first?.recipe)
        let saved = try planner.applying(result, limit: limit, entered: entered, addPack: true,
            days: planner.dates(for: result, from: now), access: access(paid: true), phase: .draft,
            now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns)
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(saved))
        let destination = restored.shops[0]
        let meal = try XCTUnwrap(destination.mealOccurrences.first)
        let page = try DinnerCookingPage(original: meal, shop: destination, planning: restored.dinnerPlanning)
        XCTAssertEqual(page.ingredients.map(\.name), recipe.ingredients.map(\.name))
        XCTAssertEqual(page.ingredients.map(\.amount), recipe.ingredients.map(\.quantity))
        XCTAssertEqual(page.steps.first?.ingredientIndices, [0, 1, 2])
        XCTAssertEqual(destination.lines.count, 1)
        let pack = try XCTUnwrap(destination.lines.first)
        XCTAssertEqual(try destination.quantity(forLineID: pack.id)?.amount, .one)
        XCTAssertEqual(Set(try destination.checkoutSources().keys), [pack.id])
        XCTAssertEqual(destination.quantityInputsByLine().members.count, 1)

        let ids = CookCompletionDraft.activeIngredientIDs(for: meal, in: destination)
        XCTAssertEqual(ids.count, 3)
        let beans = try XCTUnwrap(destination.contributions.first { $0.productName == "Cooked beans" })
        let parts = ids.map { CookCompletionDraft.Part(contributionID: $0, use: $0 == beans.id ? .untracked : .notUsed) }
        let draft = CookCompletionDraft(inventoryID: workspaceID, inventoryRevision: 1, ledgerID: workspaceID,
            shop: destination, meal: meal, cookedAt: now, servingsMade: meal.servings, parts: parts, leftovers: [])
        let stock = try XCTUnwrap(planner.freeLots.first { $0.foodID == recipe.ingredients[1].id })
        let pantryBeans = InventoryLot(id: stock.id, foodID: stock.foodID, name: stock.name,
            source: .manual(originID: workspaceID, sourceID: stock.id), revision: 1, location: .fridge,
            unit: stock.usable.unit, count: .exact(stock.usable), observationID: UUID(), confirmedAt: now, updatedAt: now)
        let review = try CookCompletion.review(draft, inventoryID: workspaceID, inventoryRevision: 1, ledgerID: workspaceID,
            shop: destination, lots: [pantryBeans], reservations: [], mealClaims: [:], at: now)
        XCTAssertEqual(review.unresolvedUseIDs.count, 1)
        XCTAssertTrue(review.changes.isEmpty)
        var next = OnePackPlanner(workspace: restored, workspaceID: workspaceID, freeLots: planner.freeLots,
                                   foodEvidence: [:], groups: planner.groups)
        next.accountForCook(draft, remainingUnresolved: review.unresolvedUseIDs)
        XCTAssertEqual(next.ranked(limit: limit, entered: entered, at: now).first?.nights.count, 0)
        // The shopper subsequently confirms those beans came from outside this pantry.
        next.accountForCook(draft, remainingUnresolved: [])
        XCTAssertEqual(next.ranked(limit: limit, entered: entered, at: now).first?.nights.count, 1)

        // With an actual measured use, the cooking review deducts that cup.
        var measured = draft
        measured.parts = ids.map { CookCompletionDraft.Part(contributionID: $0, use: $0 == beans.id
            ? .lot(id: pantryBeans.id, revision: 1, amount: beans.quantity) : .notUsed) }
        let deducted = try CookCompletion.review(measured, inventoryID: workspaceID, inventoryRevision: 1, ledgerID: workspaceID,
            shop: destination, lots: [pantryBeans], reservations: [], mealClaims: [:], at: now)
        XCTAssertEqual(deducted.changes.first?.lot.count.quantity?.amount, .zero)
        XCTAssertTrue(deducted.unresolvedUseIDs.isEmpty)
    }

    func testBatchWeekDiningDaysStayOffTheAutomaticSchedule() throws {
        let planner = try fixture(beans: 2)
        let entered = quote(planner)
        let result = try XCTUnwrap(planner.ranked(limit: limit, entered: entered, at: now).first)
        let oldDates = planner.dates(for: result, from: now)
        let start = try MealDay(date: now, timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        var ledger = shop
        var state = DinnerPlanningState()
        let granted = access(paid: true)
        let recipe = AcceptedDinner(id: UUID(), template: MealTemplate(title: "Soup", servings: try Rational(2),
            ingredients: [.init(name: "Carrot", quantity: Quantity(amount: try Rational(200), unit: .gram,
                originalLiteral: "200 g"))]), acceptedAt: now)
        try state.accept(recipe, access: granted, at: now)
        let week = try BatchCookingWeek(start: start, days: Array(repeating: .init(diners: 2, lunches: 0), count: 7),
            sessions: [.init(offset: 0, acceptedID: recipe.id), .init(offset: 3, acceptedID: recipe.id)], lunchLabel: "Lunch")
        let preview = try week.preview(ledger: ledger, state: state, access: granted, phase: .draft, at: now)
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &ledger, state: &state, access: granted, phase: .draft, at: now)
        XCTAssertEqual(ledger.mealOccurrences.count, 2)
        let occupied = OnePackPlanner(workspace: .init(shops: [ledger], selectedShopID: ledger.id, dinnerPlanning: state),
            workspaceID: workspaceID, freeLots: planner.freeLots, foodEvidence: [:], groups: planner.groups)
        let proposal = occupied.dates(for: result, from: now)
        let batchDays = try Set((0..<7).map { try week.date($0).iso8601 })
        XCTAssertEqual(proposal.count, 2)
        XCTAssertTrue(batchDays.isDisjoint(with: proposal.map(\.iso8601)))
        XCTAssertThrowsError(try occupied.applying(result, limit: limit, entered: entered, addPack: true,
            days: oldDates, access: granted, phase: .draft, now: now, catalog: DinnerPatternCatalog.originalLanguagePatterns))
    }

    func testTwoFeasibleNightsOutrankACheaperPackWithOne() throws {
        let base = try fixture(beans: 2)
        let recipe = DinnerPatternCatalog.originalLanguagePatterns[10]
        let links = [recipe.ingredients[0].id: base.freeLots[0].foodID, recipe.ingredients[1].id: base.freeLots[2].foodID]
        let review = try PantryMealMatcher.review(recipe: recipe, reviewedFoods: links, globallyFreeLots: base.freeLots,
                                                   unresolvedFoods: [], profile: nil)
        let gap = review.ingredients[2]
        let salsa = OnePackPlanner.Group(id: .absent(gap.ingredient.name, .volume), name: gap.ingredient.name, unit: .cup,
            dishes: [.init(review: review, gap: gap, bundled: true)])
        let planner = OnePackPlanner(workspace: base.workspace, workspaceID: workspaceID, freeLots: base.freeLots,
                                     foodEvidence: [:], groups: [salsa] + base.groups)
        var entered = quote(base)
        let offer = PackOffer(id: "salsa", label: salsa.name, usableQuantity: gap.ingredient.quantity, price: Money(minorUnits: 80))
        entered[salsa.id] = .init(offer: offer, source: "Shelf", observed: now, dishes: salsa.dishes)
        XCTAssertEqual(planner.ranked(limit: limit, entered: entered, at: now).map(\.nights.count), [2, 1])
        XCTAssertEqual(planner.ranked(limit: Money(minorUnits: 100), entered: entered, at: now).map(\.status),
                       [.withinLimit, .overLimit])
        XCTAssertEqual(planner.ranked(limit: Money(minorUnits: 100), entered: entered, at: now).first?.id, salsa.id)
    }
}

@MainActor final class OnePackDiscoveryTests: XCTestCase {
    func testSavedAndCatalogRecipesRequireReviewAndShareOnlyTheFreeBalance() async throws {
        let bowl = try XCTUnwrap(DinnerPatternCatalog.patterns.first { DinnerPatternCatalog.publicCode(for: $0) == "d01" })
        var workspace = LedgerWorkspace()
        try workspace.saveFavoriteTemplate(bowl, replacing: nil)
        let tacos = try XCTUnwrap(DinnerPatternCatalog.patterns.first { DinnerPatternCatalog.publicCode(for: $0) == "d07" })
        let rice = bowl.ingredients[0], beans = bowl.ingredients[1], tortillas = tacos.ingredients[2]
        let stock = [rice, beans, tortillas]
        let input = TonightMealModel.Input(workspace: workspace, ledgerRevision: 1,
            basis: .init(originID: UUID(), inventoryRevision: 1, sourceHeads: []),
            foods: stock.map { .init(id: $0.id, name: $0.name, detail: "") },
            freeLots: try stock.map {
                .init(id: UUID(), foodID: $0.id, name: $0.name, usable: try XCTUnwrap($0.quantity), confirmedAt: Date())
            }, unresolvedFoods: [], sources: [], reservedFoods: [beans.id])
        let model = TonightMealModel()
        let workspaceID = UUID()
        await model.refresh(authorize: { true }, load: { input })
        XCTAssertTrue(try XCTUnwrap(model.onePackPlanner(workspaceID: workspaceID, hasPaidTools: false)).groups.isEmpty)
        for recipe in [bowl, tacos] {
            for item in recipe.ingredients {
                if let food = stock.first(where: { $0.name == item.name }) {
                    try model.match(recipeID: recipe.id, ingredientID: item.id, foodID: food.id)
                } else {
                    try model.confirmAbsent(recipeID: recipe.id, ingredientID: item.id)
                }
            }
            if model.requiresEquipmentCheck(for: recipe) { try model.confirmEquipment(for: recipe) }
        }
        let planner = try XCTUnwrap(model.onePackPlanner(workspaceID: workspaceID, hasPaidTools: false))
        let group = try XCTUnwrap(planner.groups.first)
        XCTAssertEqual(Set(group.dishes.map(\.bundled)), [false, true])
        let offer = PackOffer(id: "a", label: group.name, usableQuantity: .init(amount: .one, unit: .cup, originalLiteral: "1"),
                              price: Money(minorUnits: 100, currency: planner.currency))
        let now = Date()
        let entered = OnePackPlanner.Quote(offer: offer, source: "Shelf", observed: now, dishes: group.dishes)
        let choice = try XCTUnwrap(planner.ranked(limit: try XCTUnwrap(offer.price), entered: [group.id: entered], at: now).first)
        XCTAssertEqual(choice.alternatives.count, 2)
        XCTAssertEqual(choice.nights.count, 1)
        XCTAssertEqual(choice.limiting, [beans.name])
        XCTAssertEqual(model.input, input)
    }
}
