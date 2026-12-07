import XCTest
import HouseholdClient
import DeviceSurfaces
@testable import RoomInTheCart

private final class ReceiptTestVault: RefreshTokenVault, @unchecked Sendable {
    private let lock = NSLock()
    var refuseWrites = false
    private var value: String?
    func read() throws -> String? { lock.withLock { value } }
    func write(_ token: String) throws {
        try lock.withLock {
            if refuseWrites { throw ClientError.configuration }
            value = token
        }
    }
    func clear() throws { lock.withLock { value = nil } }
}

private final class DeletionProtocol: URLProtocol {
    static var handle: ((URLRequest) throws -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, bytes) = try Self.handle(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: bytes)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@MainActor final class AccountDeletionFlowTests: XCTestCase {
    private let receiptVault = ReceiptTestVault()
    private let exitVault = ReceiptTestVault()
    private let otherHouse = UUID().uuidString.lowercased()
    private let consentID = UUID().uuidString.lowercased()
    private var testingMemberships = false
    private var loseNextWorkspaceRead = false
    private var duringWorkspaceRead: (() -> Void)?
    private var codeRequestStatus = 200
    private var createUserFlags = [Bool]()
    private var declarations = [[String: String]?]()
    private var duringCodeRequest: (() -> Void)?
    private var verifiedCodes = 0
    private var workspaceReads = 0
    private var deviceEnrollments = 0
    private var soleGuardian = true
    private var exited = false
    private var loseExitReply = false
    private var exitCode = 200
    private var exitBodies = [Data]()
    private var withdrawn = false
    private var withdrawals = 0
    private var statusCode = 404
    private var postCode = 202
    private var available = true
    private var recent = true
    private var adult = true
    private var complete = false
    private var loseResponse = false
    private var posted = [[String: Any]]()
    private let house = UUID().uuidString.lowercased()
    private let shop = UUID().uuidString.lowercased()
    private let child = UUID().uuidString.lowercased()
    private let successor = UUID().uuidString.lowercased()

    private func respond(_ req: URLRequest) throws -> (Int, Data) {
        let path = req.url!.path
        let user = ["id":"same-subject","email":"adult@example.test","email_confirmed_at":"2026-10-01T00:00:00Z"]
        var code = 200
        var output: [String: Any] = [:]
        switch path {
        case "/auth/v1/otp":
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBody(req)) as? [String: Any])
            createUserFlags.append(try XCTUnwrap(payload["create_user"] as? Bool))
            declarations.append(payload["data"] as? [String: String])
            code = codeRequestStatus
            duringCodeRequest?()
        case "/auth/v1/verify": verifiedCodes += 1; output = ["access_token":"verified","refresh_token":"rotated","expires_in":3600,"user":user]
        case "/auth/v1/user": output = user
        case "/auth/v1/logout": break
        case "/v1/me/workspaces":
            workspaceReads += 1
            duringWorkspaceRead?()
            if loseNextWorkspaceRead {
                loseNextWorkspaceRead = false
                throw URLError(.networkConnectionLost)
            }
            let ids = testingMemberships ? (exited ? [otherHouse] : [house, otherHouse]) : []
            output = ["workspaces": ids.map { ["householdId":$0,"label":"House","role":"organizer"] }]
        case "/v1/households/\(house)/devices": deviceEnrollments += 1; output = ["deviceId":"device","deviceToken":"device-token"]
        case "/v1/households/\(house)/devices/current": break
        case "/v1/households/\(house)/bootstrap":
            output = ["household":["id":house,"label":"House"],"memberId":"guardian","role":"organizer",
                      "enrolled":true,"queueConsent":false,"capabilities":[]]
        case "/v1/households/\(house)/guardian/consents":
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Device-Token"), "device-token")
            output = ["enrollmentEnabled":false,"consents":[["consentId":consentID,"childId":child,"childAlias":"B",
                      "noticeVersion":"1","grantedAt":"2026-10-01T00:00:00Z","revokedAt":withdrawn ? "2026-10-02T00:00:00Z" as Any : NSNull()]]]
        case "/v1/households/\(house)/guardian/consents/\(consentID)/revoke":
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Device-Token"), "device-token")
            withdrawn = true; withdrawals += 1
            if loseResponse { throw URLError(.networkConnectionLost) }
            output = ["consentId":consentID,"revoked":true]
        case "/v1/households/\(house)/exit":
            XCTAssertNil(req.value(forHTTPHeaderField: "X-Device-Token"))
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer verified")
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertNotNil(try exitVault.read())
            exitBodies.append(requestBody(req))
            code = exitCode
            if code == 200 {
                exited = true
                if loseExitReply { throw URLError(.networkConnectionLost) }
                output = ["householdId":house,"left":true,"accountDeleted":false]
            }

        case "/v1/privacy/deletion-preview":
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer verified")
            output = ["adult":adult,"deletionAvailable":available,"reauthenticationRequired":!recent,"verifiedBackupRetentionDays":7,
                      "households":[["householdId":house,"memberId":"guardian","label":"House","state":"active","organizer":true,
                                     "otherAdults":[["memberId":successor,"alias":"A","organizer":false]],
                                     "activeShops":[["shopId":shop,"phase":"draft","revision":3,"authorityEpoch":2]],
                                     "soleGuardianChildren":soleGuardian ? [["memberId":child,"alias":"B"]] : []]]]
        case "/v1/privacy/deletions":
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer verified")
            XCTAssertNil(req.value(forHTTPHeaderField: "X-Device-Token"))
            let data = requestBody(req)
            let input = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            posted.append(input)
            XCTAssertTrue(try XCTUnwrap(receiptVault.read()).contains(try XCTUnwrap(input["statusToken"] as? String)))
            if loseResponse { throw URLError(.networkConnectionLost) }
            code = postCode
            if code == 202 { output = try result() }
        default:
            guard path.hasPrefix("/v1/privacy/jobs/") else { XCTFail("Unexpected endpoint"); throw URLError(.badURL) }
            XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(req.value(forHTTPHeaderField: "X-Device-Token"))
            XCTAssertNil(req.url?.query)
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Deletion-Token"), posted.last?["statusToken"] as? String)
            XCTAssertEqual(path.split(separator: "/").last.map(String.init), posted.last?["clientKey"] as? String)
            code = statusCode
            if code == 200 { output = try result() }
        }
        return (code, try JSONSerialization.data(withJSONObject: output))
    }
    private func requestBody(_ req: URLRequest) -> Data {
        var data = req.httpBody ?? Data()
        if let stream = req.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
        }
        return data
    }
    private func result() throws -> [String: Any] {
        ["jobId":try XCTUnwrap(posted.last?["clientKey"]),"status":complete ? "complete" : "pending",
         "appDataErased":complete,"providerAccountDeleted":complete,
         "completedAt":complete ? "2026-10-03T00:00:00Z" as Any : NSNull(),"receiptExpiresAt":"2026-11-03T00:00:00Z"]
    }
    private func model(signIn: Bool = true, access: HouseholdAccountAccess = .declarationRequired) async throws -> HouseholdModel {
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DeletionProtocol.self]
        let transport = HTTPTransport(session: URLSession(configuration: config))
        let auth = AdultAuth(configuration: try .init(projectURL: URL(string: "https://auth.test")!, publishableKey: "sb_publishable_test"), vault: ReceiptTestVault(), transport: transport)
        let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://app.test")!), auth: auth, deviceVault: ReceiptTestVault(), transport: transport)
        DeletionProtocol.handle = { request in try DispatchQueue.main.sync { try self.respond(request) } }
        let model = HouseholdModel(auth: auth, service: service,
            outboxURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("outbox.json"), deletionVault: receiptVault, exitVault: exitVault, accountAccess: access)
        if signIn { model.email = "adult@example.test"; model.code = "123456"; await model.verifyCode(); XCTAssertNotNil(model.identity) }
        return model
    }
    private func review(_ flow: AccountDeletionModel) async {
        await flow.review(subject: "same-subject")
        flow.choices.organizers[house] = .transfer(successor)
        flow.choices.shops[.init(household: house, id: shop)] = .archiveOrClose
        flow.choices.children.insert(.init(household: house, id: child))
    }
    func testRestrictedAgeCannotStartSignInOrActivateMembershipEvenWithACode() async throws {
        let account = try await model(signIn: false, access: .privatePlanning)
        defer { DeletionProtocol.handle = nil }
        account.email = "fixture@example.test"
        account.adultSignInConfirmed = true
        account.code = "123456"
        await account.sendCode()
        await account.verifyCode()
        await account.unlock()
        XCTAssertTrue(createUserFlags.isEmpty)
        XCTAssertEqual(verifiedCodes, 0)
        XCTAssertEqual(workspaceReads, 0)
        XCTAssertNil(account.identity)
        XCTAssertNil(account.membershipSession)
        XCTAssertFalse(account.canOpenMembership)
        XCTAssertNotNil(account.accountDeletion)
    }

    func testRestrictedAccountDeletionNeverCreatesAnAccountOrOpensAnEnrolledHousehold() async throws {
        testingMemberships = true
        let account = try await model(signIn: false, access: .existingAccountDeletion)
        defer { DeletionProtocol.handle = nil }
        account.email = "fixture@example.test"
        await account.sendCode()
        XCTAssertEqual(createUserFlags, [false])
        XCTAssertNil(declarations[0])
        account.code = "123456"
        await account.verifyCode()
        XCTAssertEqual(verifiedCodes, 1)
        XCTAssertEqual(account.identity?.subject, "same-subject")
        XCTAssertEqual(workspaceReads, 0)
        XCTAssertEqual(deviceEnrollments, 0)
        XCTAssertNil(account.lifecycle)
        XCTAssertNil(account.membershipSession)
        let deletion = try XCTUnwrap(account.accountDeletion)
        await deletion.review(subject: "same-subject")
        XCTAssertNotNil(deletion.preview)
    }

    func testMembershipRecoveryCannotConsumeASignupCodeOrCreateAnAccount() async throws {
        let account = try await model(signIn: false)
        defer { DeletionProtocol.handle = nil }
        account.email = "fixture@example.test"
        account.creatingAdultAccount = true
        account.adultSignInConfirmed = true
        await account.sendCode()
        XCTAssertEqual(createUserFlags, [true])
        XCTAssertTrue(account.codeSent)
        account.code = "123456"
        await account.verifyCode(existingAccountOnly: true)
        XCTAssertEqual(verifiedCodes, 0)
        account.prepareMembershipRecovery()
        XCTAssertFalse(account.creatingAdultAccount)
        XCTAssertFalse(account.adultSignInConfirmed)
        XCTAssertFalse(account.codeSent)
        XCTAssertTrue(account.code.isEmpty)
        XCTAssertEqual(account.email, "fixture@example.test")
        account.code = "123456"
        await account.verifyCode(existingAccountOnly: true)
        XCTAssertEqual(verifiedCodes, 0)

        // Even if another entry changed the selection since the view appeared,
        // recovery must never request creation or send a signup declaration.
        account.creatingAdultAccount = true
        account.adultSignInConfirmed = true
        await account.sendCode(existingAccountOnly: true)
        XCTAssertEqual(createUserFlags, [true, false])
        XCTAssertNil(declarations.last ?? nil)
        XCTAssertTrue(account.codeSent)
        account.code = "123456"
        await account.verifyCode(existingAccountOnly: true) { true }
        XCTAssertEqual(verifiedCodes, 1)
        XCTAssertEqual(account.identity?.subject, "same-subject")
        XCTAssertTrue(account.showingVerifiedHousehold)
        XCTAssertTrue(account.restoringVerifiedMembership)
        account.dismissVerifiedHousehold()
        XCTAssertFalse(account.restoringVerifiedMembership)
        XCTAssertFalse(account.showingVerifiedHousehold)
    }

    func testEmailCodeBelongsToTheAddressThatRequestedIt() async throws {
        let account = try await model(signIn: false)
        defer { DeletionProtocol.handle = nil }
        account.email = "first@example.test"
        account.creatingAdultAccount = true
        codeRequestStatus = 429
        await account.sendCode()
        XCTAssertNil(account.notice)
        XCTAssertTrue(createUserFlags.isEmpty)
        XCTAssertFalse(account.codeSent)
        account.adultSignInConfirmed = true
        await account.sendCode()
        XCTAssertEqual(account.email, "first@example.test")
        XCTAssertEqual(createUserFlags, [true])
        XCTAssertEqual(declarations.first ?? nil, ["ritc_adult_signup": "adult-18-v1"])
        XCTAssertFalse(account.codeSent)
        XCTAssertEqual(account.notice, ht("Too many attempts. Wait before trying again."))

        codeRequestStatus = 200
        await account.sendCode()
        XCTAssertTrue(account.codeSent)
        account.code = "012345"
        account.email = " first@example.test "
        codeRequestStatus = 429
        await account.sendCode()
        XCTAssertTrue(account.codeSent)
        XCTAssertEqual(account.code, "012345")

        account.email = "second@example.test"
        XCTAssertFalse(account.codeSent)
        XCTAssertTrue(account.code.isEmpty)
        codeRequestStatus = 422
        XCTAssertFalse(account.canRequestAdultCode)
        account.adultSignInConfirmed = true
        await account.sendCode()
        XCTAssertEqual(account.email, "second@example.test")
        XCTAssertFalse(account.codeSent)
        XCTAssertEqual(account.notice, ht("A sign-in code could not be sent. Check the email address or continue planning for free."))
        XCTAssertNil(account.identity)
        XCTAssertEqual(verifiedCodes, 0)

        codeRequestStatus = 200
        duringCodeRequest = { account.email = "corrected@example.test" }
        await account.sendCode()
        XCTAssertFalse(account.codeSent)
        duringCodeRequest = nil
        XCTAssertFalse(account.canRequestAdultCode)
        account.adultSignInConfirmed = true
        await account.sendCode()
        XCTAssertTrue(account.codeSent)
        XCTAssertEqual(account.email, "corrected@example.test")
    }

    func testVerifiedAccountRetriesHouseholdsWithoutAnotherCodeOrAutomaticEnrollment() async throws {
        testingMemberships = true
        loseNextWorkspaceRead = true
        let account = try await model()
        XCTAssertEqual(account.workspaceListState, .unavailable)
        XCTAssertNil(account.projection)
        XCTAssertTrue(account.workspaces.isEmpty)
        await account.retryWorkspaceList()
        XCTAssertEqual(account.workspaceListState, .loaded)
        XCTAssertEqual(account.workspaces.map(\.id), [house, otherHouse])
        XCTAssertFalse(account.keepLocalPrivate)
        XCTAssertEqual(verifiedCodes, 1)
        XCTAssertEqual(workspaceReads, 2)
        XCTAssertEqual(deviceEnrollments, 0)
    }

    func testLockDuringMembershipRetryDropsLateListAndRecoveryState() async throws {
        testingMemberships = true
        loseNextWorkspaceRead = true
        let account = try await model()
        duringWorkspaceRead = { account.lock() }
        await account.retryWorkspaceList()
        XCTAssertTrue(account.locked)
        XCTAssertTrue(account.workspaces.isEmpty)
        XCTAssertEqual(account.workspaceListState, .notLoaded)
        await account.retryWorkspaceList()
        XCTAssertEqual(workspaceReads, 2)
        duringWorkspaceRead = nil
    }

    func testWidgetAndSharedTextLosePrivateAccessAfterHouseholdExit() async throws {
        testingMemberships = true
        soleGuardian = false
        let account = try await model()
        defer { DeletionProtocol.handle = nil }
        account.keepLocalPrivate = true
        await account.join(try XCTUnwrap(account.workspaces.first { $0.id == house }))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"), launchArguments: [])
        let suite = "ExitSurfaces." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults)
        let surfaces = DeviceSurfacesComposition(directory: directory, launchArguments: ["--ui-testing"],
                                                captureRequests: SurfaceCaptureRequests())
        let widget = try WidgetProjectionFile(directory: directory.appendingPathComponent("TestWidget"))
        let inbox = try SelectedTextInbox(url: directory.appendingPathComponent("TestInbox/selected-text.sqlite"))
        cleanup.track(ledger, pickup, surfaces, inbox)
        await ledger.open()
        let started = await ledger.startShop(title: "Private grocery marker")
        XCTAssertTrue(started)
        await pickup.load()
        let receipt = try await inbox.stage(operationID: UUID(), originalText: "Private share marker", now: Date())
        surfaces.bind(ledger: ledger, pickup: pickup, household: account, access: access)
        let deadline = ContinuousClock.now + .seconds(5)
        while (try? widget.read().routeHandle) == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let handle = try XCTUnwrap(try widget.read().routeHandle)
        let entry = try XCTUnwrap(surfaces.entries.first { $0.id == receipt.operationID })
        let shop = try XCTUnwrap(ledger.shop?.id)
        await surfaces.open(handle)
        guard case .shop(shop) = surfaces.destination else { return XCTFail("Current organizer can open the widget") }
        let saved = ledger.workspace

        let exit = try XCTUnwrap(account.householdExit)
        await exit.review(subject: "same-subject")
        exit.select(try XCTUnwrap(exit.preview?.households.first))
        exit.choices.organizers[house] = .transfer(successor)
        exit.choices.shops[.init(household: house, id: self.shop)] = .archiveOrClose
        let left = await exit.confirm(subject: "same-subject")
        await account.householdExited(try XCTUnwrap(left))
        XCTAssertNotNil(account.identity)
        XCTAssertNil(account.projection)
        XCTAssertTrue(access.unlocked)

        await surfaces.sourceDidChange()
        XCTAssertFalse(surfaces.privateAuthorized)
        XCTAssertTrue(surfaces.entries.isEmpty)
        XCTAssertNil(try widget.read().routeHandle)
        await surfaces.open(handle)
        guard case .unavailable = surfaces.destination else { return XCTFail("A retained widget requires current enrollment") }
        await surfaces.review(entry, shopID: shop)
        XCTAssertNil(surfaces.draft)
        let staged = try await inbox.receipt(entry.id)
        XCTAssertEqual(staged?.disposition, .pending)
        XCTAssertEqual(ledger.workspace, saved)
    }

    func testLostHouseholdExitRetriesOriginalBytesWithoutADeviceAfterMembershipIsGone() async throws {
        testingMemberships = true; soleGuardian = false; available = false
        let account = try await model()
        account.keepLocalPrivate = true
        let workspace = try XCTUnwrap(account.workspaces.first { $0.id == house })
        await account.join(workspace)
        XCTAssertEqual(account.projection?.household.id, house)
        let exit = try XCTUnwrap(account.householdExit)
        await exit.review(subject: "same-subject")
        exit.select(try XCTUnwrap(exit.preview?.households.first))
        XCTAssertFalse(exit.canLeave)
        exit.choices.organizers[house] = .transfer(successor)
        exit.choices.shops[.init(household: house, id: shop)] = .archiveOrClose
        XCTAssertTrue(exit.canLeave)
        loseExitReply = true
        let uncertain = await exit.confirm(subject: "same-subject")
        XCTAssertNil(uncertain)
        XCTAssertNotNil(exit.pending)
        let reopened = try await model()
        XCTAssertEqual(reopened.workspaces.map(\.id), [otherHouse])
        let recovered = try XCTUnwrap(reopened.householdExit)
        await recovered.review(subject: "same-subject")
        XCTAssertNotNil(recovered.pending)
        let wrongAccount = await recovered.send(subject: "different")
        XCTAssertNil(wrongAccount)
        loseExitReply = false
        let left = await recovered.send(subject: "same-subject")
        XCTAssertEqual(left?.householdID, house)
        XCTAssertNil(try exitVault.read())
        XCTAssertEqual(exitBodies.count, 2)
        XCTAssertEqual(exitBodies.first, exitBodies.last)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(exitBodies.first)) as? [String:Any])
        XCTAssertEqual(payload["confirm"] as? Bool, true)
        let choices = try XCTUnwrap(payload["disposition"] as? [String:Any])
        XCTAssertEqual(choices["householdId"] as? String, house)
        XCTAssertEqual(choices["eraseChildProfiles"] as? [String], [])
        loseNextWorkspaceRead = true
        await account.householdExited(try XCTUnwrap(left))
        XCTAssertEqual(account.workspaceListState, .unavailable)
        XCTAssertEqual(account.workspaces.map(\.id), [otherHouse])
        await account.retryWorkspaceList()
        XCTAssertEqual(account.workspaceListState, .loaded)
        XCTAssertEqual(exitBodies.count, 2)
        XCTAssertEqual(deviceEnrollments, 1)
        XCTAssertNil(account.projection)
        XCTAssertEqual(account.identity?.subject, "same-subject")
        XCTAssertEqual(account.workspaces.map(\.id), [otherHouse])
        XCTAssertTrue(posted.isEmpty)
        DeletionProtocol.handle = nil
    }

    func testExitRejectsChildErasureAndStaleAuthAndRequiresNewReviewAfterConflict() async throws {
        let account = try await model()
        let exit = try XCTUnwrap(account.householdExit)
        func choose() async throws {
            await exit.review(subject: "same-subject")
            exit.select(try XCTUnwrap(exit.preview?.households.first))
            exit.choices.organizers[house] = .archiveOrClose
            exit.choices.shops[.init(household: house, id: shop)] = .transfer(successor)
        }
        try await choose()
        exit.choices.children.insert(.init(household: house, id: child))
        XCTAssertFalse(exit.canLeave)
        soleGuardian = false; recent = false
        try await choose()
        XCTAssertTrue(exit.needsSignIn)
        XCTAssertFalse(exit.canLeave)
        recent = true; exitCode = 409
        try await choose()
        _ = await exit.confirm(subject: "same-subject")
        XCTAssertNil(exit.pending)
        XCTAssertNil(exit.preview)
        XCTAssertFalse(exit.canLeave)
        XCTAssertEqual(exitBodies.count, 1)
        DeletionProtocol.handle = nil
    }

    func testGuardianWithdrawalAfterLostReplyRefreshesScopedConsentAndRejectsStaleConfirmation() async throws {
        testingMemberships = true
        let account = try await model()
        account.keepLocalPrivate = true
        await account.join(try XCTUnwrap(account.workspaces.first))
        let lifecycle = try XCTUnwrap(account.lifecycle)
        await lifecycle.loadConsents()
        let consent = try XCTUnwrap(lifecycle.consents.first)
        XCTAssertNil(consent.revokedAt)
        loseResponse = true
        await lifecycle.withdrawConsent(consent)
        XCTAssertEqual(withdrawals, 1)
        await lifecycle.loadConsents()
        XCTAssertNotNil(lifecycle.consents.first?.revokedAt)
        await lifecycle.withdrawConsent(consent)
        XCTAssertEqual(withdrawals, 1)
        lifecycle.clearScope()
        await lifecycle.withdrawConsent(consent)
        XCTAssertEqual(withdrawals, 1)
        XCTAssertTrue(exitBodies.isEmpty)
        XCTAssertTrue(posted.isEmpty)
        DeletionProtocol.handle = nil
    }

    func testLostResponseSurvivesRecreationAndSignedOutStatusIsReadOnly() async throws {
        let account = try await model()
        let flow = try XCTUnwrap(account.accountDeletion)
        await flow.review(subject: "same-subject")
        XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        await review(flow)
        XCTAssertFalse(flow.canSubmit(subject: "other"))
        XCTAssertTrue(flow.canSubmit(subject: "same-subject"))
        loseResponse = true
        await account.submitAccountDeletion(subject: "same-subject")
        XCTAssertNil(account.identity)
        let input = try XCTUnwrap(posted.first)
        XCTAssertEqual((input["statusToken"] as? String)?.count, 43)
        let disposition = try XCTUnwrap((input["households"] as? [[String:Any]])?.first)
        XCTAssertEqual(disposition["organizerMemberId"] as? String, successor)
        XCTAssertEqual(disposition["eraseChildProfiles"] as? [String], [child])
        let shopChoice = try XCTUnwrap((disposition["shops"] as? [[String:Any]])?.first)
        XCTAssertEqual(shopChoice["action"] as? String, "close")
        XCTAssertEqual(shopChoice["revision"] as? Int, 3)
        XCTAssertEqual(shopChoice["authorityEpoch"] as? Int, 2)
        let reopened = try await model(signIn: false)
        let recovery = try XCTUnwrap(reopened.accountDeletion)
        recovery.readReceipts()
        let receipt = try XCTUnwrap(recovery.receipts.first)
        statusCode = 200
        let accepted = await recovery.check(receipt)
        XCTAssertTrue(accepted)
        XCTAssertEqual(recovery.statuses[receipt.id]?.status, .pending)
        await account.deletionAccepted(subject: receipt.subject)
        XCTAssertNil(account.identity)
        recovery.forget(receipt)
        XCTAssertEqual(recovery.receipts.count, 1)
        complete = true
        _ = await recovery.check(receipt)
        XCTAssertEqual(recovery.statuses[receipt.id]?.status, .complete)
        recovery.forget(receipt)
        XCTAssertTrue(recovery.receipts.isEmpty)
        XCTAssertEqual(posted.count, 1)
        DeletionProtocol.handle = nil
    }
    func testRetryRequiresReceiptCheckFreshChoicesAndSameKey() async throws {
        let account = try await model()
        let flow = try XCTUnwrap(account.accountDeletion)
        await review(flow)
        postCode = 401
        _ = await flow.submit(subject: "same-subject")
        XCTAssertTrue(flow.needsSignIn)
        let receipt = try XCTUnwrap(flow.receipts.first)
        await account.signOut()
        XCTAssertNil(account.identity)
        account.email = "adult@example.test"; account.code = "654321"; await account.verifyCode()
        XCTAssertEqual(account.identity?.subject, "same-subject")
        await review(flow)
        XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        _ = await flow.check(receipt)
        XCTAssertTrue(flow.missing.contains(receipt.id))
        XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        await review(flow)
        postCode = 202
        let accepted = await flow.submit(subject: "same-subject")
        XCTAssertEqual(accepted, .accepted)
        XCTAssertEqual(posted.count, 2)
        XCTAssertEqual(posted[0]["clientKey"] as? String, posted[1]["clientKey"] as? String)
        XCTAssertEqual(posted[0]["statusToken"] as? String, posted[1]["statusToken"] as? String)
        DeletionProtocol.handle = nil
    }
    func testIdenticalShopAndChildIDsInDifferentHouseholdsRequireIndependentConsent() throws {
        let second = UUID().uuidString.lowercased()
        let view = ["adult": true, "deletionAvailable": true, "reauthenticationRequired": false,
                    "households": [house, second].map { household in
                        ["householdId": household, "memberId": "guardian", "label": "H", "state": "active", "organizer": false, "otherAdults": [],
                         "activeShops": [["shopId": shop, "phase": "draft", "revision": 1, "authorityEpoch": 1]],
                         "soleGuardianChildren": [["memberId": child, "alias": "C"]]] as [String:Any]
                    }] as [String:Any]
        let preview = try JSONDecoder().decode(DeletionPreview.self, from: JSONSerialization.data(withJSONObject: view))
        var choices = DeletionChoices()
        choices.shops[.init(household: house, id: shop)] = .archiveOrClose
        choices.children.insert(.init(household: house, id: child))
        XCTAssertThrowsError(try choices.dispositions(for: preview))
        choices.shops[.init(household: second, id: shop)] = .archiveOrClose
        XCTAssertThrowsError(try choices.dispositions(for: preview))
        choices.children.insert(.init(household: second, id: child))
        XCTAssertEqual(try choices.dispositions(for: preview).count, 2)
    }
    func testUnavailableChildStaleAuthLockAndReceiptWriteFailureCannotSubmit() async throws {
        let account = try await model()
        let flow = try XCTUnwrap(account.accountDeletion)
        available = false; await review(flow); XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        available = true; adult = false; await review(flow); XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        adult = true; recent = false; await review(flow); XCTAssertTrue(flow.needsSignIn); XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        recent = true; await review(flow)
        flow.choices.organizers[house] = .transfer("foreign")
        XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        await review(flow)
        receiptVault.refuseWrites = true
        let submitted = await flow.submit(subject: "same-subject")
        XCTAssertEqual(submitted, .rejected)
        XCTAssertTrue(posted.isEmpty)
        await review(flow)
        account.lock()
        XCTAssertNil(flow.preview)
        XCTAssertFalse(flow.canSubmit(subject: "same-subject"))
        DeletionProtocol.handle = nil
    }
}
