import XCTest
import Combine
import CoreDomain
import DeviceSurfaces
import UserNotifications
@testable import RoomInTheCart

#if DEBUG
@MainActor final class ContextualReminderTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_664_000)
    private struct Fixture {
        let directory: URL
        let ledger: LedgerModel
        let pickup: PickupModel
        let household: HouseholdModel
        let access: WorkspaceAccess
        let surfaces: DeviceSurfacesComposition
    }

    private func fixture(clock: (() -> Date)? = nil, date: Date? = nil, reminderScheduler: (any NotificationScheduling)? = nil) async throws -> Fixture {
        let now = date ?? self.now
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"), clock: { now })
        await ledger.open()
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"), clock: { now })
        let shopID = UUID(), lineID = UUID()
        let quantity = Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2")
        let line = BasketLine(id: lineID, name: "Wraps", quantity: quantity, expectedCost: .exact(.zero))
        let checkout = CheckoutContext(storeID: "Market", branchID: "Main", mode: .pickup, slot: "Evening",
            commitmentsID: shopID, observedAt: now, source: "Reviewed quote")
        let started = await pickup.start(from: [line], shopID: shopID, context: checkout)
        let quoted = await pickup.setQuote(CheckoutQuote(scope: .wholeCheckout, context: checkout, pricing: .inclusiveTotal(.exact(.zero))), cap: nil)
        let frozen = await pickup.freeze()
        let placed = await pickup.reportPlaced()
        XCTAssertTrue(started && quoted && frozen && placed)
        let offer = PickupOffer(id: UUID(), lineID: lineID, replacement: "Large wraps", required: quantity,
            remainingOriginal: Quantity(amount: .zero, unit: .count, originalLiteral: "0"), price: .exact(.zero), ceiling: nil,
            deadline: try RetailerDeadline(cutoff: now.addingTimeInterval(86_400), timeZoneID: "America/New_York"),
            fallback: "Leave unresolved", householdPreference: "", retailerResponse: "")
        let saved = await pickup.change {
            $0.offers = [offer]
            $0.deferred = [DeferredPickupNeed(id: UUID(), sourceShopID: shopID, line: line)]
        }
        XCTAssertTrue(saved)
        let suite = "ContextualReminderTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults)
        let household = HouseholdModel(outboxURL: directory.appendingPathComponent("household.json"))
        let surfaces = DeviceSurfacesComposition(directory: directory.appendingPathComponent("surfaces"), clock: clock ?? { now },
            launchArguments: ["--ui-testing"], reminderScheduler: reminderScheduler)
        surfaces.bind(ledger: ledger, pickup: pickup, household: household, access: access)
        await surfaces.foreground()
        await settle { surfaces.reminderTargets.count == 2 }
        // Composition owns asynchronous SQLite actors without a public close port.
        // Keep these private simulator temporary files until process/container cleanup.
        return Fixture(directory: directory, ledger: ledger, pickup: pickup, household: household, access: access, surfaces: surfaces)
    }

    func testContextualOpeningKeepsTypedIdentityAndCreatesNoReminderOrShopMutation() async throws {
        let f = try await fixture()
        let before = try XCTUnwrap(f.pickup.journey)
        for target in f.surfaces.reminderTargets {
            let request = ContextualReminderRequest(target: target.target, sourceRevision: before.revision, sourceSavedAt: before.savedAt)
            XCTAssertEqual(request.resolve(in: f.surfaces.reminderTargets, at: now), target)
            let initialExpiry = try await f.surfaces.initialReminderExpiry(target)
            XCTAssertEqual(initialExpiry, target.cutoff ?? now.addingTimeInterval(86_400))
            async let opening = f.surfaces.reminderContext(target, expiresAt: now.addingTimeInterval(172_800))
            async let reopening = f.surfaces.reminderContext(target, expiresAt: now.addingTimeInterval(172_800))
            let (first, reopened) = try await (opening, reopening)
            XCTAssertEqual(first.reminderID, reopened.reminderID)
            XCTAssertEqual(first.routeHandle, reopened.routeHandle)
            XCTAssertEqual(first.targetID, target.id)
            XCTAssertEqual(first.sourceRevision, before.revision)
            XCTAssertEqual(first.personaID, f.access.localActorID)
            XCTAssertEqual(first.initialQuietHours, try QuietHours(startMinute: 22 * 60, endMinute: 7 * 60))
            switch target.target {
            case .offer: XCTAssertEqual(first.subject, .offer); XCTAssertEqual(first.cutoff, target.cutoff); XCTAssertEqual(first.expiresAt, target.cutoff)
            case .deferral: XCTAssertEqual(first.subject, .deferral); XCTAssertNil(first.cutoff); XCTAssertEqual(first.expiresAt, now.addingTimeInterval(172_800))
            case .shop: XCTFail("A general shopping list cannot be a deadline reminder")
            }
            let unscheduled = try await f.surfaces.reminders?.current(first.reminderID)
            XCTAssertNil(unscheduled)
        }
        let stored = try await f.surfaces.reminderStore?.all()
        XCTAssertEqual(stored?.count, 0)
        XCTAssertEqual(f.pickup.journey, before)
    }

    func testNewReminderSuggestsAUsableMinuteBeforeAShortDeadline() async throws {
        var currentTime = now
        let f = try await fixture(clock: { currentTime })
        let offer = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff != nil })
        let cutoff = try XCTUnwrap(offer.cutoff)
        currentTime = cutoff.addingTimeInterval(-20 * 60)
        let offerContext = try await f.surfaces.reminderContext(offer, expiresAt: cutoff)
        XCTAssertGreaterThan(offerContext.initialFireAt, currentTime)
        XCTAssertLessThan(offerContext.initialFireAt, cutoff)

        let deferral = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff == nil })
        // Only one whole minute falls between these two instants.
        currentTime = cutoff.addingTimeInterval(-15)
        let expiry = cutoff.addingTimeInterval(15)
        let deferralContext = try await f.surfaces.reminderContext(deferral, expiresAt: expiry)
        XCTAssertEqual(deferralContext.initialFireAt, cutoff)
        // A reminder at the exact expiry would arrive too late.
        do {
            _ = try await f.surfaces.reminderContext(deferral, expiresAt: cutoff)
            XCTFail("Review must explain when no selectable minute is left")
        } catch SurfaceError.expired {}
        let records = try await f.surfaces.reminderStore?.all()
        XCTAssertEqual(records?.count, 0)
    }

    func testContextualResolutionRejectsOtherWorkspaceShopKindRevisionAndPassedCutoff() async throws {
        let f = try await fixture()
        let target = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff != nil })
        let journey = try XCTUnwrap(f.pickup.journey)
        let workspace = try XCTUnwrap(f.pickup.sourceWorkspaceID)
        let requests: [ContextualReminderRequest] = [
            .init(target: .offer(workspaceID: UUID(), journeyID: journey.id, offerID: target.id), sourceRevision: journey.revision, sourceSavedAt: journey.savedAt),
            .init(target: .offer(workspaceID: workspace, journeyID: UUID(), offerID: target.id), sourceRevision: journey.revision, sourceSavedAt: journey.savedAt),
            .init(target: .deferral(workspaceID: workspace, journeyID: journey.id, needID: target.id), sourceRevision: journey.revision, sourceSavedAt: journey.savedAt),
            .init(target: target.target, sourceRevision: journey.revision - 1, sourceSavedAt: journey.savedAt)
        ]
        for request in requests { XCTAssertNil(request.resolve(in: f.surfaces.reminderTargets, at: now)) }
        let exact = ContextualReminderRequest(target: target.target, sourceRevision: journey.revision, sourceSavedAt: journey.savedAt)
        XCTAssertNil(exact.resolve(in: [target, target], at: now))
        XCTAssertNil(exact.resolve(in: f.surfaces.reminderTargets, at: try XCTUnwrap(target.cutoff)))
    }

    func testEmptyInboxStillNotifiesReminderListWhenPickupRevisionAndOfferStatusChange() async throws {
        let f = try await fixture()
        let original = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff != nil })
        XCTAssertTrue(f.surfaces.entries.isEmpty)
        var observed: [[SurfaceReminderTarget]] = []
        let observation = f.surfaces.objectWillChange.sink { _ in
            observed.append(f.surfaces.reminderTargets)
        }
        defer { observation.cancel() }

        let edited = await f.pickup.change { $0.offers[0].householdPreference = "Check the new source" }
        XCTAssertTrue(edited)
        let revision = try XCTUnwrap(f.pickup.journey?.revision)
        XCTAssertNotEqual(revision, original.revision)
        await settle { observed.contains { rows in
            rows.contains { $0.target == original.target && $0.revision == revision }
        } }
        observed.removeAll()
        let answered = await f.pickup.change { $0.offers[0].retailerResponse = "Confirmed" }
        XCTAssertTrue(answered)
        await settle { observed.contains { rows in
            rows.count == 1 && rows.first?.cutoff == nil
        } }
        XCTAssertTrue(f.surfaces.entries.isEmpty)
    }

    func testAnsweredOfferLeavesReminderListWhileUnrelatedLedgerSaveIsPending() async throws {
        let f = try await fixture()
        let pending = await f.ledger.startShop(title: "Other trip", authorize: { !f.ledger.hasPendingSave })
        XCTAssertFalse(pending)
        XCTAssertTrue(f.ledger.hasPendingSave)
        XCTAssertTrue(f.surfaces.reminderTargets.contains { $0.cutoff != nil })
        var observedRemoval = false
        let observation = f.surfaces.objectWillChange.sink { _ in
            let rows = f.surfaces.reminderTargets
            if rows.count == 1 && rows.first?.cutoff == nil { observedRemoval = true }
        }
        defer { observation.cancel() }
        let answered = await f.pickup.change { $0.offers[0].retailerResponse = "Confirmed" }
        XCTAssertTrue(answered)
        await settle { observedRemoval }
        XCTAssertTrue(f.ledger.hasPendingSave)
        XCTAssertTrue(f.surfaces.entries.isEmpty)
    }

    func testReminderListRechecksCutoffWithoutAPickupEdit() async throws {
        var currentTime = now
        let f = try await fixture(clock: { currentTime })
        let offer = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff != nil })
        let cutoff = try XCTUnwrap(offer.cutoff)
        var notified = false
        let observation = f.surfaces.objectWillChange.sink { _ in
            if currentTime >= cutoff { notified = true }
        }
        defer { observation.cancel() }
        currentTime = cutoff
        await f.surfaces.sourceDidChange()
        await settle { notified }
        XCTAssertEqual(f.pickup.journey?.revision, offer.revision)
        XCTAssertTrue(f.surfaces.entries.isEmpty)
    }

    func testEditedSourceAndLockedWorkspaceInvalidatePreviouslyReviewedReminder() async throws {
        let f = try await fixture()
        let target = try XCTUnwrap(f.surfaces.reminderTargets.first)
        let context = try await f.surfaces.reminderContext(target, expiresAt: now.addingTimeInterval(172_800))
        XCTAssertNotNil(f.surfaces.reminderAuthorization(target))
        let changed = await f.pickup.change { $0.offers[0].householdPreference = "Review again" }
        XCTAssertTrue(changed)
        XCTAssertNil(f.surfaces.reminderAuthorization(target))
        do { _ = try await f.surfaces.reminderContext(target, expiresAt: context.expiresAt); XCTFail("Stale source must require a fresh review") }
        catch {}
        f.access.protect()
        XCTAssertTrue(f.surfaces.reminderTargets.isEmpty)
        XCTAssertNil(f.surfaces.reminderAuthorization(target))
    }

    func testQuietHourEditsKeepExactLocalMinutesAcrossMidnight() throws {
        let saved = try QuietHours(startMinute: 22 * 60 + 45, endMinute: 7 * 60 + 15)
        var draft = ReminderQuietHoursDraft(saved)
        XCTAssertEqual(try draft.interval(), saved)
        XCTAssertEqual(try ReminderQuietHoursDraft(nil).interval(), try QuietHours(startMinute: 22 * 60, endMinute: 7 * 60))

        draft.end = draft.end.addingTimeInterval(86_400 + 60)
        let edited = try draft.interval()
        XCTAssertTrue(edited.contains(hour: 7, minute: 15))
        XCTAssertFalse(edited.contains(hour: 7, minute: 16))
        XCTAssertFalse(edited.contains(hour: 22, minute: 44))
        XCTAssertTrue(edited.contains(hour: 22, minute: 45))
        draft.start = draft.end
        XCTAssertThrowsError(try draft.interval())
    }

    func testExplicitSaveDeniedAndOffRemainSeparateFromPendingOfferAndDeferral() async throws {
        let f = try await fixture()
        let target = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff == nil })
        let before = f.pickup.journey
        // The live app coordinator uses the system clock. Choose a future instant
        // against that clock while keeping the source fixture's dates deterministic.
        let schedulingNow = Date()
        let context = try await f.surfaces.reminderContext(target, expiresAt: schedulingNow.addingTimeInterval(172_800))
        let coordinator = try XCTUnwrap(f.surfaces.reminders)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: schedulingNow.addingTimeInterval(3600))
        let local = CivilReminderTime(year: try XCTUnwrap(parts.year), month: try XCTUnwrap(parts.month), day: try XCTUnwrap(parts.day),
            hour: try XCTUnwrap(parts.hour), minute: try XCTUnwrap(parts.minute), timeZoneID: "UTC", confirmedGMTOffset: 0)
        let intent = try ReminderIntent(id: context.reminderID, personaID: context.personaID, targetID: context.targetID,
            subject: context.subject, sourceRevision: context.sourceRevision, routeHandle: context.routeHandle,
            localTime: local, expiresAt: context.expiresAt, language: .english, now: schedulingNow)
        // The test runtime never invokes an OS authorization or notification API.
        let denied = try await coordinator.save(intent, expectedVersion: nil, requestPermission: true)
        XCTAssertEqual(denied.status, .denied)
        let reopened = try await f.surfaces.reminderContext(target, expiresAt: context.expiresAt)
        XCTAssertEqual(reopened.timeZoneID, local.timeZoneID)
        XCTAssertEqual(reopened.initialFireAt, intent.fireAt)
        XCTAssertNil(reopened.initialQuietHours)
        XCTAssertEqual(reopened.expectedVersion, denied.version)

        // Reopen a saved interval that crosses midnight with non-hour boundaries.
        let quiet = try QuietHours(startMinute: 22 * 60 + 45, endMinute: 7 * 60 + 15)
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: schedulingNow))
        let day = calendar.dateComponents([.year, .month, .day], from: tomorrow)
        let noon = CivilReminderTime(year: try XCTUnwrap(day.year), month: try XCTUnwrap(day.month),
            day: try XCTUnwrap(day.day), hour: 12, minute: 0, timeZoneID: "UTC", confirmedGMTOffset: 0)
        let edit = try ReminderIntent(id: intent.id, personaID: intent.personaID, targetID: intent.targetID,
            subject: intent.subject, sourceRevision: intent.sourceRevision, routeHandle: intent.routeHandle,
            localTime: noon, expiresAt: intent.expiresAt, quietHours: quiet, language: .english, now: schedulingNow)
        let updated = try await coordinator.save(edit, expectedVersion: denied.version, requestPermission: false)
        let afterEdit = try await f.surfaces.reminderContext(target, expiresAt: context.expiresAt)
        let initialExpiry = try await f.surfaces.initialReminderExpiry(target)
        XCTAssertEqual(initialExpiry, edit.expiresAt)
        let revisedExpiry = initialExpiry.addingTimeInterval(3600)
        let revised = try await f.surfaces.reminderContext(target, expiresAt: revisedExpiry)
        XCTAssertEqual(revised.expiresAt, revisedExpiry)
        let stillSaved = try await coordinator.current(intent.id)
        XCTAssertEqual(stillSaved, updated, "Reviewing another expiry must leave the persisted reminder alone")
        XCTAssertEqual(afterEdit.expectedVersion, updated.version)
        XCTAssertEqual(try ReminderQuietHoursDraft(afterEdit.initialQuietHours).interval(), quiet)
        try await coordinator.cancel(intent.id)
        let cancelled = try await coordinator.current(intent.id)
        XCTAssertEqual(cancelled?.status, .cancelled)
        XCTAssertEqual(f.pickup.journey, before)
        XCTAssertEqual(f.pickup.journey?.deferred.first?.status, "review")
        XCTAssertEqual(f.pickup.journey?.offers.first?.retailerResponse, "")
    }

    func testAcceptedNextShopRetiresPreviousContextualTargetsWithoutChangingOldPurchase() async throws {
        let f = try await fixture()
        let previous = try XCTUnwrap(f.pickup.journey)
        let target = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.cutoff == nil })
        let originalOrder = previous.pickup
        let created = await f.pickup.startNextShop(accept: [], sourceID: previous.id, sourceRevision: previous.revision)
        XCTAssertTrue(created)
        XCTAssertNil(f.surfaces.reminderAuthorization(target))
        XCTAssertTrue(f.surfaces.reminderTargets.allSatisfy { $0.target != target.target })
        XCTAssertEqual(f.pickup.journeys.first { $0.id == previous.id }?.pickup, originalOrder)
        XCTAssertNil(f.pickup.journey?.pickup)
    }

    func testLaunchDelegateBuffersOnlyTheValidatedDefaultActionUntilBinding() {
        let delegate = SurfaceNotificationDelegate(), handle = RouteHandle.random()
        delegate.acceptTap(actionIdentifier: UNNotificationDefaultActionIdentifier, userInfo: ["surfaceHandle": handle.rawValue])
        delegate.acceptTap(actionIdentifier: "dismiss", userInfo: ["surfaceHandle": RouteHandle.random().rawValue])
        delegate.acceptTap(actionIdentifier: UNNotificationDefaultActionIdentifier,
                           userInfo: ["surfaceHandle": RouteHandle.random().rawValue, "extra": "value"])
        var received: [RouteHandle] = []
        delegate.bind { received.append($0) }
        delegate.bind { received.append($0) }
        XCTAssertEqual(received, [handle])
    }

    func testTapWaitsForForegroundAndOpensTheUnchangedOfferAfterCutoff() async throws {
        var currentTime = now
        let f = try await fixture(clock: { currentTime })
        let intent = try await storedOfferReminder(in: f)
        let before = try XCTUnwrap(f.pickup.journey)
        f.surfaces.background()
        currentTime = try XCTUnwrap(intent.cutoff).addingTimeInterval(30)
        f.surfaces.receiveReminderTap(intent.routeHandle)
        XCTAssertNil(f.surfaces.destination)
        await f.surfaces.foreground()
        await settle { f.surfaces.destination != nil }
        guard case .offer(let route) = f.surfaces.destination else {
            return XCTFail("The queued notification should open the unchanged offer after cutoff")
        }
        XCTAssertEqual(route.journeyID, before.id)
        XCTAssertEqual(route.offerID, intent.targetID)
        XCTAssertEqual(f.pickup.journey, before, "Opening a late offer must not report a fill")
    }

    func testOfferReminderCanOnlyEditItsExactUnansweredOfferWithinTheReviewedRevisionAndCutoff() async throws {
        var currentTime = now
        let f = try await fixture(clock: { currentTime })
        let original = try XCTUnwrap(f.pickup.journey?.offers.first)
        let similar = PickupOffer(id: UUID(), lineID: original.lineID, replacement: original.replacement,
            required: original.required, remainingOriginal: original.remainingOriginal, price: original.price, ceiling: nil,
            deadline: original.deadline, fallback: "", householdPreference: "", retailerResponse: "")
        let added = await f.pickup.change { $0.offers.append(similar) }
        XCTAssertTrue(added)
        let before = try XCTUnwrap(f.pickup.journey)
        let reminder = try await storedOfferReminder(in: f)
        f.surfaces.receiveReminderTap(reminder.routeHandle)
        await settle { f.surfaces.destination != nil }
        guard case .offer(let route) = f.surfaces.destination else { return XCTFail("Open the exact reminded offer") }
        XCTAssertEqual(route.offerID, original.id)
        XCTAssertEqual(f.surfaces.actionableOffer(for: route), original)
        currentTime = original.deadline.cutoff
        XCTAssertNil(f.surfaces.actionableOffer(for: route))
        var answer = original
        answer.retailerResponse = "Answered"
        let afterCutoff = await f.pickup.saveReviewedOffer(answer, journeyID: before.id, original: original,
            authorize: { f.surfaces.actionableOffer(for: route) == original })
        XCTAssertFalse(afterCutoff)
        XCTAssertEqual(f.pickup.journey, before)
        currentTime = now
        let unrelated = await f.pickup.change { $0.deferred.removeAll() }
        XCTAssertTrue(unrelated)
        XCTAssertNil(f.surfaces.actionableOffer(for: route))
        XCTAssertEqual(f.surfaces.offerJourney(for: route)?.offers, before.offers)

        let answered = await f.pickup.saveReviewedOffer(answer, journeyID: before.id, original: original)
        XCTAssertTrue(answered)
        let latest = try XCTUnwrap(f.surfaces.offerJourney(for: route))
        let current = SurfaceOfferRoute(workspaceID: route.workspaceID, journeyID: route.journeyID,
            offerID: original.id, sourceRevision: latest.revision, persona: route.persona, generation: route.generation)
        XCTAssertNotNil(latest.unfilledOffers(at: now).first { $0.id == original.id })
        XCTAssertNil(f.surfaces.actionableOffer(for: current))
        XCTAssertFalse(f.surfaces.reminderTargets.contains { $0.id == original.id })
        XCTAssertTrue(f.surfaces.reminderTargets.contains { $0.id == similar.id })
        let removed = await f.pickup.change { $0.offers.removeAll { $0.id == original.id } }
        XCTAssertTrue(removed)
        XCTAssertNil(f.surfaces.actionableOffer(for: current))
        f.access.protect()
        XCTAssertNil(f.surfaces.offerJourney(for: route))
    }

    func testQueuedTapCannotOpenChangedOfferOrExposeItWhileLocked() async throws {
        let f = try await fixture()
        let intent = try await storedOfferReminder(in: f)
        f.surfaces.background()
        f.surfaces.receiveReminderTap(intent.routeHandle)
        let edited = await f.pickup.change { $0.offers[0].householdPreference = "Review the changed offer" }
        XCTAssertTrue(edited)
        await f.surfaces.foreground()
        await settle { f.surfaces.destination != nil }
        guard case .unavailable = f.surfaces.destination else { return XCTFail("The stale offer revision opened") }

        let current = try await storedOfferReminder(in: f)
        f.access.protect()
        f.surfaces.background()
        f.surfaces.receiveReminderTap(current.routeHandle)
        await f.surfaces.foreground()
        XCTAssertFalse(f.surfaces.privateAuthorized)
        XCTAssertNil(f.surfaces.destination)
    }

    func testObservedOrderLineCannotBeReopenedAsAnUnknownFill() async throws {
        let f = try await fixture()
        let intent = try await storedOfferReminder(in: f)
        let line = try XCTUnwrap(f.pickup.journey?.pickup?.orderLines.first)
        let key = ReceiptKey(sourceEventID: "observed", orderLineID: line.id, branchID: "Main", segmentID: "first")
        let received = await f.pickup.receive(ReceiptFragment(key: key, itemName: "Wraps",
            received: Quantity(amount: try Rational(1), unit: .count, originalLiteral: "1"), disposition: .partial, receivedAt: now), usable: nil)
        XCTAssertTrue(received)
        XCTAssertFalse(f.surfaces.reminderTargets.contains { $0.id == intent.targetID })
        f.surfaces.receiveReminderTap(intent.routeHandle)
        await settle { f.surfaces.destination != nil }
        guard case .unavailable = f.surfaces.destination else { return XCTFail("A known fill opened as an unknown offer") }
    }

    func testConfirmedReminderSurvivesBackgroundDuringOSRegistration() async throws {
        let (f, intent, scheduler, saving) = try await confirmOfferReminder()
        f.surfaces.background()
        f.household.lock()
        XCTAssertTrue(f.surfaces.reminderTargets.isEmpty)
        await scheduler.release()
        let saved = try await saving.value
        XCTAssertEqual(saved.intent, intent)
        XCTAssertEqual(saved.status, .scheduled)
        let pending = await scheduler.pending
        XCTAssertEqual(pending, ReminderNotification(intent))
    }

    func testConfirmedReminderIsWithdrawnWhenOfferChangesDuringOSRegistration() async throws {
        let (f, intent, scheduler, saving) = try await confirmOfferReminder()
        f.surfaces.background()
        let changed = await f.pickup.change { $0.offers[0].householdPreference = "New source revision" }
        XCTAssertTrue(changed)
        await scheduler.release()
        do { _ = try await saving.value; XCTFail("The original offer revision changed") }
        catch { XCTAssertEqual(error as? SurfaceError, .stale) }
        let pending = await scheduler.pending
        XCTAssertNil(pending)
        let saved = try await f.surfaces.reminderStore?.get(intent.id)
        XCTAssertEqual(saved?.status, .cancelled)
    }

    private func confirmOfferReminder() async throws -> (Fixture, ReminderIntent, PausedReminderScheduler, Task<SavedReminder, Error>) {
        let date = Date(), scheduler = PausedReminderScheduler()
        let fixture = try await fixture(date: date, reminderScheduler: scheduler)
        let (target, intent) = try await offerReminder(in: fixture, now: date)
        let generation = try XCTUnwrap(fixture.surfaces.reminderAuthorization(target))
        let authorization = try XCTUnwrap(fixture.surfaces.authorizeReminderSave(target, reviewedGeneration: generation))
        let coordinator = try XCTUnwrap(fixture.surfaces.reminders)
        let saving = Task {
            try await coordinator.save(intent, expectedVersion: nil, requestPermission: true, authorized: authorization)
        }
        try await scheduler.waitUntilAdding()
        return (fixture, intent, scheduler, saving)
    }

    private func storedOfferReminder(in fixture: Fixture) async throws -> ReminderIntent {
        let (_, intent) = try await offerReminder(in: fixture, now: now)
        let store = try XCTUnwrap(fixture.surfaces.reminderStore)
        _ = try await store.put(intent, expectedVersion: nil, now: now)
        return intent
    }

    private func offerReminder(in fixture: Fixture, now: Date) async throws -> (SurfaceReminderTarget, ReminderIntent) {
        let target = try XCTUnwrap(fixture.surfaces.reminderTargets.first { $0.cutoff != nil })
        let context = try await fixture.surfaces.reminderContext(target, expiresAt: now.addingTimeInterval(86_400))
        let utc = Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: now.addingTimeInterval(3600))
        let time = CivilReminderTime(year: try XCTUnwrap(utc.year), month: try XCTUnwrap(utc.month), day: try XCTUnwrap(utc.day),
            hour: try XCTUnwrap(utc.hour), minute: try XCTUnwrap(utc.minute), timeZoneID: "UTC")
        let intent = try ReminderIntent(id: context.reminderID, personaID: context.personaID, targetID: context.targetID,
            subject: .offer, sourceRevision: context.sourceRevision, routeHandle: context.routeHandle, localTime: time,
            expiresAt: context.expiresAt, cutoff: context.cutoff, language: .english, now: now)
        return (target, intent)
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), "Device surfaces did not finish loading their durable source identities")
    }
}

