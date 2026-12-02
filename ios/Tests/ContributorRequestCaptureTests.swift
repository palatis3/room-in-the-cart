import XCTest
import ImageIO
import UIKit
import UniformTypeIdentifiers
import CoreDomain
import HouseholdClient
import DeviceSurfaces
@testable import RoomInTheCart

@MainActor final class ContributorRequestCaptureTests: XCTestCase {
    func testSharedProductCropUsesSelectedPixelsWithoutPhotoMetadata() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let source = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 16), format: format).image { view in
            UIColor.red.setFill()
            view.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            UIColor.blue.setFill()
            view.fill(CGRect(x: 16, y: 0, width: 16, height: 16))
        }
        let file = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(file, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(source.cgImage),
                                   [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 42, kCGImagePropertyGPSLatitudeRef: "N"]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let input = try XCTUnwrap(CGImageSourceCreateWithData(file, nil))
        let metadata = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(metadata[kCGImagePropertyGPSDictionary])
        let thumbnail = try XCTUnwrap(ProductReferenceRaster.thumbnail(file as Data).cgImage)
        let portion = try XCTUnwrap(thumbnail.cropping(to: CGRect(x: 20, y: 4, width: 8, height: 8)))
        let reviewed = try XCTUnwrap(ProductReferenceRaster.rgb(portion))
        XCTAssertEqual(reviewed.width, 8)
        XCTAssertEqual(reviewed.height, 8)
        XCTAssertEqual(reviewed.pixels.count, 8 * 8 * 3)
        for offset in stride(from: 0, to: reviewed.pixels.count, by: 3) {
            XCTAssertLessThan(reviewed.pixels[offset], 30)
            XCTAssertLessThan(reviewed.pixels[offset + 1], 30)
            XCTAssertGreaterThan(reviewed.pixels[offset + 2], 220)
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reviewed)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["width", "height", "pixels"])
    }

    private func model(_ fixture: ContributorCaptureFixture, queue: URL, deviceVault: ContributorCaptureVault = .init(),
                       captureCorrections: CaptureCorrectionStore = .shared, child: Bool = false) async throws -> HouseholdModel {
        ContributorCaptureProtocol.handler = fixture.respond
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ContributorCaptureProtocol.self]
        let transport = HTTPTransport(session: URLSession(configuration: config))
        let auth = AdultAuth(configuration: try .init(projectURL: URL(string: "https://identity.test")!, publishableKey: "sb_publishable_test"), vault: ContributorCaptureVault(), transport: transport)
        let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://household.test")!), auth: auth, deviceVault: deviceVault, transport: transport)
        let model = HouseholdModel(auth: auth, service: service, outboxURL: queue, deletionVault: ContributorCaptureVault(),
                                   exitVault: ContributorCaptureVault(), guardianChildOnly: child, captureCorrections: captureCorrections)
        if child {
            _ = try await auth.verifyEmailCode(email: "sam@example.test", code: "123456")
            let access = try await auth.childInvitationAccess()
            let receipt = try JSONDecoder().decode(ChildEnrollmentReceipt.self, from: JSONSerialization.data(withJSONObject: [
                "householdId": fixture.household, "memberId": fixture.member, "role": "contributor",
                "deviceId": fixture.childDeviceID, "deviceToken": fixture.childDeviceToken
            ]))
            try await model.adoptGuardianChildEnrollment(receipt: receipt, expectedAccess: access)
            return model
        }
        model.email = "sam@example.test"; model.code = "123456"; await model.verifyCode()
        model.keepLocalPrivate = true; await model.join(try XCTUnwrap(model.workspaces.first))
        return model
    }
    private func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("outbox.json") }
    private func captured(_ text: String, scope: ContributorRequestScope, edit: (inout CaptureLineDraft) -> Void = { _ in }) throws -> ReviewedCapture {
        var draft = try XCTUnwrap(StructuredCaptureParser.lines(text, destination: scope.destination).first)
        edit(&draft); draft.confirmed = true
        return ReviewedCapture(id: UUID(), text: text, originalText: text, source: .speech, localeIdentifier: "en-US", sourceImageData: nil,
            lines: [try XCTUnwrap(draft.reviewed(expectedDestination: scope.destination))], fieldDrafts: [draft])
    }
    func testRejectedSharedWordingKeepsContributorDraftEditableAndAllowsFreshReview() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let account = try await model(fixture, queue: queue)
        fixture.rejectSharedWording = true
        account.item = "First fictional draft"
        account.quantity = "Two boxes"
        await account.sendRequest()
        guard case .localDraft = account.delivery else { return XCTFail("The rejected request should be editable") }
        XCTAssertEqual(account.item, "First fictional draft")
        XCTAssertEqual(account.quantity, "Two boxes")
        XCTAssertEqual(account.notice, ht("This wording could not be shared. Edit it and review it again before sending."))
        let spanishPath = try XCTUnwrap(Bundle.main.path(forResource: "es", ofType: "lproj"))
        let spanish = try XCTUnwrap(Bundle(path: spanishPath))
        XCTAssertEqual(spanish.localizedString(forKey: "This wording could not be shared. Edit it and review it again before sending.", value: nil, table: "Household"),
                       "No se pudo compartir este texto. Edítalo y vuelve a revisarlo antes de enviarlo.")
        let retry = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(retry.isEmpty)
        XCTAssertTrue(fixture.rows.isEmpty)
        fixture.rejectSharedWording = false
        fixture.suspendSharedPosting = true
        await account.sendRequest()
        XCTAssertNotNil(account.identity)
        XCTAssertNotNil(account.projection)
        XCTAssertEqual(account.item, "First fictional draft")
        XCTAssertEqual(account.notice, ht("Posting shared messages is unavailable for this account. You can still read messages and use the safety controls."))
        fixture.suspendSharedPosting = false
        account.item = "Revised wording"
        await account.sendRequest()
        XCTAssertEqual(fixture.rows.count, 1)
        XCTAssertEqual(fixture.rows.first?["originalItem"] as? String, "Revised wording")
    }

    func testChildSafetyUsesItsEnrolledDeviceForClarificationOnly() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        fixture.childPickups = [UUID()]
        fixture.moderationEnabled = true
        let account = try await model(fixture, queue: queue, child: true)
        let channel = try XCTUnwrap(account.sharedSafetyChannel())
        let requestID = UUID().uuidString
        let field = try XCTUnwrap(SharedMessageField(.clarification, requestID, 2, .question, "Which size?"))
        let review = SharedSafetyReview()
        await review.submit(.report(source: field.source, reason: .unsafe, excerpt: nil), through: channel)
        XCTAssertEqual(review.status, .reported)
        XCTAssertEqual(fixture.safetyActions.count, 1)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture.safetyActions[0]) as? [String: Any])
        XCTAssertNil(body["text"])
        let wrong = try XCTUnwrap(SharedMessageField(.request, requestID, 2, .item, "My own item"))
        let denied = SharedSafetyReview()
        await denied.submit(.block(source: wrong.source), through: channel)
        XCTAssertEqual(denied.status, .unavailable)
        XCTAssertEqual(fixture.safetyActions.count, 1)
    }

    func testReviewedFieldsPreserveOriginalPacksPurposeAndExclusionsWithoutSending() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        let scope = try XCTUnwrap(model.contributorRequestScope)
        let capture = try captured("2 packs of 8 wraps for lunch without sesame", scope: scope) { $0.name = "Wholemeal wraps" }
        let review = try ContributorRequestReview.captured(capture, scope: scope)
        XCTAssertTrue(review.item.contains("Wholemeal wraps")); XCTAssertTrue(review.item.contains("lunch")); XCTAssertTrue(review.item.contains("sesame"))
        XCTAssertTrue(review.item.contains(capture.originalText)); XCTAssertTrue(review.quantity.contains("2")); XCTAssertTrue(review.quantity.contains("8"))
        XCTAssertEqual(review.originalText, capture.originalText)
        XCTAssertEqual(fixture.commands.count, 0); XCTAssertTrue(model.requests.isEmpty)
        await model.sendRequest(reviewed: review, approved: false)
        XCTAssertEqual(fixture.commands.count, 0)
        await model.sendRequest(reviewed: review, approved: true)
        XCTAssertEqual(fixture.commands.count, 1); XCTAssertEqual(fixture.rows.count, 1)
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: XCTUnwrap(fixture.commands.first))
        XCTAssertEqual(envelope.kind, "request.send"); XCTAssertEqual(envelope.body["originalItem"], .string(review.item))
        XCTAssertEqual(envelope.body["ownQuantity"], .string(review.quantity)); XCTAssertNil(envelope.body["price"]); XCTAssertNil(envelope.body["sourceImage"])
        XCTAssertEqual(Set(envelope.body.keys), ["originalItem", "ownQuantity", "clientRequestId", "authoredAt", "route"])
        XCTAssertEqual(fixture.privateReads, 0)
    }
    func testContributorPickupActionsFollowVerifiedMealGrantAndExpireWithThePickup() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let household = try await model(fixture, queue: queue)
        XCTAssertEqual(household.contributorPickupTask, .requestOnly)
        XCTAssertFalse(household.canReviewHouseholdRequests)

        fixture.allowsMealProposals = true
        await household.refresh()
        let first = try XCTUnwrap(household.sharedMealChangeScope)
        XCTAssertEqual(household.contributorPickupTask, .canProposeMeals(first))
        XCTAssertFalse(household.canReviewHouseholdRequests)

        fixture.shop = UUID().uuidString.lowercased()
        await household.refresh()
        let second = try XCTUnwrap(household.sharedMealChangeScope)
        XCTAssertNotEqual(first.shopID, second.shopID)
        XCTAssertNotEqual(household.contributorPickupTask, .canProposeMeals(first))
        XCTAssertEqual(household.contributorPickupTask, .canProposeMeals(second))

        fixture.allowsMealProposals = false
        await household.refresh()
        XCTAssertEqual(household.contributorPickupTask, .requestOnly)
        fixture.nextShopOnly = true
        await household.refresh()
        XCTAssertNil(household.contributorPickupTask)
        household.lock()
        XCTAssertNil(household.contributorPickupTask)
        XCTAssertTrue(fixture.commands.isEmpty)
    }

    func testMealGrantChangesPreserveUnsentWordsButInvalidateEveryRequestReview() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let household = try await model(fixture, queue: queue)
        household.item = "Unsweetened oat milk"
        household.quantity = "2 cartons"
        let original = try ContributorRequestReview.typed(scope: XCTUnwrap(household.contributorRequestScope))
        fixture.allowsMealProposals = true
        await household.refresh()
        XCTAssertEqual(household.item, "Unsweetened oat milk")
        XCTAssertEqual(household.quantity, "2 cartons")
        let plannerReview = try ContributorRequestReview.typed(scope: XCTUnwrap(household.contributorRequestScope))
        fixture.allowsMealProposals = false
        await household.refresh()
        XCTAssertEqual(household.item, "Unsweetened oat milk")
        XCTAssertEqual(household.quantity, "2 cartons")
        await household.sendRequest(reviewed: original, approved: true)
        await household.sendRequest(reviewed: plannerReview, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        let current = try ContributorRequestReview.typed(scope: XCTUnwrap(household.contributorRequestScope))
        await household.sendRequest(reviewed: current, approved: true)
        XCTAssertEqual(fixture.commands.count, 1)
    }

    func testLosingOwnRequestAuthorityClearsAdultPickupDraftAndCannotSubmitOldReview() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let household = try await model(fixture, queue: queue)
        household.item = "Unsweetened oat milk"
        household.quantity = "2 cartons"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(household.contributorRequestScope))
        fixture.allowsOwnRequests = false
        await household.refresh()
        XCTAssertEqual(household.item, "")
        XCTAssertEqual(household.quantity, "")
        XCTAssertNil(household.contributorRequestScope)
        XCTAssertNil(household.contributorPickupTask)
        await household.sendRequest(reviewed: review, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
    }

    func testPickupFreezePreservesTextAndRequiresReviewOfTheNextShop() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        model.item = "Tortillas"
        let original = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        XCTAssertFalse(original.scope.nextShop)
        fixture.nextShopOnly = true
        await model.refresh()
        XCTAssertTrue(model.requestRequiresNextShop)
        await model.sendRequest(reviewed: original, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        XCTAssertEqual(model.item, "Tortillas")
        let current = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        XCTAssertTrue(current.scope.nextShop)
        await model.sendRequest(reviewed: current, approved: true)
        XCTAssertEqual(fixture.commands.count, 1)
        XCTAssertEqual(model.requests.first?.route, "next")
        guard case .received(let receipt) = model.delivery else { return XCTFail("Missing receipt") }
        XCTAssertEqual(receipt.contributorDeliveryLabel, ht("Received for the next shop."))
    }
    func testSelectingSharedShopOnlySucceedsForAConfirmedDestination() async throws {
        let fixture = ContributorCaptureFixture(), queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        fixture.canSelectShop = true
        let model = try await model(fixture, queue: queue)
        let selected = try XCTUnwrap(UUID(uuidString: fixture.shop))
        let confirmed = await model.selectShop(selected)
        XCTAssertTrue(confirmed)
        XCTAssertEqual(model.projection?.shopId.flatMap(UUID.init(uuidString:)), selected)

        // Simulate the server withdrawing access between the choice and its bootstrap.
        fixture.enrollmentRevoked = true
        let failed = await model.selectShop(nil)
        XCTAssertFalse(failed)
        XCTAssertNil(model.projection)
    }
    func testChildChoosesAnOwnRequestPickupWithoutSelectingTheHouseholdShop() async throws {
        let fixture = ContributorCaptureFixture(), queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let first = try XCTUnwrap(UUID(uuidString: fixture.shop)), second = UUID()
        fixture.childPickups = [first, second]
        let model = try await model(fixture, queue: queue, child: true)
        XCTAssertTrue(model.requiresRequestPickupChoice)
        XCTAssertNil(model.projection?.shopId)
        XCTAssertNil(model.contributorRequestScope)
        let changedSharedShop = await model.selectShop(second)
        XCTAssertFalse(changedSharedShop)
        model.selectRequestPickup(UUID())
        XCTAssertNil(model.selectedRequestPickupID)
        model.item = "Rice"
        model.selectRequestPickup(first)
        let stale = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        model.selectRequestPickup(second)
        model.selectRequestPickup(first)
        await model.sendRequest(reviewed: stale, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        model.selectRequestPickup(second)
        XCTAssertTrue(model.requestRequiresNextShop)
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        await model.sendRequest(reviewed: review, approved: true)
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: XCTUnwrap(fixture.commands.first))
        XCTAssertEqual(envelope.shopId, second.uuidString.lowercased())
        XCTAssertEqual(envelope.body["route"], .string("next"))
        XCTAssertNil(model.projection?.shopId)
        XCTAssertNil(model.shopperInbox)
        XCTAssertNil(model.sharedShop)
        XCTAssertEqual(fixture.privateReads, 0)
        fixture.childPickups = [first, UUID()]
        await model.refresh()
        XCTAssertNil(model.selectedRequestPickupID)
        XCTAssertNil(model.contributorRequestScope)
        model.edit(try XCTUnwrap(model.requests.first))
        XCTAssertEqual(model.contributorRequestScope?.targetShopID, second.uuidString.lowercased())
        model.lock()
        XCTAssertTrue(model.requestPickups.isEmpty)
    }
    func testRefreshingPreservesAnOpenPickupSelectedOnALaterPage() async throws {
        let fixture = ContributorCaptureFixture(), queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let first = UUID(), chosen = UUID(), last = UUID()
        fixture.childPickups = [first, chosen, last]
        fixture.childPickupPageSize = 1
        let model = try await model(fixture, queue: queue, child: true)
        await model.loadMoreRequestPickups()
        model.selectRequestPickup(chosen)
        model.item = "Rice"
        let reviewed = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))

        await model.refresh()
        XCTAssertEqual(model.selectedRequestPickupID, chosen)
        XCTAssertEqual(model.contributorRequestScope, reviewed.scope)
        XCTAssertEqual(model.nextRequestPickupCursor, chosen)
        XCTAssertEqual(model.requestPickups.map(\.id), [first, chosen])
        XCTAssertTrue(model.requestRequiresNextShop)

        fixture.childPickups = [first, last]
        await model.refresh()
        XCTAssertNil(model.selectedRequestPickupID)
        XCTAssertEqual(model.item, "Rice")
        await model.sendRequest(reviewed: reviewed, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
    }
    func testChildKeepsUnsentWordingWhenOnlyOnePickupRemains() async throws {
        let fixture = ContributorCaptureFixture(), queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let remaining = UUID(), closed = UUID()
        fixture.childPickups = [remaining, closed]
        let model = try await model(fixture, queue: queue, child: true)
        model.selectRequestPickup(closed)
        model.item = "Black beans"
        model.quantity = "2 cans"
        let former = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        fixture.childPickups = [remaining]
        await model.refresh()
        XCTAssertEqual(model.item, "Black beans")
        XCTAssertEqual(model.quantity, "2 cans")
        await model.sendRequest(reviewed: former, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        let reviewed = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        XCTAssertEqual(reviewed.scope.targetShopID, remaining.uuidString.lowercased())
        await model.sendRequest(reviewed: reviewed, approved: true)
        XCTAssertEqual(fixture.commands.count, 1)
    }
    func testChildRecoversAnExactReceiptAfterItsChosenPickupDisappears() async throws {
        let fixture = ContributorCaptureFixture(), queue = location(), vault = ContributorCaptureVault()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let chosen = UUID()
        fixture.childPickups = [chosen, UUID()]
        let original = try await model(fixture, queue: queue, deviceVault: vault, child: true)
        original.selectRequestPickup(chosen)
        original.item = "Beans"
        fixture.loseReply = true
        await original.sendRequest()
        let sent = try XCTUnwrap(fixture.commands.first)
        fixture.childPickups = [UUID(), UUID()]
        let restored = try await model(fixture, queue: queue, deviceVault: vault, child: true)
        XCTAssertNil(restored.selectedRequestPickupID)
        guard case .waiting = restored.delivery else { return XCTFail("Missing original retry") }
        await restored.retry()
        guard case .received = restored.delivery else { return XCTFail("Missing original receipt") }
        XCTAssertEqual(fixture.commands, [sent, sent])
        XCTAssertEqual(fixture.rows.count, 1)
    }
    func testAdultRecoversOriginalReceiptAfterTheDefaultPickupChanges() async throws {
        let fixture = ContributorCaptureFixture(), queue = location(), vault = ContributorCaptureVault()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        fixture.offersQueuePermission = true
        fixture.queueGrant = UUID()
        let original = try await model(fixture, queue: queue, deviceVault: vault)
        original.item = "Rice"
        fixture.loseReply = true
        await original.sendRequest()
        let first = try XCTUnwrap(fixture.commands.first)
        let former = fixture.shop
        fixture.shop = UUID().uuidString.lowercased()

        let otherPickup = try XCTUnwrap(UUID(uuidString: fixture.shop))
        let service = try XCTUnwrap(original.service)
        _ = try await service.selectShop(otherPickup)
        let scoped = try await model(fixture, queue: queue, deviceVault: vault)
        guard case .localDraft = scoped.delivery else { return XCTFail("An explicitly selected shop must only recover its own retry") }
        await scoped.retry()
        XCTAssertEqual(fixture.commands, [first])

        let scopedService = try XCTUnwrap(scoped.service)
        _ = try await scopedService.selectShop(nil)
        let restored = try await model(fixture, queue: queue, deviceVault: vault)
        XCTAssertEqual(restored.projection?.shopId, fixture.shop)
        guard case .waiting = restored.delivery else { return XCTFail("The original receipt must be recoverable from the overview") }
        await restored.retry()
        guard case .received(let receipt) = restored.delivery else { return XCTFail("Missing the original receipt") }
        XCTAssertEqual(receipt.request.shopId, former)
        XCTAssertEqual(fixture.commands, [first, first])
        XCTAssertEqual(fixture.rows.count, 1)
    }
    func testOversizedMultipleAndWrongDestinationStopWithoutTruncation() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        let scope = try XCTUnwrap(model.contributorRequestScope), ordinary = try captured("rice", scope: scope)
        var many = ordinary; many.lines = ordinary.lines! + ordinary.lines!
        XCTAssertThrowsError(try ContributorRequestReview.captured(many, scope: scope))
        let long = try captured(String(repeating: "x", count: 241), scope: scope)
        XCTAssertThrowsError(try ContributorRequestReview.captured(long, scope: scope))
        var wrong = try XCTUnwrap(StructuredCaptureParser.lines("rice", destination: "Other shop").first); wrong.confirmed = true
        var moved = ordinary; moved.lines = [try XCTUnwrap(wrong.reviewed(expectedDestination: "Other shop"))]
        XCTAssertThrowsError(try ContributorRequestReview.captured(moved, scope: scope))
        XCTAssertEqual(fixture.commands.count, 0)
        let unknown = try ContributorRequestReview.captured(ordinary, scope: scope)
        XCTAssertEqual(unknown.quantity, "") // Missing quantity is never an invented zero.
    }
    func testChangedDraftRouteOrBackgroundInvalidatesReviewAndCancellationIsLocal() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        model.item = "Rice"; model.quantity = "2 packs"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        model.forNextShop = true
        await model.sendRequest(reviewed: review, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        model.forNextShop = false; model.quantity = "3 packs"
        await model.sendRequest(reviewed: review, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty)
        model.quantity = "2 packs"; model.lock()
        XCTAssertNil(model.contributorRequestScope)
        await model.sendRequest(reviewed: review, approved: true)
        XCTAssertTrue(fixture.commands.isEmpty); XCTAssertTrue(fixture.rows.isEmpty)
    }
    func testSpellingScopeRequiresTheCurrentContributorReview() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        let review = try XCTUnwrap(model.contributorRequestScope)
        let english = try XCTUnwrap(model.contributorCorrectionScope(for: review, localeIdentifier: "en-US"))
        let spanish = try XCTUnwrap(model.contributorCorrectionScope(for: review, localeIdentifier: "es-US"))
        let expected = try XCTUnwrap(CaptureCorrectionScope.connected(subject: review.subject, householdID: fixture.household,
                                                                     memberID: fixture.member, localeIdentifier: "en-US"))
        XCTAssertEqual(english, expected)
        XCTAssertEqual(english.profileID, spanish.profileID)
        XCTAssertNotEqual(english, spanish)

        model.item = "A different review"
        XCTAssertNil(model.contributorCorrectionScope(for: review, localeIdentifier: "en-US"))
        let updated = try XCTUnwrap(model.contributorRequestScope)
        XCTAssertEqual(model.contributorCorrectionScope(for: updated, localeIdentifier: "en-US"), english)
        model.lock()
        XCTAssertNil(model.contributorCorrectionScope(for: updated, localeIdentifier: "en-US"))
    }
    func testAcceptedAccountDeletionRetriesSpellingCleanupAfterSignOut() async throws {
        let queue = location(), directory = queue.deletingLastPathComponent().appendingPathComponent("Spellings")
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let store = CaptureCorrectionStore(directory: directory)
        let model = try await model(ContributorCaptureFixture(), queue: queue, captureCorrections: store)
        let review = try XCTUnwrap(model.contributorRequestScope)
        let spelling = try XCTUnwrap(model.contributorCorrectionScope(for: review, localeIdentifier: "en-US"))
        try await store.setEnabled(true, scope: spelling)
        let connected = directory.appendingPathComponent("Connected"), parked = directory.appendingPathComponent("Parked")
        try FileManager.default.moveItem(at: connected, to: parked)
        try Data().write(to: connected)

        await model.deletionAccepted(subject: review.subject)
        XCTAssertNil(model.identity)
        XCTAssertTrue(model.pendingSpellingCleanup.contains(review.subject))
        try FileManager.default.removeItem(at: connected)
        try FileManager.default.moveItem(at: parked, to: connected)
        await model.retryDeletedAccountSpellingCleanup(subject: review.subject)
        XCTAssertFalse(model.pendingSpellingCleanup.contains(review.subject))
        let removed = try await store.load(spelling)
        XCTAssertFalse(removed.enabled)
    }
    func testLostReplyRestartUsesExactProtectedRequestAndNeverChangesBasket() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), device = ContributorCaptureVault()
        let first = try await model(fixture, queue: queue, deviceVault: device)
        let scope = try XCTUnwrap(first.contributorRequestScope)
        let review = try ContributorRequestReview.captured(captured("2 packs of 8 wraps for lunch", scope: scope), scope: scope)
        fixture.loseReply = true
        await first.sendRequest(reviewed: review, approved: true)
        XCTAssertEqual(fixture.rows.count, 1)
        guard case .waiting = first.delivery else { return XCTFail("Ambiguous send must retain the same retry") }
        let bytes = try XCTUnwrap(fixture.commands.first)
        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        guard case .waiting = reopened.delivery else { return XCTFail("Restart must restore the original device-bound pending request") }
        reopened.item = "Do not silently replace the pending request"
        await reopened.retry()
        XCTAssertEqual(fixture.rows.count, 1); XCTAssertEqual(fixture.commands, [bytes, bytes])
        guard case .received = reopened.delivery else { return XCTFail("Exact retry should recover the first receipt") }
        XCTAssertEqual(reopened.requests.first?.originalItem, review.item)
        XCTAssertEqual(reopened.item, "Do not silently replace the pending request")
        XCTAssertEqual(fixture.privateReads, 0)
    }
    func testCachedRequestAndQueuedEditKeepTheirReadTimeUntilExactRetryConfirmsCurrentRevision() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), device = ContributorCaptureVault()
        let firstRead = "2026-01-02T03:04:05.000Z", laterRead = "2026-01-03T04:05:06.000Z"
        fixture.asOf = firstRead
        fixture.offersQueuePermission = true
        fixture.queueGrant = UUID()
        let first = try await model(fixture, queue: queue, deviceVault: device)
        XCTAssertEqual(first.requestReadTimes.emptyPage, firstRead)
        first.item = "Beans"
        await first.sendRequest()
        let received = try XCTUnwrap(first.requests.first)
        XCTAssertEqual(first.requestReadTimes.rows[received.id], firstRead)
        first.edit(received)
        first.item = "Pinto beans"
        fixture.loseReply = true
        await first.sendRequest()
        guard case .waiting = first.delivery else { return XCTFail("Expected an unresolved delivery") }
        XCTAssertEqual(first.requests.first?.originalItem, "Beans")
        XCTAssertEqual(first.pendingCorrection(for: received), "Pinto beans")
        XCTAssertEqual(first.requestReadTimes.rows[received.id], firstRead)
        let command = try XCTUnwrap(fixture.commands.last)
        fixture.rows[0]["status"] = "deferred"
        fixture.rows[0]["revision"] = 3
        fixture.rows[0]["ownActionAllowed"] = false
        fixture.asOf = laterRead
        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        await reopened.retry()
        XCTAssertEqual(fixture.commands.last, command)
        guard case .received(let receipt) = reopened.delivery else { return XCTFail("Missing the original receipt") }
        XCTAssertEqual(receipt.request.revision, 2)
        XCTAssertEqual(reopened.requests.first?.status, "deferred")
        XCTAssertEqual(reopened.requests.first?.revision, 3)
        XCTAssertNil(reopened.pendingCorrection(for: received))
        XCTAssertEqual(reopened.requestReadTimes.rows[received.id], laterRead)
    }

    func testRetryingQueuedSendPreservesLaterTypingAndClearsAnUnchangedDraft() async throws {
        for changeDraft in [false, true] {
            let queue = location()
            defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
            let fixture = ContributorCaptureFixture()
            fixture.offersQueuePermission = true
            fixture.queueGrant = UUID()
            let model = try await model(fixture, queue: queue)
            model.item = "Rice"
            model.quantity = "2 bags"
            fixture.windowFailure = .offline
            await model.sendRequest()
            guard case .waiting = model.delivery else { return XCTFail("Expected the request in the outbox") }

            if changeDraft {
                model.item = "Coffee"
                model.quantity = "1 bag"
                model.forNextShop = true
            }
            fixture.windowFailure = nil
            await model.retry()
            guard case .received(let receipt) = model.delivery else { return XCTFail("Missing the original receipt") }
            XCTAssertEqual(receipt.request.originalItem, "Rice")
            XCTAssertEqual(receipt.request.ownQuantity, "2 bags")
            XCTAssertEqual(fixture.commands.count, 1)
            XCTAssertEqual(model.draftDelivery, changeDraft ? .localDraft : .received(receipt))
            XCTAssertEqual(model.item, changeDraft ? "Coffee" : "")
            XCTAssertEqual(model.quantity, changeDraft ? "1 bag" : "")
            XCTAssertEqual(model.forNextShop, changeDraft)
        }
    }

    func testAnotherDraftCannotReuseAnEarlierReceiptForReviewOrFocus() async throws {
        for child in [false, true] {
            let queue = location()
            let directory = queue.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let fixture = ContributorCaptureFixture()
            if child { fixture.childPickups = [try XCTUnwrap(UUID(uuidString: fixture.shop))] }
            let model = try await model(fixture, queue: queue, child: child)
            model.item = "Rice"
            await model.sendRequest()
            let firstID = try XCTUnwrap(model.delivery.requestResultID)
            XCTAssertTrue(model.draftDelivery.hasNewRequestResult(since: nil))
            XCTAssertFalse(model.draftDelivery.hasNewRequestResult(since: firstID))

            model.item = "Coffee"
            XCTAssertEqual(model.draftDelivery, .localDraft)
            let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
            await model.sendRequest(reviewed: review, approved: false)
            XCTAssertEqual(fixture.commands.count, 1)
            XCTAssertFalse(model.draftDelivery.hasNewRequestResult(since: firstID))

            fixture.windowFailure = .offline
            await model.sendRequest(reviewed: review, approved: true)
            XCTAssertEqual(fixture.commands.count, 1)
            XCTAssertEqual(model.item, "Coffee")
            XCTAssertEqual(model.draftDelivery, .localDraft)
            XCTAssertFalse(model.delivery.hasNewRequestResult(since: firstID))

            fixture.windowFailure = nil
            await model.sendRequest(reviewed: review, approved: true)
            XCTAssertEqual(fixture.commands.count, 2)
            guard case .received(let receipt) = model.draftDelivery else { return XCTFail("Expected a new receipt") }
            XCTAssertEqual(receipt.request.originalItem, "Coffee")
            XCTAssertTrue(model.draftDelivery.hasNewRequestResult(since: firstID))
        }
    }

    func testOfflineBeforeSendQueuesExactRequestUntilAnAuthorizedRetryAfterRestart() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), device = ContributorCaptureVault()
        fixture.offersQueuePermission = true
        fixture.queueGrant = UUID()
        let first = try await model(fixture, queue: queue, deviceVault: device)
        first.item = "Rice"; first.quantity = "2 bags"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(first.contributorRequestScope))
        fixture.windowFailure = .offline
        await first.sendRequest(reviewed: review, approved: true)
        guard case .waiting = first.delivery else { return XCTFail("A reviewed offline request must wait in the local outbox") }
        XCTAssertTrue(fixture.commands.isEmpty)
        XCTAssertTrue(first.requests.isEmpty)
        let outbox = OperationOutbox(url: queue)
        let operations = try await outbox.operations()
        let pending = try XCTUnwrap(operations.first)
        XCTAssertEqual(operations.count, 1)
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: pending.bytes)
        XCTAssertEqual(envelope.replayWindow, fixture.windowID)
        XCTAssertEqual(envelope.body["originalItem"], .string("Rice"))
        XCTAssertEqual(envelope.body["ownQuantity"], .string("2 bags"))

        fixture.windowFailure = nil
        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        guard case .waiting = reopened.delivery else { return XCTFail("Authorized restart must recover the pending request") }
        XCTAssertTrue(fixture.commands.isEmpty)
        await reopened.retry()
        XCTAssertEqual(fixture.commands, [pending.bytes])
        XCTAssertEqual(reopened.requests.first?.originalItem, "Rice")
        let remaining = try await outbox.operations()
        XCTAssertTrue(remaining.isEmpty)
    }
    func testDeviceOptInRequiredAndRotatedPermissionClearsOfflineIntentWithoutSubmitting() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        fixture.offersQueuePermission = true
        let model = try await model(fixture, queue: queue)
        model.item = "Rice"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        fixture.windowFailure = .offline
        await model.sendRequest(reviewed: review, approved: true)
        let outbox = OperationOutbox(url: queue)
        let denied = try await outbox.operations()
        XCTAssertTrue(denied.isEmpty)
        XCTAssertTrue(fixture.commands.isEmpty)

        fixture.windowFailure = nil
        fixture.queueGrant = UUID()
        await model.refresh()
        fixture.windowFailure = .offline
        await model.sendRequest(reviewed: review, approved: true)
        let waiting = try await outbox.operations()
        XCTAssertEqual(waiting.count, 1)
        XCTAssertEqual(waiting.first?.requestQueueGrant, fixture.queueGrant)
        fixture.windowFailure = nil
        fixture.queueGrant = UUID()
        await model.retry()
        let afterRotation = try await outbox.operations()
        XCTAssertTrue(afterRotation.isEmpty)
        XCTAssertEqual(model.delivery, .localDraft)
        XCTAssertEqual(fixture.commands, waiting.map(\.bytes)); XCTAssertTrue(fixture.rows.isEmpty)
        XCTAssertEqual(fixture.attemptedGrants, waiting.map(\.requestQueueGrant))
    }

    func testOnlineWindowThenDisconnectedPostIsBoundAndRemovedByExplicitOptOut() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), grant = UUID()
        fixture.offersQueuePermission = true; fixture.queueGrant = grant
        let model = try await model(fixture, queue: queue)
        let outbox = OperationOutbox(url: queue)
        model.item = "Rice"; fixture.dropBeforeCommit = true
        await model.sendRequest()
        let saved = try await outbox.operations()
        XCTAssertEqual(saved.count, 1); XCTAssertEqual(saved.first?.requestQueueGrant, grant)
        XCTAssertEqual(fixture.attemptedGrants, [grant]); XCTAssertTrue(fixture.rows.isEmpty)
        await model.setRequestQueuePermission(false)
        await model.setRequestQueuePermission(true)
        XCTAssertNotEqual(fixture.queueGrant, grant)
        let remaining = try await outbox.operations()
        XCTAssertTrue(remaining.isEmpty); XCTAssertEqual(model.delivery, .localDraft)
        await model.retry()
        XCTAssertEqual(fixture.attemptedGrants.count, 1); XCTAssertTrue(fixture.rows.isEmpty)
    }

    func testWithdrawingOneRequestPreservesAnUnrelatedDraft() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let model = try await model(fixture, queue: queue)
        model.item = "Cereal"
        await model.sendRequest()
        let cereal = try XCTUnwrap(model.requests.first)

        model.item = "Rice"
        model.quantity = "2 bags"
        model.forNextShop = true
        await model.withdraw(cereal)
        XCTAssertEqual(model.requests.first?.status, "withdrawn")
        XCTAssertEqual(model.item, "Rice")
        XCTAssertEqual(model.quantity, "2 bags")
        XCTAssertTrue(model.forNextShop)
        XCTAssertEqual(fixture.commands.count, 2)
    }

    func testWithdrawingTheRequestBeingEditedClosesItsDraft() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let model = try await model(fixture, queue: queue)
        model.item = "Rice"
        await model.sendRequest()
        let rice = try XCTUnwrap(model.requests.first)
        model.edit(rice)
        model.quantity = "2 bags"

        await model.withdraw(rice)
        XCTAssertEqual(model.requests.first?.status, "withdrawn")
        XCTAssertNil(model.editing)
        XCTAssertEqual(model.item, "")
        XCTAssertEqual(model.quantity, "")
    }

    func testRotatedGrantFencesOnlineWithdrawalAfterDisconnectedPost() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), grant = UUID(), device = ContributorCaptureVault()
        fixture.offersQueuePermission = true; fixture.queueGrant = grant
        let model = try await model(fixture, queue: queue, deviceVault: device)
        model.item = "Apples"; await model.sendRequest()
        let received = try XCTUnwrap(model.requests.first)
        fixture.dropBeforeCommit = true
        await model.withdraw(received)
        let saved = try await OperationOutbox(url: queue).operations()
        XCTAssertEqual(saved.count, 1); XCTAssertEqual(saved.first?.requestQueueGrant, grant)
        XCTAssertEqual(fixture.attemptedGrants, [grant, grant])
        fixture.queueGrant = UUID()
        let reopened = try await self.model(fixture, queue: queue, deviceVault: device)
        await reopened.retry()
        let remaining = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(remaining.isEmpty); XCTAssertEqual(fixture.attemptedGrants.count, 2)
        XCTAssertEqual(fixture.rows.first?["status"] as? String, "pending")
    }

    func testExpiredGrantDoesNotWriteGenerationFreeOnlineRetries() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        fixture.offersQueuePermission = true; fixture.queueGrant = UUID()
        fixture.queueExpiry = "2000-01-01T00:00:00.000Z"
        let model = try await model(fixture, queue: queue)
        fixture.dropBeforeCommit = true; model.item = "Beans"
        await model.sendRequest()
        let saved = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(saved.isEmpty); XCTAssertTrue(fixture.rows.isEmpty)
    }

    func testCommittedOnlineSendCanRecoverBoundReceiptAfterRemoteGrantRevocation() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), grant = UUID(), device = ContributorCaptureVault()
        fixture.offersQueuePermission = true; fixture.queueGrant = grant
        let first = try await model(fixture, queue: queue, deviceVault: device)
        fixture.loseReply = true; first.item = "Carrots"
        await first.sendRequest()
        let saved = try await OperationOutbox(url: queue).operations()
        let original = try XCTUnwrap(saved.first)
        XCTAssertEqual(original.requestQueueGrant, grant)
        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        fixture.queueGrant = nil
        await reopened.retry()
        guard case .received = reopened.delivery else { return XCTFail("Exact committed receipt should remain recoverable") }
        XCTAssertEqual(fixture.commands, [original.bytes, original.bytes])
        XCTAssertEqual(fixture.attemptedGrants, [grant, grant]); XCTAssertEqual(fixture.rows.count, 1)
        let remaining = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testOnlineWithoutOptInCanSendAndReconcileReceivedRequestAfterRestart() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), device = ContributorCaptureVault()
        fixture.offersQueuePermission = true
        let first = try await model(fixture, queue: queue, deviceVault: device)
        fixture.loseReply = true; first.item = "Rice"
        await first.sendRequest()
        let saved = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(saved.isEmpty); XCTAssertEqual(fixture.attemptedGrants, [nil])
        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        XCTAssertEqual(reopened.requests.map(\.originalItem), ["Rice"])
        await reopened.retry()
        XCTAssertEqual(fixture.commands.count, 1)
    }

    func testShopperDeferralDuringContributorEditRequiresNewLinkedReview() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let model = try await model(fixture, queue: queue)
        model.item = "Cereal"; model.quantity = "1 box"
        await model.sendRequest()
        let original = try XCTUnwrap(model.requests.first)
        model.edit(original)
        model.quantity = "2 boxes"
        let stale = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))

        fixture.rows[0]["status"] = "deferred"
        fixture.rows[0]["route"] = "next"
        fixture.rows[0]["revision"] = 2
        fixture.rows[0]["ownActionAllowed"] = false
        await model.refresh()
        await model.withdraw(original)
        XCTAssertEqual(fixture.commands.count, 1)
        XCTAssertNil(model.editing)
        XCTAssertEqual(model.followingUp?.requestId, original.requestId)
        XCTAssertEqual(model.quantity, "2 boxes")
        XCTAssertTrue(model.forNextShop)
        await model.sendRequest(reviewed: stale, approved: true)
        XCTAssertEqual(fixture.commands.count, 1)
        guard model.followingUp != nil else { return }

        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        await model.sendRequest(reviewed: review, approved: true)
        let sent = try JSONDecoder().decode(CommandEnvelope.self, from: XCTUnwrap(fixture.commands.last))
        XCTAssertEqual(fixture.commands.count, 2)
        XCTAssertEqual(sent.kind, "request.send")
        XCTAssertEqual(sent.shopId, original.shopId)
        XCTAssertEqual(sent.body["followupTo"], .string(original.requestId))
        XCTAssertEqual(sent.body["route"], .string("next"))
        XCTAssertEqual(sent.body["ownQuantity"], .string("2 boxes"))
        XCTAssertEqual(fixture.rows.first?["ownQuantity"] as? String, "1 box")
        XCTAssertEqual(fixture.rows.first?["status"] as? String, "deferred")
    }

    func testRejectedEditReopensFromItsOriginalBytesOnlyAfterAnAuthorizedRead() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let model = try await model(fixture, queue: queue)
        model.item = "Cereal"; model.quantity = "1 box"
        await model.sendRequest()
        let original = try XCTUnwrap(model.requests.first)
        model.edit(original)
        model.quantity = "2 boxes"
        fixture.rows[0]["revision"] = 2
        fixture.rows[0]["route"] = "next"
        fixture.rows[0]["status"] = "deferred"
        fixture.rows[0]["ownActionAllowed"] = false
        await model.sendRequest()
        XCTAssertTrue(model.canReviewRejectedCorrection)
        fixture.failRequestRead = true
        await model.reviewRejectedCorrection()
        XCTAssertTrue(model.canReviewRejectedCorrection)
        XCTAssertNil(model.followingUp)
        fixture.failRequestRead = false
        await model.reviewRejectedCorrection()
        XCTAssertFalse(model.canReviewRejectedCorrection)
        XCTAssertEqual(model.delivery, .localDraft)
        XCTAssertEqual(model.followingUp?.requestId, original.requestId)
        XCTAssertEqual(model.quantity, "2 boxes")
        XCTAssertEqual(model.requests.first?.status, "deferred")
        XCTAssertTrue(model.forNextShop)
        XCTAssertEqual(fixture.commands.count, 2)
        let reviewed = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        await model.sendRequest(reviewed: reviewed, approved: true)
        let followup = try JSONDecoder().decode(CommandEnvelope.self, from: XCTUnwrap(fixture.commands.last))
        XCTAssertEqual(followup.body["followupTo"], .string(original.requestId))
        XCTAssertEqual(followup.body["route"], .string("next"))
        XCTAssertEqual(fixture.commands.count, 3)
    }

    func testRecoveringRejectedCorrectionProtectsNewerTyping() async throws {
        let queue = location()
        defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        let model = try await model(fixture, queue: queue)
        model.item = "Cereal"
        await model.sendRequest()
        let original = try XCTUnwrap(model.requests.first)
        model.edit(original)
        model.quantity = "2 boxes"
        fixture.rows[0]["revision"] = 2
        fixture.rows[0]["status"] = "deferred"
        fixture.rows[0]["ownActionAllowed"] = false
        await model.sendRequest()

        model.item = "Rice"
        model.quantity = "3 bags"
        await model.reviewRejectedCorrection()
        XCTAssertEqual(model.item, "Rice")
        XCTAssertEqual(model.quantity, "3 bags")
        XCTAssertTrue(model.canReviewRejectedCorrection)
        XCTAssertEqual(fixture.commands.count, 2)

        let earlier = try XCTUnwrap(model.correctionReplacingDraft)
        model.quantity = "4 bags"
        await model.reviewRejectedCorrection(replacing: earlier)
        XCTAssertEqual(model.quantity, "4 bags")
        XCTAssertTrue(model.canReviewRejectedCorrection)

        let replacement = try XCTUnwrap(model.correctionReplacingDraft)
        fixture.failRequestRead = true
        await model.reviewRejectedCorrection(replacing: replacement)
        XCTAssertEqual(model.quantity, "4 bags")
        XCTAssertTrue(model.canReviewRejectedCorrection)

        fixture.failRequestRead = false
        await model.reviewRejectedCorrection(replacing: replacement)
        XCTAssertEqual(model.item, "Cereal")
        XCTAssertEqual(model.quantity, "2 boxes")
        XCTAssertEqual(model.followingUp?.requestId, original.requestId)
        XCTAssertNil(model.correctionReplacingDraft)
        XCTAssertEqual(fixture.commands.count, 2)
    }

    func testOnlineEditWithDroppedPostClearsOnExpiryEvenWhenGrantIDIsUnchanged() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), grant = UUID()
        fixture.offersQueuePermission = true; fixture.queueGrant = grant
        let model = try await model(fixture, queue: queue)
        model.item = "Apples"; await model.sendRequest()
        model.edit(try XCTUnwrap(model.requests.first))
        model.item = "Pears"; fixture.dropBeforeCommit = true
        await model.sendRequest()
        let outbox = OperationOutbox(url: queue)
        let stored = try await outbox.operations()
        let edit = try XCTUnwrap(stored.first)
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: edit.bytes)
        XCTAssertEqual(envelope.kind, "request.edit"); XCTAssertEqual(edit.requestQueueGrant, grant)
        fixture.queueExpiry = "2000-01-01T00:00:00.000Z"
        await model.refresh(); await model.retry()
        let remaining = try await outbox.operations()
        XCTAssertTrue(remaining.isEmpty); XCTAssertEqual(fixture.attemptedGrants, [grant, grant])
        XCTAssertEqual(model.requests.first?.originalItem, "Apples")
    }

    func testOfflineWithoutUsableWindowAndExplicitDenialNeverQueue() async throws {
        for failure in [ContributorCaptureFixture.WindowFailure.offline, .revoked] {
            let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
            let fixture = ContributorCaptureFixture()
            if failure == .offline { fixture.windowExpiry = "2000-01-01T00:00:00.000Z" }
            let model = try await model(fixture, queue: queue)
            model.item = "Rice"
            let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
            fixture.windowFailure = failure
            await model.sendRequest(reviewed: review, approved: true)
            XCTAssertTrue(fixture.commands.isEmpty)
            let operations = try await OperationOutbox(url: queue).operations()
            XCTAssertTrue(operations.isEmpty)
            if failure == .revoked { XCTAssertNil(model.projection) }
            else { XCTAssertEqual(model.item, "Rice") }
        }
    }
    func testRevokedEnrollmentClearsAnOfflineRequestBeforeSending() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture()
        fixture.offersQueuePermission = true; fixture.queueGrant = UUID()
        let model = try await model(fixture, queue: queue)
        model.item = "Rice"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        fixture.windowFailure = .offline
        await model.sendRequest(reviewed: review, approved: true)
        guard case .waiting = model.delivery else { return XCTFail("The offline review must be queued first") }

        fixture.windowFailure = nil
        fixture.enrollmentRevoked = true
        await model.retry()
        XCTAssertEqual(model.delivery, .accessEnded)
        XCTAssertNil(model.projection)
        XCTAssertTrue(fixture.commands.isEmpty)
        let remaining = try await OperationOutbox(url: queue).operations()
        XCTAssertTrue(remaining.isEmpty)
    }
    func testRevokedEnrollmentAfterLostReplyAndRestartClearsRetryAndHidesAcceptedRequest() async throws {
        let queue = location(), directory = queue.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let pickup = PickupModel(databaseURL: pickupURL)
        let shopID = UUID()
        let context = CheckoutContext(storeID: "Local store", branchID: "Main", mode: .pickup, slot: "5 PM",
                                      commitmentsID: shopID, observedAt: Date(), source: "Private basket")
        let line = BasketLine(id: UUID(), name: "Private basket item",
                              quantity: Quantity(amount: .one, unit: .count, originalLiteral: "1"), expectedCost: .exact(.zero))
        let saved = await pickup.start(from: [line], shopID: shopID, context: context)
        XCTAssertTrue(saved)
        let savedPickup = try await pickup.archiveSnapshot()
        XCTAssertEqual(savedPickup.records.map(\.id), [shopID])

        let fixture = ContributorCaptureFixture(), device = ContributorCaptureVault()
        let outbox = OperationOutbox(url: queue)
        let pending: PendingOperation
        let committedRequest: OwnRequest
        do {
            fixture.offersQueuePermission = true
        fixture.queueGrant = UUID()
        let first = try await model(fixture, queue: queue, deviceVault: device)
            let scope = try XCTUnwrap(first.contributorRequestScope)
            let review = try ContributorRequestReview.captured(captured("2 packs of 8 wraps for lunch", scope: scope), scope: scope)
            fixture.loseReply = true
            await first.sendRequest(reviewed: review, approved: true)
            XCTAssertEqual(fixture.rows.count, 1)
            XCTAssertTrue(first.requests.isEmpty)
            let operations = try await outbox.operations()
            pending = try XCTUnwrap(operations.first)
            XCTAssertEqual(operations.count, 1)
            XCTAssertEqual(first.delivery, .waiting(operationID: pending.id))
            XCTAssertEqual(fixture.commands, [pending.bytes])
            let accepted = try XCTUnwrap(fixture.rows.first)
            committedRequest = try JSONDecoder().decode(OwnRequest.self, from: JSONSerialization.data(withJSONObject: accepted))
            XCTAssertEqual(committedRequest.originalItem, review.item)
        }

        let reopened = try await model(fixture, queue: queue, deviceVault: device)
        XCTAssertEqual(reopened.delivery, .waiting(operationID: pending.id))
        XCTAssertEqual(reopened.requests, [committedRequest])

        fixture.enrollmentRevoked = true
        await reopened.retry()
        await reopened.retry()

        XCTAssertEqual(fixture.revokedBootstrapChecks, 1)
        XCTAssertEqual(reopened.delivery, .accessEnded)
        XCTAssertTrue(reopened.locked)
        XCTAssertNil(reopened.projection)
        XCTAssertNil(reopened.contributorRequestScope)
        XCTAssertTrue(reopened.requests.isEmpty)
        XCTAssertEqual(fixture.commands, [pending.bytes])
        XCTAssertEqual(fixture.privateReads, 0)
        let remaining = try await outbox.operations()
        XCTAssertTrue(remaining.isEmpty)
        let committedRows = try JSONSerialization.data(withJSONObject: fixture.rows)
        XCTAssertEqual(try JSONDecoder().decode([OwnRequest].self, from: committedRows), [committedRequest])

        let reopenedPickup = PickupModel(databaseURL: pickupURL)
        let persistedPickup = try await reopenedPickup.archiveSnapshot()
        XCTAssertEqual(persistedPickup.workspaceID, savedPickup.workspaceID)
        XCTAssertEqual(persistedPickup.records, savedPickup.records)
    }
    func testDraftMutationWhilePreparingCannotSendAnUnreviewedBody() async throws {
        let queue = location(); defer { try? FileManager.default.removeItem(at: queue.deletingLastPathComponent()) }
        let fixture = ContributorCaptureFixture(), model = try await model(fixture, queue: queue)
        model.item = "Rice"
        let review = try ContributorRequestReview.typed(scope: XCTUnwrap(model.contributorRequestScope))
        let started = expectation(description: "replay window requested")
        let gate = DispatchSemaphore(value: 0); fixture.replayStarted = started; fixture.replayGate = gate
        let sending = Task { await model.sendRequest(reviewed: review, approved: true) }
        await fulfillment(of: [started], timeout: 3)
        model.item = "Changed after review"; gate.signal(); await sending.value
        XCTAssertTrue(fixture.commands.isEmpty)
    }
    func testImmediateInactiveContributorEntrySurvivesBindingThenClearsOnLock() async throws {
        let queue = location(), directory = queue.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = ContributorCaptureFixture(), household = try await model(fixture, queue: queue)
        let suite = "ContributorSurface." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults); access.protect()
        let bundleURL = directory.appendingPathComponent("Surface.bundle")
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":"invalid.fixture.surface", SurfaceInfo.schemeKey:"roominthecart-fixture"], format: .xml, options: 0)
            .write(to: bundleURL.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("unopened-ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("unopened-pickup.sqlite"))
        let surfaces = DeviceSurfacesComposition(directory: directory.appendingPathComponent("surfaces"), bundle: bundle, launchArguments: ["--ui-testing"])
        let codec = try SurfaceURLCodec(scheme: "roominthecart-fixture")
        surfaces.handle(url: codec.url(handle: nil))
        XCTAssertNil(surfaces.destination)
        surfaces.bind(ledger: ledger, pickup: pickup, household: household, access: access, sceneActive: false)
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<100 {
            if case .ownRequest = surfaces.destination { break }
            await Task.yield()
        }
        guard case .ownRequest = surfaces.destination else { return XCTFail("Generic capture must open only the live contributor's own request") }
        household.lock(); await surfaces.sourceDidChange()
        XCTAssertNil(surfaces.destination, "Authority loss must clear even a valid contributor destination")
        surfaces.handle(url: codec.url(handle: .random()))
        guard case .unavailable = surfaces.destination else { return XCTFail("An opaque adult handle cannot grant contributor access") }
        XCTAssertFalse(access.unlocked); XCTAssertFalse(ledger.ready); XCTAssertFalse(pickup.ready)
        XCTAssertFalse(surfaces.privateAuthorized); XCTAssertEqual(fixture.privateReads, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-ledger.sqlite").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-pickup.sqlite").path))
    }
    func testInactiveContributorGenericEntrySurvivesSettledReconciliation() async throws {
        let queue = location(), directory = queue.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = ContributorCaptureFixture(), household = try await model(fixture, queue: queue)
        let suite = "ContributorSurface." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults); access.protect()
        let bundleURL = directory.appendingPathComponent("Surface.bundle")
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":"invalid.fixture.surface", SurfaceInfo.schemeKey:"roominthecart-fixture"], format: .xml, options: 0)
            .write(to: bundleURL.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("unopened-ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("unopened-pickup.sqlite"))
        let surfaces = DeviceSurfacesComposition(directory: directory.appendingPathComponent("surfaces"), bundle: bundle, launchArguments: ["--ui-testing"])
        surfaces.bind(ledger: ledger, pickup: pickup, household: household, access: access, sceneActive: false)
        // Match root startup: initial binding reconciliation precedes URL receipt.
        try await Task.sleep(for: .milliseconds(50))
        let codec = try SurfaceURLCodec(scheme: "roominthecart-fixture")
        surfaces.handle(url: codec.url(handle: nil))
        try await Task.sleep(for: .milliseconds(100))
        for _ in 0..<100 {
            if case .ownRequest = surfaces.destination { break }
            await Task.yield()
        }
        guard case .ownRequest = surfaces.destination else { return XCTFail("Generic capture must open only the live contributor's own request") }
        surfaces.handle(url: codec.url(handle: .random()))
        guard case .unavailable = surfaces.destination else { return XCTFail("An opaque adult handle cannot grant contributor access") }
        XCTAssertFalse(access.unlocked); XCTAssertFalse(ledger.ready); XCTAssertFalse(pickup.ready)
        XCTAssertFalse(surfaces.privateAuthorized); XCTAssertEqual(fixture.privateReads, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-ledger.sqlite").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-pickup.sqlite").path))
    }
    func testColdContributorCaptureURLDoesNotNeedAdultStoresAndRejectsPrivateHandle() async throws {
        let queue = location(), directory = queue.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = ContributorCaptureFixture(), household = try await model(fixture, queue: queue)
        let suite = "ContributorSurface." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults); access.protect()
        let bundleURL = directory.appendingPathComponent("Surface.bundle")
        try FileManager.default.createDirectory(at: bundleURL, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier":"invalid.fixture.surface", SurfaceInfo.schemeKey:"roominthecart-fixture"], format: .xml, options: 0)
            .write(to: bundleURL.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: bundleURL))
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("unopened-ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("unopened-pickup.sqlite"))
        let surfaces = DeviceSurfacesComposition(directory: directory.appendingPathComponent("surfaces"), bundle: bundle, launchArguments: ["--ui-testing"])
        surfaces.bind(ledger: ledger, pickup: pickup, household: household, access: access)
        let codec = try SurfaceURLCodec(scheme: "roominthecart-fixture")
        surfaces.handle(url: codec.url(handle: nil))
        for _ in 0..<100 {
            if case .ownRequest = surfaces.destination { break }
            await Task.yield()
        }
        guard case .ownRequest = surfaces.destination else { return XCTFail("Generic capture must open only the live contributor's own request") }
        surfaces.handle(url: codec.url(handle: .random()))
        guard case .unavailable = surfaces.destination else { return XCTFail("An opaque adult handle cannot grant contributor access") }
        XCTAssertFalse(access.unlocked); XCTAssertFalse(ledger.ready); XCTAssertFalse(pickup.ready)
        XCTAssertFalse(surfaces.privateAuthorized); XCTAssertEqual(fixture.privateReads, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-ledger.sqlite").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("unopened-pickup.sqlite").path))
    }
}

