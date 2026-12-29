import XCTest
import CoreDomain
import LocalStore
@testable import RoomInTheCart

@MainActor final class LeftoverLabelTests: XCTestCase {
    private final class Access { var allowed = true }

    private struct Fixture {
        let access: Access
        let now: Date
        let repository: PantryRepository
        let model: PantryModel
        let port: PantryCookPort
        let draft: CookCompletionDraft
    }

    private func cook() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let store = try ComparisonStore(url: directory.appendingPathComponent("pantry.sqlite"), inventoryEnabled: true)
        let ledger = try LedgerStore(url: directory.appendingPathComponent("ledger.sqlite"), inventoryProjectionsEnabled: true)
        cleanup.track(store, ledger)
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let day = try MealDay(year: 2026, month: 11, day: 19, timeZoneIdentifier: "America/New_York")
        let recipe = MealTemplate(title: "Lentil soup", servings: try Rational(3),
            ingredients: [.init(name: "Lentils", quantity: Quantity(amount: .one, unit: .cup, originalLiteral: "1 cup"))])
        var shop = ShoppingLedger(title: "This week")
        _ = try shop.chooseMeal(recipe, at: now)
        let meal = try XCTUnwrap(shop.mealOccurrences.first)
        struct Document: Encodable { let formatVersion = 1; let workspace: LedgerWorkspace }
        let bytes = try JSONEncoder().encode(Document(workspace: .init(shops: [shop], mealTemplates: [recipe], selectedShopID: shop.id)))
        _ = try await ledger.save(payload: bytes, expectedRevision: 0, operationID: UUID(), savedAt: now)
        _ = try await store.commitInventory(.init(workspaceID: store.workspaceID, operationID: UUID(), expectedRevision: 0,
            request: Data([1]), mode: .activate, sourceToken: store.inventorySourceToken()), at: now)
        let access = Access()
        let gate = PantryMutationGate()
        let port = PantryCookPort(store: store, ledger: ledger, gate: gate, authorize: { access.allowed }, clock: { now })
        let output = CookCompletionDraft.Leftovers(name: recipe.title, portions: try Rational(3), location: .fridge,
            lunch: .init(portions: .one, purpose: "Private lunch"), dinner: .init(portions: .one, day: day))
        let draft = CookCompletionDraft(inventoryID: store.workspaceID, inventoryRevision: 1, ledgerID: ledger.workspaceID,
            shop: shop, meal: meal, cookedAt: now, servingsMade: try Rational(3),
            parts: meal.ingredientContributionIDs.map { .init(contributionID: $0, use: .untracked) }, leftovers: [output])
        let review = try await port.review(draft)
        try await port.apply(review)
        let journal = try PantryPendingStore(directory: directory, inventoryWorkspaceID: store.workspaceID)
        let repository = PantryRepository(store: store, mutationGate: gate, pendingStore: journal, authorize: { access.allowed })
        let model = PantryModel(repository: repository, clock: { now })
        await model.load()
        return Fixture(access: access, now: now, repository: repository, model: model, port: port, draft: draft)
    }

    func testPrivateCodeIsOpaqueStableScopedAndRejectsAmbiguity() async throws {
        let f = try await cook()
        let labels = try await f.model.leftoverLabels()
        let label = try XCTUnwrap(labels.first)
        XCTAssertEqual(label.name, "Lentil soup")
        XCTAssertEqual(label.location, .fridge)
        XCTAssertEqual(label.cookedAt, f.draft.cookedAt)
        XCTAssertEqual(label.portions, try Rational(3))
        XCTAssertEqual(label.reserved, try Rational(2))
        XCTAssertEqual(label.available, .one)
        XCTAssertTrue(label.code.payload.hasPrefix("RITC1-"))
        XCTAssertFalse(label.code.payload.contains("://"))
        XCTAssertFalse(label.code.payload.contains(label.name))
        XCTAssertFalse(label.code.payload.contains(label.id.uuidString))
        XCTAssertFalse(label.code.payload.contains("Private lunch"))
        XCTAssertEqual(LeftoverLabel.resolve(label.code.payload, in: labels), label)
        XCTAssertEqual(LeftoverLabel.resolve(label.code.text.replacingOccurrences(of: "-", with: "").lowercased(), in: labels), label)
        XCTAssertNil(LeftoverLabel.resolve(label.code.payload, in: labels + labels))
        XCTAssertNil(LeftoverLabel.resolve("https://invalid.example/" + label.code.text, in: labels))
        XCTAssertNil(LeftoverCode("RITC1-ABCD"))
        XCTAssertNotEqual(LeftoverCode(origin: UUID(), cook: f.draft.id, lot: label.id), label.code)
        XCTAssertNotNil(LeftoverLabelCard.qrImage(label.code))
        let printed = try XCTUnwrap(LeftoverLabelCard.export(label))
        XCTAssertEqual(printed.size.width, 360)
        let attachment = XCTAttachment(image: printed, quality: .original)
        attachment.name = "Private leftover label"
        attachment.lifetime = .keepAlways
        add(attachment)

        await f.model.prepare(lotID: label.id, action: .move(.freezer))
        await f.model.confirmReview(acknowledgingReservations: false)
        let movedLabels = try await f.model.leftoverLabels()
        let moved = try XCTUnwrap(LeftoverLabel.resolve(label.code.payload, in: movedLabels))
        XCTAssertEqual(moved.location, .freezer)
        XCTAssertEqual(moved.cookedAt, label.cookedAt)
    }

    func testClaimPersistsOneMeasuredUseAndPreservesLunchAndDinner() async throws {
        let f = try await cook()
        let before = try XCTUnwrap(f.model.snapshot)
        let labels = try await f.model.leftoverLabels()
        let label = try XCTUnwrap(labels.first)
        try await f.model.claimLeftover(label)
        XCTAssertNil(try f.repository.readPending())
        let reopened = PantryModel(repository: f.repository, clock: { f.now })
        await reopened.load()
        let after = try XCTUnwrap(reopened.snapshot)
        XCTAssertEqual(after.state.revision, before.state.revision + 1)
        XCTAssertEqual(after.reservations, before.reservations)
        XCTAssertEqual(after.availability.allocations, before.availability.allocations)
        XCTAssertEqual(after.availability.lots.first?.remaining?.amount, try Rational(2))
        XCTAssertEqual(after.availability.lots.first?.free?.amount, .zero)
        let uses = try await reopened.usageHistory(lotID: label.id, basis: after.state)
        XCTAssertEqual(uses.count, 1)
        guard case .measured(let serving) = uses.first?.kind else { return XCTFail("Expected a measured use") }
        XCTAssertEqual(serving.amount, .one)
        let current = try await reopened.leftoverLabels()
        let held = try XCTUnwrap(LeftoverLabel.resolve(label.code.payload, in: current))
        XCTAssertFalse(held.canClaim)
        do { try await reopened.claimLeftover(held); XCTFail("Lunch and dinner must remain reserved") }
        catch PantryConsumptionFailure.insufficientFree {}
        do { try await reopened.claimLeftover(label); XCTFail("Two taps must not spend the same review") }
        catch PantryConsumptionFailure.stale {}
        let final = try await f.repository.load(at: f.now)
        XCTAssertEqual(final.state, after.state)
    }

    func testNewHoldWithoutLotRevisionBlocksOpenLabelAndAlreadyReviewedUse() async throws {
        let f = try await cook()
        let labels = try await f.model.leftoverLabels()
        let label = try XCTUnwrap(labels.first)
        let lot = try XCTUnwrap(f.model.snapshot?.lots.first)
        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        let review = try await f.model.reviewConsumption([.init(lotID: lot.id, use: .amount(one))], basis: label.basis)
        let change = InventoryCommand(id: UUID(), originID: label.basis.workspaceID, lotID: lot.id,
            eventID: UUID(), expectedRevision: lot.revision, occurredAt: f.now,
            change: .reservation(.reserve(id: UUID(), purpose: "Late lunch", amount: one, day: nil)))
        let held = try await f.repository.apply(change, reviewedInventoryRevision: label.basis.revision, at: f.now)
        XCTAssertEqual(held.current.lots.first, lot)
        XCTAssertNil(label.freeBatch(in: held.current, now: f.now))
        XCTAssertEqual(held.current.availability.lots.first?.free?.amount, .zero)
        do { try await f.model.claimLeftover(label); XCTFail("The label predates the new hold") }
        catch PantryConsumptionFailure.stale {}
        do { _ = try await f.repository.apply(review.entry, at: f.now); XCTFail("Stale confirmation") }
        catch ComparisonStoreError.staleInventory {}
        let final = try await f.repository.load(at: f.now)
        XCTAssertEqual(final.state, held.current.state)
        XCTAssertEqual(final.lots.first, lot)
    }

    func testSplitGetsANewCodeAndHalfPortionsCannotBeCombinedAcrossContainers() async throws {
        let f = try await cook()
        let labels = try await f.model.leftoverLabels()
        let original = try XCTUnwrap(labels.first)
        let lot = try XCTUnwrap(f.model.snapshot?.lots.first)
        let half = Quantity(amount: try Rational(1, 2), unit: .count, originalLiteral: "1/2")
        let childID = UUID()
        await f.model.preparePortion(.split(amount: half, destination: .freezer, lotID: childID,
                                           eventID: UUID(), observationID: UUID()), from: lot)
        await f.model.confirmReview(acknowledgingReservations: false)
        let split = try await f.model.leftoverLabels()
        let parent = try XCTUnwrap(LeftoverLabel.resolve(original.code.text, in: split))
        let child = try XCTUnwrap(split.first { $0.id == childID })
        XCTAssertEqual(parent.available, half.amount)
        XCTAssertEqual(parent.reserved, try Rational(2))
        XCTAssertEqual(child.available, half.amount)
        XCTAssertEqual(child.reserved, .zero)
        XCTAssertEqual(child.location, .freezer)
        XCTAssertEqual(child.cookedAt, parent.cookedAt)
        XCTAssertNotEqual(parent.code, child.code)
        let changed = try XCTUnwrap(f.model.snapshot)
        XCTAssertNil(original.freeBatch(in: changed, now: f.now))
        XCTAssertEqual(child.freeBatch(in: changed, now: f.now)?.id, childID)
        XCTAssertNil(parent.freeAfterOnePortion())
        XCTAssertNil(child.freeAfterOnePortion())
        XCTAssertFalse(parent.canClaim)
        XCTAssertFalse(child.canClaim)
        do { try await f.model.claimLeftover(child); XCTFail("Claim must come from one container") }
        catch PantryConsumptionFailure.insufficientFree {}

        await f.model.prepare(lotID: childID, action: .someLeft)
        await f.model.confirmReview(acknowledgingReservations: false)
        let unknown = try await f.model.leftoverLabels()
        XCTAssertNil(LeftoverLabel.resolve(child.code.payload, in: unknown))
        XCTAssertEqual(LeftoverLabel.resolve(original.code.text, in: unknown)?.id, parent.id)
    }

    func testRevocationAndUndoneCookingPreventUsingAnOldCode() async throws {
        let f = try await cook()
        let labels = try await f.model.leftoverLabels()
        let label = try XCTUnwrap(labels.first)
        f.access.allowed = false
        do { try await f.model.claimLeftover(label); XCTFail("Access revoked") }
        catch PantryRepository.Failure.unauthorized {}
        f.access.allowed = true
        let undo = try await f.port.reviewUndo(shopID: f.draft.shopID, mealID: f.draft.meal.id)
        try await f.port.applyUndo(undo)
        await f.model.load()
        let current = try await f.model.leftoverLabels()
        XCTAssertNil(LeftoverLabel.resolve(label.code.payload, in: current))
    }

    func testNextMealUsesOnlyThisContainersReviewedFreePortion() async throws {
        let f = try await cook()
        let labels = try await f.model.leftoverLabels()
        let label = try XCTUnwrap(labels.first)
        let snapshot = try XCTUnwrap(f.model.snapshot)
        let lot = try XCTUnwrap(label.freeBatch(in: snapshot, now: f.now))
        XCTAssertNil(label.freeBatch(in: snapshot, now: f.now.addingTimeInterval(-1)))
        XCTAssertEqual(label.freeAfterOnePortion(), .zero)

        let one = Quantity(amount: .one, unit: .count, originalLiteral: "1")
        let ingredient = MealIngredient(name: label.name, quantity: one)
        var recipe = MealTemplate(title: "Soup for lunch", ingredients: [ingredient], recipeSteps: [.init("Review the portion.")])
        var evidence = MealEligibilityEvidence()
        evidence.requiredAppliances = []
        recipe.eligibilityEvidence = evidence
        let sibling = UUID()
        let input = TonightMealModel.Input(workspace: .init(mealTemplates: [recipe]), ledgerRevision: 1,
            basis: .init(originID: label.basis.workspaceID, inventoryRevision: label.basis.revision, sourceHeads: []),
            foods: [.init(id: lot.foodID, name: lot.name, detail: "", productUnit: .count)],
            freeLots: [sibling, lot.id].map { .init(id: $0, foodID: lot.foodID, name: lot.name, usable: one, confirmedAt: f.now) },
            unresolvedFoods: [], sources: [], reservedFoods: [lot.foodID], reviewLots: [lot])
        for id in [sibling, lot.id] {
            let meals = TonightMealModel(batch: .init(originID: label.basis.workspaceID, lotID: id))
            await meals.refresh(authorize: { true }, load: { input })
            XCTAssertNil(label.dinner(in: meals, lot: lot), "A name alone cannot establish use")
            try meals.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: lot.foodID)
            let dinner = label.dinner(in: meals, lot: lot)
            if id == lot.id {
                XCTAssertEqual(dinner?.use.lotID, lot.id)
                XCTAssertEqual(dinner?.use.used.amount, .one)
                XCTAssertEqual(dinner?.use.remaining.amount, .zero)
            } else {
                XCTAssertNil(dinner)
            }
        }
        XCTAssertEqual(f.model.snapshot?.state, snapshot.state)
        try await f.model.claimLeftover(label)
        let updated = try XCTUnwrap(f.model.snapshot)
        XCTAssertNil(label.freeBatch(in: updated, now: f.now))
        let held = try await f.model.leftoverLabels()
        XCTAssertNil(try XCTUnwrap(held.first).freeBatch(in: updated, now: f.now))
    }

    func testMealChecksKeepPrintedDatesSeparateFromCheckDays() throws {
        let today = try MealDay(year: 2026, month: 11, day: 19, timeZoneIdentifier: "America/Mexico_City")
        let tomorrow = try MealDay(year: 2026, month: 11, day: 20, timeZoneIdentifier: "America/Mexico_City")
        let date = PrintedPackageDate(wording: "19/11/2026", meaning: .useBy, day: today,
                                      selectedPhotoText: nil, photoDigest: nil)
        XCTAssertTrue(LeftoverLabel.needsDateReview(check: tomorrow, package: date, today: today))
        XCTAssertTrue(LeftoverLabel.needsDateReview(check: today, package: nil, today: today))
        XCTAssertFalse(LeftoverLabel.needsDateReview(check: tomorrow, package: nil, today: today))
        let unclear = PrintedPackageDate(wording: "11/19", meaning: .other, day: nil,
                                         selectedPhotoText: nil, photoDigest: nil)
        XCTAssertTrue(LeftoverLabel.needsDateReview(check: nil, package: unclear, today: today))
    }
}
