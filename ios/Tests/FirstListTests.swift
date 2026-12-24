import XCTest
import LocalStore
import CoreDomain
@testable import RoomInTheCart

@MainActor final class FirstListTests: XCTestCase {
    func testCloseResumeReviewCommitExportAndUndoUseExistingLedger() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite"), owner = Data(repeating: 7, count: 32)
        let ledger = LedgerModel(databaseURL: url)
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let editor = try FirstListEditor(store: store, owner: owner, base: 0, saved: nil, authorize: { true })
        var contents = editor.content
        contents.original = "2 kg arroz\ncebollas"
        editor.update(contents)
        contents.original += "\n3 limones"
        let saved = await editor.flush(contents)
        XCTAssertNotNil(saved); XCTAssertNil(ledger.shop)
        var oversized = contents
        oversized.original = String(repeating: "x", count: StagedListImport.maximumTextBytes + 1)
        let rejected = await editor.flush(oversized)
        XCTAssertNil(rejected)
        XCTAssertTrue(editor.failed)
        let restoredVersion = await editor.flush(contents)
        XCTAssertEqual(restoredVersion, saved)
        XCTAssertFalse(editor.failed)
        XCTAssertNil(ledger.shop)
        XCTAssertFalse(String(decoding: try ledger.exportPayload(), as: UTF8.self).contains("cebollas"))

