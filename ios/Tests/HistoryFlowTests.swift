import XCTest
import CoreDomain
@testable import HouseholdClient
@testable import RoomInTheCart

@MainActor final class HistoryFlowTests: XCTestCase {
    private let household = "10000000-0000-4000-8000-000000000001"
    private let member = "10000000-0000-4000-8000-000000000002"
    private let shop = "10000000-0000-4000-8000-000000000003"

    func testBasketRequiresCurrentSeatInThisHistoryScopeEvenWhenRawHistoryIsReadable() async throws {
        let (model, _, _, _) = try await setup()
        let now = Date()
        let context = MembershipContext(purchaserID: member, purchaserName: "Alex", householdID: household, householdName: "Home")
        func snapshot(_ status: MembershipStatus, _ memberID: String) -> MembershipSnapshot {
            MembershipSnapshot(householdID: household, purchaserID: member, revision: 1, status: status, expiresAt: now.addingTimeInterval(60),
                graceExpiresAt: nil, verifiedAt: now.addingTimeInterval(-60), validUntil: now.addingTimeInterval(30),
                seats: [.init(userID: memberID, displayName: "Alex", isAdult: true)])
        }
        let originalGeneration = try XCTUnwrap(model.currentGeneration)
        XCTAssertTrue(model.canReadPaidHistory(context: context, snapshot: snapshot(.active, member), at: now))
        XCTAssertFalse(model.canReadPaidHistory(context: context, snapshot: snapshot(.active, shop), at: now))
        XCTAssertFalse(model.canReadPaidHistory(context: context, snapshot: snapshot(.revoked, member), at: now))
        XCTAssertFalse(model.canReadPaidHistory(context: context, snapshot: snapshot(.active, member), at: now.addingTimeInterval(31)))
        XCTAssertFalse(model.canReadPaidHistory(context: context, snapshot: nil, at: now))
        XCTAssertEqual(model.currentGeneration, originalGeneration)
        model.invalidate()
        XCTAssertNil(model.currentGeneration)
        await model.load()
        XCTAssertNotEqual(try XCTUnwrap(model.currentGeneration), originalGeneration)
    }

    func testLosingPaidHistoryClearsPagesAndCalculatedTotalsButPreservesAuthorizedRawRecords() async throws {
        let (model, service, _, _) = try await setup()
        let row = try service.observation()
        service.pricePages[nilKey] = .init(observations: [row], nextCursor: row.id)
        await model.openObservation(row.id)
        await model.loadPriceHistory(permitsResults: { true })
        await model.openPeriod(service.saved.periodId, analyze: true, permitsAnalysis: { true })
        model.filter.store = row.store
        XCTAssertEqual(model.filteredObservations, [row])
        XCTAssertTrue(model.filter.isActive)
        XCTAssertNotNil(model.periodAnalysis)
        model.discardPaidResults()
        XCTAssertTrue(model.filteredObservations.isEmpty)
        XCTAssertEqual(model.filter, HistoryPriceFilter())
        XCTAssertNil(model.observationCursor)
        XCTAssertNil(model.periodAnalysis)
        XCTAssertNil(model.selectedPeriod)
        XCTAssertEqual(model.selectedObservation?.id, row.id)
        XCTAssertEqual(model.openedSummary(for: row.id)?.name, row.itemName)

        await model.loadPriceHistory(permitsResults: { false })
        await model.openPeriod(service.saved.periodId, analyze: true, permitsAnalysis: { false })
        XCTAssertTrue(model.filteredObservations.isEmpty)
        XCTAssertNil(model.periodAnalysis)
        await model.openPeriod(service.saved.periodId)
        model.discardPaidResults()
        XCTAssertEqual(model.selectedPeriod, service.saved)
    }

    func testPeriodAccessLossDuringPreparationCancelsOnlyThePaidWrite() async throws {
        let (model, service, store, _) = try await setup()
        model.beginPeriod()
        model.periodDraft?.title = "Week at home"
        model.periodDraft?.budget = "100"
        model.reviewPeriod()
        model.approved = true
        XCTAssertTrue(model.canApply)
        var checks = 0
        await model.applyReviewed(permitsPeriod: {
            checks += 1
            return checks == 1
        })
        XCTAssertEqual(checks, 2)
        XCTAssertNil(model.periodDraft)
        XCTAssertNil(model.reviewed)
        XCTAssertFalse(model.approved)
        XCTAssertTrue(service.periodSends.isEmpty)
        let state = await store.read()
        XCTAssertTrue(state.pending.isEmpty)
        await model.openPeriod(service.saved.periodId)
        XCTAssertEqual(model.selectedPeriod, service.saved)
        enterObservation(model)
        model.approved = true
        await model.applyReviewed(permitsPeriod: { false })
        XCTAssertEqual(service.observationSends.count, 1)
    }

    func testSeatLossAfterStagingPeriodRequiresFreshAuthorityAndExplicitRetry() async throws {
        let (model, service, store, _) = try await setup()
        model.beginPeriod()
        model.periodDraft?.title = "Week at home"
        model.periodDraft?.budget = "100"
        model.reviewPeriod()
        model.approved = true
        var checks = 0
        await model.applyReviewed(permitsPeriod: {
            checks += 1
            return checks < 3
        })
        let staged = await store.read()
        let original = try XCTUnwrap(staged.pending.first)
        XCTAssertNil(model.pending)
        XCTAssertNil(model.periodDraft)
        XCTAssertTrue(model.hasUnresolvedWrite)
        XCTAssertTrue(service.periodSends.isEmpty)
        service.authorizationError = ClientError.service(status: 403, code: "membership_inactive", correlationID: nil, retryAfter: nil)
        await model.load()
        XCTAssertNil(model.pending)
        await model.retry()
        XCTAssertTrue(service.periodSends.isEmpty)
        service.authorizationError = nil
        await model.load()
        XCTAssertEqual(model.pending, original)
        XCTAssertTrue(service.periodSends.isEmpty)
        await model.retry()
        XCTAssertEqual(service.periodSends.count, 1)
        XCTAssertFalse(model.hasUnresolvedWrite)
    }

    func testClosingPeriodDraftLeavesApprovedManualPriceIntact() async throws {
        let (model, service, _, _) = try await setup()
        model.beginPeriod()
        model.periodDraft?.title = "Next week"
        enterObservation(model)
        model.approved = true
        XCTAssertTrue(model.canApply)
        model.discardPaidResults()
        XCTAssertNil(model.periodDraft)
        XCTAssertTrue(model.canApply)
        await model.applyReviewed(permitsPeriod: { false })
        XCTAssertEqual(service.observationSends.count, 1)
        XCTAssertTrue(service.periodSends.isEmpty)
    }

    func testUnavailablePriceSearchClearsPaidFiltersAndKeepsSeparatelyOpenedRecords() async throws {
        let (model, service, _, _) = try await setup()
        let row = try service.observation()
        service.pricePages[nilKey] = .init(observations: [row], nextCursor: row.id)
        await model.openObservation(row.id)
        await model.openPeriod(service.saved.periodId)
        await model.loadPriceHistory()
        model.filter.store = row.store
        XCTAssertEqual(model.filteredObservations, [row])
        service.priceError = ClientError.service(status: 503, code: "billing_unavailable", correlationID: nil, retryAfter: nil)
        await model.loadPriceHistory()
        XCTAssertTrue(model.authorized)
        XCTAssertEqual(model.filter, HistoryPriceFilter())
        XCTAssertTrue(model.observations.isEmpty)
        XCTAssertNil(model.observationCursor)
        XCTAssertEqual(model.selectedObservation?.id, row.id)
        XCTAssertEqual(model.selectedPeriod, service.saved)
    }

    func testSameBasketRoundsWholePacksAndKeepsMismatchedEvidenceUnpriced() throws {
        func row(_ store: String, grams: Int, cents: Int, currency: String) throws -> HistoryPriceObservation {
            try .init(shopId: shop, itemName: "Beans", packLabel: "Beans", usablePack: .init(amount: .init(numerator: grams, denominator: 1),
                unit: .gram, originalLiteral: String(grams)), price: .exact(minor: cents), store: store, branch: store,
                channel: .storeShelf, mode: .inStore, eligibility: "Regular", observedAt: "2026-11-21T12:00:00Z",
                sourceText: "Shelf", sourceLocale: "en", currency: currency)
        }
        for code in ["USD", "MXN"] {
            let a = try row("Market", grams: 500, cents: 215, currency: code)
            var b = try row("Super", grams: 400, cents: 170, currency: code)
            let result = try XCTUnwrap(HistoryBasketComparison.cost(a, b, count: 2))
            XCTAssertEqual(result.first.minorUnits, 430)
            XCTAssertEqual(result.second.minorUnits, 510)
            XCTAssertEqual(result.packs, 3)
            b.itemName = "Rice"
            XCTAssertNil(HistoryBasketComparison.cost(a, b, count: 2))
            b.itemName = a.itemName
            b.currency = code == "USD" ? "MXN" : "USD"
            XCTAssertNil(HistoryBasketComparison.cost(a, b, count: 2))
            b.currency = code; b.price = .unknown(reason: "not priced")
            XCTAssertNil(HistoryBasketComparison.cost(a, b, count: 2))
            b.price = .exact(minor: 170); b.usablePack?.unit = .milliliter
            XCTAssertNil(HistoryBasketComparison.cost(a, b, count: 2))
        }
    }