private final class ContributorCaptureFixture: @unchecked Sendable {
    enum WindowFailure { case offline, revoked }
    let household = UUID().uuidString.lowercased(), member = UUID().uuidString.lowercased()
    var shop = UUID().uuidString.lowercased()
    let windowID = UUID().uuidString.lowercased()
    var childPickupPageSize = 50
    var childPickups: [UUID]?
    let childSessionID = UUID().uuidString, childDeviceID = UUID().uuidString
    let childDeviceToken = Data(repeating: 1, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
    var windowExpiry = "2099-01-01T00:00:00.000Z", windowFailure: WindowFailure?
    var offersQueuePermission = false, queueGrant: UUID?, queueExpiry: String?
    var asOf: String?
    var failRequestRead = false
    var rejectSharedWording = false, suspendSharedPosting = false, moderationEnabled = false
    var safetyActions: [Data] = []
    var dropBeforeCommit = false, attemptedGrants: [UUID?] = []
    var enrollmentRevoked = false, revokedBootstrapChecks = 0
    var commands: [Data] = [], rows: [[String: Any]] = [], receipts: [String: [String: Any]] = [:]
    var receiptGrants: [String: UUID] = [:]
    var nextShopOnly = false
    var canSelectShop = false
    var allowsMealProposals = false
    var allowsOwnRequests = true
    var loseReply = false, privateReads = 0
    var replayStarted: XCTestExpectation?, replayGate: DispatchSemaphore?
    func respond(_ request: URLRequest) throws -> (Int, Data) {
        let path = request.url!.path
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        func response(_ value: Any, _ status: Int = 200) throws -> (Int, Data) { (status, try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) }
        if path == "/auth/v1/verify" {
            let claims = try JSONSerialization.data(withJSONObject: ["iss":"https://identity.test/auth/v1","sub":"sam","session_id":childSessionID])
            let payload = claims.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return try response(["access_token":childPickups == nil ? "sam" : "fixture." + payload + ".sig","refresh_token":"refresh","expires_in":3600,"user":["id":"sam","email_confirmed_at":"date"]])
        }
        if path == "/auth/v1/user" { return try response(["id":"sam","email_confirmed_at":"date"]) }
        if path == "/v1/me/workspaces" { return try response(["workspaces":[["householdId":household,"label":"Home","role":"contributor"]]]) }
        if path.hasSuffix("/devices") { return try response(["deviceId":"sam-device","deviceToken":"sam-device-token"],201) }
        if path.hasSuffix("/bootstrap") || path.hasSuffix("/devices/current/request-queue") {
            if path.hasSuffix("/devices/current/request-queue"), let enabled = json["enabled"] as? Bool {
                queueGrant = enabled ? (queueGrant ?? UUID()) : nil
            }
            if enrollmentRevoked {
                revokedBootstrapChecks += 1
                return try response(["error": ["code": "access_ended"]], 403)
            }
            var value: [String: Any] = ["nextShopOnly":nextShopOnly,"household":["id":household,"label":"Home"],"memberId":member,"role":"contributor","shopId":shop,"enrolled":true,"queueConsent":false,"capabilities":["own_requests"]]
            if canSelectShop { value["canSelectShop"] = true }
            var capabilities = allowsOwnRequests ? ["own_requests"] : []
            if allowsMealProposals { capabilities.append("meal_proposals") }
            value["capabilities"] = capabilities
            if moderationEnabled {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-Shared-Content-Safety"), "1")
                value["capabilities"] = ["own_requests", "shared_content_safety"]
            }
            if let childPickups {
                value["selectionRequired"] = childPickups.count > 1
                value["canSelectShop"] = false
                value["shopId"] = childPickups.count == 1 ? childPickups[0].uuidString.lowercased() as Any : NSNull()
                value.removeValue(forKey: "nextShopOnly")
            }
            if offersQueuePermission { value["canSetRequestQueue"] = true; value["capabilities"] = ["own_requests", "request_queue_permission"] }
            if let queueGrant {
                value["requestQueueGrant"] = queueGrant.uuidString
                value["requestQueueUntil"] = queueExpiry ?? windowExpiry
            }
            return try response(value)
        }
        if path.hasSuffix("/requests/pickups"), let childPickups {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Shop-ID"))
            let shops: [[String: Any]] = childPickups.enumerated().map { index, id in
                ["shopId":id.uuidString.lowercased(), "createdAt":"2026-11-03T00:00:00.000Z", "nextShopOnly":index == 1]
            }
            let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
            let start = cursor.flatMap { UUID(uuidString: $0) }.flatMap { childPickups.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            let end = min(start + childPickupPageSize, shops.count)
            return try response(["shops": Array(shops[start..<end]),
                                 "nextCursor": end < shops.count ? childPickups[end - 1].uuidString.lowercased() as Any : NSNull()])
        }
        if path.hasSuffix("/requests/mine") {
            if failRequestRead { throw URLError(.notConnectedToInternet) }
            if enrollmentRevoked {
                privateReads += 1
                return try response(["error": ["code": "access_ended"]], 403)
            }
            var page: [String: Any] = ["requests":rows,"nextCursor":NSNull()]
            page["asOf"] = asOf
            return try response(page)
        }
        if path.hasSuffix("/replay-windows") {
            replayStarted?.fulfill(); _ = replayGate?.wait(timeout: .now() + 5)
            if windowFailure == .offline { throw URLError(.notConnectedToInternet) }
            if windowFailure == .revoked { return try response(["error": ["code": "access_ended"]], 403) }
            return try response(["id":windowID,"expiresAt":windowExpiry])
        }
        if path.hasSuffix("/moderation/actions") {
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Shared-Content-Safety"), "1")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Shop-ID"))
            safetyActions.append(data)
            return try response(["receiptId":windowID, "status":"received"])
        }
        if path.hasSuffix("/commands") {
            if rejectSharedWording { return try response(["error":["code":"content_review_required"]], 422) }
            if suspendSharedPosting { return try response(["error":["code":"shared_posting_unavailable"]], 403) }
            let grant = request.value(forHTTPHeaderField: "X-Request-Queue-Grant").flatMap(UUID.init(uuidString:))
            attemptedGrants.append(grant)
            if dropBeforeCommit { dropBeforeCommit = false; throw URLError(.notConnectedToInternet) }
            if enrollmentRevoked { return try response(["error": ["code": "access_ended"]], 403) }
            let key = json["clientKey"] as! String
            commands.append(data)
            if let receipt = receipts[key] {
                guard receiptGrants[key] == grant else { return try response(["error":["code":"key_reused"]],409) }
                return try response(receipt)
            }
            if let grant, grant != queueGrant { return try response(["error":["code":"queue_permission_ended"]],409) }
            receiptGrants[key] = grant
            if json["kind"] as? String == "request.edit", let body = json["body"] as? [String: Any],
               let target = rows.first(where: { $0["requestId"] as? String == body["requestId"] as? String }),
               target["ownActionAllowed"] as? Bool == false {
                return try response(["error": ["code": "followup_required"]], 409)
            }
            if json["kind"] as? String == "request.edit",
               let body = json["body"] as? [String:Any],
               let index = rows.firstIndex(where: { $0["requestId"] as? String == body["requestId"] as? String }) {
                rows[index]["revision"] = (rows[index]["revision"] as? Int ?? 0) + 1
                rows[index]["originalItem"] = body["originalItem"]
                rows[index]["ownQuantity"] = body["ownQuantity"]
                let receipt: [String:Any] = ["operationId":key, "kind":"request.edit", "request":rows[index]]
                receipts[key] = receipt
                if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
                return try response(receipt)
            }
            if json["kind"] as? String == "request.withdraw" {
                guard let target = json["body"] as? [String:Any], let i = rows.firstIndex(where: { $0["requestId"] as? String == target["requestId"] as? String }) else { throw URLError(.badServerResponse) }
                rows[i]["status"] = "withdrawn"; rows[i]["ownActionAllowed"] = false
                let receipt: [String:Any] = ["operationId":key,"kind":"request.withdraw","request":rows[i]]
                receipts[key] = receipt; return try response(receipt)
            }
            XCTAssertEqual(json["kind"] as? String, "request.send")
            let body = json["body"] as! [String: Any]
            let row: [String: Any] = ["requestId":UUID().uuidString.lowercased(),"shopId":json["shopId"]!,"revision":1,"originalItem":body["originalItem"]!,"ownQuantity":body["ownQuantity"]!,"authoredAt":body["authoredAt"]!,"receivedAt":"2026-11-03T00:00:00Z","route":body["route"]!,"status":"pending","ownActionAllowed":true,"clarification":NSNull(),"followupTo":body["followupTo"] ?? NSNull()]
            rows.append(row); let receipt: [String: Any] = ["operationId":UUID().uuidString,"kind":"request.send","request":row]; receipts[key] = receipt
            if loseReply { loseReply = false; throw URLError(.networkConnectionLost) }
            return try response(receipt)
        }
        privateReads += 1; throw URLError(.unsupportedURL)
    }
}
private final class ContributorCaptureVault: RefreshTokenVault, @unchecked Sendable {
    private var value: String?
    func read() throws -> String? { value }; func write(_ value: String) throws { self.value = value }; func clear() throws { value = nil }
}
private final class ContributorCaptureProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do { let (status,data) = try Self.handler(request); client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed); client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self) }
        catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
