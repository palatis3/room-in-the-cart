import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class TwoHomeShoppingTests: XCTestCase {
    func testReviewedChecklistKeepsDuplicateNamesInSeparateBagsAndRejectsStaleOrMissingOwners() throws {
        var a = ShoppingLedger(title: "Groceries")
        var b = ShoppingLedger(title: "Groceries")
        let first = try a.addManualLine(name: "Milk", quantity: nil, notes: "Private instructions")
        let second = try b.addManualLine(name: "Milk", quantity: nil)
        let coffee = try b.addManualLine(name: "Coffee", quantity: nil)
        let missed = try b.addManualLine(name: "Bread", quantity: nil)
        let workspace = LedgerWorkspace(shops: [a, b], selectedShopID: a.id)
        let owner = UUID()
        let walk = try XCTUnwrap(TwoHomeShopping(workspace: workspace, workspaceID: owner, revision: 8,
            first: a.id, second: b.id, names: [a.id: "Private alias", b.id: "Private alias"]))
        func copy(_ id: UUID, in source: LedgerWorkspace, adult: Bool = true) -> TwoHomeShopping.Checklist? {
            walk.checklist(for: id, in: source, workspaceID: owner, revision: 8, adultAuthorized: adult)
        }
        let milkA = TwoHomeShopping.Row.ID(shop: a.id, line: first)
        let milkB = TwoHomeShopping.Row.ID(shop: b.id, line: second)
        let coffeeB = TwoHomeShopping.Row.ID(shop: b.id, line: coffee)
        for id in [milkA, milkB, coffeeB] { walk.toggle(id) }
        walk.setPrice("17.31", for: milkA)
        walk.advance()
        walk.toggle(milkA)
        XCTAssertNil(copy(a.id, in: workspace))
        walk.toggle(milkB)
        walk.toggle(coffeeB)
        walk.advance()
        let one = try XCTUnwrap(copy(a.id, in: workspace))
        let two = try XCTUnwrap(copy(b.id, in: workspace))
        XCTAssertNotEqual(one.source, two.source)
        XCTAssertNotEqual(one.bag, two.bag)
        XCTAssertEqual(one.items.map(\.id), [milkA])
        XCTAssertEqual(Set(two.items.map(\.id)), [milkB, coffeeB])
        XCTAssertNil(two.text(for: []))
        XCTAssertNil(two.text(for: [milkA, milkB]))
        XCTAssertNil(two.text(for: [.init(shop: b.id, line: missed)]))
        let text = try XCTUnwrap(one.text(for: [milkA]))
        XCTAssertTrue(text.contains("Milk"))
        for value in ["Private", "Groceries", "17.31", owner.uuidString, "Coffee", "Bread"] {
            XCTAssertFalse(text.contains(value))
        }
        let onlyCoffee = try XCTUnwrap(two.text(for: [coffeeB]))
        XCTAssertTrue(onlyCoffee.contains("Coffee"))
        XCTAssertFalse(onlyCoffee.contains("Milk"))
        XCTAssertNil(copy(b.id, in: workspace, adult: false))
        XCTAssertNil(copy(UUID(), in: workspace))
        XCTAssertNil(walk.checklist(for: b.id, in: workspace, workspaceID: UUID(), revision: 8, adultAuthorized: true))
        XCTAssertNil(walk.checklist(for: b.id, in: workspace, workspaceID: owner, revision: 9, adultAuthorized: true))
        var changed = workspace
        changed.shops.removeLast()
        XCTAssertNil(copy(a.id, in: changed))
        XCTAssertNil(copy(b.id, in: changed))
        changed.shops += [b, b]
        XCTAssertNil(copy(b.id, in: changed))
        XCTAssertNil(TwoHomeShopping(workspace: changed, workspaceID: owner, revision: 8, first: a.id, second: b.id))
        changed = workspace
        changed.shops[1].title = "Different owner"
        XCTAssertNil(copy(b.id, in: changed))
        changed = workspace
        try changed.shops[1].setChecked(lineID: second, checked: true)
        XCTAssertNil(copy(b.id, in: changed))
        XCTAssertNil(copy(a.id, in: changed))
        XCTAssertEqual(workspace.shops, [a, b])
        walk.back()
        XCTAssertNil(copy(b.id, in: workspace))
    }

    func testTwoMilksKeepTheirOwnBagsPricesAndCurrency() throws {
        var first = ShoppingLedger(title: "Groceries", basis: ShopBasis(currency: .usd))
        var second = ShoppingLedger(title: "Groceries", basis: ShopBasis(currency: .mxn))
        let mine = try first.addManualLine(name: "Milk", quantity: nil)
        let moms = try second.addManualLine(name: "Milk", quantity: nil)
        let rice = try second.addManualLine(name: "Rice", quantity: nil)
        _ = try first.addManualLine(name: "Bread", quantity: nil)
        var workspace = LedgerWorkspace(shops: [first, second], selectedShopID: first.id)
        for shop in workspace.shops {
            let aisle = shop.id == first.id ? "Chilled" : "CHILLED"
            try workspace.listLayout.setDepartment(aisle, for: XCTUnwrap(shop.lines.first), in: shop, remember: false)
        }
        let original = workspace
        let walk = try XCTUnwrap(TwoHomeShopping(workspace: workspace, workspaceID: UUID(), revision: 1,
            first: first.id, second: second.id, names: [first.id: "Me", second.id: "Mamá"]))
        let dairy = try XCTUnwrap(walk.aisles.first { $0.id == "Chilled" })
        XCTAssertEqual(dairy.rows.map(\.grocery.name), ["Milk", "Milk"])
        XCTAssertEqual(dairy.rows.map(\.home.name), ["Me", "Mamá"])
        XCTAssertEqual(dairy.rows.map(\.id.line), [mine, moms])
        let milkA = dairy.rows[0].id
        let milkB = dairy.rows[1].id
        let riceB = TwoHomeShopping.Row.ID(shop: second.id, line: rice)
        walk.toggle(.init(shop: first.id, line: moms))
        XCTAssertFalse(walk.canAdvance)
        walk.toggle(milkA)
        XCTAssertEqual(walk.picked, [milkA])
        walk.setPrice("3.09", for: milkA)
        walk.toggle(milkB)
        walk.toggle(riceB)
        walk.setPrice("28.505", for: milkB)
        walk.advance()
        XCTAssertEqual(walk.stage, .picking)
        XCTAssertEqual(walk.invalid, [milkB])
        walk.setPrice("28.50", for: milkB)
        walk.advance()
        XCTAssertEqual(walk.stage, .checking)
        walk.toggle(milkA)
        walk.toggle(riceB)
        walk.advance()
        XCTAssertEqual(walk.stage, .checking)
        XCTAssertEqual(walk.checked, [milkA, riceB])
        walk.toggle(milkB)
        walk.advance()
        XCTAssertEqual(walk.stage, .summary)
        let a = walk.summary(for: walk.homes[0])
        let b = walk.summary(for: walk.homes[1])
        XCTAssertEqual(a.subtotal, Money(minorUnits: 309, currency: .usd))
        XCTAssertEqual(b.subtotal, Money(minorUnits: 2850, currency: .mxn))
        XCTAssertEqual(a.missed.map(\.grocery.name), ["Bread"])
        XCTAssertTrue(b.missed.isEmpty)
        XCTAssertEqual(b.unpriced, 1)
        XCTAssertEqual(a.unpriced, 0)
        walk.back()
        walk.back()
        walk.toggle(milkB)
        XCTAssertNil(walk.prices[milkB])
        XCTAssertFalse(walk.checked.contains(milkB))
        XCTAssertNil(walk.summary(for: walk.homes[1]).subtotal)
        walk.toggle(milkB)
        walk.setPrice("0.00", for: milkB)
        XCTAssertEqual(walk.summary(for: walk.homes[1]).subtotal, Money(minorUnits: 0, currency: .mxn))
        walk.advance()
        XCTAssertFalse(walk.canAdvance)
        XCTAssertEqual(workspace, original)
    }

    func testRemainingItemsRespectEachListAndWorkspaceBoundary() throws {
        var first = ShoppingLedger(title: "Casa")
        var second = ShoppingLedger(title: "Casa")
        let milk = try first.addManualLine(name: "Leche", quantity: .init(amount: try Rational(3), unit: .count, originalLiteral: "3"))
        try first.pickPart(lineID: milk, amount: .one, expectedRevision: first.revisionID)
        let done = try first.addManualLine(name: "Pan", quantity: nil)
        try first.setChecked(lineID: done, checked: true)
        let pantry = try first.addManualLine(name: "Arroz", quantity: nil)
        let skipped = try second.addManualLine(name: "Frijoles", quantity: nil)
        try second.markUnavailable(lineID: skipped, expectedRevision: second.revisionID)
        let fresh = try second.addManualLine(name: "Manzanas", quantity: nil)
        let workspace = LedgerWorkspace(shops: [first, second], selectedShopID: first.id)
        let owner = UUID()
        func make(_ other: UUID, excluding hidden: Set<UUID>) -> TwoHomeShopping? {
            TwoHomeShopping(workspace: workspace, workspaceID: owner, revision: 14, first: first.id, second: other,
                            coveredOnFirst: hidden)
        }
        XCTAssertNil(make(first.id, excluding: []))
        XCTAssertNil(make(UUID(), excluding: []))
        XCTAssertNil(make(second.id, excluding: [milk, pantry]))
        let walk = try XCTUnwrap(make(second.id, excluding: [pantry]))
        let rows = walk.aisles.flatMap(\.rows)
        XCTAssertEqual(Set(rows.map(\.id.line)), [milk, fresh])
        XCTAssertEqual(rows.first(where: { $0.id.line == milk })?.grocery.amount,
                       ledgerQuantity(try first.outstandingQuantity(forLineID: milk)))
        XCTAssertNotEqual(walk.homes[0].name, walk.homes[1].name)
        XCTAssertTrue(walk.isCurrent(workspaceID: owner, revision: 14, selected: first.id))
        XCTAssertFalse(walk.isCurrent(workspaceID: UUID(), revision: 14, selected: first.id))
        XCTAssertFalse(walk.isCurrent(workspaceID: nil, revision: 14, selected: first.id))
        XCTAssertFalse(walk.isCurrent(workspaceID: owner, revision: 15, selected: first.id))
        XCTAssertFalse(walk.isCurrent(workspaceID: owner, revision: 14, selected: second.id))
    }

    func testEditedRiceAndPastCookOmissionsRequireReviewInTheSecondBag() throws {
        let workspaceID = UUID()
        var first = ShoppingLedger(title: "Home")
        var second = ShoppingLedger(title: "Mamá", basis: ShopBasis(currency: .usd))
        let milk = try first.addManualLine(name: "Milk", quantity: nil)
        let one = Quantity(amount: .one, unit: .cup, originalLiteral: "1")
        let four = Quantity(amount: try Rational(4), unit: .cup, originalLiteral: "4")
        let beans = try second.addManualLine(name: "Beans", quantity: nil)
        let rice = try second.addManualLine(name: "Rice", quantity: one)
        let need = StockNeed(id: rice, foodID: rice, name: "Rice", amount: one, priority: .required)
        let lot = ConfirmedStockLot(id: UUID(), foodID: rice, name: "Rice", usable: one, confirmedAt: Date(), source: .pantry)
        let evidence = LedgerPackStockEvidence(sourceWorkspaceID: UUID(), journeyID: second.id, journeyRevision: 1,
            basketRevisionID: UUID(), shopRevisionID: second.revisionID, lineID: rice, listNeedIDs: [need.id],
            lots: [lot], needs: [need], reservations: [])
        let requirement = try LedgerPackRequirement.review(shop: second, lineID: rice)
        let request = ComparisonRequest(itemName: requirement.name, needed: requirement.quantity,
            confirmedAtHome: try evidence.confirmedQuantity(for: requirement), protectedAmount: requirement.protectedQuantity,
            offerA: PackOffer(id: "a", label: "At home", usableQuantity: one, price: Money(minorUnits: 100)))
        let decision = try LedgerPackSelection(workspaceID: workspaceID, shop: second, lineID: rice,
            request: request, selectedOfferID: "a", at: Date(), source: "Pantry", stockEvidence: evidence)
        XCTAssertTrue(decision.isNoPurchase)
        let source = try XCTUnwrap(second.contributions(forLineID: rice).first)
        try second.updateContribution(contributionID: source.id, quantity: four, notes: "")
        XCTAssertFalse(try decision.isCurrent(in: second, workspaceID: workspaceID, currentStockEvidence: evidence))
        let workspace = LedgerWorkspace(shops: [first, second], selectedShopID: first.id, packSelections: [decision])
        let walk = try XCTUnwrap(TwoHomeShopping(workspace: workspace, workspaceID: workspaceID, revision: 5,
            first: first.id, second: second.id, review: [second.id: [beans]]))
        let riceID = TwoHomeShopping.Row.ID(shop: second.id, line: rice)
        let beansID = TwoHomeShopping.Row.ID(shop: second.id, line: beans)
        let milkID = TwoHomeShopping.Row.ID(shop: first.id, line: milk)
        XCTAssertEqual(walk.aisles.flatMap(\.rows).first { $0.id == riceID }?.grocery.amount, ledgerQuantity(four))
        walk.toggle(milkID)
        XCTAssertEqual(walk.pending, [riceID, beansID])
        walk.toggleSkip(beansID)
        walk.advance()
        XCTAssertEqual(walk.stage, .picking)
        walk.toggle(riceID)
        XCTAssertTrue(walk.canAdvance)
        walk.toggle(riceID)
        XCTAssertFalse(walk.canAdvance)
        walk.toggleSkip(riceID)
        walk.advance()
        walk.toggle(milkID)
        walk.advance()
        XCTAssertEqual(walk.stage, .summary)
        XCTAssertEqual(Set(walk.summary(for: walk.homes[1]).missed.map(\.id)), [riceID, beansID])
    }
}
