import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class ListCostTests: XCTestCase {
    private func price(_ cents: Int64) -> Money { Money(minorUnits: cents, currency: .usd) }

    private func quantity(_ count: Int64) throws -> Quantity {
        Quantity(amount: try Rational(count), unit: .count, originalLiteral: String(count))
    }

    private func rough(_ cents: Int64, _ lineID: UUID, in workspace: inout LedgerWorkspace) throws {
        let shop = try XCTUnwrap(workspace.shops.first { $0.id == workspace.selectedShopID })
        try workspace.setListEstimate(price(cents), lineID: lineID, shopID: shop.id, expectedRevision: shop.revisionID)
    }

    func testUnknownPricesDoNotLookLikeFreeGroceriesInPartialPesoEstimate() throws {
        func pesos(_ amount: Int64) -> Money { Money(minorUnits: 100 * amount, currency: .mxn) }
        var shop = ShoppingLedger(basis: .init(cap: pesos(50), currency: .mxn))
        let milk = try shop.addManualLine(name: "Leche", quantity: nil)
        let eggs = try shop.addManualLine(name: "Huevos", quantity: nil)
        _ = try shop.addManualLine(name: "Avena", quantity: nil)
        let unknown = ListCost(shop: shop, layout: .init())
        XCTAssertEqual(unknown.breakdown, "")
        XCTAssertNil(unknown.marginBeforeUnknowns)
        try shop.setChecked(lineID: milk, checked: true)
        try shop.recordPickedPrice(lineID: milk, expectedRevision: shop.revisionID, total: pesos(32),
                                   membership: false, weighted: false, conditionsConfirmed: true)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let partial = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(partial.breakdown, listCostFormat("Priced items in cart · %@", moneyText(pesos(32))))
        XCTAssertEqual(partial.title, listCostFormat("Partial subtotal · %@", moneyText(pesos(32))))
        XCTAssertEqual(partial.missing, 2)
        XCTAssertEqual(partial.marginBeforeUnknowns, pesos(18))
        try workspace.setListEstimate(pesos(0), lineID: eggs, shopID: shop.id, expectedRevision: shop.revisionID)
        let explicitZero = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(explicitZero.missing, 1)
        XCTAssertTrue(explicitZero.breakdown.contains(moneyText(pesos(0))))
    }

    func testHalfPickedGroceryKeepsOneRemainderAndCountsEachMissingItemOnce() throws {
        var shop = ShoppingLedger(basis: .init(cap: price(4_000), currency: .usd, knownFees: price(100)))
        let apples = try shop.addManualLine(name: "Apples", quantity: quantity(4))
        let rice = try shop.addManualLine(name: "Dry rice", quantity: nil)
        _ = try shop.addManualLine(name: "Milk", quantity: nil)
        _ = try shop.addManualLine(name: "Eggs", quantity: nil)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        try rough(4_000, apples, in: &workspace)
        try rough(300, rice, in: &workspace)
        try shop.pickPart(lineID: apples, amount: Rational(2), expectedRevision: shop.revisionID)
        try shop.recordPickedPrice(lineID: apples, expectedRevision: shop.revisionID,
                                   total: price(2_000), membership: true, weighted: false, conditionsConfirmed: false)
        let uncertain = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(uncertain.missing, 3)
        XCTAssertEqual(uncertain.subtotal, price(2_300))
        XCTAssertEqual(uncertain.marginBeforeUnknowns, price(1_600))
        XCTAssertEqual(uncertain.breakdown, listCostFormat("Estimates entered for items left · %@", moneyText(price(2_300))))
        try shop.recordPickedPrice(lineID: apples, expectedRevision: shop.revisionID,
                                   total: price(2_000), membership: true, weighted: false, conditionsConfirmed: true,
                                   discount: price(200))
        let cost = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(cost.picked, price(1_800))
        XCTAssertEqual(cost.remaining, price(2_300))
        XCTAssertEqual(cost.subtotal, price(4_100))
        XCTAssertEqual(cost.overage, price(200))
        XCTAssertNil(cost.marginBeforeUnknowns)
        XCTAssertEqual(cost.rows.filter(\.needsPrice).map(\.line.name), ["Milk", "Eggs"])
        XCTAssertEqual(cost.rows.count, 4)
        try shop.pickPart(lineID: apples, amount: Rational(2), expectedRevision: shop.revisionID)
        let finished = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertNil(finished.rows.first?.estimate)
        XCTAssertEqual(finished.missing, 3, "The previous pick no longer covers the new quantity.")
        XCTAssertEqual(finished.subtotal, price(300))
        let original = workspace.listLayout.layout(for: shop)
        XCTAssertEqual(original.wholeLineEstimate(for: try XCTUnwrap(shop.lines.first), in: shop), price(4_000))
    }

    func testCountedContainersRoundOnlyOnceAndDoNotInventFoodAmounts() throws {
        var shop = ShoppingLedger(basis: .init(currency: .usd))
        let importRows = try shop.stageImport(text: "2 cartons of milk", reviewPackageCounts: true)
        try shop.commitImport(importRows)
        let milk = try XCTUnwrap(shop.lines.first?.id)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        try rough(501, milk, in: &workspace)
        try shop.pickPackages(lineID: milk, packages: .init(count: 1, kind: .carton), expectedRevision: shop.revisionID)
        let cost = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(cost.remaining, price(251))
        XCTAssertEqual(cost.missing, 1)
        XCTAssertNil(cost.rows.first?.requested)
        XCTAssertEqual(cost.rows.first?.remaining, .one)
        workspace.shops[0] = shop
        try rough(215, milk, in: &workspace)
        try shop.pickPackages(lineID: milk, packages: .init(count: 1, kind: .carton), expectedRevision: shop.revisionID)
        XCTAssertNil(workspace.listLayout.layout(for: shop).wholeLineEstimate(for: try XCTUnwrap(shop.lines.first), in: shop))
    }

    func testPesoEstimateKeepsTheConfirmedWeightRateSeparateFromTheRemainder() throws {
        var shop = ShoppingLedger(basis: .init(currency: .mxn))
        let weight = Quantity(amount: try Rational(2), unit: .kilogram, originalLiteral: "2 kg")
        let line = try shop.addManualLine(name: "Papas", quantity: weight)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        try workspace.setListEstimate(Money(minorUnits: 6_000, currency: .mxn), lineID: line,
                                      shopID: shop.id, expectedRevision: shop.revisionID)
        try shop.pickPart(lineID: line, amount: Rational(3, 4), expectedRevision: shop.revisionID)
        let measured = Quantity(amount: try Rational(750), unit: .gram, originalLiteral: "750 g")
        let shelf = PickedShelfPrice(rate: Money(minorUnits: 2_800, currency: .mxn), unit: .kilogram, measured: measured)
        try shop.recordPickedPrice(lineID: line, expectedRevision: shop.revisionID, total: shelf.lineTotal(),
                                   membership: false, weighted: true, conditionsConfirmed: true, shelf: shelf)
        let cost = ListCost(shop: shop, layout: workspace.listLayout)
        XCTAssertEqual(cost.picked, Money(minorUnits: 2_100, currency: .mxn))
        XCTAssertEqual(cost.remaining, Money(minorUnits: 3_750, currency: .mxn))
        XCTAssertEqual(cost.subtotal, Money(minorUnits: 5_850, currency: .mxn))
        XCTAssertEqual(cost.missing, 0)
        XCTAssertEqual(shop.priceForCurrentPick(lineID: line)?.shelf, shelf)
    }

    func testWholePackEstimateDoesNotProrateTheLastHundredGramsAfterRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        cleanup.track(model)
        await model.open()
        let workspaceID = try XCTUnwrap(model.sourceWorkspaceID)
        var shop = ShoppingLedger(basis: .init(currency: .usd))
        let request = Quantity(amount: try Rational(600), unit: .gram, originalLiteral: "600 g")
        let line = try shop.addManualLine(name: "Beans", quantity: request)
        let requirement = try LedgerPackRequirement.review(shop: shop, lineID: line)
        let pack = Quantity(amount: try Rational(500), unit: .gram, originalLiteral: "500 g")
        let offer = PackOffer(id: "a", label: "Bag", usableQuantity: pack, price: price(200))
        let comparison = ComparisonRequest(itemName: requirement.name, needed: requirement.quantity,
                                           protectedAmount: requirement.protectedQuantity, offerA: offer, currency: .usd)
        let selection = try LedgerPackSelection(workspaceID: workspaceID, shop: shop, lineID: line, request: comparison,
                                                selectedOfferID: "a", at: Date(), source: "Shelf")
        let total = try XCTUnwrap(selection.selectedResult.totalCost)
        XCTAssertEqual(total, price(400))
        let saved = await model.change(key: "plan-whole-bags") { workspace in
            workspace.shops = [shop]
            workspace.selectedShopID = shop.id
            try workspace.recordPackSelection(selection, workspaceID: workspaceID)
            try workspace.setListEstimate(total, lineID: line, shopID: shop.id, expectedRevision: shop.revisionID, wholePacks: true)
        }
        XCTAssertTrue(saved)
        let planned = ListCost(shop: shop, layout: model.workspace.listLayout)
        XCTAssertEqual(planned.remaining, price(400))
        XCTAssertEqual(planned.rows.first?.usesWholePacks, true)
        let picked = await model.editShop(key: "pick-one-bag", shopID: shop.id) { current in
            try current.pickPart(lineID: line, amount: Rational(500), expectedRevision: current.revisionID)
            try current.recordPickedPrice(lineID: line, expectedRevision: current.revisionID, total: price(200),
                                          membership: false, weighted: false, conditionsConfirmed: true)
        }
        XCTAssertTrue(picked)
        let reopened = LedgerModel(databaseURL: url)
        cleanup.track(reopened)
        await reopened.open()
        let cost = ListCost(shop: try XCTUnwrap(reopened.shop), layout: reopened.workspace.listLayout)
        XCTAssertEqual(cost.rows.first?.remaining, try Rational(100))
        XCTAssertNil(cost.rows.first?.estimate)
        XCTAssertEqual(cost.subtotal, price(200))
        XCTAssertEqual(cost.missing, 1)
    }

    func testPrivateEstimateSurvivesReopenButNeverBecomesPriceEvidenceOrTravelsWithHandoff() throws {
        var shop = ShoppingLedger(basis: .init(currency: .usd))
        let line = try shop.addManualLine(name: "Milk", quantity: nil)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        XCTAssertEqual(workspace.ledgerDocumentVersion, 1)
        try rough(475, line, in: &workspace)
        XCTAssertEqual(workspace.ledgerDocumentVersion, 2)
        XCTAssertEqual(workspace.shops.first, shop)
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(ListCost(shop: shop, layout: restored.listLayout).subtotal, price(475))
        XCTAssertEqual(ListCost(shop: shop, layout: restored.listLayout.scoped(to: shop)).missing, 1)
        XCTAssertEqual(TripHandoffRow.outstanding(in: shop).first?.text(includePack: true), "Milk")
        XCTAssertNil(shop.priceForCurrentPick(lineID: line))
        XCTAssertThrowsError(try workspace.setListEstimate(Money(minorUnits: 475, currency: .mxn),
                            lineID: line, shopID: shop.id, expectedRevision: shop.revisionID))
        XCTAssertThrowsError(try workspace.setListEstimate(price(475), lineID: line, shopID: shop.id, expectedRevision: UUID()))
        try shop.updateLine(lineID: line, name: "Oat milk", notes: "", aisle: "")
        XCTAssertEqual(ListCost(shop: shop, layout: restored.listLayout).missing, 1)
        try workspace.setListEstimate(nil, lineID: line, shopID: shop.id, expectedRevision: workspace.shops[0].revisionID)
        XCTAssertEqual(workspace.ledgerDocumentVersion, 1)
    }

    func testHistoryRequiresExactFormSizeCurrencyAndOrdinaryDatedPick() throws {
        let date = Date(timeIntervalSince1970: 1_789_000_000)
        func previous(_ name: String, count: Int64 = 2, currency: Currency = .usd, discount: Int64? = nil,
                      seconds: Double = -60) throws -> ShoppingLedger {
            var old = ShoppingLedger(basis: .init(branch: "Mercado", currency: currency))
            let id = try old.addManualLine(name: name, quantity: quantity(count))
            try old.setChecked(lineID: id, checked: true, at: date.addingTimeInterval(seconds))
            try old.recordPickedPrice(lineID: id, expectedRevision: old.revisionID, total: Money(minorUnits: 325, currency: currency),
                                      membership: false, weighted: false, conditionsConfirmed: true, discount: discount.map(price))
            return old
        }
        var current = ShoppingLedger(basis: .init(currency: .usd))
        _ = try current.addManualLine(name: "Apples", quantity: quantity(2))
        let row = try XCTUnwrap(ListCost(shop: current, layout: .init()).rows.first)
        var workspace = try LedgerWorkspace(shops: [current, previous("Green apples"), previous("Apples", count: 3),
                                                   previous("Apples", currency: .mxn), previous("Apples", discount: 25),
                                                   previous("Apples", seconds: 60)], selectedShopID: current.id)
        XCTAssertNil(ListCost.previousPrice(for: row, in: workspace, asOf: date))
        workspace.shops.append(try previous("Apples", seconds: -120))
        let past = try XCTUnwrap(ListCost.previousPrice(for: row, in: workspace, asOf: date))
        XCTAssertEqual(past.total, price(325))
        XCTAssertEqual(past.date, date.addingTimeInterval(-120))
        XCTAssertEqual(past.store, "Mercado")
        XCTAssertEqual(past.quantity.amount, try Rational(2))
        XCTAssertNil(row.estimate)
    }

    func testProposalHonorsProtectedNeedsDinnerAndPantryReview() throws {
        var shop = ShoppingLedger(basis: .init(cap: price(100), currency: .usd))
        _ = try shop.chooseMeal(MealTemplate(title: "Wraps", ingredients: [.init(name: "Tortillas", quantity: quantity(2))]))
        _ = try shop.addProtectedNeed(name: "Milk", quantity: quantity(1), purpose: "Lunch")
        let treat = try shop.addManualLine(name: "Cookies", quantity: nil)
        let covered = try shop.addManualLine(name: "Carrots", quantity: nil)
        let pending = try shop.addManualLine(name: "Rice", quantity: nil)
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        for row in shop.lines { try rough(400, row.id, in: &workspace) }
        let cost = ListCost(shop: shop, layout: workspace.listLayout, covered: [covered], pending: [pending])
        XCTAssertEqual(cost.remaining, price(1_200))
        XCTAssertEqual(cost.missing, 1)
        XCTAssertNil(cost.suggestion(flexible: []))
        XCTAssertEqual(cost.suggestion(flexible: Set(shop.lines.map(\.id)))?.id, treat)
        XCTAssertNil(cost.suggestion(flexible: Set(shop.lines.map(\.id)).subtracting([treat])))
        XCTAssertEqual(workspace.shops.first, shop)
    }

    func testShelfHasFiveOneTapGroceriesAndDefersToRecentSpellingWithoutDuplicates() throws {
        var shop = ShoppingLedger()
        for _ in 0..<5 {
            let choices = GroceryStarterShelf.available(recent: [], listed: shop.lines.map(\.name))
            let first = try XCTUnwrap(choices.quick.first)
            let preview = try XCTUnwrap(QuickGrocery.stage(first.name, in: shop))
            try shop.commitImport(preview)
            XCTAssertNil(try QuickGrocery.stage(first.name, in: shop))
        }
        XCTAssertEqual(shop.lines.count, 5)
        XCTAssertTrue(shop.lines.allSatisfy { !$0.isChecked })
        let history = GroceryStarterShelf.available(recent: ["hUeVos", "Eggs", "Red pears", "Blueberries", "Grapes",
                                                              "Peaches", "Limes", "Lemons"], listed: ["LECHE"])
        XCTAssertEqual(history.quick.map(\.name), ["hUeVos", "Red pears", "Blueberries", "Grapes", "Peaches"])
        XCTAssertFalse(history.byAisle.contains { $0.id == "milk" })
        let forms = GroceryStarterShelf.available(recent: [], listed: ["arroz cocido"])
        XCTAssertTrue(forms.byAisle.contains { $0.id == "dryRice" })
        XCTAssertFalse(forms.byAisle.contains { $0.id == "cookedRice" })
        for item in GroceryStarterShelf.items {
            XCTAssertNotNil(try QuickGrocery.stage(item.name, in: ShoppingLedger()), item.name)
            XCTAssertEqual(GroceryDepartment.suggested(for: item.name), item.aisle)
        }
    }
}
