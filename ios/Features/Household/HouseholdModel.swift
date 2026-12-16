import Foundation
import SwiftUI
import LocalAuthentication
import HouseholdClient

struct DeviceReminderPersona: Equatable {
    let subject: String?
    let householdID: String?
    let memberID: String?
    let role: String?
    let grantID: String?

    init(subject: String?, projection: HouseholdBootstrap?) {
        self.subject = subject
        householdID = projection?.household.id
        memberID = projection?.memberId
        role = projection?.role
        grantID = projection?.grantId
    }
}

/// Deletion requires a fresh code. Let the verified short-lived access token live
/// in AdultAuth's memory without replacing this installation's saved household login.
private struct DeletionSessionVault: RefreshTokenVault {
    func read() throws -> String? { nil }
    func write(_ token: String) throws {}
    func clear() throws {}
}

@MainActor final class HouseholdModel: ObservableObject {
    @Published private(set) var identity: VerifiedAdultIdentity?
    enum WorkspaceListState { case notLoaded, loaded, unavailable }
    @Published private(set) var workspaceListState: WorkspaceListState = .notLoaded
    @Published private(set) var workspaces: [WorkspaceList.Workspace] = []
    private var workspaceListRequest = UUID()
    @Published private(set) var shoppingPlaceDeviceID: String?
    @Published private(set) var projection: HouseholdBootstrap?
    @Published private(set) var shopperInbox: HouseholdInboxModel?
    @Published private(set) var sharedShop: HouseholdShopModel?
    @Published private(set) var lifecycle: HouseholdLifecycleModel?
    @Published private(set) var joinedDinnerDestination: UUID?
    @Published private(set) var requests: [OwnRequest] = []
    @Published private(set) var requestReadTimes = RequestReadTimes()
    @Published private(set) var nextRequestCursor: String?
    @Published private(set) var requestPickups: [RequestPickup] = []
    @Published private(set) var selectedRequestPickupID: UUID?
    @Published private(set) var nextRequestPickupCursor: UUID?
    @Published private(set) var delivery: DeliveryState = .localDraft
    /// The confirmed operation may belong to an earlier request while this editor holds new wording.
    var draftDelivery: DeliveryState {
        if case .received = delivery, !item.isEmpty || !quantity.isEmpty || forNextShop {
            return .localDraft
        }
        return delivery
    }

    private var unsentOfflineRequestID: String?
    var waitingRequestText: String {
        if case .waiting(let id) = delivery, unsentOfflineRequestID == id {
            return ht("Waiting on this iPhone. The household hasn’t received it yet.")
        }
        return ht("Delivery hasn’t been confirmed. Check this same request.")
    }
    /// The borrowed-device lock screen may only display these fixed recovery messages.
    var protectedAccessNotice: String? {
        guard case .accessEnded = delivery else { return nil }
        let ended = ht("Access has ended. Choose an available workspace.")
        let cleanup = ht("Access has ended. Local retry cleanup could not be confirmed.")
        if notice == ended { return ended }
        if notice == cleanup { return cleanup }
        return ht("Access needs to be checked again. Your private work stays on this phone.")
    }
    @Published private(set) var busy = false
    @Published private(set) var locked = false
    @Published private(set) var codeSent = false
    @Published private(set) var notice: String?
    @Published private(set) var pendingSpellingCleanup: Set<String> = []
    @Published var email = "" {
        didSet {
            guard signInAddress != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            adultSignInConfirmed = false
            if codeSent { notice = nil }
            codeSent = false
            code = ""
        }
    }
    private var signInAddress: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    @Published var code = ""
    @Published var item = ""
    @Published var quantity = ""
    @Published private(set) var editing: OwnRequest?
    @Published private(set) var followingUp: OwnRequest?
    @Published var forNextShop = false
    @Published var keepLocalPrivate = false
    let configured: Bool
    let accountAccess: HouseholdAccountAccess
    @Published var creatingAdultAccount = false {
        didSet {
            guard creatingAdultAccount != oldValue else { return }
            adultSignInConfirmed = false
            codeSent = false
            code = ""
            notice = nil
        }
    }
    @Published var adultSignInConfirmed = false
    var canRequestAdultCode: Bool {
        !guardianChildOnly && accountAccess.allowsHousehold && (!creatingAdultAccount || adultSignInConfirmed)
    }
    let guardianChildOnly: Bool
    let emailOTPEnabled: Bool
    var serviceURL: URL? { service?.baseURL }
    var onScopeChange: (() -> Void)?
    private(set) var accountDeletion: AccountDeletionModel?
    private(set) var householdExit: HouseholdExitModel?
    private let auth: AdultAuth?
    let service: HouseholdService?
    private let outbox: OperationOutbox
    private let shopperOutbox: OperationOutbox
    private let sharedShopOutbox: OperationOutbox
    private let lifecycleStore: LifecycleIntentStore
    private let historyStore: HistoryPendingStore
    let fallbackPendingStore: FallbackPendingStore
    let pantryPendingStore: HouseholdPantryPendingStore
    let pickingPendingStore: PendingShopWriteStore<ScopedSharedPick>
    private let quotePendingStore: StoreQuotesPendingStore
    let guardianIntentStore: GuardianIntentStore
    private let deviceRevocationStore: DeviceRevocationStore
    private let placementStore: PlacementPendingStore
    private let captureCorrections: CaptureCorrectionStore
    @Published private(set) var placementEvidenceUnlocked = false
    @Published private(set) var placementEvidenceNotice: String?
    private var placementEvidenceIdentity: (subject: String, householdID: String, memberID: String)?
    private var suspendedReminderPersona: DeviceReminderPersona?
    var deviceReminderPersona: DeviceReminderPersona {
        let subject = identity?.subject
        if projection == nil, let suspendedReminderPersona, suspendedReminderPersona.subject == subject {
            return suspendedReminderPersona
        }
        return DeviceReminderPersona(subject: subject, projection: projection)
    }
    private var submittedDraft: ContributorRequestScope?
    private var pending: PendingOperation? {
        didSet { if oldValue?.id != pending?.id { submittedDraft = nil } }
    }
    private var attempts = 0
    private var retryAfter = Date.distantPast
    // Brief continuation through the existing shop picker. Never cache a title, stock facts, or review token.
    var tonightDestinationReturn: HouseholdTonightReturn?
    private(set) var generation = UUID()
    // An explicit sign-in can continue on the protected root for this session.
    // Keep the reason with the identity so a new navigation stack doesn't
    // turn a purchase recovery into a request to join or create a household.
    private struct VerifiedHouseholdEntry {
        let subject: String
        let restoringMembership: Bool
    }
    @Published private var verifiedEntry: VerifiedHouseholdEntry?
    private(set) var contributorEnrollmentRevision = UUID()
    private var contributorDeviceID: String?
    private var contributorReplayWindow: (value: ReplayWindow, expiresAt: Date)?