        let resumed = LedgerModel(databaseURL: url)
        await resumed.open()
        let newStore = try XCTUnwrap(resumed.firstListStore)
        let restored = try await newStore.firstListDraft(owner: owner)
        let session = try FirstListEditor(store: newStore, owner: owner, base: 0, saved: restored, authorize: { true })
        XCTAssertEqual(session.content, contents)
        let candidate = ShoppingLedger(id: contents.shopID, title: "Pedido")
        let review = try candidate.stageImport(text: contents.original, importID: contents.importID)
        contents.preview = review; contents.choices = LedgerImportReview.initialChoices(review)
        let stored = await session.flush(contents)
        let reviewed = try XCTUnwrap(stored)
        let savedReview = try await newStore.firstListDraft(owner: owner)
        let reopenedReview = try FirstListEditor(store: newStore, owner: owner, base: 0, saved: savedReview, authorize: { true })
        XCTAssertEqual(reopenedReview.content.preview, review)
        XCTAssertEqual(reopenedReview.content.choices, contents.choices)
        let denied = await resumed.commitFirstList(review, decisions: contents.choices, draft: reviewed, title: candidate.title, authorize: { false })
        XCTAssertFalse(denied); XCTAssertNil(resumed.shop)
        let retryVersion = await reopenedReview.flush(contents)
        XCTAssertEqual(retryVersion, reviewed)
        let accepted = await resumed.commitFirstList(review, decisions: contents.choices, draft: try XCTUnwrap(retryVersion), title: candidate.title, authorize: { true })
        XCTAssertTrue(accepted); XCTAssertEqual(resumed.workspace.shops.count, 1)
        XCTAssertEqual(resumed.shop?.importBatches.first?.preview.originalText, contents.original)
        let afterSave = try await newStore.firstListDraft(owner: owner)
        XCTAssertNil(afterSave)
        let exported = try LedgerModel.validatePayload(resumed.exportPayload())
        XCTAssertEqual(exported, resumed.workspace)
        let next = LedgerModel(databaseURL: url)
        await next.open()
        let undone = await next.editShop(key: "undo-first", shopID: candidate.id) { try $0.undoImport(batchID: review.id) }
        XCTAssertTrue(undone); XCTAssertNotNil(next.shop?.importBatches.first?.undoneAt)
    }
    func testFirstPastedListKeepsTheDuplicateDecisionAndUndonePickAfterOfflineReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let url = directory.appendingPathComponent("ledger.sqlite")
        let ledger = LedgerModel(databaseURL: url)
        cleanup.track(ledger)
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let editor = try FirstListEditor(store: store, owner: Data(repeating: 1, count: 32), base: ledger.revision,
                                         saved: nil, authorize: { true })
        var draft = editor.content
        draft.original = "Eggs\nRice\nMilk\nRice"
        draft.source = .paste
        let shop = ShoppingLedger(id: draft.shopID)
        let preview = try shop.stageImport(text: draft.original, source: .paste, importID: draft.importID,
                                           reviewPackageCounts: true)
        let duplicate = try XCTUnwrap(preview.lines.last)
        draft.preview = preview
        draft.choices = LedgerImportReview.initialChoices(preview)
        XCTAssertNil(draft.choices[duplicate.id])
        draft.choices[duplicate.id] = .skip
        let flushed = await editor.flush(draft)
        let saved = await ledger.commitFirstList(preview, decisions: draft.choices, draft: try XCTUnwrap(flushed),
                                                 title: "Groceries", authorize: { true })
        XCTAssertTrue(saved)
        let list = try XCTUnwrap(ledger.shop)
        let rice = try XCTUnwrap(list.lines.first { $0.name == "Rice" })
        let picked = await ledger.changeGroceryCheck(rice, in: list, checked: true)
        XCTAssertTrue(picked)
        let updated = try XCTUnwrap(ledger.shop)
        let checked = try XCTUnwrap(updated.lines.first { $0.id == rice.id })
        let undone = await ledger.changeGroceryCheck(checked, in: updated, checked: false)
        XCTAssertTrue(undone)

        let reopened = LedgerModel(databaseURL: url)
        cleanup.track(reopened)
        await reopened.open()
        let groceries = try XCTUnwrap(reopened.shop)
        XCTAssertEqual(groceries.id, draft.shopID)
        XCTAssertEqual(groceries.lines.map(\.name), ["Eggs", "Rice", "Milk"])
        XCTAssertTrue(groceries.recentlyChecked.isEmpty)
        XCTAssertEqual(groceries.importBatches.first?.decisions[duplicate.id], .skip)
    }

    func testTypingBeforeFirstReturnFinishesKeepsTheNextNameSeparateAcrossReopening() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let ledger = LedgerModel(databaseURL: url)
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let persona = Data(repeating: 6, count: 32)
        let owner = LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: nil)
        let editor = try QuickGroceryDraft(shopID: nil, store: store, owner: owner, record: nil)
        editor.type("pan", revision: ledger.revision)
        editor.beginNextEntry()
        XCTAssertEqual(editor.editorText, "")
        // Deliver the next key before the first SQLite writer can run.
        editor.type("p", revision: ledger.revision)
        XCTAssertEqual(editor.text, "pan")
        XCTAssertEqual(editor.editorText, "p")
        let firstReady = await editor.prepareToSubmit("pan", revision: ledger.revision)
        XCTAssertTrue(firstReady)
        editor.type("per", revision: ledger.revision)
        let version = try XCTUnwrap(editor.version)
        let first = try XCTUnwrap(QuickGrocery.stage("pan", in: ShoppingLedger()))
        let saved = await ledger.addQuickGrocery(first, selectedShopID: nil, workspaceID: store.workspaceID,
                                                quickDraft: version, persona: persona, authorize: { true })
        XCTAssertTrue(saved)
        let destination = LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: first.shopID)
        let second = try QuickGroceryDraft(shopID: first.shopID, store: store, owner: destination, record: nil)
        second.continueAfterFirstAdd(from: editor, persona: persona, consumed: version,
                                     wording: "pan", revision: ledger.revision)
        XCTAssertEqual(second.editorText, "per")
        second.type("peras", revision: ledger.revision)
        let secondReady = await second.prepareToSubmit("peras", revision: ledger.revision)
        XCTAssertTrue(secondReady)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertEqual(reopened.shop?.lines.map(\.name), ["pan"])
        let remaining = try await reopened.firstListStore?.firstListDraft(owner: destination)
        XCTAssertEqual(remaining?.payload, Data("peras".utf8))

        let token = try XCTUnwrap(second.version)
        let shop = try XCTUnwrap(ledger.shop)
        let another = try XCTUnwrap(QuickGrocery.stage("peras", in: shop))
        second.beginNextEntry()
        second.type("aceite", revision: ledger.revision)
        let appended = await ledger.addQuickGrocery(another, selectedShopID: shop.id, workspaceID: store.workspaceID,
                                                   quickDraft: token, persona: persona, authorize: { true })
        XCTAssertTrue(appended)
        await second.committed(token, wording: "peras", revision: ledger.revision)
        let ready = await second.prepareToSubmit("aceite", revision: ledger.revision)
        XCTAssertTrue(ready)
        XCTAssertEqual(ledger.shop?.lines.map(\.name), ["pan", "peras"])
        XCTAssertEqual(second.editorText, "aceite")

        // A failed submission can refocus the original name. A subsequent
        // retry on this same list must also clear the visible native editor.
        let last = try XCTUnwrap(second.version)
        let retryList = try XCTUnwrap(ledger.shop)
        let oil = try XCTUnwrap(QuickGrocery.stage("aceite", in: retryList))
        second.beginNextEntry()
        second.markInterruptedReturn(queuedForRetry: true)
        second.resumeInterruptedReturn(persona: persona, store: store, revision: ledger.revision)
        XCTAssertEqual(second.editorText, "aceite")
        let beforeRetry = second.editorReplacement
        let retried = await ledger.addQuickGrocery(oil, selectedShopID: retryList.id, workspaceID: store.workspaceID,
                                                 quickDraft: last, persona: persona, authorize: { true })
        XCTAssertTrue(retried)
        await second.committed(last, wording: "aceite", revision: ledger.revision)
        XCTAssertTrue(second.editorText.isEmpty)
        XCTAssertGreaterThan(second.editorReplacement, beforeRetry)
        let beforeTyping = second.editorReplacement
        second.type("naranjas", revision: ledger.revision)
        XCTAssertEqual(second.editorReplacement, beforeTyping)
        let persisted = await second.prepareToSubmit("naranjas", revision: ledger.revision)
        XCTAssertTrue(persisted)
        XCTAssertEqual(ledger.shop?.lines.map(\.name), ["pan", "peras", "aceite"])
    }

    func testReturnDuringSaveKeepsTheSecondAndThirdNamesOnSeparateLinesAfterReopening() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let ledger = LedgerModel(databaseURL: url)
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let persona = Data(repeating: 7, count: 32)
        let owner = LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: nil)
        let draft = try QuickGroceryDraft(shopID: nil, store: store, owner: owner, record: nil)
        draft.type("pan", revision: ledger.revision)
        XCTAssertFalse(draft.retainLineBreakWhileSaving(busy: false, revision: ledger.revision))
        draft.beginNextEntry()
        draft.type("sal", revision: ledger.revision)
        XCTAssertTrue(draft.retainLineBreakWhileSaving(busy: true, revision: ledger.revision))
        draft.type(draft.editorText + "leche", revision: ledger.revision)
        XCTAssertEqual(draft.editorText, "sal\nleche")
        let ready = await draft.prepareToSubmit("pan", revision: ledger.revision)
        XCTAssertTrue(ready)
        let version = try XCTUnwrap(draft.version)
        let first = try XCTUnwrap(QuickGrocery.stage("pan", in: ShoppingLedger()))
        let saved = await ledger.addQuickGrocery(first, selectedShopID: nil, workspaceID: store.workspaceID,
                                                quickDraft: version, persona: persona, authorize: { true })
        XCTAssertTrue(saved)
        let key = LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: first.shopID)
        let second = try QuickGroceryDraft(shopID: first.shopID, store: store, owner: key, record: nil)
        second.continueAfterFirstAdd(from: draft, persona: persona, consumed: version,
                                     wording: "pan", revision: ledger.revision)
        let flushed = await second.prepareToSubmit("sal\nleche", revision: ledger.revision)
        XCTAssertTrue(flushed)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        let remaining = try await reopened.firstListStore?.firstListDraft(owner: key)
        XCTAssertEqual(remaining?.payload, Data("sal\nleche".utf8))
        XCTAssertEqual(reopened.shop?.lines.map(\.name), ["pan"])
    }

    func testPastedLineBreakAndAnInterruptedReturnLeaveTwoNamesForReview() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let persona = Data(repeating: 3, count: 32)
        let key = LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: nil)
        let draft = try QuickGroceryDraft(shopID: nil, store: store, owner: key, record: nil)
        draft.type("panperas", revision: 0)
        draft.type("pan\nperas", revision: 0)
        XCTAssertEqual(draft.editorText, "pan\nperas")
        draft.type("pan", revision: 0)
        draft.beginNextEntry()
        let originalReady = await draft.prepareToSubmit("pan", revision: 0)
        XCTAssertTrue(originalReady)
        XCTAssertTrue(draft.canHandOffToBulkReview)
        draft.type("peras", revision: 0)
        XCTAssertFalse(draft.canHandOffToBulkReview, "The old single name must not enter bulk review alone.")
        draft.markInterruptedReturn(queuedForRetry: false)
        draft.resumeInterruptedReturn(persona: Data(repeating: 4, count: 32), store: store, revision: 0)
        let beforeActivation = try await store.firstListDraft(owner: key)
        XCTAssertEqual(beforeActivation?.payload, Data("pan".utf8))
        XCTAssertEqual(draft.nextEntry, "peras")
        draft.resumeInterruptedReturn(persona: persona, store: store, revision: 0)
        draft.resumeInterruptedReturn(persona: persona, store: store, revision: 0)
        XCTAssertNil(draft.nextEntry)
        let ready = await draft.prepareToSubmit("pan\nperas", revision: 0)
        XCTAssertTrue(ready)
        XCTAssertNil(try QuickGrocery.stage(draft.editorText, in: ShoppingLedger()))
        XCTAssertTrue(ledger.workspace.shops.isEmpty)
        let stored = try await store.firstListDraft(owner: key)
        XCTAssertEqual(stored?.payload, Data("pan\nperas".utf8))
        draft.type("tomate", revision: 0)
        draft.beginNextEntry()
        draft.markInterruptedReturn(queuedForRetry: false)
        draft.resumeInterruptedReturn(persona: persona, store: store, revision: 0)
        XCTAssertNil(draft.nextEntry)
        XCTAssertEqual(draft.editorText, "tomate")
        draft.beginNextEntry()
        draft.type("cebolla", revision: 0)
        draft.markInterruptedReturn(queuedForRetry: true)
        draft.resumeInterruptedReturn(persona: persona, store: store, revision: 0)
        XCTAssertNil(draft.nextEntry)
        let pendingReady = await draft.prepareToSubmit("cebolla", revision: 0)
        XCTAssertTrue(pendingReady, "A queued retry owns the first item. Only the second is pending.")
    }

    func testQuickGroceryTypingAndExplicitAddUseOnlyTheCurrentDraft() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore)
        let key = LedgerStore.quickGroceryDraftOwner(persona: Data(repeating: 3, count: 32), shopID: nil)
        let editor = try QuickGroceryDraft(shopID: nil, store: store, owner: key, record: nil)
        XCTAssertFalse(editor.isRestored)
        for text in ["C", "Ca", "Car"] { editor.update(text, revision: 0) }
        let saved = await editor.prepareToSubmit("Car", revision: 0)
        XCTAssertTrue(saved)
        let record = try await store.firstListDraft(owner: key)
        XCTAssertEqual(record?.payload, Data("Car".utf8))
        XCTAssertTrue(ledger.workspace.shops.isEmpty)
        XCTAssertFalse(String(decoding: try ledger.exportPayload(), as: UTF8.self).contains("Car"))

        let resumed = try QuickGroceryDraft(shopID: nil, store: store, owner: key, record: record)
        XCTAssertTrue(resumed.isRestored)
        resumed.update("Carrots", revision: 0)
        XCTAssertFalse(resumed.isRestored)
        let ready = await resumed.prepareToSubmit("Carrots", revision: 0)
        XCTAssertTrue(ready)
        let version = try XCTUnwrap(resumed.version)
        let preview = try XCTUnwrap(try QuickGrocery.stage("Carrots", in: ShoppingLedger(title: "Pickup")))
        let denied = await ledger.addQuickGrocery(preview, selectedShopID: nil, workspaceID: store.workspaceID, quickDraft: version, authorize: { false })
        XCTAssertFalse(denied)
        let retained = try await store.firstListDraft(owner: key)
        XCTAssertEqual(retained?.version, version)
        let added = await ledger.addQuickGrocery(preview, selectedShopID: nil, workspaceID: store.workspaceID, quickDraft: version, authorize: { true })
        XCTAssertTrue(added)
        await resumed.committed(version, wording: "Carrots", revision: ledger.revision)
        XCTAssertEqual(resumed.text, "")
        let cleared = try await store.firstListDraft(owner: key)
        XCTAssertNil(cleared)
        XCTAssertEqual(ledger.shop?.lines.map(\.name), ["Carrots"])
    }

    func testAppendingRestockPreservesReviewedDraftAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite"), owner = Data(repeating: 6, count: 32)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try LedgerStore(url: url)
        let editor = try FirstListEditor(store: store, owner: owner, base: 0, saved: nil, authorize: { true })
        var input = editor.content
        let shop = ShoppingLedger(id: input.shopID, title: "List")
        input.original = (1...80).map { "Item " + String($0) }.joined(separator: "\n")
        var reviewed = try shop.stageImport(text: input.original, importID: input.importID)
        reviewed.lines[0].name = "Corrected name"
        reviewed.lines[0].quantity = Quantity(amount: .one, unit: .cup, originalLiteral: "1")
        reviewed.lines[1].exclusions = ["sesame"]
        input.preview = reviewed
        input.choices = LedgerImportReview.initialChoices(reviewed)
        let skip = reviewed.lines[2].id
        input.choices[skip] = .skip
        input.explicitSeparate = [reviewed.lines[0].id]
        input.invalidAmounts[reviewed.lines[3].id] = .init(text: "1/", unit: .cup)
        input.matchesAreCurrent = false
        let first = await editor.flush(input); XCTAssertNotNil(first)
        let saved = try await store.firstListDraft(owner: owner)
        let resumed = try FirstListEditor(store: store, owner: owner, base: 0, saved: saved, authorize: { true })
        let next = try resumed.content.appending("5 spice", pantryFood: true, shop: shop)
        let nextVersion = await resumed.flush(next); XCTAssertNotNil(nextVersion)
        let other = try LedgerStore(url: url)
        let record = try await other.firstListDraft(owner: owner)
        let reopened = try FirstListEditor(store: other, owner: owner, base: 0, saved: record, authorize: { true })
        XCTAssertEqual(reopened.content, next)
        let preview = try XCTUnwrap(next.preview)
        XCTAssertEqual(preview.id, reviewed.id)
        XCTAssertEqual(Array(preview.lines.prefix(80)), reviewed.lines)
        XCTAssertEqual(next.choices.filter { $0.key != preview.lines.last?.id }, input.choices)
        XCTAssertEqual(next.explicitSeparate, input.explicitSeparate)
        XCTAssertEqual(next.invalidAmounts, input.invalidAmounts)
        XCTAssertFalse(next.matchesAreCurrent)
        XCTAssertEqual(preview.lines.last?.name, "5 spice")
        XCTAssertNil(preview.lines.last?.quantity)
        XCTAssertEqual(preview.originalText, input.original + "\n5 spice")
        XCTAssertFalse(PantryRestockReview.draftIncludes(food: reviewed.lines[2].name, text: next.original, preview: preview, choices: next.choices))
        XCTAssertFalse(PantryRestockReview.draftIncludes(food: "Item 1", text: next.original, preview: preview, choices: next.choices))
        try await other.close()
        try await store.close()
    }

    func testGroceryReviewCarriesIndependentChoicesThroughAppendAndExactRetry() throws {
        for words in [["Apples", "Bananas", "Oats", "Milk", "Eggs", "Carrots", "Pasta", "Chickpeas", "Lentils", "Whole milk"],
                      ["Manzanas", "Plátanos", "Avena", "Leche", "Huevos", "Zanahorias", "Pasta", "Garbanzos", "Lentejas", "Leche entera"]] {
            var draft = FirstListContents()
            var shop = ShoppingLedger(id: draft.shopID)
            draft.original = words.prefix(8).joined(separator: "\n")
            var preview = try shop.stageImport(text: draft.original, importID: draft.importID)
            preview.lines[3].name = words[9]
            draft.preview = try shop.refreshImportMatches(preview)
            draft.choices = LedgerImportReview.initialChoices(preview)
            draft.choices[preview.lines[2].id] = .skip
            draft.choices[preview.lines[6].id] = .skip
            let appended = try draft.appending(words[8], pantryFood: false, shop: shop)
            let final = try XCTUnwrap(appended.preview)
            XCTAssertEqual(final.id, preview.id)
            XCTAssertEqual(final.lines.prefix(8).map(\.id), preview.lines.map(\.id))
            let review = LedgerImportReview(shop: shop, preview: final, choices: appended.choices)
            XCTAssertTrue(review.isComplete)
            XCTAssertEqual(review.selectionTotals(for: final, destination: shop.title).included, 7)
            try shop.commitImport(final, decisions: review.choices)
            let committed = shop
            try shop.commitImport(final, decisions: review.choices)
            XCTAssertEqual(shop, committed)
            XCTAssertEqual(shop.lines.map(\.name), [words[0], words[1], words[9], words[4], words[5], words[7], words[8]])
            XCTAssertEqual(final.lines[3].originalText, words[3])
        }
    }

    func testRewritingListKeepsUniqueRowsAndRequiresFreshChoicesForRepeatedOrChangedWording() throws {
        var draft = FirstListContents()
        var shop = ShoppingLedger(id: draft.shopID)
        draft.original = "Leche\nArroz\nLeche\nPlátanos\nAvena"
        var old = try shop.stageImport(text: draft.original, importID: draft.importID)
        old.lines[3].quantity = Quantity(amount: .one, unit: .gram, originalLiteral: "1 g")
        draft.preview = old
        draft.choices = LedgerImportReview.initialChoices(old)
        draft.choices[old.lines[0].id] = .skip
        draft.choices[old.lines[2].id] = .addNew
        draft.explicitSeparate = [old.lines[2].id]
        draft.choices[old.lines[4].id] = .skip
        XCTAssertEqual(try draft.reviewingOriginal(in: shop).preview, old)
        draft.original = "Avena\nLeche\nPlátanos\nLeche\nArroz integral"
        let changed = try draft.reviewingOriginal(in: shop)
        let rows = try XCTUnwrap(changed.preview).lines
        XCTAssertEqual(rows[0].id, old.lines[4].id)
        XCTAssertEqual(changed.choices[rows[0].id], .skip)
        XCTAssertEqual(rows[2], old.lines[3])
        for index in [1, 3, 4] {
            XCTAssertFalse(old.lines.contains { $0.id == rows[index].id })
            XCTAssertNil(changed.choices[rows[index].id])
        }
        XCTAssertTrue(changed.explicitSeparate.isEmpty)
        XCTAssertFalse(LedgerImportReview(shop: shop, preview: try XCTUnwrap(changed.preview), choices: changed.choices).isComplete)
        XCTAssertThrowsError(try draft.reviewingOriginal(in: ShoppingLedger()))
        let unrelated = try shop.stageImport(text: "Café")
        try shop.commitImport(unrelated)
        let stale = try draft.reviewingOriginal(in: shop)
        XCTAssertTrue(stale.choices.isEmpty)
        XCTAssertTrue(Set(try XCTUnwrap(stale.preview).lines.map(\.id)).isDisjoint(with: old.lines.map(\.id)))
    }

    func testRepairKeepsOriginalAndAddsOnlyConfirmedGroceriesAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let url = directory.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        cleanup.track(model)
        await model.open()
        let store = try XCTUnwrap(model.firstListStore), owner = Data(repeating: 4, count: 32)
        let editor = try FirstListEditor(store: store, owner: owner, base: model.revision, saved: nil, authorize: { true })
        var draft = editor.content
        let shop = ShoppingLedger(id: draft.shopID)
        let sentence = "tortillas, 2 leches y frijoles"
        draft.original = sentence
        draft.source = .paste
        let original = try shop.stageImport(text: sentence, source: .paste, importID: draft.importID)
        let initial = LedgerImportReview.manualChoices(original)
        XCTAssertEqual(original.lines.map(\.originalText), [sentence])
        XCTAssertTrue(initial.choices.isEmpty)
        XCTAssertTrue(LedgerImportReview.offersSourceRepair(original))
        draft.preview = original
        draft.choices = initial.choices
        draft.sourceRepair = initial.repair

        draft.original = "tortillas\n2 leches\nfrijoles"
        draft = try draft.reviewingOriginal(in: shop)
        let beforeCorrection = draft.groupOffer(in: shop)
        var preview = try XCTUnwrap(draft.preview)
        XCTAssertEqual(beforeCorrection, preview.lines)
        XCTAssertEqual(draft.sourceRepair?.originalText, sentence)
        XCTAssertTrue(draft.choices.isEmpty)
        preview.lines[1].quantity = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        preview.lines[1].name = "leche"
        draft.preview = try shop.refreshImportMatches(preview)
        XCTAssertFalse(draft.includeTogether(beforeCorrection, previewID: preview.id, in: shop))
        let reviewed = draft.groupOffer(in: shop)
        XCTAssertEqual(reviewed.map(\.name), ["tortillas", "leche", "frijoles"])

        var optOut = draft
        optOut.choices[reviewed[0].id] = .skip
        XCTAssertFalse(optOut.includeTogether(reviewed, previewID: preview.id, in: shop))
        let remaining = Array(reviewed.dropFirst())
        XCTAssertTrue(optOut.includeTogether(remaining, previewID: preview.id, in: shop))
        XCTAssertEqual(optOut.choices[reviewed[0].id], .skip)
        XCTAssertTrue(draft.includeTogether(reviewed, previewID: preview.id, in: shop))
        XCTAssertTrue(model.workspace.shops.isEmpty)
        let flushed = await editor.flush(draft)
        let record = try await store.firstListDraft(owner: owner)
        let reopened = try FirstListEditor(store: store, owner: owner, base: model.revision, saved: record, authorize: { true })
        XCTAssertEqual(reopened.content, draft)
        let decisions = reopened.content.currentChoices(in: shop)
        XCTAssertEqual(decisions, Dictionary(uniqueKeysWithValues: reviewed.map { ($0.id, ImportResolution.addNew) }))
        let saved = await model.commitFirstList(try XCTUnwrap(draft.preview), decisions: decisions, draft: try XCTUnwrap(flushed),
                                                title: "Compras", authorize: { true })
        XCTAssertTrue(saved)
        let relaunched = LedgerModel(databaseURL: url)
        cleanup.track(relaunched)
        await relaunched.open()
        let groceries = try XCTUnwrap(relaunched.shop)
        XCTAssertEqual(groceries.id, shop.id)
        XCTAssertEqual(groceries.lines.map(\.name), ["tortillas", "leche", "frijoles"])
        XCTAssertTrue(groceries.lines.allSatisfy { !$0.isChecked })
        XCTAssertEqual(try groceries.lines.map { try groceries.quantity(forLineID: $0.id)?.amount }, [nil, .one, nil])
        XCTAssertEqual(groceries.importBatches.count, 1)
    }

    func testPrintedPackSizeKeepsItsGrocerySelectedInBothLanguages() throws {
        let shop = ShoppingLedger()
        for label in ["2 cans of seltzer, 12 fl. oz. each", "2 latas de frijoles, 15 onzas cada una"] {
            let preview = try shop.stageImport(text: label, source: .typed, reviewPackageCounts: true)
            let row = try XCTUnwrap(preview.lines.first)
            XCTAssertNotNil(row.originalPack?.total, label)
            let review = LedgerImportReview.manualChoices(preview)
            XCTAssertEqual(review.choices[row.id], .addNew, label)
            XCTAssertNil(review.repair, label)
        }
        let multiple = try shop.stageImport(text: "2 cans of beans, corn, 15 oz each")
        XCTAssertTrue(LedgerImportReview.offersSourceRepair(multiple))
    }

    func testGroupRechecksUncertainAmountsMatchesAndVariantNamesInTheReceivingList() throws {
        var draft = FirstListContents()
        var shop = ShoppingLedger(id: draft.shopID)
        _ = try shop.addManualLine(name: "Avena", quantity: nil)
        let original = try shop.stageImport(text: "compras", importID: draft.importID)
        draft.preview = original
        draft.choices = LedgerImportReview.initialChoices(original)
        draft.original = ["pan", "café", "2-3 kg arroz", "avena", "pera", "peras", "sal", "sal",
                          "leche entera", "leche", "limón y pimienta", "1,5 l agua", "macarrones con queso"].joined(separator: "\n")
        draft = try draft.reviewingOriginal(in: shop)
        let preview = try XCTUnwrap(draft.preview)
        XCTAssertEqual(preview.lines.map(\.originalText), draft.original.components(separatedBy: "\n"))
        for name in ["limón y pimienta", "macarrones con queso", "1,5 l agua"] {
            let one = try shop.stageImport(text: name)
            XCTAssertEqual(one.lines.map(\.originalText), [name])
            XCTAssertFalse(LedgerImportReview.offersSourceRepair(one))
        }
        let offer = draft.groupOffer(in: shop)
        XCTAssertTrue(offer.contains { $0.name == "pan" })
        XCTAssertTrue(offer.contains { $0.name == "macarrones con queso" })
        XCTAssertTrue(Set(offer.map(\.id)).isDisjoint(with: preview.lines[2...10].map(\.id)))
        let staleOffer = offer
        draft.invalidAmounts[preview.lines[1].id] = .init(text: "1/", unit: .count)
        XCTAssertFalse(draft.groupOffer(in: shop).contains { $0.id == preview.lines[1].id })
        XCTAssertFalse(draft.includeTogether(staleOffer, previewID: preview.id, in: shop))
        let valid = draft.groupOffer(in: shop)
        XCTAssertFalse(draft.includeTogether(valid, previewID: UUID(), in: shop))
        XCTAssertFalse(draft.includeTogether(valid, previewID: preview.id, in: ShoppingLedger()))
        XCTAssertTrue(draft.includeTogether(valid, previewID: preview.id, in: shop))
        draft.invalidAmounts[preview.lines[0].id] = .init(text: "2/", unit: .count)
        XCTAssertNil(draft.currentChoices(in: shop)[preview.lines[0].id])
        _ = try shop.addManualLine(name: "Frijoles", quantity: nil)
        XCTAssertTrue(draft.groupOffer(in: shop).isEmpty)
        XCTAssertTrue(draft.currentChoices(in: shop).isEmpty)
        XCTAssertFalse(draft.includeTogether(valid, previewID: preview.id, in: shop))
    }

    func testUntraceableSkippedWordingStaysIndividualAcrossLaterRewrites() throws {
        var draft = FirstListContents()
        let shop = ShoppingLedger(id: draft.shopID)
        let prior = try shop.stageImport(text: "Oats\nRice", importID: draft.importID)
        draft.preview = prior
        draft.choices = LedgerImportReview.initialChoices(prior)
        draft.choices[prior.lines[0].id] = .skip
        draft.original = "Rolled oats\nTea\nRice"
        draft = try draft.reviewingOriginal(in: shop)
        XCTAssertTrue(draft.groupOffer(in: shop).isEmpty)
        draft = try JSONDecoder().decode(FirstListContents.self, from: JSONEncoder().encode(draft))
        draft.original = "Whole oats\nGreen tea\nRice"
        draft = try draft.reviewingOriginal(in: shop)
        XCTAssertTrue(draft.groupOffer(in: shop).isEmpty)
        let rows = try XCTUnwrap(draft.preview).lines
        XCTAssertNil(draft.choices[rows[0].id])
        XCTAssertNil(draft.choices[rows[1].id])
        XCTAssertEqual(draft.choices[rows[2].id], .addNew)
    }

    func testAppendingShortcutChecksCombinedLimitsAndRetainsDuplicateDecisions() throws {
        var input = FirstListContents()
        let shop = ShoppingLedger(id: input.shopID, title: "List")
        input.original = "2 eggs"
        let before = try shop.stageImport(text: input.original, importID: input.importID)
        input.preview = before
        input.choices = LedgerImportReview.initialChoices(before)
        let next = try input.appending("3 eggs\n2 kg rice", pantryFood: false, shop: shop)
        let preview = try XCTUnwrap(next.preview)
        XCTAssertEqual(preview.lines[0], before.lines[0])
        XCTAssertEqual(preview.lines[1].duplicateLineIDs, [before.lines[0].proposedLineID])
        XCTAssertNil(next.choices[preview.lines[1].id])
        XCTAssertEqual(preview.lines[2].quantity?.unit, .kilogram)
        XCTAssertEqual(next.choices[preview.lines[2].id], .addNew)
        var choices = next.choices
        choices[preview.lines[1].id] = .addToLine(before.lines[0].proposedLineID)
        var committed = shop
        try committed.commitImport(preview, decisions: choices)
        XCTAssertEqual(committed.lines.count, 2)
        XCTAssertEqual(try committed.quantity(forLineID: before.lines[0].proposedLineID)?.amount, try Rational(5))
        let excess = Array(repeating: "x", count: StagedListImport.maximumLines).joined(separator: "\n")
        XCTAssertThrowsError(try input.appending(excess, pantryFood: false, shop: shop)) {
            XCTAssertEqual($0 as? ImportTextLimit, .nonblankLines(maximum: StagedListImport.maximumLines))
        }
        XCTAssertEqual(input.preview, before)
    }

    func testDiscardClosesTheEditorAndCannotResurrectQueuedTyping() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore), owner = Data(repeating: 4, count: 32)
        let editor = try FirstListEditor(store: store, owner: owner, base: 0, saved: nil, authorize: { true })
        var contents = editor.content
        contents.original = "milk"
        editor.update(contents)
        let discarded = await editor.discard()
        XCTAssertTrue(discarded)
        let lateEdit = await editor.flush(contents)
        XCTAssertNil(lateEdit)
        let draft = try await store.firstListDraft(owner: owner)
        XCTAssertNil(draft)
        XCTAssertNil(ledger.shop)
    }

    func testInterruptedDraftNeedsNewReviewAfterAnotherPickupIsCreated() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        await ledger.open()
        let store = try XCTUnwrap(ledger.firstListStore), owner = Data(repeating: 9, count: 32)
        let first = try FirstListEditor(store: store, owner: owner, base: 0, saved: nil, authorize: { true })
        var old = first.content
        old.original = "onions"
        old.preview = try ShoppingLedger(id: old.shopID, title: "First").stageImport(text: old.original, importID: old.importID)
        let originalVersion = await first.flush(old)
        XCTAssertNotNil(originalVersion)
        let started = await ledger.startShop(title: "Another pickup")
        XCTAssertTrue(started)
        let other = try XCTUnwrap(ledger.shop)
        let saved = try await store.firstListDraft(owner: owner)
        let next = try FirstListEditor(store: store, owner: owner, base: ledger.revision, saved: saved, authorize: { true })
        XCTAssertTrue(next.stale)
        await next.reviewAgain()
        XCTAssertFalse(next.stale)
        var fresh = next.content
        XCTAssertEqual(fresh.original, old.original); XCTAssertNil(fresh.preview)
        XCTAssertNotEqual(fresh.shopID, old.shopID); XCTAssertNotEqual(fresh.importID, old.importID)
        let review = try ShoppingLedger(id: fresh.shopID, title: "First").stageImport(text: fresh.original, importID: fresh.importID)
        fresh.preview = review; fresh.choices = LedgerImportReview.initialChoices(review)
        let flushed = await next.flush(fresh)
        let version = try XCTUnwrap(flushed)
        let accepted = await ledger.commitFirstList(review, decisions: fresh.choices, draft: version, title: "First", authorize: { true })
        XCTAssertTrue(accepted)
        XCTAssertEqual(ledger.workspace.shops.map(\.id), [other.id, fresh.shopID])
        XCTAssertEqual(ledger.workspace.shops.first, other)
    }

}
