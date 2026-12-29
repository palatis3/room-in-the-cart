import XCTest
import CoreDomain
@testable import RoomInTheCart

@MainActor final class PrivateMealIdeaTests: XCTestCase {
    private let now = Date()
    private let peas = UUID(), eggs = UUID()

    private var selection: WholePantryMeals {
        WholePantryMeals(locale: "es", names: ["Apio", "Chícharos", "Huevos"], omitted: false, recipes: [], ready: [],
                         identities: ["Apio": UUID(), "Chícharos": peas, "Huevos": eggs])
    }

    func testSearchDoesNotChangePayloadOrBindIndexesToUnselectedFoods() throws {
        let snapshot = selection
        XCTAssertEqual(snapshot.visibleIndices(query: "chi", selectedOnly: false, excluded: []), [1])
        XCTAssertEqual(snapshot.visibleIndices(query: "", selectedOnly: true, excluded: ["Apio"]), [1, 2])
        let request = try snapshot.payload(["Chícharos", "Huevos"], consent: true, now: now)
        let item = WholePantryMeals.Idea(style: .bowl, foods: [1, 0])
        let result = try snapshot.resolve(.init(version: 3, requestID: request.requestID, dishes: [], ideas: [item]),
                                          for: request, now: now)
        let draft = try XCTUnwrap(snapshot.draft(item, from: result))
        XCTAssertEqual(draft.foods.map(\.id), [eggs, peas])
        XCTAssertTrue(draft.foods.allSatisfy { $0.target == nil })
        XCTAssertFalse(draft.current(in: ["Chícharos": UUID(), "Huevos": eggs]))
        let wire = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        XCTAssertFalse(wire.contains(peas.uuidString))
        XCTAssertFalse(wire.contains("Apio"))
        let excess = (0...200).map { "Food \($0)" }
        let large = WholePantryMeals(locale: "en", names: excess, omitted: false, recipes: [], ready: [])
        XCTAssertThrowsError(try large.payload(Set(excess), consent: true, now: now))
        let long = (0..<120).map { String(repeating: "a", count: 70) + "\($0)" }
        let oversize = WholePantryMeals(locale: "es", names: long, omitted: false, recipes: [], ready: [])
        XCTAssertThrowsError(try oversize.payload(Set(long), consent: true, now: now))
    }

    func testNoEligibleFoodsAndOnlyOneVerifiedBalanceAfterHolds() async throws {
        let model = TonightMealModel()
        XCTAssertNil(WholePantryMeals.snapshot(model, locale: "es", recipes: []))
        let origin = UUID()
        let total = Quantity(amount: .one, unit: .cup, originalLiteral: "1")
        let free = Quantity(amount: try Rational(1, 4), unit: .cup, originalLiteral: "1/4")
        let boxes = Quantity(amount: .one, unit: .count, originalLiteral: "1 box")
        let foods: [TonightMealModel.Food] = [
            .init(id: peas, name: "Peas", detail: "", productUnit: .cup),
            .init(id: eggs, name: "Eggs", detail: "", productUnit: .count)
        ]
        let lots = foods.map { food in
            InventoryLot(id: UUID(), foodID: food.id, name: food.name,
                         source: .manual(originID: origin, sourceID: UUID()), revision: 1,
                         location: .fridge, unit: food.id == peas ? .cup : .count,
                         count: .exact(food.id == peas ? total : boxes), observationID: UUID(), confirmedAt: now, updatedAt: now)
        }
        let stock = TonightMealModel.Input(workspace: .init(), ledgerRevision: 1,
            basis: .init(originID: origin, inventoryRevision: 1, sourceHeads: []), foods: foods,
            freeLots: lots.map { .init(id: $0.id, foodID: $0.foodID, name: $0.name,
                                       usable: $0.foodID == peas ? free : boxes, confirmedAt: now) },
            unresolvedFoods: [], sources: [], reservedFoods: [peas], reviewLots: lots)
        await model.refresh(authorize: { true }, load: { stock })
        let snapshot = try XCTUnwrap(WholePantryMeals.snapshot(model, locale: "en", recipes: []))
        XCTAssertEqual(snapshot.balances, [peas: free])
        var food = PrivateMealIdea.Food(id: peas, name: "Peas", unit: .cup)
        XCTAssertNil(food.shortfall(in: snapshot.balances))
        food.amount = "1/2"
        XCTAssertEqual(food.shortfall(in: snapshot.balances)?.amount, free.amount)
        food.unit = .gram
        XCTAssertNil(food.shortfall(in: snapshot.balances))
        food.amount = "1/0"
        XCTAssertFalse(food.valid)
        var changed = stock
        changed.partiallyUncountedFoods = [peas]
        await model.refresh(authorize: { true }, load: { changed })
        XCTAssertTrue(try XCTUnwrap(WholePantryMeals.snapshot(model, locale: "en", recipes: [])).balances.isEmpty)
        changed.confirmedZeroFoods = [peas]
        await model.refresh(authorize: { true }, load: { changed })
        XCTAssertNil(WholePantryMeals.snapshot(model, locale: "en", recipes: []))
    }