    init(bundle: Bundle = .main, auth: AdultAuth? = nil, service: HouseholdService? = nil, outboxURL: URL? = nil, deletionVault: (any RefreshTokenVault)? = nil, exitVault: (any RefreshTokenVault)? = nil, guardianVault: (any RefreshTokenVault)? = nil, guardianChildOnly: Bool = false, accountAccess: HouseholdAccountAccess = .declarationRequired,
         captureCorrections: CaptureCorrectionStore = .shared) {
        self.accountAccess = accountAccess
        self.guardianChildOnly = guardianChildOnly
        self.captureCorrections = captureCorrections
        let otpSetting = bundle.object(forInfoDictionaryKey: "RITCEmailOTPEnabled")
        emailOTPEnabled = (auth != nil && service != nil) || (otpSetting as? String == "YES") || (otpSetting as? Bool == true)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let queueURL = outboxURL ?? base.appendingPathComponent("RoomInTheCart/household-outbox.json")
        outbox = OperationOutbox(url: queueURL)
        shopperOutbox = OperationOutbox(url: queueURL.deletingPathExtension().appendingPathExtension("shopper.json"))
        sharedShopOutbox = OperationOutbox(url: queueURL.deletingPathExtension().appendingPathExtension("shared-shop.json"))
        lifecycleStore = LifecycleIntentStore(url: queueURL.deletingPathExtension().appendingPathExtension("lifecycle.json"))
        historyStore = HistoryPendingStore(url: queueURL.deletingPathExtension().appendingPathExtension("history.json"))
        placementStore = PlacementPendingStore(url: queueURL.deletingPathExtension().appendingPathExtension("placement.json"))
        fallbackPendingStore = FallbackPendingStore(url: queueURL.deletingPathExtension().appendingPathExtension("fallback-recipes.json"))
        pantryPendingStore = HouseholdPantryPendingStore(url: queueURL.deletingPathExtension().appendingPathExtension("household-pantry.json"))
        pickingPendingStore = PendingShopWriteStore(url: queueURL.deletingPathExtension().appendingPathExtension("picking.json"))
        quotePendingStore = StoreQuotesPendingStore(url: queueURL.deletingPathExtension().appendingPathExtension("store-quotes.json"))
        deviceRevocationStore = DeviceRevocationStore(url: queueURL.deletingPathExtension().appendingPathExtension("devices.json"))
        let guardianNamespace = (bundle.bundleIdentifier ?? "RoomInTheCart") + (guardianChildOnly ? ".covered-child.guardian." : ".guardian.") + (bundle.object(forInfoDictionaryKey: "HouseholdServiceURL") as? String ?? "injected")
        guardianIntentStore = GuardianIntentStore(vault: guardianVault ?? KeychainRefreshTokenVault(service: guardianNamespace, account: "guardian-exact-intents"))
        if let auth, let service {
            self.auth = auth; self.service = service; configured = true
            householdExit = HouseholdExitModel(service: service, vault: exitVault ?? KeychainRefreshTokenVault(service: "RoomInTheCart.injected", account: "household-exits"))
            accountDeletion = AccountDeletionModel(service: service, vault: deletionVault ?? KeychainRefreshTokenVault(service: "RoomInTheCart.injected", account: "deletion-receipts"))
            return
        }
        guard let serviceString = bundle.object(forInfoDictionaryKey: "HouseholdServiceURL") as? String,
              let authString = bundle.object(forInfoDictionaryKey: "SupabaseProjectURL") as? String,
              let key = bundle.object(forInfoDictionaryKey: "SupabasePublishableKey") as? String,
              let serviceURL = URL(string: serviceString), let projectURL = URL(string: authString),
              let serviceConfig = try? ServiceConfiguration(baseURL: serviceURL),
              let authConfig = try? AdultAuthConfiguration(projectURL: projectURL, publishableKey: key) else {
            self.auth = nil; self.service = nil; configured = false; return
        }
        let namespace = (bundle.bundleIdentifier ?? "RoomInTheCart") + "." + (projectURL.host ?? "auth")
        // A deletion-only login must never become the saved login for adult household access.
        let authVault: any RefreshTokenVault = accountAccess == .existingAccountDeletion
            ? DeletionSessionVault() : KeychainRefreshTokenVault(service: namespace)
        let managedAuth = AdultAuth(configuration: authConfig, vault: authVault)
        self.auth = managedAuth
        let householdService = HouseholdService(configuration: serviceConfig, auth: managedAuth,
            deviceVault: KeychainRefreshTokenVault(service: namespace, account: "household-device"))
        self.service = householdService
        householdExit = HouseholdExitModel(service: householdService, vault: KeychainRefreshTokenVault(
            service: namespace + "." + serviceURL.absoluteString, account: "household-exits"))
        accountDeletion = AccountDeletionModel(service: householdService, vault: KeychainRefreshTokenVault(
            service: namespace + "." + serviceURL.absoluteString, account: "deletion-receipts"))
        configured = true
    }
    private let safetyReviews = SharedSafetyReviews()
    func sharedSafetyChannel(sourceIsCurrent: @escaping () -> Bool = { true }, afterBlock: (() async -> Void)? = nil) -> SharedSafetyChannel? {
        guard !locked, let scope = projection else { return nil }
        let session = generation
        return SharedSafetyChannel(reviews: safetyReviews, generation: session, scope: scope, service: service,
            current: { [weak self] in self?.generation == session && self?.locked == false && self?.projection == scope && sourceIsCurrent() },
            afterBlock: { [weak self] in
                if let afterBlock { await afterBlock() }
                else if let self {
                    self.requests = []
                    await self.refresh()
                }
            })
    }
    /// Recovery is for an existing account. Entering from an unfinished signup
    /// clears its declaration and code through the same mode-change boundary.
    func prepareMembershipRecovery() {
        guard identity == nil, creatingAdultAccount else { return }
        creatingAdultAccount = false
    }

    func sendCode(existingAccountOnly: Bool = false) async {
        if existingAccountOnly {
            prepareMembershipRecovery()
            guard identity == nil, !creatingAdultAccount else { return }
        }
        guard !guardianChildOnly, emailOTPEnabled else { notice = ht("Email sign-in is unavailable. You can still use your private shopping tools."); return }
        guard canRequestAdultCode || accountAccess == .existingAccountDeletion else { return }
        guard let auth, !busy else { return }
        busy = true; notice = nil; defer { busy = false }
        let start = generation
        let address = signInAddress
        let createAccount = creatingAdultAccount && accountAccess.allowsHousehold
        do {
            try await auth.requestEmailCode(email: address, createAccountWithAdultDeclaration: createAccount)
            guard start == generation, signInAddress == address, createAccount == creatingAdultAccount else { return }
            codeSent = true
            notice = ht("Check your email for a sign-in code.")
        } catch {
            guard start == generation, signInAddress == address, createAccount == creatingAdultAccount else { return }
            if case ClientError.service(422, _, _, _) = error {
                notice = ht("A sign-in code could not be sent. Check the email address or continue planning for free.")
            } else {
                await show(error, start: start)
            }
        }
    }
    var showingVerifiedHousehold: Bool {
        guard let verifiedEntry else { return false }
        return !locked && verifiedEntry.subject == identity?.subject
    }
    var restoringVerifiedMembership: Bool {
        showingVerifiedHousehold && verifiedEntry?.restoringMembership == true
    }
    func dismissVerifiedHousehold() { verifiedEntry = nil }

    private func invalidateSessionActions() {
        tonightDestinationReturn = nil
        generation = UUID()
        dismissVerifiedHousehold()
    }

    func verifyCode(existingAccountOnly: Bool = false, continueInHousehold: () -> Bool = { false }) async {
        if existingAccountOnly {
            guard identity == nil, !creatingAdultAccount, codeSent else { return }
        }
        guard !guardianChildOnly, emailOTPEnabled else { notice = ht("Email sign-in is unavailable. You can still use your private shopping tools."); return }
        guard accountAccess.allowsHousehold || (accountAccess == .existingAccountDeletion && codeSent),
              let auth, service != nil, !busy else { return }
        busy = true; notice = nil; defer { busy = false }
        let start = generation
        do {
            let access = try await auth.verifyEmailCode(email: signInAddress, code: code)
            guard start == generation else { return }
            verifiedEntry = identity == nil && continueInHousehold()
                ? VerifiedHouseholdEntry(subject: access.identity.subject, restoringMembership: existingAccountOnly)
                : nil
            if identity?.subject != access.identity.subject { clearWorkspaceList() }
            identity = access.identity; code = ""; locked = false
            guard accountAccess.allowsHousehold else { return }
            configureLifecycle(access.identity)
            await readWorkspaceList(subject: access.identity.subject)
        } catch { await show(error, start: start) }
    }
    private func clearWorkspaceList() {
        workspaceListRequest = UUID()
        workspaceListState = .notLoaded
        workspaces = []
    }

    func retryWorkspaceList() async {
        guard accountAccess.allowsHousehold, !guardianChildOnly, !locked, !busy, workspaceListState == .unavailable,
              let subject = identity?.subject else { return }
        busy = true
        defer { busy = false }
        await readWorkspaceList(subject: subject)
    }

