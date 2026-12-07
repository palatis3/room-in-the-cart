import Foundation
import StoreKit
import SwiftUI

@MainActor final class MembershipModel: ObservableObject {
    @Published private(set) var state = MembershipState()
    @Published private(set) var offer: MembershipOffer?
    @Published private(set) var isLoadingOffer = false
    @Published private(set) var isBusy = false
    @Published private(set) var isVerifyingMembership = false
    @Published private(set) var verificationFailed = false
    @Published private(set) var notice: Notice?
    // Apple does not identify a request/transaction in a pending purchase result.
    // Keep that report separate from the service outcome of each admitted update.
    @Published private(set) var purchaseReport: PurchaseReport?
    // Latest admitted attempt per verified identity, retained only in this model
    // session. Generic reconciliation cannot erase another transaction's failure.
    // A same-transaction retry updates its own outcome; stop clears all evidence.
    @Published private(set) var deliveryOutcomes: [String: DeliveryOutcome] = [:]
    // Distinct historical callback rejections in this session, coalesced by
    // reason. They neither describe a later purchase call nor prove delivery.
    @Published private(set) var callbackRejections: [MembershipFailure] = []
    let configuration: MembershipConfiguration
    @Published private(set) var context: MembershipContext?
    enum CandidateStatus { case idle, loading, loaded, unavailable }
    @Published private(set) var candidateStatus: CandidateStatus = .idle
    private var candidateRequest = 0
    private var candidateRevision: Int?
    private let seatSession = UUID()
    enum SeatUpdate: Equatable { case idle, saving, checking, unavailable, confirmed, notConfirmed, reviewRequired }
    @Published private(set) var seatUpdate: SeatUpdate = .idle
    private var pendingSeatChange: SeatChange?
    @Published private(set) var eligibleAdults: [MembershipSeat]
    private let service: any MembershipEntitlementService
    private let storefront: any MembershipStorefront
    private let clock: () -> Date
    private var updatesTask: Task<Void, Never>?
    private var verificationTask: Task<Void, Never>?
    private var inFlightTransactions: Set<String> = []
    private var started = false
    private(set) var isStopped = false
    @Published private(set) var renewalContact: RenewalNoticeContact?
    @Published private(set) var verifiedSandboxRenewal = false
    @Published private(set) var savingRenewalContact = false
    @Published private(set) var renewalContactSaved = false
    @Published private(set) var renewalContactFailed = false
    private var contactRequest = 0
    private var generation = 0
    private var purchaseRejection: MembershipFailure?
    private var currentPurchaseToken: UUID?
    private var cancellationToRetry: UUID?
    @Published private var claimNeedsRefresh = false
    var checkoutBeingChecked: Bool { claimNeedsRefresh || state.snapshot?.checkoutPending == true }


    enum Notice: Equatable {
        case pending, cancelled, restored, restoredFree, restoreCancelled, restoreUnavailable, delivered, failed(MembershipFailure)
    }

    enum PurchaseReport: Equatable {
        case awaitingResult, pending, cancelled, unverified, verified(transactionID: String), failed(MembershipFailure)
    }
    enum DeliveryOutcome: Equatable {
        case inFlight // Current admitted attempt is awaiting service/finish.
        case delivered // Historical durable acknowledgement; never current access.
        case failed(MembershipFailure) // Unresolved latest observation for this transaction.
    }
    enum StatusMessage: Equatable, Identifiable {
        case pendingReport, cancelledReport, unverifiedReport, purchaseFailure(MembershipFailure)
        case deliveryInFlight, deliverySaved, deliveryFailure(MembershipFailure), callbackRejection(MembershipFailure), otherNotice(Notice)

        var id: String {
            switch self {
            case .pendingReport: return "membership.status.purchase.pending"
            case .cancelledReport: return "membership.status.purchase.cancelled"
            case .unverifiedReport: return "membership.status.purchase.unverified"
            case .purchaseFailure(let issue): return "membership.status.purchase.failure." + Self.failureID(issue)
            case .deliveryInFlight: return "membership.status.delivery.in-flight"
            case .deliverySaved: return "membership.status.delivery.saved"
            case .deliveryFailure(let issue): return "membership.status.delivery.failure." + Self.deliveryFailureID(issue)
            case .callbackRejection(let issue): return "membership.status.callback.rejection." + Self.failureID(issue)
            case .otherNotice(let notice):
                switch notice {
                case .pending: return "membership.status.notice.pending"
                case .cancelled: return "membership.status.notice.cancelled"
                case .restored: return "membership.status.notice.restored"
                case .restoredFree: return "membership.status.notice.restored-free"
                case .restoreCancelled: return "membership.status.notice.restore-cancelled"
                case .restoreUnavailable: return "membership.status.notice.restore-unavailable"
                case .delivered: return "membership.status.notice.delivered"
                case .failed(let issue): return "membership.status.notice.failure." + Self.failureID(issue)
                }
            }
        }
        // Delivery rows describe the action to take, not each transaction's
        // internal error. Keep their identity stable while equivalent failures
        // arrive or recover; the underlying deliveryOutcomes remain separate.
        private static func deliveryFailureID(_ issue: MembershipFailure) -> String {
            switch issue {
            case .unverified, .invalidReceipt, .invalidSnapshot, .serverRejected: return "verification"
            case .wrongHousehold, .accountMismatch: return "account-household"
            default: return failureID(issue)
            }
        }