    func testReviewedSharedPriceOmitsPrivateIdentitiesAndRequiresCurrentWritableShop() async throws {
        let (model, service, _, _) = try await setup()
        let assigned = try XCTUnwrap(model.ownedShops.first)
        let origin = UUID(), food = UUID(), lot = UUID(), privateID = UUID()
        let paid = PrivatePriceEvidence(id: privateID, source: .paidManual, foodID: food, linkedLotID: lot, name: "Cashews",
            variant: "Unsalted", store: "Market", branch: "Main", date: Date(timeIntervalSince1970: 1_750_000_000),
            currencyCode: "USD", amountMinor: 500, pack: .init(count: 2, perPackage:
                Quantity(amount: try Rational(400), unit: .gram, originalLiteral: "400 g")), sourceText: "2 bags")
        let pesos = PrivatePriceEvidence(id: UUID(), source: .paidManual, name: "Nueces", store: "Mercado",
            date: paid.date, currencyCode: "MXN", amountMinor: 500, pack: paid.pack, sourceText: "2 bolsas")
        XCTAssertNoThrow(try pesos.validate())
        XCTAssertThrowsError(try PrivatePricePublication.observation(pesos, workspace: origin, shop: assigned, branch: "Centro", mode: .inStore))
        let published = try PrivatePricePublication.observation(paid, workspace: origin, shop: assigned, branch: "Main", mode: .inStore)
        XCTAssertEqual(published.evidenceKind, .paidManual)
        XCTAssertEqual(published.usablePack?.amount.numerator, 800)
        let bytes = String(decoding: try JSONEncoder().encode(published), as: UTF8.self).lowercased()
        for id in [origin, food, lot, privateID] { XCTAssertFalse(bytes.contains(id.uuidString.lowercased())) }
        try model.reviewPublication(published)
        XCTAssertFalse(model.approved)
        XCTAssertNil(model.pending)
        var stale = published
        stale.sourceRevision = .init(sourceId: try XCTUnwrap(published.sourceRevision?.sourceId), revision: 1,
                                     shopRevision: assigned.revision + 1, authorityEpoch: assigned.authorityEpoch)
        XCTAssertThrowsError(try model.reviewPublication(stale))
        service.ownedSources = []
        await model.loadOwnedShops()
        XCTAssertThrowsError(try model.reviewPublication(published))
    }

    func testPublishedReceiptUsesOnlyConfirmedUsableQuantityForWholePackCosts() async throws {
        let (model, _, _, _) = try await setup()
        let assigned = try XCTUnwrap(model.ownedShops.first)
        let origin = UUID()
        func receipt(_ grams: Int64, store: String, order: Bool = false) throws -> PrivatePriceEvidence {
            try PrivatePriceEvidence(receipt: .init(receiptID: UUID(), ordinal: 0, lotID: UUID(), foodID: UUID(),
                merchant: store, purchaseDate: Date(timeIntervalSince1970: 1_750_000_000),
                transactionReference: "private-transaction", imageDigest: order ? Data(repeating: 7, count: 32) : nil,
                originalLine: "Oats 500 g", name: "Oats",
                received: .init(amount: Rational(500), unit: .gram, originalLiteral: "private-received"),
                usable: .init(amount: Rational(grams), unit: .gram, originalLiteral: "private-usable"),
                paidLineTotal: Money(minorUnits: 400), stock: .added(location: .cupboard),
                documentLine: order ? .init(method: .pdfText, stage: .order, page: 1, line: 1) : nil))
        }
        func publish(_ row: PrivatePriceEvidence) throws -> HistoryPriceObservation {
            try PrivatePricePublication.observation(row, workspace: origin, shop: assigned, branch: "Main", mode: .inStore)
        }
        let first = try publish(receipt(500, store: "Market"))
        let partial = try receipt(400, store: "Super")
        let second = try publish(partial)
        XCTAssertEqual(second.evidenceKind, .paidReceipt)
        XCTAssertEqual(second.usablePack?.amount.numerator, 400)
        XCTAssertEqual(second.usablePack?.unit, .gram)
        XCTAssertEqual(second.packLabel, pantryFormat("Usable %@", pantryQuantity(partial.confirmedUsable)))
        let bytes = String(decoding: try JSONEncoder().encode(second), as: UTF8.self).lowercased()
        XCTAssertFalse(bytes.contains("private-"))
        let cost = try XCTUnwrap(HistoryBasketComparison.cost(first, second, count: 1))
        XCTAssertEqual(cost.packs, 2)
        XCTAssertEqual(cost.second.minorUnits, 800)

        // Older receipts can lack a confirmed usable field even when a received quantity exists.
        let legacy = PrivatePriceEvidence(id: partial.id, source: partial.source, foodID: partial.foodID,
            linkedLotID: partial.linkedLotID, name: partial.name, store: partial.store, date: partial.date,
            currencyCode: partial.currencyCode, amountMinor: partial.amountMinor, pack: partial.pack, sourceText: partial.sourceText)
        for row in [legacy, try receipt(0, store: "Super"), try receipt(500, store: "Super", order: true)] {
            let reference = try publish(row)
            XCTAssertEqual(reference.price, .exact(minor: 400))
            XCTAssertNil(reference.usablePack)
            XCTAssertNil(HistoryBasketComparison.cost(first, reference, count: 1))
            try model.reviewPublication(reference)
        }
    }

    func testPublishedShelfRateIsReferenceOnlyWhileBundleRetainsItsWholeQuantity() async throws {
        let (model, _, _, _) = try await setup()
        let assigned = try XCTUnwrap(model.ownedShops.first)
        let origin = UUID()
        func publish(_ text: String, store: String, basis: ReviewedShelfImage.PriceBasis,
                     cents: Int64, pack: PrivatePriceEvidence.Pack?) throws -> HistoryPriceObservation {
            let image = try PriceImageLine(digest: Data(repeating: 3, count: 32), ordinal: basis == .unit ? 0 : 1,
                                           wording: text, uncertain: false)
            let price = PrivatePriceEvidence(id: image.shelfID, source: .shelf, name: "Oats", store: store,
                date: Date(timeIntervalSince1970: 1_750_000_000), currencyCode: "USD", amountMinor: cents,
                pack: pack, sourceText: text, shelfImage: .init(printed: image, basis: basis))
            return try PrivatePricePublication.observation(price, workspace: origin, shop: assigned, branch: "Main", mode: .inStore)
        }
        let rateQuantity = Quantity(amount: try Rational(100), unit: .gram, originalLiteral: "100 g")
        let rate = try publish("unit price $0.75 per 100 g", store: "Super", basis: .unit, cents: 75,
                               pack: .init(perPackage: rateQuantity))
        XCTAssertEqual(rate.packLabel, pantryText("Displayed unit price") + " · " + pantryQuantity(rateQuantity))
        XCTAssertEqual(rate.price, .exact(minor: 75))
        XCTAssertNil(rate.usablePack)
        try model.reviewPublication(rate)
        let bundle = try publish("Oats 400 g 2 for $4.00", store: "Market", basis: .bundle, cents: 400,
                                 pack: .init(count: 2, perPackage: .init(amount: Rational(400), unit: .gram, originalLiteral: "400 g")))
        XCTAssertEqual(bundle.usablePack?.amount.numerator, 800)
        XCTAssertEqual(bundle.packLabel, "2 × 400 g")
        XCTAssertNil(HistoryBasketComparison.cost(bundle, rate, count: 1))
        XCTAssertNil(HistoryBasketComparison.cost(rate, bundle, count: 1))
    }

