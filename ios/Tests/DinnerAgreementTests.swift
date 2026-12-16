import XCTest
import HouseholdClient
@testable import RoomInTheCart

final class DinnerAgreementTests: XCTestCase {
    private let home = UUID(), shop = UUID(), shopper = UUID(), planner = UUID(), invitation = UUID(), round = UUID()
    private let fixed = UUID(), movable = UUID(), vetoed = UUID()
    private let days = ["2027-03-13", "2027-03-14", "2027-03-15"]
    private let expiry = "2099-05-12T20:30:30.000Z"

    private var dinners: [[String: Any]] {
        [
            ["id": movable.uuidString, "revision": 2, "label": "Soup", "day": days[0], "fixedDay": false],
            ["id": fixed.uuidString, "revision": 4, "label": "Beans", "day": days[0], "fixedDay": true],
            ["id": vetoed.uuidString, "revision": 1, "label": "Rice", "day": NSNull(), "fixedDay": false]
        ]
    }

    private var proposal: [[String: Any]] {
        [
            ["day": days[0], "occurrenceId": fixed.uuidString, "cookId": shopper.uuidString],
            ["day": days[1], "occurrenceId": movable.uuidString, "cookId": planner.uuidString],
            ["day": days[2], "fallback": "noCook"]
        ]
    }

    private func response(asShopper: Bool = false, open: Bool = true, rows: [[String: Any]]? = nil,
                          approved: Bool = false, grant: Int = 1, lease: String = "2099-05-12T19:30:30.000Z",
                          phase: String = "draft", revision: Int = 7) throws -> Data {
        var plan: [String: Any] = ["id": invitation.uuidString, "roundId": round.uuidString, "expiresAt": expiry,
                                   "occurrenceIds": [fixed, movable, vetoed].map(\.uuidString),
                                   "days": days, "shopperDays": [days[0]], "approved": approved]
        plan["proposal"] = rows
        var body: [String: Any] = [
            "householdId": home.uuidString, "shopId": shop.uuidString, "memberId": (asShopper ? shopper : planner).uuidString,
            "phase": phase, "shopRevision": revision, "authorityEpoch": 9, "pairRevision": 2, "grantRevision": grant,
            "shopper": asShopper, "shopperAdult": ["id": shopper.uuidString, "label": "Jesse"],
            "plannerAdult": ["id": planner.uuidString, "label": "Ali"], "dinners": dinners, "validUntil": lease
        ]
        if phase != "draft" {
            let selected = rows?.compactMap { $0["occurrenceId"] as? String } ?? []
            plan["occurrenceIds"] = selected
            plan["shopperDays"] = rows?.compactMap { $0["cookId"] as? String == shopper.uuidString ? $0["day"] as? String : nil }
            body["dinners"] = dinners.filter { selected.contains($0["id"] as? String ?? "") }
        }
        if open { body["agreement"] = plan }
        return try JSONSerialization.data(withJSONObject: body)
    }

    private func page(_ data: Data, asShopper: Bool = false) throws -> DinnerAgreementPage {
        let result = try JSONDecoder().decode(DinnerAgreementPage.self, from: data)
        try result.validate(household: home, member: asShopper ? shopper : planner, shop: shop, shopper: asShopper)
        return result
    }

    func testPrivatePassAndAvailabilityNeverLeaveThePlanner() throws {
        let menu = try page(response())
        var ballot = DinnerBallot()
        ballot.available = [days[0], days[1]]
        ballot.votes = [movable: .yes, vetoed: .pass]
        XCTAssertNil(ballot.suggest(menu))
        ballot.votes[fixed] = .yes
        let rows = try XCTUnwrap(ballot.suggest(menu))
        XCTAssertEqual(rows, [.init(day: days[0], occurrenceId: fixed, cookId: shopper),
                              .init(day: days[1], occurrenceId: movable, cookId: planner),
                              .init(day: days[2], fallback: .noCook)])
        let action = try XCTUnwrap(ballot.proposal(rows, page: menu))
        let fields = try action.request(on: menu)
        XCTAssertEqual(Set(fields.keys), ["action", "id", "roundId", "proposal"])
        XCTAssertEqual(fields["roundId"], .string(round.uuidString.lowercased()))
        guard case let .array(sent) = fields["proposal"] else { return XCTFail() }
        XCTAssertEqual(sent, [
            .object(["day": .string(days[0]), "cookId": .string(shopper.uuidString.lowercased()),
                     "occurrenceId": .string(fixed.uuidString.lowercased())]),
            .object(["day": .string(days[1]), "cookId": .string(planner.uuidString.lowercased()),
                     "occurrenceId": .string(movable.uuidString.lowercased())]),
            .object(["day": .string(days[2]), "fallback": .string("noCook")])
        ])
        var forged = rows
        forged[1] = .init(day: days[1], occurrenceId: vetoed, cookId: planner)
        XCTAssertNil(ballot.proposal(forged, page: menu))
        ballot.available.remove(days[1])
        XCTAssertNil(ballot.proposal(rows, page: menu))
        ballot.votes = [fixed: .pass, movable: .pass, vetoed: .pass]
        XCTAssertEqual(ballot.suggest(menu), days.map { DinnerAgreementNight(day: $0, fallback: .noCook) })
    }

