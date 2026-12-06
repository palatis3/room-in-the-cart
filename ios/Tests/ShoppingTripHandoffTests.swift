import CoreDomain
import LocalStore
import SQLite3
import XCTest
@testable import RoomInTheCart

@MainActor final class ShoppingTripHandoffTests: XCTestCase {
    func testRestoredCheckedHistoryResolvesTheOriginalListWithoutSelectingOne() throws {
        var source = ShoppingLedger(title: "Mercado")
        let other = ShoppingLedger(title: "Mercado")
        let milk = try source.addManualLine(name: "Leche", quantity: nil)
        try source.setChecked(lineID: milk, checked: true)
        let data = try JSONEncoder().encode(LedgerWorkspace(shops: [other, source], selectedShopID: nil))
        let restored = try JSONDecoder().decode(LedgerWorkspace.self, from: data)
        let history = try XCTUnwrap(restored.checkedGroceryHistorySource)
        XCTAssertEqual(history.shop.id, source.id)
        XCTAssertEqual(history.latest?.id, milk)
        XCTAssertEqual(history.latest?.checkedAt, source.lines.first?.checkedAt)
        XCTAssertNil(restored.selectedShopID)
        let emptyHistory = try XCTUnwrap(LedgerWorkspace(shops: [other]).checkedGroceryHistorySource)
        XCTAssertEqual(emptyHistory.shop.id, other.id)
        XCTAssertNil(emptyHistory.latest)
        XCTAssertNil(LedgerWorkspace().checkedGroceryHistorySource)
    }

    func testListHistoryRestoresTheOriginalStatusAndRejectsMissingSources() throws {
        let working = ShoppingLedger(title: "Cena")
        for (checked, handled, expected) in [(false, false, GroceryHistoryStatus.open),
                                              (true, false, .checked), (false, true, .handled), (true, true, .handled)] {
            var source = ShoppingLedger(title: "Cena")
            let id = try source.addManualLine(name: "Papaya", quantity: nil)
            if checked { try source.setChecked(lineID: id, checked: true) }
            if handled { try source.handle(lineID: id, by: "Inés") }
            let before = try XCTUnwrap(source.lines.first)
            try source.trash(lineID: id)
            let workspace = LedgerWorkspace(shops: [working, source], selectedShopID: working.id)
            let suggested = try XCTUnwrap(workspace.checkedGroceryHistorySource)
            XCTAssertEqual(suggested.shop.id, source.id)
            XCTAssertNil(suggested.latest)
            XCTAssertNotEqual(privateListLabel(source, among: workspace.shops), privateListLabel(working, among: workspace.shops))
            let removed = try XCTUnwrap(source.trash.first)
            XCTAssertEqual(GroceryHistoryStatus(removed), .trash)
            XCTAssertEqual(GroceryHistoryStatus(removed, restoring: true), expected)
            let restore = GroceryHistoryChange(shop: source, line: removed, workspaceRevision: 0)
            try restore.apply(to: &source)
            XCTAssertEqual(source.lines, [before])
            XCTAssertEqual(GroceryHistoryStatus(try XCTUnwrap(source.lines.first)), expected)
            XCTAssertThrowsError(try restore.apply(to: &source))
            XCTAssertEqual(source.lines.count, 1)
            if handled {
                let handledOnly = LedgerWorkspace(shops: [working, source], selectedShopID: working.id)
                XCTAssertEqual(handledOnly.checkedGroceryHistorySource?.shop.id, source.id)
                XCTAssertNil(handledOnly.checkedGroceryHistorySource?.latest)
            }
            if handled || checked {
                let reopen = GroceryHistoryChange(shop: source, line: before, workspaceRevision: 0)
                try reopen.apply(to: &source)
                XCTAssertEqual(GroceryHistoryStatus(try XCTUnwrap(source.lines.first)), .open)
            }
        }
        var missing = ShoppingLedger(title: "Mercado")
        let lime = try missing.addManualLine(name: "Limones", quantity: nil)
        let contribution = try XCTUnwrap(missing.contributions(forLineID: lime).first)
        try missing.removeContribution(contributionID: contribution.id)
        let unavailable = try XCTUnwrap(missing.trash.first)
        let action = GroceryHistoryChange(shop: missing, line: unavailable, workspaceRevision: 0)
        let unchanged = missing
        XCTAssertThrowsError(try action.apply(to: &missing))
        XCTAssertEqual(missing, unchanged)
    }

