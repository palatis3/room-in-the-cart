import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor final class PantryRecheckTests: XCTestCase {
    private let origin = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let emptyLists = PantryRecheck.Lists(workspace: LedgerWorkspace(), closed: [])

    private func lot(_ name: String, days: Int, count: InventoryCount? = nil, food: UUID = UUID()) -> InventoryLot {
        let id = UUID(), date = now.addingTimeInterval(-86_400 * Double(days))
        let amount = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        return InventoryLot(id: id, foodID: food, name: name, source: .manual(originID: origin, sourceID: id),
                            revision: 1, location: .fridge, unit: .count, count: count ?? .exact(amount),
                            observationID: UUID(), confirmedAt: date, updatedAt: date)
    }

    private func check(_ lots: [InventoryLot], lists: PantryRecheck.Lists? = nil, planned: Set<UUID> = [],
                       conflicts: Set<UUID> = [], due: Set<UUID> = [], sightings: [PantryPresence] = [],
                       claims: [InventoryReservation] = []) throws -> PantryRecheck {
        let projection = try InventoryProjection.build(originID: origin, lots: lots, reservations: claims, at: now)
        return PantryRecheck(lots: lots, projection: projection, reservations: claims, lists: lists ?? emptyLists,
                             planned: planned, conflicts: conflicts, due: due, sightings: sightings, now: now)
    }

    func testFiveMostUsefulChecksPutConflictsThenRelevantOlderCountsFirst() throws {
        let conflict = lot("Peas", days: 0, count: .unknown)
        let dinner = lot("Pasta", days: 10), shopping = lot("Rice", days: 12)
        let others = (14...18).map { lot("Carrots", days: $0) }
        let lists = PantryRecheck.Lists(workspace: LedgerWorkspace(), closed: [], shared: ["Rice"])
        let lots = others + [dinner, shopping, conflict]
        let expected = [conflict, shopping, dinner, others[4], others[3]].map(\.id)
        for order in [lots, Array(lots.reversed())] {
            let ranked = try check(order, lists: lists, planned: [dinner.foodID], conflicts: [conflict.id])
            XCTAssertEqual(ranked.items.map(\.id), expected)
            XCTAssertEqual(ranked.current?.reason, .conflict)
        }
    }

    func testEmptyRecentOrJustSeenBatchesStayOffTheListAndDueChecksQualify() throws {
        let seen = lot("Bread", days: 40), fresh = lot("Tea", days: 0)
        let empty = lot("Juice", days: 90, count: .exact(.init(amount: .zero, unit: .count, originalLiteral: "0")))
        let due = lot("Broth", days: 1), unknown = lot("Lime", days: 0, count: .unknown)
        let value = try check([seen, empty, fresh, due, unknown], due: [due.id, empty.id],
                              sightings: [.init(lotID: seen.id, date: now)])
        XCTAssertEqual(value.items.map(\.id), [due.id, unknown.id])
        XCTAssertEqual(value.items.map(\.reason), [.checkDate, .unknown])
    }

    func testFreshEstimateNeedsAReasonToRecheckAndARecentEnoughAnswerIsRespected() throws {
        let estimate = lot("Parsley", days: 1, count: .someLeft)
        let enough = lot("Oats", days: 1, count: .haveEnough)
        XCTAssertTrue(try check([estimate, enough]).items.isEmpty)
        let planned = try check([estimate, enough], planned: [estimate.foodID, enough.foodID])
        XCTAssertEqual(planned.items.map(\.id), [estimate.id])
    }

    func testReviewChangesStayLocalAndLaterAndPresenceNeverCountAsUse() throws {
        let first = lot("Milk", days: 20), second = lot("Rice", days: 15), last = lot("Kale", days: 10)
        let lots = [first, second, last]
        var value = try check(lots)
        value.answer(.gone)
        XCTAssertTrue(value.review(lots: lots, lists: emptyLists, hasDestination: true).isEmpty)
        value.back()
        value.answer(.stillHere)
        value.answer(.later)
        value.answer(.gone)
        XCTAssertNil(value.current)
        XCTAssertEqual(value.sightings, [first.id])
        XCTAssertEqual(value.corrections, [.init(lotID: last.id, use: .empty)])
        let review = value.review(lots: lots, lists: emptyLists, hasDestination: true)
        XCTAssertEqual(review.map(\.shopping), [.unchanged, .unchanged, .add])
        value.back()
        value.answer(.later)
        XCTAssertTrue(value.corrections.isEmpty)
    }

    func testReservedFoodCannotBeEmptiedOrMovedToAnotherBatch() throws {
        let held = lot("Salsa", days: 10)
        let claim = InventoryReservation(id: UUID(), originID: origin, revision: 1, foodID: held.foodID,
                                         lotID: held.id, name: "Lunch", amount: held.count.quantity, priority: .protected)
        var value = try check([held], claims: [claim])
        XCTAssertEqual(value.current?.canEmpty, false)
        value.answer(.gone)
        XCTAssertTrue(value.answers.isEmpty)
        value.answer(.stillHere)
        XCTAssertEqual(value.sightings, [held.id])
        XCTAssertTrue(value.corrections.isEmpty)
    }

    func testShoppingSuggestionsRespectAllOpenListsRequestsAndSurvivingBatches() throws {
        let tea = lot("Tea", days: 15), rice = lot("Rice", days: 14), beans = lot("Beans", days: 13)
        let spice = lot("5 spice", days: 12), other = lot(" 5 SPICE ", days: 11)
        let lots = [tea, rice, beans, spice, other, lot("Black beans", days: 0, food: beans.foodID)]
        var current = ShoppingLedger(title: "Friday")
        _ = try current.addManualLine(name: " Téa ", quantity: nil)
        let workspace = LedgerWorkspace(shops: [current], selectedShopID: current.id)
        let lists = PantryRecheck.Lists(workspace: workspace, closed: [], requests: ["RICE"])
        var value = try check(lots, lists: lists)
        for _ in value.items { value.answer(.gone) }
        let reviewed = value.review(lots: lots, lists: lists, hasDestination: true)
        XCTAssertEqual(reviewed.map(\.shopping), [.onList, .request, .otherBatch, .add, .unchanged])
        XCTAssertEqual(reviewed.filter { $0.shopping == .add }.map(\.name), ["5 spice"])
        XCTAssertFalse(value.review(lots: lots, lists: lists, hasDestination: false).contains { $0.shopping == .add })
        let closed = PantryRecheck.Lists(workspace: workspace, closed: [current.id])
        XCTAssertTrue(closed.lines.isEmpty)
    }

    func testOptionalShoppingAdditionsPreserveLiteralNamesAndRejectChangedOrDuplicateLists() throws {
        let first = ShoppingLedger(title: "Today"), next = ShoppingLedger(title: "Next")
        let addition = try PantryRecheck.Addition(names: ["5 spice", "Beans"], shop: first, creating: true)
        var workspace = LedgerWorkspace()
        XCTAssertTrue(workspace.shops.isEmpty)
        try addition.apply(to: &workspace)
        XCTAssertEqual(workspace.selectedShopID, first.id)
        let saved = try XCTUnwrap(workspace.shops.first)
        XCTAssertEqual(saved.lines.map(\.name), ["5 spice", "Beans"])
        XCTAssertNil(try saved.quantity(forLineID: saved.lines[0].id))
        XCTAssertThrowsError(try addition.apply(to: &workspace))
        XCTAssertThrowsError(try PantryRecheck.Addition(names: ["BEANS"], shop: saved, creating: false))
        let oil = try PantryRecheck.Addition(names: ["Oil"], shop: saved, creating: false)
        workspace.shops.append(next)
        workspace.selectedShopID = next.id
        XCTAssertThrowsError(try oil.apply(to: &workspace))
        workspace.selectedShopID = first.id
        _ = try workspace.shops[0].addManualLine(name: "Water", quantity: nil)
        XCTAssertThrowsError(try oil.apply(to: &workspace))
        XCTAssertEqual(workspace.shops[0].lines.count, 3)
    }

    func testSightingsPersistPerOwnerWithoutTouchingActiveShelfAndRequireLiveAccess() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PantryDigestStore(folder: folder, scheduler: PantryDigestNotifications(isolated: true), now: { self.now })
        let scope = PantryDigestScope(origin: origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let first = lot("Milk", days: 20), second = lot("Oil", days: 12)
        let shelf = PantryShelfCount(id: UUID(), name: "Fridge", location: .fridge, batches: [.init(id: first.id, revision: 1)])
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        try store.updateShelf(nil, next: shelf, access: access)
        try store.recordRecheckSightings([first.id, second.id], access: access)
        let reopened = PantryDigestStore(folder: folder, scheduler: PantryDigestNotifications(isolated: true))
        let doc = try reopened.document(scope)
        XCTAssertEqual(doc.shelf, shelf)
        XCTAssertEqual(doc.presence?.map(\.lotID), [first.id, second.id])
        XCTAssertTrue(try check([first, second], sightings: doc.presence ?? []).items.isEmpty)
        XCTAssertThrowsError(try reopened.recordRecheckSightings([first.id], access: .init(scope: scope, authorized: { false })))
        XCTAssertEqual(try reopened.document(scope), doc)
    }

    func testLiveReviewRejectsChangedListThenSavesOnlyConfirmedBatchesAndSelectedNames() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(folder, test: self), gate = PantryMutationGate()
        let ledger = LedgerModel(databaseURL: folder.appendingPathComponent("ledger.sqlite"),
                                 inventoryProjectionsEnabled: true, mutationGate: gate, usesLivePantry: true)
        let pickup = PickupModel(databaseURL: folder.appendingPathComponent("pickup.sqlite"),
                                 mutationGate: gate, usesLivePantry: true)
        let household = HouseholdModel(outboxURL: folder.appendingPathComponent("outbox.json"))
        cleanup.track(ledger, pickup)
        await ledger.open()
        try await pickup.bindPrivatePantry(ledger: ledger, authorize: { true })
        await pickup.load()
        let setup = try pickup.makePantrySetupCoordinator(authorize: { true })
        _ = try await setup.apply(setup.prepare())
        let ready = await pickup.refreshPantryStock()
        XCTAssertTrue(ready)
        let model = try XCTUnwrap(pickup.makePantryModel())
        await model.load()
        for name in ["Bread", "Oil", "Coffee", "Mint"] {
            await model.prepareNewFood(name: name, location: .cupboard, amount: "", unit: .count)
            await model.confirmReview(acknowledgingReservations: false)
        }
        let before = try XCTUnwrap(model.snapshot)
        XCTAssertEqual(before.lots.count, 4)
        let scope = PantryDigestScope(origin: before.state.workspaceID,
            identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        let store = PantryDigestStore(folder: folder.appendingPathComponent("dates"), scheduler: PantryDigestNotifications(isolated: true))
        func review() throws -> PantryRecheckSession {
            var session = try PantryRecheckSession(model: model, access: access, ledger: ledger, pickup: pickup,
                                                   household: household, store: store)
            for item in session.check.items {
                switch item.lot.name {
                case "Coffee": session.answer(.stillHere, lots: before.lots)
                case "Mint": session.answer(.later, lots: before.lots)
                default: session.answer(.gone, lots: before.lots)
                }
            }
            session.selected = [try XCTUnwrap(session.results.first { $0.name == "Bread" }).id]
            return session
        }
        let stale = try review()
        let started = await ledger.startShop(title: "Friday")
        XCTAssertTrue(started)
        let declined = await stale.save(model: model, ledger: ledger, pickup: pickup, household: household)
        XCTAssertEqual(declined, .changed)
        XCTAssertEqual(model.snapshot?.state, before.state)
        XCTAssertNil(try store.document(scope).presence)
        let fresh = try review()
        XCTAssertEqual(fresh.results.filter { $0.shopping == .add }.count, 2)
        let saved = await fresh.save(model: model, ledger: ledger, pickup: pickup, household: household)
        XCTAssertEqual(saved, .added, ledger.error ?? "")
        XCTAssertEqual(ledger.shop?.lines.map(\.name), ["Bread"])
        XCTAssertNil(model.pending)
        let reopened = try XCTUnwrap(pickup.makePantryModel())
        await reopened.load()
        let after = try XCTUnwrap(reopened.snapshot)
        XCTAssertEqual(after.state.revision, before.state.revision + 1)
        XCTAssertEqual(try store.document(scope).presence?.map(\.lotID), fresh.check.sightings)
        for item in fresh.check.items {
            let lot = try XCTUnwrap(after.lots.first { $0.id == item.id })
            if fresh.check.corrections.contains(where: { $0.lotID == item.id }) {
                let history = try await reopened.usageHistory(lotID: item.id, basis: after.state)
                XCTAssertTrue(history.isEmpty)
                XCTAssertEqual(lot.count.quantity?.amount, .zero)
                XCTAssertEqual(lot.discardedTimes ?? 0, 0)
            } else { XCTAssertEqual(lot, item.lot) }
        }
    }
}