    func testShortlistKeepsCivilNightsAcrossDSTAndPrunesFixedDates() throws {
        let menu = try page(response(asShopper: true, open: false), asShopper: true)
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-13T16:00:00Z"))
        var draft = DinnerShortlistDraft(dinners: menu.dinners, now: now, zone: zone)
        XCTAssertEqual(Array(draft.week.prefix(3)), days)
        XCTAssertNil(draft.preview())
        draft.selected = [movable, fixed]
        draft.set(.cook, day: days[0], dinners: menu.dinners)
        draft.set(.plan, day: days[1], dinners: menu.dinners)
        let action = try XCTUnwrap(draft.preview(now: now, zone: zone))
        let packet = try action.request(on: menu, now: now, zone: zone)
        XCTAssertEqual(packet["expiresAt"], .string("2027-03-15T04:00:00Z"))
        XCTAssertThrowsError(try DinnerAgreementAction.shortlist(id: invitation, occurrences: [movable], days: days,
            shopperDays: [], expires: now.addingTimeInterval(600)).request(on: menu, now: now, zone: zone))
        XCTAssertEqual(packet["days"], .array([.string(days[0]), .string(days[1])]))
        XCTAssertEqual(packet["shopperDays"], .array([.string(days[0])]))
        XCTAssertEqual(packet["plannerId"], .string(planner.uuidString.lowercased()))
        XCTAssertEqual(packet["grantRevision"], .integer(1))
        XCTAssertEqual(packet["pairRevision"], .integer(2))
        XCTAssertEqual(packet["shopRevision"], .integer(7))
        draft.set(.skip, day: days[0], dinners: menu.dinners)
        XCTAssertEqual(draft.selected, [movable])
        XCTAssertTrue(draft.shopperDays.isEmpty)
        XCTAssertThrowsError(try DinnerAgreementAction.shortlist(id: invitation, occurrences: [fixed], days: [days[1]],
            shopperDays: [], expires: XCTUnwrap(DinnerAgreementPage.endOfNight(days[1], in: zone)))
            .request(on: menu, now: now, zone: zone))
    }

    func testRejectsWrongScopeExpiredReadsAndInvalidRosters() throws {
        let menu = try page(response())
        XCTAssertThrowsError(try menu.validate(household: home, member: shopper, shop: shop, shopper: false))
        XCTAssertThrowsError(try menu.validate(household: home, member: planner, shop: UUID(), shopper: false))
        XCTAssertThrowsError(try menu.validate(household: UUID(), member: planner, shop: shop, shopper: false))
        XCTAssertThrowsError(try page(response(lease: "2020-01-01T12:00:00Z")))
        XCTAssertThrowsError(try page(response(open: false)))
        XCTAssertThrowsError(try page(response(approved: true)))
        XCTAssertThrowsError(try page(response(rows: Array(proposal.dropLast()))))
        var duplicate = proposal
        duplicate[0]["occurrenceId"] = movable.uuidString
        XCTAssertThrowsError(try page(response(rows: duplicate)))
        var unavailable = proposal
        unavailable[1]["cookId"] = shopper.uuidString
        XCTAssertThrowsError(try page(response(rows: unavailable)))
        var moved = duplicate
        moved[1]["occurrenceId"] = fixed.uuidString
        XCTAssertThrowsError(try page(response(rows: moved)))
        var ambiguous = proposal
        ambiguous[0]["fallback"] = "leftovers"
        XCTAssertThrowsError(try page(response(rows: ambiguous)))
    }

    func testApprovalBindsTheExactRosterAndExpiryRenewalKeepsOnlyTheSameReview() throws {
        let invite = try page(response())
        XCTAssertTrue(invite.sameDinnerReview(as: try page(response(lease: expiry))))
        XCTAssertTrue(invite.sameDinnerReview(as: try page(response(revision: 8))))
        let first = try page(response(asShopper: true, open: false), asShopper: true)
        let updated = try page(response(asShopper: true, open: false, revision: 8), asShopper: true)
        XCTAssertFalse(first.sameDinnerReview(as: updated))
        XCTAssertFalse(invite.sameDinnerReview(as: try page(response(grant: 2))))
        let sent = try page(response(rows: proposal))
        XCTAssertFalse(invite.sameDinnerReview(as: sent))
        XCTAssertThrowsError(try DinnerAgreementAction.approve.request(on: sent))
        let reviewed = try page(response(asShopper: true, rows: proposal), asShopper: true)
        let fields = try DinnerAgreementAction.approve.request(on: reviewed)
        let roster = try XCTUnwrap(reviewed.agreement?.proposal)
        XCTAssertEqual(fields["proposal"], try DinnerAgreementAction.propose(roster).request(on: invite)["proposal"])
        XCTAssertEqual(fields["roundId"], .string(round.uuidString.lowercased()))
        XCTAssertThrowsError(try DinnerAgreementAction.propose(roster).request(on: reviewed))
        let withdraw = try DinnerAgreementAction.withdraw.request(on: sent)
        XCTAssertEqual(Set(withdraw.keys), ["action", "id", "roundId"])
    }

