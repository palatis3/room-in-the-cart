import XCTest
import CoreDomain
@testable import RoomInTheCart

final class GuestErrandTests: XCTestCase {
    func testAllEnglishAndSpanishStarterNamesPassThePublicVocabulary() throws {
        let names = ["Milk", "Leche", "Eggs", "Huevos", "Tortillas", "Bread", "Pan", "Cheese", "Queso",
                     "Apples", "Manzanas", "Bananas", "Plátanos", "Spinach", "Espinacas", "Potatoes", "Papas",
                     "Dry rice", "Arroz crudo", "Cooked rice", "Arroz cocido", "Dry beans", "Frijoles secos",
                     "Cooked beans", "Frijoles cocidos"]
        for name in Set(names + GroceryStarterShelf.items.map(\.name)) {
            var shop = ShoppingLedger()
            let id = try shop.addManualLine(name: name, quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
            XCTAssertEqual(GuestErrandItem.preview(in: shop, ids: [id], excluding: [])?.first?.name, name)
        }
    }

    func testDifferentAdultsCannotUseOneAnothersKeychainTicketForTheSameList() throws {
        let actor = UUID(), workspace = UUID(), shop = UUID()
        let origin = try XCTUnwrap(URL(string: "https://test.invalid"))
        func vault(_ subject: String?) -> GuestErrandVault {
            let person = CapturePrivateIdentity(actorID: actor, subject: subject, householdID: nil, memberID: nil, role: nil)
            return GuestErrandVault(workspace: workspace, shop: shop, origin: origin, persona: person.mealFeedbackOwner)
        }
        XCTAssertEqual(vault("owner").account, vault("owner").account)
        XCTAssertNotEqual(vault(nil).account, vault("owner").account)
        XCTAssertNotEqual(vault("other").account, vault("owner").account)
    }

    func testExpiredKeychainRecordNeedsNoLiveShopOrPersonaToBeCleanedUp() throws {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let ticket = GuestErrandTicket(owner: "fixture", revision: UUID(), ids: [UUID()], expires: expiry)
        let data = try JSONEncoder().encode(ticket.expires)
        XCTAssertFalse(GuestErrandVault.isExpired(data, now: expiry.addingTimeInterval(-1)))
        XCTAssertTrue(GuestErrandVault.isExpired(data, now: expiry))
        XCTAssertTrue(GuestErrandVault.isExpired(data, now: expiry.addingTimeInterval(1)))
    }

    @MainActor func testFrozenOrChangedPermissionDoesNotUseOrDiscardTheReply() async throws {
        var allowed = false
        var reads = 0
        for initialPermission in [false, true] {
            allowed = initialPermission
            let result = try await GuestErrandAcceptance.run(reviewed: [.found], canApply: { allowed }, read: {
                reads += 1
                allowed = false
                return [.found]
            }, save: { XCTFail("Edit authorization was lost"); return false },
               close: { XCTFail("Keep the reply available") })
            XCTAssertEqual(result, .unchanged)
        }
        XCTAssertEqual(reads, 1)
    }

    @MainActor func testApplyRetainsResponseThroughFailedSaveAndConsumesOnlyAfterSuccess() async throws {
        var events: [String] = []
        for success in [false, true] {
            let result = try await GuestErrandAcceptance.run(reviewed: [.found], canApply: { true }, read: {
                events.append("review")
                return [.found]
            }, save: {
                events.append("save")
                return success
            }, close: { events.append("close") })
            XCTAssertEqual(result, success ? .applied : .unchanged)
        }
        XCTAssertEqual(events, ["review", "save", "review", "save", "close"])
        let result = try await GuestErrandAcceptance.run(reviewed: [.found], canApply: { true },
            read: { [.found] }, save: { true }, close: { throw GuestErrandError.inaccessible })
        XCTAssertEqual(result, .appliedNeedsClose)
    }

    func testOnlyReviewedGroceryNamesAndStructuredAmountsReachService() throws {
        var shop = ShoppingLedger(title: "Private Friday")
        let milk = try shop.addManualLine(name: "Leche", quantity: .init(amount: Rational(2), unit: .liter,
            originalLiteral: "Private original"), notes: "Private note")
        let eggs = try shop.addManualLine(name: "Eggs", quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        let address = try shop.addManualLine(name: "Milk at 123 Main Street", quantity: nil)
        let restricted = try shop.addManualLine(name: "Bread", quantity: nil, exclusions: ["private"])
        let items = try XCTUnwrap(GuestErrandItem.preview(in: shop, ids: [milk], excluding: []))
        let command = GuestErrandClient.Command(owner: "fictional", reviewed: true, items: items)
        let data = try JSONEncoder().encode(command)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
        let expected: NSDictionary = ["owner": "fictional", "reviewed": true, "items": [
            ["name": "Leche", "amount": ["n": 2, "d": 1, "unit": "liter"]]
        ]]
        XCTAssertEqual(body, expected)
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [milk, eggs], excluding: [eggs]))
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [address], excluding: []))
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [restricted], excluding: []))
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [milk, milk], excluding: []))
        try shop.pickPart(lineID: milk, amount: .one, expectedRevision: shop.revisionID)
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [milk], excluding: []))
    }

    func testReviewIsOneShotAndOnlyAppliesApprovedFoundRows() throws {
        var shop = ShoppingLedger()
        let ids = try ["Milk", "Eggs", "Pan", "Rice"].map {
            try shop.addManualLine(name: $0, quantity: .init(amount: .one, unit: .count, originalLiteral: "1"))
        }
        let now = Date()
        let ticket = GuestErrandTicket(owner: "fixture", revision: shop.revisionID, ids: ids, expires: now.addingTimeInterval(60))
        let answers: [GuestErrandAnswer] = [.found, .short, .skipped, .found]
        XCTAssertThrowsError(try ticket.apply(answers, selected: [ids[0], ids[1]], in: &shop, excluding: []))
        XCTAssertThrowsError(try ticket.apply(answers, selected: [ids[2]], in: &shop, excluding: []))
        XCTAssertThrowsError(try ticket.apply(answers, selected: [ids[0]], in: &shop, excluding: [ids[0]]))
        XCTAssertThrowsError(try ticket.apply(answers, selected: [ids[0]], in: &shop, excluding: [], now: ticket.expires))
        XCTAssertEqual(shop.revisionID, ticket.revision)
        try ticket.apply(answers, selected: [ids[0]], in: &shop, excluding: [], now: now)
        XCTAssertEqual(shop.lines.filter(\.isChecked).map(\.id), [ids[0]])
        XCTAssertThrowsError(try ticket.apply(answers, selected: [ids[3]], in: &shop, excluding: [], now: now))
    }
}