    func testListHistoryRestoresAlreadyAtHomeBeforeReopeningTheDinnerIngredient() throws {
        let now = Date()
        var shop = ShoppingLedger(title: "Cena")
        var state = DinnerPlanningState()
        let bread = MealIngredient(name: "Pan", quantity: nil, checkedWithoutAmount: true)
        let recipe = MealTemplate(title: "Tostadas", ingredients: [bread])
        let dinner = PlannedDinner(template: recipe, confirmedAtHome: [bread.id])
        let context = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "Inés", shopID: shop.id,
            assignedShopperID: "Inés", canPlan: true, canReadBudget: false, hasPaidTools: false,
            roleRevision: 1, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        let preview = try DinnerPlanningEngine.preview(changes: [.choose(dinner)], tool: .manual, ledger: shop,
            state: state, access: context, phase: .draft, at: now)
        try DinnerPlanningEngine.apply(preview.proposal, ledger: &shop, state: &state, access: context, phase: .draft, at: now)
        let line = try XCTUnwrap(shop.handled.first)
        XCTAssertEqual(line.dinnerAtHomeAt, now)
        try shop.trash(lineID: line.id)
        let removed = try XCTUnwrap(shop.trash.first)
        XCTAssertEqual(GroceryHistoryStatus(removed, restoring: true), .handled)
        let restore = GroceryHistoryChange(shop: shop, line: removed, workspaceRevision: 0)
        try restore.apply(to: &shop)
        XCTAssertEqual(shop.handled, [line])
        let reopen = GroceryHistoryChange(shop: shop, line: line, workspaceRevision: 0)
        try reopen.apply(to: &shop)
        XCTAssertTrue(shop.handled.isEmpty)
        XCTAssertNil(shop.lines.first?.dinnerAtHomeAt)
        XCTAssertEqual(shop.mealOccurrences.first?.ingredientContributionIDs, dinner.contributionIDs)
        try shop.trash(lineID: line.id)
        let reopened = try XCTUnwrap(shop.trash.first)
        XCTAssertEqual(GroceryHistoryStatus.restorePreview(for: reopened, in: shop),
                       ledgerText("This item will return to the list."))
    }

