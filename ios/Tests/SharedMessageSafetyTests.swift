import XCTest
import HouseholdClient
@testable import RoomInTheCart

@MainActor final class SharedMessageSafetyTests: XCTestCase {
    private let id = "254fbd38-a310-490f-b396-634f33a41627"

    private func wire(_ action: SharedContentAction) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(action)) as? [String: Any])
    }
    private func receipt(_ status: String) throws -> SharedContentReceipt {
        try JSONDecoder().decode(SharedContentReceipt.self, from: JSONSerialization.data(withJSONObject: ["status":status,"receiptId":id]))
    }

    func testOptionalExcerptAndBlockSendOnlyTheSelectedReference() throws {
        let field = try XCTUnwrap(SharedMessageField(.instruction, id, 3, .action, "  Conservar el limón.  ", index: 2))
        let report = try wire(.report(source: field.source, reason: .unsafe, excerpt: nil))
        XCTAssertEqual(Set(report.keys), ["clientKey","action","source","reason"])
        let reference = try XCTUnwrap(report["source"] as? [String:Any])
        XCTAssertEqual(Set(reference.keys), ["kind","id","field","index","revision"])
        XCTAssertEqual(reference["index"] as? Int, 2)
        let reviewed = try wire(.report(source: field.source, reason: .unsafe, excerpt: field.wording))
        XCTAssertEqual(reviewed["text"] as? String, "  Conservar el limón.  ")
        let blocked = try wire(.block(source: field.source))
        XCTAssertEqual(Set(blocked.keys), ["clientKey","action","source"])
        XCTAssertNil(SharedMessageField(.clarification, id, 1, .question, "question", index: 0))
        XCTAssertNil(SharedMessageField(.request, id, 1, .correction, "other field"))
        XCTAssertNil(SharedMessageField(.suggestion, id, 0, .correction, "legacy suggestion"))
    }

    func testMealIdeaReportUsesTheEligibleRecipientsOpaqueSourceAndOnlyTheirSelectedTitle() throws {
        let author = UUID(), viewer = UUID(), planningID = UUID(), sourceID = UUID()
        let draft = SharedMealIdeaDraft(title: "Sopa de limón", ingredients: [.init(name: "Caldo", evidence: "private to household")])
        var object: [String: Any] = [
            "ideaId": planningID.uuidString, "revision": 3, "actorId": author.uuidString, "state": "draft",
            "draft": try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)),
            "preview": ["canApprove": false, "ingredients": []]
        ]
        func field(shopper: Bool = true, member: UUID? = nil) throws -> SharedMessageField? {
            let row = try JSONDecoder().decode(SharedMealIdeaPage.Idea.self, from: JSONSerialization.data(withJSONObject: object))
            return SharedMessageField.mealIdeaTitle(row, shopper: shopper, memberID: (member ?? viewer).uuidString)
        }
        XCTAssertNil(try field())
        object["canReportContent"] = true
        XCTAssertNil(try field())
        object["moderationSourceId"] = sourceID.uuidString
        XCTAssertNil(try field(shopper: false))
        XCTAssertNil(try field(member: author))
        let chosen = try XCTUnwrap(field())
        XCTAssertEqual(chosen.source.id, sourceID.uuidString.lowercased())
        XCTAssertEqual(chosen.source.revision, 3)
        XCTAssertEqual(chosen.source.kind, .mealIdea)
        XCTAssertEqual(chosen.source.field, .text)
        XCTAssertNil(try wire(.report(source: chosen.source, reason: .other, excerpt: nil))["text"])
        XCTAssertEqual(try wire(.report(source: chosen.source, reason: .other, excerpt: chosen.wording))["text"] as? String, "Sopa de limón")
        XCTAssertNil(try wire(.block(source: chosen.source))["text"])
    }

    func testMealChangeReasonRequiresAnEligibleShopperAndImmutablePublication() throws {
        let meal = try JSONDecoder().decode(SharedMeal.self, from: Data(#"{"title":"Dinner","day":null,"kind":"dinner","portions":2,"protected":false}"#.utf8))
        let request = SharedMealChangeRequest(occurrenceId: UUID(), baseMealRevision: 1, shopRevision: 1, authorityEpoch: 1,
                                              grantRevision: 1, meal: meal, reason: "  Se acaba el arroz mañana.  ")
        var values: [String: Any] = ["proposalId": request.proposalId.uuidString, "state": "pending",
                                    "request": try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))]
        func field(shopper: Bool = true) throws -> SharedMessageField? {
            let proposal = try JSONDecoder().decode(SharedMealChangePage.Proposal.self, from: JSONSerialization.data(withJSONObject: values))
            return SharedMessageField.mealChangeReason(proposal, shopper: shopper)
        }
        XCTAssertNil(try field())
        values["canReportContent"] = true
        values["moderationSourceId"] = id
        XCTAssertNil(try field())
        values["moderationRevision"] = 1
        XCTAssertNil(try field(shopper: false))
        let result = try XCTUnwrap(field())
        XCTAssertEqual(result.source.id, id)
        XCTAssertEqual(result.source.kind, .mealChange)
        XCTAssertEqual(result.source.field, .reason)
        XCTAssertEqual(result.wording, request.reason)
        XCTAssertNil(try wire(.report(source: result.source, reason: .other, excerpt: nil))["text"])
        values["moderationRevision"] = 2
        XCTAssertNil(try field())
    }

    func testFallbackOffersOnlyTheDisplayedTitleAndBoundedOriginalRecipeNotes() throws {
        let candidateID = UUID()
        func fields(eligible: Bool?, source: String? = nil, revision: Int? = nil, notes: String) throws -> [SharedMessageField] {
            let recipe = SharedFallbackRecipe(title: "Sopa casera", portions: 2, notes: notes, sourceURL: nil, exclusions: [],
                requiredLeadMinutes: nil, elapsedMinutes: 10, ingredients: [
                    .init(id: UUID(), name: "Caldo", quantity: nil, exclusions: [], notes: "Ingredient line is outside this report.")
                ])
            var raw: [String: Any] = ["candidateId": candidateID.uuidString, "revision": 9, "usual": false,
                                     "recipe": try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe))]
            raw["canReportContent"] = eligible
            raw["moderationSourceId"] = source
            raw["moderationRevision"] = revision
            let candidate = try JSONDecoder().decode(SharedFallbackLibrary.Candidate.self, from: JSONSerialization.data(withJSONObject: raw))
            return SharedMessageField.fallbackRecipe(candidate)
        }
        let notes = "  Limón al final.  "
        XCTAssertTrue(try fields(eligible: nil, notes: notes).isEmpty)
        XCTAssertTrue(try fields(eligible: false, source: id, revision: 2, notes: notes).isEmpty)
        XCTAssertTrue(try fields(eligible: true, revision: 2, notes: notes).isEmpty)
        let result = try fields(eligible: true, source: id, revision: 2, notes: notes)
        XCTAssertEqual(result.map(\.source.field), [.title, .notes])
        XCTAssertEqual(result.map(\.wording), ["Sopa casera", notes])
        XCTAssertTrue(result.allSatisfy { $0.source.kind == .fallbackRecipe && $0.source.id == id && $0.source.revision == 2 })
        XCTAssertEqual(try wire(.report(source: result[1].source, reason: .unsafe, excerpt: result[1].wording))["text"] as? String, notes)
        XCTAssertNil(try wire(.block(source: result[0].source))["text"])
        XCTAssertEqual(try fields(eligible: true, source: id, revision: 2, notes: String(repeating: "🥑", count: 501)).map(\.source.field), [.title])
    }

    func testLostReportReplyRequiresTheSameActionAndKeyBeforeShowingReceipt() async throws {
        let field = try XCTUnwrap(SharedMessageField(.request, id, 1, .item, "Exact reviewed wording"))
        let report = SharedContentAction.report(source: field.source, reason: .other, excerpt: nil)
        let sessionReviews = SharedSafetyReviews()
        let review = sessionReviews.review(for: field.source)
        var sends: [SharedContentAction] = []
        let channel = SharedSafetyChannel(generation: UUID(), scoped: { true }, send: { action in
            XCTAssertEqual(review.statusMessage, ht("Sending your private report to the safety team…"))
            sends.append(action)
            if sends.count == 1 { throw ClientError.transport }
            return try self.receipt("received")
        }, refreshAfterBlock: {})
        await review.submit(report, through: channel)
        XCTAssertEqual(review.status, .retry)
        XCTAssertEqual(review.pending, report)
        XCTAssertEqual(review.statusMessage, ht("Your private report is unconfirmed. Retry to check whether the safety team received it."))
        XCTAssertTrue(sessionReviews.review(for: field.source) === review)
        await review.submit(.block(source: field.source), through: channel)
        XCTAssertEqual(sends, [report])
        await review.submit(report, through: channel)
        XCTAssertEqual(sends, [report, report])
        XCTAssertEqual(review.status, .reported)
        XCTAssertEqual(review.statusMessage, ht("Your private report was received."))
        XCTAssertNil(review.pending)
        sessionReviews.clear()
        XCTAssertEqual(sessionReviews.review(for: field.source).status, .ready)
    }

    func testWrongReceiptAndRevokedSessionCannotConfirmABlock() async throws {
        let source = try XCTUnwrap(SharedMessageField(.suggestion, id, 2, .correction, "Exact")).source
        let review = SharedSafetyReview()
        var live = true
        var attempts = 0
        let channel = SharedSafetyChannel(generation: UUID(), scoped: { live }, send: { _ in
            XCTAssertEqual(review.statusMessage, ht("Requesting a block on this sender’s shared messages…"))
            attempts += 1
            if attempts == 2 { live = false }
            return try self.receipt(attempts == 1 ? "received" : "blocked")
        }, refreshAfterBlock: {})
        let action = SharedContentAction.block(source: source)
        await review.submit(action, through: channel)
        XCTAssertEqual(review.status, .retry)
        XCTAssertEqual(review.statusMessage, ht("The block is unconfirmed. Retry to check whether this sender’s shared messages are blocked from your view."))
        await review.submit(action, through: channel)
        XCTAssertEqual(review.status, .unavailable)
        XCTAssertEqual(review.statusMessage, ht("This action is unavailable for the current household access."))
        XCTAssertNil(review.pending)
    }

    func testChildCapabilityAllowsOnlyRequestAndOptionalSafetyAccess() throws {
        func bootstrap(_ capabilities: [String]) throws -> HouseholdBootstrap {
            try JSONDecoder().decode(HouseholdBootstrap.self, from: JSONSerialization.data(withJSONObject:
                ["household":["id":id,"label":"Fictional"],"memberId":id,"role":"contributor",
                 "enrolled":true,"queueConsent":false,"capabilities":capabilities]))
        }
        let legacy = try bootstrap(["own_requests"])
        XCTAssertTrue(legacy.hasOnlyChildRequestCapabilities)
        XCTAssertFalse(legacy.supportsSharedContentSafety)
        XCTAssertTrue(try bootstrap(["shared_content_safety", "own_requests"]).hasOnlyChildRequestCapabilities)
        XCTAssertFalse(try bootstrap(["own_requests", "household_admin"]).hasOnlyChildRequestCapabilities)
        XCTAssertFalse(try bootstrap(["shared_content_safety"]).hasOnlyChildRequestCapabilities)
    }
}
