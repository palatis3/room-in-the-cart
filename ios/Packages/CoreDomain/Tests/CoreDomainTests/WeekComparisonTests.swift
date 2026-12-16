import XCTest
@testable import CoreDomain

final class WeekComparisonTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_744_000_000)
    private let zone = "America/New_York"
    private let origin = UUID()
    private var days: [MealDay] {
        get throws { try [6, 8, 9, 12].map { try MealDay(year: 2026, month: 3, day: $0, timeZoneIdentifier: zone) } }
    }
    private func count(_ n: Int64) throws -> Quantity {
        Quantity(amount: try Rational(n), unit: .count, originalLiteral: String(n))
    }
    private func access(_ shop: ShoppingLedger, paid: Bool = true, budget: Bool = true,
                        shopper: String = "A", shared: Bool = false) -> DinnerAccessContext {
        DinnerAccessContext(scope: shared ? .household(id: "H") : .local(workspaceID: origin),
            actorID: "A", shopID: shop.id, assignedShopperID: shopper, canPlan: true, canReadBudget: budget,
            hasPaidTools: paid, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
    }

    private struct Fixture {
        var workspace: LedgerWorkspace
        var shop: ShoppingLedger { workspace.shops[0] }
        var recipes: [MealTemplate]
        var foods: [ThreeDinnerBasket.Food]
        var prep: [UUID: Int]
    }

    // Three common dinners plus either a fast, expensive choice or a cheap, slow one.
    private func fixture() throws -> Fixture {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone, knownFees: Money(minorUnits: 50)))
        let existing = try shop.addManualLine(name: "Beans", quantity: count(1), at: now)
        var state = DinnerPlanningState()
        let recipes = try ["Soup", "Tacos", "Stew", "Chili", "Wraps"].enumerated().map { i, title in
            MealTemplate(title: title, servings: try Rational(3),
                ingredients: [.init(name: i == 4 ? "Wrap" : "Beans", quantity: try count(1))])
        }
        for recipe in recipes.suffix(2) {
            try state.accept(.init(id: UUID(), template: recipe, acceptedAt: now), access: access(shop), at: now, addToFavorites: false)
        }
        let workspace = LedgerWorkspace(shops: [shop], mealTemplates: Array(recipes.prefix(3)), selectedShopID: shop.id, dinnerPlanning: state)
        let foods = try [
            ThreeDinnerBasket.Food(name: "Beans", existingLine: existing, existingQuantity: shop.quantity(forLineID: existing),
                members: Set(recipes.prefix(4).map { .init($0.id, $0.ingredients[0].id) }),
                offer: .init(id: "C", label: "4 cans", usableQuantity: count(4), price: .init(minorUnits: 100)),
                source: "Store", observedAt: now),
            ThreeDinnerBasket.Food(name: "Wrap", members: [.init(recipes[4].id, recipes[4].ingredients[0].id)],
                offer: .init(id: "W", label: "1 wrap", usableQuantity: count(1), price: .init(minorUnits: 500)),
                source: "Store", observedAt: now)
        ]
        return Fixture(workspace: workspace, recipes: recipes, foods: foods,
            prep: Dictionary(uniqueKeysWithValues: zip(recipes.map(\.id), [10, 10, 10, 50, 5])))
    }

    private func compare(_ f: Fixture, locks: [Int: UUID] = [:], cap: Int64 = 700, dateSelection: [MealDay]? = nil,
                         actor: DinnerAccessContext? = nil, repeats: Bool = false) throws -> [WeekComparison.Plan] {
        try WeekComparison.compare(days: dateSelection ?? days, recipes: f.recipes, prep: f.prep,
            lunch: .one, allowRepeats: repeats, locks: locks, foods: f.foods, cap: Money(minorUnits: cap),
            charges: nil, workspace: f.workspace, access: actor ?? access(f.shop), startedAt: now.addingTimeInterval(-45), now: now)
    }

    func testRankBothGoalsAndRepriceSwapsWithFixedNightsAndExistingBasket() throws {
        let f = try fixture(), plans = try compare(f)
        XCTAssertEqual(plans.count, 2)
        XCTAssertEqual(plans[0].review.knownAmount?.minorUnits, 250)
        XCTAssertEqual(plans[0].review.prepMinutes, 80)
        XCTAssertEqual(plans[0].lines.first?.packs, 2)
        XCTAssertEqual(plans[1].review.knownAmount?.minorUnits, 650)
        XCTAssertEqual(plans[1].review.prepMinutes, 35)
        XCTAssertEqual(plans[1].lines.first?.packs, 1)
        XCTAssertFalse(plans[1].review.allChargesEntered)
        let locked = try compare(f, locks: [2: f.recipes[4].id])
        XCTAssertTrue(locked.allSatisfy { $0.recipes[2].id == f.recipes[4].id })
        let replacement = try compare(f, locks: [0: f.recipes[0].id, 1: f.recipes[1].id, 2: f.recipes[4].id, 3: f.recipes[3].id])
        XCTAssertEqual(replacement[0].review.knownAmount?.minorUnits, 650)
        XCTAssertEqual(replacement[0].review.prepMinutes, 75)
        XCTAssertTrue(try compare(f, cap: 249).isEmpty)
        XCTAssertEqual(try compare(f, cap: 250)[1].recipes, plans[0].recipes)
        XCTAssertTrue(f.shop.mealOccurrences.isEmpty)
    }

    func testApplyMixedLibraryOnceAndKeepProtectedLunchesAcrossDST() throws {
        let f = try fixture(), plan = try compare(f)[0]
        let actor = access(f.shop)
        let preview = try plan.preview(lunchName: "Lunch", workspace: f.workspace, access: actor, phase: .draft, at: now)
        var shop = f.shop, state = f.workspace.dinnerPlanning
        func apply(_ access: DinnerAccessContext, phase: BasketPhase = .draft, saved: [MealTemplate]? = nil) throws -> DinnerApplyReceipt {
            try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: access, phase: phase,
                                            at: now, savedTemplates: saved ?? f.workspace.mealTemplates)
        }
        XCTAssertThrowsError(try apply(access(shop, paid: false)))
        XCTAssertThrowsError(try apply(access(shop, budget: false)))
        XCTAssertThrowsError(try apply(access(shop, shopper: "B")))
        XCTAssertThrowsError(try apply(actor, phase: .frozen))
        XCTAssertThrowsError(try apply(actor, saved: []))
        XCTAssertEqual(shop, f.shop)
        let first = try apply(actor)
        XCTAssertEqual(try apply(actor), first)
        XCTAssertEqual(shop.lines.count, 1)
        XCTAssertEqual(try shop.quantity(forLineID: shop.lines[0].id)?.amount, try Rational(5))
        XCTAssertEqual(shop.mealOccurrences.compactMap(\.scheduledDay), try days)
        XCTAssertEqual(shop.mealOccurrences.compactMap { $0.servingGroups.first(where: \.isProtected)?.servings },
                       [.one, .one, .one, .one])
        let saved = LedgerWorkspace(shops: [shop], mealTemplates: f.workspace.mealTemplates, selectedShopID: shop.id, dinnerPlanning: state)
        XCTAssertEqual(saved.ledgerDocumentVersion, 2)
        XCTAssertEqual(try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(saved)), saved)
    }

    func testRequireCurrentLocalSeatAndRestrictPersonalFreeComparison() throws {
        var f = try fixture()
        let unseated = access(f.shop, paid: false)
        XCTAssertThrowsError(try compare(f, actor: unseated))
        XCTAssertThrowsError(try compare(f, actor: access(f.shop, shared: true)))
        XCTAssertThrowsError(try compare(f, actor: access(f.shop, budget: false)))
        let plan = try compare(f)[0]
        XCTAssertThrowsError(try plan.preview(lunchName: "Lunch", workspace: f.workspace, access: unseated, phase: .draft, at: now))
        try f.workspace.shops[0].addManualLine(name: "Salt", quantity: count(1), at: now)
        XCTAssertThrowsError(try plan.preview(lunchName: "Lunch", workspace: f.workspace, access: access(f.shop), phase: .draft, at: now))
        f = try fixture()
        f.recipes = Array(f.recipes.prefix(2))
        let original = f.foods[0]
        f.foods = [.init(name: "Beans", existingLine: original.existingLine, existingQuantity: original.existingQuantity,
                         members: Set(f.recipes.map { .init($0.id, $0.ingredients[0].id) }))]
        f.prep = [:]
        let free = try compare(f, dateSelection: [days[0]], actor: access(f.shop, paid: false))
        XCTAssertEqual(free.count, 2)
        XCTAssertNil(free[0].subtotal)
        XCTAssertNil(free[0].review.prepMinutes)
        XCTAssertEqual(free[0].review.unpriced, 1)
        XCTAssertThrowsError(try free[0].preview(lunchName: "Lunch", workspace: f.workspace, access: access(f.shop), phase: .draft, at: now))
        let repeated = try compare(f, repeats: true)
        XCTAssertEqual(repeated[0].recipes.count, 4)
        XCTAssertEqual(repeated[0].recipes.filter { $0.id == f.recipes[0].id }.count, 2)
    }

    func testUnknownInputsAndDatesAreNeverSilentlyAcceptedAsZeroOrOpen() throws {
        var f = try fixture()
        f.foods[1].offer = nil
        f.prep.removeValue(forKey: f.recipes[4].id)
        let plans = try compare(f)
        XCTAssertEqual(plans[0].review.unpriced, 0)
        XCTAssertEqual(plans[1].review.prepMinutes, 80)
        let locked = try compare(f, locks: [0: f.recipes[4].id])
        XCTAssertEqual(locked[0].review.unpriced, 1)
        XCTAssertNil(locked[1].review.prepMinutes)
        let dates = try days
        XCTAssertThrowsError(try compare(f, dateSelection: [dates[0], dates[0], dates[1], dates[2]]))
        XCTAssertThrowsError(try compare(f, dateSelection: [dates[0], dates[1], dates[2], dinnerDay(dates[0], adding: 7)]))
        try f.workspace.dinnerPlanning.recordWeekNote(.init(shopID: f.shop.id, day: dates[1], kind: .away, text: "Work"),
            access: access(f.shop), at: now)
        XCTAssertThrowsError(try compare(f))
    }

    func testSwapAmongFourUniqueRecipesExchangesDatesWithoutBreakingLocks() throws {
        var f = try fixture()
        let last = f.recipes.removeLast()
        f.prep[last.id] = nil
        f.foods.removeLast()
        let first = try compare(f)[0]
        let locks = [0: first.recipes[0].id]
        XCTAssertTrue(first.swaps(at: 0, among: f.recipes, locks: locks, allowRepeats: false).isEmpty)
        let options = first.swaps(at: 1, among: f.recipes, locks: locks, allowRepeats: false)
        XCTAssertEqual(options.map(\.id), [first.recipes[2].id, first.recipes[3].id])
        let swap = try XCTUnwrap(options.first)
        XCTAssertEqual(swap.otherDate, first.days[2])
        let result = try compare(f, locks: swap.assignments)[0]
        XCTAssertEqual(result.recipes, [first.recipes[0], first.recipes[2], first.recipes[1], first.recipes[3]])
        XCTAssertEqual(result.review, first.review)
    }

    func testShopMidnightInvalidatesSearchPreviewSaveAndApply() throws {
        let f = try fixture()
        let plan = try compare(f)[0]
        let preview = try plan.preview(lunchName: "Lunch", workspace: f.workspace, access: access(f.shop), phase: .draft, at: now)
        let day = try days[0]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        let nextMidnight = try XCTUnwrap(calendar.dateInterval(of: .day, for: XCTUnwrap(day.date))).end
        XCTAssertTrue(WeekComparison.canPlan(day, at: nextMidnight.addingTimeInterval(-1)))
        XCTAssertFalse(WeekComparison.canPlan(day, at: nextMidnight))
        let actor = DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "A", shopID: f.shop.id, assignedShopperID: "A",
            canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0, verifiedAt: nextMidnight,
            validUntil: nextMidnight.addingTimeInterval(60))
        XCTAssertThrowsError(try WeekComparison.compare(days: plan.days, recipes: f.recipes, prep: f.prep,
            lunch: .one, allowRepeats: false, foods: f.foods, cap: nil, charges: nil, workspace: f.workspace,
            access: actor, startedAt: now, now: nextMidnight))
        XCTAssertThrowsError(try plan.preview(lunchName: "Lunch", workspace: f.workspace, access: actor, phase: .draft, at: nextMidnight))
        var state = f.workspace.dinnerPlanning, shop = f.shop
        XCTAssertThrowsError(try state.saveProposal(preview.proposal, access: actor, at: nextMidnight))
        XCTAssertThrowsError(try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: actor,
            phase: .draft, at: nextMidnight, savedTemplates: f.workspace.mealTemplates))
        XCTAssertEqual(state, f.workspace.dinnerPlanning)
        XCTAssertEqual(shop, f.shop)
    }

    func testChargesReplaceSavedFeeAndZeroFeesDoNotTurnUnknownGoodsIntoFreeGroceries() throws {
        var f = try fixture()
        func plans(_ extra: Money) throws -> [WeekComparison.Plan] {
            try WeekComparison.compare(days: days, recipes: f.recipes, prep: f.prep, lunch: .one, allowRepeats: false,
                foods: f.foods, cap: Money(minorUnits: 999), charges: extra, workspace: f.workspace,
                access: access(f.shop), startedAt: now, now: now)
        }
        XCTAssertThrowsError(try plans(Money(minorUnits: 1, currency: .mxn)))
        let plan = try plans(Money(minorUnits: 30))[0]
        XCTAssertEqual(plan.review.knownAmount?.minorUnits, 230)
        XCTAssertTrue(plan.review.allChargesEntered)
        for index in f.foods.indices { f.foods[index].offer = nil }
        let unpriced = try plans(.zero)[0]
        XCTAssertNil(unpriced.subtotal)
        XCTAssertNil(unpriced.review.knownAmount)
        XCTAssertGreaterThan(unpriced.review.unpriced, 0)
    }
}