        private static func failureID(_ issue: MembershipFailure) -> String {
            switch issue {
            case .checkoutPending: return "checkout-pending"
            case .notConfigured: return "not-configured"
            case .signInRequired: return "sign-in-required"
            case .unavailable: return "unavailable"
            case .unverified: return "unverified"
            case .wrongHousehold: return "wrong-household"
            case .invalidSnapshot: return "invalid-snapshot"
            case .invalidReceipt: return "invalid-receipt"
            case .deliveryPending: return "delivery-pending"
            case .serverRejected: return "server-rejected"
            case .accountMismatch: return "account-mismatch"
            case .refreshRequired: return "refresh-required"
            case .notPurchaser: return "not-purchaser"
            case .membershipInactive: return "membership-inactive"
            }
        }
    }

    /// User-facing projection of independent observations; never infer that a
    /// transaction update resolves the request that returned pending.
    var statusMessages: [StatusMessage] {
        var messages: [StatusMessage] = []
        switch purchaseReport {
        case .pending: messages.append(.pendingReport)
        case .cancelled: messages.append(.cancelledReport)
        case .unverified: messages.append(.unverifiedReport)
        case .failed(let issue): messages.append(.purchaseFailure(issue))
        case .awaitingResult, .verified, nil: break
        }
        if let purchaseRejection, purchaseReport != .unverified {
            messages.append(.purchaseFailure(purchaseRejection))
        }
        var deliveryIssues: [MembershipFailure] = []
        for outcome in deliveryOutcomes.values {
            if case .failed(let issue) = outcome, !deliveryIssues.contains(issue) { deliveryIssues.append(issue) }
        }
        var deliveryMessageIDs: Set<String> = []
        for issue in deliveryIssues.sorted(by: { String(describing: $0) < String(describing: $1) }) {
            let message = StatusMessage.deliveryFailure(issue)
            if deliveryMessageIDs.insert(message.id).inserted { messages.append(message) }
        }
        if deliveryOutcomes.values.contains(.inFlight) { messages.append(.deliveryInFlight) }
        if deliveryOutcomes.values.contains(.delivered) { messages.append(.deliverySaved) }
        for issue in callbackRejections.sorted(by: { String(describing: $0) < String(describing: $1) }) {
            messages.append(.callbackRejection(issue))
        }
        if let notice {
            switch notice {
            case .pending where purchaseReport == .pending: break
            case .cancelled where purchaseReport == .cancelled: break
            case .delivered where deliveryOutcomes.values.contains(.delivered): break
            case .failed(let issue) where deliveryIssues.contains(issue) || callbackRejections.contains(issue)
                || purchaseRejection == issue || purchaseReport == .failed(issue)
                || (issue == .unverified && purchaseReport == .unverified): break
            default: messages.append(.otherNotice(notice))
            }
        }
        return messages
    }

    init(configuration: MembershipConfiguration = .fromBundle(), context: MembershipContext? = nil, eligibleAdults: [MembershipSeat] = [],
         service: (any MembershipEntitlementService)? = nil,
         storefront: (any MembershipStorefront)? = nil, clock: @escaping () -> Date = Date.init) {
        self.configuration = configuration
        self.context = context
        self.eligibleAdults = eligibleAdults.filter { $0.isAdult }
        self.service = service ?? UnavailableMembershipService()
        self.storefront = storefront ?? StoreKitMembershipStorefront()
        self.clock = clock
    }

    deinit { updatesTask?.cancel() }

    var hasPaidAccess: Bool {
        // An unanswered removal of this adult cannot authorize paid work on
        // a previous lease. Another adult’s pending change has no such effect.
        if let pendingSeatChange, pendingSeatChange.from?.id == context?.purchaserID { return false }
        return state.hasPaidAccess(context: context, now: clock())
    }
    var canManageSeats: Bool {
        guard !isStopped, let context, let snapshot = state.snapshot, snapshot.purchaserID == context.purchaserID,
              snapshot.householdID == context.householdID, snapshot.verifiedAt <= clock(), clock() < snapshot.validUntil else { return false }
        switch snapshot.status {
        case .active: return snapshot.expiresAt.map { clock() < $0 } ?? false
        case .grace: return snapshot.graceExpiresAt.map { clock() < $0 } ?? false
        default: return false
        }
    }
    struct Renewal: Equatable {
        let modelID: ObjectIdentifier
        let validUntil: Date
    }

