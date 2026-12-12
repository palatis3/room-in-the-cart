import HouseholdClient
import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class SharedPickingTests: XCTestCase {
    func testRosterRefreshRetainsOnlySelectedAvailableGroceriesAndRequiresANewAdultChoice() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000), until = now.addingTimeInterval(3600)
        let first = UUID(), second = UUID(), milk = UUID(), bread = UUID(), eggs = UUID()
        func page(_ adults: [UUID], _ groceries: [UUID], managed: Bool = true) throws -> SharedPickingPage {
            let values: [String: Any] = [
                "managed": managed, "authorityEpoch": 1, "shopRevision": 2,
                "members": adults.map { ["id": $0.uuidString, "label": "Jo"] },
                "availableRows": groceries.map { ["id": $0.uuidString, "label": "Groceries", "packs": 1] as [String: Any] },
                "rows": []
            ]
            return try JSONDecoder().decode(SharedPickingPage.self, from: JSONSerialization.data(withJSONObject: values))
        }
        let initial = try page([first], [milk, bread])
        let selection = SharedPickingSelection(recipient: first, rowIDs: [milk, bread])
        XCTAssertTrue(selection.canShare(on: initial, until: until, now: now))
        let fewer = try page([first], [milk, eggs])
        XCTAssertFalse(selection.canShare(on: fewer, until: until, now: now))
        let remaining = selection.available(on: fewer)
        XCTAssertEqual(remaining.rowIDs, [milk])
        XCTAssertTrue(remaining.canShare(on: fewer, until: until, now: now))
        let replacement = try page([second], [milk, bread, eggs])
        XCTAssertFalse(remaining.canShare(on: replacement, until: until, now: now))
        var refreshed = remaining.available(on: replacement)
        XCTAssertNil(refreshed.recipient)
        XCTAssertEqual(refreshed.rowIDs, [milk])
        XCTAssertEqual(refreshed.available(on: initial), refreshed)
        refreshed.recipient = second
        XCTAssertTrue(refreshed.canShare(on: replacement, until: until, now: now))
        XCTAssertFalse(refreshed.canShare(on: replacement, until: now, now: now))
        XCTAssertFalse(refreshed.canShare(on: replacement, until: now.addingTimeInterval(86_401), now: now))
        XCTAssertEqual(refreshed.available(on: try page([], [], managed: false)), SharedPickingSelection())
    }

    func testDepartmentProjectionUsesOnlyGrantedRowsAndRetainsPendingAndUndo() throws {
        let grant = UUID(), milk = UUID(), fruit = UUID(), unknown = UUID(), outside = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func published(_ id: UUID, _ label: String, undo: Bool = false) -> [String: Any] {
            var value: [String: Any] = ["id": id.uuidString, "safetyId": UUID().uuidString, "label": label,
                                        "packs": 1, "picked": 0, "revision": 1]
            if undo { value["undoOperationId"] = UUID().uuidString }
            return value
        }
        let expiry = now.addingTimeInterval(100)
        let raw: [String: Any] = ["managed": true, "authorityEpoch": 1, "shopRevision": 1,
            "permissionId": grant.uuidString, "recipientId": UUID().uuidString,
            "expiresAt": ISO8601DateFormatter().string(from: expiry),
            "members": [], "availableRows": [["id": outside.uuidString, "label": "bread", "packs": 1]],
            "rows": [published(milk, "Leche entera"), published(fruit, "Apples", undo: true), published(unknown, "Brand ABC")]]
        let page = try JSONDecoder().decode(SharedPickingPage.self, from: JSONSerialization.data(withJSONObject: raw))
        let all = SharedPickingDepartments(page: page, selection: nil, pending: [outside], now: now)
        XCTAssertEqual(all.rows.map(\.id), [milk, fruit, unknown])
        XCTAssertEqual(Set(all.options), [.all, .department(.produce), .department(.dairy), .unclassified])
        XCTAssertFalse(all.options.contains(.department(.bakery)))
        let filter = SharedPickingDepartments.Selection(permissionID: grant, choice: .department(.dairy))
        let dairy = SharedPickingDepartments(page: page, selection: filter, pending: [unknown, outside], now: now)
        XCTAssertEqual(dairy.rows.map(\.id), [milk])
        XCTAssertEqual(dairy.otherChanges.map(\.id), [fruit, unknown])
        let unclassified = SharedPickingDepartments(page: page, selection: .init(permissionID: grant, choice: .unclassified), pending: [], now: now)
        XCTAssertEqual(unclassified.rows.map(\.id), [unknown])
        let replaced = SharedPickingDepartments(page: page, selection: .init(permissionID: UUID(), choice: .department(.dairy)), pending: [], now: now)
        XCTAssertEqual(replaced.selected, .all)
        XCTAssertEqual(replaced.rows, all.rows)
        let expired = SharedPickingDepartments(page: page, selection: filter, pending: [unknown], now: expiry)
        XCTAssertTrue(expired.options.isEmpty && expired.rows.isEmpty && expired.otherChanges.isEmpty)
        var singleDepartment = raw
        singleDepartment["rows"] = [published(milk, "milk"), published(unknown, "Brand ABC")]
        let single = try JSONDecoder().decode(SharedPickingPage.self, from: JSONSerialization.data(withJSONObject: singleDepartment))
        let one = SharedPickingDepartments(page: single, selection: filter, pending: [], now: now)
        XCTAssertEqual(one.options, [.all])
        XCTAssertEqual(one.rows.map(\.id), [milk, unknown])
    }

    func testOfflinePendingRestoresAndReconcilesLastPackClaimedOnOtherDevice() async throws {
        let fixture = SharedPickingTestFixture()
        let server = S24FixtureServer()
        defer { server.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let household = try await account(server, fixture, url)
        let scope = try XCTUnwrap(household.adultRequestScope(shop: fixture.shop, capability: "shared_picking"))
        let first = SharedPickingModel(household: household, scope: scope)
        await first.refresh()
        let row = try XCTUnwrap(first.page?.rows.first)
        fixture.set(.offline)
        await first.pick(.pick, row: row, packs: 1)
        let pending = try XCTUnwrap(first.pending.first)
        XCTAssertEqual(first.page?.rows.first?.picked, 0)
        let persisted = try await household.pickingPendingStore.read()
        XCTAssertEqual(persisted, [pending])
        // Another still-authorized trip has its own independent pending row on this device.
        var otherObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(pending)) as? [String: Any])
        var otherIntent = try XCTUnwrap(otherObject["intent"] as? [String: Any])
        otherIntent["shopID"] = UUID().uuidString
        otherObject["intent"] = otherIntent
        let otherTrip = try JSONDecoder().decode(ScopedSharedPick.self, from: JSONSerialization.data(withJSONObject: otherObject))
        let epoch = await household.pickingPendingStore.epoch()
        try await household.pickingPendingStore.save(otherTrip, expectedEpoch: epoch)
        first.close()
        XCTAssertNil(first.page)
        fixture.set(.otherPicked)
        let reopened = SharedPickingModel(household: household, scope: scope)
        await reopened.refresh()
        XCTAssertEqual(reopened.page?.rows.first?.lastActorLabel, "Jo")
        XCTAssertEqual(reopened.page?.rows.first?.picked, 1)
        XCTAssertTrue(reopened.pending.isEmpty)
        XCTAssertEqual(reopened.notice, householdTripText("The row changed. Check the current count before making another change."))
        let retired = try await household.pickingPendingStore.read()
        XCTAssertEqual(retired, [otherTrip])
    }

    func testFirstConflictWithPreviouslyPickedPacksDoesNotAttributeThemToAnotherAdult() async throws {
        let fixture = SharedPickingTestFixture()
        let server = S24FixtureServer()
        defer { server.close() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let household = try await account(server, fixture, directory.appendingPathComponent("queue.json"))
        let scope = try XCTUnwrap(household.adultRequestScope(shop: fixture.shop, capability: "shared_picking"))
        let picker = SharedPickingModel(household: household, scope: scope)
        fixture.set(.claimed)
        await picker.refresh()
        await picker.pick(.pick, row: try XCTUnwrap(picker.page?.rows.first), packs: 1)
        XCTAssertEqual(fixture.operationRequests, 1)
        XCTAssertEqual(picker.page?.rows.first?.picked, 1)
        XCTAssertNil(picker.page?.rows.first?.lastActorLabel)
        XCTAssertTrue(picker.pending.isEmpty)
        XCTAssertEqual(picker.notice, householdTripText("The row changed. This change wasn’t applied. Check the current count."))
    }

    func testRevokedDeviceHidesRowsAndRetiresItsRetryBeforeAnotherWrite() async throws {
        let fixture = SharedPickingTestFixture(), server = S24FixtureServer()
        defer { server.close() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let household = try await account(server, fixture, url)
        let scope = try XCTUnwrap(household.adultRequestScope(shop: fixture.shop, capability: "shared_picking"))
        let picker = SharedPickingModel(household: household, scope: scope)
        await picker.refresh()
        fixture.set(.offline)
        await picker.pick(.claim, row: try XCTUnwrap(picker.page?.rows.first))
        XCTAssertEqual(picker.pending.count, 1)
        fixture.set(.revoked)
        await picker.refresh()
        XCTAssertNil(picker.page)
        XCTAssertTrue(picker.pending.isEmpty)
        let durable = try await household.pickingPendingStore.read()
        XCTAssertTrue(durable.isEmpty)
        XCTAssertEqual(fixture.operationRequests, 1)
    }

    func testPendingReleaseIsRetiredWhenReconnectedServiceLacksRelease() async throws {
        let fixture = SharedPickingTestFixture(), server = S24FixtureServer()
        defer { server.close() }
        let queue = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let household = try await account(server, fixture, queue)
        let scope = try XCTUnwrap(household.adultRequestScope(shop: fixture.shop, capability: "shared_picking"))
        fixture.set(.claimed)
        let model = SharedPickingModel(household: household, scope: scope)
        await model.refresh()
        let row = try XCTUnwrap(model.page?.rows.first)
        fixture.set(.offline)
        await model.pick(.release, row: row)
        XCTAssertEqual(model.pending.first?.intent.operation.action, .release)
        model.close()
        fixture.set(.legacyClaimed)
        await model.refresh()
        XCTAssertEqual(model.page?.rows.first?.picked, 1)
        XCTAssertEqual(model.page?.rows.first?.claimedByLabel, "Alex")
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(fixture.operationRequests, 1)
    }

    func testRequesterChecksUnsentUnknownAndReassignedChoicesWithoutResending() async throws {
        let fixture = SharedPickingTestFixture(), server = S24FixtureServer()
        defer { server.close() }
        let queue = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("queue.json")
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let household = try await account(server, fixture, queue)
        let scope = try XCTUnwrap(household.adultRequestScope(shop: fixture.shop, capability: "trip_substitutions"))
        let editor = TripSubstitutionModel(household: household, scope: scope, requestID: fixture.requestID)
        await editor.load()
        editor.selection = .alternative
        editor.name = "Unsweetened oat milk"
        fixture.set(.offline)
        await editor.load()
        XCTAssertEqual(editor.recovery, .unsent)
        XCTAssertNil(editor.page)
        XCTAssertTrue(editor.name.isEmpty)
        XCTAssertEqual(fixture.operationRequests, 0)

        fixture.set(.online)
        await editor.load()
        XCTAssertEqual(editor.page?.choice, .undecided)
        for reply in [SharedPickingTestFixture.State.lostBeforeCommit, .lostAfterCommit] {
            editor.selection = .alternative
            editor.name = "Unsweetened oat milk"
            fixture.set(reply)
            await editor.save()
            XCTAssertEqual(editor.recovery, .unknown)
            XCTAssertNil(editor.page)
            let writes = fixture.operationRequests
            fixture.set(.offline)
            await editor.load()
            await editor.save()
            XCTAssertEqual(editor.recovery, .unknown)
            XCTAssertEqual(fixture.operationRequests, writes)
            fixture.set(.online)
            await editor.load()
            XCTAssertEqual(editor.page?.choice, reply == .lostBeforeCommit ? .undecided : .alternative)
            XCTAssertEqual(fixture.operationRequests, writes)
        }
        editor.name = "Private unsent wording"
        fixture.set(.reassigned)
        await editor.load()
        XCTAssertEqual(editor.recovery, .unavailable)
        XCTAssertEqual(editor.notice, householdTripText("This choice is no longer available."))
        XCTAssertNil(editor.page)
        XCTAssertTrue(editor.name.isEmpty)
        await editor.save()
        XCTAssertEqual(fixture.operationRequests, 2)
        editor.close()
        XCTAssertNil(editor.notice)
    }

    private func account(_ server: S24FixtureServer, _ fixture: SharedPickingTestFixture, _ queue: URL) async throws -> HouseholdModel {
        server.intercept = fixture.intercept
        let transport = HTTPTransport(session: server.makeSession())
        let auth = AdultAuth(configuration: try .init(projectURL: server.baseURL, publishableKey: "sb_publishable_fixture"),
                             vault: S24FixtureVault(), transport: transport)
        let service = HouseholdService(configuration: try .init(baseURL: server.baseURL), auth: auth,
                                       deviceVault: S24FixtureVault(), transport: transport)
        let model = HouseholdModel(auth: auth, service: service, outboxURL: queue, deletionVault: S24FixtureVault(),
                                   exitVault: S24FixtureVault(), guardianVault: S24FixtureVault())
        model.email = "picking@example.invalid"; model.code = "123456"
        await model.verifyCode()
        model.keepLocalPrivate = true
        await model.join(try XCTUnwrap(model.workspaces.first))
        return model
    }
}

private final class SharedPickingTestFixture: @unchecked Sendable {
    enum State { case online, offline, revoked, otherPicked, claimed, legacyClaimed, lostBeforeCommit, lostAfterCommit, reassigned }
    let shop = UUID(), device = UUID(), row = UUID(), grant = UUID(), safety = UUID(), requestID = UUID()
    private let lock = NSLock()
    private var state: State = .online
    private var writes = 0
    private var sharedAlternative: String?
    var operationRequests: Int { lock.withLock { writes } }
    func set(_ next: State) { lock.withLock { state = next } }

    /// Auth and account identity use the established S24 session fixture. Intercept only this shop's new routes.
    func intercept(_ connection: S24FixtureProtocol) -> Bool {
        let req = connection.request, path = req.url!.path
        let member = S24FixtureServer.member, household = S24FixtureServer.household
        let status: Int, payload: [String: Any]
        let mode = lock.withLock { state }
        if path.hasSuffix("/workspaces") {
            status = 200; payload = ["workspaces": [["householdId": household, "label": "Cart", "role": "contributor"]]]
        } else if path.hasSuffix("/devices") {
            status = 201; payload = ["deviceId": device.uuidString, "deviceToken": "fixture-device"]
        } else if path.hasSuffix("/bootstrap") {
            status = 200; payload = ["memberId": member, "household": ["id": household, "label": "Cart"], "role": "contributor",
                "shopId": shop.uuidString, "enrolled": true, "queueConsent": false, "capabilities": ["shared_picking", "shared_content_safety", "trip_substitutions"]]
        } else if path.hasSuffix("/substitution") {
            if req.httpMethod == "POST" {
                lock.withLock {
                    writes += 1
                    if mode == .lostAfterCommit { sharedAlternative = "Unsweetened oat milk" }
                }
            }
            if mode == .offline || mode == .lostBeforeCommit || mode == .lostAfterCommit {
                connection.client?.urlProtocol(connection, didFailWithError: URLError(.networkConnectionLost))
                return true
            }
            if mode == .reassigned {
                status = 404; payload = ["error": ["code": "unavailable"]]
            } else {
                let alternative = lock.withLock { sharedAlternative }
                status = 200
                var answer: [String: Any] = ["requestId": requestID.uuidString, "requestRevision": 1, "authorityEpoch": 1,
                    "originalItem": "Oat milk 1 L", "own": true, "revision": alternative == nil ? 0 : 1,
                    "choice": alternative == nil ? "undecided" : "alternative"]
                answer["alternative"] = alternative
                payload = answer
            }
        } else if path.contains("/shared-picking") {
            let write = path.hasSuffix("/operations")
            if write { lock.withLock { writes += 1 } }
            if mode == .offline {
                connection.client?.urlProtocol(connection, didFailWithError: URLError(.notConnectedToInternet))
                return true
            } else if mode == .revoked || write {
                status = mode == .revoked ? 403 : 409; payload = ["error": ["code": mode == .revoked ? "unavailable" : "stale_base"]]
            } else {
                status = 200
                var line: [String: Any] = ["id": row.uuidString, "safetyId": safety.uuidString, "label": "Tea",
                                          "packs": 1, "picked": 0, "revision": 1]
                if mode == .claimed || mode == .legacyClaimed {
                    line["packs"] = 3; line["picked"] = 1; line["claimedBy"] = member; line["claimedByLabel"] = "Alex"
                }
                if mode == .otherPicked { line["revision"] = 2; line["picked"] = 1; line["lastActorLabel"] = "Jo" }
                payload = ["managed": false, "supportsClaimRelease": mode == .claimed, "authorityEpoch": 1, "shopRevision": 1, "recipientId": member,
                           "permissionId": grant.uuidString, "expiresAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600)),
                           "members": [], "availableRows": [], "rows": [line]]
            }
        } else { return false }
        connection.client?.urlProtocol(connection, didReceive: HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        connection.client?.urlProtocol(connection, didLoad: try! JSONSerialization.data(withJSONObject: payload))
        connection.client?.urlProtocolDidFinishLoading(connection)
        return true
    }
}