    private func readWorkspaceList(subject: String) async {
        guard let service, identity?.subject == subject, !locked else { return }
        let start = generation, request = UUID()
        workspaceListRequest = request
        func current() -> Bool {
            generation == start && identity?.subject == subject && !locked && workspaceListRequest == request
        }
        do {
            let list = try await service.workspaces(subject: subject)
            guard current() else { return }
            workspaces = list.workspaces
            workspaceListState = .loaded
        } catch {
            guard current() else { return }
            workspaceListState = .unavailable
            switch error as? ClientError {
            case .accessEnded, .sessionNeeded: await show(error, start: start)
            default: break // Keep the last known choices and let the shopper retry the read.
            }
        }
    }
    /// Explicit consent keeps local data private. There is deliberately no automatic local import.
    func join(_ workspace: WorkspaceList.Workspace, restoringMembership: Bool = false,
              continueInHousehold: () -> Bool = { false }) async {
        guard accountAccess.allowsHousehold, !guardianChildOnly, keepLocalPrivate, let service, !busy, !locked else { return }
        onScopeChange?()
        clearProjection()
        busy = true; notice = nil; defer { busy = false }
        let start = generation
        do {
            let subject = identity?.subject
            try await pickingPendingStore.retain { $0.subject == subject && $0.intent.householdID == UUID(uuidString: workspace.householdId) }
            guard start == generation else { return }
            let value = try await service.enroll(householdID: workspace.householdId)
            guard start == generation else { return }
            try await finishEnrollment(value, start: start) {
                guard self.verifiedEntry == nil, let subject, self.identity?.subject == subject,
                      value.enrolled, value.household.id == workspace.householdId, continueInHousehold() else { return }
                self.verifiedEntry = VerifiedHouseholdEntry(subject: subject, restoringMembership: restoringMembership)
            }
        } catch { await show(error, start: start) }
    }
    private func finishEnrollment(_ value: HouseholdBootstrap, start: UUID, beforeProjection: () -> Void = {}) async throws {
        contributorEnrollmentRevision = UUID()
        contributorReplayWindow = nil
        try validateGuardianChildProjection(value)
        clearRequestPickups()
        guard let service else { throw ClientError.configuration }
            let device = try? await service.privateShoppingDeviceID(bootstrap: value)
            guard start == generation else { return }
            shoppingPlaceDeviceID = device
            beforeProjection()
            projection = value
            try await reconcilePickingEnrollment(value, service: service)
            guard start == generation else { return }
            contributorDeviceID = try? await service.requestReviewDeviceID(bootstrap: value)
            guard start == generation else { return }
            if value.capabilities.contains("own_requests") {
                let page = try await service.ownRequests()
                guard start == generation else { return }
                requestReadTimes = RequestReadTimes()
                requestReadTimes.include(page)
                requests = page.requests; nextRequestCursor = page.nextCursor
                reconcileContributorEdit()
                try await prefetchContributorReplayWindow(service, start: start)
            }
            // Old device-bound operations require review; never attach them to this new enrollment.
            try await clearExpiredQueuedRequests(value)
            let old = try await outbox.operations()
            guard start == generation else { return }
            let restoredRequest = await service.pendingOwnRequest(in: old, bootstrap: value)
            guard start == generation else { return }
            if let operation = restoredRequest {
                pending = operation
                let matches = await service.matches(operation, memberID: value.memberId)
                guard start == generation else { return }
                if matches {
                    delivery = .waiting(operationID: operation.id)
                } else {
                    delivery = .needsReview(operationID: operation.id, code: "device_changed")
                }
                notice = ht("An earlier request needs review. Check received requests before sending it again.")
            }
            try await refreshRequestPickups(service, start: start)
            guard start == generation else { return }
            configureShopperInbox(value); configureSharedShop(value)
            lifecycle?.setScope(value)
    }
    private func configureLifecycle(_ identity: VerifiedAdultIdentity) {
        guard let service else { return }
        lifecycle?.clear()
        let start = generation
        lifecycle = HouseholdLifecycleModel(subject: identity.subject, service: service, store: lifecycleStore, deviceStore: deviceRevocationStore) { [weak self] receipt in
            guard let self, self.identity?.subject == identity.subject, !self.locked, !self.busy else { throw ClientError.sessionNeeded }
            self.busy = true; defer { self.busy = false }
            self.onScopeChange?(); self.clearProjection()
            let current = self.generation
            let value = try await service.enroll(householdID: receipt.householdId, grantID: receipt.grantId)
            guard current == self.generation else { throw ClientError.cancelled }
            try await self.finishEnrollment(value, start: current)
            if let invite = receipt.dinnerInviteId, receipt.memberId == value.memberId,
               receipt.householdId == value.household.id, value.capabilities.contains("meal_proposals") {
                Task {
                    guard (try? await service.invitedDinner(invite, scope: value)) != nil,
                          self.generation == current, self.projection == value, !self.locked else { return }
                    self.joinedDinnerDestination = invite
                }
            }
        } onAccessEnded: { [weak self] in
            await self?.show(ClientError.accessEnded, start: start)
        }
        lifecycle?.onGuardianWithdrawal = { [weak self] in
            guard let self, let scope = self.guardianRuntimeScope else { throw ClientError.cancelled }
            try await self.guardianIntentStore.purge(householdID: scope.householdID, subject: scope.subject)
            try await self.deviceRevocationStore.purge(householdID: scope.householdID, subject: scope.subject)
        }
    }
    var canChooseSharedShop: Bool {
        guard !guardianChildOnly, !locked, service != nil, let scope = projection, scope.grantId == nil else { return false }
        return scope.canSelectShop == true || scope.selectionRequired == true
    }

    @discardableResult
    func selectShop(_ id: UUID?) async -> Bool {
        guard canChooseSharedShop, !busy, let service, let scope = projection else { return false }
        onScopeChange?()
        clearProjection()
        busy = true; defer { busy = false }
        let start = generation
        do {
            let value = try await service.selectShop(id)
            guard start == generation else { return false }
            guard value.household.id == scope.household.id, value.memberId == scope.memberId, value.grantId == nil
            else { throw ClientError.accessEnded }
            try await finishEnrollment(value, start: start)
            return start == generation && !locked && projection == value
        } catch {
            guard start == generation else { return false }
            clearProjection()
            await show(error, start: start)
            return false
        }
    }
    func endTripDeviceAccess(_ error: ClientError, reviewed scope: AdultRequestViewScope) async {
        guard !locked, generation == scope.generation, contributorEnrollmentRevision == scope.enrollment, identity?.subject == scope.subject,
              projection?.household.id == scope.household, projection?.memberId == scope.member,
              projection?.shopId.flatMap(UUID.init(uuidString:)) == scope.shop else { return }
        await show(error, start: scope.generation)
    }

    private func reconcilePickingEnrollment(_ value: HouseholdBootstrap, service: HouseholdService) async throws {
        guard !guardianChildOnly, value.grantId == nil, value.enrolled, ["organizer","shopper","contributor"].contains(value.role),
              let subject = identity?.subject else {
            try await pickingPendingStore.retain { _ in false }
            return
        }
        // A change of selected shop leaves the same adult's other current trip permissions intact.
        // An actor, household, device or helper switch cannot recover a previous adult's queue.
        let shop = value.shopId.flatMap(UUID.init(uuidString:))
        guard !(try await pickingPendingStore.read()).isEmpty else { return }
        let session = try await service.coordinationDevice(for: value)
        let picking = value.capabilities.contains("shared_picking")
        try await pickingPendingStore.retain { write in
            write.subject == subject && write.intent.householdID == session.householdID && write.intent.operation.actorId == session.memberID &&
            write.intent.operation.deviceId == session.deviceID && write.intent.expiresAt > Date() && (write.intent.shopID != shop || picking)
        }
    }

    func refresh() async {
        guard let service, projection != nil, !busy, !locked else { return }
        let hadPlainAdultDraft = draftDelivery == .localDraft && contributorPickupTask != nil
        busy = true; defer { busy = false }; let start = generation
        do {
            let fresh = try await service.bootstrap()
            guard start == generation, let prior = projection else { return }
            try validateGuardianChildProjection(fresh)
            let memberChanged = prior.household.id != fresh.household.id || prior.memberId != fresh.memberId ||
                prior.role != fresh.role || prior.grantId != fresh.grantId || prior.enrolled != fresh.enrolled
            let changedCapabilities = Set(prior.capabilities).symmetricDifference(fresh.capabilities)
            let actorChanged = memberChanged || !changedCapabilities.isEmpty
            let destinationChanged = prior.shopId != fresh.shopId
            if actorChanged || destinationChanged {
                safetyReviews.clear()
                contributorReplayWindow = nil
                onScopeChange?()
                let sameAdultRequest = !guardianChildOnly && !memberChanged && !destinationChanged &&
                    changedCapabilities.isSubset(of: ["meal_proposals", "dinner_agreement"]) &&
                    hadPlainAdultDraft && editing == nil && followingUp == nil &&
                    fresh.selectionRequired != true && fresh.nextShopOnly != true
                if sameAdultRequest || (guardianChildOnly && !actorChanged && editing == nil && followingUp == nil) {
                    // Only the unsent words survive. Invalidate every approval issued for the old scope.
                    contributorEnrollmentRevision = UUID()
                    forNextShop = false
                } else {
                    cancelEdit()
                }
                if prior.memberId != fresh.memberId || prior.household.id != fresh.household.id ||
                    fresh.grantId != nil || !fresh.capabilities.contains("own_requests") {
                    pending = nil
                    delivery = .localDraft
                }
                requests = []
                requestReadTimes = RequestReadTimes()
                nextRequestCursor = nil
            }
            // Revoke the old view as soon as authority is known, even if the request list cannot load.
            if actorChanged { shoppingPlaceDeviceID = nil }
            projection = fresh
            if actorChanged {
                let device = try? await service.privateShoppingDeviceID(bootstrap: fresh)
                guard start == generation, projection == fresh else { return }
                shoppingPlaceDeviceID = device
            }
            if actorChanged || destinationChanged {
                try await reconcilePickingEnrollment(fresh, service: service)
                guard start == generation else { return }
            }
            if prior.capabilities.contains("household_pantry"), !fresh.capabilities.contains("household_pantry"), let subject = identity?.subject {
                try await pantryPendingStore.purge(householdID: prior.household.id, subject: subject)
                guard start == generation else { return }
            }
            do { try await refreshRequestPickups(service, start: start) }
            catch {
                if start == generation { clearRequestPickups() }
                throw error
            }
            guard start == generation else { return }
            try await clearExpiredQueuedRequests(fresh, permissionChanged: prior.requestQueueGrant != fresh.requestQueueGrant)
            guard start == generation else { return }
            configureShopperInbox(fresh); configureSharedShop(fresh); lifecycle?.setScope(fresh)
            notice = nil
            if fresh.capabilities.contains("own_requests") {
                let page = try await service.ownRequests()
                guard start == generation else { return }
                requestReadTimes = RequestReadTimes()
                requestReadTimes.include(page)
                requests = page.requests; nextRequestCursor = page.nextCursor
                reconcileContributorEdit()
                try await prefetchContributorReplayWindow(service, start: start)
            } else { requests = []; requestReadTimes = RequestReadTimes(); nextRequestCursor = nil }
        } catch { await show(error, start: start) }
    }
    var requiresRequestPickupChoice: Bool {
        guardianChildOnly && projection?.selectionRequired == true
    }
    private func clearRequestPickups() {
        requestPickups = []; nextRequestPickupCursor = nil; selectedRequestPickupID = nil
    }
    private func refreshRequestPickups(_ service: HouseholdService, start: UUID) async throws {
        guard requiresRequestPickupChoice else { clearRequestPickups(); return }
        var page = try await service.requestPickups()
        guard start == generation else { throw ClientError.cancelled }
        var pickups = page.shops
        if let selected = selectedRequestPickupID {
            var seen = Set(pickups.map(\.id))
            while !seen.contains(selected), let cursor = page.nextCursor {
                page = try await service.requestPickups(cursor: cursor)
                guard start == generation else { throw ClientError.cancelled }
                for pickup in page.shops {
                    guard seen.insert(pickup.id).inserted else { throw ClientError.invalidResponse }
                    pickups.append(pickup)
                }
            }
            if !seen.contains(selected) {
                selectedRequestPickupID = nil
                contributorEnrollmentRevision = UUID()
            }
        }
        requestPickups = pickups
        nextRequestPickupCursor = page.nextCursor
    }
    func loadMoreRequestPickups() async {
        guard requiresRequestPickupChoice, let cursor = nextRequestPickupCursor, let service, !busy, !locked else { return }
        busy = true; defer { busy = false }; let start = generation
        do {
            let page = try await service.requestPickups(cursor: cursor)
            guard start == generation else { return }
            let existing = Set(requestPickups.map(\.shopId))
            requestPickups.append(contentsOf: page.shops.filter { !existing.contains($0.shopId) })
            nextRequestPickupCursor = page.nextCursor
        } catch { await show(error, start: start) }
    }
    func selectRequestPickup(_ id: UUID) {
        guard requiresRequestPickupChoice, !busy, !locked, pending == nil, editing == nil, followingUp == nil,
              selectedRequestPickupID != id, requestPickups.contains(where: { $0.shopId == id }) else { return }
        selectedRequestPickupID = id
        contributorEnrollmentRevision = UUID()
        forNextShop = false
    }
    func loadMoreRequests() async {
        guard let service, let cursor = nextRequestCursor, projection != nil, !busy, !locked else { return }
        busy = true; defer { busy = false }; let start = generation
        do {
            let page = try await service.ownRequests(cursor: cursor)
            guard start == generation else { return }
            requestReadTimes.include(page)
            for request in page.requests { requests.removeAll { $0.id == request.id }; requests.append(request) }
            nextRequestCursor = page.nextCursor
            reconcileContributorEdit()
        } catch { await show(error, start: start) }
    }
    /// Current native authority and draft are captured together before opening review.
    var contributorRequestScope: ContributorRequestScope? {
        guard !busy, !locked, pending == nil else { return nil }
        return currentContributorRequestScope()
    }
    enum ContributorPickupTask: Equatable {
        case requestOnly
        case canProposeMeals(SharedMealChangeScope)
    }

