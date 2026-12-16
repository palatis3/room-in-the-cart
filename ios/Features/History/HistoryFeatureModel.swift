import Foundation
import Combine
import HouseholdClient
import CoreDomain

struct HistoryRuntimeScope: Equatable, Sendable {
    let generation: UUID; let subject: String; let householdID: String; let memberID: String; let currentShopID: String?
    let authorityStamp: String
    init(generation: UUID, subject: String, householdID: String, memberID: String, currentShopID: String?, authorityStamp: String = "") {
        self.generation = generation; self.subject = subject; self.householdID = householdID; self.memberID = memberID; self.currentShopID = currentShopID; self.authorityStamp = authorityStamp
    }
}
protocol HistoryServing: Sendable {
    func historyOwnedShops(cursor: String?) async throws -> HistoryOwnedShopPage
    func historyReadableShops(cursor: String?) async throws -> HistoryReadableShopPage
    func priceObservations(cursor: String?) async throws -> HistoryPriceObservationPage
    func priceObservation(observationID: String) async throws -> HistoryPriceObservation
    func budgetPeriods(cursor: String?) async throws -> HistoryBudgetPeriodPage
    func budgetPeriod(periodID: String) async throws -> HistoryPeriodResponse
    func budgetHistory(shopIDs: [String], currency: String) async throws -> HistoryPermittedSubtotal
    func mealPlan(shopID: UUID, currentWeek: Bool) async throws -> SharedMealPlan
    func deliveryEvidence(shopID: String) async throws -> SharedDeliveryPage
    func historyFinancialRecord(shopID: String) async throws -> ShopperFinancialRecord
    func savedBudgetPeriod(periodID: String) async throws -> HistorySavedBudgetPeriod
    func preparePriceObservation(_ observation: HistoryPriceObservation) async throws -> PriceObservationIntent
    func executePriceObservation(_ intent: PriceObservationIntent) async throws -> PriceObservationReceipt
    func prepareBudgetPeriod(_ period: HistoryBudgetPeriod, baseRevision: Int) async throws -> BudgetPeriodIntent
    func executeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws -> BudgetPeriodReceipt
    func authorizePriceObservation(_ intent: PriceObservationIntent) async throws
    func authorizeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws
}
extension HouseholdService: HistoryServing {}

enum HistoryReviewedWrite: Equatable {
    case observation(HistoryPriceObservation)
    case period(HistoryBudgetPeriod, baseRevision: Int)
}

@MainActor final class HistoryFeatureModel: ObservableObject {
    @Published var observationDraft = HistoryObservationDraft() { didSet { cancelReview() } }
    @Published var periodDraft: HistoryPeriodDraft? {
        didSet {
            // Expiring a period draft must not interrupt a separately reviewed manual price.
            if case .period = reviewed { cancelReview() }
            if paydayNightsConfirmed { paydayNightsConfirmed = false }
            if periodDraft?.isPayday != true || periodDraft?.id != oldValue?.id ||
                periodDraft?.shopIDs != oldValue?.shopIDs || periodDraft?.currency != oldValue?.currency {
                paydayEvidence = nil
                previousPaydayLimits = [:]
                previousPostedMinor = nil
            }
        }
    }
    @Published private(set) var paydayEvidence: HistoryPaydayEvidence? {
        didSet { if paydayNightsConfirmed { paydayNightsConfirmed = false } }
    }
    @Published var paydayNightsConfirmed = false {
        didSet { if !paydayNightsConfirmed, periodDraft?.isPayday == true, case .period = reviewed { cancelReview() } }
    }
    var hasReviewedPaydayNights: Bool {
        guard let paydayEvidence else { return false }
        return paydayEvidence.unverifiedDinnerShops.isEmpty || paydayNightsConfirmed
    }
    private(set) var previousPaydayLimits: [String: Int] = [:]
    private(set) var previousPostedMinor: Int?
    @Published var approved = false
    @Published var filter = HistoryPriceFilter()
    @Published private(set) var ownedShops: [HistoryOwnedShop] = []
    @Published private(set) var ownedShopCursor: String?
    @Published private(set) var readableShopCursor: String?
    @Published private(set) var observations: [HistoryPriceObservation] = []
    enum PriceLoad { case idle, loading, loaded, failed }
    @Published private(set) var priceLoad: PriceLoad = .idle
    @Published private(set) var observationCursor: String?
    @Published private(set) var savedObservationIDs: [String] = []
    @Published private(set) var selectedObservation: HistoryPriceObservation?
    @Published private(set) var periods: [HistoryBudgetPeriodReference] = []
    @Published private(set) var periodCursor: String?
    @Published private(set) var selectedPeriod: HistorySavedBudgetPeriod?
    @Published private(set) var periodAnalysis: HistoryPeriodResponse? {
        didSet { if periodAnalysis == nil { periodSource = nil; analyzedPeriodID = nil } }
    }
    @Published private(set) var periodSource: ShopperFinancialRecord?
    private var analyzedPeriodID: String?
    func closePeriodSource() { periodSource = nil }
    @Published private(set) var reviewed: HistoryReviewedWrite?
    @Published private(set) var pending: HistoryPendingWrite?
    @Published private(set) var hasUnresolvedWrite = false
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    private let service: any HistoryServing
    private let store: any HistoryPersisting
    private let runtime: () -> HistoryRuntimeScope?
    private let onAccessEnded: () async -> Void
    private var scope: HistoryRuntimeScope?
    private var generation = UUID()
    private var storeEpoch: UUID?
    private var confirmedID: String?
    struct OpenedSummary {
        let shopID: String
        let name: String
        let packLabel: String
        let store: String
        let observedAt: String
    }
    private var openedSummaries: [String: OpenedSummary] = [:]
    func openedSummary(for id: String) -> OpenedSummary? {
        guard authorized, savedObservationIDs.contains(id), let summary = openedSummaries[id.lowercased()],
              readableShopIDs.contains(summary.shopID),
              references.contains(where: { $0.observationID == id && $0.shopID == summary.shopID }) else { return nil }
        return summary
    }
    private var references: [HistoryStoredReference] = []
    private var seenPriceCursors = Set<String>()
    private var seenPeriodCursors = Set<String>()
    private var seenShopCursors = Set<String>()
    private var readableShopIDs = Set<String>()
    private var seenReadableCursors = Set<String>()