    func testNewBudgetPeriodKeepsLocalClockTimeAcrossDaylightSavingChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        for (start, end) in [
            ("2026-03-01T04:30:00Z", "2026-03-15T03:30:00Z"),
            ("2026-10-24T04:30:00Z", "2026-11-07T05:30:00Z")
        ] {
            let startDate = try XCTUnwrap(HistoryDate.date(start))
            let endDate = try XCTUnwrap(HistoryDate.date(end))
            var draft = HistoryPeriodDraft(start: startDate, calendar: calendar)
            draft.title = "Two-week grocery budget"
            draft.budget = "120"
            let saved = try draft.dto()
            let reopened = HistoryPeriodDraft(.init(periodId: saved.id, revision: 1, period: saved))
            XCTAssertEqual(reopened.timeZoneID, calendar.timeZone.identifier)
            XCTAssertEqual(reopened.startsAt, startDate)
            XCTAssertEqual(reopened.endsAt, endDate)
        }
    }

    private func paydayDraft(now: Date, currency: CoreDomain.Currency = .usd) throws -> HistoryPeriodDraft {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var draft = HistoryPeriodDraft(start: now, calendar: calendar, currency: currency)
        draft.budget = "100.01"
        draft.excludedReserve = "70"
        draft.shopIDs = [shop]
        draft.planToPayday(now: now)
        return draft
    }

    func testPaydaySplitsByDinnerDateAcrossDSTWithOneProtectedTripAndExactCents() throws {
        let now = try XCTUnwrap(HistoryDate.date("2026-03-01T04:30:00Z")) // Feb 28 in New York.
        let service = try HistoryFixtureService()
        var draft = try paydayDraft(now: now, currency: .mxn)
        draft.addPaydayTrip(now: now)
        let ids = draft.reservations.map(\.id)
        XCTAssertEqual(ids.count, 3)
        draft.reservations[2].protectedLimit = true
        draft.reservations[2].amount = "10,00"
        let spending = service.paydaySubtotal(posted: 2000, upper: 3000, currency: "MXN")
        let facts = HistoryPaydayEvidence(spending: spending, dinnerDays: [
            "2026-02-27", "2026-02-28", "2026-03-07", "2026-03-08", "2026-03-10", "2026-03-14"
        ])
        let preview = HistoryPaydayAllocation(draft, evidence: facts, now: now)
        XCTAssertNil(preview.issue)
        XCTAssertEqual(preview.nights, [ids[0]: 1, ids[1]: 2, ids[2]: 1])
        XCTAssertEqual(preview.availableMinor, 6001)
        XCTAssertEqual(preview.limits, [ids[0]: 2000, ids[1]: 4001, ids[2]: 1000])
        let period = try preview.period(from: draft)
        XCTAssertEqual(period.alreadyExcludedReserveMinor, 7000)
        XCTAssertEqual(period.currency, "MXN")
        XCTAssertEqual(period.reservations.reduce(0) { $0 + $1.amountMinor }, 7001)
        XCTAssertEqual(draft.reservations[0].amount, "", "Preview leaves the trip editable")
        draft.reservations[0].dinnerNights = 2
        let changed = HistoryPaydayAllocation(draft, evidence: facts, now: now)
        XCTAssertEqual(changed.limits[ids[0]], 3000)
        XCTAssertEqual(changed.limits[ids[1]], 3001)
        XCTAssertEqual(changed.limits[ids[2]], 1000)
    }

    func testPaydayBlocksUnknownCostsShortfallsInconsistentSourcesAndOutOfWindowTrips() throws {
        let now = Date()
        let service = try HistoryFixtureService()
        var draft = try paydayDraft(now: now)
        func allocate(_ spending: HistoryPermittedSubtotal) -> HistoryPaydayAllocation {
            .init(draft, evidence: .init(spending: spending, dinnerDays: []), now: now)
        }
        let current = service.paydaySubtotal()
        XCTAssertEqual(allocate(current).limits[draft.reservations[0].id], 4000)
        XCTAssertEqual(allocate(current).limits[draft.reservations[1].id], 4001)
        XCTAssertEqual(allocate(service.paydaySubtotal(currency: "MXN")).issue, .refresh)
        XCTAssertEqual(allocate(service.subtotal).issue, .refresh)
        let unknown = allocate(service.paydaySubtotal(upper: nil))
        XCTAssertEqual(unknown.issue, .unknown)
        XCTAssertTrue(unknown.limits.isEmpty)
        XCTAssertThrowsError(try unknown.period(from: draft))
        draft.reservations[1].protectedLimit = true
        XCTAssertEqual(allocate(current).issue, .protectedAmount)
        draft.reservations[1].amount = "90"
        XCTAssertEqual(allocate(current).issue, .shortfall)
        XCTAssertEqual(allocate(current).availableMinor, -999)
        XCTAssertThrowsError(try allocate(current).period(from: draft))
        draft.reservations[1].amount = "80.01"
        XCTAssertEqual(allocate(current).limits[draft.reservations[0].id], 0)
        draft.reservations[0].dinnerNights = 8
        XCTAssertEqual(allocate(current).issue, .dates)
        draft.reservations[0].dinnerNights = nil
        draft.reservations[1].plannedAt = draft.endsAt
        XCTAssertEqual(allocate(current).issue, .dates)
    }

    func testPaydayRevisesSavedTripAfterReceiptWithoutRewritingFinalOrDoubleCountingAppliedReservations() async throws {
        let (model, service, _, _) = try await setup()
        let now = Date()
        var draft = try paydayDraft(now: now)
        draft.reservations[0].amount = "55"
        draft.reservations[1].amount = "25"
        var period = try draft.dto()
        let terminal = try HistoryFutureReservation(originalText: "Earlier trip", amountMinor: 1500,
                                                   plannedAt: "2024-01-01T10:00:00-08:00", state: .released)
        period.reservations.append(terminal)
        service.saved = .init(periodId: period.id, revision: 4, period: period)
        service.spending = service.paydaySubtotal()
        await model.openPeriod(period.id)
        await model.beginPayday(revising: true, permits: { true })
        var update = try XCTUnwrap(model.periodDraft)
        XCTAssertTrue(update.reservations[1].protectedLimit)
        let next = update.reservations[0].id
        let initial = HistoryPaydayAllocation(update, evidence: model.paydayEvidence)
        XCTAssertEqual(initial.limits[next], 5501)
        service.spending = service.paydaySubtotal(posted: 3600, upper: 3600, revision: 2)
        await model.refreshPayday(permits: { true })
        XCTAssertEqual(model.previousPostedMinor, 2000)
        XCTAssertEqual(model.previousPaydayLimits[next], 5501)
        XCTAssertEqual(HistoryPaydayAllocation(update, evidence: model.paydayEvidence).limits[next], 3901)
        update.reservations[0].state = "applied"
        update.reservations[0].shopID = shop
        model.periodDraft = update
        let revised = HistoryPaydayAllocation(update, evidence: model.paydayEvidence)
        XCTAssertEqual(revised.availableMinor, 3901)
        XCTAssertNil(revised.limits[next])
        model.reviewPeriod()
        guard case .period(let reviewed, let revision) = model.reviewed else { return XCTFail("Missing review") }
        XCTAssertEqual(revision, 4)
        XCTAssertEqual(reviewed.reservations[0].state, .applied(shopID: shop))
        XCTAssertEqual(reviewed.reservations[1].amountMinor, 2500)
        XCTAssertEqual(reviewed.reservations.last, terminal)
        XCTAssertTrue(service.periodSends.isEmpty)
        XCTAssertFalse(model.approved)
        model.approved = true
        await model.applyReviewed(permitsPeriod: { true })
        XCTAssertEqual(service.periodSends.map(\.period), [reviewed])
        XCTAssertNil(model.selectedPeriod)
        XCTAssertNil(model.paydayEvidence)
    }

    func testPaydayChangesBeforeApprovalRequireFreshReviewAndKeepExactRetryBytes() async throws {
        let (model, service, store, _) = try await setup()
        service.spending = service.paydaySubtotal()
        await model.beginPayday(revising: false, permits: { true })
        XCTAssertEqual(model.paydayEvidence?.dinnerDays, Set(["2026-12-20"]), "Exclude lunch, completed, unscheduled and duplicate dates")
        model.periodDraft?.budget = "100"
        model.reviewPeriod()
        model.approved = true
        service.beforePrepare = { service.spending = service.paydaySubtotal(posted: 3100, upper: 3100, revision: 2) }
        await model.applyReviewed(permitsPeriod: { true })
        XCTAssertNil(model.reviewed)
        XCTAssertFalse(model.approved)
        XCTAssertEqual(model.paydayEvidence?.spending.postedNetMinor, 3100)
        XCTAssertEqual(model.previousPostedMinor, 2000)
        let staged = await store.read()
        XCTAssertTrue(staged.pending.isEmpty)
        XCTAssertTrue(service.periodSends.isEmpty)
        service.beforePrepare = nil
        model.reviewPeriod()
        model.approved = true
        service.losePeriodResponse = true
        await model.applyReviewed(permitsPeriod: { true })
        let original = try XCTUnwrap(service.periodSends.first)
        XCTAssertEqual(original.period.reservations.reduce(0) { $0 + $1.amountMinor }, 6900)
        service.losePeriodResponse = false
        await model.retry()
        XCTAssertEqual(service.periodSends.map(\.bytes), [original.bytes, original.bytes])
        XCTAssertNil(model.pending)
    }

    func testPaydayLocksTheDisplayedSuggestionAfterRevisionAndAfterUnlocking() throws {
        let now = Date()
        let service = try HistoryFixtureService()
        var draft = try paydayDraft(now: now)
        draft.budget = "100"
        draft.reservations[0].amount = "50.00"
        draft.reservations[1].amount = "45.00"
        var saved = HistoryPeriodDraft(HistorySavedBudgetPeriod(periodId: draft.id, revision: 2, period: try draft.dto()))
        saved.planToPayday(now: now)
        let id = saved.reservations[0].id
        let before = HistoryPaydayEvidence(spending: service.paydaySubtotal(), dinnerDays: [])
        let first = HistoryPaydayAllocation(saved, evidence: before, now: now)
        XCTAssertEqual(first.limits[id], 3500)
        saved.reservations[0].protectLimit(true, suggestedMinor: first.limits[id])
        XCTAssertEqual(saved.reservations[0].amount, "35.00")
        saved.reservations[0].protectLimit(false, suggestedMinor: nil)
        let after = HistoryPaydayEvidence(spending: service.paydaySubtotal(posted: 3000, upper: 3000), dinnerDays: [])
        let second = HistoryPaydayAllocation(saved, evidence: after, now: now)
        saved.reservations[0].protectLimit(true, suggestedMinor: second.limits[id])
        XCTAssertEqual(saved.reservations[0].amount, "25.00")
        XCTAssertEqual(try HistoryPaydayAllocation(saved, evidence: after, now: now).period(from: saved).reservations[0].amountMinor, 2500)
    }

    func testPaydayUsesDeliveryCompletionAndRequiresReviewForCorrectedClosedShopOrHouseholdOverview() async throws {
        let (model, service, _, box) = try await setup()
        service.spending = service.paydaySubtotal()
        await model.beginPayday(revising: false, permits: { true })
        XCTAssertEqual(service.deliveryReads, 1)
        XCTAssertEqual(model.paydayEvidence?.dinnerDays, Set(["2026-12-20"]))
        XCTAssertTrue(model.hasReviewedPaydayNights)
        service.mealPhase = "closed"
        await model.refreshPayday(permits: { true })
        XCTAssertEqual(model.paydayEvidence?.unverifiedDinnerShops, Set([shop]))
        XCTAssertEqual(model.paydayEvidence?.dinnerDays, [])
        model.periodDraft?.budget = "100"
        model.reviewPeriod()
        XCTAssertNil(model.reviewed)
        model.paydayNightsConfirmed = true
        model.reviewPeriod()
        XCTAssertNotNil(model.reviewed)
        model.periodDraft?.reservations[0].dinnerNights = 1
        XCTAssertNil(model.reviewed)
        XCTAssertFalse(model.hasReviewedPaydayNights)
        service.mealPhase = "placed"
        let old = try XCTUnwrap(box.value)
        box.value = .init(generation: UUID(), subject: old.subject, householdID: household, memberID: member,
                          currentShopID: nil, authorityStamp: "organizer")
        await model.load()
        model.beginPeriod()
        model.assignPeriodShop(shop)
        model.periodDraft?.planToPayday()
        let reads = service.deliveryReads
        await model.refreshPayday(permits: { true })
        XCTAssertEqual(service.deliveryReads, reads)
        XCTAssertEqual(model.paydayEvidence?.unverifiedDinnerShops, Set([shop]))
        XCTAssertFalse(model.hasReviewedPaydayNights)
    }

    func testPaydayRequiresSeatAndFullShopperAuthorityAndDropsExpiredResults() async throws {
        let (model, service, _, _) = try await setup()
        service.spending = service.paydaySubtotal()
        await model.beginPayday(revising: false, permits: { false })
        XCTAssertNil(model.periodDraft)
        XCTAssertEqual(service.spendingReads, 0)
        await model.beginPayday(revising: false, permits: { true })
        XCTAssertNotNil(model.paydayEvidence)
        model.periodDraft?.shopIDs = []
        XCTAssertNil(model.paydayEvidence)
        model.periodDraft?.shopIDs = [shop]
        await model.refreshPayday(permits: { service.spendingReads < 2 })
        XCTAssertNil(model.paydayEvidence)
        XCTAssertNil(model.periodDraft)
        XCTAssertTrue(model.authorized)
        service.mealShopper = false
        await model.beginPayday(revising: false, permits: { true })
        XCTAssertFalse(model.authorized)
        XCTAssertNil(model.paydayEvidence)
        XCTAssertNil(model.periodDraft)
        await model.load()
        service.mealShopper = true
        service.spending = service.subtotal
        let mealReads = service.mealReads
        await model.beginPayday(revising: false, permits: { true })
        XCTAssertEqual(mealReads, service.mealReads)
        XCTAssertNil(model.periodDraft)
        XCTAssertNil(model.paydayEvidence)
        XCTAssertTrue(service.periodSends.isEmpty)
    }

    func testPaydayCanSplitAnUnassignedBudgetAndCancelsReviewWhenAShopIsAdded() async throws {
        let (model, service, _, _) = try await setup()
        service.spending = .init(shops: [], postedNetMinor: 0, pendingCreditsMinor: 0, includedCreditsMinor: 0, paymentHoldsMinor: 0,
                                 expectedUnpaid: .init(lowerMinor: 0, upperMinor: 0), projectedCommitment: .init(lowerMinor: 0, upperMinor: 0))
        model.beginPeriod()
        model.periodDraft?.shopIDs = []
        model.periodDraft?.budget = "50"
        model.periodDraft?.planToPayday()
        await model.refreshPayday(permits: { true })
        XCTAssertEqual(service.mealReads, 0)
        model.reviewPeriod()
        guard case .period(let period, _) = model.reviewed else { return XCTFail("Missing review") }
        XCTAssertEqual(period.reservations.map(\.amountMinor), [2500, 2500])
        model.approved = true
        model.assignPeriodShop(shop)
        XCTAssertFalse(model.approved)
        XCTAssertNil(model.reviewed)
        XCTAssertNil(model.paydayEvidence)
        model.reviewPeriod()
        XCTAssertNil(model.reviewed)
        XCTAssertTrue(service.periodSends.isEmpty)
    }

    private func setup() async throws -> (HistoryFeatureModel, HistoryFixtureService, HistoryFixtureStore, HistoryScopeBox) {
        let service = try HistoryFixtureService()
        let store = HistoryFixtureStore()
        let box = HistoryScopeBox(.init(generation: UUID(), subject: "adult", householdID: household, memberID: member, currentShopID: shop, authorityStamp: "shopper"))
        let model = HistoryFeatureModel(service: service, store: store, runtime: { box.value })
        await model.load(); XCTAssertTrue(model.authorized); XCTAssertTrue(model.canEdit)
        return (model, service, store, box)
    }
    func testRemountedHistoryReloadsCurrentGrantAfterAnInvalidatedRead() async throws {
        for denyFreshAccess in [false, true] {
            let (model, service, _, box) = try await setup()
            let suspended = expectation(description: "Period read suspended")
            let release = AsyncStream<Void>.makeStream()
            service.beforePeriodRead = {
                suspended.fulfill()
                for await _ in release.stream { break }
            }
            let oldRead = Task { await model.openPeriod(service.saved.periodId, analyze: true) }
            await fulfillment(of: [suspended], timeout: 3)
            let previous = try XCTUnwrap(box.value)
            box.value = nil
            model.invalidate()
            box.value = .init(generation: UUID(), subject: previous.subject, householdID: previous.householdID,
                              memberID: previous.memberID, currentShopID: nil, authorityStamp: "contributor")
            service.ownedSources = []
            var currentLoads = 0
            service.beforeOwnedList = {
                currentLoads += 1
                if denyFreshAccess { throw ClientError.service(status: 403, code: "unavailable", correlationID: nil, retryAfter: nil) }
            }
            let requested = expectation(description: "Remount and foreground requested access")
            requested.expectedFulfillmentCount = 2
            func requestAccess() -> Task<Void, Never> {
                Task { requested.fulfill(); await model.load() }
            }
            let mount = requestAccess(), foreground = requestAccess()
            await fulfillment(of: [requested], timeout: 3)
            XCTAssertTrue(model.busy)
            XCTAssertFalse(model.authorized)
            XCTAssertEqual(currentLoads, 0)
            release.continuation.finish()
            await oldRead.value; await mount.value; await foreground.value
            XCTAssertEqual(currentLoads, 1)
            XCTAssertFalse(model.busy)
            XCTAssertEqual(model.authorized, !denyFreshAccess)
            XCTAssertTrue(model.ownedShops.isEmpty)
            XCTAssertNil(model.selectedPeriod)
            XCTAssertNil(model.periodAnalysis)
            if denyFreshAccess {
                XCTAssertTrue(model.periods.isEmpty)
                XCTAssertNotNil(model.notice)
            } else {
                XCTAssertEqual(model.periods.map(\.periodId), [service.saved.periodId])
            }
        }
    }
    func testForegroundReloadWaitsForInvalidatedWriteAndDoesNotResend() async throws {
        let (model, service, store, _) = try await setup()
        enterObservation(model); model.approved = true
        let suspended = expectation(description: "Observation write suspended")
        let release = AsyncStream<Void>.makeStream()
        service.beforeObservationSend = { _ in
            suspended.fulfill()
            for await _ in release.stream { break }
        }
        let write = Task { await model.applyReviewed() }
        await fulfillment(of: [suspended], timeout: 3)
        await model.load() // A regular refresh cannot interrupt the live write.
        XCTAssertTrue(model.busy)
        model.invalidate()
        var currentLoads = 0
        service.beforeOwnedList = { currentLoads += 1 }
        let requested = expectation(description: "Foreground requested access")
        let foreground = Task { requested.fulfill(); await model.load() }
        await fulfillment(of: [requested], timeout: 3)
        XCTAssertEqual(currentLoads, 0)
        XCTAssertNil(model.pending)
        release.continuation.finish()
        await write.value; await foreground.value
        XCTAssertEqual(currentLoads, 1)
        XCTAssertTrue(model.authorized)
        XCTAssertEqual(service.observationSends.count, 1)
        let durable = await store.read()
        XCTAssertEqual(durable.pending.count, 1)
        XCTAssertEqual(model.pending, durable.pending.first)
        XCTAssertFalse(model.canApply)
        XCTAssertNil(model.selectedObservation)
    }
    private func enterObservation(_ model: HistoryFeatureModel) {
        model.beginObservation(); model.observationDraft.itemName = "Oats"; model.observationDraft.packLabel = "12 oz"
        model.observationDraft.store = "Store"; model.observationDraft.branch = "North"; model.observationDraft.sourceText = "Shelf label"
        model.observationDraft.exactPrice = "3.49"; model.reviewObservation()
    }
    func testSwitchingToPaidRequiresAnExactPriceAndClearsUncertainEvidence() async throws {
        let (model, service, _, _) = try await setup()
        for certainty in ["bounded", "unknown"] {
            enterObservation(model)
            model.observationDraft.evidenceKind = certainty == "bounded" ? .shelf : .quote
            model.observationDraft.priceKind = certainty
            model.observationDraft.lowerPrice = "2,00"
            model.observationDraft.upperPrice = "4,00"
            model.observationDraft.priceReason = "Oferta"
            model.reviewObservation()
            XCTAssertNotNil(model.reviewed)
            model.approved = true
            model.observationDraft.evidenceKind = .paidManual
            XCTAssertFalse(model.approved)
            XCTAssertNil(model.reviewed)
            XCTAssertEqual(model.observationDraft.priceKind, "exact")
            XCTAssertTrue(model.observationDraft.exactPrice.isEmpty)
            XCTAssertTrue(model.observationDraft.lowerPrice.isEmpty)
            XCTAssertTrue(model.observationDraft.upperPrice.isEmpty)
            XCTAssertTrue(model.observationDraft.priceReason.isEmpty)
            XCTAssertThrowsError(try model.observationDraft.dto())
            model.observationDraft.exactPrice = certainty == "bounded" ? "3,50" : "0"
            model.reviewObservation()
            guard case .observation(let paid) = model.reviewed else { return XCTFail("Missing paid price review") }
            XCTAssertEqual(paid.price, .exact(minor: certainty == "bounded" ? 350 : 0))
            XCTAssertEqual(paid.evidenceKind, .paidManual)
        }
        XCTAssertTrue(service.observationSends.isEmpty)
    }

    func testExplicitReviewApprovalAndPersistenceBeforeNetwork() async throws {
        let (model, service, store, _) = try await setup()
        enterObservation(model); await model.applyReviewed(); XCTAssertEqual(service.observationSends.count, 0)
        model.approved = true
        service.beforeObservationSend = { intent in
            let state = await store.read(); XCTAssertEqual(state.pending, [.observation(intent)])
        }
        await model.applyReviewed()
        XCTAssertEqual(service.observationSends.count, 1); XCTAssertNil(model.pending)
        XCTAssertEqual(model.selectedObservation?.price, .exact(minor: 349))
        let saved = await store.read(); XCTAssertEqual(saved.observations.count, 1); XCTAssertTrue(saved.pending.isEmpty)
    }
    func testSavedObservationReferencesUseReadGrantsWithoutAddingWritableShops() async throws {
        let (model, service, store, _) = try await setup()
        let granted = "10000000-0000-4000-8000-000000000004", observation = UUID().uuidString.lowercased()
        await store.addReference(.init(subject: "adult", householdID: household, memberID: member, shopID: granted, observationID: observation))
        service.readablePages[nilKey] = .init(shopIds: [granted], nextCursor: nil)
        await model.load()
        XCTAssertEqual(model.savedObservationIDs, [observation])
        XCTAssertEqual(model.ownedShops.map(\.shopId), [shop])
        XCTAssertFalse(model.ownedShops.contains { $0.shopId == granted })
        service.readablePages[nilKey] = .init(shopIds: [], nextCursor: nil)
        await model.loadReadableShops()
        XCTAssertTrue(model.savedObservationIDs.isEmpty)
        XCTAssertEqual(model.ownedShops.map(\.shopId), [shop])
    }
    func testFreeReferenceHasAnEphemeralSummaryOnlyAfterOpeningItsRecord() async throws {
        let (model, service, store, box) = try await setup()
        let id = UUID().uuidString.lowercased(), larger = UUID().uuidString.lowercased()
        service.packLabelsByID = [id: "500 g", larger: "1 kg"]
        await store.addReference(.init(subject: "adult", householdID: household, memberID: member, shopID: shop, observationID: larger))
        await store.addReference(.init(subject: "adult", householdID: household, memberID: member, shopID: shop, observationID: id))
        await model.load()
        XCTAssertNil(model.openedSummary(for: id))
        XCTAssertNil(model.openedSummary(for: larger))
        await model.openObservation(id)
        XCTAssertEqual(model.openedSummary(for: id)?.name, "Oats")
        XCTAssertEqual(model.openedSummary(for: id)?.store, "Store")
        XCTAssertNil(model.openedSummary(for: larger))
        await model.openObservation(larger)
        XCTAssertEqual(model.openedSummary(for: id)?.packLabel, "500 g")
        XCTAssertEqual(model.openedSummary(for: larger)?.packLabel, "1 kg")
        XCTAssertEqual(model.openedSummary(for: id)?.observedAt, model.openedSummary(for: larger)?.observedAt)
        XCTAssertTrue(model.observations.isEmpty)
        await model.load()
        XCTAssertNil(model.openedSummary(for: id))
        XCTAssertNil(model.openedSummary(for: larger))
        await model.openObservation(id)
        service.readablePages[nilKey] = .init(shopIds: [], nextCursor: nil)
        await model.loadReadableShops()
        XCTAssertNil(model.openedSummary(for: id))
        box.value = nil
        XCTAssertNil(model.openedSummary(for: id))
    }
    func testSavedReferenceAccessPaginationAndRevokedRecordClearVisibleFacts() async throws {
        let (model, service, store, _) = try await setup()
        let granted = "10000000-0000-4000-8000-000000000004", observation = UUID().uuidString.lowercased()
        await store.addReference(.init(subject: "adult", householdID: household, memberID: member, shopID: granted, observationID: observation))
        service.readablePages[nilKey] = .init(shopIds: [shop], nextCursor: shop)
        service.readablePages[shop] = .init(shopIds: [granted], nextCursor: nil)
        await model.load(); XCTAssertTrue(model.savedObservationIDs.isEmpty)
        await model.loadReadableShops(more: true)
        XCTAssertEqual(model.savedObservationIDs, [observation]); XCTAssertNil(model.readableShopCursor)
        service.observationReadError = ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
        await model.openObservation(observation)
        XCTAssertNil(model.selectedObservation); XCTAssertTrue(model.savedObservationIDs.isEmpty)
    }
    func testBudgetGrantAloneCannotBeginOrReviewPriceObservationAndDoesNotGateFuturePeriodDraft() async throws {
        let (model, service, _, box) = try await setup()
        let granted = "10000000-0000-4000-8000-000000000004", old = try XCTUnwrap(box.value)
        service.ownedSources = []; service.readablePages[nilKey] = .init(shopIds:[granted],nextCursor:nil)
        box.value = .init(generation:old.generation,subject:old.subject,householdID:old.householdID,memberID:old.memberID,currentShopID:granted,authorityStamp:"contributor|store_quotes")
        await model.load(); XCTAssertTrue(model.authorized); XCTAssertTrue(model.canEdit)
        XCTAssertFalse(model.canBeginObservation); XCTAssertFalse(model.canReviewObservation); XCTAssertEqual(model.observationDraft.shopID,"")
        model.beginObservation(); XCTAssertEqual(model.observationDraft.shopID,"")
        model.observationDraft.shopID = granted; model.observationDraft.itemName = "Read-only grant"
        model.reviewObservation(); model.approved = true; await model.applyReviewed()
        XCTAssertNil(model.reviewed); XCTAssertTrue(service.observationSends.isEmpty)
        model.beginPeriod(); XCTAssertEqual(model.periodDraft?.shopIDs, [])
        XCTAssertNotNil(model.periodDraft,"Future planning must not infer entitlement or require an assigned shop in this observation-only guard")
    }
    func testSelectedGrantedShopIsNeverDefaultedIntoObservationWhenAnotherShopIsOwned() async throws {
        let (model, service, _, box) = try await setup()
        let granted = "10000000-0000-4000-8000-000000000004", old = try XCTUnwrap(box.value)
        box.value = .init(generation:old.generation,subject:old.subject,householdID:old.householdID,memberID:old.memberID,currentShopID:granted,authorityStamp:"contributor|store_quotes")
        service.readablePages[nilKey] = .init(shopIds:[granted,shop],nextCursor:nil)
        await model.load(); XCTAssertTrue(model.canBeginObservation)
        enterObservation(model)
        XCTAssertEqual(model.observationDraft.shopID,""); XCTAssertFalse(model.canReviewObservation); XCTAssertNil(model.reviewed)
        model.observationDraft.shopID = granted; model.reviewObservation(); XCTAssertNil(model.reviewed)
        model.observationDraft.shopID = shop; model.reviewObservation(); XCTAssertTrue(model.canReviewObservation)
        guard case .observation(let record) = model.reviewed else { return XCTFail("Explicit owned-shop selection should permit review") }
        XCTAssertEqual(record.shopId,shop)
    }
    func testLostResponseRestoresExactIntentWithoutAutomaticSend() async throws {
        let (model, service, store, box) = try await setup(); enterObservation(model); model.approved = true
        service.loseObservationResponse = true; await model.applyReviewed()
        let original = try XCTUnwrap(model.pending)
        let reopened = HistoryFeatureModel(service: service, store: store, runtime: { box.value })
        await reopened.load(); XCTAssertEqual(reopened.pending, original); XCTAssertEqual(service.observationSends.count, 1)
        service.loseObservationResponse = false; await reopened.retry()
        XCTAssertNil(reopened.pending); XCTAssertEqual(service.observationSends.count, 2)
        XCTAssertEqual(service.observationSends[0].bytes, service.observationSends[1].bytes)
        XCTAssertEqual(service.observationSends[0].id, service.observationSends[1].id)
    }
    func testSaveFailureNeverSendsAndDraftEditInvalidatesReview() async throws {
        let (model, service, store, _) = try await setup(); enterObservation(model); model.approved = true
        model.observationDraft.branch = "South"; XCTAssertNil(model.reviewed); XCTAssertFalse(model.approved)
        model.reviewObservation(); model.approved = true; await store.setSaveFailure(true)
        await model.applyReviewed(); XCTAssertTrue(service.observationSends.isEmpty); XCTAssertNil(model.pending)
    }
    func testConfirmedReceiptCleanupRetryDoesNotResend() async throws {
        let (model, service, store, _) = try await setup(); enterObservation(model); model.approved = true
        await store.setCompleteFailure(true); await model.applyReviewed()
        XCTAssertNotNil(model.pending); XCTAssertEqual(service.observationSends.count, 1)
        await store.setCompleteFailure(false); await model.retry()
        XCTAssertNil(model.pending); XCTAssertEqual(service.observationSends.count, 1)
    }
    func testConfirmedReceiptCleanupAfterTransferKeepsPrivateObservationHidden() async throws {
        let (model, service, store, _) = try await setup()
        enterObservation(model); model.approved = true
        await store.setCompleteFailure(true); await model.applyReviewed()
        XCTAssertNotNil(model.pending); XCTAssertEqual(service.observationSends.count, 1)
        await store.setCompleteFailure(false)
        service.authorizationError = ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
        await model.retry()
        XCTAssertNil(model.pending); XCTAssertNil(model.selectedObservation)
        XCTAssertEqual(service.observationSends.count, 1)
        let retained = await store.read()
        XCTAssertEqual(retained.pending.count, 1); XCTAssertTrue(retained.observations.isEmpty)
    }
    func testAuthorityFingerprintChangeStopsPreparationAndClearsVisibleFacts() async throws {
        let (model, service, store, box) = try await setup(); enterObservation(model); model.approved = true
        service.beforePrepare = {
            let old = try XCTUnwrap(box.value)
            box.value = .init(generation: old.generation, subject: old.subject, householdID: old.householdID, memberID: old.memberID, currentShopID: old.currentShopID, authorityStamp: "contributor")
            model.enforceRuntime()
        }
        await model.applyReviewed()
        XCTAssertFalse(model.authorized); XCTAssertNil(model.reviewed); XCTAssertEqual(model.observationDraft.itemName, "")
        XCTAssertTrue(service.observationSends.isEmpty); let state = await store.read(); XCTAssertTrue(state.pending.isEmpty)
    }
    func testPurgeDuringPreparationCannotRecreatePrivatePending() async throws {
        let (model, service, store, _) = try await setup(); enterObservation(model); model.approved = true
        service.beforePrepare = { await store.purge() }
        await model.applyReviewed(); XCTAssertTrue(service.observationSends.isEmpty)
        let state = await store.read(); XCTAssertTrue(state.pending.isEmpty)
    }
    func testPeriodShopLabelUsesOnlyFreshlyAuthorizedOwnedShopEvidence() async throws {
        let (model, service, _, scope) = try await setup()
        let known = try XCTUnwrap(model.ownedShops.first(where: { $0.shopId == shop }))
        let reference = HistoryCopy.text("Shop reference") + " · " + shop
        XCTAssertEqual(model.periodShopLabel(shop), HistoryCopy.shop(known))
        service.ownedSources = []
        await model.loadOwnedShops()
        XCTAssertEqual(model.periodShopLabel(shop), reference)
        service.ownedSources = nil
        await model.loadOwnedShops()
        XCTAssertEqual(model.periodShopLabel(shop), HistoryCopy.shop(known))
        scope.value = nil
        XCTAssertEqual(model.periodShopLabel(shop), reference)
    }

    func testPeriodAssignmentRejectsAStaleSelectionAfterSourcesRefresh() async throws {
        let (model, service, _, _) = try await setup()
        model.beginPeriod()
        model.periodDraft?.shopIDs = []
        XCTAssertTrue(model.canAssignPeriodShop(shop))
        service.ownedSources = []
        await model.loadOwnedShops()
        model.assignPeriodShop(shop)
        XCTAssertEqual(model.periodDraft?.shopIDs, [])
        service.ownedSources = nil
        await model.loadOwnedShops()
        model.assignPeriodShop(shop)
        model.assignPeriodShop(shop)
        XCTAssertEqual(model.periodDraft?.shopIDs, [shop])
        XCTAssertFalse(model.canAssignPeriodShop(shop))
    }
    func testSavedPeriodUsesFreshPagedOwnershipForRawAndCalculatedEditActions() async throws {
        let (model, service, _, _) = try await setup()
        let owned = try await service.historyOwnedShops(cursor: nil)
        let other = HistoryOwnedShop(shopId: UUID().uuidString.lowercased(), createdAt: "2025-01-01T00:00:00Z", phase: "closed", revision: 1, authorityEpoch: 1)
        service.ownedPages[nilKey] = .init(shops: [other], nextCursor: other.shopId)
        service.ownedPages[other.shopId] = owned
        for analyze in [false, true] {
            await model.openPeriod(service.saved.periodId, analyze: analyze)
            XCTAssertTrue(model.canEditSelectedPeriod)
            service.ownedPages[other.shopId] = .init(shops: [], nextCursor: nil)
            await model.openPeriod(service.saved.periodId, analyze: analyze)
            XCTAssertNotNil(model.selectedPeriod)
            XCTAssertFalse(model.canEditSelectedPeriod)
            model.editSelectedPeriod()
            XCTAssertNil(model.periodDraft)
            service.ownedPages[other.shopId] = owned
        }
    }
    func testPartialPeriodClearsFullEnvelopeBeforeAwaitAndHidesPendingPlan() async throws {
        let (model, service, _, _) = try await setup()
        await model.openPeriod(service.saved.periodId, analyze: true); model.editSelectedPeriod()
        XCTAssertNotNil(model.selectedPeriod); XCTAssertNotNil(model.periodDraft)
        service.beforePeriodRead = {
            XCTAssertNil(model.selectedPeriod); XCTAssertNil(model.periodAnalysis); XCTAssertNil(model.periodDraft)
        }
        service.analysis = .permittedOnly(service.subtotal)
        await model.openPeriod(service.saved.periodId, analyze: true)
        XCTAssertNil(model.selectedPeriod); XCTAssertNil(model.periodDraft)
        guard case .permittedOnly = model.periodAnalysis else { return XCTFail("Expected only permitted subtotal") }
        XCTAssertNil(model.pending)
    }
    func testPeriodSourceShowsItsDatedRefundAndRequiresTheSameEvidenceRevision() async throws {
        let (model, service, _, _) = try await setup()
        let version = HistorySourceVersion(shopRevision: 3, authorityEpoch: 1, financialRevision: 3)
        let charge = ShopperFinancialEntry(kind: .postedCharge, amountMinor: 3800, occurredAt: "2025-01-03T10:00:00Z", sourceText: "Friday pickup")
        let credit = UUID()
        let pending = ShopperFinancialEntry(kind: .pendingCredit, amountMinor: 400, occurredAt: charge.occurredAt, sourceText: "Receipt",
                                            creditId: credit, chargeEvidenceKey: charge.evidenceKey)
        let posted = ShopperFinancialEntry(kind: .postedCredit, amountMinor: 400, occurredAt: "2025-01-05T10:00:00Z", sourceText: "Statement",
                                           creditId: credit, chargeEvidenceKey: charge.evidenceKey)
        let zero = HistoryMoneyRange(lowerMinor: 0, upperMinor: 0)
        let net = HistoryMoneyRange(lowerMinor: 3400, upperMinor: 3400)
        let shop = HistoryShopBudgetSummary(shopId: service.shop, sourceVersion: version, postedNetMinor: 3400,
            pendingCreditsMinor: 0, includedCreditsMinor: 0, paymentHoldsMinor: 0, expectedUnpaid: zero,
            projectedCommitment: net, reconciledEntered: true)
        service.analysis = .permittedOnly(.init(shops: [shop], postedNetMinor: 3400, pendingCreditsMinor: 0, includedCreditsMinor: 0,
            paymentHoldsMinor: 0, expectedUnpaid: zero, projectedCommitment: net))
        let id = try XCTUnwrap(UUID(uuidString: service.shop))
        service.source = .init(shopID: id, version: version, currency: "USD", entries: [charge, pending, posted])
        await model.openPeriod(service.saved.periodId, analyze: true)
        await model.openPeriodSource(service.shop, permitsAnalysis: { true })
        XCTAssertEqual(model.periodSource?.entries.last, posted)
        XCTAssertEqual(posted.recordedStatus(settled: true), financialText("Refund posted"))
        XCTAssertEqual(pending.recordedStatus(settled: true), financialText("Refund originally pending"))
        XCTAssertNil(model.selectedPeriod)
        service.source = .init(shopID: id, version: .init(shopRevision: 3, authorityEpoch: 1, financialRevision: 4),
                               currency: "USD", entries: [charge, pending, posted])
        await model.openPeriodSource(service.shop, permitsAnalysis: { true })
        XCTAssertNil(model.periodSource)
        XCTAssertNil(model.periodAnalysis)
        XCTAssertEqual(service.sourceReads, 2)
    }

    func testOpeningSourceAfterGrantLossClearsPeriodHeadingAndSkipsDeniedReceipt() async throws {
        let (model, service, _, _) = try await setup()
        await model.openPeriod(service.saved.periodId, analyze: true)
        XCTAssertEqual(model.periods.first?.heading?.title, service.saved.period.title)
        service.analysis = .permittedOnly(service.subtotal)
        await model.openPeriodSource(service.shop, permitsAnalysis: { true })
        XCTAssertNil(model.periods.first?.heading)
        XCTAssertNil(model.selectedPeriod)
        XCTAssertNil(model.periodSource)
        XCTAssertEqual(service.sourceReads, 0)
    }

    func testRefreshingPeriodListCannotKeepAnEarlierFullBalanceAfterAccessNarrows() async throws {
        let (model, service, _, _) = try await setup()
        let id = service.saved.periodId
        await model.openPeriod(id, analyze: true)
        XCTAssertNotNil(model.selectedPeriod)
        guard case .complete = model.periodAnalysis else { return XCTFail("Expected the initial full balance") }

        service.analysis = .permittedOnly(service.subtotal)
        service.beforePeriodList = {
            XCTAssertNil(model.selectedPeriod)
            XCTAssertNil(model.periodAnalysis)
            XCTAssertFalse(model.canEditSelectedPeriod)
        }
        await model.loadPeriods()
        XCTAssertEqual(model.periods.map(\.periodId), [id])
        XCTAssertNil(model.selectedPeriod)
        XCTAssertNil(model.periodAnalysis)
        await model.openPeriod(id, analyze: true)
        guard case .permittedOnly(let subtotal) = model.periodAnalysis else { return XCTFail("Expected the permitted subtotal") }
        XCTAssertEqual(subtotal, service.subtotal)
        XCTAssertNil(model.selectedPeriod)
    }
    func testPaidLapseClearsAnalysisAndRawPathNeedsFreshRead() async throws {
        let (model, service, _, _) = try await setup()
        await model.openPeriod(service.saved.periodId, analyze: true); XCTAssertNotNil(model.selectedPeriod)
        service.analysisError = ClientError.service(status: 403, code: "membership_inactive", correlationID: nil, retryAfter: nil)
        await model.openPeriod(service.saved.periodId, analyze: true)
        XCTAssertTrue(model.authorized); XCTAssertNil(model.selectedPeriod); XCTAssertNil(model.periodAnalysis)
        let reads = service.rawReads; await model.openPeriod(service.saved.periodId)
        XCTAssertEqual(service.rawReads, reads + 1); XCTAssertEqual(model.selectedPeriod, service.saved); XCTAssertNil(model.periodAnalysis)
    }
    func testPendingPlanIsNotExposedAfterLostPaidOrSourceAuthority() async throws {
        let (model, service, store, box) = try await setup()
        model.beginPeriod(); model.periodDraft?.title = "Private funding"; model.periodDraft?.budget = "100"; model.reviewPeriod(); model.approved = true
        service.losePeriodResponse = true; await model.applyReviewed(); XCTAssertNotNil(model.pending)
        service.authorizationError = ClientError.service(status: 403, code: "membership_inactive", correlationID: nil, retryAfter: nil)
        let reopened = HistoryFeatureModel(service: service, store: store, runtime: { box.value }); await reopened.load()
        XCTAssertNil(reopened.pending); XCTAssertNil(reopened.periodDraft); XCTAssertNil(reopened.selectedPeriod)
        XCTAssertTrue(reopened.hasUnresolvedWrite); XCTAssertFalse(reopened.canEdit); XCTAssertEqual(service.periodSends.count, 1)
        XCTAssertFalse(reopened.periods.isEmpty); XCTAssertFalse(reopened.ownedShops.isEmpty)
    }
    func testUnavailablePendingSourceKeepsReadAccessAndReopensExactRetryAfterAuthorityReturns() async throws {
        let (model, service, store, box) = try await setup()
        model.beginPeriod(); model.periodDraft?.title = "Private funding"; model.periodDraft?.budget = "100"
        model.reviewPeriod(); model.approved = true; service.losePeriodResponse = true
        await model.applyReviewed()
        let original = try XCTUnwrap(model.pending)
        service.authorizationError = ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
        let reopened = HistoryFeatureModel(service: service, store: store, runtime: { box.value })
        await reopened.load()
        XCTAssertTrue(reopened.authorized)
        XCTAssertTrue(reopened.hasUnresolvedWrite); XCTAssertFalse(reopened.canEdit)
        XCTAssertNil(reopened.pending); XCTAssertNil(reopened.periodDraft)
        XCTAssertFalse(reopened.periods.isEmpty)
        await reopened.retry()
        XCTAssertEqual(service.periodSends.count, 1)
        let retained = await store.read()
        XCTAssertEqual(retained.pending, [original])
        service.authorizationError = nil
        await reopened.load()
        XCTAssertEqual(reopened.pending, original)
        XCTAssertEqual(service.periodSends.count, 1)
    }
    func testPartialResponseHidesPendingPrivatePlanAndBlocksNewWrite() async throws {
        let (model, service, store, _) = try await setup()
        model.beginPeriod(); model.periodDraft?.title = "Private funding"; model.periodDraft?.budget = "100"
        model.reviewPeriod(); model.approved = true; service.losePeriodResponse = true; await model.applyReviewed()
        XCTAssertNotNil(model.pending)
        service.analysis = .permittedOnly(service.subtotal)
        await model.openPeriod(service.saved.periodId, analyze: true)
        XCTAssertNil(model.pending); XCTAssertNil(model.periodDraft); XCTAssertNil(model.selectedPeriod)
        XCTAssertTrue(model.hasUnresolvedWrite); XCTAssertFalse(model.canEdit)
        let saved = await store.read(); XCTAssertEqual(saved.pending.count, 1)
    }
    func testExplicitStatusClearDoesNotSendOrInventConfirmation() async throws {
        let (model, service, store, _) = try await setup(); enterObservation(model); model.approved = true
        service.loseObservationResponse = true; await model.applyReviewed(); XCTAssertNotNil(model.pending)
        service.observationReadError = ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
        await model.clearPendingAfterStatusReview()
        XCTAssertNil(model.pending); XCTAssertFalse(model.hasUnresolvedWrite); XCTAssertNil(model.selectedObservation)
        XCTAssertEqual(service.observationSends.count, 1)
        let state = await store.read(); XCTAssertTrue(state.pending.isEmpty); XCTAssertTrue(state.observations.isEmpty)
        XCTAssertEqual(model.notice, HistoryCopy.text("The local retry was cleared after checking current access and record status. This does not undo a saved record or confirm the original result."))
    }
    func testStatusClearNeedsFreshAuthorityAndPreservesPrivateRetryOnDenial() async throws {
        let (model, service, store, _) = try await setup(); enterObservation(model); model.approved = true
        service.loseObservationResponse = true; await model.applyReviewed()
        service.authorizationError = ClientError.accessEnded
        await model.clearPendingAfterStatusReview()
        XCTAssertFalse(model.authorized); XCTAssertNil(model.pending); XCTAssertNil(model.selectedObservation)
        let state = await store.read(); XCTAssertEqual(state.pending.count, 1); XCTAssertTrue(state.observations.isEmpty)
    }
    func testOriginalPeriodRevisionAndBytesSurviveUncertainRetry() async throws {
        let (model, service, _, _) = try await setup()
        await model.openPeriod(service.saved.periodId); model.editSelectedPeriod(); model.periodDraft?.budget = "200"
        model.reviewPeriod(); model.approved = true; service.losePeriodResponse = true; await model.applyReviewed()
        service.saved = .init(periodId: service.saved.periodId, revision: 99, period: service.saved.period)
        service.losePeriodResponse = false; await model.retry()
        XCTAssertEqual(service.periodSends.count, 2); XCTAssertEqual(service.periodSends[0].baseRevision, 1)
        XCTAssertEqual(service.periodSends[0].bytes, service.periodSends[1].bytes)
    }
    func testPricePaginationFilterAndAuthorizationFailureDoNotRetainHistory() async throws {
        let (model, service, _, _) = try await setup()
        let first = try service.observation(channel: .warehouse, mode: .pickup, branch: "North")
        let second = try service.observation(channel: .retailerWebsite, mode: .delivery, branch: "South")
        service.pricePages[nilKey] = .init(observations: [first], nextCursor: first.id)
        service.pricePages[first.id] = .init(observations: [second], nextCursor: nil)
        XCTAssertEqual(model.priceLoad, .idle)
        model.filter.branch = "south"
        await model.loadPriceHistory()
        XCTAssertEqual(model.priceLoad, .loaded)
        XCTAssertTrue(model.filteredObservations.isEmpty)
        XCTAssertEqual(model.observationCursor, first.id)
        XCTAssertTrue(model.filter.isActive)
        await model.loadPriceHistory(more: true)
        XCTAssertEqual(model.filteredObservations.map(\.id), [second.id])
        model.filter = HistoryPriceFilter()
        XCTAssertFalse(model.filter.isActive)
        XCTAssertEqual(model.observations.count, 2)
        model.filter.channel = "warehouse"; model.filter.mode = "pickup"; model.filter.branch = "north"
        XCTAssertEqual(model.filteredObservations.map(\.id), [first.id])
        model.filter.from = Date().addingTimeInterval(1000); XCTAssertTrue(model.filteredObservations.isEmpty)
        service.priceError = ClientError.accessEnded; await model.loadPriceHistory()
        XCTAssertTrue(model.observations.isEmpty); XCTAssertFalse(model.authorized)
    }
    func testRepeatedCursorIsRejectedWithoutDuplicateRows() async throws {
        let (model, service, _, _) = try await setup(); let first = try service.observation()
        service.pricePages[nilKey] = .init(observations: [first], nextCursor: first.id)
        service.pricePages[first.id] = .init(observations: [first], nextCursor: first.id)
        await model.loadPriceHistory(); await model.loadPriceHistory(more: true)
        XCTAssertTrue(model.observations.isEmpty); XCTAssertNil(model.observationCursor)
    }
    func testMoneyUnknownPackAndTerminalReservationEvidenceRemainDistinct() throws {
        XCTAssertEqual(try HistoryMoney.minor("3,49"), 349); XCTAssertEqual(try HistoryMoney.minor("0"), 0)
        XCTAssertNil(try HistoryMoney.minor("", optional: true)); XCTAssertThrowsError(try HistoryMoney.minor(""))
        XCTAssertThrowsError(try HistoryMoney.minor("1,000.00"))
        let fixture = try HistoryFixtureService()
        let final = try HistoryFutureReservation(originalText: "Deferred shop", amountMinor: 1200, plannedAt: "2025-01-03T10:00:00-05:00", state: .released)
        var period = fixture.saved.period; period.reservations = [final]
        var draft = HistoryPeriodDraft(.init(periodId: period.id, revision: 1, period: period))
        XCTAssertEqual(try draft.dto().reservations, [final])
        draft.reservations[0].state = "reserved"; XCTAssertThrowsError(try draft.dto())
        draft = HistoryPeriodDraft(.init(periodId: period.id, revision: 1, period: period)); draft.reservations = []
        XCTAssertThrowsError(try draft.dto())
    }
    func testRealPendingStoreEpochAndAtomicCompletion() async throws {
        let service = try HistoryFixtureService()
        let intent = try await service.preparePriceObservation(service.observation())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryPendingStore(url: url); let epoch = await store.epoch()
        try await store.save(.observation(intent), expectedEpoch: epoch)
        try await store.save(.observation(intent), expectedEpoch: epoch)
        var state = try await store.read(); XCTAssertEqual(state.pending.count, 1)
        let competing = try await service.preparePriceObservation(service.observation())
        do { try await store.save(.observation(competing), expectedEpoch: epoch); XCTFail("Competing action accepted") } catch {}
        try await store.complete(.observation(intent), expectedEpoch: epoch)
        state = try await store.read(); XCTAssertTrue(state.pending.isEmpty); XCTAssertEqual(state.observations.count, 1)
        try await store.purge()
        do { try await store.save(.observation(intent), expectedEpoch: epoch); XCTFail("Purged work recreated") } catch {}
        do { try await store.complete(.observation(intent), expectedEpoch: epoch); XCTFail("Purged reference recreated") } catch {}
        state = try await store.read(); XCTAssertTrue(state.pending.isEmpty); XCTAssertTrue(state.observations.isEmpty)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}

