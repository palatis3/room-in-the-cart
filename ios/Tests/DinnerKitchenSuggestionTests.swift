import XCTest
import CoreDomain
@testable import RoomInTheCart

final class DinnerKitchenSuggestionTests: XCTestCase {
    private let foodID = UUID()
    private func amount(_ n: Int64, unit: UnitOfMeasure = .count, wording: String? = nil) -> Quantity {
        .init(amount: try! Rational(n), unit: unit, originalLiteral: wording ?? String(n))
    }

    private func meal(_ name: String = "Eggs", portions: Int64 = 2) -> MealTemplate {
        .init(title: "Dinner " + name, servings: try! Rational(2), ingredients: [.init(name: name, quantity: amount(portions))])
    }

    private func supply(free: Quantity, extra: [IdeaSupplyFood] = [], unresolved: Bool = false,
                        frozen: Bool = false) -> DinnerPantrySupply.Snapshot {
        let lot = ConfirmedStockLot(id: UUID(), foodID: foodID, name: "Eggs", usable: free,
            confirmedAt: Date(timeIntervalSince1970: 1_800_000_000), source: frozen ? .freezer : .pantry)
        let hold = IdeaSupplyReservation(id: UUID(), name: "Lunch", quantity: amount(3), protected: true)
        return .init(basis: .init(originID: UUID(), inventoryRevision: 1, sourceHeads: []),
            foods: [.init(id: foodID, name: "Eggs", detail: "")] + extra,
            globallyFreeLots: [lot], reservations: [foodID: [hold]],
            unresolvedFoodIDs: unresolved ? [foodID] : [], representedNeedIDs: [])
    }

    func testFourNightsUseOnlyOneAlreadyUnreservedBalance() throws {
        let a = meal(), b = meal("eggs")
        let possible = DinnerKitchenFood.candidates(recipes: [a, b], supply: supply(free: amount(5)), profile: nil)
        let match = try XCTUnwrap(possible.first)
        XCTAssertEqual(possible.count, 1)
        XCTAssertNil(try match.balance(for: [meal("Beans")]))
        let nights = [a, b, a, b]
        let row = try XCTUnwrap(match.balance(for: nights))
        XCTAssertEqual(row.needed.amount, try Rational(8))
        XCTAssertEqual(row.gap.amount, try Rational(3))
        XCTAssertEqual(try DinnerKitchenWeek.score(nights, foods: []).gaps, 4)
        XCTAssertEqual(try DinnerKitchenWeek.score(nights, foods: possible).gaps, 1)
        XCTAssertEqual(try match.balance(for: [a, b])?.gap.amount, Rational.zero)
    }

    func testNoAutomaticCreditForAnExistingListAmbiguousFormCountOrHold() {
        let recipe = meal()
        let other = IdeaSupplyFood(id: UUID(), name: "Eggs", detail: "")
        for snapshot in [supply(free: amount(1), extra: [other]), supply(free: amount(0)),
                         supply(free: amount(2), unresolved: true), supply(free: amount(2), frozen: true),
                         supply(free: amount(2, unit: .gram)), supply(free: amount(2, wording: "2 cartons"))] {
            XCTAssertTrue(DinnerKitchenFood.candidates(recipes: [recipe], supply: snapshot, profile: nil).isEmpty)
        }
        let available = supply(free: amount(2))
        XCTAssertTrue(DinnerKitchenFood.candidates(recipes: [recipe], supply: available, profile: nil, excluding: ["eggs"]).isEmpty)
        XCTAssertTrue(DinnerKitchenFood.candidates(recipes: [meal("Cooked eggs")], supply: available, profile: nil).isEmpty)
        var restricted = recipe
        restricted.ingredients[0].exclusions = ["Milk"]
        XCTAssertTrue(DinnerKitchenFood.candidates(recipes: [restricted], supply: available, profile: nil).isEmpty)
    }

    func testProposedMenuKeepsLockedNightAndRespectsRepeatAndLunchLimits() throws {
        let eggs = meal(), rice = meal("Rice"), peas = meal("Peas"), beans = meal("Beans"), sauce = meal("Sauce")
        let recipes = [rice, peas, beans, sauce, eggs]
        let foods = DinnerKitchenFood.candidates(recipes: recipes, supply: supply(free: amount(4)), profile: nil)
        let plan = try XCTUnwrap(DinnerKitchenWeek.propose(recipes: recipes, foods: foods,
            pins: [3: sauce.id], repeats: false, lunch: .zero))
        XCTAssertEqual(plan[3], sauce.id)
        XCTAssertEqual(plan[0], eggs.id)
        XCTAssertEqual(Set(plan.values).count, 4)
        let small = [eggs, rice]
        XCTAssertNil(try DinnerKitchenWeek.propose(recipes: small, foods: foods, pins: [:], repeats: false, lunch: .zero))
        XCTAssertNil(try DinnerKitchenWeek.propose(recipes: small, foods: foods, pins: [:], repeats: true, lunch: Rational(2)))
        let repeated = try XCTUnwrap(DinnerKitchenWeek.propose(recipes: small, foods: foods,
            pins: [:], repeats: true, lunch: .one))
        XCTAssertEqual(repeated.values.filter { $0 == eggs.id }.count, 2)
    }