    var contributorPickupTask: ContributorPickupTask? {
        guard !guardianChildOnly, let request = contributorRequestScope,
              request.role == "contributor", request.grantID == nil,
              request.editing == nil, request.followingUp == nil, !request.nextShop,
              projection?.selectionRequired != true,
              request.selectedShopID == request.targetShopID,
              let pickup = UUID(uuidString: request.targetShopID) else { return nil }
        if let meals = sharedMealChangeScope, meals.shopID == pickup { return .canProposeMeals(meals) }
        return .requestOnly
    }

    func contributorCorrectionScope(for reviewed: ContributorRequestScope, localeIdentifier: String) -> CaptureCorrectionScope? {
        guard !guardianChildOnly, reviewed.grantID == nil, contributorRequestScope == reviewed else { return nil }
        return .connected(subject: reviewed.subject, householdID: reviewed.householdID, memberID: reviewed.memberID,
                          localeIdentifier: localeIdentifier)
    }
    var requestRequiresNextShop: Bool {
        guard editing == nil, let projection else { return false }
        if requiresRequestPickupChoice {
            let id = followingUp.flatMap { UUID(uuidString: $0.shopId) } ?? selectedRequestPickupID
            return requestPickups.first(where: { $0.shopId == id })?.nextShopOnly == true
        }
        return projection.nextShopOnly == true && projection.shopId != nil &&
            (followingUp == nil || followingUp?.shopId == projection.shopId)
    }
    private func currentContributorRequestScope() -> ContributorRequestScope? {
        let destination = requiresRequestPickupChoice ? selectedRequestPickupID?.uuidString.lowercased() : projection?.shopId
        guard let identity, let projection, let contributorDeviceID, projection.enrolled,
              projection.capabilities.contains("own_requests"), !locked,
              let shop = editing?.shopId ?? followingUp?.shopId ?? destination else { return nil }
        return ContributorRequestScope(generation: generation, enrollmentRevision: contributorEnrollmentRevision, subject: identity.subject,
            householdID: projection.household.id, memberID: projection.memberId, deviceID: contributorDeviceID, role: projection.role,
            grantID: projection.grantId, selectedShopID: destination, targetShopID: shop,
            capabilities: projection.capabilities.sorted(), editing: editing, followingUp: followingUp,
            item: item, quantity: quantity, nextShop: requestRequiresNextShop || forNextShop)
    }
    private func rememberContributorReplayWindow(_ window: ReplayWindow) {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let expiresAt = parser.date(from: window.expiresAt) ?? ISO8601DateFormatter().date(from: window.expiresAt)
        guard UUID(uuidString: window.id) != nil, let expiresAt, expiresAt > Date() else {
            contributorReplayWindow = nil
            return
        }
        contributorReplayWindow = (window, expiresAt)
    }
    private func clearExpiredQueuedRequests(_ current: HouseholdBootstrap, permissionChanged: Bool = false) async throws {
        let start = generation
        let stored = try await outbox.operations()
        guard start == generation else { return }
        // A direct online attempt without permission lives only in this session. A changed
        // permission ends that retry, but older protected receipts still use their original key.
        if permissionChanged, let pending, pending.requestQueueGrant == nil, !stored.contains(where: { $0.id == pending.id }) {
            self.pending = nil; delivery = .localDraft
        }
        let expired = stored.filter { operation in
            guard operation.householdID == current.household.id, operation.memberID == current.memberId,
                  operation.deviceID == contributorDeviceID, let grant = operation.requestQueueGrant else { return false }
            return !current.requestQueueEnabled || grant != current.requestQueueGrant
        }
        guard !expired.isEmpty else { return }
        try await outbox.removeIfUnchanged(expired)
        if start == generation, let pending, expired.contains(pending) { self.pending = nil; delivery = .localDraft }
    }

    func setRequestQueuePermission(_ enabled: Bool) async {
        guard !busy, !locked, let service, let prior = projection, prior.canSetRequestQueue == true else { return }
        busy = true; defer { busy = false }
        let start = generation
        do {
            let updated = try await service.setRequestQueuePermission(enabled)
            guard start == generation, projection == prior, updated.memberId == prior.memberId, updated.household.id == prior.household.id else { return }
            projection = updated
            try await clearExpiredQueuedRequests(updated, permissionChanged: !enabled || prior.requestQueueGrant != updated.requestQueueGrant)
            if enabled { try await prefetchContributorReplayWindow(service, start: start) }
            notice = nil
        } catch { await show(error, start: start) }
    }