    var renewal: Renewal? {
        guard !isStopped, let context, let snapshot = state.snapshot,
              snapshot.status == .active || snapshot.status == .grace,
              snapshot.purchaserID == context.purchaserID || snapshot.seats.contains(where: { $0.userID == context.purchaserID })
        else { return nil }
        return Renewal(modelID: ObjectIdentifier(self), validUntil: snapshot.validUntil)
    }

    var verificationIsStale: Bool { renewal.map { clock() >= $0.validUntil } ?? false }

    /// The active app scene owns this task, keyed by the bound model and the server's deadline.
    /// A failed check waits for an explicit retry or the next foreground reconciliation.
    func renewWhileActive(_ expected: Renewal, sleep: (TimeInterval) async throws -> Void = {
        try await Task.sleep(for: .seconds($0))
    }) async {
        var nextCheck = expected.validUntil.addingTimeInterval(-30)
        while renewal == expected && !Task.isCancelled {
            let delay = nextCheck.timeIntervalSince(clock())
            if delay > 0 {
                do { try await sleep(delay) } catch { return }
            }
            guard !Task.isCancelled, renewal == expected else { return }
            let reachedDeadline = clock() >= expected.validUntil
            await verifyMembership()
            guard !verificationFailed, !reachedDeadline else { return }
            // A subscription closer than 30 seconds to its actual end may retain the
            // same deadline. Check once at that boundary instead of retrying immediately.
            nextCheck = expected.validUntil
        }
    }

    var showsPurchaserControls: Bool { !isStopped && context?.appAccountToken != nil }

    var displayedAnnualOffer: MembershipOffer? {
        guard configuration.isReady, presentsAnnualOffer else { return nil }
        return offer
    }

    enum RenewalContactUse { case checkout, existingPurchase }

    var renewalContactUse: RenewalContactUse? {
        guard showsPurchaserControls, let context, let snapshot = state.snapshot,
              snapshot.householdID == context.householdID, snapshot.purchaserID == context.purchaserID else { return nil }
        if displayedAnnualOffer?.storefrontCountryCode == "MEX" { return .checkout }
        // The original transaction's storefront can differ from the current App Store account.
        if snapshot.status != .free { return .existingPurchase }
        return nil
    }

    var renewalContactReady: Bool {
        guard !renewalContactFailed, let contact = renewalContact else { return false }
        return contact.enabled && contact.canEnroll(verifiedSandbox: verifiedSandboxRenewal)
    }

    @discardableResult
    func refreshRenewalContact() async -> RenewalNoticeContact? {
        guard !savingRenewalContact else { return nil }
        return await requestRenewalContact(settingEnabledTo: nil)
    }

    func setRenewalContact(enabled: Bool) async {
        guard !isBusy, !savingRenewalContact, !renewalContactFailed, let contact = renewalContact, contact.scope != .unavailable,
              renewalContactUse == .checkout || contact.scope == .bound,
              !enabled || contact.canEnroll(verifiedSandbox: verifiedSandboxRenewal) else { return }
        savingRenewalContact = true
        renewalContactSaved = false
        defer { savingRenewalContact = false }
        if let updated = await requestRenewalContact(settingEnabledTo: enabled) {
            renewalContactSaved = updated.scope != .unavailable && updated.enabled == enabled
            renewalContactFailed = !renewalContactSaved
        }
    }

    @discardableResult
    private func requestRenewalContact(settingEnabledTo enabled: Bool?) async -> RenewalNoticeContact? {
        contactRequest += 1
        let request = contactRequest
        renewalContactSaved = false
        let use = renewalContactUse
        guard use != nil, let context else {
            renewalContact = nil
            verifiedSandboxRenewal = false
            renewalContactFailed = false
            return nil
        }
        do {
            let contact = try await service.renewalNoticeContact(householdID: context.householdID, settingEnabledTo: enabled)
            let verifiedSandbox = contact.sandboxOnly == true ? await storefront.isVerifiedSandboxApp() : false
            guard request == contactRequest, self.context == context, use == renewalContactUse else { return nil }
            verifiedSandboxRenewal = verifiedSandbox
            renewalContact = contact
            renewalContactFailed = false
            return contact
        } catch {
            guard request == contactRequest, self.context == context, use == renewalContactUse else { return nil }
            verifiedSandboxRenewal = false
            renewalContactFailed = true
            return nil
        }
    }

    var canPurchase: Bool {
        !isStopped && configuration.isReady && offer != nil && !isBusy && !savingRenewalContact && !checkoutBeingChecked && canStartNewPurchase
            && (offer?.storefrontCountryCode != "MEX" || (renewalContactUse == .checkout && renewalContactReady))
    }

    private var canStartNewPurchase: Bool {
        context?.appAccountToken != nil && !canManageSeats && !verificationIsStale && inFlightTransactions.isEmpty && notice != .failed(.deliveryPending)
            && !deliveryOutcomes.values.contains(.failed(.deliveryPending))
    }