private let nilKey = "initial"
@MainActor private final class HistoryScopeBox { var value: HistoryRuntimeScope?; init(_ value: HistoryRuntimeScope) { self.value = value } }
@MainActor private final class HistoryFixtureService: HistoryServing {
    let household = "10000000-0000-4000-8000-000000000001", member = "10000000-0000-4000-8000-000000000002", shop = "10000000-0000-4000-8000-000000000003"
    var saved: HistorySavedBudgetPeriod
    let subtotal: HistoryPermittedSubtotal
    var analysis: HistoryPeriodResponse
    var ownedPages: [String: HistoryOwnedShopPage] = [:]
    var ownedSources: [HistoryOwnedShop]?
    var pricePages: [String: HistoryPriceObservationPage] = [:]
    var readablePages: [String: HistoryReadableShopPage] = [:]
    var packLabelsByID: [String: String] = [:]
    var priceError: Error?, analysisError: Error?, authorizationError: Error?, observationReadError: Error?
    var beforeOwnedList: (() throws -> Void)?
    var beforePeriodList: (() -> Void)?
    var beforePrepare: (() async throws -> Void)?, beforePeriodRead: (() async -> Void)?
    var beforeObservationSend: ((PriceObservationIntent) async throws -> Void)?
    var loseObservationResponse = false, losePeriodResponse = false
    var observationSends: [PriceObservationIntent] = [], periodSends: [BudgetPeriodIntent] = []
    var rawReads = 0
    init() throws {
        let period = try HistoryBudgetPeriod(title: "Private period", startsAt: "2025-01-01T00:00:00Z", endsAt: "2025-01-15T00:00:00Z", timeZoneId: "America/New_York", shopBudgetMinor: 10000, alreadyExcludedReserveMinor: 1000, shopIds: [shop], reservations: [], reviewedCompleteAt: nil)
        saved = .init(periodId: period.id, revision: 1, period: period)
        subtotal = .init(shops: [], postedNetMinor: 0, pendingCreditsMinor: 0, includedCreditsMinor: 0, paymentHoldsMinor: 0, expectedUnpaid: .init(lowerMinor: 0, upperMinor: nil), projectedCommitment: .init(lowerMinor: 0, upperMinor: nil))
        analysis = .complete(.init(periodId: period.id, revision: 1, period: period, permitted: subtotal, futureReservedMinor: 0, remaining: .init(minimumMinor: nil, maximumMinor: 10000), reconciledEnteredPeriod: false))
    }
    func observation(channel: HistoryPriceChannel = .storeShelf, mode: HistoryFulfillmentMode = .inStore, branch: String = "North") throws -> HistoryPriceObservation {
        try .init(shopId: shop, itemName: "Oats", packLabel: "12 oz", usablePack: nil, price: .exact(minor: 349), store: "Store", branch: branch, channel: channel, mode: mode, eligibility: "", observedAt: "2025-01-02T12:00:00Z", sourceText: "Shelf label", sourceLocale: "en-US")
    }
    func historyOwnedShops(cursor: String?) async throws -> HistoryOwnedShopPage { try beforeOwnedList?(); return ownedPages[cursor ?? nilKey] ?? .init(shops: ownedSources ?? [.init(shopId: shop, createdAt: "2025-01-01T00:00:00Z", phase: "closed", revision: 1, authorityEpoch: 1)], nextCursor: nil) }
    func historyReadableShops(cursor: String?) async throws -> HistoryReadableShopPage { readablePages[cursor ?? nilKey] ?? .init(shopIds: [shop], nextCursor: nil) }
    func priceObservations(cursor: String?) async throws -> HistoryPriceObservationPage { if let priceError { throw priceError }; return pricePages[cursor ?? nilKey] ?? .init(observations: [], nextCursor: nil) }
    func priceObservation(observationID: String) async throws -> HistoryPriceObservation {
        if let observationReadError { throw observationReadError }
        var value = try observation()
        value.id = observationID
        if let pack = packLabelsByID[observationID] { value.packLabel = pack }
        return value
    }
    var source: ShopperFinancialRecord?
    var spending: HistoryPermittedSubtotal?
    var mealShopper = true
    var mealPhase = "placed"
    var spendingReads = 0, mealReads = 0, deliveryReads = 0
    let mealIDs = (0..<5).map { _ in UUID().uuidString }
    func paydaySubtotal(posted: Int = 2000, upper: Int? = 2000, revision: Int = 1, currency: String = "USD") -> HistoryPermittedSubtotal {
        let projected = HistoryMoneyRange(lowerMinor: posted, upperMinor: upper)
        let unpaid = HistoryMoneyRange(lowerMinor: 0, upperMinor: upper.map { $0 - posted })
        let row = HistoryShopBudgetSummary(shopId: shop, sourceVersion: .init(shopRevision: 1, authorityEpoch: 1, financialRevision: revision),
            currency: currency, postedNetMinor: posted, pendingCreditsMinor: 250, includedCreditsMinor: 100, paymentHoldsMinor: 500,
            expectedUnpaid: unpaid, projectedCommitment: projected, reconciledEntered: false)
        return .init(shops: [row], currency: currency, postedNetMinor: posted, pendingCreditsMinor: 250, includedCreditsMinor: 100,
                     paymentHoldsMinor: 500, expectedUnpaid: unpaid, projectedCommitment: projected)
    }
    func budgetHistory(shopIDs: [String], currency: String) async throws -> HistoryPermittedSubtotal {
        spendingReads += 1
        return spending ?? subtotal
    }
    private func paydayRows(original: Bool) -> [[String: Any]] {
        func entry(_ index: Int, _ kind: String, _ date: String?) -> [String: Any] {
            let day: Any = date.map { $0 as Any } ?? NSNull()
            return ["occurrenceId": mealIDs[index], "revision": 1,
                    "meal": ["title": "Beans", "kind": kind, "day": day, "portions": 2, "protected": false]]
        }
        return [entry(0, "dinner", original ? "2026-12-18" : "2026-12-20"), entry(1, "dinner", "2026-12-20"),
                entry(2, "lunch", "2026-12-19"), entry(3, "dinner", "2026-12-21"), entry(4, "dinner", nil)]
    }
    func mealPlan(shopID: UUID, currentWeek: Bool) async throws -> SharedMealPlan {
        guard currentWeek else { throw ClientError.configuration }
        mealReads += 1
        // Week responses have no completion fields. Only placed shops currently
        // expose the recovered dates in this projection.
        let rows = paydayRows(original: mealPhase != "placed")
        let json: [String: Any] = ["shopId": shopID.uuidString, "phase": mealPhase, "shopRevision": 1, "authorityEpoch": 1, "grantRevision": 1,
                                   "shopper": mealShopper, "adults": [], "meals": rows, "proposals": []]
        return try JSONDecoder().decode(SharedMealPlan.self, from: JSONSerialization.data(withJSONObject: json))
    }
    func deliveryEvidence(shopID: String) async throws -> SharedDeliveryPage {
        deliveryReads += 1
        var rows = paydayRows(original: true)
        rows[3]["completed"] = true
        let json: [String: Any] = ["shopId": shopID, "placedRevision": 1, "shopRevision": 1, "authorityEpoch": 1,
            "supplyRevision": 2, "recoveryRevision": 1, "coverageAvailable": true, "reservationsAvailable": true,
            "lines": [], "meals": rows, "sources": [], "nextCursor": NSNull()]
        return try JSONDecoder().decode(SharedDeliveryPage.self, from: JSONSerialization.data(withJSONObject: json))
    }
    private(set) var sourceReads = 0
    func historyFinancialRecord(shopID: String) async throws -> ShopperFinancialRecord {
        sourceReads += 1
        guard let source, source.shopID == UUID(uuidString: shopID) else { throw ClientError.invalidResponse }
        return source
    }
    func budgetPeriods(cursor: String?) async throws -> HistoryBudgetPeriodPage {
        beforePeriodList?()
        let heading = HistoryBudgetPeriodReference.Heading(saved.period)
        return .init(periods: [.init(periodId: saved.periodId, revision: saved.revision, updatedAt: "2025-01-01T00:00:00Z", heading: heading)], nextCursor: nil)
    }
    func budgetPeriod(periodID: String) async throws -> HistoryPeriodResponse { await beforePeriodRead?(); if let analysisError { throw analysisError }; return analysis }
    func savedBudgetPeriod(periodID: String) async throws -> HistorySavedBudgetPeriod { rawReads += 1; return saved }
    func preparePriceObservation(_ observation: HistoryPriceObservation) async throws -> PriceObservationIntent { try await beforePrepare?(); return try .init(subject: "adult", householdID: household, memberID: member, deviceID: "device", observation: observation) }
    func executePriceObservation(_ intent: PriceObservationIntent) async throws -> PriceObservationReceipt { try await beforeObservationSend?(intent); observationSends.append(intent); if loseObservationResponse { throw ClientError.invalidResponse }; return .init(observationId: intent.observation.id, shopId: intent.observation.shopId) }
    func prepareBudgetPeriod(_ period: HistoryBudgetPeriod, baseRevision: Int) async throws -> BudgetPeriodIntent { try await beforePrepare?(); return try .init(subject: "adult", householdID: household, memberID: member, deviceID: "device", baseRevision: baseRevision, period: period) }
    func executeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws -> BudgetPeriodReceipt { periodSends.append(intent); if losePeriodResponse { throw ClientError.invalidResponse }; return .init(periodId: intent.period.id, revision: intent.baseRevision + 1) }
    func authorizePriceObservation(_ intent: PriceObservationIntent) async throws { if let authorizationError { throw authorizationError } }
    func authorizeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws { if let authorizationError { throw authorizationError } }
}
private actor HistoryFixtureStore: HistoryPersisting {
    var state = HistoryStoredState(), generation = UUID()
    var saveFailure = false, completeFailure = false
    func epoch() -> UUID { generation }
    func read() -> HistoryStoredState { state }
    func setSaveFailure(_ value: Bool) { saveFailure = value }
    func setCompleteFailure(_ value: Bool) { completeFailure = value }
    func addReference(_ value: HistoryStoredReference) { state.observations.append(value) }
    func purge() { generation = UUID(); state = .init() }
    func save(_ pending: HistoryPendingWrite, expectedEpoch: UUID) throws {
        guard generation == expectedEpoch else { throw ClientError.cancelled }; if saveFailure { throw ClientError.configuration }; state.pending = [pending]
    }
    func complete(_ pending: HistoryPendingWrite, expectedEpoch: UUID) throws {
        guard generation == expectedEpoch else { throw ClientError.cancelled }; if completeFailure { throw ClientError.configuration }
        state.pending.removeAll { $0.id == pending.id }
        if case .observation(let value) = pending { state.observations.append(.init(subject: value.subject, householdID: value.householdID, memberID: value.memberID, shopID: value.observation.shopId, observationID: value.observation.id)) }
    }
    func remove(id: String, expectedEpoch: UUID) throws { guard generation == expectedEpoch else { throw ClientError.cancelled }; state.pending.removeAll { $0.id == id } }
    func remember(_ reference: HistoryStoredReference, expectedEpoch: UUID) throws { guard generation == expectedEpoch else { throw ClientError.cancelled }; state.observations.append(reference) }
}