    private func prefetchContributorReplayWindow(_ service: HouseholdService, start: UUID) async throws {
        do {
            let window = try await service.replayWindow()
            guard start == generation else { throw ClientError.cancelled }
            rememberContributorReplayWindow(window)
        } catch let error as ClientError where error != .accessEnded && error != .sessionNeeded && error != .cancelled {
            // Opening the authorized view still works if the optional offline window cannot be refreshed.
        }
    }
    func sendRequest(reviewed: ContributorRequestReview? = nil, approved: Bool = false) async {
        guard let service, let projection, let scope = contributorRequestScope else { return }
        if let reviewed, (!approved || reviewed.scope != scope) {
            notice = ht("This request or your access changed. Reopen request review before sending."); return
        }
        let text = (reviewed?.item ?? scope.item).trimmingCharacters(in: .whitespacesAndNewlines)
        let amount = (reviewed?.quantity ?? scope.quantity).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf16.count <= 240, amount.utf16.count <= 80 else { notice = ht("Enter an item up to 240 characters and a quantity up to 80 characters."); return }
        busy = true; notice = nil; defer { busy = false }; let start = generation
        do {
            let window: ReplayWindow
            let offline: Bool
            do {
                window = try await service.replayWindow()
                offline = false
            } catch ClientError.transport {
                guard projection.requestQueueEnabled else {
                    notice = guardianChildOnly ? ht("Connect to send your request to the shopper.") :
                        ht("Enable offline requests while connected before saving a request offline.")
                    return
                }
                guard let cached = contributorReplayWindow, cached.expiresAt > Date() else { throw ClientError.transport }
                window = cached.value
                offline = true
            }
            let deviceID = try await service.requestReviewDeviceID(bootstrap: projection)
            guard deviceID == scope.deviceID, start == generation, currentContributorRequestScope() == scope else {
                if start == generation { notice = ht("This request or your access changed. Reopen request review before sending.") }; return
            }
            if !offline { rememberContributorReplayWindow(window) }
            var body: [String: JSONValue] = ["originalItem": .string(text), "ownQuantity": amount.isEmpty ? .null : .string(amount)]
            let kind: String
            if let editing = scope.editing {
                kind = "request.edit"; body["requestId"] = .string(editing.requestId)
            } else {
                kind = "request.send"; body["clientRequestId"] = .string(UUID().uuidString.lowercased())
                body["authoredAt"] = .string(ISO8601DateFormatter().string(from: Date()))
                body["route"] = .string(scope.nextShop ? "next" : "current")
                if let followingUp = scope.followingUp { body["followupTo"] = .string(followingUp.requestId) }
            }
            let envelope = CommandEnvelope(replayWindow: window.id, shopId: scope.targetShopID, kind: kind,
                base: .init(shopRevision: 0, authorityEpoch: 0, requestRevision: scope.editing?.revision), body: body)
            let operation = try await service.prepare(envelope: envelope, bootstrap: projection, requestQueueGrant: projection.requestQueueEnabled ? projection.requestQueueGrant : nil)
            guard start == generation, currentContributorRequestScope() == scope else { return }
            try await submitRequest(operation, projection: projection, offline: offline, start: start, draft: scope)
        } catch { await show(error, start: start) }
    }
    var contributorDraftTitle: String {
        if followingUp != nil { return ht("Send a follow-up") }
        return editing == nil ? ht("New request") : ht("Edit request")
    }
    private func reconcileContributorEdit() {
        guard pending == nil, let editing,
              let current = requests.first(where: { $0.id == editing.id && $0.shopId == editing.shopId }),
              current != editing else { return }
        reconcileContributorDraft(with: current)
    }
    private func reconcileContributorDraft(with current: OwnRequest) {
        contributorEnrollmentRevision = UUID()
        if current.status == "withdrawn" {
            cancelEdit()
            notice = ht("Withdrawn")
        } else if current.ownActionAllowed {
            editing = current
            followingUp = nil
            forNextShop = current.route == "next"
            notice = ht("This request changed. Review your correction before sending.")
        } else {
            editing = nil
            followingUp = current
            forNextShop = current.route == "next"
            notice = ht("The shopper has already acted. Review your text as a follow-up.")
        }
    }
    func edit(_ request: OwnRequest) {
        guard request.ownActionAllowed, pending == nil, !busy, !locked else { return }
        forNextShop = request.route == "next"
        followingUp = nil; editing = request; item = request.originalItem; quantity = request.ownQuantity ?? ""; delivery = .localDraft
    }
    func followUp(_ request: OwnRequest) {
        guard !request.ownActionAllowed, request.status != "withdrawn", pending == nil, !busy, !locked else { return }
        forNextShop = request.route == "next"
        editing = nil; followingUp = request; item = request.originalItem; quantity = request.ownQuantity ?? ""; delivery = .localDraft
    }
    func cancelEdit() { editing = nil; followingUp = nil; item = ""; quantity = ""; forNextShop = false }
    func withdraw(_ request: OwnRequest) async {
        guard request.ownActionAllowed, requests.contains(request), let service, let projection,
              pending == nil, !busy, !locked else { return }
        busy = true; notice = nil; defer { busy = false }; let start = generation
        do {
            let window = try await service.replayWindow()
            guard start == generation, requests.contains(request) else { return }
            let envelope = CommandEnvelope(replayWindow: window.id, shopId: request.shopId, kind: "request.withdraw",
                base: .init(shopRevision: 0, authorityEpoch: 0, requestRevision: request.revision), body: ["requestId": .string(request.requestId)])
            let operation = try await service.prepare(envelope: envelope, bootstrap: projection,
                requestQueueGrant: projection.requestQueueEnabled ? projection.requestQueueGrant : nil)
            guard start == generation, requests.contains(request) else { return }
            try await submitRequest(operation, projection: projection, offline: false, start: start)
        } catch { await show(error, start: start) }
    }
    private func submitRequest(_ operation: PendingOperation, projection: HouseholdBootstrap, offline: Bool, start: UUID,
                               draft: ContributorRequestScope? = nil) async throws {
        let durableGrant = projection.requestQueueEnabled && operation.requestQueueGrant != nil
        if offline && !durableGrant {
            notice = ht("Enable offline requests while connected before saving a request offline.")
            return
        }
        // Older service enrollments and guardian-managed online submissions retain their
        // protected same-key recovery. A capable adult needs a live generation to write to disk.
        if durableGrant || projection.canSetRequestQueue == nil || guardianChildOnly {
            try await outbox.append(operation)
            guard start == generation else { return }
        }
        pending = operation
        unsentOfflineRequestID = offline ? operation.id : nil
        submittedDraft = draft
        attempts = 0; retryAfter = .distantPast; delivery = .waiting(operationID: operation.id)
        if offline { notice = ht("Saved on this iPhone. Retry when you are connected.") }
        else { await deliver(operation, start: start) }
    }
    func retry() async {
        guard let pending, !busy, !locked, case .waiting = delivery else { return }
        guard Date() >= retryAfter, attempts < 5 else { notice = ht("Wait before retrying, or review this request after several failed attempts."); return }
        busy = true; defer { busy = false }; await deliver(pending, start: generation)
    }
    private func deliver(_ operation: PendingOperation, start: UUID) async {
        guard let service else { return }
        unsentOfflineRequestID = nil
        attempts += 1
        do {
            let receipt = try await service.execute(operation)
            guard start == generation else { return }
            let clearsDraft: Bool
            if receipt.kind == "request.withdraw" {
                clearsDraft = editing?.id == receipt.request.id || followingUp?.id == receipt.request.id
            } else {
                clearsDraft = submittedDraft != nil && submittedDraft == currentContributorRequestScope()
            }
            delivery = .received(receipt)
            pending = nil
            let requestID = receipt.request.id
            // A retried command can return an older revision. Only a fresh read updates the list.
            if clearsDraft { cancelEdit() } else { reconcileContributorEdit() }
            do { try await outbox.removeIfUnchanged([operation]) }
            catch { if start == generation { notice = ht("Received by the household. Local retry cleanup needs another attempt.") } }
            guard start == generation else { return }
            do {
                let page = try await readOwnRequestPage(requestID, service: service, start: start)
                guard start == generation else { return }
                if let current = page.requests.first(where: { $0.id == requestID && $0.shopId == receipt.request.shopId }),
                   current.revision >= receipt.request.revision {
                    requestReadTimes.rows[requestID] = page.asOf
                    requests.removeAll { $0.id == requestID }
                    requests.insert(current, at: 0)
                    reconcileContributorEdit()
                } else if !page.requests.contains(where: { $0.id == requestID }) {
                    requests.removeAll { $0.id == requestID }
                    requestReadTimes.rows[requestID] = nil
                }
            } catch let error as ClientError where error == .accessEnded || error == .sessionNeeded {
                await show(error, start: start)
            } catch {
                if start == generation, notice == nil {
                    notice = ht("Request received. Refresh to check its current status.")
                }
            }
        } catch {
            guard start == generation else { return }
            if let publicationNotice = sharedPublicationNotice(error), pending == operation,
               case .service(_, let code, _, _) = error as? ClientError {
                let draft = currentContributorRequestScope()
                guard let envelope = try? JSONDecoder().decode(CommandEnvelope.self, from: operation.bytes),
                      case .string(let wording) = envelope.body["originalItem"], draft?.targetShopID == envelope.shopId else {
                    delivery = .needsReview(operationID: operation.id, code: code)
                    notice = publicationNotice
                    return
                }
                let firstDraft = submittedDraft != nil && draft == submittedDraft
                let restoredNewRequest = submittedDraft == nil && item.isEmpty && quantity.isEmpty && editing == nil &&
                    followingUp == nil && envelope.kind == "request.send" && envelope.body["followupTo"] == nil
                guard firstDraft || restoredNewRequest else {
                    // A different edit or destination needs explicit review before replacing the draft.
                    delivery = .needsReview(operationID: operation.id, code: code)
                    notice = publicationNotice
                    return
                }
                do {
                    try await outbox.removeIfUnchanged([operation])
                    guard start == generation, pending == operation else { return }
                    pending = nil
                    delivery = .localDraft
                    if currentContributorRequestScope() == draft {
                        item = wording
                        if case .string(let amount) = envelope.body["ownQuantity"] { quantity = amount } else { quantity = "" }
                        if envelope.kind == "request.send" { forNextShop = envelope.body["route"] == .string("next") }
                    }
                    notice = publicationNotice
                } catch {
                    if start == generation { notice = ht("Could not clear the local retry. Try again.") }
                }
                return
            }
            if case .service(_, "queue_permission_ended", _, _) = error as? ClientError, let endedGrant = operation.requestQueueGrant {
                contributorReplayWindow = nil
                do {
                    let expired = try await outbox.operations().filter {
                        $0.householdID == operation.householdID && $0.memberID == operation.memberID &&
                            $0.deviceID == operation.deviceID && $0.requestQueueGrant == endedGrant
                    }
                    try await outbox.removeIfUnchanged(expired)
                    guard start == generation else { return }
                    pending = nil; delivery = .localDraft
                    notice = ht("Enable offline requests while connected before saving a request offline.")
                } catch {
                    if start == generation { notice = ht("Could not clear the local retry. Try again.") }
                }
                return
            }
            if case .service(_, "pickup_closed", _, _) = error as? ClientError, requiresRequestPickupChoice {
                clearRequestPickups()
                contributorEnrollmentRevision = UUID()
            }
            if let failure = error as? ClientError {
                if let delay = RetryPolicy().delay(attempt: attempts, error: failure) { retryAfter = Date().addingTimeInterval(delay) }
                else if failure != .accessEnded && failure != .sessionNeeded && failure != .cancelled {
                    let reason: String
                    if case .service(_, let code, _, _) = failure { reason = code } else { reason = "retry_limit" }
                    delivery = .needsReview(operationID: operation.id, code: reason)
                }
            }
            await show(error, start: start)
        }
    }
    var canReviewRejectedCorrection: Bool {
        guard case .needsReview(let id, let code) = delivery, let pending, pending.id == id,
              ["followup_required", "stale_base", "content_review_required", "shared_posting_unavailable"].contains(code),
              let envelope = try? JSONDecoder().decode(CommandEnvelope.self, from: pending.bytes) else { return false }
        return envelope.kind == "request.edit"
    }
    struct DraftReplacement: Equatable {
        let operationID: String
        let generation: UUID
        let item: String
        let quantity: String
        let forNextShop: Bool
        let editingID: String?
        let followupID: String?
    }
    var correctionReplacingDraft: DraftReplacement? {
        guard canReviewRejectedCorrection, let pending,
              !item.isEmpty || !quantity.isEmpty || forNextShop || editing != nil || followingUp != nil else { return nil }
        if let submittedDraft, submittedDraft == currentContributorRequestScope() { return nil }
        return DraftReplacement(operationID: pending.id, generation: generation, item: item, quantity: quantity,
                                forNextShop: forNextShop, editingID: editing?.id, followupID: followingUp?.id)
    }
    private func readOwnRequestPage(_ requestID: String, service: HouseholdService, start: UUID) async throws -> OwnRequestsPage {
        var page = try await service.ownRequests()
        var seen = Set<String>()
        while !page.requests.contains(where: { $0.id == requestID }), let cursor = page.nextCursor {
            guard generation == start else { throw ClientError.cancelled }
            guard seen.insert(cursor).inserted else { throw ClientError.invalidResponse }
            page = try await service.ownRequests(cursor: cursor)
        }
        return page
    }