    func testRevokedOrCancelledVisitCannotPublishResults() async throws {
        let snapshot = selection
        let request = try snapshot.payload(Set(snapshot.names), consent: true, now: Date())
        let reply = WholePantryMeals.Reply(version: 3, requestID: request.requestID, dishes: [],
                                           ideas: [.init(style: .soup, foods: [0, 1])])
        var allowed = false
        do {
            _ = try await snapshot.requestIdeas(request, current: { allowed }) { _ in
                XCTFail("Sent after revocation")
                return reply
            }
            XCTFail("Expected expiry")
        } catch PantryIdeaRequest.Failure.expired {}
        allowed = true
        do {
            _ = try await snapshot.requestIdeas(request, current: { allowed }) { _ in
                allowed = false
                return reply
            }
            XCTFail("Displayed after revocation")
        } catch PantryIdeaRequest.Failure.expired {}
        let cancelled = Task { @MainActor in
            try await snapshot.requestIdeas(request, current: { true }) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return reply
            }
        }
        do {
            _ = try await cancelled.value
            XCTFail("Displayed after cancellation")
        } catch is CancellationError {}
    }

    func testExplicitSaveReopenStaleEditIsolationAndErasure() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PrivateMealIdeaStore(folder: folder)
        let adult = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let scope = PantryDigestScope(origin: UUID(), identity: adult)
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        let denied = PantryDigestAccess(scope: scope, authorized: { false })
        let other = PantryDigestScope(origin: scope.origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let draft = PrivateMealIdea(id: UUID(), style: .soup, foods: [
            .init(id: peas, name: "Chícharos"), .init(id: eggs, name: "Huevos")
        ])
        XCTAssertThrowsError(try store.replace(nil, with: draft, access: denied))
        XCTAssertTrue(try store.read(access).isEmpty)
        try store.replace(nil, with: draft, access: access)
        XCTAssertThrowsError(try store.replace(nil, with: draft, access: access))
        let reopened = PrivateMealIdeaStore(folder: folder)
        XCTAssertEqual(try reopened.read(access), [draft])
        XCTAssertThrowsError(try reopened.read(denied))
        XCTAssertTrue(try reopened.read(.init(scope: other, authorized: { true })).isEmpty)
        XCTAssertTrue(try reopened.read(.init(scope: .init(origin: UUID(), identity: adult), authorized: { true })).isEmpty)
        var edited = draft
        edited.foods[0].amount = "0,5"
        edited.foods[0].unit = .cup
        try reopened.replace(draft, with: edited, access: access)
        XCTAssertThrowsError(try store.replace(draft, with: nil, access: access))
        XCTAssertEqual(try reopened.read(access), [edited])
        try reopened.replace(edited, with: nil, access: access)
        XCTAssertTrue(try reopened.read(access).isEmpty)
        try reopened.replace(nil, with: draft, access: access)
        try reopened.erase(origin: scope.origin)
        XCTAssertTrue(try store.read(access).isEmpty)
    }
}