    init(service: any HistoryServing, store: any HistoryPersisting, runtime: @escaping () -> HistoryRuntimeScope?, onAccessEnded: @escaping () async -> Void = {}) {
        self.service = service; self.store = store; self.runtime = runtime; self.onAccessEnded = onAccessEnded
    }
    var authorized: Bool { scope != nil && scope == runtime() }
    var currentGeneration: UUID? { authorized ? generation : nil }
    var currentShopID: String? { authorized ? scope?.currentShopID : nil }
    var canEdit: Bool { authorized && !busy && storeEpoch != nil && !hasUnresolvedWrite }
    var canBeginObservation: Bool { canEdit && !ownedShops.isEmpty }
    var canReviewObservation: Bool { canEdit && ownedShop(observationDraft.shopID)?.currency == observationDraft.currency.rawValue }
    private func ownedShop(_ id: String?) -> HistoryOwnedShop? {
        ownedShops.first { $0.shopId.lowercased() == id?.lowercased() }
    }
    func periodShopLabel(_ id: String) -> String {
        if authorized, let shop = ownedShop(id) { return HistoryCopy.shop(shop) }
        return HistoryCopy.text("Shop reference") + " · " + id
    }
    func selectObservationShop(_ id: String?) {
        observationDraft.selectShop(ownedShop(id))
    }
    var canEditSelectedPeriod: Bool {
        guard canEdit, let period = selectedPeriod else { return false }
        return ownsSources(of: period)
    }
    private func ownsSources(of period: HistorySavedBudgetPeriod) -> Bool {
        let owned = Set(ownedShops.map { $0.shopId.lowercased() })
        return period.period.shopIds.allSatisfy { owned.contains($0.lowercased()) }
    }
    var canApply: Bool { canEdit && reviewed != nil && approved }
    func matchesMembership(_ context: MembershipContext?) -> Bool {
        guard authorized, let scope, let context else { return false }
        return context.householdID == scope.householdID && context.purchaserID == scope.memberID
    }
    func canReadPaidHistory(context: MembershipContext?, snapshot: MembershipSnapshot?, at now: Date) -> Bool {
        guard matchesMembership(context), let scope, let snapshot, snapshot.householdID == scope.householdID else { return false }
        return snapshot.hasPaidAccess(for: scope.memberID, now: now)
    }
    func discardPaidResults() {
        if priceLoad != .idle { priceLoad = .idle }
        if !observations.isEmpty { observations = [] }
        if observationCursor != nil { observationCursor = nil }
        seenPriceCursors.removeAll()
        if filter != HistoryPriceFilter() { filter = .init() }
        if periodAnalysis != nil {
            periodAnalysis = nil
            selectedPeriod = nil
        }
        if periodDraft != nil {
            periodDraft = nil
            notice = HistoryCopy.text("Planning access changed. Check your access before starting another draft.")
        }
    }
    var filteredObservations: [HistoryPriceObservation] { authorized ? observations.filter(filter.matches) : [] }
    func cancelReview() { reviewed = nil; approved = false }
    func invalidate() {
        generation = UUID(); scope = nil; storeEpoch = nil
        priceLoad = .idle
        ownedShops = []; ownedShopCursor = nil; readableShopIDs = []; readableShopCursor = nil; observations = []; observationCursor = nil; savedObservationIDs = []
        openedSummaries = [:]; selectedObservation = nil; periods = []; periodCursor = nil; selectedPeriod = nil; periodAnalysis = nil
        observationDraft = .init(); periodDraft = nil; filter = .init(); pending = nil; hasUnresolvedWrite = false; confirmedID = nil; references = []
        cancelReview(); notice = nil; seenPriceCursors = []; seenPeriodCursors = []; seenShopCursors = []; seenReadableCursors = []
    }
    func enforceRuntime() { if scope != nil && !authorized { invalidate() } }
    private func live(_ start: UUID) -> Bool { generation == start && authorized }
    func load() async {
        guard !Task.isCancelled, let current = runtime() else { return }
        if busy {
            // A remounted view can request access while an invalidated read or write
            // is still finishing. Preserve serialization with that operation.
            guard scope == nil else { return }
            let requestedGeneration = generation
            for await occupied in $busy.values {
                if !occupied { break }
            }
            guard !Task.isCancelled, generation == requestedGeneration, runtime() == current else { return }
        }
        invalidate(); scope = current; busy = true; defer { busy = false }; let start = generation
        do {
            let epoch = await store.epoch()
            let shops = try await service.historyOwnedShops(cursor: nil)
            let readable = try await service.historyReadableShops(cursor: nil)
            let page = try await service.budgetPeriods(cursor: nil)
            let saved = try await store.read()
            guard live(start) else { return }
            let candidate = saved.pending.first { $0.matches(current) }
            hasUnresolvedWrite = candidate != nil
            ownedShops = shops.shops; ownedShopCursor = shops.nextCursor
            readableShopIDs = Set(readable.shopIds); readableShopCursor = readable.nextCursor
            periods = page.periods; periodCursor = page.nextCursor
            storeEpoch = epoch; references = saved.observations.filter { $0.matches(current) }
            refreshReferences(); selectObservationShop(current.currentShopID)
            if let candidate {
                do { try await authorize(candidate) }
                catch ClientError.service(let status, let code, _, _) where status == 404 && code == "unavailable" {
                    // The write may need another pickup scope. Keep its private fields in
                    // the store while the freshly fetched read-only records stay available.
                    return
                }
            }
            guard live(start) else { return }; pending = candidate
        } catch { if live(start) { await fail(error) } }
    }
    func loadOwnedShops(more: Bool = false) async {
        guard authorized, !busy, !more || ownedShopCursor != nil else { return }
        busy = true; defer { busy = false }; let start = generation; let cursor = more ? ownedShopCursor : nil
        if !more { ownedShops = []; ownedShopCursor = nil; savedObservationIDs = []; seenShopCursors = [] }
        do {
            try await fetchOwnedShops(cursor: cursor, generation: start)
        } catch { if live(start) { ownedShops = []; ownedShopCursor = nil; savedObservationIDs = []; await fail(error) } }
    }
    private func fetchOwnedShops(cursor: String?, generation start: UUID) async throws {
        let page = try await service.historyOwnedShops(cursor: cursor)
        guard live(start) else { throw ClientError.cancelled }
        let existing = cursor == nil ? [] : ownedShops
        if cursor == nil { seenShopCursors = [] }
        try validatePage(ids: page.shops.map(\.shopId), existing: existing.map(\.shopId), next: page.nextCursor, cursor: cursor, seen: seenShopCursors)
        ownedShops = existing + page.shops
        ownedShopCursor = page.nextCursor
        if let cursor { seenShopCursors.insert(cursor) }
        refreshReferences()
    }
    func loadReadableShops(more: Bool = false) async {
        guard authorized, !busy, !more || readableShopCursor != nil else { return }
        busy = true; defer { busy = false }; let start = generation; let cursor = more ? readableShopCursor : nil
        if !more { openedSummaries = [:]; readableShopIDs = []; readableShopCursor = nil; savedObservationIDs = []; seenReadableCursors = [] }
        do {
            let page = try await service.historyReadableShops(cursor: cursor)
            guard live(start) else { return }
            try validatePage(ids: page.shopIds, existing: more ? Array(readableShopIDs) : [], next: page.nextCursor, cursor: cursor, seen: seenReadableCursors)
            readableShopIDs.formUnion(page.shopIds); readableShopCursor = page.nextCursor
            if let cursor { seenReadableCursors.insert(cursor) }; refreshReferences()
        } catch { if live(start) { readableShopIDs = []; readableShopCursor = nil; savedObservationIDs = []; await fail(error) } }
    }
    func loadPriceHistory(more: Bool = false, permitsResults: () -> Bool = { true }) async {
        guard authorized, !busy, !more || observationCursor != nil else { return }
        busy = true; defer { busy = false }; let start = generation; let cursor = more ? observationCursor : nil
        priceLoad = .loading
        if !more { observations = []; observationCursor = nil; seenPriceCursors = [] }
        do {
            let page = try await service.priceObservations(cursor: cursor)
            guard live(start) else { return }
            guard permitsResults() else { planningUnavailable(); return }
            try validatePage(ids: page.observations.map(\.id), existing: more ? observations.map(\.id) : [], next: page.nextCursor, cursor: cursor, seen: seenPriceCursors)
            priceLoad = .loaded
            observations += page.observations; observationCursor = page.nextCursor; if let cursor { seenPriceCursors.insert(cursor) }; notice = nil
        } catch {
            if live(start) {
                observations = []
                observationCursor = nil
                priceLoad = .failed
                await fail(error)
            }
        }
    }
    func loadPeriods(more: Bool = false) async {
        guard authorized, !busy, !more || periodCursor != nil else { return }
        busy = true; defer { busy = false }; let start = generation; let cursor = more ? periodCursor : nil
        // The index keeps references after a grant changes. Headings require all sources.
        // Opening a detail checks its current sources separately.
        selectedPeriod = nil
        periodAnalysis = nil
        if !more { periods = []; periodCursor = nil; seenPeriodCursors = [] }
        do {
            let page = try await service.budgetPeriods(cursor: cursor)
            guard live(start) else { return }
            try validatePage(ids: page.periods.map(\.periodId), existing: more ? periods.map(\.periodId) : [], next: page.nextCursor, cursor: cursor, seen: seenPeriodCursors)
            periods += page.periods; periodCursor = page.nextCursor; if let cursor { seenPeriodCursors.insert(cursor) }; notice = nil
        } catch { if live(start) { periods = []; periodCursor = nil; await fail(error) } }
    }
    func openObservation(_ id: String) async {
        guard authorized, !busy else { return }
        busy = true; defer { busy = false }; let start = generation; selectedObservation = nil
        openedSummaries.removeValue(forKey: id.lowercased())
        do {
            let value = try await service.priceObservation(observationID: id)
            guard live(start) else { return }
            guard value.id.lowercased() == id.lowercased() else { throw ClientError.invalidResponse }
            selectedObservation = value; notice = nil
            openedSummaries[value.id.lowercased()] = OpenedSummary(shopID: value.shopId, name: value.itemName, packLabel: value.packLabel,
                store: value.store, observedAt: value.observedAt)
            if let scope, let epoch = storeEpoch {
                let ref = HistoryStoredReference(subject: scope.subject, householdID: scope.householdID, memberID: scope.memberID, shopID: value.shopId, observationID: value.id)
                try await store.remember(ref, expectedEpoch: epoch)
                guard live(start) else { return }
                if !references.contains(ref) { references.append(ref); refreshReferences() }
            }
        } catch { if live(start) { selectedObservation = nil; await fail(error) } }
    }
    func openPeriod(_ id: String, analyze: Bool = false, sourceID: String? = nil, permitsAnalysis: () -> Bool = { true }) async {
        guard authorized, !busy else { return }
        busy = true; defer { busy = false }; let start = generation
        // Hide the prior title and envelope while rechecking this period.
        let row = periods.firstIndex { $0.periodId == id }
        if let row {
            let previous = periods[row]
            periods[row] = .init(periodId: id, revision: previous.revision, updatedAt: previous.updatedAt)
        }
        selectedPeriod = nil; periodAnalysis = nil; periodDraft = nil; cancelReview()
        do {
            if analyze {
                let value = try await service.budgetPeriod(periodID: id)
                guard live(start) else { return }
                guard permitsAnalysis() else { planningUnavailable(); return }
                periodAnalysis = value
                analyzedPeriodID = id
                let subtotal: HistoryPermittedSubtotal
                switch value {
                case .complete(let full):
                    selectedPeriod = .init(periodId: full.periodId, revision: full.revision, period: full.period)
                    subtotal = full.permitted
                case .permittedOnly(let permitted):
                    // Previously read headings could name a source whose grant has just ended.
                    periods = periods.map { .init(periodId: $0.periodId, revision: $0.revision, updatedAt: $0.updatedAt) }
                    pending = nil
                    subtotal = permitted
                }
                if let sourceID, let source = subtotal.shops.first(where: { $0.shopId == sourceID }) {
                    let record = try await service.historyFinancialRecord(shopID: sourceID)
                    guard live(start), analyzedPeriodID == id else { return }
                    guard permitsAnalysis() else { planningUnavailable(); return }
                    guard record.shopID == UUID(uuidString: sourceID), record.version == source.sourceVersion,
                          record.currency == source.currency else {
                        periodAnalysis = nil; selectedPeriod = nil
                        notice = HistoryCopy.text("Source evidence changed. Review period totals again.")
                        return
                    }
                    periodSource = record
                }
            } else {
                let value = try await service.savedBudgetPeriod(periodID: id)
                guard live(start) else { return }; selectedPeriod = value
            }
            if let selectedPeriod, !selectedPeriod.period.shopIds.isEmpty {
                // A read grant can survive loss of shopper authority. Refresh ownership
                // before offering an edit and include later pages for multi-shop plans.
                ownedShops = []; ownedShopCursor = nil
                try await fetchOwnedShops(cursor: nil, generation: start)
                while !ownsSources(of: selectedPeriod), let cursor = ownedShopCursor {
                    try await fetchOwnedShops(cursor: cursor, generation: start)
                }
            }
            if live(start), let selectedPeriod, let row, periods.indices.contains(row), periods[row].periodId == id,
               periods[row].revision == selectedPeriod.revision {
                periods[row] = .init(periodId: id, revision: selectedPeriod.revision, updatedAt: periods[row].updatedAt,
                                     heading: .init(selectedPeriod.period))
            }
            notice = nil
        } catch {
            if live(start) {
                selectedPeriod = nil
                periodAnalysis = nil
                await fail(error)
            }
        }
    }
    func openPeriodSource(_ shopID: String, permitsAnalysis: () -> Bool) async {
        guard let id = analyzedPeriodID, permitsAnalysis() else { return }
        await openPeriod(id, analyze: true, sourceID: shopID, permitsAnalysis: permitsAnalysis)
    }
    func beginObservation() { guard canBeginObservation else { return }; observationDraft = .init(); selectObservationShop(currentShopID); selectedObservation = nil; cancelReview() }
    func beginPeriod() {
        guard canEdit else { return }
        let currentShop = ownedShop(currentShopID)
        var draft = HistoryPeriodDraft(currency: currentShop.flatMap { Currency(rawValue: $0.currency) } ?? .groceryDefault())
        if let currentShop { draft.shopIDs = [currentShop.shopId] }
        periodDraft = draft
        selectedPeriod = nil
        periodAnalysis = nil
        cancelReview()
    }
    func canAssignPeriodShop(_ id: String) -> Bool {
        guard canEdit, let draft = periodDraft, draft.shopIDs.count < 100,
              ownedShop(id)?.currency == draft.currency.rawValue else { return false }
        return !draft.shopIDs.contains { $0.lowercased() == id.lowercased() }
    }
    func assignPeriodShop(_ id: String) {
        guard canAssignPeriodShop(id) else { return }
        periodDraft?.shopIDs.append(id)
    }
    func editSelectedPeriod() { guard canEditSelectedPeriod, let selectedPeriod else { return }; periodDraft = .init(selectedPeriod); cancelReview() }
    func beginPayday(revising: Bool, permits: () -> Bool) async {
        guard canEdit, permits() else { return }
        if revising {
            guard canEditSelectedPeriod, selectedPeriod?.period.reviewedCompleteAt == nil else { return }
            editSelectedPeriod()
            periodAnalysis = nil
        } else {
            beginPeriod()
        }
        periodDraft?.planToPayday()
        await refreshPayday(permits: permits)
    }

