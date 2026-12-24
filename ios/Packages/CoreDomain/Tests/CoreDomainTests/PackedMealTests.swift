import XCTest
@testable import CoreDomain

final class PackedMealTests: XCTestCase {
    private let kitchen = UUID()
    private let owner = "private-commuter"
    private let zone = "America/New_York"
    private var evening: Date { ISO8601DateFormatter().date(from: "2026-03-08T03:30:00Z")! }
    private var morning: Date { ISO8601DateFormatter().date(from: "2026-03-08T11:00:00Z")! }
    private let lunch = PackedMeal.Recipe(person: "Sol", title: "Ensalada de frijoles",
        directions: "Aparta una porción. Agrega limón y cilantro.", equipment: .cold)

    private func access(_ shop: ShoppingLedger, _ date: Date, paid: Bool = false, shared: Bool = false) -> DinnerAccessContext {
        .init(scope: shared ? .household(id: "other") : .local(workspaceID: kitchen), actorID: "A", shopID: shop.id,
              assignedShopperID: "A", canPlan: true, canReadBudget: false, hasPaidTools: paid, roleRevision: 1,
              verifiedAt: date, validUntil: date.addingTimeInterval(60))
    }

    func testCommuterPacksOneColdLunchForTomorrowAndLeavesTwoForDinner() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        try shop.chooseMeal(.init(title: "Frijoles", servings: Rational(3),
            ingredients: [.init(name: "Frijoles cocidos", quantity: .init(amount: Rational(3), unit: .cup, originalLiteral: "3"))]),
            on: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let date = try PackedMeal.days(at: evening, zone: zone, paid: false)[1]
        XCTAssertEqual(date.iso8601, "2026-03-08")
        let slot = PackedMeal.Slot(day: date, kind: .lunch)
        let dinner = try XCTUnwrap(space.packingDinners(for: slot, access: access(shop, evening), at: evening).first)
        var recipe = lunch
        recipe.dinner = dinner
        func current() -> PackedMeal? { space.packingPlans(owner: owner, workspaceID: kitchen).first }
        func apply(_ action: PackedMeal.Action, at date: Date) throws {
            let revision = current()?.revision
            try space.updatePacking(action, slot: slot, owner: owner, expectedRevision: revision,
                                    access: access(shop, date), at: date)
        }
        try apply(.save(recipe), at: evening)
        XCTAssertEqual(dinner.capacity - space.packingCount(for: dinner, slot: slot, owner: owner, workspaceID: kitchen), 2)
        XCTAssertThrowsError(try apply(.pack, at: evening))
        for step in PackedMeal.Check.allCases { try apply(.check(step, true), at: evening) }
        try apply(.pack, at: evening)
        XCTAssertThrowsError(try apply(.confirm, at: evening))
        XCTAssertEqual(space.ledgerDocumentVersion, 2)
        space = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(space))
        XCTAssertEqual(current()?.recipe.equipment, .cold)
        XCTAssertTrue(try XCTUnwrap(current()).needsConfirmation)
        XCTAssertThrowsError(try space.updatePacking(.confirm, slot: slot, owner: owner, expectedRevision: nil,
                                                     access: access(shop, morning), at: morning))
        try apply(.confirm, at: morning)
        XCTAssertEqual(current()?.confirmedAt, morning)
        XCTAssertThrowsError(try apply(.confirm, at: morning))
        XCTAssertEqual(space.shops, [shop])
        XCTAssertTrue(space.packingPlans(owner: "other", workspaceID: kitchen).isEmpty)
        XCTAssertTrue(space.packingPlans(owner: owner, workspaceID: UUID()).isEmpty)
    }

    func testBreakfastChangeSkipAndEntitlementBoundaries() throws {
        let shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(space), as: UTF8.self).contains("packedMeals"))
        let days = try PackedMeal.days(at: evening, zone: zone, paid: true)
        let breakfast = PackedMeal.Slot(day: days[1], kind: .breakfast)
        let other = PackedMeal.Slot(day: days[1], kind: .breakfast, adult: .second)
        let later = PackedMeal.Slot(day: days[4], kind: .lunch)
        var oats = PackedMeal.Recipe(person: "Sol", title: "Oats", directions: "Add berries.", equipment: .cold)
        func update(_ slot: PackedMeal.Slot, _ action: PackedMeal.Action, paid: Bool = false, shared: Bool = false) throws {
            let prior = space.packingPlans(owner: owner, workspaceID: kitchen).first { $0.slot == slot }
            try space.updatePacking(action, slot: slot, owner: owner, expectedRevision: prior?.revision,
                                    access: access(shop, evening, paid: paid, shared: shared), at: evening)
        }
        XCTAssertThrowsError(try update(breakfast, .save(oats), paid: true, shared: true))
        XCTAssertThrowsError(try update(other, .save(oats)))
        XCTAssertThrowsError(try update(later, .save(lunch)))
        try update(breakfast, .save(oats))
        try update(breakfast, .check(.storage, true))
        oats.equipment = .microwave
        try update(breakfast, .save(oats))
        XCTAssertEqual(space.packedMeals.first?.status, .changed)
        XCTAssertEqual(space.packedMeals.first?.checks, [])
        try update(breakfast, .skip)
        XCTAssertEqual(space.packedMeals.first?.status, .skipped)
        oats.person = "Luis"
        try update(other, .save(oats), paid: true)
        try update(later, .save(lunch), paid: true)
        XCTAssertThrowsError(try update(other, .check(.gear, true)))
        XCTAssertEqual(space.packedMeals.count, 3)
        XCTAssertEqual(space.shops, [shop])
    }

    func testPromisedBatchLunchIsAssignedOnceWithoutBuyingOrProtectingMore() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        let paid = access(shop, evening, paid: true)
        let dates = try PackedMeal.days(at: evening, zone: zone, paid: true)
        var state = DinnerPlanningState()
        let recipe = AcceptedDinner(id: UUID(), template: .init(title: "Beans", servings: try Rational(2),
            ingredients: [.init(name: "Beans", quantity: .init(amount: try Rational(200), unit: .gram, originalLiteral: "200 g"))]),
            acceptedAt: evening)
        try state.accept(recipe, access: paid, at: evening)
        let week = try BatchCookingWeek(start: dates[0], days: (0..<7).map { .init(diners: 2, lunches: $0 == 1 ? 1 : 0) },
            sessions: [.init(offset: 0, acceptedID: recipe.id), .init(offset: 3, acceptedID: recipe.id)], lunchLabel: "Lunches")
        let preview = try week.preview(ledger: shop, state: state, access: paid, phase: .draft, at: evening)
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: paid, phase: .draft, at: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id, dinnerPlanning: state)
        let slot = PackedMeal.Slot(day: dates[1], kind: .lunch)
        let second = PackedMeal.Slot(day: dates[1], kind: .lunch, adult: .second)
        let dinner = try XCTUnwrap(space.packingDinners(for: slot, access: paid, at: evening).first)
        XCTAssertTrue(dinner.promised)
        XCTAssertEqual(dinner.capacity, 1)
        var meal = lunch
        meal.dinner = dinner
        try space.updatePacking(.save(meal), slot: slot, owner: owner, expectedRevision: nil, access: paid, at: evening)
        meal.person = "Luis"
        XCTAssertThrowsError(try space.updatePacking(.save(meal), slot: second, owner: owner, expectedRevision: nil, access: paid, at: evening))
        XCTAssertTrue(try space.packingDinners(for: .init(day: dates[1], kind: .breakfast), access: paid, at: evening).isEmpty)
        XCTAssertTrue(try space.packingDinners(for: .init(day: dates[2], kind: .lunch), access: paid, at: evening).isEmpty)
        XCTAssertEqual(space.shops, [shop])
        XCTAssertEqual(space.dinnerPlanning, state)
    }

    func testOtherHoldsStayProtectedAndChangedDinnersRequireReview() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        let id = try shop.chooseMeal(.init(title: "Sopa", servings: Rational(3),
            servingGroups: [.init(name: "Abuela", servings: Rational(2), isProtected: true)]), on: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let authority = access(shop, evening)
        let tomorrow = try PackedMeal.days(at: evening, zone: zone, paid: false)[1]
        let slot = PackedMeal.Slot(day: tomorrow, kind: .lunch)
        let dinner = try XCTUnwrap(space.packingDinners(for: slot, access: authority, at: evening).first)
        XCTAssertEqual(dinner.capacity, 1)
        var recipe = lunch
        recipe.dinner = dinner
        try space.updatePacking(.save(recipe), slot: slot, owner: owner, expectedRevision: nil, access: authority, at: evening)
        XCTAssertThrowsError(try space.updatePacking(.save(recipe), slot: .init(day: tomorrow, kind: .breakfast),
            owner: owner, expectedRevision: nil, access: authority, at: evening))
        let revision = try XCTUnwrap(space.packedMeals.first?.revision)
        try space.shops[0].setMealHidden(occurrenceID: id, hidden: true)
        XCTAssertThrowsError(try space.updatePacking(.check(.portion, true), slot: slot, owner: owner,
            expectedRevision: revision, access: authority, at: evening))
        try space.updatePacking(.skip, slot: slot, owner: owner, expectedRevision: revision, access: authority, at: evening)
        XCTAssertEqual(space.shops[0].mealOccurrences.first?.servingGroups, shop.mealOccurrences.first?.servingGroups)
    }

    func testDeleteOldAndDowngradedPlansOnlyForTheirOwnerAndPruneOnSave() throws {
        let shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let day = try PackedMeal.days(at: evening, zone: zone, paid: false)[1]
        let slot = PackedMeal.Slot(day: day, kind: .lunch, adult: .second)
        try space.updatePacking(.save(lunch), slot: slot, owner: owner, expectedRevision: nil,
                                access: access(shop, evening, paid: true), at: evening)
        let plan = try XCTUnwrap(space.packedMeals.first)
        let later = try XCTUnwrap(day.date).addingTimeInterval(10 * 86400)
        let free = access(shop, later)
        XCTAssertThrowsError(try space.deletePacking(plan, owner: "another", access: free, at: later))
        XCTAssertThrowsError(try space.deletePacking(plan, owner: owner, access: access(shop, later, shared: true), at: later))
        var pruned = space
        try space.deletePacking(plan, owner: owner, access: free, at: later)
        XCTAssertThrowsError(try space.deletePacking(plan, owner: owner, access: free, at: later))
        XCTAssertTrue(space.packedMeals.isEmpty)
        XCTAssertEqual(space.shops, [shop])
        let next = PackedMeal.Slot(day: try MealDay(date: later, timeZoneIdentifier: zone), kind: .breakfast)
        try pruned.updatePacking(.save(lunch), slot: next, owner: owner, expectedRevision: nil, access: free, at: later)
        XCTAssertEqual(pruned.packedMeals.map(\.slot), [next])
        XCTAssertEqual(pruned.shops, [shop])
    }

    func testDinnerSwitchReplacesGeneratedContentButKeepsHandwrittenChanges() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        try shop.chooseMeal(.init(title: "Beans"), on: evening)
        try shop.chooseMeal(.init(title: "Rice"), on: evening)
        let space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let slot = PackedMeal.Slot(day: try MealDay(date: morning, timeZoneIdentifier: zone), kind: .lunch)
        let options = try space.packingDinners(for: slot, access: access(shop, evening), at: evening)
        let first = try XCTUnwrap(options.first)
        let second = try XCTUnwrap(options.last)
        var recipe = PackedMeal.Recipe(person: "Sol", title: "", directions: "", equipment: .cold)
        recipe.select(first) { "Pack " + $0 }
        recipe.select(second) { "Pack " + $0 }
        XCTAssertEqual(recipe.title, "Rice")
        XCTAssertEqual(recipe.directions, "Pack Rice")
        recipe.directions = "Add lime"
        recipe.select(first) { "Pack " + $0 }
        XCTAssertEqual(recipe.title, "Beans")
        XCTAssertEqual(recipe.directions, "Add lime")
        recipe.useIndependentRecipe(title: "Sandwich", directions: "Pack one sandwich")
        XCTAssertNil(recipe.dinner)
        XCTAssertEqual(recipe.person, "Sol")
        XCTAssertEqual(recipe.title, "Sandwich")
        XCTAssertEqual(recipe.directions, "Pack one sandwich")
    }

    func testMeasuredBatchShortfallBlocksSecondBagWhilePreservingFirstAssignment() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        let paid = access(shop, evening, paid: true)
        let days = try PackedMeal.days(at: evening, zone: zone, paid: true)
        var state = DinnerPlanningState()
        let beans = AcceptedDinner(id: UUID(), template: .init(title: "Beans",
            ingredients: [.init(name: "Beans", quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"))]),
            acceptedAt: evening)
        try state.accept(beans, access: paid, at: evening)
        let week = try BatchCookingWeek(start: days[0], days: (0..<7).map { .init(diners: 2, lunches: $0 == 1 ? 2 : 0) },
            sessions: [.init(offset: 0, acceptedID: beans.id), .init(offset: 3, acceptedID: beans.id)], lunchLabel: "Lunches")
        let preview = try week.preview(ledger: shop, state: state, access: paid, phase: .draft, at: evening)
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: paid, phase: .draft, at: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id, dinnerPlanning: state)
        let first = PackedMeal.Slot(day: days[1], kind: .lunch)
        let second = PackedMeal.Slot(day: days[1], kind: .lunch, adult: .second)
        var meal = lunch
        meal.dinner = try XCTUnwrap(space.packingDinners(for: first, access: paid, at: evening).first)
        XCTAssertEqual(meal.dinner?.capacity, 2)
        try space.updatePacking(.save(meal), slot: first, owner: owner, expectedRevision: nil, access: paid, at: evening)
        let measured: PackedMeal.Measurement = { _, _ in .measured(.init(made: .one, holds: [])) }
        XCTAssertEqual(try space.packingDinners(for: first, access: paid, at: evening, measurement: measured).first?.capacity, 1)
        XCTAssertThrowsError(try space.updatePacking(.save(meal), slot: second, owner: owner, expectedRevision: nil,
                                                     access: paid, at: evening, measurement: measured))
        try space.updatePacking(.save(meal), slot: second, owner: owner, expectedRevision: nil, access: paid, at: evening)
        let original = space.packedMeals
        try space.updatePacking(.check(.portion, true), slot: first, owner: owner, expectedRevision: original[0].revision,
                                access: paid, at: evening, measurement: measured)
        XCTAssertThrowsError(try space.updatePacking(.check(.portion, true), slot: second, owner: owner,
            expectedRevision: original[1].revision, access: paid, at: evening, measurement: measured))
        XCTAssertTrue(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in .unavailable }).isEmpty)
        XCTAssertEqual(space.shops, [shop])
    }

    func testMeasuredRegularDinnerBoundsPackingAndMorningConfirmation() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        let id = try shop.chooseMeal(.init(title: "Beans", servings: Rational(3)), on: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let paid = access(shop, evening, paid: true)
        let tomorrow = try MealDay(date: morning, timeZoneIdentifier: zone)
        let first = PackedMeal.Slot(day: tomorrow, kind: .lunch)
        let second = PackedMeal.Slot(day: tomorrow, kind: .lunch, adult: .second)
        let measured: PackedMeal.Measurement = { occurrence, week in
            XCTAssertEqual(occurrence, id)
            XCTAssertNil(week)
            return .measured(.init(made: .one, holds: []))
        }
        var recipe = lunch
        recipe.dinner = try XCTUnwrap(space.packingDinners(for: first, access: paid, at: evening).first)
        XCTAssertEqual(recipe.dinner?.capacity, 3)
        XCTAssertEqual(try space.packingDinners(for: first, access: paid, at: evening, measurement: measured).first?.capacity, 1)
        XCTAssertTrue(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in .unavailable }).isEmpty)
        XCTAssertTrue(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in
            .measured(.init(made: .one, holds: [.dinner(.one, offset: nil)]))
        }).isEmpty)
        func revision(_ slot: PackedMeal.Slot) -> UUID? { space.packedMeals.first { $0.slot == slot }?.revision }
        for slot in [first, second] {
            if slot == second {
                XCTAssertThrowsError(try space.updatePacking(.save(recipe), slot: second, owner: owner,
                    expectedRevision: nil, access: paid, at: evening, measurement: measured))
            }
            // Both bags were prepared before the shortfall was recorded.
            try space.updatePacking(.save(recipe), slot: slot, owner: owner, expectedRevision: nil, access: paid, at: evening)
            for step in PackedMeal.Check.allCases {
                let prior = revision(slot)
                try space.updatePacking(.check(step, true), slot: slot, owner: owner,
                                        expectedRevision: prior, access: paid, at: evening)
            }
            let prior = revision(slot)
            try space.updatePacking(.pack, slot: slot, owner: owner, expectedRevision: prior, access: paid, at: evening)
        }
        let next = access(shop, morning, paid: true)
        let firstRevision = revision(first), secondRevision = revision(second)
        try space.updatePacking(.confirm, slot: first, owner: owner, expectedRevision: firstRevision,
                                access: next, at: morning, measurement: measured)
        XCTAssertThrowsError(try space.updatePacking(.confirm, slot: second, owner: owner, expectedRevision: secondRevision,
                                                     access: next, at: morning, measurement: measured))
        XCTAssertEqual(space.packedMeals.compactMap(\.confirmedAt), [morning])
        XCTAssertEqual(space.shops, [shop])
    }

    func testMeasuredBasketLunchHonorsExistingHoldAndProtectsOtherPortions() throws {
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone))
        let paid = DinnerAccessContext(scope: .local(workspaceID: kitchen), actorID: "A", shopID: shop.id,
            assignedShopperID: "A", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 1,
            verifiedAt: evening, validUntil: evening.addingTimeInterval(60))
        let dates = try PackedMeal.days(at: evening, zone: zone, paid: true)
        var state = DinnerPlanningState()
        var changes = [DinnerLedgerChange]()
        for (index, name) in ["Beans", "Rice", "Soup"].enumerated() {
            let recipe = AcceptedDinner(id: UUID(), template: .init(title: name, servings: try Rational(3),
                ingredients: [.init(name: name, quantity: .init(amount: .one, unit: .cup, originalLiteral: "1 cup"))]),
                acceptedAt: evening)
            try state.accept(recipe, access: paid, at: evening)
            var cook = PlannedDinner(acceptedDinnerID: recipe.id, template: recipe.template, day: dates[index])
            cook.lunchHold = ServingGroup(name: "Lunches", servings: try Rational(2), isProtected: true)
            changes.append(.choose(cook))
        }
        let preview = try DinnerPlanningEngine.preview(changes: changes, tool: .threeDinnerBasket,
            ledger: shop, state: state, access: paid, phase: .draft, at: evening)
        _ = try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: paid, phase: .draft, at: evening)
        var space = LedgerWorkspace(shops: [shop], selectedShopID: shop.id, dinnerPlanning: state)
        let first = PackedMeal.Slot(day: dates[1], kind: .lunch)
        let second = PackedMeal.Slot(day: dates[1], kind: .lunch, adult: .second)
        let planned = try XCTUnwrap(space.packingDinners(for: first, access: paid, at: evening).first)
        XCTAssertTrue(planned.promised)
        XCTAssertEqual(planned.capacity, 2)
        let measured: PackedMeal.Measurement = { _, week in
            XCTAssertNil(week)
            return .measured(.init(made: .one, holds: []))
        }
        XCTAssertEqual(try space.packingDinners(for: first, access: paid, at: evening, measurement: measured).first?.capacity, 1)
        XCTAssertEqual(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in
            .measured(.init(made: .one, holds: [.lunch(.one)]))
        }).first?.capacity, 1)
        XCTAssertTrue(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in
            .measured(.init(made: .one, holds: [.other(.one)]))
        }).isEmpty)
        XCTAssertTrue(try space.packingDinners(for: first, access: paid, at: evening, measurement: { _, _ in .unavailable }).isEmpty)
        var meal = lunch
        meal.dinner = planned
        try space.updatePacking(.save(meal), slot: first, owner: owner, expectedRevision: nil,
                                access: paid, at: evening, measurement: measured)
        XCTAssertThrowsError(try space.updatePacking(.save(meal), slot: second, owner: owner, expectedRevision: nil,
                                                     access: paid, at: evening, measurement: measured))
        XCTAssertEqual(space.shops, [shop])
        XCTAssertEqual(space.dinnerPlanning, state)
    }
}