    func testFrozenAndPlacedRetainOnlyApprovedNightsAndAllowWithdrawal() throws {
        for phase in ["frozen", "placed"] {
            let reviewed = try page(response(rows: proposal, approved: true, phase: phase))
            XCTAssertEqual(Set(reviewed.dinners.map(\.id)), [movable, fixed])
            XCTAssertEqual(try DinnerAgreementAction.withdraw.request(on: reviewed)["action"], .string("withdraw"))
            XCTAssertThrowsError(try DinnerAgreementAction.approve.request(on: reviewed))
            XCTAssertThrowsError(try DinnerAgreementAction.propose([]).request(on: reviewed))
            XCTAssertThrowsError(try page(response(rows: proposal, approved: false, phase: phase)))
            let allBackups = days.map { ["day": $0, "fallback": "leftovers"] }
            let backups = try page(response(asShopper: true, rows: allBackups, approved: true, phase: phase),
                                   asShopper: true)
            XCTAssertTrue(backups.dinners.isEmpty)
            XCTAssertEqual(backups.agreement?.proposal?.count, days.count)
        }
    }

    func testEnrolledTransportRequiresTheActivePlannerAndRejectsOldSessions() async throws {
        let server = S24FixtureServer()
        defer { server.close() }
        let transport = HTTPTransport(session: server.makeSession())
        let auth = AdultAuth(configuration: try .init(projectURL: server.baseURL, publishableKey: "sb_publishable_fixture_only"),
                             vault: S24FixtureVault(), transport: transport)
        _ = try await auth.verifyEmailCode(email: "planner@example.invalid", code: "123456")
        let service = HouseholdService(configuration: try .init(baseURL: server.baseURL), auth: auth,
                                       deviceVault: S24FixtureVault(), transport: transport)
        let read = try response(), sent = try response(rows: proposal)
        let bootstrap: [String: Any] = ["household": ["id": home.uuidString, "label": "Home"],
            "memberId": planner.uuidString, "role": "contributor", "enrolled": true,
            "queueConsent": false, "shopId": shop.uuidString, "capabilities": ["meal_proposals", "dinner_agreement"]]
        let projection = try JSONSerialization.data(withJSONObject: bootstrap)
        let device = try JSONSerialization.data(withJSONObject: ["deviceId": UUID().uuidString, "deviceToken": "fixture-device"])
        let path = "/v1/households/\(home.uuidString)/shops/\(shop.uuidString.lowercased())/dinner-agreement"
        server.intercept = { [shop] task in
            guard let url = task.request.url else { return false }
            let bytes: Data
            if url.path.hasSuffix("/bootstrap") { bytes = projection }
            else if url.path.hasSuffix("/devices") { bytes = device }
            else if url.path == path {
                XCTAssertEqual(task.request.value(forHTTPHeaderField: "X-Device-Token"), "fixture-device")
                XCTAssertEqual(task.request.value(forHTTPHeaderField: "X-Shop-ID"), shop.uuidString.lowercased())
                bytes = task.request.httpMethod == "POST" ? sent : read
            } else { return false }
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return false }
            task.client?.urlProtocol(task, didReceive: response, cacheStoragePolicy: .notAllowed)
            task.client?.urlProtocol(task, didLoad: bytes)
            task.client?.urlProtocolDidFinishLoading(task)
            return true
        }
        let scope = try await service.enroll(householdID: home.uuidString)
        var ordinary = bootstrap
        ordinary["capabilities"] = ["meal_proposals"]
        let free = try JSONDecoder().decode(HouseholdBootstrap.self, from: JSONSerialization.data(withJSONObject: ordinary))
        do {
            _ = try await service.dinnerAgreementSession(free)
            XCTFail("A meal grant alone cannot open an agreement")
        } catch ClientError.accessEnded {}
        let session = try await service.dinnerAgreementSession(scope)
        let plan = try await service.dinnerAgreement(in: session)
        let roster = try XCTUnwrap(page(sent).agreement?.proposal)
        let result = try await service.updateDinnerAgreement(in: session, reviewed: plan, action: .propose(roster))
        XCTAssertEqual(result.agreement?.proposal, roster)
        _ = try await service.enroll(householdID: home.uuidString)
        do {
            _ = try await service.dinnerAgreement(in: session)
            XCTFail("An old enrollment cannot reuse the planner’s review")
        } catch ClientError.accessEnded {}
    }
}
