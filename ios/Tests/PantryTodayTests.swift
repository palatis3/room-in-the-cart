import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor
final class PantryTodayTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testTodayUsesOnlyRemainingLinesAndKeepsPendingReviewSeparate() throws {
        var list = ShoppingLedger(title: "Mi lista")
        let milk = try list.addManualLine(name: "Leche", quantity: nil)
        let eggs = try list.addManualLine(name: "Huevos", quantity: nil)
        let oats = try list.addManualLine(name: "Avena", quantity: nil)
        let bread = try list.addManualLine(name: "Pan", quantity: nil)
        let layout = LedgerListLayout()
        let before = try XCTUnwrap(PantryTodayGroceries(shop: list, layout: layout, covered: [milk], pending: [eggs]))
        XCTAssertEqual(before.outstanding, 2)
        XCTAssertEqual(before.pending, 1)
        try list.setChecked(lineID: oats, checked: true)
        try list.trash(lineID: bread)
        let after = try XCTUnwrap(PantryTodayGroceries(shop: list, layout: layout, covered: [milk], pending: [eggs, oats]))
        XCTAssertEqual(after.outstanding, 0)
        XCTAssertEqual(after.pending, 1)
        XCTAssertNotEqual(before.revision, after.revision)
        XCTAssertEqual(after.shopID, list.id)
        try list.setChecked(lineID: eggs, checked: true)
        XCTAssertNil(PantryTodayGroceries(shop: list, layout: layout, covered: [milk], pending: [eggs]))
        XCTAssertNil(PantryTodayGroceries(shop: ShoppingLedger(title: "Empty"), layout: layout, covered: [], pending: []))
    }

    private func activeStore() async throws -> ComparisonStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(folder, test: self)
        let store = try ComparisonStore(url: folder.appendingPathComponent("inventory.sqlite"), inventoryEnabled: true)
        cleanup.track(store)
        let token = try await store.inventorySourceToken()
        let state = try await store.inventoryState()
        _ = try await store.commitInventory(.init(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: state.revision, request: Data("activate".utf8), mode: .activate, sourceToken: token), at: now)
        return store
    }

    func testExactDrawerRenameClearAndUndoKeepDateAndPhysicalCounts() async throws {
        let store = try await activeStore()
        let repo = PantryRepository(store: store, authorize: { true })
        let model = PantryModel(repository: repo, clock: { self.now })
        await model.load()
        let top = InventoryNamedPlace(storage: "Cocina", drawer: "Cajón alto")
        let low = InventoryNamedPlace(storage: "Cocina", drawer: "Cajón bajo")
        let newName = InventoryNamedPlace(storage: "Kitchen", drawer: "Top drawer")
        for (food, location, name) in [("Leche", InventoryLocation.fridge, top), ("Arroz", .fridge, top),
                                       ("Salsa", .fridge, low), ("Elote", .freezer, top)] {
            await model.prepareNewFood(name: food, location: location, amount: "1/2", unit: .cup, namedPlace: name)
            _ = try XCTUnwrap(model.review)
            await model.confirmReview(acknowledgingReservations: true)
        }
        let start = try XCTUnwrap(model.snapshot)
        let source = PantryPlace(location: .fridge, namedPlace: top)
        let group = try XCTUnwrap(PantryPlaceGroup(place: source, lots: start.lots, basis: start.state))
        let exact = PantryShelfFilter.place(source)
        XCTAssertEqual(group.selection.count, 2)
        XCTAssertEqual(exact.retainingPlace(in: start.lots), exact)
        XCTAssertTrue(group.duplicates(.init(storage: "COCINA", drawer: "Cajón  bajo")))
        XCTAssertThrowsError(try group.proposal(low, lots: start.lots, current: start.state))
        XCTAssertThrowsError(try group.proposal(top, lots: start.lots, current: start.state))
        let change = try group.proposal(newName, lots: start.lots, current: start.state)
        XCTAssertEqual(Set(change.rows.map(\.id)), Set(start.lots.filter(source.matches).map(\.id)))
        let identity = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        var dates = PantryDigestDocument(.init(origin: store.workspaceID, identity: identity))
        let today = try MealDay(date: now, timeZoneIdentifier: "America/Mexico_City")
        let target = try XCTUnwrap(start.lots.first(where: source.matches))
        try dates.set(lot: target, day: today)
        try await model.saveOrganization(change.edits(undo: false), basis: start.state)
        let renamed = try await repo.load(at: now)
        XCTAssertThrowsError(try group.proposal(nil, lots: renamed.lots, current: renamed.state))
        XCTAssertEqual(exact.retainingPlace(in: renamed.lots), .storage(.fridge))
        for lot in renamed.lots {
            let old = try XCTUnwrap(start.lots.first { $0.id == lot.id })
            if !source.matches(old) { XCTAssertEqual(lot, old); continue }
            XCTAssertEqual(lot.namedPlace, newName)
            XCTAssertEqual(lot.location, old.location)
            XCTAssertEqual(lot.count, old.count)
            XCTAssertEqual(lot.observationID, old.observationID)
            XCTAssertTrue(lot.retainsPhysicalState(at: old.revision))
        }
        let renamedPlace = PantryPlace(location: .fridge, namedPlace: newName)
        let renamedGroup = try XCTUnwrap(PantryPlaceGroup(place: renamedPlace, lots: renamed.lots, basis: renamed.state))
        let removal = try renamedGroup.proposal(nil, lots: renamed.lots, current: renamed.state)
        try await model.saveOrganization(removal.edits(undo: false), basis: renamed.state)
        let cleared = try await repo.load(at: now)
        XCTAssertEqual(Set(cleared.lots.filter { $0.namedPlace == nil }.map(\.id)), group.selection)
        try await model.saveOrganization(removal.edits(undo: true), basis: cleared.state)
        let restored = try await repo.load(at: now)
        XCTAssertEqual(Set(restored.lots.filter(renamedPlace.matches).map(\.id)), group.selection)
        let zone = try XCTUnwrap(TimeZone(identifier: today.timeZoneIdentifier))
        let check = try XCTUnwrap(dates.earliestHomeChecks(lots: restored.lots, now: now, zone: zone).first)
        XCTAssertEqual(check.lot.id, target.id)
        XCTAssertEqual(check.rule.day, today)
        XCTAssertEqual(check.checkTitle(now: now, zone: zone), pantryText("Check today"))
        XCTAssertEqual(check.checkTitle(now: now.addingTimeInterval(86_400), zone: zone),
                       pantryFormat("Check from %@", check.dateLabel))
    }

    func testPlaceLimitAndOtherWorkspaceNeverCausePartialRename() async throws {
        let store = try await activeStore()
        let state = try await store.inventoryState()
        let label = InventoryNamedPlace(storage: "Garage", drawer: "Blue")
        let place = PantryPlace(location: .freezer, namedPlace: label)
        func lot(_ origin: UUID) -> InventoryLot {
            let id = UUID()
            return InventoryLot(id: id, foodID: id, name: "Corn", source: .manual(originID: origin, sourceID: id),
                revision: 1, location: .freezer, unit: .count, count: .unknown, observationID: UUID(),
                confirmedAt: now, updatedAt: now, namedPlace: label)
        }
        let other = lot(UUID())
        XCTAssertNil(PantryPlaceGroup(place: place, lots: [other], basis: state))
        let rows = (0..<64).map { _ in lot(state.workspaceID) } + [other]
        let group = try XCTUnwrap(PantryPlaceGroup(place: place, lots: rows, basis: state))
        XCTAssertTrue(group.allowsAll)
        XCTAssertFalse(group.selection.contains(other.id))
        XCTAssertEqual(try group.proposal(nil, lots: rows, current: state).rows.count, 64)
        let expanded = rows + [lot(state.workspaceID)]
        XCTAssertThrowsError(try group.proposal(nil, lots: expanded, current: state))
        let tooMany = try XCTUnwrap(PantryPlaceGroup(place: place, lots: expanded, basis: state))
        XCTAssertFalse(tooMany.allowsAll)
        XCTAssertThrowsError(try tooMany.proposal(nil, lots: expanded, current: state))
    }
}
