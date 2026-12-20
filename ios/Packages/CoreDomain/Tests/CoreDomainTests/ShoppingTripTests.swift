import XCTest
@testable import CoreDomain

final class ShoppingTripTests: XCTestCase {
    func testCheckAndUndoRestorePartialPackPriceWithoutChangingOtherRows() throws {
        var shop = ShoppingLedger(basis: .init(currency: .usd))
        let batch = try shop.stageImport(text: "2 × 15 oz beans\n1 × 8 oz lentils\nLimes", source: .paste)
        try shop.commitImport(batch)
        let beans = batch.lines[0].proposedLineID
        let lentils = batch.lines[1].proposedLineID
        let limes = batch.lines[2].proposedLineID
        let duplicate = try shop.stageImport(text: "2 × 15 oz beans")
        try shop.commitImport(duplicate, decisions: [duplicate.lines[0].id: .mergeDuplicate(beans)])
        try shop.setChecked(lineID: lentils, checked: true)
        try shop.recordPickedPrice(lineID: lentils, expectedRevision: shop.revisionID, total: .init(minorUnits: 250),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.markUnavailable(lineID: limes, expectedRevision: shop.revisionID)
        try shop.pickPart(lineID: beans, amount: Rational(15), expectedRevision: shop.revisionID)
        try shop.recordPickedPrice(lineID: beans, expectedRevision: shop.revisionID, total: .init(minorUnits: 175),
                                   membership: false, weighted: false, conditionsConfirmed: false, discount: .init(minorUnits: 25))
        try shop.attachQuote(.init(basisRevision: shop.basisRevision, ledgerRevision: shop.revision))
        let before = shop
        let partial = try XCTUnwrap(before.lines.first { $0.id == beans })
        let otherRows = before.lines.filter { $0.id != beans }
        XCTAssertEqual(before.pickedCartSubtotal.total.minorUnits, 400)

        try shop.setChecked(lineID: beans, checked: true)
        XCTAssertEqual(shop.revision, before.revision + 1)
        XCTAssertEqual(shop.revisions.last?.parentID, before.revisionID)
        XCTAssertNil(shop.quoteReference)
        XCTAssertEqual(shop.lines.filter { $0.id != beans }, otherRows)
        XCTAssertEqual(shop.contributions, before.contributions)
        XCTAssertEqual(shop.allocations, before.allocations)
        XCTAssertEqual(shop.lines.first { $0.id == beans }?.tripPick?.packages, before.itemPackages[beans])
        XCTAssertNil(shop.priceForCurrentPick(lineID: beans))
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 250)
        let checked = shop
        try shop.setChecked(lineID: beans, checked: true)
        XCTAssertThrowsError(try shop.undoTripChange(lineID: beans, expectedRevision: before.revisionID))
        XCTAssertEqual(shop, checked)

        shop = try reopen(shop)
        try shop.undoTripChange(lineID: beans, expectedRevision: checked.revisionID)
        shop = try reopen(shop)
        XCTAssertEqual(shop.revision, checked.revision + 1)
        XCTAssertEqual(shop.revisions.last?.parentID, checked.revisionID)
        let restored = try XCTUnwrap(shop.lines.first { $0.id == beans })
        XCTAssertNil(restored.tripUndo)
        XCTAssertEqual(restored.tripPick, partial.tripPick)
        XCTAssertEqual(restored.pickedPrice, partial.pickedPrice)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: beans)?.amount, try Rational(15))
        XCTAssertEqual(shop.pickedCartSubtotal, before.pickedCartSubtotal)
        XCTAssertEqual(shop.lines.filter { $0.id != beans }, otherRows)
    }

    func testUncheckingStillRetiresPricesOnInactiveLegacyRows() throws {
        var shop = ShoppingLedger(basis: .init(currency: .usd))
        let batch = try shop.stageImport(text: "Milk\nBread\nRice", source: .paste)
        try shop.commitImport(batch)
        for row in batch.lines {
            try shop.setChecked(lineID: row.proposedLineID, checked: true)
            try shop.recordPickedPrice(lineID: row.proposedLineID, expectedRevision: shop.revisionID, total: .init(minorUnits: 100),
                                       membership: false, weighted: false, conditionsConfirmed: false)
        }
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shop)) as? [String: Any])
        var rows = try XCTUnwrap(archive["lines"] as? [[String: Any]])
        rows[0]["handledAt"] = rows[0]["checkedAt"]
        rows[0]["handledBy"] = "Another shopper"
        rows[1]["trashedAt"] = rows[1]["checkedAt"]
        archive["lines"] = rows
        shop = try JSONDecoder().decode(ShoppingLedger.self, from: JSONSerialization.data(withJSONObject: archive))
        try shop.validate()
        XCTAssertEqual(shop.lines.compactMap(\.pickedPrice).count, 3)
        try shop.setChecked(lineID: batch.lines[2].proposedLineID, checked: false)
        XCTAssertTrue(shop.lines.compactMap(\.pickedPrice).isEmpty)
        XCTAssertTrue(shop.lines[0].isHandled)
        XCTAssertTrue(shop.lines[1].isTrashed)
        XCTAssertFalse(shop.lines[2].isChecked)
    }

    func testTwoStoresShareOneDinnerNeedAndUndoSurvivesRestart() throws {
        var basis = ShopBasis(); basis.branch = "A"
        var shop = ShoppingLedger(basis: basis)
        let need = Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2 tortilla packs")
        let mealID = try shop.chooseMeal(.init(title: "Tacos", ingredients: [.init(name: "Tortilla packs", quantity: need)]))
        let line = try XCTUnwrap(shop.lines.first?.id)
        try shop.setPreferredStores(["A", "B"], lineID: line, expectedRevision: shop.revisionID)
        let reviewed = shop.revisionID
        try shop.pickPart(lineID: line, amount: .one, expectedRevision: reviewed)
        XCTAssertThrowsError(try shop.pickPart(lineID: line, amount: .one, expectedRevision: reviewed))
        XCTAssertEqual(shop.inStorePickedLines.count, 1)
        XCTAssertEqual(shop.pickedCartSubtotal.priced, 0)
        try shop.recordPickedPrice(lineID: line, expectedRevision: shop.revisionID, total: Money(minorUnits: 225),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.markUnavailable(lineID: line, expectedRevision: shop.revisionID)
        XCTAssertEqual(shop.outcomeAtCurrentStop(shop.lines[0]), .unavailable)
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 225)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: line)?.amount, .one)
        let added = try shop.addInStoreFind(name: "Lime", quantity: nil, expectedRevision: shop.revisionID)
        XCTAssertEqual(shop.pickedCartSubtotal.picked, 2)
        XCTAssertTrue(shop.lines[0].eligibleForStop(named: "B"))
        try shop.startShoppingStop(named: "B", expectedRevision: shop.revisionID)
        shop = try reopen(shop)
        XCTAssertNil(shop.outcomeAtCurrentStop(shop.lines[0]))
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: line)?.amount, .one)
        try shop.setChecked(lineID: line, checked: true)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: line)?.amount, .zero)
        XCTAssertNil(shop.priceForCurrentPick(lineID: line))
        shop = try reopen(shop)
        try shop.undoInStore(lineID: line, expectedRevision: shop.revisionID)
        let restored = shop
        XCTAssertFalse(shop.lines[0].canUndoInStore)
        XCTAssertThrowsError(try shop.undoInStore(lineID: line, expectedRevision: shop.revisionID))
        XCTAssertEqual(shop, restored)
        XCTAssertEqual(try shop.pickedQuantity(forLineID: line)?.amount, .one)
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 225)
        XCTAssertEqual(shop.contributions(forLineID: line).first?.source, .meal(occurrenceID: mealID))
        XCTAssertEqual(try shop.quantity(forLineID: line)?.amount, need.amount)
        try shop.undoTripChange(lineID: added, expectedRevision: shop.revisionID)
        XCTAssertTrue(try XCTUnwrap(shop.lines.first { $0.id == added }).isTrashed)
        XCTAssertEqual(try reopen(shop).pickedCartSubtotal.picked, 1)
    }

    func testCorrectionAfterLosingTheUndoSnapshotKeepsPartialPick() throws {
        var shop = ShoppingLedger(basis: .init(branch: "Mercado"))
        let line = try shop.addManualLine(name: "Pears", quantity: .init(amount: Rational(3), unit: .count, originalLiteral: "3"))
        try shop.pickPart(lineID: line, amount: .one, expectedRevision: shop.revisionID)
        try shop.markUnavailable(lineID: line, expectedRevision: shop.revisionID)
        XCTAssertThrowsError(try shop.resumePicking(lineID: line, expectedRevision: shop.revisionID))
        try shop.updateLine(lineID: line, name: "Pears", notes: "Next aisle", aisle: "")
        XCTAssertNil(shop.lines[0].tripUndo)
        XCTAssertEqual(shop.outcomeAtCurrentStop(shop.lines[0]), .unavailable)
        try shop.resumePicking(lineID: line, expectedRevision: shop.revisionID)
        XCTAssertNil(shop.outcomeAtCurrentStop(shop.lines[0]))
        XCTAssertFalse(shop.lines[0].isChecked)
        XCTAssertEqual(try shop.pickedQuantity(forLineID: line)?.amount, .one)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: line)?.amount, try Rational(2))
    }

    func testLegacyCheckAndUnresolvedQuantityCanBeReopenedWithoutInventingStock() throws {
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Cilantro", quantity: nil)
        try shop.setChecked(lineID: id, checked: true)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shop)) as? [String: Any])
        var lines = try XCTUnwrap(json["lines"] as? [[String: Any]])
        for key in ["tripPick", "tripUndo", "stopObservation", "preferredStores"] { lines[0].removeValue(forKey: key) }
        json["lines"] = lines
        shop = try JSONDecoder().decode(ShoppingLedger.self, from: JSONSerialization.data(withJSONObject: json))
        try shop.validate()
        XCTAssertEqual(shop.inStorePickedLines.map(\.id), [id])
        XCTAssertNil(try shop.pickedQuantity(forLineID: id))
        try shop.setChecked(lineID: id, checked: false)
        XCTAssertThrowsError(try shop.pickPart(lineID: id, amount: .one, expectedRevision: shop.revisionID))
        try shop.markUnavailable(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertNil(try shop.outstandingQuantity(forLineID: id))
        try shop.undoTripChange(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertNil(shop.outcomeAtCurrentStop(shop.lines[0]))
        XCTAssertEqual(shop.pickedCartSubtotal.picked, 0)
    }

    func testPhysicalPickAndStandingTransferSurviveNeedEdits() throws {
        var basis = ShopBasis(); basis.branch = "First"
        let source = ShoppingLedger(basis: basis)
        let need = Quantity(amount: try Rational(2), unit: .kilogram, originalLiteral: "2 kg")
        var workspace = LedgerWorkspace(shops: [source], selectedShopID: source.id)
        let item = StandingListItem(row: .init(name: "Flour", quantity: need), stores: ["First", "Second"])
        try workspace.shoppingLists.saveStanding(item, replacing: nil)
        try workspace.transferStanding(item, shopID: source.id, revision: source.revisionID)
        let transferred = try XCTUnwrap(workspace.shoppingLists.standing.first)
        let line = try XCTUnwrap(transferred.transfer?.lineID)
        try workspace.shops[0].pickPart(lineID: line, amount: .one, expectedRevision: workspace.shops[0].revisionID)
        XCTAssertFalse(workspace.canReturnStanding(transferred, from: workspace.shops[0]))
        var shop = workspace.shops[0]
        XCTAssertEqual(shop.lines[0].preferredStores, ["First", "Second"])
        let contribution = try XCTUnwrap(shop.contributions.first)
        try shop.updateContribution(contributionID: contribution.id,
            quantity: .init(amount: try Rational(2500), unit: .gram, originalLiteral: "2500 g"), notes: "")
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: line)?.amount, try Rational(1500))
        XCTAssertNil(shop.lines[0].tripUndo)
        XCTAssertThrowsError(try shop.pickPart(lineID: line, amount: Rational(1501), expectedRevision: shop.revisionID))
        try shop.pickPart(lineID: line, amount: Rational(1500), expectedRevision: shop.revisionID)
        XCTAssertTrue(try reopen(shop).lines[0].isChecked)
    }

    func testUndoingAvailabilityPreservesANewerPriceForTheSamePhysicalAmount() throws {
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Apples", quantity: Quantity(amount: Rational(4), unit: .count, originalLiteral: "4"))
        try shop.pickPart(lineID: id, amount: .one, expectedRevision: shop.revisionID)
        try shop.markUnavailable(lineID: id, expectedRevision: shop.revisionID)
        try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: Money(minorUnits: 60),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.undoTripChange(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 60)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: id)?.amount, try Rational(3))
    }

    func testReviewedCartonPickPersistsWithoutAQuantityAndCanBeCompletedDeferredAndUndone() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(XCTUnwrap(QuickGrocery.stage("2 Milk", in: shop)))
        let id = try XCTUnwrap(shop.lines.first?.id)
        let sourceID = try XCTUnwrap(shop.contributions.first?.id)
        let two = GroceryPackageCount(count: 2, kind: .carton)
        let one = GroceryPackageCount(count: 1, kind: .carton)
        try shop.updateContribution(contributionID: sourceID, quantity: nil, notes: "Keep cold", reviewedPackages: two)
        // Older full checkoffs have only a timestamp, even when their source was reviewed.
        var legacy = shop
        try legacy.setChecked(lineID: id, checked: true)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any])
        var lines = try XCTUnwrap(json["lines"] as? [[String: Any]])
        lines[0].removeValue(forKey: "packagePick")
        json["lines"] = lines
        legacy = try JSONDecoder().decode(ShoppingLedger.self, from: JSONSerialization.data(withJSONObject: json))
        try legacy.validate()
        XCTAssertTrue(legacy.lines[0].isChecked)
        XCTAssertNil(legacy.lines[0].packagePick)
        XCTAssertNil(try legacy.pickedQuantity(forLineID: id))
        var edited = legacy
        let three = GroceryPackageCount(count: 3, kind: .carton)
        try edited.updateContribution(contributionID: sourceID, quantity: nil, notes: "Keep cold", reviewedPackages: three)
        edited = try reopen(edited)
        XCTAssertFalse(edited.lines[0].isChecked)
        XCTAssertEqual(edited.lines[0].packagePick?.packages, two)
        XCTAssertEqual(three.remaining(after: edited.lines[0].packagePick), one)
        try legacy.undoInStore(lineID: id, expectedRevision: legacy.revisionID)
        XCTAssertTrue(legacy.inStorePickedLines.isEmpty)

        let revision = shop.revisionID
        XCTAssertThrowsError(try shop.pickPart(lineID: id, amount: .one, expectedRevision: revision))
        try shop.pickPackages(lineID: id, packages: one, expectedRevision: revision)
        shop = try reopen(shop)
        XCTAssertNil(try shop.quantity(forLineID: id))
        XCTAssertNil(try shop.pickedQuantity(forLineID: id))
        XCTAssertNil(try shop.outstandingQuantity(forLineID: id))
        XCTAssertTrue(shop.itemPackages.isEmpty)
        XCTAssertFalse(shop.lines[0].isChecked)
        XCTAssertEqual(shop.inStorePickedLines.map(\.id), [id])
        XCTAssertEqual(two.remaining(after: shop.lines[0].packagePick), one)
        XCTAssertThrowsError(try shop.pickPackages(lineID: id, packages: one, expectedRevision: revision))
        XCTAssertThrowsError(try shop.pickPackages(lineID: id, packages: two, expectedRevision: shop.revisionID))

        var undone = shop
        try undone.undoInStore(lineID: id, expectedRevision: undone.revisionID)
        XCTAssertNil(undone.lines[0].packagePick)
        XCTAssertTrue(undone.inStorePickedLines.isEmpty)
        try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: Money(minorUnits: 200),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.setBudgetFlexible(lineID: id, expectedRevision: shop.revisionID, flexible: true)
        try shop.leaveForNextTrip(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertTrue(shop.inStorePickedLines.isEmpty)
        try shop.undoInStore(lineID: id, expectedRevision: shop.revisionID)
        XCTAssertEqual(shop.pickedCartSubtotal.total.minorUnits, 200)
        for completeWithCheckbox in [false, true] {
            var complete = shop
            if completeWithCheckbox { try complete.setChecked(lineID: id, checked: true) }
            else { try complete.pickPackages(lineID: id, packages: one, expectedRevision: complete.revisionID) }
            complete = try reopen(complete)
            XCTAssertTrue(complete.lines[0].isChecked)
            XCTAssertEqual(complete.lines[0].packagePick?.packages, two)
            XCTAssertNil(complete.priceForCurrentPick(lineID: id))
            XCTAssertNil(try complete.pickedQuantity(forLineID: id))
            try complete.undoInStore(lineID: id, expectedRevision: complete.revisionID)
            XCTAssertEqual(complete.lines[0].packagePick?.packages, one)
            XCTAssertEqual(complete.pickedCartSubtotal.total.minorUnits, 200)
            try complete.setChecked(lineID: id, checked: false)
            XCTAssertTrue(complete.inStorePickedLines.isEmpty)
            XCTAssertEqual(complete.contributions[0].notes, "Keep cold")
        }
    }

    func testPackagePickOnlyCountsMatchingReviewedSourcesAndReconcilesEdits() throws {
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Milk", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        let first = shop.contributions[0].id
        let second = try shop.stageImport(text: "2 Milk")
        try shop.commitImport(second, decisions: [second.lines[0].id: .addToLine(id)])
        let one = GroceryPackageCount(count: 1, kind: .carton)
        let bottle = GroceryPackageCount(count: 1, kind: .bottle)
        func rejects(_ packages: GroceryPackageCount) {
            let unchanged = shop
            XCTAssertThrowsError(try shop.pickPackages(lineID: id, packages: packages, expectedRevision: shop.revisionID))
            XCTAssertEqual(shop, unchanged)
        }
        try shop.updateContribution(contributionID: first, quantity: nil, notes: "", reviewedPackages: one)
        rejects(one)
        try shop.updateContribution(contributionID: second.lines[0].id, quantity: nil, notes: "", reviewedPackages: bottle)
        rejects(one)
        try shop.updateContribution(contributionID: second.lines[0].id, quantity: nil, notes: "", reviewedPackages: one)
        rejects(bottle)
        rejects(.init(count: 0, kind: .carton))
        try shop.pickPackages(lineID: id, packages: one, expectedRevision: shop.revisionID)
        let reviewed = shop.revisionID
        try shop.updateContribution(contributionID: first, quantity: nil, notes: "", reviewedPackages: .init(count: 3, kind: .carton))
        XCTAssertNil(shop.lines[0].tripUndo)
        XCTAssertEqual(shop.lines[0].packagePick?.packages, one)
        XCTAssertThrowsError(try shop.pickPackages(lineID: id, packages: one, expectedRevision: reviewed))
        try shop.removeContribution(contributionID: first)
        XCTAssertTrue(shop.lines[0].isChecked)
        try shop.updateContribution(contributionID: second.lines[0].id, quantity: nil, notes: "", reviewedPackages: bottle)
        XCTAssertFalse(shop.lines[0].isChecked)
        XCTAssertNil(shop.lines[0].packagePick)
        rejects(one)
        try shop.updateContribution(contributionID: second.lines[0].id, quantity: nil, notes: "bottles", reviewedPackages: nil)
        rejects(bottle)
        XCTAssertNil(try reopen(shop).pickedQuantity(forLineID: id))
    }

    func testCheckedNameOnlyGroceryNeverClaimsANewQuantityOrProduct() throws {
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Milk", quantity: nil)
        let source = try XCTUnwrap(shop.contributions.first?.id)
        try shop.setChecked(lineID: id, checked: true)
        try shop.updateContribution(contributionID: source, quantity: nil, notes: "Cold")
        XCTAssertTrue(shop.lines[0].isChecked)
        try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: Money(minorUnits: 350),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        var renamed = shop
        try renamed.updateLine(lineID: id, name: "Bread", notes: "", aisle: "")
        XCTAssertFalse(renamed.lines[0].isChecked)
        XCTAssertNil(renamed.priceForCurrentPick(lineID: id))

        let four = Quantity(amount: try Rational(4), unit: .count, originalLiteral: "4")
        try shop.updateContribution(contributionID: source, quantity: four, notes: "Cold")
        shop = try reopen(shop)
        XCTAssertFalse(shop.lines[0].isChecked)
        XCTAssertNil(try shop.pickedQuantity(forLineID: id))
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: id)?.amount, four.amount)
        XCTAssertTrue(shop.inStorePickedLines.isEmpty)
        XCTAssertNil(shop.priceForCurrentPick(lineID: id))
    }

    func testLegacyCheckedAmountStaysAtOriginalPickWhenDemandGrows() throws {
        var shop = ShoppingLedger()
        let two = Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2")
        let id = try shop.addManualLine(name: "Pears", quantity: two)
        let source = try XCTUnwrap(shop.contributions.first?.id)
        try shop.setChecked(lineID: id, checked: true)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shop)) as? [String: Any])
        var rows = try XCTUnwrap(json["lines"] as? [[String: Any]])
        rows[0].removeValue(forKey: "tripPick")
        json["lines"] = rows
        shop = try JSONDecoder().decode(ShoppingLedger.self, from: JSONSerialization.data(withJSONObject: json))
        let five = Quantity(amount: try Rational(5), unit: .count, originalLiteral: "5")
        try shop.updateContribution(contributionID: source, quantity: five, notes: "")
        shop = try reopen(shop)
        XCTAssertFalse(shop.lines[0].isChecked)
        XCTAssertEqual(try shop.pickedQuantity(forLineID: id)?.amount, two.amount)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: id)?.amount, try Rational(3))
    }

    private func reopen(_ shop: ShoppingLedger) throws -> ShoppingLedger {
        let value = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        try value.validate()
        return value
    }
}
