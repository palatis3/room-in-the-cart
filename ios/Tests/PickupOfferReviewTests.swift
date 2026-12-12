import XCTest
import SQLite3
import CoreDomain
import LocalStore
@testable import RoomInTheCart

final class PickupOfferReviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func quantity(_ amount: Int64, _ unit: UnitOfMeasure = .count) -> Quantity {
        Quantity(amount: try! Rational(amount), unit: unit, originalLiteral: String(amount))
    }
    private func offer(lineID: UUID, id: UUID = UUID(), remaining: Int64 = 2,
                       unit: UnitOfMeasure = .count, price: CostEvidence = .exact(Money(minorUnits: 450))) throws -> PickupOffer {
        PickupOffer(id: id, lineID: lineID, replacement: "Replacement wraps", required: quantity(4, unit),
            remainingOriginal: quantity(remaining, unit), price: price, ceiling: Money(minorUnits: 500),
            deadline: try RetailerDeadline(cutoff: now.addingTimeInterval(-60), timeZoneID: "America/New_York"),
            fallback: "Ask me", householdPreference: "Six wraps for dinner", retailerResponse: "")
    }
    @MainActor private func placed(store: ComparisonStore, extraLines: [BasketLine] = []) async throws -> PickupModel {
        let model = PickupModel(store: store, clock: { self.now })
        let id = UUID(), lineID = UUID()
        let context = CheckoutContext(storeID: "Store", branchID: "Branch", mode: .pickup,
            slot: "Evening", commitmentsID: id, observedAt: now, source: "Reviewed")
        let started = await model.start(from: [BasketLine(id: lineID, name: "Wraps", quantity: quantity(8), expectedCost: .exact(Money(minorUnits: 600)))] + extraLines, shopID: id, context: context)
        XCTAssertTrue(started)
        let quoted = await model.setQuote(CheckoutQuote(scope: .wholeCheckout, context: context, pricing: .inclusiveTotal(.exact(Money(minorUnits: 700)))), cap: nil)
        let frozen = await model.freeze(), reported = await model.reportPlaced()
        XCTAssertTrue(quoted); XCTAssertTrue(frozen); XCTAssertTrue(reported)
        return model
    }
    private func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

    func testSameNameArrivalLinesKeepSeparateEvidenceInEnglishAndSpanish() throws {
        let first = PickupOrderLine(id: UUID(), branchID: "Private branch", name: "Milk", ordered: quantity(2))
        let second = PickupOrderLine(id: UUID(), branchID: first.branchID, name: first.name, ordered: quantity(4))
        let third = PickupOrderLine(id: UUID(), branchID: first.branchID, name: first.name, ordered: quantity(2))
        let lines = [first, second, third]
        for language in ["en", "es"] {
            let unit = language == "en" ? "units" : "unidades"
            let labels = lines.map { arrivalLineLabel($0, in: lines, language: language) }
            XCTAssertEqual(labels[0], "Milk · 2 " + unit + (language == "en" ? " · Order line 1" : " · Renglón 1 del pedido"))
            XCTAssertEqual(labels[1], "Milk · 4 " + unit)
            XCTAssertEqual(Set(labels).count, 3)
            XCTAssertFalse(labels.joined().contains(first.branchID))
        }
        var ledger = try PickupLedger(orderID: UUID(), orderLines: lines)
        var draft = ArrivalLineEntry(line: first, occurred: now)
        draft.item = "Replacement milk"
        draft.received = "1"
        draft.usable = "1"
        draft.matched = true
        draft.disposition = .noFill
        let (missing, observation) = try draft.evidence(for: first, orderID: ledger.orderID)
        XCTAssertEqual(missing.itemName, first.name)
        XCTAssertEqual(missing.received, quantity(0))
        XCTAssertNil(observation)
        XCTAssertTrue(try ledger.receive(missing))
        XCTAssertFalse(try ledger.receive(missing))
        XCTAssertThrowsError(try draft.evidence(for: second, orderID: ledger.orderID))
        var drafts = ArrivalDrafts(orderID: ledger.orderID)
        drafts.entries[first.id] = draft
        let sibling = ArrivalLineEntry(line: second, occurred: now)
        XCTAssertEqual(sibling.received, "")
        XCTAssertNil(drafts.entries[second.id])
        var resumed = try XCTUnwrap(drafts.entries[first.id])
        resumed.disposition = .partial
        resumed.references.startAnother()
        let (partial, usable) = try resumed.evidence(for: first, orderID: ledger.orderID)
        XCTAssertEqual(partial.itemName, "Replacement milk")
        XCTAssertEqual(partial.received, quantity(1))
        XCTAssertNotEqual(partial.key, missing.key)
        XCTAssertTrue(try ledger.receive(partial))
        XCTAssertFalse(try XCTUnwrap(usable).confirmedMatchToOrderLine)
        XCTAssertTrue(ledger.usableObservations.isEmpty)
        XCTAssertEqual(Set(ledger.receipts.map(\.key.orderLineID)), [first.id])
    }

    @MainActor func testArrivalShortcutTracksEachActiveLineAtItsObservationDate() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let rice = BasketLine(id: UUID(), name: "Rice", quantity: quantity(1), expectedCost: .exact(Money(minorUnits: 100)))
        let model = try await placed(store: ComparisonStore(url: url), extraLines: [rice])
        var journey = try XCTUnwrap(model.journey)
        var ledger = try XCTUnwrap(journey.pickup)
        let first = try XCTUnwrap(ledger.orderLines.first { $0.id != rice.id })
        let second = try XCTUnwrap(ledger.orderLines.first { $0.id == rice.id })
        func receipt(for line: PickupOrderLine, at date: Date) -> ReceiptFragment {
            .init(key: ReceiptKey(sourceEventID: line.name, orderLineID: line.id, branchID: line.branchID, segmentID: "bag"),
                  itemName: line.name, received: quantity(1), disposition: .partial, receivedAt: date)
        }
        journey.pickup = ledger
        XCTAssertEqual(Set(journey.unobservedRetailerLines(at: now).map(\.id)), [first.id, second.id])
        XCTAssertTrue(journey.shouldResumeArrival(at: now))
        try ledger.receive(receipt(for: first, at: now))
        journey.pickup = ledger
        XCTAssertTrue(journey.shouldResumeArrival(at: now))
        XCTAssertEqual(journey.unobservedRetailerLines(at: now).map(\.id), [second.id])
        journey.offers = [try offer(lineID: second.id)]
        XCTAssertFalse(journey.shouldResumeArrival(at: now))
        journey.offers = [try offer(lineID: first.id)]
        XCTAssertTrue(journey.shouldResumeArrival(at: now))

        let later = now.addingTimeInterval(100)
        try ledger.receive(receipt(for: second, at: later))
        journey.pickup = ledger
        XCTAssertTrue(journey.shouldResumeArrival(at: later.addingTimeInterval(-1)))
        XCTAssertFalse(journey.shouldResumeArrival(at: later))
        XCTAssertTrue(journey.unobservedRetailerLines(at: later).isEmpty)

        var basket = try XCTUnwrap(journey.basket)
        let placement = try XCTUnwrap(basket.placements.last)
        try basket.confirmAmendment(.init(id: UUID(), placementID: placement.id, previousAmendmentID: nil,
                                         lines: basket.current.lines.filter { $0.id != rice.id }, confirmedAt: now.addingTimeInterval(1), retailerReference: "desk"))
        journey.basket = basket
        XCTAssertFalse(journey.shouldResumeArrival(at: now))
        journey.basket = model.journey?.basket
        journey.closedAt = now
        XCTAssertFalse(journey.shouldResumeArrival(at: now))
    }

    func testAutomaticArrivalIdentityReplaysAcrossReopenKeepsLinesSeparateAndProtectsLegacyReceipts() throws {
        let order = UUID()
        let wraps = PickupOrderLine(id: UUID(), branchID: "Branch", name: "Wraps", ordered: quantity(4))
        let rice = PickupOrderLine(id: UUID(), branchID: "Branch", name: "Rice", ordered: quantity(2))
        let apples = PickupOrderLine(id: UUID(), branchID: "Branch", name: "Apples", ordered: quantity(5))
        var ledger = try PickupLedger(orderID: order, orderLines: [wraps, rice, apples])
        func fragment(_ key: ReceiptKey) -> ReceiptFragment {
            .init(key: key, itemName: "Observed food", received: quantity(1), disposition: .partial, receivedAt: now)
        }

        var refs = ArrivalDeliveryReferences()
        let first = refs.key(orderID: order, line: wraps)
        XCTAssertTrue(refs.canRecord(first, in: ledger))
        XCTAssertTrue(try ledger.receive(fragment(first)))
        XCTAssertFalse(try ledger.receive(fragment(first)))
        let afterReopen = ArrivalDeliveryReferences().key(orderID: order, line: wraps)
        XCTAssertEqual(afterReopen, first)
        XCTAssertFalse(try ledger.receive(fragment(afterReopen)))
        let otherLine = refs.key(orderID: order, line: rice)
        XCTAssertEqual(otherLine.sourceEventID, first.sourceEventID)
        XCTAssertEqual(otherLine.segmentID, first.segmentID)
        XCTAssertNotEqual(otherLine, first)
        XCTAssertTrue(try ledger.receive(fragment(otherLine)))

        // Existing saved keys use the receipt and split entered by the shopper.
        let historic = ReceiptKey(sourceEventID: "shop #41", orderLineID: apples.id, branchID: apples.branchID, segmentID: "first bag")
        XCTAssertTrue(try ledger.receive(fragment(historic)))
        XCTAssertFalse(refs.canRecord(refs.key(orderID: order, line: apples), in: ledger))
        refs.receipt = "shop #41"
        refs.segment = "first bag"
        XCTAssertEqual(refs.key(orderID: order, line: apples), historic)
        XCTAssertTrue(refs.canRecord(historic, in: ledger))
        XCTAssertFalse(try ledger.receive(fragment(historic)))

        refs.startAnother()
        let next = refs.key(orderID: order, line: apples)
        XCTAssertEqual(next.sourceEventID, historic.sourceEventID)
        XCTAssertNotEqual(next.segmentID, historic.segmentID)
        XCTAssertTrue(refs.canRecord(next, in: ledger))
        XCTAssertTrue(try ledger.receive(fragment(next)))
        XCTAssertEqual(refs.key(orderID: order, line: apples), next)
        XCTAssertFalse(try ledger.receive(fragment(next)))
        refs.startAnother()
        XCTAssertNotEqual(refs.key(orderID: order, line: apples), next)
        XCTAssertEqual(ledger.receipts.count, 4)
        XCTAssertTrue(ledger.usableObservations.isEmpty)
    }

    @MainActor func testSettlementDraftCannotMoveToAnotherPickupOrPrivateSession() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try await placed(store: ComparisonStore(url: url))
        let original = try XCTUnwrap(model.journey)
        let source = try XCTUnwrap(PickupOrderSource(model: model))
        var draft = PickupSettlementDraft(source: source, date: now)
        draft.amount = "12.50"
        draft.evidence = "statement-A"
        let entry = try draft.entry()
        XCTAssertEqual(entry.amount, Money(minorUnits: 1250, currency: .usd))

        // Another tab can select a different order before the button's Task starts.
        for currency in [Currency.usd, .mxn] {
            let id = UUID()
            let context = CheckoutContext(storeID: "Other", branchID: "Second", mode: .pickup, slot: "Later",
                commitmentsID: id, observedAt: now, source: "Reviewed", currency: currency)
            let price = Money(minorUnits: 700, currency: currency)
            let line = BasketLine(id: UUID(), name: "Rice", quantity: quantity(1), expectedCost: .exact(price))
            let started = await model.start(from: [line], shopID: id, context: context)
            let quoted = await model.setQuote(CheckoutQuote(scope: .wholeCheckout, context: context,
                pricing: .inclusiveTotal(.exact(price))), cap: nil)
            let frozen = await model.freeze(), reported = await model.reportPlaced()
            XCTAssertTrue(started && quoted && frozen && reported)
            let other = try XCTUnwrap(model.journey)
            XCTAssertEqual(other.id, id)
            XCTAssertEqual(other.currency, currency)
            XCTAssertFalse(source.matches(model))
            XCTAssertEqual(try draft.entry(), entry, "An inactive editor must not reinterpret a typed amount")
            let saved = await model.settle(entry, source: source)
            XCTAssertFalse(saved)
            XCTAssertEqual(model.journey, other)
            XCTAssertEqual(source.original(in: model), original)
            XCTAssertFalse(model.hasPendingSave)
        }

        let reopened = PickupModel(databaseURL: url, clock: { self.now })
        await reopened.load()
        reopened.selectedID = source.journeyID
        XCTAssertEqual(reopened.sourceWorkspaceID, source.workspaceID)
        XCTAssertFalse(source.matches(reopened))
        let stale = await reopened.settle(entry, source: source)
        XCTAssertFalse(stale)
        XCTAssertEqual(reopened.journey, original)

        model.selectedID = source.journeyID
        XCTAssertTrue(source.matches(model))
        let saved = await model.settle(entry, source: source)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.journey?.settlement.entries, [entry])
        XCTAssertTrue(model.journeys.filter { $0.id != original.id }.allSatisfy { $0.settlement.entries.isEmpty })
    }

    @MainActor func testOnlyTheCommittedSettlementDraftResetsAfterRetry() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try await placed(store: ComparisonStore(url: url))
        let source = try XCTUnwrap(PickupOrderSource(model: model))
        var draft = PickupSettlementDraft(source: source, date: now)
        draft.amount = "12.50"
        draft.evidence = "  statement-A  "
        let entry = try draft.entry()
        var unrelated = draft
        unrelated.entryID = UUID()
        var edited = draft
        edited.amount = "12.51"

        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &lock), SQLITE_OK)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let interrupted = await model.settle(entry, source: source)
        XCTAssertFalse(interrupted)
        XCTAssertTrue(model.hasPendingSave)
        XCTAssertNil(draft.recordedID(in: model))
        XCTAssertEqual(try draft.entry(), entry)
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        // The model can be retried outside the originating editor.
        let retried = await model.retrySave()
        XCTAssertTrue(retried)
        XCTAssertFalse(model.hasPendingSave)
        XCTAssertEqual(model.journey?.settlement.entries.first?.evidenceKey, "statement-A")
        XCTAssertNil(unrelated.recordedID(in: model))
        XCTAssertNil(edited.recordedID(in: model))
        let recorded = try XCTUnwrap(draft.recordedID(in: model))
        XCTAssertTrue(draft.finish(recorded, at: now))
        XCTAssertFalse(draft.hasDraft)
        XCTAssertNotEqual(draft.entryID, entry.id)
        XCTAssertFalse(draft.finish(recorded, at: now))
        draft.amount = "1.75"
        draft.evidence = "statement-B"
        let next = try draft.entry()
        let saved = await model.settle(next, source: source)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.journey?.settlement.entries.map(\.id), [entry.id, next.id])
    }

    @MainActor func testFutureChargeDoesNotChangePaidTotalBeforeItsEvidenceDate() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try await placed(store: ComparisonStore(url: url))
        let before = try XCTUnwrap(model.journey)
        let tomorrow = now.addingTimeInterval(86_400)
        let charge = SettlementEntry(id: UUID(), evidenceKey: "statement-37", kind: .postedCharge,
                                     amount: Money(minorUnits: 3720), occurredAt: tomorrow)
        let recordedEarly = await model.settle(charge)
        XCTAssertFalse(recordedEarly)
        let reopened = PickupModel(databaseURL: url, clock: { tomorrow })
        await reopened.load()
        XCTAssertEqual(reopened.journey?.revision, before.revision)
        XCTAssertEqual(try reopened.journey?.settlement.summary().paidSoFar.minorUnits, 0)

        let recordedOnDate = await reopened.settle(charge)
        XCTAssertTrue(recordedOnDate)
        XCTAssertEqual(try reopened.journey?.settlement.summary().paidSoFar.minorUnits, 3720)
        XCTAssertEqual(reopened.journey?.settlement.entries, [charge])
    }

    @MainActor func testRetryingSavedChargeAfterReopenPreservesThePickupRevision() async throws {
        let url = location()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = try await placed(store: ComparisonStore(url: url))
        func charge(id: UUID = UUID(), key: String = "receipt-7", cents: Int64 = 700) -> SettlementEntry {
            SettlementEntry(id: id, evidenceKey: key, kind: .postedCharge,
                            amount: Money(minorUnits: cents), occurredAt: now)
        }
        let entry = charge()
        let saved = await model.settle(entry)
        XCTAssertTrue(saved)
        let revision = try XCTUnwrap(model.journey?.revision)
        let reopened = PickupModel(databaseURL: url)
        await reopened.load()
        for retry in [entry, charge(), charge(key: " receipt-7 ")] {
            let accepted = await reopened.settle(retry)
            XCTAssertTrue(accepted)
            XCTAssertEqual(reopened.journey?.revision, revision)
        }
        let conflict = await reopened.settle(charge(key: "receipt-7 ", cents: 701))
        XCTAssertFalse(conflict)
        let reader = PickupModel(databaseURL: url)
        await reader.load()
        XCTAssertEqual(reader.journey?.revision, revision)
        XCTAssertEqual(reader.journey?.settlement.entries, [entry])

        let archived = try await reader.archiveSnapshot()
        let record = try XCTUnwrap(archived.records.first)
        try await reader.deleteArchived(id: record.id, expectedRevision: record.revision, operationID: UUID())
        let staleRetry = await reopened.settle(entry)
        XCTAssertFalse(staleRetry)
        XCTAssertNil(reopened.journey)
    }

    @MainActor func testReviewedUpdateSurvivesSQLiteRestartAndPreservesUnrelatedFacts() async throws {
        let url = location(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try ComparisonStore(url: url), model = try await placed(store: store)
        let journeyID = try XCTUnwrap(model.journey?.id), lineID = try XCTUnwrap(model.journey?.pickup?.orderLines.first?.id)
        let original = try offer(lineID: lineID), other = try offer(lineID: lineID)
        let first = await model.saveReviewedOffer(original, journeyID: journeyID, original: nil)
        let second = await model.saveReviewedOffer(other, journeyID: journeyID, original: nil)
        XCTAssertTrue(first); XCTAssertTrue(second)
        let resumed = PickupModel(store: store, clock: { self.now })
        await resumed.load()
        let resumedJourney = try XCTUnwrap(resumed.resumableJourney(for: journeyID))
        let next = try XCTUnwrap(resumedJourney.nextUnfilledOffer(at: now))
        XCTAssertEqual(try next.deadline.status(at: now), .awaitPickup)
        XCTAssertEqual(next.deadline.timeZoneID, "America/New_York")
        XCTAssertNil(resumed.resumableJourney(for: UUID()))
        let action = PickupOfferAction(id: UUID(), offerID: original.id, kind: .copied, occurredAt: now)
        let copied = await model.recordReviewedOfferAction(action, offer: original, journeyID: journeyID)
        XCTAssertTrue(copied)
        let key = ReceiptKey(sourceEventID: "receipt", orderLineID: lineID, branchID: "Branch", segmentID: "first")
        let received = await model.receive(ReceiptFragment(key: key, itemName: "Wraps", received: quantity(2), disposition: .partial, receivedAt: now), usable: nil)
        let charged = await model.settle(SettlementEntry(id: UUID(), evidenceKey: "charge", kind: .postedCharge, amount: Money(minorUnits: 700), occurredAt: now))
        XCTAssertTrue(received)
        XCTAssertNil(model.journey?.nextUnfilledOffer(at: now))
        XCTAssertTrue(charged)
        let before = try XCTUnwrap(model.journey)
        var updated = original; updated.householdPreference = "Use rice with the wraps"; updated.retailerResponse = "Retailer confirmed partial fill"
        let saved = await model.saveReviewedOffer(updated, journeyID: journeyID, original: original)
        XCTAssertTrue(saved) // Unrelated receipt/cash/revision changes do not stale the offer itself.
        let revision = model.journey?.revision
        let replay = await model.saveReviewedOffer(updated, journeyID: journeyID, original: original)
        XCTAssertTrue(replay); XCTAssertEqual(model.journey?.revision, revision)
        try await store.close()
        let reopened = PickupModel(databaseURL: url); await reopened.load()
        let after = try XCTUnwrap(reopened.journey)
        XCTAssertEqual(after.offers, [updated, other]); XCTAssertEqual(after.offerActions, [action])
        XCTAssertEqual(after.basket, before.basket); XCTAssertEqual(after.pickup, before.pickup)
        XCTAssertEqual(after.quote, before.quote); XCTAssertEqual(after.settlement, before.settlement)
        XCTAssertEqual(updated.deadline, original.deadline)
        XCTAssertEqual(try updated.deadline.status(at: now), .awaitPickup)
    }

    @MainActor func testStaleOfferAndWrongJourneyCannotOverwriteAndNewDraftUsesDistinctID() async throws {
        let url = location(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try ComparisonStore(url: url), model = try await placed(store: store)
        let journeyID = try XCTUnwrap(model.journey?.id), lineID = try XCTUnwrap(model.journey?.pickup?.orderLines.first?.id)
        let original = try offer(lineID: lineID)
        _ = await model.saveReviewedOffer(original, journeyID: journeyID, original: nil)
        var firstEdit = original; firstEdit.retailerResponse = "No replacement"
        _ = await model.saveReviewedOffer(firstEdit, journeyID: journeyID, original: original)
        let before = model.journey
        var staleEdit = original; staleEdit.householdPreference = "Stale overwrite"
        let stale = await model.saveReviewedOffer(staleEdit, journeyID: journeyID, original: original)
        let wrong = await model.saveReviewedOffer(firstEdit, journeyID: UUID(), original: firstEdit)
        let collision = await model.saveReviewedOffer(staleEdit, journeyID: journeyID, original: nil)
        let changedIdentity = await model.saveReviewedOffer(try offer(lineID: lineID), journeyID: journeyID, original: firstEdit)
        XCTAssertFalse(stale); XCTAssertFalse(wrong); XCTAssertFalse(collision); XCTAssertFalse(changedIdentity)
        XCTAssertEqual(model.journey, before)
        let new = try offer(lineID: lineID)
        let saved = await model.saveReviewedOffer(new, journeyID: journeyID, original: nil)
        XCTAssertTrue(saved); XCTAssertEqual(model.journey?.offers.map(\.id), [original.id, new.id])
        // A route switch cannot edit the original journey even if the old offer still exists.
        let switched = await model.startNextShop(accept: [])
        XCTAssertTrue(switched)
        let oldRoute = await model.saveReviewedOffer(staleEdit, journeyID: journeyID, original: firstEdit)
        XCTAssertFalse(oldRoute)
    }

    @MainActor func testFailedPersistenceKeepsPriorOfferAndBlocksFurtherChanges() async throws {
        let url = location(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try ComparisonStore(url: url), model = try await placed(store: store)
        let journeyID = try XCTUnwrap(model.journey?.id), lineID = try XCTUnwrap(model.journey?.pickup?.orderLines.first?.id)
        let original = try offer(lineID: lineID)
        _ = await model.saveReviewedOffer(original, journeyID: journeyID, original: nil)
        try await store.close()
        var updated = original; updated.retailerResponse = "New response"
        let failed = await model.saveReviewedOffer(updated, journeyID: journeyID, original: original)
        XCTAssertFalse(failed); XCTAssertTrue(model.hasPendingSave)
        XCTAssertEqual(model.journey?.offers, [original])
        let blocked = await model.saveReviewedOffer(try offer(lineID: lineID), journeyID: journeyID, original: nil)
        let replay = await model.retrySave()
        XCTAssertFalse(blocked); XCTAssertFalse(replay); XCTAssertEqual(model.journey?.offers, [original])
        let reopened = PickupModel(databaseURL: url); await reopened.load()
        XCTAssertEqual(reopened.journey?.offers, [original])
    }

    @MainActor func testCopyEventsRequireExactReviewedOfferAndJourneyAndReplayOnce() async throws {
        let url = location(); defer { try? FileManager.default.removeItem(at: url) }
        let store = try ComparisonStore(url: url), model = try await placed(store: store)
        let journeyID = try XCTUnwrap(model.journey?.id), lineID = try XCTUnwrap(model.journey?.pickup?.orderLines.first?.id)
        let original = try offer(lineID: lineID)
        _ = await model.saveReviewedOffer(original, journeyID: journeyID, original: nil)
        let action = PickupOfferAction(id: UUID(), offerID: original.id, kind: .copyAttempted, occurredAt: now)
        let first = await model.recordReviewedOfferAction(action, offer: original, journeyID: journeyID)
        let again = await model.recordReviewedOfferAction(action, offer: original, journeyID: journeyID)
        let wrong = await model.recordReviewedOfferAction(action, offer: original, journeyID: UUID())
        XCTAssertTrue(first); XCTAssertTrue(again); XCTAssertFalse(wrong)
        var updated = original; updated.householdPreference = "Changed"
        _ = await model.saveReviewedOffer(updated, journeyID: journeyID, original: original)
        let stale = await model.recordReviewedOfferAction(PickupOfferAction(id: UUID(), offerID: original.id, kind: .copied, occurredAt: now), offer: original, journeyID: journeyID)
        XCTAssertFalse(stale); XCTAssertEqual(model.journey?.offerActions, [action])
    }

    func testCeilingEvidenceNeverConvertsUnknownToZeroOrConditionalToAffordable() throws {
        let limit = Money(minorUnits: 500)
        XCTAssertEqual(try PickupOfferReview.assess(price: .exact(limit), ceiling: limit), .within)
        XCTAssertEqual(try PickupOfferReview.assess(price: .exact(Money(minorUnits: 501)), ceiling: limit), .over)
        XCTAssertEqual(try PickupOfferReview.assess(price: .bounded(lower: .zero, upper: limit, reason: "Range"), ceiling: limit), .within)
        XCTAssertEqual(try PickupOfferReview.assess(price: .bounded(lower: Money(minorUnits: 501), upper: Money(minorUnits: 800), reason: "Range"), ceiling: limit), .over)
        XCTAssertEqual(try PickupOfferReview.assess(price: .bounded(lower: limit, upper: Money(minorUnits: 800), reason: "Range"), ceiling: limit), .conditional)
        XCTAssertEqual(try PickupOfferReview.assess(price: .unknown(reason: "Awaiting store"), ceiling: limit), .unknown)
        XCTAssertEqual(try PickupOfferReview.assess(price: .unknown(reason: "Awaiting store"), ceiling: nil), .noCeiling)
        XCTAssertThrowsError(try PickupOfferReview.assess(price: .exact(Money(minorUnits: -1)), ceiling: nil))
        XCTAssertThrowsError(try PickupOfferReview.assess(price: .bounded(lower: limit, upper: .zero, reason: "Range"), ceiling: nil))
        XCTAssertThrowsError(try PickupOfferReview.assess(price: .unknown(reason: " "), ceiling: limit))
        XCTAssertThrowsError(try PickupOfferReview.assess(price: .exact(.zero), ceiling: Money(minorUnits: -1)))
    }

    func testValidationRejectsIncompatibleExcessiveAndUnboundedEvidence() throws {
        let lineID = UUID(), ordered = quantity(8)
        XCTAssertNoThrow(try PickupOfferReview.validate(offer(lineID: lineID), ordered: ordered))
        XCTAssertThrowsError(try PickupOfferReview.validate(offer(lineID: lineID, remaining: 9), ordered: ordered))
        XCTAssertThrowsError(try PickupOfferReview.validate(offer(lineID: lineID, unit: .gram), ordered: ordered))
        XCTAssertThrowsError(try PickupOfferReview.validate(offer(lineID: lineID, remaining: 1_000_000_001), ordered: quantity(2_000_000_000)))
        XCTAssertThrowsError(try PickupOfferReview.validate(offer(lineID: lineID, price: .exact(Money(minorUnits: 1_000_000_000_001))), ordered: ordered))
        var oversized = try offer(lineID: lineID); oversized.householdPreference = String(repeating: "x", count: 2049)
        XCTAssertThrowsError(try PickupOfferReview.validate(oversized, ordered: ordered))
        // Same-dimension explicit unit conversion is permitted, never count-to-mass guessing.
        XCTAssertNoThrow(try PickupOfferReview.validate(offer(lineID: lineID, remaining: 1, unit: .kilogram), ordered: quantity(2_000, .gram)))
        let valid = try offer(lineID: lineID)
        func withQuantities(required: Quantity, remaining: Quantity) -> PickupOffer {
            PickupOffer(id: valid.id, lineID: lineID, replacement: valid.replacement, required: required,
                remainingOriginal: remaining, price: valid.price, ceiling: valid.ceiling,
                deadline: valid.deadline, fallback: valid.fallback, householdPreference: "", retailerResponse: "")
        }
        let maximum = String(repeating: "é", count: 1_024)
        let atLimit = Quantity(amount: try Rational(8), unit: .count, originalLiteral: maximum)
        let overLimit = Quantity(amount: try Rational(8), unit: .count, originalLiteral: maximum + "x")
        XCTAssertNoThrow(try PickupOfferReview.validate(withQuantities(required: atLimit, remaining: atLimit), ordered: atLimit))
        XCTAssertThrowsError(try PickupOfferReview.validate(valid, ordered: overLimit))
        XCTAssertThrowsError(try PickupOfferReview.validate(withQuantities(required: overLimit, remaining: valid.remainingOriginal), ordered: ordered))
        XCTAssertThrowsError(try PickupOfferReview.validate(withQuantities(required: valid.required, remaining: overLimit), ordered: ordered))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any])
        var remaining = try XCTUnwrap(json["remainingOriginal"] as? [String: Any])
        remaining["amount"] = ["numerator": -1, "denominator": 1]
        json["remainingOriginal"] = remaining
        XCTAssertThrowsError(try JSONDecoder().decode(PickupOffer.self, from: JSONSerialization.data(withJSONObject: json)))
        XCTAssertThrowsError(try RetailerDeadline(cutoff: .distantFuture, timeZoneID: "Not/AZone"))
        XCTAssertThrowsError(try RetailerDeadline(cutoff: Date(timeIntervalSince1970: .infinity), timeZoneID: "UTC"))
    }
}