    func testListHistoryPinsTheReviewedSourceAndRetriesOnlyItsChange() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        cleanup.track(model)
        await model.open()
        var working = ShoppingLedger(title: "Mercado")
        var source = ShoppingLedger(title: "Mercado")
        let now = Date()
        let other = try working.addManualLine(name: "Leche", quantity: nil)
        try working.setChecked(lineID: other, checked: true, at: now)
        let id = try source.addManualLine(name: "Leche", quantity: .init(amount: try Rational(2), unit: .count, originalLiteral: "2"))
        try source.pickPart(lineID: id, amount: .one, expectedRevision: source.revisionID)
        try source.setChecked(lineID: id, checked: true, at: now.addingTimeInterval(60))
        try source.recordPickedPrice(lineID: id, expectedRevision: source.revisionID, total: .init(minorUnits: 450, currency: source.basis.currency),
                                     membership: false, weighted: false, conditionsConfirmed: false)
        let initial = try XCTUnwrap(source.lines.first)
        XCTAssertNotNil(initial.pickedPrice)
        XCTAssertNotNil(initial.tripUndo)
        let seeded = await model.change(key: "history-seed") { $0.shops = [working, source]; $0.selectedShopID = working.id }
        XCTAssertTrue(seeded)
        XCTAssertEqual(model.workspace.checkedGroceryHistorySource?.shop.id, source.id)
        let action = GroceryHistoryChange(shop: source, line: initial, workspaceRevision: model.revision)
        let pendingPickup = PickupModel()
        XCTAssertFalse(pendingPickup.canEditHistory(of: model, list: source.id))
        let recovered = LedgerModel(databaseURL: url, isRecoveredCopy: true)
        cleanup.track(recovered)
        await recovered.open()
        XCTAssertTrue(pendingPickup.canEditHistory(of: recovered, list: source.id))
        XCTAssertFalse(pendingPickup.canEditHistory(of: recovered, list: UUID()))
        let denied = await action.save(in: model) { false }
        XCTAssertFalse(denied)
        XCTAssertFalse(model.hasPendingSave)
        let oldStamp = model.savedAt
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TRIGGER fail_history BEFORE INSERT ON ledger_revisions BEGIN SELECT RAISE(ABORT, 'interrupted'); END", nil, nil, nil), SQLITE_OK)
        final class Permission { var allowed = true }
        let permission = Permission()
        let failed = await action.save(in: model) { permission.allowed }
        XCTAssertFalse(failed)
        XCTAssertEqual(model.pendingSaveKey, action.key)
        XCTAssertEqual(model.savedAt, oldStamp)
        XCTAssertEqual(model.workspace.shops, [working, source])
        let competing = GroceryHistoryChange(shop: working, line: try XCTUnwrap(working.lines.first), workspaceRevision: model.revision)
        let blocked = await competing.save(in: model) { true }
        XCTAssertFalse(blocked)
        XCTAssertEqual(model.pendingSaveKey, action.key)
        XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER fail_history", nil, nil, nil), SQLITE_OK)
        permission.allowed = false
        let revoked = await model.retrySave()
        XCTAssertFalse(revoked)
        XCTAssertEqual(model.pendingSaveKey, action.key)
        permission.allowed = true
        let retried = await model.retrySave()
        XCTAssertTrue(retried)
        let again = await model.retrySave()
        XCTAssertFalse(again)
        let reopened = LedgerModel(databaseURL: url)
        cleanup.track(reopened)
        await reopened.open()
        XCTAssertEqual(reopened.shop, working)
        XCTAssertEqual(reopened.workspace.checkedGroceryHistorySource?.shop.id, working.id)
        let saved = try XCTUnwrap(reopened.workspace.shops.first { $0.id == source.id })
        XCTAssertEqual(saved.lines.map(\.id), [id])
        XCTAssertEqual(saved.revision, source.revision + 1)
        XCTAssertEqual(action.confirmedLine(in: saved, at: reopened.revision)?.id, id)
        XCTAssertNil(action.confirmedLine(in: saved, at: reopened.revision + 1))
        XCTAssertNil(action.confirmedLine(in: source, at: reopened.revision))
        var rechecked = saved
        try rechecked.setChecked(lineID: id, checked: true, at: now.addingTimeInterval(90))
        XCTAssertNil(action.confirmedLine(in: rechecked, at: reopened.revision + 1))
        let row = try XCTUnwrap(saved.lines.first)
        XCTAssertFalse(row.isChecked)
        XCTAssertNil(row.tripPick)
        XCTAssertNil(row.pickedPrice)
        XCTAssertNil(row.stopObservation)
        XCTAssertNil(row.tripUndo)
        let stale = await action.save(in: reopened) { true }
        XCTAssertFalse(stale)
        let removed = await reopened.change(key: "remove-source") { $0.shops.removeAll { $0.id == source.id } }
        XCTAssertTrue(removed)
        let gone = await action.save(in: reopened) { true }
        XCTAssertFalse(gone)
        XCTAssertEqual(reopened.workspace.shops, [working])
        XCTAssertEqual(reopened.shop, working)
    }

    func testUnavailablePrivatePriceReaderCanRetryAndRevokedAccessSkipsFactory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = SQLiteFixtureDirectory(directory, test: self)
        let store = try ComparisonStore(url: directory.appendingPathComponent("pantry.sqlite"), inventoryEnabled: true)
        fixture.track(store)
        let pantry = PantryModel(repository: PantryRepository(store: store, authorize: { true }))
        var reader = PickedPriceReader.opening
        reader.open(authorized: true, makePantry: { nil })
        guard case .unavailable = reader else { return XCTFail("An unavailable private store must finish the attempt.") }
        reader.open(authorized: true, makePantry: { pantry })
        guard case let .ready(recovered) = reader else { return XCTFail("A successful retry should open the comparison.") }
        XCTAssertTrue(recovered === pantry)
        reader.open(authorized: false) { XCTFail("Access changed before lookup"); return pantry }
        guard case .unavailable = reader else { return XCTFail("Revoking access must clear the reader.") }
    }

    func testShopCheckRejectsSavedOutcomeAndSameNameNewVisitReleasesOnlyUnavailability() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let model = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        cleanup.track(model)
        await model.open()
        var shop = ShoppingLedger(basis: .init(branch: "Mercado"))
        let lime = try shop.addManualLine(name: "Limón", quantity: .init(amount: Rational(3), unit: .count, originalLiteral: "3"))
        let milk = try shop.addManualLine(name: "Leche", quantity: nil)
        try shop.pickPart(lineID: lime, amount: .one, expectedRevision: shop.revisionID)
        try shop.recordPickedPrice(lineID: lime, expectedRevision: shop.revisionID, total: .init(minorUnits: 125),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.markUnavailable(lineID: lime, expectedRevision: shop.revisionID)
        try shop.setChecked(lineID: milk, checked: true)
        try shop.setBudgetFlexible(lineID: milk, expectedRevision: shop.revisionID, flexible: true)
        try shop.leaveForNextTrip(lineID: milk, expectedRevision: shop.revisionID)
        let saved = await model.change(key: "trip") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        XCTAssertTrue(saved)
        let original = try XCTUnwrap(model.shop)
        XCTAssertTrue(try XCTUnwrap(original.stopOutcomeLabel(for: original.lines[0])).contains("Mercado"))
        let checked = await model.changeGroceryCheck(original.lines[0], in: original, checked: true)
        XCTAssertFalse(checked)
        XCTAssertEqual(model.shop, original)
        try shop.startShoppingStop(named: "Mercado", expectedRevision: shop.revisionID)
        let reopened = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        XCTAssertNotEqual(reopened.currentStop.id, original.currentStop.id)
        XCTAssertNil(reopened.stopOutcomeLabel(for: reopened.lines[0]))
        XCTAssertEqual(reopened.stopOutcomeLabel(for: reopened.lines[1]), tripText("Left for next time"))
        XCTAssertEqual(reopened.pickedCartSubtotal, original.pickedCartSubtotal)
        XCTAssertEqual(try reopened.pickedQuantity(forLineID: lime)?.amount, .one)
        XCTAssertEqual(try reopened.outstandingQuantity(forLineID: lime)?.amount, try Rational(2))
        let moved = await model.change(key: "next-stop") { $0.shops = [reopened] }
        XCTAssertTrue(moved)
        let quickPick = await model.changeGroceryCheck(reopened.lines[0], in: reopened, checked: true)
        let deferredPick = await model.changeGroceryCheck(reopened.lines[1], in: reopened, checked: true)
        XCTAssertFalse(quickPick)
        XCTAssertFalse(deferredPick)
        XCTAssertEqual(model.shop, reopened)
    }

    func testPriceComparisonRequiresPhysicalBasisAndPreservesEnteredCurrency() throws {
        let english = PickedShelfPrice(rate: .init(minorUnits: 180, currency: .usd), unit: .pound, measured: nil)
        let spanish = PickedShelfPrice(rate: .init(minorUnits: 4800, currency: .mxn), unit: .kilogram, measured: nil)
        for (rate, product) in [(english, "Limes"), (spanish, "Limones")] {
            let offer = try XCTUnwrap(rate.comparisonOffer(product: product))
            XCTAssertEqual(offer.product, product)
            XCTAssertEqual(offer.pack?.perPackage.unit, rate.unit)
            XCTAssertEqual(offer.pack?.perPackage.amount, .one)
            XCTAssertEqual(offer.currency, rate.rate.currency.rawValue)
            XCTAssertEqual(offer.amountMinor, rate.rate.minorUnits)
            XCTAssertNil(offer.tax)
        }
        let offer = try XCTUnwrap(spanish.comparisonOffer(product: "Limones"))
        let now = Date()
        func record(_ variant: String, currency: String = "MXN", unit: UnitOfMeasure = .kilogram) -> PrivatePriceEvidence {
            .init(id: UUID(), source: .paidManual, name: "Limones", variant: variant, store: "Mercado", date: now,
                  currencyCode: currency, amountMinor: 3500, pack: .init(perPackage: .init(amount: .one, unit: unit, originalLiteral: "1")),
                  sourceText: variant)
        }
        let persian = record("Persa"), mexican = record("Mexicano")
        let candidates = offer.candidates(in: [persian, mexican, record("Persa", currency: "USD"), record("Persa", unit: .count)], through: now)
        XCTAssertEqual(Set(candidates.map(\.id)), [persian.id, mexican.id])
        XCTAssertNil(offer.purchase(in: candidates, chosenID: nil))
        XCTAssertEqual(offer.purchase(in: candidates, chosenID: mexican.id)?.id, mexican.id)
        XCTAssertNil(try offer.unitRates(for: mexican, adjustments: [], sameBasisConfirmed: false))
        XCTAssertNil(PickedShelfPrice(rate: spanish.rate, unit: .count, measured: nil).comparisonOffer(product: "Limones"))
    }

    func testStoreSearchAmountsSurviveReopeningWithoutChangingThePickIntent() throws {
        var shop = ShoppingLedger(title: "Week", basis: .init(branch: "North", mode: .inStore))
        let stop = shop.currentStop
        let grams = Quantity(amount: try Rational(250), unit: .gram, originalLiteral: "250")
        let cups = Quantity(amount: try Rational(3, 2), unit: .cup, originalLiteral: "1 1/2")
        let tea = try StoreSearchAddIntent.picked.add(name: "Tea", quantity: grams, to: &shop,
                                                      reviewedRevision: shop.revisionID, stop: stop)
        let flour = try StoreSearchAddIntent.needed.add(name: "Flour", quantity: cups, to: &shop,
                                                        reviewedRevision: shop.revisionID, stop: stop)

        let reopened = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        XCTAssertEqual(try reopened.quantity(forLineID: tea)?.amount, grams.amount)
        XCTAssertEqual(try reopened.pickedQuantity(forLineID: tea)?.unit, .gram)
        XCTAssertEqual(try reopened.pickedQuantity(forLineID: tea)?.amount, grams.amount)
        XCTAssertEqual(try reopened.quantity(forLineID: flour)?.amount, cups.amount)
        XCTAssertEqual(try reopened.quantity(forLineID: flour)?.unit, .cup)
        XCTAssertFalse(try XCTUnwrap(reopened.lines.first { $0.id == flour }).isChecked)
    }

    func testStoreSearchRecoveryKeepsIntentAndStopAndPreservesFindUndo() throws {
        var shop = ShoppingLedger(title: "Week", basis: .init(branch: "North", mode: .inStore))
        let original = try shop.addManualLine(name: "Corn tortillas", quantity: nil)
        try shop.setPreferredStores(["West"], lineID: original, expectedRevision: shop.revisionID)
        let stop = shop.currentStop
        let stale = shop.revisionID
        let needed = try StoreSearchAddIntent.needed.add(name: "Flour tortillas", quantity: nil, to: &shop,
                                                       reviewedRevision: stale, stop: stop)
        XCTAssertFalse(try XCTUnwrap(shop.lines.first { $0.id == needed }).isChecked)
        XCTAssertEqual(shop.lines.first { $0.id == needed }?.preferredStores, ["North"])
        let beforeInvalidSave = shop
        XCTAssertThrowsError(try StoreSearchAddIntent.picked.add(name: "Oats", quantity: nil, to: &shop,
                                                                reviewedRevision: stale, stop: stop))
        XCTAssertEqual(shop, beforeInvalidSave)
        let picked = try StoreSearchAddIntent.picked.add(name: "Oats", quantity: nil, to: &shop,
                                                        reviewedRevision: shop.revisionID, stop: stop)
        XCTAssertEqual(shop.inStorePickedLines.map(\.id), [picked])
        XCTAssertEqual(shop.lines.first { $0.id == picked }?.preferredStores, ["North"])
        try shop.undoInStore(lineID: picked, expectedRevision: shop.revisionID)
        XCTAssertTrue(try XCTUnwrap(shop.lines.first { $0.id == picked }).isTrashed)
        XCTAssertFalse(try XCTUnwrap(shop.lines.first { $0.id == original }).isChecked)

        try shop.startShoppingStop(named: "West", expectedRevision: shop.revisionID)
        let afterMove = shop
        XCTAssertThrowsError(try StoreSearchAddIntent.needed.add(name: "North only", quantity: nil, to: &shop,
                                                                reviewedRevision: shop.revisionID, stop: stop))
        XCTAssertEqual(shop, afterMove)
    }

    func testSkipPreviewUsesOnlyRemainingStoresAndOutstandingQuantitiesWithoutChangingTrip() throws {
        var shop = ShoppingLedger(basis: ShopBasis(branch: "South"))
        func grocery(_ name: String, _ stores: [String], count: Int64 = 1) throws -> UUID {
            let q = Quantity(amount: try Rational(count), unit: .count, originalLiteral: String(count))
            let id = try shop.addManualLine(name: name, quantity: q)
            if !stores.isEmpty { try shop.setPreferredStores(stores, lineID: id, expectedRevision: shop.revisionID) }
            return id
        }
        let exclusive = try grocery("Bread", ["North"], count: 3)
        try shop.pickPart(lineID: exclusive, amount: .one, expectedRevision: shop.revisionID)
        let either = try grocery("Beans", ["North", "East"])
        let elsewhere = try grocery("Coffee", ["South"])
        let unassigned = try grocery("Tea", [])
        let covered = try grocery("Rice", ["North"])
        let picked = try grocery("Milk", ["North"])
        try shop.setChecked(lineID: picked, checked: true)
        let deferred = try grocery("Juice", ["East"])
        try shop.setChecked(lineID: deferred, checked: true)
        try shop.setBudgetFlexible(lineID: deferred, expectedRevision: shop.revisionID, flexible: true)
        try shop.leaveForNextTrip(lineID: deferred, expectedRevision: shop.revisionID)
        let original = shop
        XCTAssertNil(SkippedStorePreview(shop: shop, remaining: ["North"], skipping: "East", excluding: [covered]))
        let first = try XCTUnwrap(SkippedStorePreview(shop: shop, remaining: ["north", "East"], skipping: "NORTH", excluding: [covered]))
        XCTAssertEqual(first.groups[.stranded]?.map(\.id), [exclusive])
        let two = try Rational(2)
        XCTAssertEqual(first.groups[.stranded]?.first?.row.amount, "2 " + UnitOfMeasure.count.comparisonLabel(for: two))
        XCTAssertEqual(first.groups[.alternatives]?.map(\.id), [either])
        XCTAssertEqual(first.groups[.alternatives]?.first?.stores, ["East"])
        XCTAssertEqual(first.groups[.outsidePlan]?.map(\.id), [elsewhere])
        XCTAssertEqual(first.groups[.unassigned]?.map(\.id), [unassigned])
        let noEast = try XCTUnwrap(SkippedStorePreview(shop: shop, remaining: ["North"], skipping: "North", excluding: [covered]))
        XCTAssertEqual(Set(noEast.groups[.stranded, default: []].map(\.id)), [exclusive, either])
        XCTAssertEqual(shop, original)
    }

    func testReopenedShelfMeasurementAlwaysMatchesTheDisplayedPriceUnit() throws {
        let grams = Quantity(amount: try Rational(500), unit: .gram, originalLiteral: "500")
        let rate = Money(minorUnits: 4500, currency: .mxn)
        let shelf = PickedShelfPrice(rate: rate, unit: .kilogram, measured: grams)
        let english = Locale(identifier: "en_US")
        let corrected = try ComparisonModel.quantity(shelf.editableMeasurement(locale: english), .kilogram)
        XCTAssertEqual(corrected?.amount, try Rational(1, 2))
        XCTAssertEqual(try PickedShelfPrice(rate: rate, unit: .kilogram, measured: corrected).lineTotal(), try shelf.lineTotal())

        let local = Quantity(amount: try Rational(1, 2), unit: .kilogram, originalLiteral: "0,5")
        let localShelf = PickedShelfPrice(rate: rate, unit: .kilogram, measured: local)
        XCTAssertEqual(localShelf.editableMeasurement(locale: Locale(identifier: "es_ES")), "0,5")
        XCTAssertEqual(try ComparisonModel.quantity(localShelf.editableMeasurement(locale: english), .kilogram)?.amount, local.amount)
    }

    func testSplitChecklistIncludesOnlyPreviouslySelectedOutstandingRowsAtThisStop() throws {
        var shop = ShoppingLedger(basis: ShopBasis(branch: "North"))
        let a = try shop.addManualLine(name: "Rice", quantity: nil, notes: "private substitution")
        let b = try shop.addManualLine(name: "Milk", quantity: nil)
        try shop.updateLine(lineID: a, name: "Rice", notes: "private substitution", aisle: "Dry")
        try shop.updateLine(lineID: b, name: "Milk", notes: "", aisle: "Cold")
        let other = try shop.addManualLine(name: "Other store", quantity: nil)
        try shop.setPreferredStores(["South"], lineID: other, expectedRevision: shop.revisionID)
        let covered = try shop.addManualLine(name: "Already at home", quantity: nil)
        let layout = LedgerListLayout()
        let sections = DepartmentChecklist.outstanding(in: shop, layout: layout, excluding: [covered])
        XCTAssertEqual(Set(sections.flatMap(\.rows).map(\.id)), [a,b])
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        let first = try XCTUnwrap(DepartmentChecklist.copy(for: [a], from: sections, heading: "A", date: stamp))
        let second = try XCTUnwrap(DepartmentChecklist.copy(for: [b], from: sections, heading: "B", date: stamp))
        XCTAssertTrue(first.contains("Dry")); XCTAssertTrue(first.contains("Rice"))
        XCTAssertFalse(first.contains("private")); XCTAssertFalse(first.contains("Milk"))
        XCTAssertTrue(second.contains("Cold")); XCTAssertFalse(second.contains("Rice"))
        _ = try shop.addManualLine(name: "Added later", quantity: nil)
        try shop.setChecked(lineID: a, checked: true)
        let updated = DepartmentChecklist.outstanding(in: shop, layout: layout, excluding: [covered])
        XCTAssertNotEqual(updated, sections)
        XCTAssertNil(DepartmentChecklist.copy(for: [a], from: updated, heading: "A", date: stamp))
        XCTAssertFalse(first.contains("Added later"))
    }

    func testSingleUnpackagedItemUsesTheSingularInTheAisleAndHandoff() throws {
        var shop = ShoppingLedger()
        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        let id = try shop.addManualLine(name: "Tea", quantity: one)
        let line = try XCTUnwrap(shop.lines.first { $0.id == id })
        let expected = "1 " + UnitOfMeasure.count.comparisonLabel(for: .one)
        XCTAssertEqual(shop.tripAmountLabel(line, measure: TripMeasure(need: one, packages: [])), expected)
        XCTAssertEqual(TripHandoffRow.outstanding(in: shop).first?.text(includePack: false), "Tea · " + expected)
    }

    func testHandoffUsesOnlySelectedOutstandingPackAndOptionalNumericPackNote() throws {
        var shop = ShoppingLedger(basis: ShopBasis(branch: "Private retailer"))
        let source = CaptureImportLine(originalText: "Private receipt wording", name: "Tortillas", packCount: 2,
            amountPerPack: .init(amount: try Rational(8), unit: .count, originalLiteral: "secret label"),
            purpose: "Private dinner", exclusions: ["private household note"])
        try shop.commitImport(shop.stageCaptureImport(id: UUID(), originalText: "Private capture", source: .typed, lines: [source]))
        let id = try XCTUnwrap(shop.lines.first?.id)
        try shop.pickPart(lineID: id, amount: Rational(8), expectedRevision: shop.revisionID)
        try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID, total: .init(minorUnits: 725),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        try shop.markUnavailable(lineID: id, expectedRevision: shop.revisionID)
        let other = try shop.addManualLine(name: "Beans", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"), notes: "private")
        try shop.setChecked(lineID: other, checked: true)
        let rows = TripHandoffRow.outstanding(in: shop)
        XCTAssertEqual(rows.map(\.id), [id])
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.text(includePack: false), "Tortillas · " + tripFormat("%@ pack", "1"))
        XCTAssertEqual(row.text(includePack: true), row.text(includePack: false) + " · " + tripFormat("%@ %@ per pack", "8", UnitOfMeasure.count.displayName))
        let copy = row.text(includePack: true).lowercased()
        for excluded in ["private", "secret", "7.25", "beans"] { XCTAssertFalse(copy.contains(excluded)) }
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.lines.first(where: { $0.id == id })?.quantity.amount, try Rational(8))
        XCTAssertEqual(review.lines.first(where: { $0.id == id })?.packages?.first?.count, 1)
        XCTAssertEqual(review.needs.first(where: { $0.orderLineID == id })?.amount.amount, try Rational(16))
    }

    func testCheckoutOmitsUnfoundAndDeferredUnitsButPreservesSourceNeeds() throws {
        var shop = ShoppingLedger(basis: ShopBasis(branch: "North"))
        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        _ = try shop.chooseMeal(.init(title: "Omelet", ingredients: [.init(name: "Eggs", quantity: one)]))
        let missing = try XCTUnwrap(shop.lines.first?.id)
        try shop.markUnavailable(lineID: missing, expectedRevision: shop.revisionID)
        let flexible = try shop.addManualLine(name: "Jam", quantity: one)
        try shop.setChecked(lineID: flexible, checked: true)
        try shop.setBudgetFlexible(lineID: flexible, expectedRevision: shop.revisionID, flexible: true)
        try shop.leaveForNextTrip(lineID: flexible, expectedRevision: shop.revisionID)
        let otherStop = try shop.addManualLine(name: "Cilantro", quantity: nil)
        try shop.setPreferredStores(["South"], lineID: otherStop, expectedRevision: shop.revisionID)
        let picked = try shop.addInStoreFind(name: "Bread", quantity: one, expectedRevision: shop.revisionID)
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.lines.map(\.id), [picked])
        XCTAssertEqual(review.needs.map(\.orderLineID), [picked])
        XCTAssertEqual(Set(review.sourceNeeds.map(\.orderLineID)), [missing, flexible, picked])
        let recovery = PickupCheckoutMealSource(ledgerWorkspaceID: UUID(), shop: shop, needs: review.sourceNeeds,
                                                details: review.details, bindings: [])
        try recovery.validate()
        XCTAssertEqual(try recovery.definitions().first?.meal.title, "Omelet")
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: missing)?.amount, .one)
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: flexible)?.amount, .one)
    }

    func testFailedPartialPickRetriesOnceAndReopensFromPrivateLedger() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        cleanup.track(model)
        await model.open()
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Peppers", quantity: .init(amount: Rational(2), unit: .count, originalLiteral: "2"))
        let saved = await model.change(key: "initial") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        XCTAssertTrue(saved)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, "CREATE TRIGGER fail_trip BEFORE INSERT ON ledger_revisions BEGIN SELECT RAISE(ABORT, 'trip interrupted'); END", nil, nil, nil), SQLITE_OK)
        let denied = await model.editShop(key: "pick", shopID: shop.id, authorize: { false }) { try $0.pickPart(lineID: id, amount: .one, expectedRevision: shop.revisionID) }
        XCTAssertFalse(denied)
        let failed = await model.editShop(key: "pick", shopID: shop.id, authorize: { true }) { try $0.pickPart(lineID: id, amount: .one, expectedRevision: shop.revisionID) }
        XCTAssertFalse(failed); XCTAssertTrue(model.hasPendingSave)
        XCTAssertNil(try model.shop?.pickedQuantity(forLineID: id))
        XCTAssertEqual(sqlite3_exec(handle, "DROP TRIGGER fail_trip", nil, nil, nil), SQLITE_OK)
        let retried = await model.retrySave()
        XCTAssertTrue(retried)
        let again = await model.retrySave()
        XCTAssertFalse(again)
        let reopened = LedgerModel(databaseURL: url)
        cleanup.track(reopened)
        await reopened.open()
        XCTAssertEqual(reopened.shop?.id, shop.id)
        XCTAssertEqual(try reopened.shop?.outstandingQuantity(forLineID: id)?.amount, .one)
        XCTAssertEqual(try reopened.shop?.pickedQuantity(forLineID: id)?.amount, .one)
    }
}