    func refreshPayday(permits: () -> Bool) async {
        guard canEdit, let draft = periodDraft, draft.isPayday else { return }
        guard permits() else { planningUnavailable(); return }
        busy = true; defer { busy = false }
        let start = generation
        let old = paydayEvidence
        let previous = HistoryPaydayAllocation(draft, evidence: old)
        cancelReview()
        paydayEvidence = nil
        previousPaydayLimits = [:]; previousPostedMinor = nil
        do {
            let evidence = try await paydaySources(draft, generation: start, permits: permits)
            guard live(start), periodDraft == draft else { return }
            guard permits() else { planningUnavailable(); return }
            if previous.issue == nil { previousPaydayLimits = previous.limits }
            previousPostedMinor = old?.spending.postedNetMinor
            paydayEvidence = evidence
            notice = nil
        } catch {
            if live(start) {
                if !permits() { planningUnavailable() }
                else { await fail(error) }
            }
        }
    }

    private func paydaySources(_ draft: HistoryPeriodDraft, generation start: UUID, permits: () -> Bool) async throws -> HistoryPaydayEvidence {
        let unavailable = ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
        guard draft.shopIDs.allSatisfy({ ownedShop($0)?.currency == draft.currency.rawValue }) else { throw unavailable }
        let spending = try await service.budgetHistory(shopIDs: draft.shopIDs, currency: draft.currency.rawValue)
        guard live(start), permits(), !Task.isCancelled else { throw ClientError.cancelled }
        guard HistoryPaydayEvidence(spending: spending, dinnerDays: []).matches(draft) else { throw unavailable }
        var dates = Set<String>(), unverified = Set<String>()
        for source in spending.shops {
            guard let shopID = UUID(uuidString: source.shopId) else { throw ClientError.invalidResponse }
            let plan = try await service.mealPlan(shopID: shopID, currentWeek: true)
            guard live(start), permits(), !Task.isCancelled else { throw ClientError.cancelled }
            guard plan.shopper, plan.shopId == shopID, plan.authorityEpoch == source.sourceVersion.authorityEpoch else { throw unavailable }
            guard plan.shopRevision == source.sourceVersion.shopRevision else {
                throw ClientError.service(status: 409, code: "stale_source", correlationID: nil, retryAfter: nil)
            }
            let dinners = plan.meals.filter { $0.meal.kind == "dinner" }
            guard !dinners.isEmpty else { continue }
            if plan.phase == "draft" || plan.phase == "frozen" {
                dates.formUnion(dinners.compactMap(\.meal.day))
                continue
            }
            // The week endpoint omits cooking completion. Delivery reads need
            // the selected shopper context and must never switch shop scope.
            guard plan.phase == "placed" || plan.phase == "closed",
                  currentShopID?.lowercased() == source.shopId.lowercased(),
                  scope?.authorityStamp.split(separator: "|").first == "shopper" else {
                unverified.insert(source.shopId)
                continue
            }
            let delivery: SharedDeliveryPage
            do { delivery = try await service.deliveryEvidence(shopID: source.shopId) }
            catch ClientError.service(409, "placed_order_required", _, _) {
                unverified.insert(source.shopId)
                continue
            }
            guard live(start), permits(), !Task.isCancelled else { throw ClientError.cancelled }
            guard delivery.shopId == shopID, delivery.authorityEpoch == plan.authorityEpoch else { throw unavailable }
            guard delivery.shopRevision == plan.shopRevision else {
                throw ClientError.service(status: 409, code: "stale_source", correlationID: nil, retryAfter: nil)
            }
            // Placed weeks have corrected dates. Closed weeks return original
            // dates, so never presume them current after a recovery.
            guard plan.phase != "closed" || delivery.recoveryRevision == 0,
                  let meals = delivery.meals, Set(dinners.map(\.id)).isSubset(of: Set(meals.map(\.id))) else {
                unverified.insert(source.shopId)
                continue
            }
            let cooked = Set(meals.filter { $0.completed == true }.map(\.id))
            for dinner in dinners where !cooked.contains(dinner.id) {
                if let day = dinner.meal.day { dates.insert(day) }
            }
        }
        return .init(spending: spending, dinnerDays: dates, unverifiedDinnerShops: unverified)
    }
    func reviewPublication(_ observation: HistoryPriceObservation) throws {
        cancelReview()
        guard canBeginObservation, let source = observation.sourceRevision, let assigned = ownedShops.first(where: {
            $0.shopId == observation.shopId
        }), assigned.revision == source.shopRevision, assigned.authorityEpoch == source.authorityEpoch, assigned.currency == observation.currency else { throw HistoryDraftError.invalid }
        try observation.validate()
        reviewed = .observation(observation)
        approved = false
        notice = nil
    }