    /// Show a first-charge offer only after the service has confirmed the viewer's
    /// own Free/lapsed state. Recovery stays with the original purchase.
    var presentsAnnualOffer: Bool {
        guard !isStopped, context?.appAccountToken != nil, !checkoutBeingChecked, !verificationFailed,
              let status = state.snapshot?.status, [.free, .expired, .revoked].contains(status),
              notice != .restoreUnavailable, purchaseReport != .pending, purchaseReport != .awaitingResult else { return false }
        if (purchaseReport == .unverified || purchaseRejection != nil) && notice != .restoredFree { return false }
        return !deliveryOutcomes.values.contains { outcome in
            switch outcome {
            case .inFlight, .failed: return true
            case .delivered: return false
            }
        }
    }

    /// Retain at app scope; calling this from a settings screen as well is idempotent.
    func start() async {
        guard !started, !isStopped else { return }
        started = true
        let session = generation
        // An off-device purchase can arrive while StoreKit is still loading the offer.
        if context?.appAccountToken != nil, let productID = configuration.productID {
            let stream = storefront.updates(for: productID)
            updatesTask = Task { [weak self] in
                for await outcome in stream {
                    guard !Task.isCancelled, let self, session == self.generation else { break }
                    await self.receive(outcome)
                }
            }
        }
        await loadOffer()
        guard session == generation else { return }
        await refresh()
    }

    /// Call on sign out before discarding the model. No private/local work is removed.
    func stop() {
        generation += 1
        isStopped = true
        verificationTask?.cancel()
        verificationTask = nil
        isVerifyingMembership = false
        verificationFailed = false
        updatesTask?.cancel()
        updatesTask = nil
        started = false
        state.clear()
        renewalContactSaved = false
        renewalContact = nil
        verifiedSandboxRenewal = false
        renewalContactFailed = false
        contactRequest += 1
        eligibleAdults = []
        candidateStatus = .idle
        candidateRequest += 1
        candidateRevision = nil
        pendingSeatChange = nil
        seatUpdate = .idle
        notice = nil
        purchaseRejection = nil
        claimNeedsRefresh = false; cancellationToRetry = nil; currentPurchaseToken = nil
        purchaseReport = nil; deliveryOutcomes = [:]; callbackRejections = []
        offer = nil
        isLoadingOffer = false
        inFlightTransactions.removeAll()
    }

    func loadOffer() async {
        guard !isStopped, context?.appAccountToken != nil, !isLoadingOffer, let id = configuration.productID else { return }
        let session = generation
        isLoadingOffer = true
        defer { isLoadingOffer = false }
        do {
            let loaded = try await storefront.load(productID: id)
            guard session == generation else { return }
            offer = loaded
        } catch {
            guard session == generation else { return }
            // The offer section shows its own retry. Preserve purchase and restore notices.
            offer = nil
        }
    }

    /// Foreground reconciliation: retry unfinished delivery and fetch authoritative expiry/refund state.
    func refresh() async {
        guard !isStopped, let context else { return }
        let session = generation
        var deliveryFailure: MembershipFailure?
        // A second adult reads their named seat with their own authenticated session.
        // They never submit the purchaser's App Store transactions under a different identity.
        if context.appAccountToken != nil {
            let unfinished = await storefront.unfinishedTransactions()
            for outcome in unfinished {
                guard session == generation else { return }
                if let failure = await receive(outcome) { deliveryFailure = failure }
            }
            let current = await storefront.currentTransactions()
            for outcome in current {
                guard session == generation else { return }
                if let failure = await receive(outcome) { deliveryFailure = failure }
            }
        }
        await verifyMembership()
        guard session == generation, !verificationFailed else { return }
        // A successful Free projection does not erase a rejected restore or undelivered transaction.
        if let deliveryFailure { state.fail(deliveryFailure); notice = .failed(deliveryFailure) }
    }

    /// A read of the signed-in household scope, shared by foreground, renewal and manual retry.
    /// This does not present Apple authentication or submit a purchase.
    func verifyMembership() async {
        // A seat write cannot begin during this task. Conversely, a read
        // started before a seat write returns cannot settle that write.
        guard !isStopped, let context, seatUpdate != .saving else { return }
        if let verificationTask { await verificationTask.value; return }
        let session = generation
        let checkingSeat = pendingSeatChange != nil
        if checkingSeat { seatUpdate = .checking }
        isVerifyingMembership = true
        let task = Task { @MainActor in
            defer {
                if session == generation {
                    isVerifyingMembership = false
                    verificationTask = nil
                }
            }
            guard session == generation, !Task.isCancelled else { return }
            do {
                let fetched = try await refreshSeatRoster(context: context, session: session)
                guard session == generation, self.context == context else { return }
                verificationFailed = false
                if let pendingSeatChange {
                    if fetched == state.snapshot, fetched.purchaserID != context.purchaserID ||
                        (fetched.status != .active && fetched.status != .grace) {
                        self.pendingSeatChange = nil
                        seatUpdate = .notConfirmed
                        return
                    }
                    guard fetched == state.snapshot, canManageSeats, candidateStatus == .loaded,
                          candidateRevision == fetched.revision else {
                        seatUpdate = .unavailable
                        return
                    }
                    self.pendingSeatChange = nil
                    seatUpdate = pendingSeatChange.matches(fetched, seats: currentSeats) ? .confirmed : .notConfirmed
                }
            } catch {
                guard session == generation, self.context == context else { return }
                verificationFailed = true
                let issue = failure(error)
                state.fail(checkingSeat && issue == .deliveryPending ? .unavailable : issue)
                invalidateCandidates()
                if issue == .signInRequired || issue == .membershipInactive {
                    pendingSeatChange = nil
                    seatUpdate = .idle
                } else if checkingSeat { seatUpdate = .unavailable }
            }
        }
        verificationTask = task
        await task.value
    }

