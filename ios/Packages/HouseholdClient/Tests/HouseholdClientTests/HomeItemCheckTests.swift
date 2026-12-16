import XCTest
@testable import HouseholdClient

extension HouseholdClientTests {
    func testHomeCheckFreeAdultSendsOnlyReviewedItemAndRecipient() async throws {
        let shop = UUID(), adult = UUID(), id = UUID()
        let expires = ISO8601DateFormatter().string(from: Date().addingTimeInterval(60))
        let page: [String: Any] = [
            "shopId": shop.uuidString, "authorityEpoch": 7, "shopper": true,
            "recipients": [["id": adult.uuidString, "label": "Sam"]], "checks": [], "validUntil": expires
        ]
        let data = try JSONSerialization.data(withJSONObject: page)
        let (service, session) = try await connectAdultPickup(shop: shop, capabilities: ["home_item_checks", "shared_content_safety"], role: "shopper") { request in
            XCTAssertTrue(request.url!.path.hasSuffix("/home-item-checks"))
            if request.httpMethod == "POST" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: mockRequestBody(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["action","id","item","recipientId","recipientLabel","authorityEpoch","reviewed","validUntil"])
                XCTAssertEqual(body["recipientId"] as? String, adult.uuidString.lowercased())
                XCTAssertEqual(body["item"] as? String, "Arroz")
                XCTAssertEqual(body["reviewed"] as? Bool, true)
                XCTAssertEqual(body["validUntil"] as? String, expires)
            }
            return (200,data)
        }
        let draft = try await service.fetchHomeChecks(in: session)
        let recipient = try XCTUnwrap(draft.recipients.first)
        _ = try await service.askHomeCheck(in: session, page: draft, id: id, recipient: recipient, item: "Arroz")
        XCTAssertFalse(HomeItemChecks.validItem("two\nitems"))
        XCTAssertFalse(HomeItemChecks.validItem(String(repeating: "x", count: 121)))
    }

    func testHomeCheckRecipientCanSendZeroCountButCannotReadRecipientListOrShopperChoice() async throws {
        let shop = UUID(), id = UUID(), adult = ["id": UUID().uuidString, "label": "Pat"]
        let iso = ISO8601DateFormatter(), now = Date()
        var row: [String: Any] = [
            "id": id.uuidString, "adult": adult, "item": "Black beans", "askedAt": iso.string(from: now),
            "expiresAt": iso.string(from: now.addingTimeInterval(7200))
        ]
        var page: [String: Any] = [
            "shopId": shop.uuidString, "authorityEpoch": 1, "shopper": false, "recipients": [], "checks": [row],
            "validUntil": iso.string(from: now.addingTimeInterval(60))
        ]
        let data = try JSONSerialization.data(withJSONObject: page)
        let (service, session) = try await connectAdultPickup(shop: shop, capabilities: ["home_item_checks", "shared_content_safety"]) { request in
            if request.httpMethod == "POST" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: mockRequestBody(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["id","action","answer","count"])
                XCTAssertEqual(body["answer"] as? String, "low")
                XCTAssertEqual(body["count"] as? Int, 0)
            }
            return (200,data)
        }
        let inbox = try await service.fetchHomeChecks(in: session)
        let check = try XCTUnwrap(inbox.existing(item: "Black   BEANS"))
        _ = try await service.replyHomeCheck(in: session, check: check, answer: .low, count: 0)
        func validate() throws {
            page["checks"] = [row]
            let payload = try JSONSerialization.data(withJSONObject: page)
            try JSONDecoder().decode(HomeItemChecks.self, from: payload).validate(in: session)
        }
        page["recipients"] = [adult]
        XCTAssertThrowsError(try validate())
        page["recipients"] = []
        row["answer"] = "unsure"
        XCTAssertThrowsError(try validate())
        row["answeredAt"] = iso.string(from: now)
        XCTAssertNoThrow(try validate())
        row["decision"] = "skip"
        XCTAssertThrowsError(try validate())
    }

    func testHomeCheckRequiresDedicatedCapabilityAndActiveSafety() async throws {
        let (service, session) = try await connectAdultPickup(shop: UUID(), capabilities: ["adult_checks","home_item_checks"]) { _ in
            XCTFail("An unavailable endpoint must not be queried")
            return (404,Data())
        }
        do {
            _ = try await service.fetchHomeChecks(in: session)
            XCTFail("Access should have ended")
        } catch ClientError.accessEnded {}
    }

    func testHomeCheckModerationBindsInferredShopAndRequiresRecipientAccess() async throws {
        let shop = UUID(), question = UUID()
        let capabilities = ["home_item_checks", "shared_content_safety"]
        let (service, _) = try await connectAdultPickup(shop: shop, capabilities: capabilities) { request in
            XCTAssertTrue(request.url!.path.hasSuffix("/moderation/actions"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Shop-ID"), shop.uuidString.lowercased())
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: mockRequestBody(request)) as? [String: Any])
            let source = try XCTUnwrap(body["source"] as? [String: Any])
            XCTAssertEqual(source["id"] as? String, question.uuidString.lowercased())
            XCTAssertEqual(source["kind"] as? String, "homeItem")
            XCTAssertNil(body["text"])
            return (200, try JSONSerialization.data(withJSONObject: ["status": "received", "receiptId": UUID().uuidString]))
        }
        func reviewed(_ role: String, _ shop: UUID?, _ capabilities: [String]) throws -> HouseholdBootstrap {
            var raw: [String: Any] = ["household": ["id": household, "label": "Home"], "memberId": member,
                "role": role, "enrolled": true, "queueConsent": false, "capabilities": capabilities]
            raw["shopId"] = shop?.uuidString
            return try JSONDecoder().decode(HouseholdBootstrap.self, from: JSONSerialization.data(withJSONObject: raw))
        }
        let source = try XCTUnwrap(SharedMessageSource(kind: .homeItem, id: question.uuidString, revision: 1, field: .item))
        for role in ["contributor", "organizer"] {
            let scope = try reviewed(role, shop, capabilities)
            _ = try await service.submitSharedContentAction(.report(source: source, reason: .other, excerpt: nil), reviewed: scope)
        }
        for scope in try [reviewed("contributor", nil, capabilities), reviewed("shopper", shop, capabilities),
                          reviewed("contributor", shop, ["shared_content_safety"]), reviewed("helper", shop, capabilities)] {
            do {
                _ = try await service.submitSharedContentAction(.block(source: source), reviewed: scope)
                XCTFail("A reviewed shop with current recipient access is required")
            } catch { XCTAssertEqual(error as? ClientError, .accessEnded) }
        }
    }
}
