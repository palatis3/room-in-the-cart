import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor
final class PantryDiscardReminderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func quantity(_ amount: Int64, _ unit: UnitOfMeasure = .count, _ literal: String? = nil) throws -> Quantity {
        .init(amount: try Rational(amount), unit: unit, originalLiteral: literal ?? String(amount))
    }

    private func discardedLot(foodID: UUID = UUID(), name: String = "Oats") -> InventoryLot {
        let lot = UUID()
        return InventoryLot(id: lot, foodID: foodID, name: name, source: .manual(originID: UUID(), sourceID: lot),
                            revision: 2, location: .cupboard, unit: .gram, count: .unknown, observationID: UUID(),
                            confirmedAt: now, updatedAt: now, discardedTimes: 1)
    }

    func testLatestReasonAndRepeatCountRespectReviewUndoAndReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ComparisonStore(url: directory.appendingPathComponent("test.sqlite"), inventoryEnabled: true)
        let token = try await store.inventorySourceToken()
        let initial = try await store.inventoryState()
        _ = try await store.commitInventory(InventoryBatch(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: initial.revision, request: Data("start".utf8), mode: .activate, sourceToken: token), at: now)
        let repo = PantryRepository(store: store, authorize: { true })
        let food = UUID(), lotID = UUID()
        let seed = InventoryLotSeed(foodID: food, name: "Apples", source: .manual(originID: store.workspaceID, sourceID: lotID),
                                    location: .fridge, unit: .count, count: .exact(try quantity(4)))
        let command = InventoryCommand(id: UUID(), originID: store.workspaceID, lotID: lotID, eventID: UUID(),
                                        expectedRevision: nil, occurredAt: now, change: .create(seed, observationID: UUID()))
        var current = try await repo.apply(command, reviewedInventoryRevision: 1, at: now).current
        func apply(_ action: InventoryPortionAction, after seconds: TimeInterval) async throws {
            let lot = try XCTUnwrap(current.lots.first)
            let reading = InventoryCountRevision(count: try action.remainder(of: lot), observationID: UUID(), observedAt: lot.confirmedAt)
            let time = now.addingTimeInterval(seconds)
            let change = InventoryCommand(id: UUID(), originID: store.workspaceID, lotID: lotID, eventID: UUID(),
                expectedRevision: lot.revision, occurredAt: time, change: .revise(.init(observation: reading, portion: action)))
            current = try await repo.apply(change, reviewedInventoryRevision: current.state.revision, at: time).current
        }
        var shop = ShoppingLedger()
        let line = try shop.addManualLine(name: "APPLES", quantity: nil)
        func reminder() async throws -> PantryDiscardReminder? {
            let reopened = PantryModel(repository: PantryRepository(store: store, authorize: { true }))
            let matches = PantryDiscardMatches(shop: shop, lots: current.lots, hidden: [])
            let history = try await reopened.shoppingDiscards(foodIDs: matches.foodIDs, in: current)
            return matches.reminders(history: history, packs: [], reviews: [], ledgerWorkspace: UUID())[line]
        }
        let before = try await reminder()
        XCTAssertNil(before)
        let first = PantryDiscardReason.plansChanged.title
        try await apply(.discard(amount: quantity(1), reason: first), after: 1)
        let earlier = current
        try await apply(.discard(amount: quantity(1), reason: PantryDiscardReason.unknown.title), after: 2)
        let repeated = try await reminder()
        XCTAssertEqual(repeated?.reason, PantryDiscardReason.unknown.title)
        XCTAssertEqual(repeated?.count, 2)
        XCTAssertNil(repeated?.smallerPack)
        do {
            _ = try await repo.discardHistory(foodIDs: [food], in: earlier, basis: earlier.state)
            XCTFail("An older pantry read must not publish reminders")
        } catch PantryConsumptionFailure.stale {}
        let undo = try XCTUnwrap(current.lots.first?.discardUndo)
        try await apply(.undoDiscard(eventID: undo.eventID), after: 3)
        let restored = try await reminder()
        XCTAssertEqual(restored?.reason, first)
        XCTAssertEqual(restored?.count, 1)
        try await apply(.discard(amount: nil, reason: nil), after: 4)
        let skipped = try await reminder()
        XCTAssertEqual(skipped?.count, 2)
        XCTAssertNil(skipped?.reason, "A skipped reason cannot bring back an older answer or become an explicit unknown")
        try await store.close()
    }

    func testAnExplicitLinkResolvesAmbiguousNamesAndNeverOverridesAHiddenProduct() throws {
        let first = discardedLot(), other = discardedLot()
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "OATS", quantity: nil)
        _ = try shop.addManualLine(name: "Oat milk", quantity: nil)
        XCTAssertEqual(PantryDiscardMatches(shop: shop, lots: [first], hidden: []).foodIDs, [first.foodID])
        XCTAssertTrue(PantryDiscardMatches(shop: shop, lots: [first, other], hidden: []).foodIDs.isEmpty)
        try shop.setChecked(lineID: id, checked: true)
        XCTAssertTrue(PantryDiscardMatches(shop: shop, lots: [first], hidden: []).foodIDs.isEmpty)

        var linked = ShoppingLedger()
        let token = UUID()
        let draft = try PantryRestockReview.stage(food: "Oats", text: "Oats", source: .typed, id: UUID(), shop: linked, productLink: token)
        _ = try linked.commitImport(draft)
        let links = [token: first.foodID]
        XCTAssertTrue(PantryDiscardMatches(shop: linked, lots: [other], hidden: [], minimumLinks: links).foodIDs.isEmpty)
        XCTAssertEqual(PantryDiscardMatches(shop: linked, lots: [first, other], hidden: [], minimumLinks: links).foodIDs, [first.foodID])
        XCTAssertTrue(PantryDiscardMatches(shop: linked, lots: [first, other], hidden: [first.foodID], minimumLinks: links).foodIDs.isEmpty)
    }

    func testSmallerPackComesFromTheSavedSizeAndNeverTheDiscardAmount() throws {
        let lot = discardedLot()
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: lot.name, quantity: quantity(3, .kilogram))
        let history = [PantryDiscardRow(id: UUID(), lotID: lot.id, date: now, amount: try quantity(25, .gram), reason: "Bruised")]
        let matches = PantryDiscardMatches(shop: shop, lots: [lot], hidden: [])
        let original = ConfirmedPantryPack(id: lot.foodID, barcode: .init(symbology: "UPC-A", value: "012345000058"),
            retailer: "", name: lot.name, size: try quantity(1, .kilogram), attribution: nil, confirmedAt: now)
        let smaller = ConfirmedPantryPack(id: UUID(), barcode: .init(symbology: "EAN-13", value: "3017620422003"),
            retailer: "", name: lot.name, size: try quantity(500, .gram), attribution: nil, confirmedAt: now)
        let result = matches.reminders(history: history, packs: [original, smaller], reviews: [], ledgerWorkspace: UUID())[id]
        XCTAssertEqual(result?.reason, "Bruised")
        XCTAssertEqual(result?.smallerPack, smaller.size)
        XCTAssertNil(matches.reminders(history: history, packs: [smaller], reviews: [], ledgerWorkspace: UUID())[id]?.smallerPack)
        let skipped = PantryDiscardRow(id: UUID(), lotID: lot.id, date: now, amount: nil, reason: nil)
        XCTAssertNil(matches.reminders(history: [skipped], packs: [], reviews: [], ledgerWorkspace: UUID())[id])
        XCTAssertEqual(PantryDiscardMatches.smallerPack(than: nil, among: [smaller.size, original.size], name: lot.name), smaller.size)
        XCTAssertNil(PantryDiscardMatches.smallerPack(than: original.size, among: [
            try quantity(1, .milliliter), try quantity(1_000, .gram), try quantity(2, .kilogram)
        ], name: lot.name))
        XCTAssertNil(PantryDiscardMatches.smallerPack(than: try quantity(3, .count, "3 bags"),
            among: [try quantity(2, .count, "2 boxes")], name: lot.name))
    }

    func testReviewedAlternativeOnlyAppearsInItsOwnLedgerWorkspace() throws {
        let workspace = UUID(), lot = discardedLot()
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: lot.name, quantity: quantity(800, .gram))
        let need = try LedgerPackRequirement.review(shop: shop, lineID: id)
        let request = ComparisonRequest(itemName: need.name, needed: need.quantity, protectedAmount: need.protectedQuantity,
            offerA: .init(id: "a", label: "Large", usableQuantity: try quantity(1000, .gram), price: Money(minorUnits: 500)),
            offerB: .init(id: "b", label: "Small", usableQuantity: try quantity(500, .gram), price: Money(minorUnits: 300)))
        let selected = try LedgerPackSelection(workspaceID: workspace, shop: shop, lineID: id,
                                               request: request, selectedOfferID: "a", at: now, source: "Shop")
        let matches = PantryDiscardMatches(shop: shop, lots: [lot], hidden: [])
        let events = [PantryDiscardRow(id: UUID(), lotID: lot.id, date: now, amount: nil, reason: PantryDiscardReason.tooMuch.title)]
        XCTAssertEqual(matches.reminders(history: events, packs: [], reviews: [selected], ledgerWorkspace: workspace)[id]?.smallerPack,
                       request.offerB?.usableQuantity)
        XCTAssertNil(matches.reminders(history: events, packs: [], reviews: [selected], ledgerWorkspace: UUID())[id]?.smallerPack)
    }

    func testPermanentDismissalIsPrivateSurvivesRelaunchAndFollowsErasure() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let memory = PantryPackMemory(folder: folder)
        let adult = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let scope = PantryDigestScope(origin: UUID(), identity: adult)
        let other = PantryDigestScope(origin: scope.origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let lot = discardedLot()
        XCTAssertThrowsError(try memory.hideDiscardReminder(foodID: lot.foodID, lotID: lot.id, access: .init(scope: scope, authorized: { false })))
        XCTAssertTrue(try memory.discardPreferences(scope).hidden.isEmpty)
        try memory.hideDiscardReminder(foodID: lot.foodID, lotID: lot.id, access: .init(scope: scope, authorized: { true }))
        let reopened = PantryPackMemory(folder: folder)
        XCTAssertEqual(try reopened.discardPreferences(scope).hidden, [lot.foodID])
        XCTAssertTrue(try reopened.discardPreferences(other).hidden.isEmpty)
        XCTAssertTrue(try reopened.discardPreferences(.init(origin: UUID(), identity: adult)).hidden.isEmpty)
        try await reopened.erase(origin: scope.origin, whole: false) { $0 == lot.id }
        XCTAssertEqual(try reopened.discardPreferences(scope).hidden, [lot.foodID])
        try await reopened.erase(origin: scope.origin, whole: false) { _ in false }
        XCTAssertTrue(try reopened.discardPreferences(scope).hidden.isEmpty)
    }
}
