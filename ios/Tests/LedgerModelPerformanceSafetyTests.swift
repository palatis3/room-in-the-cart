import XCTest
import Combine
import SQLite3
import CoreDomain
import LocalStore
@testable import RoomInTheCart

@MainActor final class LedgerModelPerformanceSafetyTests: XCTestCase {
    private struct Document: Codable { let formatVersion: Int; let workspace: LedgerWorkspace }
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func payload(_ workspace: LedgerWorkspace) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Document(formatVersion: 1, workspace: workspace))
    }

    func testShopProgressCountsPartialPicksOnceAndSkipsPantryCoveredGroceries() throws {
        var shop = ShoppingLedger()
        func progress(excluding ids: Set<UUID> = []) -> ShopPickingProgress {
            let rows = LedgerWorkspace().listLayout.groups(shop: shop, excluding: ids).flatMap(\.lines)
            return ShopPickingProgress(remaining: rows.count, picked: shop.inStorePickedLines)
        }

        XCTAssertNil(progress().nextStep)
        let pears = try shop.addManualLine(name: "Pears", quantity: .init(amount: Rational(3), unit: .count, originalLiteral: "3"))
        XCTAssertEqual(progress().nextStep, .start)
        XCTAssertNil(progress(excluding: [pears]).nextStep)
        try shop.pickPart(lineID: pears, amount: .one, expectedRevision: shop.revisionID)
        XCTAssertEqual(progress().nextStep, .resume)
        XCTAssertEqual(progress().inBasket, 1)
        XCTAssertEqual(progress().remaining, 1)
        XCTAssertEqual(progress().checked, 0)
        try shop.setChecked(lineID: pears, checked: true)
        XCTAssertEqual(progress().checked, 1)
        XCTAssertEqual(progress().remaining, 0)
        XCTAssertEqual(progress().nextStep, .basket)
        let milk = try shop.addManualLine(name: "Milk", quantity: nil)
        XCTAssertEqual(progress().nextStep, .resume)
        XCTAssertEqual(progress(excluding: [milk]).nextStep, .basket)
        try shop.setChecked(lineID: pears, checked: false)
        XCTAssertEqual(progress().nextStep, .start)
        XCTAssertEqual(progress().inBasket, 0)
    }

    func testPrivateQuickGroceryFirstShopRetryReopenAndAuthorityChange() async throws {
        XCTAssertEqual(LedgerQuickGroceryEntry.destinationTitle(list: "Friday market", householdMember: true),
                       ledgerFormat("Private list · %@", "Friday market"))
        XCTAssertEqual(LedgerQuickGroceryEntry.destinationTitle(list: "Friday market", householdMember: false), "Friday market")
        XCTAssertEqual(LedgerQuickGroceryEntry.destinationTitle(list: nil, householdMember: true),
                       quickGroceryText("Add to my private list"))

        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url, usesLivePantry: true)
        await model.open()
        XCTAssertNil(model.firstListStore)
        var notified = false
        let observer = model.objectWillChange.sink { notified = true }
        try await model.bindPrivatePantryRecovery(nil, authorize: { true }, allowLedgerErasure: { true })
        observer.cancel()
        XCTAssertTrue(notified, "The inline grocery field must refresh when private entry becomes available.")
        XCTAssertNotNil(model.firstListStore)
        let workspaceID = try XCTUnwrap(model.sourceWorkspaceID)
        let first = try XCTUnwrap(QuickGrocery.stage("eggs", in: ShoppingLedger()))
        let denied = await model.addQuickGrocery(first, selectedShopID: nil, workspaceID: workspaceID, authorize: { false })
        XCTAssertFalse(denied)
        XCTAssertTrue(model.workspace.shops.isEmpty)
        let created = await model.addQuickGrocery(first, selectedShopID: nil, workspaceID: workspaceID, authorize: { true })
        XCTAssertTrue(created)
        XCTAssertEqual(model.shop?.lines.map(\.name), ["eggs"])
        XCTAssertEqual(model.shop?.title, ledgerText("Shopping list"))
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        let replayed = await reopened.addQuickGrocery(first, selectedShopID: nil, workspaceID: workspaceID, authorize: { true })
        XCTAssertTrue(replayed)
        let shop = try XCTUnwrap(reopened.shop)
        XCTAssertEqual(reopened.workspace.shops.count, 1)
        XCTAssertEqual(shop.lines.count, 1)
        let pending = try XCTUnwrap(QuickGrocery.stage("milk", in: shop))
        let switched = await reopened.startShop(title: "Next pickup")
        XCTAssertTrue(switched)
        let stale = await reopened.addQuickGrocery(pending, selectedShopID: shop.id, workspaceID: workspaceID, authorize: { true })
        XCTAssertFalse(stale)
        XCTAssertEqual(reopened.workspace.shops.flatMap(\.lines).map(\.name), ["eggs"])
    }

    func testRetryFirstQuickGroceryRetainsNewerTypingWithoutAddingItAfterRestart() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let ledger = LedgerModel(databaseURL: url)
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let person = Data(repeating: 7, count: 32)
        let before = LedgerStore.quickGroceryDraftOwner(persona: person, shopID: nil)
        let editor = try QuickGroceryDraft(shopID: nil, store: store, owner: before, record: nil)
        editor.update("Eggs", revision: ledger.revision)
        let ready = await editor.prepareToSubmit("Eggs", revision: ledger.revision)
        XCTAssertTrue(ready)
        let token = try XCTUnwrap(editor.version)
        let preview = try XCTUnwrap(QuickGrocery.stage("Eggs", in: ShoppingLedger()))
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
        let lock = try XCTUnwrap(connection)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let first = await ledger.addQuickGrocery(preview, selectedShopID: nil, workspaceID: store.workspaceID,
                                                  quickDraft: token, persona: person, authorize: { true })
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        XCTAssertFalse(first)
        XCTAssertTrue(ledger.hasPendingSave)
        XCTAssertNil(ledger.shop)

        editor.update("Milk", revision: ledger.revision)
        let typed = await editor.prepareToSubmit("Milk", revision: ledger.revision)
        XCTAssertTrue(typed)
        let replacement = try XCTUnwrap(editor.version)
        XCTAssertNotEqual(replacement.token, token.token)
        let retried = await ledger.retrySave()
        XCTAssertTrue(retried)
        XCTAssertFalse(ledger.hasPendingSave)
        XCTAssertEqual(ledger.shop?.lines.map(\.name), ["Eggs"])
        let after = LedgerStore.quickGroceryDraftOwner(persona: person, shopID: preview.shopID)

        // Reopening without the original view must be sufficient to find Milk.
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        let disk = try XCTUnwrap(reopened.firstListStore)
        let draft = try await disk.firstListDraft(owner: after)
        let old = try await disk.firstListDraft(owner: before)
        XCTAssertNil(old)
        XCTAssertEqual(draft?.version.token, replacement.token)
        XCTAssertEqual(draft?.payload, Data("Milk".utf8))
        XCTAssertEqual(reopened.shop?.lines.map(\.name), ["Eggs"])

        let next = try QuickGroceryDraft(shopID: preview.shopID, store: store, owner: after, record: nil)
        next.continueAfterFirstAdd(from: editor, persona: person, consumed: token,
                                   wording: "Eggs", revision: ledger.revision)
        XCTAssertEqual(next.text, "Milk")
        next.update("Milk 2%", revision: ledger.revision)
        let editable = await next.prepareToSubmit("Milk 2%", revision: ledger.revision)
        XCTAssertTrue(editable)
        let newer = try await disk.firstListDraft(owner: after)
        XCTAssertEqual(newer?.payload, Data("Milk 2%".utf8))
        XCTAssertNil(next.failure)
    }

    func testQuickUndoCannotRemoveALaterDepartmentChoice() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await ledger.open()
        let owner = try XCTUnwrap(ledger.sourceWorkspaceID)
        let milk = try XCTUnwrap(QuickGrocery.stage("Milk", in: ShoppingLedger()))
        let added = await ledger.addQuickGrocery(milk, selectedShopID: nil, workspaceID: owner, authorize: { true })
        XCTAssertTrue(added)
        let list = try XCTUnwrap(ledger.shop)
        let batch = try XCTUnwrap(list.importBatches.last)
        let line = try XCTUnwrap(list.lines.first)
        func request() throws -> GroceryImportUndo {
            try XCTUnwrap(GroceryImportUndo(batch: batch, shop: try XCTUnwrap(ledger.shop),
                                            layout: ledger.workspace.listLayout, workspaceID: owner,
                                            workspaceRevision: ledger.revision))
        }
        let original = try request()
        XCTAssertFalse(original.needsReview)
        let changed = await ledger.change(key: "list-only-department") { workspace in
            try workspace.listLayout.setDepartment("Cold", for: line, in: list, remember: false)
        }
        XCTAssertTrue(changed)
        let revised = try XCTUnwrap(ledger.shop)
        XCTAssertEqual(revised.revisionID, list.revisionID)
        XCTAssertFalse(original.isCurrent(in: revised, workspaceID: owner, workspaceRevision: ledger.revision))
        XCTAssertTrue(try request().needsReview)
        let stale = await ledger.editShop(key: "stale-quick-undo", shopID: list.id) { candidate in
            try original.apply(to: &candidate, workspaceID: owner, workspaceRevision: ledger.revision)
        }
        XCTAssertFalse(stale)
        XCTAssertEqual(ledger.shop, revised)
    }

    func testReviewedMealCannotFollowPickupOrWorkspaceAndExactRetryAddsNoNeeds() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let model = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await model.open()
        let began = await model.startShop(title: "First pickup")
        XCTAssertTrue(began)
        let firstID = try XCTUnwrap(model.shop?.id)
        let imported = MealTemplate(title: "Family soup", ingredients: [MealIngredient(name: "Beans", quantity: nil)])
        let review = LedgerMealSaveReview(context: model.mealEditContext(template: imported, chooseNow: true), candidate: imported)

        let next = await model.startShop(title: "Second pickup")
        XCTAssertTrue(next)
        let before = model.workspace
        let wrongShop = await model.saveReviewedMeal(review)
        XCTAssertFalse(wrongShop)
        XCTAssertEqual(model.workspace, before)

        let other = LedgerModel(databaseURL: directory.appendingPathComponent("other.sqlite"))
        await other.open()
        let copied = await other.change(key: "same-pickup-ids") { $0 = before; $0.selectedShopID = firstID }
        XCTAssertTrue(copied)
        let wrongWorkspace = await other.saveReviewedMeal(review)
        XCTAssertFalse(wrongWorkspace)
        XCTAssertTrue(try XCTUnwrap(other.shop).mealOccurrences.isEmpty)

        await model.selectShop(firstID)
        let applied = await model.saveReviewedMeal(review)
        XCTAssertTrue(applied)
        XCTAssertEqual(model.shop?.mealOccurrences.map(\.id), [review.id])
        XCTAssertEqual(model.shop?.contributions.map(\.productName), ["Beans"])
        let saved = try model.exportPayload(), revision = model.revision
        let repeated = await model.saveReviewedMeal(review)
        XCTAssertTrue(repeated)
        XCTAssertEqual(try model.exportPayload(), saved)
        XCTAssertEqual(model.revision, revision)
    }

    func testReusableMealSaveRejectsReplacedOrDeletedOriginalAndCompetingCreation() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let model = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await model.open()
        let create = model.mealEditContext(template: nil, chooseNow: false)
        let original = MealTemplate(title: "Usual supper")
        let saved = await model.saveReviewedMeal(.init(context: create, candidate: original))
        XCTAssertTrue(saved)
        let competing = await model.saveReviewedMeal(.init(context: create, candidate: MealTemplate(title: "Other supper")))
        XCTAssertFalse(competing)
        XCTAssertEqual(model.workspace.mealTemplates, [original])

        let edit = model.mealEditContext(template: original, chooseNow: false)
        var first = original; first.notes = "First edit"; first.revision += 1
        var second = original; second.title = "A different edit"; second.revision += 1
        let firstReview = LedgerMealSaveReview(context: edit, candidate: first)
        let secondReview = LedgerMealSaveReview(context: edit, candidate: second)
        let accepted = await model.saveReviewedMeal(firstReview)
        XCTAssertTrue(accepted)
        let revision = model.revision
        let retried = await model.saveReviewedMeal(firstReview)
        XCTAssertTrue(retried)
        let stale = await model.saveReviewedMeal(secondReview)
        XCTAssertFalse(stale)
        XCTAssertEqual(model.revision, revision)
        XCTAssertEqual(model.workspace.mealTemplates, [first])
        let deleted = await model.change(key: "delete-usual-supper") { $0.mealTemplates.removeAll() }
        XCTAssertTrue(deleted)
        let afterDeletion = await model.saveReviewedMeal(secondReview)
        XCTAssertFalse(afterDeletion)
        XCTAssertTrue(model.workspace.mealTemplates.isEmpty)
    }

    func testOversizedSavePreservesCommittedPickupAndAllowsSmallerEdit() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let started = await model.startShop(title: "Original pickup")
        XCTAssertTrue(started)
        let original = try model.exportPayload()
        let revision = model.revision

        // Quotation marks fit the note limit but take two bytes each in JSON.
        let notes = String(repeating: "\"", count: 8192)
        let dinners = (1...260).map { MealTemplate(title: "Dinner \($0)", notes: notes) }
        var candidate = model.workspace
        candidate.mealTemplates = dinners
        try candidate.validate()
        XCTAssertGreaterThan(try payload(candidate).count, LedgerStore.maximumPayloadBytes)

        let oversized = await model.change(key: "dinners") { $0.mealTemplates = dinners }
        XCTAssertFalse(oversized)
        XCTAssertFalse(model.hasPendingSave)
        XCTAssertEqual(model.error, ledgerText("This change is too large to save. Reduce the amount of data and try again."))
        XCTAssertEqual(model.revision, revision)
        XCTAssertEqual(try model.exportPayload(), original)

        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertEqual(try reopened.exportPayload(), original)
        let smaller = await model.change(key: "dinners") { $0.mealTemplates = [dinners[0]] }
        XCTAssertTrue(smaller)
        XCTAssertEqual(model.workspace.mealTemplates, [dinners[0]])
        XCTAssertEqual(model.revision, revision + 1)
    }

    func testCommittedCandidateMatchesDurableBytesAndReopenedWorkspace() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let started = await model.startShop(title: "Reviewed capture"); XCTAssertTrue(started)
        let shopID = try XCTUnwrap(model.shop?.id)
        let line = CaptureImportLine(originalText: "two packs rice", name: "rice", packCount: 2,
            amountPerPack: Quantity(amount: try Rational(3, 2), unit: .kilogram, originalLiteral: "1.5 kg"), purpose: "dinner")
        let preview = try XCTUnwrap(model.shop).stageCaptureImport(id: UUID(), originalText: line.originalText, source: .voice, lines: [line])
        // Queue an edit from the UI actor before the first save suspends for encoding.
        // Hold the SQLite writer until the competing task runs, independent of scheduling.
        var connection: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &connection), SQLITE_OK)
        let lock = try XCTUnwrap(connection)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        var competingEdit: Task<Bool, Never>?
        let initialRevision = model.revision
        let imported = await model.editShop(key: "capture", shopID: shopID) { shop in
            try shop.commitImport(preview)
            competingEdit = Task { @MainActor in
                defer { XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK) }
                XCTAssertTrue(model.saving)
                XCTAssertEqual(model.revision, initialRevision)
                return await model.startShop(title: "Overlapping pickup")
            }
        }
        let competing = try XCTUnwrap(competingEdit)
        let accepted = await competing.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(model.revision, initialRevision + 1)
        XCTAssertTrue(imported); XCTAssertFalse(model.hasPendingSave)
        let committed = model.workspace
        let exported = try model.exportPayload()
        XCTAssertEqual(try LedgerModel.validatePayload(exported), committed)
        let store = try LedgerStore(url: url)
        let record = try await store.load()
        XCTAssertEqual(record?.payload, exported)
        let reopened = LedgerModel(databaseURL: url); await reopened.open()
        XCTAssertEqual(reopened.workspace, committed)
        XCTAssertEqual(reopened.revision, model.revision)
        let revision = model.revision
        let retried = await model.editShop(key: "capture", shopID: shopID) { try $0.commitImport(preview) }
        XCTAssertTrue(retried); XCTAssertEqual(model.revision, revision)
        XCTAssertEqual(model.workspace, committed)
    }

    func testPickupDetailsRecognizeOnlyTheirOwnSavedRevisionDuringDismissal() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let started = await model.startShop(title: "Garbanzos")
        XCTAssertTrue(started)
        let original = try XCTUnwrap(model.shop)
        let workspaceID = try XCTUnwrap(model.sourceWorkspaceID)
        var review = LedgerFactsReview(original: original, workspaceID: workspaceID)
        var draft = original.basis
        draft.branch = "Mercado Nogal, sucursal Lago"
        let saved = await model.editShop(key: "basis", shopID: original.id) { shop in
            try review.apply(draft, evidenceFor: draft.retailerTerms, to: &shop)
            XCTAssertEqual(review.status(for: model.shop, in: workspaceID), .editing)
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(review.status(for: model.shop, in: workspaceID), .saved)
        XCTAssertEqual(review.status(for: model.shop, in: UUID()), .stale)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertEqual(reopened.shop?.basis.branch, draft.branch)
        XCTAssertEqual(reopened.shop?.revisionID, review.submittedRevision)

        // Matching branch text is insufficient if another writer advanced the revision.
        let edited = await model.editShop(key: "add-line", shopID: original.id) { shop in
            try shop.addManualLine(name: "Rice", quantity: nil)
        }
        XCTAssertTrue(edited)
        XCTAssertEqual(model.shop?.basis.branch, draft.branch)
        XCTAssertEqual(review.status(for: model.shop, in: workspaceID), .stale)
    }

    func testFilteredListReusesOnlyTheCommittedSnapshotThroughCheckAndUndo() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        var list = ShoppingLedger(title: "Market")
        let pear = try list.addManualLine(name: "Pear", quantity: Quantity(amount: Rational(4), unit: .count, originalLiteral: "4"))
        let tea = try list.addManualLine(name: "Tea", quantity: nil)
        let original = list
        let seeded = await model.change(key: "seed") {
            $0.shops = [original]
            $0.selectedShopID = original.id
        }
        XCTAssertTrue(seeded)
        let before = try XCTUnwrap(model.groceryList)
        let query = "pear"
        let visible = before.rows(search: query, excluding: [])
        XCTAssertEqual(visible.groups.flatMap(\.lines).map(\.id), [pear])
        XCTAssertEqual(visible.count, 2)
        XCTAssertEqual(before.rows(search: query, excluding: [pear]).groups.flatMap(\.lines), [])
        XCTAssertEqual(before.rows(search: query, excluding: [tea]).count, 1)
        XCTAssertEqual(try before.quantities.quantity(for: original.lines[0]), try original.quantity(forLineID: pear))
        model.search = query
        XCTAssertTrue(before === model.groceryList)

        var sawPending = false
        let picked = await model.changeGroceryCheck(original.lines[0], in: original, checked: true) {
            if model.hasPendingSave {
                sawPending = true
                XCTAssertTrue(model.saving)
                XCTAssertTrue(before === model.groceryList)
                XCTAssertFalse(model.shop?.lines[0].isChecked ?? true)
            }
            return true
        }
        XCTAssertTrue(picked)
        XCTAssertTrue(sawPending)
        let after = try XCTUnwrap(model.groceryList)
        XCTAssertFalse(before === after)
        XCTAssertTrue(after.rows(search: query, excluding: []).groups.flatMap(\.lines).isEmpty)
        XCTAssertEqual(after.checked.map(\.id), [pear])
        let revision = model.revision
        let stale = await model.changeGroceryCheck(original.lines[0], in: original, checked: true)
        XCTAssertFalse(stale)
        XCTAssertEqual(model.revision, revision)
        XCTAssertFalse(model.hasPendingSave)
        XCTAssertTrue(after === model.groceryList)

        let undo = await model.changeGroceryCheck(after.checked[0], in: after.shop, checked: false)
        XCTAssertTrue(undo)
        XCTAssertEqual(model.search, query)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        for ledger in [model, reopened] {
            let restored = try XCTUnwrap(ledger.groceryList)
            XCTAssertEqual(restored.rows(search: query, excluding: []).groups.flatMap(\.lines).map(\.id), [pear])
            XCTAssertTrue(restored.checked.isEmpty)
            XCTAssertEqual(restored.shop.lines.map(\.id), [pear, tea])
        }
    }

    func testInStoreCheckRecordsOneAisleAndUncheckingRemovesItWithThePick() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        var list = ShoppingLedger(basis: ShopBasis(branch: "Market"))
        let id = try list.addManualLine(name: "Bananas", quantity: .init(amount: Rational(3), unit: .count, originalLiteral: "3"))
        let original = list
        let seeded = await model.change(key: "seed") {
            $0.shops = [original]
            $0.selectedShopID = original.id
            _ = try $0.listLayout.matchStore(in: original, to: nil)
            try $0.listLayout.setDepartment("Fruit", for: original.lines[0], in: original, remember: true)
            try $0.listLayout.setAisleLearning(true, in: original)
        }
        XCTAssertTrue(seeded)
        let layout = model.workspace.listLayout
        let saved = await model.changeGroceryCheck(original.lines[0], in: original, checked: true, origin: .inStore)
        XCTAssertTrue(saved)
        let picked = try XCTUnwrap(model.shop)
        var expected = layout
        expected.recordAislePick(for: id, in: picked)
        XCTAssertNotEqual(expected, layout)
        XCTAssertEqual(model.workspace.listLayout, expected)
        let removed = await model.changeGroceryCheck(picked.lines[0], in: picked, checked: false, origin: .inStore)
        XCTAssertTrue(removed)
        XCTAssertEqual(model.workspace.listLayout, layout)
        let one = await model.editShop(key: "one", shopID: original.id) {
            try $0.pickPart(lineID: id, amount: .one, expectedRevision: $0.revisionID)
            // Editing notes retires the Undo snapshot. The in-store button
            // then clears the remaining physical pick directly.
            try $0.updateLine(lineID: id, name: "Bananas", notes: "Green", aisle: $0.lines[0].aisle)
        }
        XCTAssertTrue(one)
        let partial = try XCTUnwrap(model.shop)
        XCTAssertTrue(partial.lines[0].hasPartialTripPick)
        XCTAssertNil(partial.lines[0].tripUndo)
        let putBack = await model.changeGroceryCheck(partial.lines[0], in: partial, checked: false, origin: .inStore)
        XCTAssertTrue(putBack)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertNil(try XCTUnwrap(reopened.shop).pickedQuantity(forLineID: id))
        XCTAssertEqual(reopened.shop?.lines.first?.notes, "Green")
        XCTAssertEqual(reopened.workspace.listLayout, layout)
    }

    func testDelayedNameSaveCannotUseAReplacementPantryAuthorization() async throws {
        final class Session { var active = true }
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LedgerModel(databaseURL: root.appendingPathComponent("ledger.sqlite"), usesLivePantry: true)
        await model.open()
        let first = Session()
        try await model.bindPrivatePantryRecovery(nil, authorize: { first.active }, allowLedgerErasure: { true })
        let original = try XCTUnwrap(model.captureWriteAuthorization(nil))
        XCTAssertTrue(original())
        let created = await model.startShop(title: "Market", authorize: original)
        XCTAssertTrue(created)
        let id = try XCTUnwrap(model.shop?.id)
        let revision = model.revision
        first.active = false
        model.suspendPrivatePantryBinding()
        try await model.bindPrivatePantryRecovery(nil, authorize: { true }, allowLedgerErasure: { true })
        XCTAssertFalse(original())
        let renamed = await model.editShop(key: "rename-\(id)", shopID: id, authorize: original) {
            $0.title = "Wrong household"
        }
        XCTAssertFalse(renamed)
        XCTAssertEqual(model.revision, revision)
        XCTAssertEqual(model.shop?.title, "Market")
        XCTAssertFalse(model.hasPendingSave)
        let current = try XCTUnwrap(model.captureWriteAuthorization(nil))
        let saved = await model.editShop(key: "rename-\(id)", shopID: id, authorize: current) {
            $0.title = "Weekend market"
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(model.shop?.title, "Weekend market")
    }

    func testRevokedCheckDoesNotPublishAChangedRowOrLeaveAReservation() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        var shop = ShoppingLedger()
        _ = try shop.addManualLine(name: "Grapes", quantity: nil)
        let saved = shop
        let seeded = await model.change(key: "seed") {
            $0.shops = [saved]
            $0.selectedShopID = saved.id
        }
        XCTAssertTrue(seeded)
        let source = try XCTUnwrap(model.groceryList)
        let initial = model.revision
        let replay = await model.editShop(key: "unchanged", shopID: saved.id, authorize: { !model.saving }) { _ in }
        XCTAssertFalse(replay)
        XCTAssertEqual(model.revision, initial)
        XCTAssertFalse(model.hasPendingSave)
        XCTAssertFalse(model.saving)
        let denied = await model.changeGroceryCheck(saved.lines[0], in: saved, checked: true) { !model.saving }
        XCTAssertFalse(denied)
        XCTAssertFalse(model.saving)
        XCTAssertFalse(model.hasPendingSave)
        XCTAssertTrue(model.groceryList === source)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertEqual(reopened.shop, saved)
        let retried = await model.changeGroceryCheck(saved.lines[0], in: saved, checked: true)
        XCTAssertTrue(retried)
    }

    func testSaveRecoveryDoesNotInsertAListRowDuringANormalCheck() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = LedgerModel(databaseURL: root.appendingPathComponent("ledger.sqlite"))
        await model.open()
        var list = ShoppingLedger(title: "Market")
        let id = try list.addManualLine(name: "Pears", quantity: nil)
        let original = list
        let seeded = await model.change(key: "seed") {
            $0.shops = [original]
            $0.selectedShopID = original.id
        }
        XCTAssertTrue(seeded)
        var checkedPendingSnapshot = false
        let saved = await model.editShop(key: "check", shopID: original.id, authorize: {
            if model.hasPendingSave {
                checkedPendingSnapshot = true
                XCTAssertTrue(model.saving)
                XCTAssertFalse(model.needsListSaveRecovery)
            }
            return true
        }) { try $0.setChecked(lineID: id, checked: true) }
        XCTAssertTrue(saved)
        XCTAssertTrue(checkedPendingSnapshot)
        XCTAssertFalse(model.needsListSaveRecovery)
        XCTAssertTrue(model.shop?.lines.first?.isChecked == true)
    }

    func testPickupDetailsForeignSaveKeepsDraftPendingUntilExplicitReview() async throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let started = await model.startShop(title: "Garbanzos")
        XCTAssertTrue(started)
        let original = try XCTUnwrap(model.shop)
        let workspaceID = try XCTUnwrap(model.sourceWorkspaceID)
        var review = LedgerFactsReview(original: original, workspaceID: workspaceID)
        var draft = original.basis
        draft.branch = "Lago"
        let foreign = LedgerModel(databaseURL: url)
        await foreign.open()
        let advanced = await foreign.editShop(key: "other-shopper", shopID: original.id) { shop in
            var changed = shop.basis
            changed.branch = "Norte"
            try shop.updateBasis(changed, evidenceFor: changed.retailerTerms, reviewing: shop.revisionID)
            try shop.addManualLine(name: "Peppers", quantity: nil)
        }
        XCTAssertTrue(advanced)
        let saved = await model.editShop(key: "basis", shopID: original.id) { shop in
            try review.apply(draft, evidenceFor: draft.retailerTerms, to: &shop)
        }
        XCTAssertFalse(saved)
        XCTAssertTrue(model.hasPendingSave)
        XCTAssertTrue(model.needsListSaveRecovery)
        XCTAssertEqual(review.status(for: model.shop, in: workspaceID), .editing)
        let retry = await model.retrySave()
        XCTAssertFalse(retry)
        XCTAssertTrue(model.hasPendingSave)
        XCTAssertTrue(model.needsListSaveRecovery)
        await model.discardPendingSave()
        var latest = try XCTUnwrap(model.shop)
        XCTAssertEqual(review.status(for: latest, in: workspaceID), .stale)
        XCTAssertThrowsError(try review.apply(draft, evidenceFor: draft.retailerTerms, to: &latest))
        XCTAssertEqual(latest, foreign.shop)
        XCTAssertNil(review.renewed(for: latest, in: UUID()))
        review = try XCTUnwrap(review.renewed(for: latest, in: workspaceID))
        XCTAssertEqual(review.original.basis.branch, "Norte")
        XCTAssertEqual(draft.branch, "Lago")
        let accepted = await model.editShop(key: "reviewed-basis", shopID: latest.id) { shop in
            try review.apply(draft, evidenceFor: draft.retailerTerms, to: &shop)
        }
        XCTAssertTrue(accepted)
        XCTAssertFalse(model.needsListSaveRecovery)
        XCTAssertEqual(review.status(for: model.shop, in: workspaceID), .saved)
        XCTAssertEqual(model.shop?.basis.branch, "Lago")
        XCTAssertEqual(model.shop?.lines.map(\.name), ["Peppers"])
    }

    func testExternalHeadRemainsAuthoritativeAfterStaleSaveAndDiscard() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url); await model.open()
        let started = await model.startShop(title: "Original"); XCTAssertTrue(started)
        let before = model.workspace, shopID = try XCTUnwrap(model.shop?.id)
        var foreign = before
        try foreign.shops[0].addManualLine(name: "Saved elsewhere", quantity: nil)
        let store = try LedgerStore(url: url)
        try await store.save(payload: payload(foreign), expectedRevision: model.revision, operationID: UUID(), savedAt: Date())
        let changed = await model.editShop(key: "stale", shopID: shopID) { try $0.addManualLine(name: "Pending", quantity: nil) }
        XCTAssertFalse(changed); XCTAssertTrue(model.hasPendingSave); XCTAssertEqual(model.workspace, before)
        await model.discardPendingSave()
        XCTAssertFalse(model.hasPendingSave); XCTAssertEqual(model.workspace, foreign)
        XCTAssertEqual(try LedgerModel.validatePayload(model.exportPayload()), foreign)
    }

    func testDecodedDomainCorruptionStillRejectsOpenAndReload() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url); await model.open()
        let started = await model.startShop(title: "Valid"); XCTAssertTrue(started)
        let before = model.workspace
        var corrupted = before; corrupted.selectedShopID = UUID()
        let bytes = try payload(corrupted)
        XCTAssertThrowsError(try LedgerModel.validatePayload(bytes))
        let store = try LedgerStore(url: url)
        try await store.save(payload: bytes, expectedRevision: model.revision, operationID: UUID(), savedAt: Date())
        await model.discardPendingSave()
        XCTAssertEqual(model.workspace, before); XCTAssertNotNil(model.error)
        let reopened = LedgerModel(databaseURL: url); await reopened.open()
        XCTAssertFalse(reopened.ready); XCTAssertNotNil(reopened.error)
        XCTAssertTrue(reopened.workspace.shops.isEmpty)
    }
}
