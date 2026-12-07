import Foundation
import HouseholdClient
import SwiftUI

@MainActor
final class SharedFallbackModel: ObservableObject {
    let shopID: UUID
    private let service: HouseholdService
    private let store: FallbackPendingStore
    private let authorized: () -> Bool
    private var generation = UUID()
    private var storeEpoch: UUID?
    private var rankingID: UUID?
    private var seatExpiryTask: Task<Void, Never>?
    private var rankingExpiryTask: Task<Void, Never>?
    @Published private(set) var library: SharedFallbackLibrary?
    @Published private(set) var paidUntil: Date? {
        didSet {
            seatExpiryTask?.cancel()
            guard let until = paidUntil else { return }
            seatExpiryTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
                self?.expireSuggestions()
            }
        }
    }
    @Published private(set) var pending: PendingFallbackWrite?
    @Published private(set) var ranking: SharedFallbackOptions?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?

    init(shopID: UUID, service: HouseholdService, store: FallbackPendingStore, authorized: @escaping () -> Bool) {
        self.shopID = shopID
        self.service = service
        self.store = store
        self.authorized = authorized
    }

    var live: Bool { authorized() }
    var canSuggest: Bool { live && (paidUntil.map { $0 > Date() } ?? false) }
    private func current(_ token: UUID) -> Bool { generation == token && live && !Task.isCancelled }

    func invalidate() {
        generation = UUID()
        discardRanking()
        library = nil
        pending = nil
        paidUntil = nil
        storeEpoch = nil
        notice = nil
        busy = false
    }

    func expireSuggestions() {
        guard !canSuggest else { return }
        endAssistance()
    }

    func endAssistance() {
        paidUntil = nil
        discardRanking()
    }

    func refreshAfterBlockingPublication() async {
        invalidate()
        await load()
        if live, notice == nil { notice = ht("Sender blocked.") }
    }

    func load() async {
        guard live, !busy else { return }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            try await refresh(token)
            guard current(token) else { return }
            // Retained household recipes and withdrawal remain available after membership ends.
            paidUntil = nil
            do {
                let expiry = try await service.assistanceValidUntil(shopID: shopID.uuidString.lowercased())
                guard current(token) else { return }
                paidUntil = expiry
            } catch ClientError.transport {
                if current(token) { notice = fallbackText("Couldn’t check membership. Refresh to try again.") }
            } catch let ClientError.service(status, _, _, _) where status == 429 || status >= 500 {
                if current(token) { notice = fallbackText("Couldn’t check membership. Refresh to try again.") }
            }
        } catch { fail(error, token: token) }
    }

    private func refresh(_ token: UUID) async throws {
        let epoch = await store.epoch()
        let fresh = try await service.acceptedFallbacks(shopID: shopID.uuidString.lowercased())
        let saved = try await store.read().first(where: { fresh.belongsToSameDevice(as: $0) })
        guard current(token), fresh.shopId == shopID else { throw ClientError.cancelled }
        storeEpoch = epoch
        library = fresh
        pending = saved
        ranking = nil
        notice = nil
    }

    func approvedIdeas(reviewed: SharedFallbackLibrary) async throws -> [SharedMealIdeaPage.Idea] {
        guard canSuggest, library == reviewed else { throw ClientError.cancelled }
        let token = generation
        let page = try await service.sharedMealIdeas(shopID: shopID)
        guard current(token), canSuggest, library == reviewed, page.shopId == shopID,
              page.shopRevision == reviewed.shopRevision, page.authorityEpoch == reviewed.authorityEpoch else { throw ClientError.cancelled }
        return page.ideas.filter { $0.state == "approved" }
    }

    func source(_ source: SharedFallbackSource, reviewed: SharedFallbackLibrary) async throws -> SharedFallbackSourcePreview {
        guard live, canSuggest, !busy, pending == nil, library == reviewed else { throw ClientError.cancelled }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let result = try await service.fallbackSource(source, reviewed: reviewed)
            guard current(token), canSuggest, library == reviewed else { throw ClientError.cancelled }
            return result
        } catch {
            fail(error, token: token)
            throw error
        }
    }

    @discardableResult func save(_ edit: SharedFallbackEdit, reviewed: SharedFallbackLibrary) async -> Bool {
        guard live, !busy, pending == nil, library == reviewed, let epoch = storeEpoch else { return false }
        if case .accept = edit, !canSuggest { return false }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let intent = try await service.prepareFallback(edit, reviewed: reviewed, clientKey: UUID())
            guard current(token), library == reviewed else { throw ClientError.cancelled }
            if case .accept = edit, !canSuggest { return false }
            try await store.save(intent, expectedEpoch: epoch)
            guard current(token) else { throw ClientError.cancelled }
            pending = intent
            ranking = nil
            try await deliver(intent, epoch: epoch, token: token)
            return true
        } catch {
            fail(error, token: token)
            return false
        }
    }

    func retry() async {
        guard live, !busy, let pending, let library, library.belongsToSameDevice(as: pending), let epoch = storeEpoch else { return }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do { try await deliver(pending, epoch: epoch, token: token) }
        catch { fail(error, token: token) }
    }

    private func deliver(_ intent: PendingFallbackWrite, epoch: UUID, token: UUID) async throws {
        let receipt = try await service.executeFallback(intent)
        guard current(token) else { throw ClientError.cancelled }
        try await store.complete(intent, expectedEpoch: epoch)
        guard current(token) else { throw ClientError.cancelled }
        pending = nil
        try await refresh(token)
        // A recovered receipt can predate a later change to this recipe.
        guard current(token), let library, library.registryRevision == receipt.registryRevision else { return }
        notice = receipt.accepted ? fallbackText("Recipe accepted for household suggestions.") : fallbackText("Household approval withdrawn.")
    }

    /// A failed or stale write remains available for exact retry until the shopper checks the current registry.
    func clearRetryAfterReview(_ reviewed: SharedFallbackLibrary) async {
        guard live, !busy, let pending, let epoch = storeEpoch, library == reviewed else { return }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let currentLibrary = try await service.acceptedFallbacks(shopID: shopID.uuidString.lowercased())
            guard current(token), currentLibrary == reviewed, currentLibrary.belongsToSameDevice(as: pending) else {
                if current(token) { try await refresh(token) }
                return
            }
            try await store.complete(pending, expectedEpoch: epoch)
            guard current(token) else { return }
            self.pending = nil
            notice = nil
        } catch { fail(error, token: token) }
    }

    func rank(_ reviews: [SharedFallbackReview], trip: SharedFallbackTrip?, occurrence: UUID,
              page: SharedRecoveryPage, reviewed: SharedFallbackLibrary) async {
        guard live, canSuggest, !busy, pending == nil, library == reviewed else { return }
        let token = generation
        busy = true
        discardRanking()
        let read = UUID()
        rankingID = read
        defer { if generation == token { busy = false } }
        do {
            let result = try await service.recoveryOptions(reviews, trip: trip, for: occurrence, reviewed: page, library: reviewed)
            guard current(token), rankingID == read, library == reviewed, canSuggest, let expiry = result.assistanceValidUntil, expiry > Date() else { return }
            paidUntil = expiry
            ranking = result
            scheduleRankingExpiry(result)
            notice = nil
        } catch { fail(error, token: token) }
    }

    private func scheduleRankingExpiry(_ result: SharedFallbackOptions) {
        rankingExpiryTask?.cancel()
        let deadline = result.target.due.flatMap(serviceDate)
        var boundaries = result.options.compactMap { option in
            deadline?.addingTimeInterval(-Double(option.minutes) * 60)
        }
        boundaries += result.options.filter { $0.kind == "topUp" }.compactMap {
            serviceDate($0.intent.reviewedAt)?.addingTimeInterval(600)
        }
        guard let until = boundaries.min() else { return }
        let read = rankingID
        rankingExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) } catch { return }
            guard let self, self.rankingID == read, self.ranking == result else { return }
            self.discardRanking()
            self.notice = fallbackText("Time has passed. Compare the recipes again.")
        }
    }

    func discardRanking() {
        rankingExpiryTask?.cancel()
        rankingExpiryTask = nil
        rankingID = nil
        if ranking != nil { ranking = nil }
    }

    private func fail(_ error: Error, token: UUID) {
        guard current(token) else { return }
        ranking = nil
        if let failure = error as? ClientError {
            switch failure {
            case .sessionNeeded, .accessEnded:
                invalidate()
            case .service(status: 403, code: "membership_inactive", correlationID: _, retryAfter: _):
                // The library was fetched separately. Losing suggestions does not revoke that read.
                endAssistance()
                notice = fallbackText("Refresh to check your Household seat. You can still read or withdraw accepted recipes.")
                return
            case let .service(status, _, _, _) where [401, 403, 404, 409].contains(status):
                library = nil
                paidUntil = nil
            default: break
            }
        }
        notice = fallbackText("Refresh the household recipe list and review the current record.")
    }
}
