import XCTest
@testable import CoreDomain

final class CartBudgetPlanTests: XCTestCase {
    private func quantity(_ value: Int64, _ unit: UnitOfMeasure = .count) throws -> Quantity {
        Quantity(amount: try Rational(value), unit: unit, originalLiteral: String(value))
    }

    private func add(_ name: String, cents: Int64?, amount: Quantity? = nil, in shop: inout ShoppingLedger) throws -> UUID {
        let id = try shop.addManualLine(name: name, quantity: amount)
        try shop.setChecked(lineID: id, checked: true)
        if let cents {
            let total = Money(minorUnits: cents, currency: shop.basis.currency)
            try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: total,
                                       membership: false, weighted: false, conditionsConfirmed: false)
        }
        return id
    }

    func testFewestLinesThenFewestDeferralsSeparatingLowerPricesFromLaterSpending() throws {
        var shop = ShoppingLedger(basis: ShopBasis(currency: .usd))
        let first = try add("Seltzer", cents: 700, in: &shop)
        let second = try add("Peanuts", cents: 600, in: &shop)
        let third = try add("Oranges", cents: 800, in: &shop)
        let fourth = try add("Coffee", cents: 900, in: &shop)
        let cart = CartBudget(shop: shop)
        let options: [UUID: CartBudget.Option] = [
            first: .later, second: .later, third: .sameAmount(Money(minorUnits: 250)), fourth: .sameAmount(Money(minorUnits: 450))
        ]
        let one = try cart.plan(limit: Money(minorUnits: 2300), options: options)
        XCTAssertEqual(one.changes.map(\.id), [first])
        XCTAssertEqual(one.lowerPrices, .zero)
        XCTAssertEqual(one.deferred.minorUnits, 700)
        let two = try cart.plan(limit: Money(minorUnits: 2000), options: options)
        XCTAssertEqual(two.changes.map(\.id), [third, fourth])
        XCTAssertEqual(two.lowerPrices.minorUnits, 1000)
        XCTAssertEqual(two.deferred, .zero)
        XCTAssertEqual(two.remainingGap, .zero)
        let mixed = try cart.plan(limit: Money(minorUnits: 1750), options: options)
        XCTAssertEqual(mixed.changes.map(\.id), [third, first])
        XCTAssertEqual(mixed.lowerPrices.minorUnits, 550)
        XCTAssertEqual(mixed.deferred.minorUnits, 700)
        XCTAssertEqual(mixed.after.minorUnits, 1750)
        let under = try cart.plan(limit: Money(minorUnits: 3100), options: options)
        XCTAssertTrue(under.changes.isEmpty)
        XCTAssertThrowsError(try shop.applyCartBudgetPlan(under))
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 3000)
    }

    func testSameMealWholePacksAndDeferralCommitTogetherAndUndoAfterReopen() throws {
        func peso(_ amount: Int64) -> Money { Money(minorUnits: amount, currency: .mxn) }
        var shop = ShoppingLedger(basis: ShopBasis(mode: .inStore, cap: peso(1300), currency: .mxn,
                                                   fixedReserve: peso(100), knownFees: peso(100)))
        let need = try quantity(750, .gram)
        _ = try shop.chooseMeal(MealTemplate(title: "Tostadas", ingredients: [.init(name: "Beans", quantity: need)]))
        let beans = try XCTUnwrap(shop.lines.last?.id)
        try shop.setChecked(lineID: beans, checked: true)
        try shop.recordPickedPrice(lineID: beans, expectedRevision: shop.revisionID, total: peso(2000),
                                   membership: true, weighted: false, conditionsConfirmed: true, discount: peso(200))
        let extra = try add("Treat", cents: 300, in: &shop)
        let original = shop
        let cart = CartBudget(shop: shop)
        XCTAssertEqual(CartBudget.savedOverage(in: shop, subtotal: cart.subtotal), peso(900))
        let pack = try quantity(400, .gram)
        let plan = try cart.plan(limit: XCTUnwrap(cart.savedLimit), options: [
            beans: .pack(size: pack, rate: peso(600)), extra: .later
        ])
        XCTAssertEqual(plan.changes.first?.packs, 2)
        XCTAssertEqual(plan.lowerPrices, peso(600))
        XCTAssertEqual(plan.deferred, peso(300))
        XCTAssertEqual(plan.after, peso(1200))
        XCTAssertEqual(plan.remainingGap, peso(0))
        XCTAssertEqual(shop, original)
        try shop.applyCartBudgetPlan(plan)
        shop = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        try shop.validate()
        XCTAssertEqual(shop.revision, original.revision + 1)
        XCTAssertEqual(shop.mealOccurrences, original.mealOccurrences)
        XCTAssertEqual(shop.contributions, original.contributions)
        XCTAssertEqual(shop.pickedCartSubtotal.total, plan.after)
        XCTAssertEqual(try shop.pickedQuantity(forLineID: beans), try quantity(800, .gram))
        XCTAssertEqual(shop.lines.first?.tripPick?.packages, [BasketPackage(count: 2, amountPerPack: pack.amount, unit: pack.unit)])
        XCTAssertNil(shop.priceForCurrentPick(lineID: beans)?.discount)
        XCTAssertEqual(shop.priceForCurrentPick(lineID: beans)?.shelf?.rate, peso(600))
        XCTAssertTrue(shop.isLeftForNextTrip(try XCTUnwrap(shop.lines.last)))
        XCTAssertThrowsError(try shop.applyCartBudgetPlan(plan))
        for id in [beans, extra] { try shop.undoTripChange(lineID: id, expectedRevision: shop.revisionID) }
        XCTAssertEqual(shop.pickedCartSubtotal, original.pickedCartSubtotal)
        XCTAssertEqual(shop.priceForCurrentPick(lineID: beans), original.priceForCurrentPick(lineID: beans))
        let restored = try XCTUnwrap(shop.pickedQuantity(forLineID: beans))
        XCTAssertEqual(restored, try original.pickedQuantity(forLineID: beans))
        XCTAssertEqual(restored.amount, need.amount)
        XCTAssertEqual(restored.unit, need.unit)
    }

    func testReserveIsAlreadySetAsideForSavedAndManuallyEnteredLimits() throws {
        let cap = Money(minorUnits: 5000)
        var shop = ShoppingLedger(basis: ShopBasis(mode: .inStore, cap: cap, currency: .usd,
                                                   fixedReserve: Money(minorUnits: 500)))
        let line = try add("Groceries", cents: 4800, in: &shop)
        let cart = CartBudget(shop: shop)
        XCTAssertNil(CartBudget.savedOverage(in: shop, subtotal: cart.subtotal))
        XCTAssertEqual(try cart.knownGap(limit: cap).minorUnits, -200)
        XCTAssertEqual(try cart.knownGap(limit: Money(minorUnits: 4600)).minorUnits, 200)
        let saved = try cart.plan(limit: cap, options: [line: .later])
        XCTAssertTrue(saved.changes.isEmpty)
        XCTAssertEqual(saved.initialGap.minorUnits, -200)
        let custom = try cart.plan(limit: Money(minorUnits: 4600), options: [line: .sameAmount(Money(minorUnits: 4600))])
        XCTAssertEqual(custom.initialGap.minorUnits, 200)
        XCTAssertEqual(custom.remainingGap.minorUnits, 0)
        try shop.applyCartBudgetPlan(custom)
        XCTAssertEqual(shop.basis.cap, cap)
        XCTAssertEqual(shop.basis.fixedReserve?.minorUnits, 500)
    }

    func testUnresolvedPricesAndPartialFixKeepTheRemainingGapVisible() throws {
        var shop = ShoppingLedger(basis: ShopBasis(cap: Money(minorUnits: 100), capScope: .dinnersOnly, currency: .usd))
        let milk = try add("Milk", cents: nil, in: &shop)
        let rate = try add("Apples", cents: 500, in: &shop)
        try shop.recordPickedPrice(lineID: rate, expectedRevision: shop.revisionID, total: Money(minorUnits: 500),
                                   membership: false, weighted: true, conditionsConfirmed: false)
        let rice = try add("Rice", cents: 800, in: &shop)
        let locked = try add("Formula", cents: 1400, in: &shop)
        let cart = CartBudget(shop: shop)
        XCTAssertNil(cart.savedLimit)
        XCTAssertNil(CartBudget.savedOverage(in: shop, subtotal: cart.subtotal))
        XCTAssertEqual(Set(cart.items.filter { $0.price == nil }.map(\.id)), [milk, rate])
        let cap = Money(minorUnits: 1500)
        XCTAssertThrowsError(try cart.plan(limit: cap, options: [milk: .later]))
        XCTAssertThrowsError(try cart.plan(limit: cap, options: [rate: .sameAmount(.zero)]))
        let plan = try cart.plan(limit: cap, options: [rice: .sameAmount(Money(minorUnits: 450))])
        XCTAssertEqual(plan.remainingGap.minorUnits, 350)
        try shop.applyCartBudgetPlan(plan)
        XCTAssertEqual(shop.pickedCartSubtotal, .init(total: Money(minorUnits: 1850), priced: 2, picked: 4))
        XCTAssertEqual(shop.priceForCurrentPick(lineID: locked)?.includedTotal?.minorUnits, 1400)
        XCTAssertNil(shop.priceForCurrentPick(lineID: rate)?.includedTotal)
        XCTAssertNil(shop.priceForCurrentPick(lineID: milk))
    }

    func testProtectedNeedsAndDinnerIngredientsCannotBePutBack() throws {
        var shop = ShoppingLedger(basis: ShopBasis(currency: .usd))
        let one = try quantity(1)
        _ = try shop.chooseMeal(MealTemplate(title: "Soup", ingredients: [.init(name: "Carrot", quantity: one)],
            servingGroups: [.init(name: "Lunch", servings: .one, isProtected: true)]))
        let lunch = try XCTUnwrap(shop.lines.last?.id)
        _ = try shop.chooseMeal(MealTemplate(title: "Tacos", ingredients: [.init(name: "Tortilla", quantity: one)]))
        let dinner = try XCTUnwrap(shop.lines.last?.id)
        let main = try shop.addManualLine(name: "Tea", quantity: one)
        try shop.setMainTripReason(main, replacing: nil, expectedRevision: shop.revisionID)
        for id in [lunch, dinner, main] {
            try shop.setChecked(lineID: id, checked: true)
            try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: Money(minorUnits: 150),
                                       membership: false, weighted: false, conditionsConfirmed: false)
        }
        let cart = CartBudget(shop: shop)
        for id in [lunch, dinner, main] {
            XCTAssertThrowsError(try cart.plan(limit: .zero, options: [id: .later]))
        }
        for id in [lunch, main] {
            XCTAssertThrowsError(try cart.plan(limit: .zero, options: [id: .sameAmount(.zero)]))
        }
        XCTAssertEqual(try cart.plan(limit: .zero, options: [dinner: .sameAmount(.zero)]).remainingGap.minorUnits, 300)
    }

    func testInitialOptionsUseFlexiblePicksAndOnlyCurrentAcceptedPacksInThisWorkspace() throws {
        let id = UUID()
        var shop = ShoppingLedger(basis: ShopBasis(currency: .usd))
        let treat = try add("Treat", cents: 100, in: &shop)
        try shop.setBudgetFlexible(lineID: treat, expectedRevision: shop.revisionID, flexible: true)
        let cereal = try add("Cereal", cents: 800, amount: quantity(600, .gram), in: &shop)
        let requirement = try LedgerPackRequirement.review(shop: shop, lineID: cereal)
        let size = try quantity(300, .gram)
        let rate = Money(minorUnits: 275)
        let selected = PackOffer(id: "b", label: "Cereal", usableQuantity: size, price: rate)
        let other = PackOffer(id: "a", label: "Cereal", usableQuantity: size, price: Money(minorUnits: 125))
        let request = ComparisonRequest(itemName: requirement.name, needed: requirement.quantity,
            protectedAmount: requirement.protectedQuantity, offerA: other, offerB: selected, currency: .usd)
        let selection = try LedgerPackSelection(workspaceID: id, shop: shop, lineID: cereal, request: request,
                                                selectedOfferID: "b", at: Date(), source: "Shelf")
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        try workspace.recordPackSelection(selection, workspaceID: id)
        let cart = CartBudget(shop: shop)
        XCTAssertEqual(cart.initialOptions(in: workspace, workspaceID: id), [treat: .later, cereal: .pack(size: size, rate: rate)])
        XCTAssertEqual(cart.initialOptions(in: workspace, workspaceID: UUID()), [treat: .later])
        try shop.startShoppingStop(named: "Next store", expectedRevision: shop.revisionID)
        workspace.shops = [shop]
        XCTAssertEqual(CartBudget(shop: shop).initialOptions(in: workspace, workspaceID: id), [treat: .later])
    }

    func testChangedPriceWrongCurrencyAndIncompatiblePackRejectEntirePlan() throws {
        var shop = ShoppingLedger(basis: ShopBasis(currency: .usd))
        let cheese = try add("Cheese", cents: 1500, amount: quantity(1, .pound), in: &shop)
        let snack = try add("Snack", cents: 500, in: &shop)
        let cart = CartBudget(shop: shop)
        let foreign = Money(minorUnits: 100, currency: .mxn)
        XCTAssertThrowsError(try cart.plan(limit: foreign, options: [:]))
        XCTAssertThrowsError(try cart.plan(limit: .zero, options: [cheese: .sameAmount(foreign)]))
        XCTAssertThrowsError(try cart.plan(limit: .zero, options: [cheese: .pack(size: quantity(1, .liter), rate: .zero)]))
        XCTAssertThrowsError(try cart.plan(limit: .zero, options: [cheese: .pack(size: quantity(1, .ounce), rate: Money(minorUnits: 100))]))
        let plan = try cart.plan(limit: .zero, options: [cheese: .sameAmount(Money(minorUnits: 1400)), snack: .later])
        try shop.recordPickedPrice(lineID: cheese, expectedRevision: shop.revisionID, total: Money(minorUnits: 1600),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        let modified = shop
        XCTAssertThrowsError(try shop.applyCartBudgetPlan(plan))
        XCTAssertEqual(shop, modified)
    }
}
