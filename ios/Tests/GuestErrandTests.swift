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

    func testShortAmountIsOwnerEnteredExactAndCannotBeReplayed() throws {
        var shop = ShoppingLedger()
        let eggs = try shop.addManualLine(name: "Huevos", quantity: .init(amount: Rational(4), unit: .count, originalLiteral: "4"))
        let milk = try shop.addManualLine(name: "Leche", quantity: .init(amount: Rational(3, 4), unit: .liter, originalLiteral: "3/4"))
        let rice = try shop.addManualLine(name: "Rice", quantity: .init(amount: .one, unit: .kilogram, originalLiteral: "1"))
        let ticket = GuestErrandTicket(owner: "fixture", revision: shop.revisionID, ids: [eggs, milk, rice],
                                       expires: Date().addingTimeInterval(60))
        let answers: [GuestErrandAnswer] = [.found, .short, .skipped]
        for input in ["", "0", "-1", "1/0", "3/4", "1", "1/2 kg", "99999999999999999999999999"] {
            XCTAssertThrowsError(try ticket.apply(answers, selected: [eggs], partials: [milk: input], in: &shop, excluding: []))
            XCTAssertEqual(shop.revisionID, ticket.revision, "An invalid partial cannot commit a preceding full pick")
        }
        for id in [eggs, rice, UUID()] {
            XCTAssertThrowsError(try ticket.apply(answers, selected: [], partials: [id: "1/2"], in: &shop, excluding: []))
        }
        XCTAssertThrowsError(try ticket.apply(answers, selected: [], partials: [milk: "1/2"], in: &shop, excluding: [milk]))
        XCTAssertThrowsError(try ticket.apply(answers, selected: [], partials: [milk: "1/2"], in: &shop, excluding: [], now: ticket.expires))
        try ticket.apply(answers, selected: [eggs], partials: [milk: "1/2"], in: &shop, excluding: [])
        XCTAssertEqual(shop.lines.filter(\.isChecked).map(\.id), [eggs])
        XCTAssertEqual(try shop.pickedQuantity(forLineID: milk)?.amount, try Rational(1, 2))
        XCTAssertEqual(try shop.outstandingQuantity(forLineID: milk)?.amount, try Rational(1, 4))
        XCTAssertNil(try shop.pickedQuantity(forLineID: rice))
        XCTAssertThrowsError(try ticket.apply(answers, selected: [], partials: [milk: "1/2"], in: &shop, excluding: []))
        XCTAssertNil(GuestErrandItem.preview(in: shop, ids: [milk], excluding: []))
        let saved = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        XCTAssertEqual(try saved.outstandingQuantity(forLineID: milk)?.amount, try Rational(1, 4))
    }

    func testPartialRequiresKnownUnitAndWholePackages() throws {
        var shop = ShoppingLedger()
        let id = try shop.addManualLine(name: "Milk", quantity: nil)
        let source = try XCTUnwrap(shop.contributions.first?.id)
        try shop.updateContribution(contributionID: source, quantity: nil, notes: "", reviewedPackages: .init(count: 3, kind: .carton))
        let ticket = GuestErrandTicket(owner: "fixture", revision: shop.revisionID, ids: [id], expires: Date().addingTimeInterval(60))
        for input in ["0", "1/2", "1.5", "3", "4"] {
            XCTAssertThrowsError(try ticket.apply([.short], selected: [], partials: [id: input], in: &shop, excluding: []))
        }
        try ticket.apply([.short], selected: [], partials: [id: "2"], in: &shop, excluding: [])
        XCTAssertEqual(shop.lines.first?.packagePick?.packages, GroceryPackageCount(count: 2, kind: .carton))
        XCTAssertFalse(try XCTUnwrap(shop.lines.first).isChecked)
        XCTAssertNil(GuestErrandPartial(.init(name: "Milk", amount: nil), packages: []))
        let eggs = GuestErrandItem(name: "Eggs", amount: .init(n: 3, d: 1, unit: "count"))
        XCTAssertNil(GuestErrandPartial(eggs, packages: [])?.preview("1/2"))
        let milk = GuestErrandItem(name: "Milk", amount: .init(n: 3, d: 2, unit: "liter"))
        let packs = [BasketPackage(count: 3, amountPerPack: try Rational(1, 2), unit: .liter)]
        let review = try XCTUnwrap(GuestErrandPartial(milk, packages: packs))
        XCTAssertNil(review.preview("1/2"))
        guard case .amount(let amount) = try XCTUnwrap(review.preview("1")).pick else { return XCTFail("Expected physical amount") }
        XCTAssertEqual(amount, try Rational(1, 2))
        XCTAssertNotNil(GuestErrandPartial(milk, packages: [])?.preview("0,5"))
    }

    func testUnchangedClosureOnlyEchoesTheReviewedLegacyAnswer() throws {
        let ticket = GuestErrandTicket(owner: "fixture", revision: UUID(), ids: [UUID(), UUID()],
                                       expires: Date(timeIntervalSince1970: 1_800_000_000))
        let now = ticket.expires.addingTimeInterval(-30)
        let data = Data(#"{"expires":1800000000,"answers":["short","skipped"]}"#.utf8)
        let reply = try JSONDecoder().decode(GuestErrandClient.Reply.self, from: data)
        let answers = try XCTUnwrap(ticket.review(reply, now: now))
        let command = try ticket.closeCommand(answers, now: now)
        let encoded = try JSONEncoder().encode(command)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? NSDictionary)
        let expected: NSDictionary = ["owner": "fixture", "answers": ["short", "skipped"]]
        XCTAssertEqual(body, expected)
        XCTAssertThrowsError(try ticket.closeCommand([.found], now: now))
        XCTAssertThrowsError(try ticket.closeCommand(answers, now: ticket.expires))
        XCTAssertThrowsError(try ticket.review(reply, now: ticket.expires))
        for invalid in [#"{"expires":1800000001,"answers":["short","skipped"]}"#, #"{"expires":1800000000,"answers":["short"]}"#] {
            let value = try JSONDecoder().decode(GuestErrandClient.Reply.self, from: Data(invalid.utf8))
            XCTAssertThrowsError(try ticket.review(value, now: now))
        }
    }

    @MainActor func testChangedShortReplyCannotSaveOrClose() async throws {
        let result = try await GuestErrandAcceptance.run(reviewed: [.short], canApply: { true },
            read: { [.found] }, save: { XCTFail("Reply changed"); return false }, close: { XCTFail("Reply changed") })
        XCTAssertEqual(result, .unchanged)
    }

    func testRefreshIsBoundedAndStopsWhenReviewIsInactive() {
        var refresh = GuestErrandRefresh()
        let now = Date(), expires = now.addingTimeInterval(3600)
        XCTAssertEqual(GuestErrandRefresh.interval, 30)
        XCTAssertFalse(refresh.reserve(visible: false, waiting: true, busy: false, expires: expires, now: now))
        XCTAssertFalse(refresh.reserve(visible: true, waiting: false, busy: false, expires: expires, now: now))
        XCTAssertFalse(refresh.reserve(visible: true, waiting: true, busy: true, expires: expires, now: now))
        XCTAssertFalse(refresh.reserve(visible: true, waiting: true, busy: false, expires: expires, now: expires))
        for _ in 0..<10 {
            XCTAssertTrue(refresh.reserve(visible: true, waiting: true, busy: false, expires: expires, now: now))
        }
        XCTAssertFalse(refresh.reserve(visible: true, waiting: true, busy: false, expires: expires, now: now))
        refresh = GuestErrandRefresh()
        refresh.pause()
        XCTAssertFalse(refresh.reserve(visible: true, waiting: true, busy: false, expires: expires, now: now))
    }
}