    func reviewObservation() {
        guard canReviewObservation else { return }
        do { let value = try observationDraft.dto(); guard HistoryDate.date(value.observedAt)! <= Date().addingTimeInterval(300) else { throw HistoryDraftError.invalid }; reviewed = .observation(value); approved = false; notice = nil }
        catch { cancelReview(); notice = HistoryCopy.text("Check the item, pack, price evidence, store, branch, source and observed date before reviewing.") }
    }
    func reviewPeriod() {
        guard canEdit, let periodDraft else { return }
        guard !periodDraft.isPayday || hasReviewedPaydayNights else { cancelReview(); return }
        do {
            guard periodDraft.shopIDs.allSatisfy({ ownedShop($0)?.currency == periodDraft.currency.rawValue }) else { throw HistoryDraftError.invalid }
            let period = try periodDraft.isPayday
                ? HistoryPaydayAllocation(periodDraft, evidence: paydayEvidence).period(from: periodDraft) : periodDraft.dto()
            reviewed = .period(period, baseRevision: periodDraft.baseRevision)
            approved = false; notice = nil
        }
        catch { cancelReview(); notice = HistoryCopy.text("Check the period dates, time zone, budget, assigned shops and reservation evidence before reviewing.") }
    }
    func applyReviewed(permitsPeriod: () -> Bool = { true }) async {
        guard canApply, let action = reviewed, let epoch = storeEpoch else { return }
        // A seat can expire during preparation. An ordinary price observation only
        // needs its own shopper checks. Keep existing retries on their original path.
        if case .period = action, !permitsPeriod() { planningUnavailable(); return }
        busy = true; defer { busy = false }; let start = generation; notice = nil
        do {
            let value: HistoryPendingWrite
            switch action {
            case .observation(let observation): value = .observation(try await service.preparePriceObservation(observation))
            case .period(let period, let revision): value = .period(try await service.prepareBudgetPeriod(period, baseRevision: revision))
            }
            guard live(start), reviewed == action, approved else { return }
            if case .period = action, !permitsPeriod() { planningUnavailable(); return }
            if case .period(let period, _) = action, let draft = periodDraft, draft.isPayday {
                let fresh = try await paydaySources(draft, generation: start, permits: permitsPeriod)
                guard live(start), reviewed == action, approved, periodDraft == draft else { return }
                guard permitsPeriod() else { planningUnavailable(); return }
                let checked = HistoryPaydayAllocation(draft, evidence: fresh)
                guard fresh == paydayEvidence, (try? checked.period(from: draft)) == period else {
                    cancelReview()
                    previousPaydayLimits = Dictionary(uniqueKeysWithValues: period.reservations.map { ($0.id, $0.amountMinor) })
                    previousPostedMinor = paydayEvidence?.spending.postedNetMinor
                    paydayEvidence = fresh
                    notice = HistoryCopy.text("Spending or dinners changed. Check the revised limits before saving.")
                    return
                }
            }
            try await store.save(value, expectedEpoch: epoch)
            guard live(start) else { return }; pending = value; hasUnresolvedWrite = true; cancelReview()
            if case .period = action, !permitsPeriod() {
                // The original intent is durable. Reauthorize before revealing or retrying it.
                pending = nil
                planningUnavailable()
                return
            }
            await deliver(value, start: start, epoch: epoch)
        } catch {
            if live(start) {
                cancelReview()
                if case .period = action, periodDraft?.isPayday == true {
                    paydayEvidence = nil
                    if !permitsPeriod() { planningUnavailable(); return }
                }
                await fail(error)
            }
        }
    }
    func retry() async {
        guard authorized, !busy, let pending, let epoch = storeEpoch else { return }
        busy = true; defer { busy = false }; notice = nil
        await deliver(pending, start: generation, epoch: epoch)
    }
    /// Explicit local discard after a fresh authority/status check; this does not prove or undo a server mutation.
    func clearPendingAfterStatusReview() async {
        guard authorized, !busy, let value = pending, let epoch = storeEpoch else { return }
        busy = true; defer { busy = false }; let start = generation
        do {
            try await authorize(value)
            guard live(start) else { return }
            switch value {
            case .observation(let intent):
                do { _ = try await service.priceObservation(observationID: intent.observation.id) }
                catch ClientError.service(let status, _, _, _) where status == 404 { break }
            case .period(let intent):
                do { _ = try await service.savedBudgetPeriod(periodID: intent.period.id) }
                catch ClientError.service(let status, _, _, _) where status == 404 && intent.baseRevision == 0 { break }
            }
            guard live(start) else { return }
            try await store.remove(id: value.id, expectedEpoch: epoch)
            guard live(start) else { return }
            pending = nil; hasUnresolvedWrite = false; confirmedID = nil; cancelReview()
            selectedPeriod = nil; periodAnalysis = nil; periodDraft = nil; selectedObservation = nil
            notice = HistoryCopy.text("The local retry was cleared after checking current access and record status. This does not undo a saved record or confirm the original result.")
        } catch { if live(start) { await fail(error) } }
    }
    private func deliver(_ value: HistoryPendingWrite, start: UUID, epoch: UUID) async {
        do {
            if confirmedID != value.id {
                switch value {
                case .observation(let intent): _ = try await service.executePriceObservation(intent)
                case .period(let intent): _ = try await service.executeBudgetPeriod(intent)
                }
                guard live(start) else { return }; confirmedID = value.id
            } else {
                // A delayed local cleanup also reveals the saved result.
                do { try await authorize(value) }
                catch {
                    guard live(start) else { return }
                    pending = nil; periodDraft = nil; selectedObservation = nil
                    await fail(error)
                    return
                }
                guard live(start) else { return }
            }
            try await store.complete(value, expectedEpoch: epoch)
            guard live(start) else { return }
            if case .observation(let intent) = value, let scope {
                let ref = HistoryStoredReference(subject: scope.subject, householdID: scope.householdID, memberID: scope.memberID, shopID: intent.observation.shopId, observationID: intent.observation.id)
                if !references.contains(ref) { references.append(ref); refreshReferences() }
                selectedObservation = intent.observation
            } else if case .period = value {
                // Neither the old limits nor the original retry's receipt can
                // stand in for a freshly authorized, current period read.
                selectedPeriod = nil
                periodAnalysis = nil
            }
            pending = nil; hasUnresolvedWrite = false; confirmedID = nil; periodDraft = nil; observationDraft = .init()
            notice = HistoryCopy.text("The reviewed record was saved. Refresh its current record or analysis before making another change.")
        } catch {
            guard live(start) else { return }
            if confirmedID == value.id { notice = HistoryCopy.text("The record was saved. Retry to finish clearing its local retry record.") }
            else { await fail(error) }
        }
    }
    private func authorize(_ value: HistoryPendingWrite) async throws {
        switch value { case .observation(let intent): try await service.authorizePriceObservation(intent); case .period(let intent): try await service.authorizeBudgetPeriod(intent) }
    }
    private func refreshReferences() { savedObservationIDs = references.filter { readableShopIDs.contains($0.shopID) }.map(\.observationID) }
    private func validatePage(ids: [String], existing: [String], next: String?, cursor: String?, seen: Set<String>) throws {
        guard Set(ids).count == ids.count, Set(ids).isDisjoint(with: existing), next == nil || (next != cursor && !seen.contains(next!) && ids.contains(next!)) else { throw ClientError.invalidResponse }
    }
    private func planningUnavailable() {
        discardPaidResults()
        notice = HistoryCopy.text("Check your planning access for this household. Your authorized saved raw records remain available.")
    }

    private func fail(_ error: Error) async {
        switch error as? ClientError {
        case .sessionNeeded, .accessEnded:
            invalidate(); await onAccessEnded()
        case .cancelled: break
        case .service(let status, let code, _, _):
            if code == "membership_inactive" || code == "billing_unavailable" {
                if case .period = pending { pending = nil }
                planningUnavailable()
            } else if status == 403 || status == 404 {
                invalidate(); notice = HistoryCopy.text("This record is unavailable in your current access. Refresh your household before trying again.")
            } else if status == 409 {
                cancelReview(); notice = HistoryCopy.text("The saved facts changed. Refresh and review a new action; an existing retry keeps its original bytes and revision.")
            } else { notice = HistoryCopy.text("The result is not confirmed. Keep the original retry and reconcile it before starting another action.") }
        default: notice = HistoryCopy.text("The result is not confirmed. Keep the original retry and reconcile it before starting another action.")
        }
    }
}