private actor PausedReminderScheduler: NotificationScheduling {
    private var adding: CheckedContinuation<Void, Never>?
    private var paused = false
    private(set) var pending: ReminderNotification?

    func permission() -> NotificationPermission { .authorized }
    func requestPermission() -> Bool { true }
    func add(_ notification: ReminderNotification) async throws {
        if !paused {
            paused = true
            await withCheckedContinuation { adding = $0 }
        }
        pending = notification
    }
    func remove(_ identifiers: [String]) {
        if let pending, identifiers.contains(pending.identifier) { self.pending = nil }
    }
    func waitUntilAdding() async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while adding == nil {
            guard ContinuousClock.now < deadline else { throw SurfaceError.unavailable }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    func release() { adding?.resume(); adding = nil }
}
#endif

#if DEBUG
extension ContextualReminderTests {
    func testRetainedFutureReceiptKeepsOfferAndReminderPendingUntilItsActualInstant() async throws {
        var currentTime = now
        let f = try await fixture(clock: { currentTime })
        let line = try XCTUnwrap(f.pickup.journey?.pickup?.orderLines.first)
        let offer = try XCTUnwrap(f.pickup.journey?.offers.first)
        let arrivalAt = now.addingTimeInterval(7200)
        let key = ReceiptKey(sourceEventID: "retained-future-delivery", orderLineID: line.id, branchID: line.branchID, segmentID: "one")
        let receipt = ReceiptFragment(key: key, itemName: line.name,
            received: Quantity(amount: try Rational(1), unit: .count, originalLiteral: "1"), disposition: .partial, receivedAt: arrivalAt)
        // Simulate a structurally valid old/imported receipt. This intentionally
        // does not use the new-write arrival API or manufacture a usable amount.
        let imported = await f.pickup.change { value in
            guard var pickup = value.pickup else { throw PickupError.invalidEvidence }
            try pickup.receive(receipt)
            value.pickup = pickup
        }
        XCTAssertTrue(imported)
        await f.surfaces.sourceDidChange()
        XCTAssertEqual(f.pickup.journey?.nextUnfilledOffer(at: currentTime)?.id, offer.id)
        XCTAssertTrue(f.surfaces.reminderTargets.contains { $0.id == offer.id })
        let intent = try await storedOfferReminder(in: f)
        let target = try XCTUnwrap(f.surfaces.reminderTargets.first { $0.id == offer.id })
        XCTAssertNotNil(f.surfaces.reminderAuthorization(target))
        let before = try XCTUnwrap(f.pickup.journey)

        f.surfaces.background()
        f.surfaces.receiveReminderTap(intent.routeHandle)
        await f.surfaces.foreground()
        await settle { f.surfaces.destination != nil }
        guard case .offer(let route) = f.surfaces.destination else {
            return XCTFail("A retained future receipt prematurely suppressed the pending offer reminder")
        }
        XCTAssertEqual(route.journeyID, before.id); XCTAssertEqual(route.offerID, offer.id)
        let pending = try await f.surfaces.reminderStore?.get(intent.id)
        XCTAssertEqual(pending?.intent, intent, "Reconciliation must retain this exact reminder before the observed arrival instant")
        XCTAssertNotEqual(pending?.status, .cancelled)
        XCTAssertEqual(f.pickup.journey, before)
        XCTAssertEqual(before.nextUnfilledOffer(at: arrivalAt.addingTimeInterval(-0.001))?.id, offer.id)
        XCTAssertNil(before.nextUnfilledOffer(at: arrivalAt))

        // An actual partial arrival retires the unknown-fill offer at the
        // boundary; this does not claim that its food was confirmed usable.
        f.surfaces.background()
        currentTime = arrivalAt
        f.surfaces.receiveReminderTap(intent.routeHandle)
        await f.surfaces.foreground()
        await settle { f.surfaces.destination != nil }
        guard case .unavailable = f.surfaces.destination else { return XCTFail("An observed fill reopened as an unknown offer") }
        XCTAssertFalse(f.surfaces.reminderTargets.contains { $0.id == offer.id })
        XCTAssertNil(f.surfaces.reminderAuthorization(target))
        let retired = try await f.surfaces.reminderStore?.get(intent.id)
        XCTAssertNil(retired, "Existing reconciliation retires the now-observed offer's reminder")
        XCTAssertEqual(f.pickup.journey, before, "Time-based projections must preserve original receipts, offer, revision and money")
        XCTAssertTrue(try XCTUnwrap(f.pickup.journey?.pickup?.usableObservations).isEmpty)
    }
}
#endif