    func pendingCorrection(for request: OwnRequest) -> String? {
        guard let pending, let envelope = try? JSONDecoder().decode(CommandEnvelope.self, from: pending.bytes),
              envelope.kind == "request.edit", envelope.shopId == request.shopId,
              envelope.body["requestId"] == .string(request.id),
              case .string(let proposed) = envelope.body["originalItem"] else { return nil }
        if case .string(let quantity) = envelope.body["ownQuantity"], !quantity.isEmpty {
            return proposed + " · " + quantity
        }
        return proposed
    }

    func reviewRejectedCorrection(replacing replacement: DraftReplacement? = nil) async {
        guard correctionReplacingDraft == replacement else { return }
        guard canReviewRejectedCorrection, !busy, !locked, let service, let pending,
              let envelope = try? JSONDecoder().decode(CommandEnvelope.self, from: pending.bytes),
              case .string(let requestID) = envelope.body["requestId"],
              case .string(let wording) = envelope.body["originalItem"] else { return }
        busy = true; defer { busy = false }
        let start = generation
        do {
            let fresh = try await service.bootstrap()
            guard start == generation else { return }
            try validateGuardianChildProjection(fresh)
            guard let prior = projection, fresh.enrolled, fresh.household.id == pending.householdID,
                  fresh.memberId == pending.memberID, fresh.role == prior.role, fresh.grantId == prior.grantId,
                  fresh.capabilities.contains("own_requests"), contributorDeviceID == pending.deviceID,
                  await service.matches(pending, memberID: fresh.memberId) else { throw ClientError.accessEnded }
            guard start == generation else { return }
            try await clearExpiredQueuedRequests(fresh, permissionChanged: prior.requestQueueGrant != fresh.requestQueueGrant)
            guard start == generation, self.pending?.id == pending.id else { return }
            let page = try await readOwnRequestPage(requestID, service: service, start: start)
            guard start == generation else { return }
            guard let current = page.requests.first(where: { $0.requestId == requestID && $0.shopId == envelope.shopId }),
                  current.status != "withdrawn" else {
                notice = ht("This request is no longer available for correction.")
                return
            }
            guard self.pending?.id == pending.id, correctionReplacingDraft == replacement else { return }
            try await outbox.removeIfUnchanged([pending])
            guard start == generation else { return }
            self.pending = nil; delivery = .localDraft; attempts = 0
            requestReadTimes.rows[current.id] = page.asOf
            requests.removeAll { $0.id == current.id }; requests.insert(current, at: 0)
            item = wording
            if case .string(let amount) = envelope.body["ownQuantity"] { quantity = amount } else { quantity = "" }
            reconcileContributorDraft(with: current)
        } catch { await show(error, start: start) }
    }
    func discardPendingAfterReview() async {
        guard !busy, !locked, let pending else { return }
        busy = true; defer { busy = false }; let start = generation
        do { try await outbox.removeIfUnchanged([pending])
            guard start == generation else { return }
            self.pending = nil; delivery = .localDraft; attempts = 0; notice = nil }
        catch { if start == generation { notice = ht("Could not clear the local retry. Try again.") } }
    }
    /// Scene transitions hide protected projections; returning requires OS owner authentication and fresh authorization.
    func lock() {
        adultSignInConfirmed = false
        suspendedReminderPersona = deviceReminderPersona
        placementEvidenceUnlocked = false
        if !guardianChildOnly, let identity, let scope = projection, scope.enrolled, scope.grantId == nil,
           ["organizer", "shopper", "contributor"].contains(scope.role) {
            placementEvidenceIdentity = (identity.subject, scope.household.id, scope.memberId)
        }
        accountDeletion?.clearReview(); householdExit?.clear()
        onScopeChange?(); invalidateSessionActions(); locked = identity != nil
        clearProjection(preservePlacementEvidence: true); lifecycle?.clear(); lifecycle = nil; clearWorkspaceList(); code = ""; notice = nil
    }
    func unlock(context: LAContext = LAContext(), continueMembershipRecovery: () -> Bool = { false }) async {
        guard accountAccess.allowsHousehold, !guardianChildOnly, let auth, let service, !busy else { return }
        busy = true; defer { busy = false }; let start = generation
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            notice = ht("Sign in again to reopen household access on this device."); return
        }
        let confirmed = try? await context.evaluatePolicy(.deviceOwnerAuthentication,
            localizedReason: ht("Reopen your protected household account"))
        guard start == generation else { return }
        guard confirmed == true else {
            notice = ht("Your household access is still protected. Try unlocking this iPhone again.")
            return
        }
        do {
            let access = try await auth.access(); let list = try await service.workspaces(subject: access.identity.subject)
            guard start == generation else { return }
            if let prior = suspendedReminderPersona, let householdID = prior.householdID {
                var checked: DeviceReminderPersona?
                if prior.subject == access.identity.subject,
                   list.workspaces.contains(where: { $0.householdId == householdID && $0.role == prior.role }) {
                    do { checked = DeviceReminderPersona(subject: access.identity.subject, projection: try await service.bootstrap()) }
                    catch ClientError.accessEnded { checked = nil }
                }
                guard start == generation else { return }
                if checked != prior { suspendedReminderPersona = nil }
            }
            verifiedEntry = identity == nil && continueMembershipRecovery()
                ? VerifiedHouseholdEntry(subject: access.identity.subject, restoringMembership: true)
                : nil
            identity = access.identity; workspaces = list.workspaces; workspaceListState = .loaded; locked = false; keepLocalPrivate = false
            configureLifecycle(access.identity)
        } catch { await show(error, start: start) }
    }
    func hideExitingScope(_ intent: HouseholdExitIntent) async {
        guard let identity, identity.subject == intent.subject else { return }
        if let saved = placementEvidenceIdentity, saved.subject == intent.subject,
           saved.householdID == intent.householdID, saved.memberID == intent.memberID {
            invalidateSessionActions(); placementEvidenceIdentity = nil; placementEvidenceUnlocked = false
        }
        workspaceListRequest = UUID()
        workspaces.removeAll { $0.householdId == intent.householdID }
        if projection?.household.id == intent.householdID, projection?.memberId == intent.memberID {
            invalidateSessionActions(); onScopeChange?(); clearProjection()
            await service?.clearScope()
            if self.identity == identity, !locked { configureLifecycle(identity) }
        }
    }
    func householdExited(_ intent: HouseholdExitIntent) async {
        let subject = intent.subject, householdID = intent.householdID
        guard identity?.subject == subject, service != nil else { return }
        await hideExitingScope(intent)
        let start = generation
        var cleanupFailed = false
        for queue in [outbox, shopperOutbox, sharedShopOutbox] {
            do { try await queue.purge(householdID: householdID, memberID: intent.memberID) } catch { cleanupFailed = true }
        }
        do { try await lifecycleStore.purge(householdID: householdID, memberID: intent.memberID, subject: subject) } catch { cleanupFailed = true }
        do { try await historyStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await placementStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await fallbackPendingStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await pickingPendingStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await quotePendingStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await pantryPendingStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await guardianIntentStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        do { try await deviceRevocationStore.purge(householdID: householdID, subject: subject) } catch { cleanupFailed = true }
        guard start == generation, self.identity?.subject == subject, !locked else { return }
        await readWorkspaceList(subject: subject)
        guard start == generation, self.identity?.subject == subject, !locked else { return }
        if cleanupFailed { notice = ht("You left the household. Some local household retries could not be cleared.") }
    }
    func submitAccountDeletion(subject: String) async {
        guard identity?.subject == subject, !locked, let accountDeletion else { return }
        switch await accountDeletion.submit(subject: subject) {
        case .accepted: await deletionAccepted(subject: subject)
        case .uncertain:
            // Acceptance may already have revoked the account. Keep only receipt-based status access.
            if identity?.subject == subject { await finishSignOut(allDevices: false, alreadyRevoked: true) }
        case .rejected: break
        }
    }
    func deletionAccepted(subject: String) async {
        if identity?.subject == subject {
            let removed: Bool
            do { try householdExit?.forget(subject: subject); removed = true } catch { removed = false }
            await finishSignOut(allDevices: false, alreadyRevoked: true)
            if !removed { notice = ht("Unlock this phone to update the saved household exit request.") }
        }
        // A saved deletion receipt may be checked after sign-out.
        await clearDeletedAccountSpellings(subject: subject)
    }
    func retryDeletedAccountSpellingCleanup(subject: String) async {
        guard pendingSpellingCleanup.contains(subject) else { return }
        await clearDeletedAccountSpellings(subject: subject)
    }
    private func clearDeletedAccountSpellings(subject: String) async {
        do {
            try await captureCorrections.eraseConnectedAccount(subject)
            pendingSpellingCleanup.remove(subject)
        } catch {
            pendingSpellingCleanup.insert(subject)
        }
    }
    func signOut(allDevices: Bool = false) async {
        await finishSignOut(allDevices: allDevices, alreadyRevoked: false)
    }
    private func finishSignOut(allDevices: Bool, alreadyRevoked: Bool) async {
        guard alreadyRevoked || !busy else { return }
        if accountAccess == .existingAccountDeletion {
            invalidateSessionActions()
            accountDeletion?.clearReview()
            identity = nil
            email = ""; code = ""; codeSent = false; locked = false
            if alreadyRevoked { try? await auth?.clearLocalSession() }
            else { try? await auth?.signOut(allDevices: false) }
            return
        }
        busy = true; defer { busy = false }
        onScopeChange?()
        accountDeletion?.clearReview(); householdExit?.clear()
        invalidateSessionActions(); identity = nil; clearWorkspaceList(); clearProjection(); lifecycle?.clear(); lifecycle = nil
        creatingAdultAccount = false
        adultSignInConfirmed = false
        delivery = .localDraft; code = ""; email = ""; item = ""; quantity = ""; codeSent = false; locked = false
        keepLocalPrivate = false; editing = nil
        var failed = false
        if !alreadyRevoked { do { try await service?.revokeCurrentDevice() } catch { failed = true } }
        await service?.clearScope()
        do { try await outbox.purge() } catch { failed = true }
        do { try await shopperOutbox.purge() } catch { failed = true }
        do { try await sharedShopOutbox.purge() } catch { failed = true }
        do { try await lifecycleStore.purge() } catch { failed = true }
        do { try await historyStore.purge() } catch { failed = true }
        do { try await placementStore.purge() } catch { failed = true }
        do { try await fallbackPendingStore.purge() } catch { failed = true }
        do { try await pickingPendingStore.purge() } catch { failed = true }
        do { try await quotePendingStore.purge() } catch { failed = true }
        do { try await pantryPendingStore.purge() } catch { failed = true }
        do { try await guardianIntentStore.purge() } catch { failed = true }
        do { try await deviceRevocationStore.purge() } catch { failed = true }
        do {
            if alreadyRevoked { try await auth?.clearLocalSession() }
            else { try await auth?.signOut(allDevices: allDevices) }
        } catch { failed = true }
        notice = failed ? ht("Signed out on this phone. Remote sign-out or local cleanup could not be confirmed.") : nil
    }
    func adultAccessToken() async throws -> String {
        guard accountAccess.allowsHousehold, !guardianChildOnly, let auth, identity != nil, let projection, !["helper", "editor"].contains(projection.role), !locked else { throw ClientError.sessionNeeded }
        let start = generation
        let access = try await auth.access()
        guard start == generation, !locked else { throw ClientError.cancelled }
        guard access.identity == identity else { throw ClientError.accessEnded }
        return access.accessToken
    }
    func deviceAccessToken() async throws -> String {
        guard let service, let projection, identity != nil, !locked else { throw ClientError.sessionNeeded }
        let start = generation
        let token = try await service.currentDeviceToken(householdID: projection.household.id, memberID: projection.memberId)
        guard start == generation, !locked else { throw ClientError.cancelled }
        return token
    }
    private func clearProjection(preservePlacementEvidence: Bool = false) {
        joinedDinnerDestination = nil
        safetyReviews.clear()
        if !preservePlacementEvidence {
            placementEvidenceIdentity = nil; placementEvidenceUnlocked = false; placementEvidenceNotice = nil
            suspendedReminderPersona = nil
        }
        lifecycle?.clearScope()
        unsentOfflineRequestID = nil
        shopperInbox?.clear(); shopperInbox = nil; sharedShop?.clear(); sharedShop = nil
        clearRequestPickups()
        projection = nil; shoppingPlaceDeviceID = nil; contributorDeviceID = nil; requests = []; requestReadTimes = RequestReadTimes(); nextRequestCursor = nil; pending = nil
        contributorReplayWindow = nil
        delivery = .localDraft; attempts = 0; retryAfter = .distantPast; cancelEdit()
    }
    private func validateGuardianChildProjection(_ value: HouseholdBootstrap) throws {
        guard guardianChildOnly else { return }
        guard value.enrolled, value.role == "contributor", value.grantId == nil,
              value.hasOnlyChildRequestCapabilities, value.canSelectShop != true,
              (value.selectionRequired != true || value.shopId == nil) else { throw ClientError.accessEnded }
    }
    /// Dedicated child composition only: this adopts the exact server-issued credential without calling generic enrollment.
    func adoptGuardianChildEnrollment(receipt: ChildEnrollmentReceipt, expectedAccess: ChildInvitationAccess) async throws {
        guard guardianChildOnly, let auth, let service, !busy else { throw ClientError.configuration }
        busy = true; defer { busy = false }; let start = generation
        let access = try await auth.childInvitationAccess()
        guard start == generation, access.issuer == expectedAccess.issuer, access.subject == expectedAccess.subject,
              access.sessionID == expectedAccess.sessionID else { throw ClientError.accessEnded }
        let value = try await service.adoptChildEnrollment(receipt: receipt, expectedAccess: access)
        let account = try await auth.access()
        guard start == generation, account.identity.subject == access.subject else { throw ClientError.cancelled }
        try validateGuardianChildProjection(value)
        identity = account.identity; locked = false
        try await finishEnrollment(value, start: start)
    }
    /// Cold launch/foreground may reuse only a saved child credential with a matching server-validated session.
    func resumeGuardianChildSession(expectedAccess: ChildInvitationAccess) async throws {
        guard guardianChildOnly, let auth, let service, !busy else { throw ClientError.configuration }
        busy = true; defer { busy = false }; let start = generation
        let value = try await service.resumeChildEnrollment(expectedAccess: expectedAccess)
        let account = try await auth.access()
        guard start == generation, account.identity.subject == expectedAccess.subject else { throw ClientError.cancelled }
        try validateGuardianChildProjection(value)
        identity = account.identity; locked = false
        try await finishEnrollment(value, start: start)
    }
    func endGuardianChildSession() async -> Bool {
        guard guardianChildOnly else { return false }
        await finishSignOut(allDevices: false, alreadyRevoked: true)
        return notice == nil
    }
    /// A display/runtime boundary only. The service verifies the actual guardian relationship and live provider session.
    var guardianRuntimeScope: GuardianRuntimeScope? {
        guard !guardianChildOnly, let identity, let projection, projection.enrolled, projection.grantId == nil, !locked,
              !["helper", "editor"].contains(projection.role) else { return nil }
        return .init(subject: identity.subject, householdID: projection.household.id, memberID: projection.memberId,
                     generation: generation, enrollmentRevision: contributorEnrollmentRevision)
    }
    var canReviewHouseholdRequests: Bool {
        guard let projection, !locked, projection.role == "shopper", projection.shopId != nil else { return false }
        return ["shopper_inbox", "request_preview", "shopper_commands"].allSatisfy(projection.capabilities.contains)
    }
    private func configureShopperInbox(_ projection: HouseholdBootstrap) {
        guard canReviewHouseholdRequests, let service else { shopperInbox?.clear(); shopperInbox = nil; return }
        if let shopperInbox, shopperInbox.authorized, shopperInbox.householdID == projection.household.id,
           shopperInbox.memberID == projection.memberId, shopperInbox.shopID == projection.shopId,
           shopperInbox.supportsPurchaseConfirmation == projection.capabilities.contains("request_purchase_confirmation"),
           shopperInbox.supportsPurchaseAttribution == projection.capabilities.contains("request_purchase_attribution"),
           shopperInbox.supportsSameItem == projection.capabilities.contains("request_same_item"),
           shopperInbox.supportsRequestPairs == projection.capabilities.contains("request_pair_review"),
           shopperInbox.supportsDeferredRequests == projection.capabilities.contains("deferred_requests") { return }
        shopperInbox?.clear()
        let start = generation
        shopperInbox = HouseholdInboxModel(bootstrap: projection, service: service, outbox: shopperOutbox) { [weak self] in
            await self?.show(ClientError.accessEnded, start: start)
        }
    }
    private func configureSharedShop(_ projection: HouseholdBootstrap) {
        guard !locked, projection.grantId == nil,
              projection.capabilities.contains("household_admin") || projection.role == "shopper", let service else {
            sharedShop?.clear(); sharedShop = nil; return
        }
        if let sharedShop, sharedShop.authorized, sharedShop.householdID == projection.household.id, sharedShop.memberID == projection.memberId {
            sharedShop.updateScope(projection); return
        }
        sharedShop?.clear()
        let start = generation
        sharedShop = HouseholdShopModel(scope: projection, service: service, outbox: sharedShopOutbox, financialStore: historyStore, financialSubject: identity?.subject) { [weak self] in
            guard let self, self.generation == start else { return }; await self.refresh()
        } onAccessEnded: { [weak self] in await self?.show(ClientError.accessEnded, start: start) }
    }
    private func show(_ error: Error, start: UUID) async {
        guard start == generation else { return }
        switch error as? ClientError {
        case .accessEnded, .sessionNeeded:
            onScopeChange?()
            invalidateSessionActions(); clearProjection(); clearWorkspaceList(); delivery = .accessEnded; locked = identity != nil
            notice = (error as? ClientError) == .accessEnded ? ht("Access has ended. Choose an available workspace.") :
                ht("Access needs to be checked again. Your private work stays on this phone.")
            await service?.clearScope()
            do { try await outbox.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await shopperOutbox.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await sharedShopOutbox.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await lifecycleStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await historyStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await placementStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await fallbackPendingStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await pickingPendingStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await quotePendingStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await pantryPendingStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await guardianIntentStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
            do { try await deviceRevocationStore.purge() }
            catch { notice = ht("Access has ended. Local retry cleanup could not be confirmed.") }
        case .service(let status, _, _, _) where status == 409:
            notice = ht("This request needs review against the current household state. It has not been applied again.")
        case .service(let status, _, _, _) where status == 429:
            notice = ht("Too many attempts. Wait before trying again.")
        case .cancelled: break
        default: notice = ht("The service could not confirm this action. Keep your draft and try again.")
        }
    }
}
func ht(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Household") }

// E09 uses the active native session; recovered files never supply this authority.
extension HouseholdModel {
    var mealPreferenceScope: HouseholdPreferenceScope? {
        guard !guardianChildOnly, !locked, let subject = identity?.subject, let p = projection, p.enrolled,
              p.grantId == nil, p.capabilities.contains("meal_preferences_read"),
              ["organizer", "shopper", "contributor"].contains(p.role) else { return nil }
        return .init(generation: generation, enrollment: contributorEnrollmentRevision, subject: subject,
                     householdID: p.household.id, memberID: p.memberId, administer: p.capabilities.contains("meal_preferences_admin"))
    }
    var householdPantryScope: HouseholdPantryRuntime? {
        guard !guardianChildOnly, !locked, let subject = identity?.subject, let p = projection, p.enrolled,
              p.grantId == nil, p.capabilities.contains("household_pantry"),
              ["organizer", "shopper", "contributor"].contains(p.role) else { return nil }
        return .init(generation: generation, enrollmentRevision: contributorEnrollmentRevision, subject: subject,
                     householdID: p.household.id, memberID: p.memberId, managesGrants: p.capabilities.contains("household_pantry_grants"))
    }

    var storeQuotesPendingStore: StoreQuotesPendingStore { quotePendingStore }
    var storeQuoteScope: StoreQuoteScope? {
        guard !locked, let identity, let projection, projection.grantId == nil,
              projection.enrolled, projection.capabilities.contains("store_quotes"),
              let id = projection.shopId, let shopID = UUID(uuidString: id) else { return nil }
        return StoreQuoteScope(generation: generation, enrollmentRevision: contributorEnrollmentRevision,
            subject: identity.subject, householdID: projection.household.id, memberID: projection.memberId,
            shopID: shopID, authorityStamp: projection.role + "/" + projection.capabilities.sorted().joined(separator: ","))
    }

    var decisionStore: HistoryPendingStore { historyStore }
    var decisionAccess: FamilyDecisionAccess? {
        guard !locked, let identity, let scope = projection, scope.enrolled, scope.grantId == nil,
              scope.role == "shopper" || scope.role == "organizer" || scope.canSelectShop == true else { return nil }
        return .init(generation: generation, subject: identity.subject, householdID: scope.household.id,
                     memberID: scope.memberId, shopID: scope.shopId.flatMap(UUID.init(uuidString:)))
    }
    func makeHistoryModel() -> HistoryFeatureModel? {
        guard let service else { return nil }
        return HistoryFeatureModel(service: service, store: historyStore, runtime: { [weak self] in
            guard let self, !self.locked, let identity = self.identity, let scope = self.projection,
                  scope.enrolled, scope.grantId == nil,
                  ["organizer", "shopper", "contributor"].contains(scope.role) else { return nil }
            return HistoryRuntimeScope(generation: self.generation, subject: identity.subject,
                householdID: scope.household.id, memberID: scope.memberId, currentShopID: scope.shopId,
                authorityStamp: scope.role + "|" + scope.capabilities.sorted().joined(separator: ","))
        }, onAccessEnded: { [weak self] in
            guard let self else { return }
            await self.show(ClientError.accessEnded, start: self.generation)
        })
    }
    /// Also used by the account deletion coordinator before dismissing native access.
    func purgeHistoryLocalState() async throws { try await historyStore.purge() }
}

// Saved reporter evidence is distinct from current household/shopper authority.
extension HouseholdModel {
    var canUnlockPlacementEvidence: Bool {
        guard let identity, let saved = placementEvidenceIdentity else { return false }
        return identity.subject == saved.subject && locked
    }
    func unlockPlacementEvidence() async {
        guard !busy, canUnlockPlacementEvidence else { return }
        busy = true; placementEvidenceNotice = nil; defer { busy = false }; let start = generation
        let context = LAContext(); var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            placementEvidenceNotice = PlacementCopy.text("Set an iPhone passcode to reopen your protected placement evidence.")
            return
        }
        do {
            let confirmed = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                localizedReason: PlacementCopy.text("Open only your saved placement evidence on this iPhone"))
            guard confirmed, start == generation, canUnlockPlacementEvidence else { return }
            placementEvidenceUnlocked = true
        } catch {
            guard start == generation else { return }
            placementEvidenceUnlocked = false
            placementEvidenceNotice = PlacementCopy.text("Your saved placement evidence is still locked. You can try again.")
        }
    }
    func makePlacementModel() -> PlacementFeatureModel? {
        guard let service else { return nil }
        return PlacementFeatureModel(service: service, store: placementStore, runtime: { [weak self] in
            guard let self, let identity = self.identity else { return nil }
            if !self.locked, let scope = self.projection, scope.enrolled, scope.grantId == nil,
               ["organizer", "shopper", "contributor"].contains(scope.role) {
                return PlacementRuntimeScope(generation: self.generation, subject: identity.subject,
                    householdID: scope.household.id, memberID: scope.memberId, currentShopID: scope.shopId,
                    authorityStamp: scope.role + "|" + scope.capabilities.sorted().joined(separator: ","),
                    canManage: scope.role == "shopper" && scope.capabilities.contains("shopper_commands") && scope.shopId != nil)
            }
            guard self.placementEvidenceUnlocked, let saved = self.placementEvidenceIdentity,
                  saved.subject == identity.subject else { return nil }
            return PlacementRuntimeScope(generation: self.generation, subject: saved.subject,
                householdID: saved.householdID, memberID: saved.memberID, currentShopID: nil,
                authorityStamp: "local_reporter_evidence", canManage: false)
        }, onAccessEnded: { [weak self] in
            guard let self else { return }; await self.show(ClientError.accessEnded, start: self.generation)
        })
    }
}

// Identity and enrollment generations are native runtime facts, never restored from a proposal file.
extension HouseholdModel {
    var sharedMealChangeScope: SharedMealChangeScope? {
        guard !locked, let subject = identity?.subject, let p = projection, p.grantId == nil,
              p.enrolled, p.role == "shopper" || p.capabilities.contains("meal_proposals"),
              let shopID = p.shopId.flatMap(UUID.init(uuidString:)) else { return nil }
        return .init(subject: subject, householdID: p.household.id, memberID: p.memberId, shopID: shopID,
            authorityStamp: p.role + "/" + p.capabilities.sorted().joined(separator: ","),
            generation: generation, enrollmentRevision: contributorEnrollmentRevision)
    }
}