    private func refreshSeatRoster(context: MembershipContext, session: Int) async throws -> MembershipSnapshot {
        if let requestID = cancellationToRetry {
            await cancelKnownCheckout(requestID, context: context, session: session)
        }
        let snapshot = try await service.fetch(context: context)
        guard session == generation, self.context == context else { throw CancellationError() }
        try state.accept(snapshot, context: context, now: clock())
        claimNeedsRefresh = cancellationToRetry != nil
        if notice == .failed(.checkoutPending), !checkoutBeingChecked { notice = nil }
        try await readSeatCandidates(context: context, session: session)
        return snapshot
    }

    private func invalidateCandidates() {
        candidateRequest += 1
        candidateRevision = nil
        eligibleAdults = []
        candidateStatus = .unavailable
    }

    private func checkedAdults(_ candidates: [MembershipSeat]) throws -> [MembershipSeat] {
        let adults = candidates.filter(\.isAdult)
        guard Set(candidates.map(\.id)).count == candidates.count,
              adults.allSatisfy({ !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              !candidates.contains(where: { person in
                  !person.isAdult && state.snapshot?.seats.contains(where: { $0.id == person.id }) == true
              }) else { throw MembershipFailure.invalidSnapshot }
        return adults
    }

    private func readSeatCandidates(context: MembershipContext, session: Int) async throws {
        candidateRequest += 1
        let request = candidateRequest
        candidateRevision = nil
        eligibleAdults = []
        guard showsPurchaserControls, canManageSeats, let revision = state.snapshot?.revision else {
            candidateStatus = .idle
            return
        }
        candidateStatus = .loading
        do {
            let adults = try await service.seatCandidates(context: context)
            guard request == candidateRequest, session == generation, self.context == context else { return }
            guard canManageSeats, state.snapshot?.revision == revision else { candidateStatus = .unavailable; return }
            eligibleAdults = try checkedAdults(adults)
            candidateRevision = revision
            candidateStatus = .loaded
        } catch {
            guard request == candidateRequest, session == generation, self.context == context else { return }
            candidateStatus = .unavailable
            let issue = failure(error)
            if issue == .signInRequired || issue == .membershipInactive { throw issue }
        }
    }

    func purchase(fromPresentedOffer: Bool = false) async {
        guard !isBusy, !isStopped, !fromPresentedOffer || presentsAnnualOffer else { return }
        guard configuration.isReady else { notice = .failed(.notConfigured); return }
        guard let context else { notice = .failed(.signInRequired); return }
        guard let appAccountToken = context.appAccountToken else { notice = .failed(.notPurchaser); return }
        guard let quotedOffer = offer, !savingRenewalContact else { notice = .failed(.unavailable); return }
        isBusy = true
        let session = generation
        defer { isBusy = false }
        // A previous purchase can still be awaiting service delivery after a relaunch.
        let unfinished = await storefront.unfinishedTransactions()
        guard session == generation else { return }
        if !unfinished.isEmpty {
            for outcome in unfinished {
                guard session == generation else { return }
                await receive(outcome)
            }
            return
        }
        guard !checkoutBeingChecked, canStartNewPurchase else { return }
        let mexicoCheckout = quotedOffer.storefrontCountryCode == "MEX"
        var sandboxOnly = false
        if mexicoCheckout {
            guard renewalContactUse == .checkout, let contact = await refreshRenewalContact(), renewalContactReady else { return }
            sandboxOnly = contact.sandboxOnly == true
        }
        let requestID = UUID()
        let claim: MembershipCheckoutClaim
        do {
            claim = try await service.claimCheckout(householdID: context.householdID, requestID: requestID,
                storefront: quotedOffer.storefrontCountryCode)
            guard claim.requestID == requestID, claim.appAccountToken == appAccountToken else {
                throw MembershipFailure.accountMismatch
            }
            guard session == generation, self.context == context, offer == quotedOffer, canStartNewPurchase else {
                await cancelKnownCheckout(requestID, context: context, session: session)
                return
            }
            currentPurchaseToken = claim.purchaseToken
        } catch {
            let issue = error as? MembershipFailure ?? .deliveryPending
            // The request may have committed even though the response was lost.
            // This invocation has not called StoreKit, so its exact claim can be released.
            if issue != .checkoutPending && issue != .notPurchaser {
                await cancelKnownCheckout(requestID, context: context, session: session)
            }
            guard session == generation else { return }
            if issue == .checkoutPending { claimNeedsRefresh = true }
            if mexicoCheckout && issue == .unavailable {
                renewalContactFailed = true
                return
            }
            if issue == .notPurchaser || issue == .accountMismatch {
                var readOnly = context
                readOnly.appAccountToken = nil
                self.context = readOnly
                updatesTask?.cancel()
                updatesTask = nil
            }
            _ = reject(issue == .deliveryPending ? .unavailable : issue)
            return
        }
        // Only a new actual StoreKit purchase call resets its report. Observer
        // updates, restores and unrelated rejections cannot resolve this request.
        purchaseRejection = nil
        notice = nil
        purchaseReport = .awaitingResult
        var sheetMayHaveOpened = false
        do {
            // Once the permit is consumed, only definitive cancellation or the
            // matching signed Apple token can release first-checkout protection.
            if claim.requiresPermit {
                try await service.admitSheet(householdID: context.householdID, requestID: requestID)
            }
            guard session == generation, self.context == context else {
                await cancelKnownCheckout(requestID, context: context, session: session)
                return
            }
            let result = try await storefront.purchase(appAccountToken: claim.purchaseToken,
                quotedStorefront: quotedOffer.storefrontCountryCode, sandboxOnly: sandboxOnly || claim.requiresPermit || claim.sandboxOnly == true) {
                let ready = session == self.generation && self.context == context && self.offer == quotedOffer && self.canStartNewPurchase
                if ready { sheetMayHaveOpened = true }
                return ready
            }
            if claim.requiresPermit, case .cancelled = result {
                await cancelKnownCheckout(requestID, context: context, session: session,
                    confirmedFor: claim.requiresPermit ? appAccountToken : nil)
            }
            guard session == generation else { return }
            switch result {
            case .pending:
                purchaseReport = .pending
                if claim.requiresPermit { claimNeedsRefresh = true }
            case .cancelled: purchaseReport = .cancelled
            case .unverified:
                purchaseReport = .unverified
                if claim.requiresPermit { claimNeedsRefresh = true }
            case .verified(let transaction): purchaseReport = .verified(transactionID: transaction.transactionID)
            }
            await receive(result, origin: .purchase)
            if case .pending = result {
                // Approval can already be unfinished when the purchase reports pending.
                // Reconcile once through the normal delivery path; the pending report
                // does not identify this transaction or establish membership access.
                let unfinished = await storefront.unfinishedTransactions()
                guard session == generation else { return }
                for outcome in unfinished {
                    guard session == generation else { return }
                    await receive(outcome)
                }
            }
        } catch {
            if claim.requiresPermit && !sheetMayHaveOpened {
                await cancelKnownCheckout(requestID, context: context, session: session)
            }
            guard session == generation else { return }
            if sheetMayHaveOpened && claim.requiresPermit { claimNeedsRefresh = true }
            let issue = error as? MembershipFailure ?? .unavailable
            purchaseReport = .failed(issue)
            notice = .failed(issue)
            if issue == .unavailable { await loadOffer() }
        }
    }

    func cancelUnopenedCheckout() async {
        guard !isBusy, let context, context.appAccountToken != nil, let id = state.snapshot?.unopenedCheckoutToken else { return }
        isBusy = true
        defer { isBusy = false }
        let session = generation
        do {
            try await service.cancelCheckout(householdID: context.householdID, requestID: id, unopenedOnly: true, confirmedFor: nil)
            guard generation == session else { return }
            await refresh()
        } catch {
            guard generation == session else { return }
            _ = reject(.checkoutPending)
        }
    }

    private func cancelKnownCheckout(_ requestID: UUID, context: MembershipContext, session: Int, confirmedFor: UUID? = nil) async {
        do {
            try await service.cancelCheckout(householdID: context.householdID, requestID: requestID, unopenedOnly: false, confirmedFor: confirmedFor)
            guard session == generation else { return }
            cancellationToRetry = nil
        } catch {
            guard session == generation else { return }
            cancellationToRetry = requestID
            claimNeedsRefresh = true
        }
    }

    func restore() async {
        guard !isBusy, !isStopped else { return }
        guard let context else { notice = .failed(.signInRequired); return }
        isBusy = true
        let session = generation
        defer { isBusy = false }
        do {
            // Only the purchasing account restores Apple transactions; a named seat is recovered from the service.
            if context.appAccountToken != nil { try await storefront.sync() }
            guard session == generation else { return }
            await refresh()
            guard session == generation else { return }
            if verificationFailed && state.issue == .deliveryPending { notice = .restoreUnavailable }
            else if let issue = state.issue { notice = .failed(issue) }
            else if canManageSeats || hasPaidAccess { notice = .restored }
            else { notice = .restoredFree }
        } catch StoreKitError.userCancelled {
            guard session == generation else { return }
            notice = .restoreCancelled
        } catch {
            guard session == generation else { return }
            notice = .restoreUnavailable
        }
    }

    struct SeatChange: Identifiable, Equatable {
        let id = UUID()
        let from: MembershipSeat?
        let to: MembershipSeat?
        let revision: Int
        fileprivate let session: UUID
        fileprivate let request: Int
        fileprivate let roster: [MembershipSeat]
        fileprivate let candidates: [MembershipSeat]

        fileprivate func matches(_ snapshot: MembershipSnapshot, seats: [MembershipSeat]) -> Bool {
            var expected = roster.filter { $0.id != from?.id }
            if let to { expected.append(to) }
            return snapshot.revision > revision && seats.count == expected.count && expected.allSatisfy(seats.contains)
        }
    }

    /// Assigned seats can retain the alias from their original assignment.
    /// Use today's adult name for the same authenticated member when available.
    var currentSeats: [MembershipSeat] {
        guard showsPurchaserControls, canManageSeats, let snapshot = state.snapshot else { return [] }
        guard candidateStatus == .loaded, candidateRevision == snapshot.revision else { return snapshot.seats }
        return snapshot.seats.map { seat in eligibleAdults.first { $0.id == seat.id } ?? seat }
    }

    func seatName(_ seat: MembershipSeat) -> String {
        if seat.id == context?.purchaserID {
            return seat.publicName.map { String(format: mtr("%@ (you)"), $0) } ?? mtr("You")
        }
        return seat.otherAdultName ?? mtr("Adult without a display name")
    }

    func isAmbiguousSeat(_ adult: MembershipSeat) -> Bool {
        guard let viewer = context?.purchaserID, adult.isAdult else { return true }
        if adult.id == viewer { return false } // The UI labels this authenticated adult “You”.
        guard let name = adult.comparisonName else { return true }
        return (currentSeats + eligibleAdults).contains {
            $0.id != adult.id && $0.id != viewer && $0.comparisonName == name
        }
    }

    var hasAmbiguousSeats: Bool { (currentSeats + eligibleAdults).contains(where: isAmbiguousSeat) }

    var seatChangesAvailable: Bool {
        !isBusy && !isVerifyingMembership && !verificationFailed && pendingSeatChange == nil &&
            showsPurchaserControls && canManageSeats && candidateStatus == .loaded && candidateRevision == state.snapshot?.revision
    }

    private func validSeatPair(from: MembershipSeat?, to: MembershipSeat?) -> Bool {
        let seats = currentSeats
        guard from != nil || to != nil else { return false }
        if let from {
            guard seats.contains(from), !isAmbiguousSeat(from) else { return false }
        } else if seats.count >= 2 { return false }
        if let to {
            guard eligibleAdults.contains(to), !seats.contains(where: { $0.id == to.id }), !isAmbiguousSeat(to) else { return false }
        }
        return true
    }

    func reviewSeatChange(from: MembershipSeat?, to: MembershipSeat?) -> SeatChange? {
        guard seatChangesAvailable, let snapshot = state.snapshot, validSeatPair(from: from, to: to) else { return nil }
        return SeatChange(from: from, to: to, revision: snapshot.revision, session: seatSession, request: candidateRequest,
                          roster: currentSeats, candidates: eligibleAdults)
    }

    func canConfirmSeatChange(_ change: SeatChange) -> Bool {
        seatChangesAvailable && change.session == seatSession && change.request == candidateRequest &&
            change.revision == state.snapshot?.revision && change.roster == currentSeats &&
            change.candidates == eligibleAdults && validSeatPair(from: change.from, to: change.to)
    }

    /// A revision protects the seat assignment. The separate eligible-adult
    /// list can change without that revision, so check it again before writing.
    func replaceSeat(_ change: SeatChange) async {
        guard change.session == seatSession, !isStopped, !isBusy, pendingSeatChange == nil, let context else { return }
        guard canConfirmSeatChange(change) else { seatUpdate = .reviewRequired; return }
        let session = generation
        isBusy = true
        if notice == .failed(.refreshRequired) { notice = nil }
        seatUpdate = .saving
        defer { isBusy = false }
        do {
            try await readSeatCandidates(context: context, session: session)
        } catch {
            guard session == generation, self.context == context else { return }
            _ = reject(failure(error))
            seatUpdate = .idle
            return
        }
        guard session == generation, self.context == context else { return }
        guard !Task.isCancelled, canManageSeats, showsPurchaserControls, !verificationFailed,
              candidateRequest == change.request + 1, candidateStatus == .loaded,
              state.snapshot?.revision == change.revision, currentSeats == change.roster,
              eligibleAdults.sorted(by: { $0.id < $1.id }) == change.candidates.sorted(by: { $0.id < $1.id }),
              validSeatPair(from: change.from, to: change.to) else {
            seatUpdate = .reviewRequired
            return
        }

        do {
            let updated = try await service.replaceSeat(userID: change.to?.id, replacingUserID: change.from?.id,
                context: context, revision: change.revision)
            guard session == generation, self.context == context else { return }
            try state.accept(updated, context: context, now: clock())
            guard state.snapshot == updated, canManageSeats, change.matches(updated, seats: updated.seats)
            else { throw MembershipFailure.invalidSnapshot }
            candidateRevision = updated.revision
            seatUpdate = .confirmed
        } catch {
            guard session == generation, self.context == context else { return }
            let issue = failure(error)
            invalidateCandidates()
            switch issue {
            case .signInRequired, .membershipInactive, .notPurchaser:
                seatUpdate = .idle
                _ = reject(issue)
            case .refreshRequired:
                seatUpdate = .reviewRequired
                await verifyMembership()
                guard session == generation, self.context == context else { return }
                if verificationFailed {
                    if let denial = state.issue, denial == .signInRequired || denial == .membershipInactive {
                        _ = reject(denial)
                    }
                } else { _ = reject(.refreshRequired) }
            default:
                // The request may have committed. Only a *new* entitlement read
                // and its candidate list can settle it. Never retry the write.
                pendingSeatChange = change
                seatUpdate = .checking
                await verifyMembership()
            }
        }
    }

    // External observer/reconciliation/direct callbacks are not the return value
    // of the model-owned purchase call. Preserve rejection evidence separately.
    private enum OutcomeOrigin { case callback, purchase }
    @discardableResult func receive(_ outcome: MembershipPurchaseOutcome) async -> MembershipFailure? {
        await receive(outcome, origin: .callback)
    }
    @discardableResult private func receive(_ outcome: MembershipPurchaseOutcome, origin: OutcomeOrigin) async -> MembershipFailure? {
        guard !isStopped else { return nil }
        switch outcome {
        case .pending: notice = .pending; return nil
        case .cancelled: notice = .cancelled; return nil
        case .unverified: return rejectOutcome(.unverified, origin: origin)
        case .verified(let transaction): return await deliver(transaction, origin: origin)
        }
    }
    private func rejectOutcome(_ issue: MembershipFailure, origin: OutcomeOrigin) -> MembershipFailure {
        switch origin {
        case .callback:
            if !callbackRejections.contains(issue) { callbackRejections.append(issue) }
        case .purchase: purchaseRejection = issue
        }
        return reject(issue)
    }

    private func reject(_ issue: MembershipFailure) -> MembershipFailure {
        state.fail(issue)
        notice = .failed(issue)
        if issue == .signInRequired || issue == .membershipInactive { eligibleAdults = [] }
        return issue
    }

    private func deliver(_ transaction: SignedMembershipTransaction, origin: OutcomeOrigin) async -> MembershipFailure? {
        guard let context else { return rejectOutcome(.signInRequired, origin: origin) }
        guard context.appAccountToken != nil else { return rejectOutcome(.notPurchaser, origin: origin) }
        guard transaction.productID == configuration.productID else { return rejectOutcome(.unverified, origin: origin) }
        // Older purchases without a token are server-reconciled; mismatched tokens are never rebound.
        if let token = transaction.appAccountToken, token != context.appAccountToken,
           token != context.checkoutAccountToken, token != currentPurchaseToken {
            // The purchasing adult may have started checkout on another device.
            let session = generation
            do {
                let identity = try await service.purchaseContext(householdID: context.householdID)
                guard session == generation, self.context == context else { return nil }
                guard identity.appAccountToken == context.appAccountToken, identity.checkoutAccountToken == token else {
                    return rejectOutcome(.accountMismatch, origin: origin)
                }
                currentPurchaseToken = token
            } catch {
                guard session == generation else { return nil }
                return rejectOutcome(failure(error), origin: origin)
            }
        }
        guard inFlightTransactions.insert(transaction.transactionID).inserted else { return nil }
        deliveryOutcomes[transaction.transactionID] = .inFlight
        let session = generation
        defer { inFlightTransactions.remove(transaction.transactionID) }
        do {
            let receipt = try await service.submit(transaction, context: context)
            guard session == generation else { return nil }
            guard receipt.durable, receipt.acceptedTransactionID == transaction.transactionID,
                  receipt.snapshot.purchaserID == context.purchaserID else { throw MembershipFailure.invalidReceipt }
            try state.accept(receipt.snapshot, context: context, now: clock())
            // Server commit is durable before finish; failed delivery remains in Transaction.unfinished.
            await storefront.finish(transactionID: transaction.transactionID)
            guard session == generation else { return nil }
            deliveryOutcomes[transaction.transactionID] = .delivered
            notice = .delivered
            do { try await readSeatCandidates(context: context, session: session) }
            catch {
                // Delivery is durable. A later access denial still retires the account projection.
                verificationFailed = true
                _ = reject(failure(error))
            }
            return nil
        } catch {
            guard session == generation else { return nil }
            let issue = failure(error)
            deliveryOutcomes[transaction.transactionID] = .failed(issue)
            return reject(issue)
        }
    }

    private func failure(_ error: Error) -> MembershipFailure { error as? MembershipFailure ?? .deliveryPending }
}
