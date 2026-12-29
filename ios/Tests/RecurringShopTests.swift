import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor final class RecurringShopTests: XCTestCase {
    private let owner = UUID()
    private let origin = UUID()
    private var shopper: RecurringShop.Shopper { .init(owner: owner.uuidString, pantry: origin) }
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()
    private var today: Date { calendar.date(from: DateComponents(year: 2026, month: 3, day: 18))! }
    private func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: today)! }
    private func header(_ offset: Int, buyer: UUID? = nil) throws -> ReviewedReceiptHeader {
        let date = day(offset)
        return .init(id: UUID(), owner: buyer ?? owner, merchant: "Mercado", date: date, totalMinor: 490,
                     purchaseDay: try MealDay(date: date, timeZoneIdentifier: calendar.timeZone.identifier).iso8601)
    }
    private func line(_ name: String, _ kind: ReviewedReceiptDecision.Kind = .receiptOnly, lot: UUID? = nil) -> ReviewedReceiptDecision {
        .init(id: UUID(), ordinal: 0, original: "Private wording", name: name, kind: kind, lotID: lot, paidMinor: 490)
    }
    private func history(_ names: [String]) throws -> RecurringShop.History {
        var history = RecurringShop.History(now: today, calendar: calendar)
        for day in [-21, -14, -7] {
            history.record(try header(day), lines: names.map { line($0) })
        }
        return history
    }
    private func plan(_ history: RecurringShop.History, stock: [RecurringShop.Stock] = [], workspace: LedgerWorkspace = .init(),
                      needs: [StockNeed] = [], claims: [InventoryReservation] = [], requests: [String] = [],
                      as actor: RecurringShop.Shopper? = nil) -> RecurringShop {
        RecurringShop(history: history, stock: stock, lists: .init(workspace: workspace, closed: [], requests: requests),
                      needs: needs, reservations: claims, workspace: workspace, shopper: actor ?? shopper)
    }

    func testCadenceUsesDistinctLocalDaysAndRepeatedReceiptsAcrossDaylightSaving() throws {
        var history = RecurringShop.History(now: today, calendar: calendar)
        for offset in [-21, -14, -7] {
            let receipt = try header(offset)
            let rows = [line("Milk"), line(" MILK "), line("Toast"), line("Fee", .chargeOrReturn), line("No fill", .missing)]
            history.record(receipt, lines: rows)
            history.record(receipt, lines: rows)
            history.record(try header(offset), lines: [line("Tea")])
        }
        let result = plan(history)
        XCTAssertEqual(result.receipts, 6)
        XCTAssertEqual(result.repeated, 3)
        XCTAssertTrue(result.rows.allSatisfy { $0.staple.interval == 7 && $0.staple.purchaseDays == 3 && $0.staple.due == today })
        let target = ShoppingLedger()
        XCTAssertTrue(result.groups(through: day(-1), destination: target).isEmpty)
        XCTAssertEqual(result.nextDate(after: day(-1), destination: target), today)
        let groups = result.groups(through: today, destination: target)
        XCTAssertEqual(groups.map { Set($0.rows.map(\.id)) }, [Set(["milk", "toast"]), Set(["tea"])])
        XCTAssertTrue(result.rows.allSatisfy { !$0.suggested && $0.count == .uncertain })
    }

    func testWindowAndPhysicalIdentityExcludeOldFutureUndatedAndRelinkedPurchases() throws {
        var history = RecurringShop.History(now: today, calendar: calendar)
        let lot = UUID()
        for i in [-30, -29, -23, 1] {
            history.record(try header(i), lines: [line("Beans", .linked, lot: lot), line("Corn")])
        }
        history.record(.init(id: UUID(), owner: owner, merchant: "Market", date: today, totalMinor: nil), lines: [line("Corn")])
        let result = plan(history)
        XCTAssertEqual(result.receipts, 2)
        XCTAssertEqual(result.rows.map(\.id), ["corn"])
        XCTAssertEqual(result.rows.first?.staple.interval, 6)
        XCTAssertFalse(try XCTUnwrap(result.rows.first).suggested)
    }

    func testExistingMealsOpenListsRequestsCountsAndReservationsConstrainReview() throws {
        let names = ["Rice", "Milk", "Apple", "Broth", "Tea", "Lime", "Tofu"]
        var history = try history(names)
        let noFood = Quantity(amount: .zero, unit: .count, originalLiteral: "0")
        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        let lots: [InventoryLot] = names.map { name in
            let id = UUID()
            let count: InventoryCount
            switch name {
            case "Tea": count = .unknown
            case "Tofu": count = .haveEnough
            case "Broth": count = .exact(one)
            default: count = .exact(noFood)
            }
            return InventoryLot(id: id, foodID: UUID(), name: name, source: .manual(originID: origin, sourceID: id),
                                revision: 2, location: .fridge, unit: .count, count: count, observationID: UUID(),
                                confirmedAt: today, updatedAt: today)
        }
        history.record(try header(-3), lines: lots.map { line($0.name, .stored, lot: $0.id) })
        let broth = lots[3]
        let claim = InventoryReservation(id: UUID(), originID: origin, revision: 1, foodID: broth.foodID, lotID: broth.id,
                                         name: "Lunch", amount: one, priority: .protected)
        let projection = try InventoryProjection.build(originID: origin, lots: lots, reservations: [claim], at: today)
        let stock = lots.map { lot in RecurringShop.Stock(lot: lot, free: projection.lots.first { $0.id == lot.id }?.free) }
        var other = ShoppingLedger()
        try other.addManualLine(name: " MILK ", quantity: nil)
        let dinner = StockNeed(id: UUID(), foodID: lots[0].foodID, name: "Dinner starch", amount: one, priority: .required)
        let result = plan(history, stock: stock, workspace: .init(shops: [other]), needs: [dinner], claims: [claim], requests: ["Apple"])
        XCTAssertEqual(result.covered, 4)
        XCTAssertEqual(result.rows.filter(\.suggested).map(\.id), ["lime"])
        XCTAssertEqual(result.rows.first { $0.id == "broth" }?.count, .held)
        XCTAssertEqual(result.rows.first { $0.id == "tea" }?.count, .uncertain)
        XCTAssertEqual(result.groups(through: today, destination: other).flatMap(\.rows).map(\.id), ["lime"])
    }

    func testPositiveRecountWithoutTargetKeepsMilkInReviewWithItsFreeAmount() throws {
        var history = RecurringShop.History(now: today, calendar: calendar)
        let id = UUID()
        history.record(try header(-21), lines: [line("Milk")])
        history.record(try header(-14), lines: [line("Milk")])
        history.record(try header(-7), lines: [line("Milk", .stored, lot: id)])
        let ounce = Quantity(amount: .one, unit: .fluidOunce, originalLiteral: "1")
        let milk = InventoryLot(id: id, foodID: UUID(), name: "Milk", source: .manual(originID: origin, sourceID: id),
                                revision: 2, location: .fridge, unit: .fluidOunce, count: .exact(ounce),
                                observationID: UUID(), confirmedAt: today, updatedAt: today)
        let result = plan(history, stock: [.init(lot: milk, free: ounce)])
        XCTAssertEqual(result.covered, 0)
        let row = try XCTUnwrap(result.groups(through: today, destination: ShoppingLedger()).first?.rows.first)
        XCTAssertEqual(row.id, "milk")
        XCTAssertEqual(row.count, .uncertain)
        XCTAssertEqual(row.freeByBatch, [ounce])
        XCTAssertFalse(row.suggested)
    }

    func testReviewSavesOnlyApprovedGroceriesAndKitWithoutReceiptDetailsAndRejectsReplay() throws {
        let plan = plan(try history(["5 spice", "Milk", "Tea", "Peppers"]))
        let first = ShoppingLedger(title: "Mercado")
        var workspace = LedgerWorkspace()
        let change = try RecurringShop.Change(rows: plan.rows, selections: [
            "5 spice": .init(choice: .add), "milk": .init(choice: .add, amount: "1/2", unit: .liter),
            "tea": .init(choice: .skip), "peppers": .init(choice: .undecided)
        ], shop: first, creating: true, kitName: "Friday", shopper: shopper, today: today, calendar: calendar)
        XCTAssertTrue(workspace.shops.isEmpty)
        try change.apply(to: &workspace)
        try workspace.validate()
        let list = try XCTUnwrap(workspace.shops.first)
        XCTAssertEqual(list.lines.map(\.name), ["5 spice", "Milk"])
        XCTAssertNil(try list.quantity(forLineID: list.lines[0].id))
        XCTAssertEqual(try list.quantity(forLineID: list.lines[1].id)?.amount, try Rational(1, 2))
        XCTAssertTrue(list.lines.allSatisfy { $0.pickedPrice == nil })
        XCTAssertEqual(workspace.shoppingLists.kits.first?.rows.map(\.name), ["5 spice", "Milk"])
        XCTAssertEqual(RecurringShop.skippedTrips(in: workspace, shopper: shopper), ["tea": Set([first.id])])
        let draft = try XCTUnwrap(change.draft)
        XCTAssertEqual(draft.originalText, "5 spice\nMilk\nTea")
        XCTAssertTrue(draft.lines.allSatisfy { $0.originalPack == nil && $0.pantryProductLink == nil && $0.capture == nil })
        let stored = try JSONEncoder().encode(workspace)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("Private wording"))
        var reopened = try JSONDecoder().decode(LedgerWorkspace.self, from: stored)
        XCTAssertThrowsError(try change.apply(to: &reopened))
        XCTAssertEqual(reopened, workspace)
    }

    func testSkipsCountDistinctTripsAndUndoRestoresSuggestion() throws {
        let history = try history(["Rice", "Tea"])
        var workspace = LedgerWorkspace(shops: [ShoppingLedger(), ShoppingLedger()])
        for index in 0...1 {
            let plan = plan(history, workspace: workspace)
            let due = plan.groups(through: today, destination: workspace.shops[index]).flatMap(\.rows)
            XCTAssertTrue(due.contains { $0.id == "rice" })
            if index == 1 {
                XCTAssertTrue(plan.groups(through: today, destination: workspace.shops[0]).isEmpty)
            }
            let change = try RecurringShop.Change(rows: due,
                selections: ["rice": .init(choice: .skip), "tea": .init(choice: .add)],
                shop: workspace.shops[index], creating: false, kitName: nil, shopper: shopper, today: today, calendar: calendar)
            try change.apply(to: &workspace)
            let id = workspace.shops[index].lines[0].id
            try workspace.shops[index].setChecked(lineID: id, checked: true)
        }
        let refreshed = plan(history, workspace: workspace)
        XCTAssertEqual(refreshed.rows.first { $0.id == "rice" }?.skippedTrips, 2)
        XCTAssertTrue(refreshed.groups(through: today, destination: workspace.shops[1]).isEmpty)
        let batch = try XCTUnwrap(workspace.shops[1].importBatches.first)
        try workspace.shops[1].undoImport(batchID: batch.id)
        XCTAssertEqual(RecurringShop.skippedTrips(in: workspace, shopper: shopper), ["rice": Set([workspace.shops[0].id])])
        let afterUndo = plan(history, workspace: workspace)
        XCTAssertTrue(afterUndo.groups(through: today, destination: workspace.shops[1]).flatMap(\.rows).contains { $0.id == "rice" })
        XCTAssertTrue(afterUndo.groups(through: today, destination: workspace.shops[0]).isEmpty)
    }

    func testInvalidAmountsDuplicatesAndNewerDestinationLeaveEverythingUntouched() throws {
        let rows = plan(try history(["Coffee"])).rows
        let original = ShoppingLedger()
        XCTAssertThrowsError(try RecurringShop.Change(rows: rows, selections: ["coffee": .init(choice: .add, amount: "0")],
                                                      shop: original, creating: false, kitName: nil, shopper: shopper, today: today, calendar: calendar))
        let change = try RecurringShop.Change(rows: rows, selections: ["coffee": .init(choice: .add)],
                                              shop: original, creating: false, kitName: "Favorites", shopper: shopper, today: today, calendar: calendar)
        var workspace = LedgerWorkspace(shops: [original])
        try workspace.shops[0].addManualLine(name: "COFFEE", quantity: nil)
        let before = workspace
        XCTAssertThrowsError(try change.apply(to: &workspace))
        XCTAssertThrowsError(try RecurringShop.Change(rows: rows, selections: ["coffee": .init(choice: .add)],
                                                      shop: workspace.shops[0], creating: false, kitName: nil, shopper: shopper, today: today, calendar: calendar))
        XCTAssertEqual(workspace, before)
    }

    func testOnlyDeferDoesNotCreateListAndReturnsOnLocalDayAfterReopening() throws {
        let original = try history(["Avena"])
        let target = ShoppingLedger()
        let rows = plan(original).rows
        for invalid in [nil, day(-1), today] {
            XCTAssertThrowsError(try RecurringShop.Change(rows: rows, selections: [
                "avena": .init(choice: .askLater, askOn: invalid)
            ], shop: target, creating: true, kitName: nil, shopper: shopper, today: today, calendar: calendar))
        }
        let change = try RecurringShop.Change(rows: rows, selections: [
            "avena": .init(choice: .askLater, askOn: day(2))
        ], shop: target, creating: true, kitName: nil, shopper: shopper, today: today, calendar: calendar)
        var workspace = LedgerWorkspace()
        try change.apply(to: &workspace)
        XCTAssertTrue(workspace.shops.isEmpty)
        XCTAssertNil(workspace.selectedShopID)
        XCTAssertNil(change.draft)
        XCTAssertEqual(workspace.ledgerDocumentVersion, 2)
        let data = try JSONEncoder().encode(workspace)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("avena"))
        var reopened = try JSONDecoder().decode(LedgerWorkspace.self, from: data)
        XCTAssertThrowsError(try change.apply(to: &reopened))
        XCTAssertEqual(reopened, workspace)
        XCTAssertNil(RecordsNativeCodec.shoppingLibrary(reopened))
        let paused = plan(original, workspace: reopened)
        XCTAssertEqual(paused.nextAsk(in: target), day(2))
        XCTAssertTrue(paused.groups(through: day(7), destination: target).isEmpty)
        XCTAssertTrue(paused.groups(through: today, destination: ShoppingLedger()).isEmpty)
        for other in [RecurringShop.Shopper(owner: "another", pantry: origin),
                      RecurringShop.Shopper(owner: owner.uuidString, pantry: UUID())] {
            XCTAssertEqual(plan(original, workspace: reopened, as: other).groups(through: today, destination: target).count, 1)
        }
        var back = RecurringShop.History(now: day(2), calendar: calendar)
        for offset in [-21, -14, -7] {
            back.record(try header(offset), lines: [line(" AVENA ")])
        }
        let refreshed = plan(back, workspace: reopened)
        XCTAssertNil(refreshed.nextAsk(in: target))
        XCTAssertEqual(refreshed.groups(through: day(2), destination: target).first?.rows.first?.id, "avena")
        XCTAssertFalse(try XCTUnwrap(refreshed.rows.first).suggested)
    }

    func testMixedReviewScopesSkipToOneShopperAndTripAndExcludesPreferencesFromExports() throws {
        let original = try history(["Leche", "Huevos", "Avena"])
        let target = ShoppingLedger()
        let next = ShoppingLedger()
        var workspace = LedgerWorkspace(shops: [target, next])
        let change = try RecurringShop.Change(rows: plan(original).rows, selections: [
            "leche": .init(choice: .add), "huevos": .init(choice: .skip),
            "avena": .init(choice: .askLater, askOn: day(4))
        ], shop: target, creating: false, kitName: "Diario", shopper: shopper, today: today, calendar: calendar)
        try change.apply(to: &workspace)
        let saved = workspace.shops[0]
        XCTAssertEqual(saved.lines.map(\.name), ["Leche"])
        XCTAssertFalse(try XCTUnwrap(change.draft).originalText.contains("Avena"))
        XCTAssertTrue(plan(original, workspace: workspace).groups(through: today, destination: saved).isEmpty)
        XCTAssertEqual(plan(original, workspace: workspace).groups(through: today, destination: next).flatMap(\.rows).map(\.id), ["huevos"])
        let other = RecurringShop.Shopper(owner: "another", pantry: origin)
        let visible = plan(original, workspace: workspace, as: other).groups(through: today, destination: saved)
        XCTAssertEqual(Set(visible.flatMap(\.rows).map(\.id)), Set(["avena", "huevos"]))
        let library = try XCTUnwrap(RecordsNativeCodec.shoppingLibrary(workspace))
        XCTAssertFalse(library.shoppingLists.hasRecurringPreferences)
        XCTAssertEqual(library.shoppingLists.kits.first?.rows.map(\.name), ["Leche"])
        let copy = try RecordsNativeCodec.ledgerScope(workspace, shop: saved)
        XCTAssertFalse(copy.shoppingLists.hasRecurringPreferences)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(copy), as: UTF8.self).contains(shopper.key))
    }

    func testLedgerDeletionRemovesDatedChecks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(root, test: self)
        let model = LedgerModel(databaseURL: root.appendingPathComponent("ledger.sqlite"))
        cleanup.track(model)
        await model.open()
        let change = try RecurringShop.Change(rows: plan(try history(["Avena"])).rows, selections: [
            "avena": .init(choice: .askLater, askOn: day(1))
        ], shop: ShoppingLedger(), creating: true, kitName: nil, shopper: shopper, today: today, calendar: calendar)
        let saved = await model.change(key: "ask-later") { try change.apply(to: &$0) }
        XCTAssertTrue(saved)
        XCTAssertTrue(model.workspace.shoppingLists.hasRecurringPreferences)
        let deletion = try await model.reviewWholeLedgerDeletion()
        _ = try await model.eraseWholeLedger(deletion)
        try await model.finishWholeLedgerDeletion()
        XCTAssertFalse(model.workspace.shoppingLists.hasRecurringPreferences)
        XCTAssertEqual(model.workspace.ledgerDocumentVersion, 1)
    }

    func testOwnerScopedPagedHistoryAndRevokedAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(root, test: self)
        let store = try ComparisonStore(url: root.appendingPathComponent("inventory.sqlite"), inventoryEnabled: true)
        let token = try await store.inventorySourceToken()
        var result = try await store.commitInventory(.init(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: 0, request: Data([0]), mode: .activate, sourceToken: token), at: today)
        for index in 1...32 {
            let header = try header(-(index % 10), buyer: index == 32 ? UUID() : owner)
            let receipt = ReviewedPutawayReceipt(header: header, decisions: [line(index == 32 ? "Other adult" : "Rice")], identities: [])
            result = try await store.commitInventory(.init(workspaceID: store.workspaceID, operationID: UUID(),
                expectedRevision: result.revision, request: Data([UInt8(index)]), reviewedReceipt: receipt), at: today)
        }
        let repo = PantryRepository(store: store, mutationGate: PantryMutationGate(), aliasPersonaID: owner, authorize: { true })
        let model = PantryModel(repository: repo, clock: { [today] in today })
        cleanup.track(store, repo, model)
        await model.load()
        let state = try XCTUnwrap(model.snapshot?.state)
        let history = try await RecurringShop.History.read(model: model, state: state, now: today, calendar: calendar, authorized: { true })
        XCTAssertEqual(history.receipts.count, 31)
        XCTAssertEqual(plan(history).rows.map(\.id), ["rice"])
        var allowed = true
        do {
            _ = try await RecurringShop.History.read(model: model, state: state, now: today, calendar: calendar) {
                defer { allowed = false }
                return allowed
            }
            XCTFail("Revoked access must discard the pending read")
        } catch LedgerError.stalePreview {}
    }
}