    func testOnlyGroupedReviewedPackPricesCanEstimateTheRemainingAmount() throws {
        let now = Date(timeIntervalSince1970: 1_744_000_000)
        let zone = "America/Mexico_City"
        let days = try [3, 4, 5, 6].map { try MealDay(year: 2026, month: 3, day: $0, timeZoneIdentifier: zone) }
        let shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone, currency: .usd))
        let access = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "A", shopID: shop.id,
            assignedShopperID: "A", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0,
            verifiedAt: now, validUntil: now.addingTimeInterval(60))
        var recipes = [meal(), meal(), meal("Beans"), meal("Rice")]
        recipes[3].ingredients[0].quantity = nil
        let workspace = LedgerWorkspace(shops: [shop], mealTemplates: recipes, selectedShopID: shop.id)
        let snapshot = supply(free: amount(3))
        let food = try XCTUnwrap(DinnerKitchenFood.candidates(recipes: recipes, supply: snapshot, profile: nil).first)
        let priced = ThreeDinnerBasket.Food(name: "Eggs", members: Set(food.amounts.keys),
            offer: .init(id: "p", label: "Eggs", usableQuantity: amount(2), price: .init(minorUnits: 145)),
            source: "Store", observedAt: now)
        let remaining = recipes.suffix(2).map {
            ThreeDinnerBasket.Food(name: $0.ingredients[0].name, members: [.init($0.id, $0.ingredients[0].id)])
        }
        func plan(_ rows: [ThreeDinnerBasket.Food]) throws -> WeekComparison.Plan {
            try XCTUnwrap(WeekComparison.compare(days: days, recipes: recipes, prep: [:], lunch: .zero,
                allowRepeats: false, foods: rows + remaining, cap: nil, charges: nil, workspace: workspace,
                access: access, startedAt: now, now: now).first)
        }
        let result = try plan([priced])
        let row = try XCTUnwrap(food.balance(for: result.recipes))
        let estimate = try XCTUnwrap(row.packEstimate(lines: result.lines, recipes: result.recipes))
        XCTAssertEqual(estimate.0, 1)
        XCTAssertEqual(estimate.1.minorUnits, 145)
        XCTAssertEqual(result.subtotal?.minorUnits, 290)
        XCTAssertEqual(result.review.unpriced, 2)
        XCTAssertEqual(DinnerKitchenWeek.otherNeeds(result, foods: [food]).count, 2)
        let split = try plan(food.amounts.keys.map { ThreeDinnerBasket.Food(name: "Eggs", members: [$0]) })
        XCTAssertNil(try row.packEstimate(lines: split.lines, recipes: split.recipes))
        func checklist(_ plan: WeekComparison.Plan) throws -> DinnerKitchenChecklist {
            try .make(plan: plan, selected: recipes, confirmed: [food], supply: snapshot, basis: snapshot.basis,
                      workspace: workspace, access: access, phase: .draft, now: now, lunchName: "Lunch")
        }
        let reviewed = try checklist(result)
        XCTAssertEqual(reviewed.rows.count, 3)
        XCTAssertEqual(reviewed.rows.first?.amount?.amount, .one)
        let unresolved = try XCTUnwrap(reviewed.rows.first { $0.name == "Rice" })
        XCTAssertNil(unresolved.amount)
        XCTAssertNil(unresolved.cost)
        XCTAssertEqual(reviewed.subtotal?.minorUnits, 145)
        XCTAssertEqual(reviewed.missing, 2)
        XCTAssertNil(try checklist(split).subtotal)
        XCTAssertEqual(try checklist(split).missing, 3)
        var cartons = priced
        cartons.offer = .init(id: "p", label: "Eggs", usableQuantity: amount(2, wording: "2 cartons"),
                             price: .init(minorUnits: 145))
        XCTAssertNil(try checklist(plan([cartons])).subtotal)
        XCTAssertTrue(shop.mealOccurrences.isEmpty)
    }

    func testReviewedChecklistRevalidatesEvidenceAndLeavesFullRepeatedDinnerDemandIntact() throws {
        let now = Date(timeIntervalSince1970: 1_744_000_000)
        let zone = "America/Mexico_City"
        let days = try [3, 4, 5, 6].map { try MealDay(year: 2026, month: 3, day: $0, timeZoneIdentifier: zone) }
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone, currency: .mxn))
        let existing = try shop.addManualLine(name: "Beans", quantity: amount(1), at: now)
        let owner = UUID()
        func access(paid: Bool = true, budget: Bool = true) -> DinnerAccessContext {
            .init(scope: .local(workspaceID: owner), actorID: "A", shopID: shop.id,
                  assignedShopperID: "A", canPlan: true, canReadBudget: budget, hasPaidTools: paid, roleRevision: 0,
                  verifiedAt: now, validUntil: now.addingTimeInterval(60))
        }
        let recipes = [meal(), meal()]
        let workspace = LedgerWorkspace(shops: [shop], mealTemplates: recipes, selectedShopID: shop.id)
        let snapshot = supply(free: amount(5))
        let matches = DinnerKitchenFood.candidates(recipes: recipes, supply: snapshot, profile: nil)
        let eggs = ThreeDinnerBasket.Food(name: "Eggs", members: Set(try XCTUnwrap(matches.first).amounts.keys),
            offer: .init(id: "p", label: "Eggs", usableQuantity: amount(2), price: .init(minorUnits: 300, currency: .mxn)),
            source: "Store", observedAt: now)
        let beans = ThreeDinnerBasket.Food(name: "Beans", existingLine: existing,
            existingQuantity: try shop.quantity(forLineID: existing), members: [],
            offer: .init(id: "b", label: "Beans", usableQuantity: amount(1), price: .init(minorUnits: 900, currency: .mxn)),
            source: "Store", observedAt: now)
        let plan = try XCTUnwrap(WeekComparison.compare(days: days, recipes: recipes, prep: [:], lunch: .one,
            allowRepeats: true, foods: [eggs, beans], cap: nil, charges: nil, workspace: workspace,
            access: access(), startedAt: now, now: now).first)
        func review(_ candidate: DinnerPantrySupply.Snapshot, confirmed: [DinnerKitchenFood]? = nil,
                    actor: DinnerAccessContext? = nil, phase: BasketPhase = .draft) throws -> DinnerKitchenChecklist {
            try .make(plan: plan, selected: recipes, confirmed: confirmed ?? matches, supply: candidate,
                      basis: snapshot.basis, workspace: workspace, access: actor ?? access(), phase: phase,
                      now: now, lunchName: "Lunch")
        }
        let result = try review(snapshot)
        XCTAssertEqual(result, try review(snapshot))
        XCTAssertEqual(result.rows.count, 1)
        let row = try XCTUnwrap(result.rows.first)
        XCTAssertEqual(row.amount?.amount, try Rational(3))
        XCTAssertEqual(row.packs, 2)
        XCTAssertEqual(result.subtotal, Money(minorUnits: 600, currency: .mxn))
        XCTAssertEqual(result.missing, 0)
        XCTAssertTrue(result.text(checked: [row.id]).contains("☑ Eggs"))
        XCTAssertFalse(result.text(checked: []).contains("Beans"))
        XCTAssertThrowsError(try review(supply(free: amount(5))))
        XCTAssertThrowsError(try review(snapshot, confirmed: matches + matches))
        XCTAssertThrowsError(try review(snapshot, actor: access(paid: false)))
        XCTAssertThrowsError(try review(snapshot, actor: access(budget: false)))
        XCTAssertThrowsError(try review(snapshot, phase: .frozen))
        func changed(_ lots: [ConfirmedStockLot]) -> DinnerPantrySupply.Snapshot {
            .init(basis: snapshot.basis, foods: snapshot.foods, globallyFreeLots: lots, reservations: snapshot.reservations,
                  unresolvedFoodIDs: [], representedNeedIDs: [])
        }
        XCTAssertThrowsError(try review(changed(snapshot.globallyFreeLots + snapshot.globallyFreeLots)))
        XCTAssertThrowsError(try review(changed(supply(free: amount(4)).globallyFreeLots)))
        let full = changed(supply(free: amount(9)).globallyFreeLots)
        let enough = try review(full, confirmed: DinnerKitchenFood.candidates(recipes: recipes, supply: full, profile: nil))
        XCTAssertTrue(enough.rows.isEmpty)
        XCTAssertEqual(enough.subtotal, Money(minorUnits: 0, currency: .mxn))

        XCTAssertEqual(plan.subtotal?.minorUnits, 2100)
        XCTAssertTrue(shop.mealOccurrences.isEmpty)
        let preview = try plan.preview(lunchName: "Lunch", workspace: workspace, access: access(), phase: .draft, at: now)
        var state = workspace.dinnerPlanning
        let actor = access()
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: actor, phase: .draft,
                                          at: now, savedTemplates: recipes)
        let eggLine = try XCTUnwrap(shop.lines.first { $0.name == "Eggs" })
        XCTAssertEqual(try shop.quantity(forLineID: eggLine.id)?.amount, try Rational(8))
        XCTAssertEqual(shop.mealOccurrences.filter { $0.servingGroups.contains(where: \.isProtected) }.count, 4)
    }
}
