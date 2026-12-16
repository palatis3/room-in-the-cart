import Foundation

/// A service grant never follows from account login alone. Enrollment is an explicit UI action.
public actor HouseholdService {
    public nonisolated var baseURL: URL { configuration.baseURL }
    private let configuration: ServiceConfiguration
    private let transport: HTTPTransport
    private let auth: AdultAuth
    private let deviceVault: any RefreshTokenVault
    private var enrollment: DeviceEnrollment?
    private var enrollmentSessionID: String?
    private var householdID: String?
    private var subject: String?
    private var memberID: String?
    private(set) var authorizedTonightSession: HouseholdPantrySession?
    private var selectedShopID: UUID?
    private var selectedGrantID: String?
    // A helper uses the grant header, never the ordinary shop-selection header.
    private var helperAccess: (shopID: UUID, canPropose: Bool)?
    private(set) var generation = UUID()
    private var childAdoptionBinding: ChildInvitationBinding?
    public init(configuration: ServiceConfiguration, auth: AdultAuth, deviceVault: any RefreshTokenVault,
                transport: HTTPTransport = .init()) {
        self.configuration = configuration; self.auth = auth; self.deviceVault = deviceVault; self.transport = transport
    }
    public func enroll(householdID: String, grantID: String? = nil) async throws -> HouseholdBootstrap {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        guard UUID(uuidString: householdID) != nil else { throw ClientError.configuration }
        if let grantID, UUID(uuidString: grantID) == nil { throw ClientError.configuration }
        generation = UUID(); authorizedTonightSession = nil; enrollment = nil; enrollmentSessionID = nil; self.householdID = nil; subject = nil; memberID = nil; childAdoptionBinding = nil
        selectedGrantID = grantID; selectedShopID = nil; helperAccess = nil
        let start = generation
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        enrollmentSessionID = access.providerSessionID
        // A restored session must present its saved device to the server, including after revocation.
        let record = try deviceVault.read().flatMap { try? JSONDecoder().decode(StoredEnrollment.self, from: Data($0.utf8)) }
        guard record?.childBinding == nil, record?.childMemberID == nil else { throw ClientError.accessEnded }
        if let record, record.householdID == householdID, record.subject == access.identity.subject, record.matchesSession(access) {
            enrollmentSessionID = access.providerSessionID ?? record.sessionID
            enrollment = record.device; self.householdID = householdID; subject = access.identity.subject
            selectedGrantID = grantID ?? record.grantID
            selectedShopID = selectedGrantID == nil ? record.shopID : nil
            return try await bootstrap()
        }
        let device: DeviceEnrollment = try await transport.json(request(base: configuration.baseURL,
            path: "v1/households/\(householdID)/devices", method: "POST", token: access.accessToken, body: Data("{}".utf8)))
        guard generation == start else { throw ClientError.cancelled }
        let stored = StoredEnrollment(householdID: householdID, subject: access.identity.subject, device: device, grantID: selectedGrantID, shopID: selectedShopID, sessionID: enrollmentSessionID)
        try deviceVault.write(String(decoding: encoded(stored), as: UTF8.self))
        enrollment = device; self.householdID = householdID; subject = access.identity.subject
        return try await bootstrap()
    }
    /// Nonsecret identity of the server-verified adult enrollment. Reopening the
    /// same Keychain enrollment retains it; a replacement enrollment gets a new ID.
    public func privateShoppingDeviceID(bootstrap: HouseholdBootstrap) throws -> String {
        guard let enrollment, bootstrap.enrolled, bootstrap.grantId == nil, selectedGrantID == nil,
              ["shopper", "organizer"].contains(bootstrap.role),
              bootstrap.household.id == householdID, bootstrap.memberId == memberID else { throw ClientError.accessEnded }
        return enrollment.deviceId
    }

    /// Nonsecret enrollment identity for an explicit own-request review lease.
    public func requestReviewDeviceID(bootstrap: HouseholdBootstrap) throws -> String {
        guard let enrollment, bootstrap.enrolled, bootstrap.capabilities.contains("own_requests"),
              bootstrap.household.id == householdID, bootstrap.memberId == memberID,
              bootstrap.grantId == selectedGrantID else { throw ClientError.accessEnded }
        return enrollment.deviceId
    }
    /// Stable across an ordinary shop selection. Enrollment, actor or helper
    /// changes make an earlier household-wide pantry review unusable.
    public func householdPantrySession(for bootstrap: HouseholdBootstrap) throws -> HouseholdPantrySession {
        guard bootstrap.enrolled, bootstrap.grantId == nil, bootstrap.capabilities.contains("household_pantry"),
              bootstrap.household.id == householdID, bootstrap.memberId == memberID else { throw ClientError.accessEnded }
        return try currentHouseholdPantrySession()
    }

    func currentHouseholdPantrySession() throws -> HouseholdPantrySession { try currentHouseholdDeviceSession() }

    func currentHouseholdDeviceSession() throws -> HouseholdDeviceSession {
        guard selectedGrantID == nil, childAdoptionBinding == nil, let subject, !subject.isEmpty,
              let householdID, let memberID, let enrollment,
              let household = UUID(uuidString: householdID), let member = UUID(uuidString: memberID),
              let device = UUID(uuidString: enrollment.deviceId) else { throw ClientError.accessEnded }
        return HouseholdPantrySession(householdID: household, memberID: member, deviceID: device)
    }

    /// The overview can show the household's sole open shop without putting a shop header on requests.
    public func pendingOwnRequest(in operations: [PendingOperation], bootstrap: HouseholdBootstrap) -> PendingOperation? {
        guard let householdID, bootstrap.household.id == householdID, bootstrap.memberId == memberID,
              selectedGrantID == nil, bootstrap.capabilities.contains("own_requests") else { return nil }
        return operations.first { operation in
            operation.householdID == householdID && operation.memberID == bootstrap.memberId &&
                operation.targetsShop(selectedShopID?.uuidString)
        }
    }
    public func matches(_ operation: PendingOperation, memberID: String) -> Bool {
        operation.householdID == householdID && operation.memberID == memberID && operation.deviceID == enrollment?.deviceId
    }
    func verifyReceiptAssistanceScope(_ scope: ReceiptAssistanceScope) throws {
        guard subject == scope.subject, householdID == scope.householdID, memberID == scope.memberID,
              selectedGrantID == nil, childAdoptionBinding == nil,
              selectedShopID == nil || selectedShopID == scope.shopID.flatMap(UUID.init(uuidString:)) else { throw ClientError.accessEnded }
    }

    private func accountRequest(subject: String, path: String, body: Data? = nil) async throws -> URLRequest {
        let start = generation
        guard selectedGrantID == nil, childAdoptionBinding == nil else { throw ClientError.accessEnded }
        let access = try await auth.access()
        guard generation == start, access.identity.subject == subject else { throw ClientError.accessEnded }
        return request(base: configuration.baseURL, path: path, method: body == nil ? "GET" : "POST",
                       token: access.accessToken, body: body)
    }
    public func deletionPreview(subject: String) async throws -> DeletionPreview {
        let req = try await accountRequest(subject: subject, path: "v1/privacy/deletion-preview")
        return try await transport.json(req)
    }
    public func requestDeletion(receipt: DeletionReceipt, households: [HouseholdDisposition]) async throws -> DeletionStatus {
        struct Input: Encodable {
            let clientKey, statusToken: String
            let confirm = true
            let households: [HouseholdDisposition]
        }
        let body = try encoded(Input(clientKey: receipt.id.uuidString.lowercased(), statusToken: receipt.statusToken, households: households))
        let req = try await accountRequest(subject: receipt.subject, path: "v1/privacy/deletions", body: body)
        let status: DeletionStatus = try await transport.json(req)
        return try status.checked(for: receipt)
    }
    public func leaveHousehold(_ intent: HouseholdExitIntent) async throws {
        guard UUID(uuidString: intent.householdID) != nil else { throw ClientError.configuration }
        let req = try await accountRequest(subject: intent.subject, path: "v1/households/\(intent.householdID)/exit", body: intent.bytes)
        struct Receipt: Decodable { let householdId: String; let left, accountDeleted: Bool }
        let receipt: Receipt = try await transport.json(req)
        guard receipt.householdId == intent.householdID, receipt.left, !receipt.accountDeleted else { throw ClientError.invalidResponse }
    }
    public func deletionStatus(_ receipt: DeletionReceipt) async throws -> DeletionStatus {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        var req = request(base: configuration.baseURL, path: "v1/privacy/jobs/\(receipt.id.uuidString.lowercased())", method: "GET")
        req.setValue(receipt.statusToken, forHTTPHeaderField: "X-Deletion-Token")
        let status: DeletionStatus = try await transport.json(req)
        return try status.checked(for: receipt)
    }
    public func workspaces(subject expectedSubject: String? = nil) async throws -> WorkspaceList {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        let start = generation
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        if let expectedSubject, expectedSubject != access.identity.subject { throw ClientError.accessEnded }
        let result: WorkspaceList = try await transport.json(request(base: configuration.baseURL,
            path: "v1/me/workspaces", method: "GET", token: access.accessToken))
        guard generation == start else { throw ClientError.cancelled }
        return result
    }
    public func bootstrap() async throws -> HouseholdBootstrap { try await bootstrap(trackingLease: nil) }
    func bootstrap(trackingLease: SharedTrackingTransportLease?) async throws -> HouseholdBootstrap {
        let start = generation
        var value: HouseholdBootstrap = try await perform("bootstrap", method: "GET", trackingLease: trackingLease)
        guard generation == start else { throw ClientError.cancelled }
        guard value.household.id == householdID, value.enrolled else { throw ClientError.accessEnded }
        if selectedShopID == nil, selectedGrantID == nil, ["helper", "editor"].contains(value.role) {
            guard let grant = value.grantId, UUID(uuidString: grant) != nil else { throw ClientError.accessEnded }
            selectedGrantID = grant
            value = try await perform("bootstrap", method: "GET", trackingLease: trackingLease)
            guard generation == start else { throw ClientError.cancelled }
        }
        if let selectedGrantID {
            guard value.household.id == householdID, value.enrolled, value.grantId == selectedGrantID,
                  let shopID = value.shopId.flatMap(UUID.init(uuidString:)),
                  ["helper", "editor"].contains(value.role),
                  value.capabilities.allSatisfy({ ["helper_view", "helper_propose", "shared_content_safety"].contains($0) }),
                  value.capabilities.contains("helper_view") else { _ = clearLocalScope(); throw ClientError.accessEnded }
            helperAccess = (shopID, value.role == "editor" && value.capabilities.contains("helper_propose"))
        }
        if let selectedShopID {
            guard value.grantId == nil, value.shopId.flatMap(UUID.init(uuidString:)) == selectedShopID else { throw ClientError.accessEnded }
        }
        if let childBinding = childAdoptionBinding {
            let fresh = try await auth.childInvitationAccess()
            guard generation == start else { throw ClientError.cancelled }
            guard fresh.binding == childBinding, value.household.id == householdID, value.memberId == memberID,
                  value.role == "contributor", value.hasOnlyChildRequestCapabilities, value.grantId == nil,
                  value.canSelectShop != true else { throw ClientError.accessEnded }
        }
        memberID = value.memberId
        authorizedTonightSession = value.canBrowseHouseholdTonight ? try currentHouseholdPantrySession() : nil
        if let enrollment, let householdID, let subject {
            let stored = StoredEnrollment(householdID: householdID, subject: subject, device: enrollment, grantID: selectedGrantID, shopID: selectedShopID,
                                          childMemberID: childAdoptionBinding == nil ? nil : memberID, childBinding: childAdoptionBinding, sessionID: enrollmentSessionID)
            try deviceVault.write(String(decoding: encoded(stored), as: UTF8.self))
        }
        return value
    }
    public func replayWindow() async throws -> ReplayWindow { try await perform("replay-windows", method: "POST", body: Data("{}".utf8)) }
    public func ownRequests(cursor: String? = nil) async throws -> OwnRequestsPage {
        if let cursor, UUID(uuidString: cursor) == nil { throw ClientError.configuration }
        let page: OwnRequestsPage = try await perform("requests/mine", method: "GET", query: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        try page.validateReadTime()
        guard page.requests.allSatisfy({ $0.linkedLineId == nil && $0.draftBasketLineId == nil && $0.sameItemOperationId == nil && $0.requestPairs == nil && $0.authorAlias == nil
            && $0.reportedPurchaser == nil && $0.purchaseRecordedBy == nil && $0.canReportAuthorAsPurchaser == nil }) else { throw ClientError.invalidResponse }
        return page
    }
    public func requestPickups(cursor: UUID? = nil) async throws -> RequestPickupPage {
        guard childAdoptionBinding != nil, selectedGrantID == nil, selectedShopID == nil else { throw ClientError.accessEnded }
        let query = cursor.map { [URLQueryItem(name: "cursor", value: $0.uuidString.lowercased())] } ?? []
        let page: RequestPickupPage = try await perform("requests/pickups", method: "GET", query: query)
        if let cursor, page.shops.contains(where: { $0.id == cursor }) { throw ClientError.invalidResponse }
        return page
    }
    @discardableResult func authorizeShopper(shopID: String, capability: String? = nil, trackingLease: SharedTrackingTransportLease? = nil) async throws -> HouseholdBootstrap {
        guard UUID(uuidString: shopID) != nil else { throw ClientError.configuration }
        let projection = try await bootstrap(trackingLease: trackingLease)
        guard projection.role == "shopper", projection.grantId == nil, projection.shopId == shopID,
              capability.map(projection.capabilities.contains) ?? true,
              ["shopper_inbox", "request_preview", "shopper_commands"].allSatisfy(projection.capabilities.contains) else {
            throw ClientError.accessEnded
        }
        return projection
    }
    public func selectableShops(closedAndOwned: Bool, cursor: UUID?) async throws -> HouseholdShopChoices {
        guard selectedGrantID == nil else { throw ClientError.accessEnded }
        var query = [URLQueryItem(name: "scope", value: closedAndOwned ? "owned" : "active")]
        if let cursor { query.append(.init(name: "cursor", value: cursor.uuidString.lowercased())) }
        let page: HouseholdShopChoices = try await perform("shops", method: "GET", query: query)
        guard page.shops.count <= 50, Set(page.shops.map(\.id)).count == page.shops.count,
              page.nextCursor == nil || (page.nextCursor != cursor && page.nextCursor == page.shops.last?.id) else { throw ClientError.invalidResponse }
        return page
    }
    public func selectShop(_ id: UUID?) async throws -> HouseholdBootstrap {
        guard selectedGrantID == nil, childAdoptionBinding == nil, enrollment != nil else { throw ClientError.accessEnded }
        generation = UUID()
        selectedShopID = id
        return try await bootstrap()
    }
    public func shopperAssignment(shopID: UUID) async throws -> ShopperAssignment {
        let start = generation
        try await authorizeAdmin()
        guard start == generation else { throw ClientError.cancelled }
        let assignment: ShopperAssignment = try await perform("shops/\(shopID.uuidString.lowercased())/shopper-assignment", method: "GET")
        guard assignment.shopId == shopID, assignment.shopRevision > 0, assignment.authorityEpoch > 0,
              assignment.adults.contains(where: { $0.id == assignment.shopperId }) else { throw ClientError.invalidResponse }
        return assignment
    }
    /// Restore only a previously validated child credential. Missing or mismatched records never fall back to device registration.
    public func resumeChildEnrollment(expectedAccess: ChildInvitationAccess) async throws -> HouseholdBootstrap {
        try expectedAccess.validate()
        guard let saved = try deviceVault.read() else { throw ClientError.sessionNeeded }
        guard let record = try? JSONDecoder().decode(StoredEnrollment.self, from: Data(saved.utf8)),
              record.childBinding == expectedAccess.binding, record.subject == expectedAccess.subject,
              let childMemberID = record.childMemberID, GuardianValidation.ids([childMemberID]),
              record.grantID == nil, record.shopID == nil else { throw ClientError.accessEnded }
        let receipt = ChildEnrollmentReceipt(householdId: record.householdID, memberId: childMemberID, role: "contributor",
                                             deviceId: record.device.deviceId, deviceToken: record.device.deviceToken)
        return try await adoptChildEnrollment(receipt: receipt, expectedAccess: expectedAccess)
    }

    /// Adopt only the service credential returned by child finish, in a separate child service/device vault.
    /// The candidate remains private until the live session and server own-request bootstrap both validate.
    public func adoptChildEnrollment(receipt: ChildEnrollmentReceipt, expectedAccess: ChildInvitationAccess) async throws -> HouseholdBootstrap {
        try receipt.validate(householdID: receipt.householdId); try expectedAccess.validate()
        guard GuardianSecret.isCanonical(receipt.deviceToken) else { throw ClientError.invalidResponse }
        let empty = enrollment == nil && householdID == nil && subject == nil && memberID == nil && selectedGrantID == nil && selectedShopID == nil
        let sameChild = childAdoptionBinding == expectedAccess.binding && householdID == receipt.householdId && subject == expectedAccess.subject &&
            memberID == receipt.memberId && enrollment?.deviceId == receipt.deviceId && enrollment?.deviceToken == receipt.deviceToken &&
            selectedGrantID == nil && selectedShopID == nil
        guard empty || sameChild else { throw ClientError.accessEnded }
        let start = generation; let saved = try deviceVault.read()
        if let saved {
            guard let record = try? JSONDecoder().decode(StoredEnrollment.self, from: Data(saved.utf8)),
                  record.householdID == receipt.householdId, record.subject == expectedAccess.subject,
                  record.device.deviceId == receipt.deviceId, record.device.deviceToken == receipt.deviceToken,
                  record.grantID == nil, record.shopID == nil else { throw ClientError.accessEnded }
        }
        let current = try await auth.childInvitationAccess()
        guard start == generation else { throw ClientError.cancelled }
        guard current.binding == expectedAccess.binding else { throw ClientError.accessEnded }
        var req = request(base: configuration.baseURL, path: "v1/households/\(receipt.householdId)/bootstrap",
                          method: "GET", token: current.accessToken)
        req.setValue("1", forHTTPHeaderField: "X-Shared-Content-Safety")
        req.setValue("USD,MXN", forHTTPHeaderField: "X-Grocery-Currencies")
        req.setValue(receipt.deviceToken, forHTTPHeaderField: "X-Device-Token")
        req.setValue(receipt.householdId, forHTTPHeaderField: "X-Household-ID")
        let value: HouseholdBootstrap = try await transport.json(req)
        guard start == generation else { throw ClientError.cancelled }
        let fresh = try await auth.childInvitationAccess()
        guard start == generation else { throw ClientError.cancelled }
        guard fresh.binding == expectedAccess.binding else { throw ClientError.accessEnded }
        guard value.enrolled, value.household.id == receipt.householdId, value.memberId == receipt.memberId,
              value.role == "contributor", value.grantId == nil, value.hasOnlyChildRequestCapabilities,
              value.canSelectShop != true,
              value.shopId.map({ UUID(uuidString: $0) != nil }) ?? true else { throw ClientError.invalidResponse }
        guard try deviceVault.read() == saved else { throw ClientError.cancelled }
        let device = DeviceEnrollment(deviceId: receipt.deviceId, deviceToken: receipt.deviceToken)
        let stored = StoredEnrollment(householdID: receipt.householdId, subject: fresh.subject, device: device, grantID: nil, shopID: nil,
                                      childMemberID: receipt.memberId, childBinding: fresh.binding, sessionID: fresh.sessionID)
        try deviceVault.write(String(decoding: encoded(stored), as: UTF8.self))
        enrollment = device; householdID = receipt.householdId; subject = fresh.subject; memberID = receipt.memberId
        enrollmentSessionID = fresh.sessionID
        childAdoptionBinding = fresh.binding
        return value
    }

    // Guardian actions retain their reviewed actor/device scope. The service additionally enforces the exact live provider session.
    func guardianContext() throws -> GuardianActorBinding {
        guard selectedGrantID == nil, let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return .init(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId)
    }
    func guardianAuthorize(binding: GuardianActorBinding) async throws {
        let start = generation
        guard binding == (try guardianContext()) else { throw ClientError.accessEnded }
        let access = try await auth.access()
        guard start == generation, binding == (try guardianContext()) else { throw ClientError.cancelled }
        guard access.identity.subject == binding.subject else { await clearScope(); throw ClientError.accessEnded }
    }
    func guardianRequest<T: Decodable & Sendable>(binding: GuardianActorBinding? = nil, path: String,
                                                 method: String = "GET", body: Data? = nil, query: [URLQueryItem] = []) async throws -> T {
        let start = generation; let actor = try guardianContext()
        if let binding, binding != actor { throw ClientError.accessEnded }
        try await guardianAuthorize(binding: actor)
        guard start == generation else { throw ClientError.cancelled }
        let value: T = try await perform(path, method: method, body: body, query: query)
        guard start == generation, actor == (try guardianContext()) else { throw ClientError.cancelled }
        try await guardianAuthorize(binding: actor)
        guard start == generation else { throw ClientError.cancelled }
        return value
    }

    func measurementRequest<T: Decodable & Sendable>(path: String, method: String = "GET", body: Data? = nil) async throws -> T {
        guard selectedGrantID == nil else { throw ClientError.accessEnded }
        return try await perform(path, method: method, body: body)
    }

    func sharedDemandContext(shopID: UUID) throws -> SharedDemandContext {
        guard selectedGrantID == nil, selectedShopID == nil || selectedShopID == shopID,
              let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return SharedDemandContext(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId)
    }

    func storeQuoteContext(shopID: UUID) throws -> StoreQuoteContext {
        guard selectedGrantID == nil, selectedShopID == nil || selectedShopID == shopID,
              let subject, let householdID, let memberID, let enrollment else {
            throw ClientError.accessEnded
        }
        return StoreQuoteContext(subject: subject, householdID: householdID,
                                 memberID: memberID, deviceID: enrollment.deviceId)
    }

    func storeQuoteRequest<T: Decodable & Sendable>(shopID: UUID, suffix: String = "", method: String = "GET",
                                                   body: Data? = nil, cursor: UUID? = nil) async throws -> T {
        _ = try storeQuoteContext(shopID: shopID)
        let query = cursor.map { [URLQueryItem(name: "cursor", value: $0.uuidString.lowercased())] } ?? []
        return try await perform("shops/\(shopID.uuidString.lowercased())/store-quotes" + suffix,
                                 method: method, body: body, query: query,
                                 reportingShopID: shopID.uuidString.lowercased())
    }

    public func mealPlan(shopID: UUID, currentWeek: Bool = false) async throws -> SharedMealPlan {
        let plan: SharedMealPlan = try await perform("shops/\(shopID.uuidString.lowercased())/meal-plan", method: "GET",
            query: currentWeek ? [.init(name: "view", value: "week")] : [])
        guard plan.shopId == shopID, plan.meals.count <= 100, plan.proposals.count <= 100 else { throw ClientError.invalidResponse }
        return plan
    }
    public func sharedMealIdeas(shopID: UUID) async throws -> SharedMealIdeaPage {
        guard selectedGrantID == nil, selectedShopID == nil || selectedShopID == shopID else { throw ClientError.accessEnded }
        let page: SharedMealIdeaPage = try await perform("shops/\(shopID.uuidString.lowercased())/meal-plan/ideas", method: "GET")
        try page.validate()
        guard page.shopId == shopID else { throw ClientError.invalidResponse }
        return page
    }
    public func writeSharedMealIdea(shopID: UUID, request: SharedMealIdeaWrite) async throws -> SharedMealIdeaReceipt {
        guard selectedGrantID == nil, selectedShopID == nil || selectedShopID == shopID,
              ["save","approve"].contains(request.action) else { throw ClientError.accessEnded }
        try request.draft.validate()
        let start = generation
        let page = try await sharedMealIdeas(shopID: shopID)
        guard generation == start, page.authorityEpoch == request.authorityEpoch, page.grantRevision == request.grantRevision else { throw ClientError.accessEnded }
        let receipt: SharedMealIdeaReceipt = try await perform("shops/\(shopID.uuidString.lowercased())/meal-plan/ideas", method: "POST", body: encoded(request))
        guard receipt.saved, receipt.ideaId == request.ideaId, receipt.revision == (request.baseRevision ?? 0) + 1,
              receipt.state == (request.action == "approve" ? "approved" : "draft") else { throw ClientError.invalidResponse }
        return receipt
    }
    public func sharedMealChanges(shopID: UUID) async throws -> SharedMealChangePage {
        let page: SharedMealChangePage = try await perform("shops/\(shopID.uuidString.lowercased())/meal-plan/changes", method: "GET")
        try page.validate()
        guard page.shopId == shopID else { throw ClientError.invalidResponse }
        return page
    }
    public func prepareSharedMealChange(page: SharedMealChangePage, occurrenceID: UUID, meal: SharedMeal, reason: String, evidence: SharedMealPreferenceEvidence? = nil, invitationID: UUID? = nil) async throws -> SharedMealChangeIntent {
        let start = generation
        let live = try await sharedMealChanges(shopID: page.shopId)
        guard start == generation, !live.shopper, live.shopRevision == page.shopRevision, live.authorityEpoch == page.authorityEpoch,
              live.grantRevision == page.grantRevision, live.preferenceRevision == page.preferenceRevision, let original = page.meals.first(where: { $0.id == occurrenceID }),
              live.meals.contains(original), meal.day == original.meal.day, meal != original.meal,
              let subject, let householdID, let memberID, let enrollment else { throw ClientError.configuration }
        var request = SharedMealChangeRequest(occurrenceId: occurrenceID, baseMealRevision: original.revision, shopRevision: page.shopRevision,
            authorityEpoch: page.authorityEpoch, grantRevision: page.grantRevision, meal: meal, reason: reason)
        request.invitationId = invitationID
        request.preferenceReview = page.preferenceRevision.map { .init(revision: $0, evidence: evidence) }
        return try SharedMealChangeIntent(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId, shopID: page.shopId, request: request)
    }
    public func prepareNewSharedMealChange(shopID: UUID, idea: SharedMealIdeaPage.Idea, day: String?) async throws -> SharedMealChangeIntent {
        let start = generation
        let ideas = try await sharedMealIdeas(shopID: shopID)
        guard start == generation, ideas.ideas.contains(idea), idea.state == "approved", idea.preview.requiresPreferenceReview != true, idea.preview.canApprove,
              idea.actorId.uuidString.lowercased() == memberID?.lowercased() else { throw ClientError.configuration }
        let page = try await sharedMealChanges(shopID: shopID)
        guard start == generation, page.shopRevision == ideas.shopRevision, page.authorityEpoch == ideas.authorityEpoch,
              page.grantRevision == ideas.grantRevision, let subject, let householdID, let memberID, let enrollment else { throw ClientError.cancelled }
        let request = SharedMealChangeRequest(occurrenceId: UUID(), baseMealRevision: nil, shopRevision: page.shopRevision,
            authorityEpoch: page.authorityEpoch, grantRevision: page.grantRevision, meal: try idea.draft.proposedMeal(day: day),
            reason: idea.draft.title, approvedIdeaId: idea.id, approvedIdeaRevision: idea.revision)
        return try SharedMealChangeIntent(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId, shopID: shopID, request: request)
    }
    public func authorizeSharedMealChange(_ intent: SharedMealChangeIntent) async throws {
        try intent.validate()
        let start = generation
        let page = try await sharedMealChanges(shopID: intent.shopID)
        guard start == generation, !page.shopper || intent.request.baseMealRevision == nil else { throw ClientError.cancelled }
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
    }
    public func executeSharedMealChange(_ intent: SharedMealChangeIntent) async throws {
        try await authorizeSharedMealChange(intent)
        let receipt: SharedMealChangeReceipt = try await perform("shops/\(intent.shopID.uuidString.lowercased())/meal-plan/changes", method: "POST", body: intent.bytes)
        guard receipt.saved, receipt.proposalId == intent.id else { throw ClientError.invalidResponse }
    }
    public func dismissSharedMealChange(_ proposal: SharedMealChangePage.Proposal, page: SharedMealChangePage) async throws {
        let fields: [String: JSONValue] = ["proposalId": .string(proposal.id.uuidString.lowercased()), "shopRevision": .integer(page.shopRevision),
            "authorityEpoch": .integer(page.authorityEpoch), "grantRevision": .integer(page.grantRevision)]
        let receipt: SharedMealChangeReceipt = try await perform("shops/\(page.shopId.uuidString.lowercased())/meal-plan/changes/dismissals", method: "POST", body: encoded(fields))
        guard receipt.saved, receipt.proposalId == proposal.id else { throw ClientError.invalidResponse }
    }
    public func changeMealPlanner(_ plannerID: UUID?, plan: SharedMealPlan) async throws {
        let fields: [String: JSONValue] = ["plannerId": plannerID.map { .string($0.uuidString.lowercased()) } ?? .null,
            "grantRevision": .integer(plan.grantRevision), "authorityEpoch": .integer(plan.authorityEpoch)]
        let status: MealPlanReceipt = try await perform("shops/\(plan.shopId.uuidString.lowercased())/meal-plan/planner", method: "PUT", body: encoded(fields))
        guard status.saved else { throw ClientError.invalidResponse }
    }
    public func dismissMealMove(_ move: SharedMealPlan.Move, plan: SharedMealPlan) async throws {
        let fields: [String: JSONValue] = ["proposalId": .string(move.id.uuidString.lowercased()),
            "grantRevision": .integer(plan.grantRevision), "authorityEpoch": .integer(plan.authorityEpoch), "shopRevision": .integer(plan.shopRevision)]
        let status: MealPlanReceipt = try await perform("shops/\(plan.shopId.uuidString.lowercased())/meal-plan/dismissals", method: "POST", body: encoded(fields))
        guard status.saved else { throw ClientError.invalidResponse }
    }
    public func proposeMealMove(id: UUID, occurrenceID: UUID, day: String, plan: SharedMealPlan) async throws {
        let fields: [String: JSONValue] = ["proposalId": .string(id.uuidString.lowercased()), "occurrenceId": .string(occurrenceID.uuidString.lowercased()),
            "day": .string(day), "grantRevision": .integer(plan.grantRevision), "authorityEpoch": .integer(plan.authorityEpoch), "shopRevision": .integer(plan.shopRevision)]
        let status: MealPlanReceipt = try await perform("shops/\(plan.shopId.uuidString.lowercased())/meal-plan/proposals", method: "POST", body: encoded(fields))
        guard status.saved else { throw ClientError.invalidResponse }
    }
    public func shopperDevice(for projection: HouseholdBootstrap) throws -> HouseholdDeviceSession {
        guard projection.enrolled, projection.grantId == nil, projection.role == "shopper",
              projection.household.id == householdID, projection.memberId == memberID,
              projection.capabilities.contains("shopper_commands") else { throw ClientError.accessEnded }
        return try currentHouseholdDeviceSession()
    }

    public func shopperShop(shopID: String) async throws -> ShopperShop {
        let start = generation
        try await authorizeShopper(shopID: shopID)
        guard start == generation else { throw ClientError.cancelled }
        let result: ShopperShop = try await perform("shops/\(shopID)", method: "GET")
        guard start == generation else { throw ClientError.cancelled }
        guard result.nextCursor == nil, UUID(uuidString: result.shopId) == UUID(uuidString: shopID) else { throw ClientError.invalidResponse }
        return result
    }
    public func confirmedOrder(shopID: UUID) async throws -> SharedConfirmedOrder {
        let start = generation
        let id = shopID.uuidString.lowercased()
        try await authorizeShopper(shopID: id, capability: "confirmed_order")
        guard start == generation else { throw ClientError.cancelled }
        let page: SharedConfirmedOrder = try await perform("shops/\(id)/confirmed-order", method: "GET")
        guard start == generation else { throw ClientError.cancelled }
        try page.validate(shopID: shopID)
        return page
    }
    public func deliveryEvidence(shopID: String) async throws -> SharedDeliveryPage {
        let start = generation
        try await authorizeShopper(shopID: shopID)
        var record: SharedDeliveryPage?
        var seen = Set<UUID>()
        repeat {
            guard start == generation else { throw ClientError.cancelled }
            let page: SharedDeliveryPage = try await perform("shops/\(shopID)/delivery-evidence", method: "GET",
                query: record?.nextCursor.map { [.init(name: "cursor", value: $0.uuidString.lowercased())] } ?? [])
            guard page.shopId == UUID(uuidString: shopID), page.sources.count <= 50, page.placedRevision > 0,
                  page.authorityEpoch > 0, page.shopRevision >= page.placedRevision, page.supplyRevision >= 0, (page.recoveryRevision ?? 0) >= 0,
                  Set(page.lines.map(\.id)).count == page.lines.count,
                  page.lines.allSatisfy({ ($0.packs.map((1...10_000).contains) ?? true) && ($0.currentOrderedPacks.map((0...10_000).contains) ?? true) }),
                  page.sources.allSatisfy({ seen.insert($0.id).inserted }),
                  page.nextCursor == nil || (page.sources.count == 50 && page.nextCursor == page.sources.last?.id) else { throw ClientError.invalidResponse }
            try page.sources.forEach { try $0.validate() }
            if record != nil {
                guard page.supplyRevision == record?.supplyRevision, page.recoveryRevision == record?.recoveryRevision, page.shopRevision == record?.shopRevision,
                      page.authorityEpoch == record?.authorityEpoch, page.placedRevision == record?.placedRevision else {
                    throw ClientError.service(status: 409, code: "stale_supply", correlationID: nil, retryAfter: nil)
                }
                guard page.lines.isEmpty, page.meals?.isEmpty != false, page.reservationsAvailable == record?.reservationsAvailable else { throw ClientError.invalidResponse }
                record?.sources.append(contentsOf: page.sources)
                record?.nextCursor = page.nextCursor
            } else { record = page }
        } while record?.nextCursor != nil
        guard let record else { throw ClientError.invalidResponse }
        let meals = record.meals ?? []
        guard Set(meals.map(\.id)).count == meals.count else { throw ClientError.invalidResponse }
        var targets = Set<SharedDeliveryPage.IngredientMatch>()
        for occurrence in meals {
            guard (1...record.placedRevision).contains(occurrence.revision) else { throw ClientError.invalidResponse }
            for ingredient in occurrence.meal.planning?.ingredients ?? [] {
                guard targets.insert(.init(occurrence: occurrence, ingredient: ingredient)).inserted else { throw ClientError.invalidResponse }
            }
        }
        for source in record.sources {
            let matches = source.matches ?? []
            guard Set(matches).count == matches.count, targets.isSuperset(of: matches) else { throw ClientError.invalidResponse }
        }
        try record.validateReservations()
        return record
    }
    public func deliveryCoverage(reviewed page: SharedDeliveryPage) async throws -> SharedDeliveryCoverage {
        guard page.coverageAvailable == true else { throw ClientError.configuration }
        let id = page.shopId.uuidString.lowercased(), start = generation
        try await authorizeShopper(shopID: id)
        guard start == generation else { throw ClientError.cancelled }
        let result: SharedDeliveryCoverage = try await perform("shops/\(id)/delivery-evidence/coverage", method: "GET")
        guard start == generation else { throw ClientError.cancelled }
        try result.validate(reviewed: page)
        return result
    }
    public func cookCopies(occurrence: SharedMealOccurrence, reviewed page: SharedDeliveryPage) async throws -> [SharedCookCopy] {
        guard page.nextCursor == nil, page.meals?.contains(occurrence) == true else { throw ClientError.configuration }
        let shopID = page.shopId.uuidString.lowercased(), start = generation
        try await authorizeShopper(shopID: shopID, capability: "cook_copies")
        var copies = [SharedCookCopy]()
        var seen = Set<UUID>()
        var cursor: UUID?
        repeat {
            guard start == generation else { throw ClientError.cancelled }
            var query = [URLQueryItem(name: "occurrenceId", value: occurrence.id.uuidString.lowercased())]
            if let cursor { query.append(.init(name: "cursor", value: cursor.uuidString.lowercased())) }
            let result: SharedCookCopyPage = try await perform("shops/\(shopID)/cook-copies", method: "GET", query: query)
            guard result.copies.count <= 20, cursor == nil || !result.copies.isEmpty,
                  result.nextCursor == nil || (result.copies.count == 20 && result.nextCursor == result.copies.last?.id) else {
                throw ClientError.invalidResponse
            }
            for copy in result.copies {
                try copy.validate(occurrence: occurrence, reviewed: page)
                guard seen.insert(copy.id).inserted, copies.last.map({ copy.version < $0.version }) ?? true else {
                    throw ClientError.invalidResponse
                }
                copies.append(copy)
            }
            cursor = result.nextCursor
        } while cursor != nil
        return copies
    }
    public func cookCopyBaseline(recipient: String, occurrence: SharedMealOccurrence, reviewed page: SharedDeliveryPage) async throws -> SharedCookCopyBaseline? {
        guard page.nextCursor == nil, page.meals?.contains(occurrence) == true else { throw ClientError.configuration }
        let label = try SharedCookCopyEdit.recipientLabel(recipient)
        let shopID = page.shopId.uuidString.lowercased(), start = generation
        try await authorizeShopper(shopID: shopID, capability: "cook_copies")
        guard start == generation else { throw ClientError.cancelled }
        let body = ["occurrenceId": occurrence.id.uuidString.lowercased(), "recipient": label]
        let result: SharedCookCopyBaselineResult = try await perform("shops/\(shopID)/cook-copies/baseline", method: "POST", body: encoded(body))
        guard let baseline = result.baseline else { return nil }
        try baseline.copy.validate(occurrence: occurrence, reviewed: page)
        guard baseline.send.copyId == baseline.copy.id, baseline.send.sendId != baseline.copy.id,
              baseline.send.recipient.utf8.elementsEqual(label.utf8), validHelperTimestamp(baseline.send.sentAt) else {
            throw ClientError.invalidResponse
        }
        return baseline
    }
    public func cookCorrection(copy: SharedCookCopy, baseline: SharedCookCopyBaseline, recipient: String,
                               destinationConfirmed: Bool, occurrence: SharedMealOccurrence,
                               reviewed page: SharedDeliveryPage) async throws -> SharedCookCorrectionReview {
        let label = try SharedCookCopyEdit.recipientLabel(recipient)
        guard destinationConfirmed, page.nextCursor == nil, page.meals?.contains(occurrence) == true,
              baseline.send.recipient.utf8.elementsEqual(label.utf8), baseline.send.copyId == baseline.copy.id else { throw ClientError.configuration }
        try copy.validate(occurrence: occurrence, reviewed: page)
        try baseline.copy.validate(occurrence: occurrence, reviewed: page)
        let start = generation, shopID = page.shopId.uuidString.lowercased()
        try await authorizeShopper(shopID: shopID, capability: "cook_corrections")
        guard start == generation else { throw ClientError.cancelled }
        let fields: [String: JSONValue] = ["occurrenceId": .string(occurrence.id.uuidString.lowercased()),
            "copyId": .string(copy.id.uuidString.lowercased()), "previousCopyId": .string(baseline.copy.id.uuidString.lowercased()),
            "previousSendId": .string(baseline.send.sendId.uuidString.lowercased()), "recipient": .string(label), "destinationConfirmed": .bool(true)]
        let result: SharedCookCorrectionReview = try await perform("shops/\(shopID)/cook-copies/correction", method: "POST", body: encoded(fields))
        guard start == generation else { throw ClientError.cancelled }
        guard result.copyId == copy.id, result.previousCopyId == baseline.copy.id, result.previousSendId == baseline.send.sendId,
              result.recipient.utf8.elementsEqual(label.utf8) else { throw ClientError.invalidResponse }
        return result
    }

    public func shopperFinancialEvidence(shopID: String) async throws -> [ShopperFinancialEntry] {
        try await shopperFinancialRecord(shopID: shopID).entries
    }
    public func shopperFinancialRecord(shopID: String) async throws -> ShopperFinancialRecord {
        let start = generation
        try await authorizeShopper(shopID: shopID)
        return try await readFinancialRecord(shopID: shopID, generation: start)
    }
    /// The history endpoint independently checks the current adult's budget read authority.
    public func historyFinancialRecord(shopID: String) async throws -> ShopperFinancialRecord {
        guard HistoryValidation.ids([shopID]) else { throw ClientError.configuration }
        let start = generation
        try await historyContext()
        return try await readFinancialRecord(shopID: shopID, generation: start)
    }
    private func readFinancialRecord(shopID: String, generation start: UUID) async throws -> ShopperFinancialRecord {
        var entries: [ShopperFinancialEntry] = []
        var seen = Set<UUID>()
        var version: HistorySourceVersion?
        var currency: String?
        var cursor: UUID?
        repeat {
            guard start == generation else { throw ClientError.cancelled }
            let page: ShopperFinancialPage = try await perform("shops/\(shopID)/financial-evidence", method: "GET",
                query: cursor.map { [.init(name: "cursor", value: $0.uuidString)] } ?? [])
            guard page.shopId == UUID(uuidString: shopID), page.evidenceSource == "shopper_reported",
                  page.entries.count <= 50, entries.count + page.entries.count <= 2000,
                  page.entries.allSatisfy({ ($0.currency == page.currency) && $0.amountMinor >= 0 && seen.insert($0.id).inserted }),
                  page.nextCursor == nil || (page.entries.count == 50 && page.nextCursor == page.entries.last?.id)
            else { throw ClientError.invalidResponse }
            try page.sourceVersion.validate()
            if let version, version != page.sourceVersion { throw ClientError.service(status: 409, code: "source_changed", correlationID: nil, retryAfter: nil) }
            guard currency == nil || currency == page.currency else { throw ClientError.invalidResponse }
            version = page.sourceVersion
            currency = page.currency
            entries += page.entries
            cursor = page.nextCursor
        } while cursor != nil
        guard generation == start, let version, let currency, let id = UUID(uuidString: shopID) else { throw ClientError.cancelled }
        return ShopperFinancialRecord(shopID: id, version: version, currency: currency, entries: entries)
    }
    public func prepareFinancial(_ action: ShopperFinancialAction, reviewed record: ShopperFinancialRecord) async throws -> ShopperFinancialIntent {
        let start = generation
        if case .append(let entry) = action, entry.currency != record.currency { throw ClientError.configuration }
        let scope = try await authorizeShopper(shopID: record.shopID.uuidString.lowercased())
        guard start == generation, let subject, let enrollment else { throw ClientError.cancelled }
        return .init(clientKey: UUID(), subject: subject, householdID: scope.household.id, memberID: scope.memberId,
                     deviceID: enrollment.deviceId, shopID: record.shopID, version: record.version, action: action)
    }
    public func executeFinancial(_ intent: ShopperFinancialIntent) async throws {
        let start = generation
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        let id = intent.shopID.uuidString.lowercased()
        _ = try await authorizeShopper(shopID: id)
        guard start == generation else { throw ClientError.cancelled }
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        // Closing the sole active shop removes it from automatic selection. Keep the
        // reviewed shop selected for its receipt, including a lost-response retry.
        if intent.action == .close && selectedShopID == nil { selectedShopID = intent.shopID }
        let receipt: ShopperFinancialReceipt = try await perform("shops/\(id)/" + intent.endpoint, method: "POST", body: encoded(intent.body))
        guard start == generation else { throw ClientError.cancelled }
        try receipt.validate(intent)
    }
    public func shopperInbox(shopID: String, cursor: String? = nil) async throws -> OwnRequestsPage {
        if let cursor, UUID(uuidString: cursor) == nil { throw ClientError.configuration }
        let start = generation
        try await authorizeShopper(shopID: shopID)
        guard start == generation else { throw ClientError.cancelled }
        let page: OwnRequestsPage = try await perform("shops/\(shopID)/inbox", method: "GET", query: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        try page.validateReadTime()
        return page
    }
    public func deferredRequests(shopID: String, after cursor: UUID? = nil) async throws -> DeferredRequestsPage {
        guard let destination = UUID(uuidString: shopID) else { throw ClientError.configuration }
        let start = generation
        try await authorizeShopper(shopID: shopID, capability: "deferred_requests")
        guard start == generation else { throw ClientError.cancelled }
        let page: DeferredRequestsPage = try await perform("shops/\(shopID)/deferred-requests", method: "GET",
            query: cursor.map { [.init(name: "cursor", value: $0.uuidString.lowercased())] } ?? [])
        guard start == generation else { throw ClientError.cancelled }
        try page.validate(destination: destination)
        return page
    }
    public func shopperPreview(shopID: String, requestID: String, base: CommandBase, decision: ShopperDecision) async throws -> ShopperPreview {
        guard UUID(uuidString: requestID) != nil, base.shopRevision > 0, base.authorityEpoch > 0,
              (base.requestRevision ?? 0) > 0 else { throw ClientError.configuration }
        struct Input: Encodable { let requestId: String; let base: CommandBase; let decision: ShopperDecision }
        let start = generation
        let capability: String?
        switch decision {
        case .sameItem, .undoSameItem: capability = "request_same_item"
        case .reviewRequestPair, .undoRequestPair: capability = "request_pair_review"
        default: capability = nil
        }
        try await authorizeShopper(shopID: shopID, capability: capability)
        guard start == generation else { throw ClientError.cancelled }
        let result: ShopperPreview = try await perform("shops/\(shopID)/previews", method: "POST", body: encoded(Input(requestId: requestID, base: base, decision: decision)))
        try demandRequire(result.before.currency == result.after.currency && GroceryWireCurrency.supports(result.before.currency))
        return result
    }
    public func executeShopper(_ operation: PendingOperation) async throws -> ShopperReceipt {
        if operation.sharedRequestUndoBinding != nil { return try await executeRequestAcceptanceUndo(operation) }
        if operation.sharedTrackingBinding != nil { return try await executeSharedTracking(operation) }
        let start = generation
        guard let enrollment, operation.householdID == householdID, operation.deviceID == enrollment.deviceId else { throw ClientError.accessEnded }
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: operation.bytes)
        guard envelope.body["trackingReview"] == nil && envelope.body["operationUndoReview"] == nil && envelope.kind != "request.undoAcceptance" else { throw ClientError.configuration }
        if envelope.body["demandReview"] != nil {
            guard let binding = operation.sharedDemandBinding, let shopID = UUID(uuidString: envelope.shopId),
                  try sharedDemandContext(shopID: shopID) == binding.context else { throw ClientError.accessEnded }
            _ = try binding.validate(operation)
        } else if operation.sharedDemandBinding != nil { throw ClientError.configuration }
        let confirming = envelope.kind == "request.confirmPurchase"
        let capability: String?
        switch envelope.kind {
        case "request.carry": capability = "deferred_requests"
        case "request.confirmPurchase": capability = "request_purchase_confirmation"
        case "request.apply", "request.clarify": capability = nil
        default: throw ClientError.configuration
        }
        guard envelope.clientKey == operation.clientKey else { throw ClientError.configuration }
        let scope = try await authorizeShopper(shopID: envelope.shopId, capability: capability)
        if confirming, envelope.body["reportedPurchaser"] != nil, !scope.capabilities.contains("request_purchase_attribution") {
            throw ClientError.accessEnded
        }
        guard start == generation else { throw ClientError.cancelled }
        guard operation.memberID == memberID else { throw ClientError.accessEnded }
        let receipt: ShopperReceipt = try await perform("commands", method: "POST", body: operation.bytes)
        if confirming {
            guard let revision = envelope.base.requestRevision, revision > 0, revision < Int.max,
                  UUID(uuidString: receipt.operationId) != nil, receipt.kind == envelope.kind,
                  receipt.shopId == envelope.shopId, receipt.shopRevision == envelope.base.shopRevision,
                  receipt.authorityEpoch == envelope.base.authorityEpoch, receipt.disposition == "recorded",
                  receipt.requestRevision == revision + 1, let request = receipt.requestId,
                  envelope.body["requestId"] == .string(request), let outcome = receipt.purchaseOutcome,
                  ["bought", "notBought", "unknown"].contains(outcome), envelope.body["outcome"] == .string(outcome)
            else { throw ClientError.invalidResponse }
        }
        if envelope.kind == "request.carry" {
            guard let operationID = UUID(uuidString: receipt.operationId),
                  receipt.requestId.flatMap(UUID.init(uuidString:)) == operationID,
                  receipt.kind == envelope.kind, receipt.shopId == envelope.shopId,
                  receipt.shopRevision == envelope.base.shopRevision, receipt.authorityEpoch == envelope.base.authorityEpoch,
                  receipt.disposition == "recorded", receipt.requestRevision == 1,
                  let source = receipt.sourceRequestId, envelope.body["requestId"] == .string(source)
            else { throw ClientError.invalidResponse }
        }
        if let binding = operation.sharedDemandBinding { try binding.validateReceipt(receipt, envelope: envelope) }
        return receipt
    }
    /// Shop creation is organizer-only; updates remain restricted to the currently assigned shopper.
    /// A retry retains its original shop ID, replay window, base and exact command bytes.
    public func executeSharedShop(_ operation: PendingOperation) async throws -> ShopperReceipt {
        if operation.sharedRequestUndoBinding != nil { return try await executeRequestAcceptanceUndo(operation) }
        if operation.sharedTrackingBinding != nil { return try await executeSharedTracking(operation) }
        let start = generation
        guard selectedGrantID == nil, let enrollment, operation.householdID == householdID,
              operation.deviceID == enrollment.deviceId else { throw ClientError.accessEnded }
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: operation.bytes)
        guard envelope.body["trackingReview"] == nil && envelope.body["operationUndoReview"] == nil && envelope.kind != "request.undoAcceptance" else { throw ClientError.configuration }
        if envelope.body["demandReview"] != nil {
            guard let binding = operation.sharedDemandBinding, let shopID = UUID(uuidString: envelope.shopId),
                  try sharedDemandContext(shopID: shopID) == binding.context else { throw ClientError.accessEnded }
            _ = try binding.validate(operation)
        } else if operation.sharedDemandBinding != nil { throw ClientError.configuration }
        guard envelope.clientKey == operation.clientKey, UUID(uuidString: envelope.shopId) != nil,
              ["shop.create", "shop.patch", "shop.freeze", "shop.reopen", "shop.transferAuthority",
               "delivery.register", "delivery.arrival", "delivery.usable", "delivery.match", "delivery.reserve",
               "cookCopy.save", "cookCopy.markSent", "pantry.create", "pantry.storeDelivery", "pantry.observe",
               "pantry.select", "pantry.match", "pantry.reserve", "cook.complete", "cook.resolve", "cook.undo", "mealRecovery.apply", "meal.chooseTonight", "amendment.recordResponse"].contains(envelope.kind) else { throw ClientError.configuration }
        if envelope.kind == "shop.create" {
            guard envelope.base.shopRevision == 0, envelope.base.authorityEpoch == 0 else { throw ClientError.configuration }
            try await authorizeAdmin()
        } else if envelope.kind == "shop.transferAuthority" {
            try await authorizeAdmin()
        } else {
            let capability = envelope.kind == "amendment.recordResponse" ? "confirmed_order" : envelope.kind.hasPrefix("pantry.") ? "pantry_lots" : (envelope.kind.hasPrefix("cookCopy.") ? "cook_copies" : nil)
            let live = try await authorizeShopper(shopID: envelope.shopId, capability: capability)
            if envelope.kind == "meal.chooseTonight", !live.canBrowseHouseholdTonight { throw ClientError.accessEnded }
            if envelope.kind.hasPrefix("cook."), !live.capabilities.contains("cook_completion") { throw ClientError.accessEnded }
            if envelope.kind == "cookCopy.save", envelope.body["factIndex"] != nil,
               !live.capabilities.contains("cook_corrections") { throw ClientError.accessEnded }
            if envelope.kind == "mealRecovery.apply" || (envelope.kind == "cookCopy.save" && envelope.body["recoveryRevision"] != nil) {
                guard live.capabilities.contains("meal_recovery") else { throw ClientError.accessEnded }
            }
            // The command transaction distinguishes a saved receipt from a new assisted write.
            // A former seat holder may reconcile the first while the server requires a live seat for the second.
            if envelope.kind == "mealRecovery.apply", case .object(let intent) = envelope.body["intent"], intent["fallback"] != nil,
               !live.capabilities.contains("accepted_fallbacks") { throw ClientError.accessEnded }
            if envelope.kind == "cookCopy.save", envelope.body["pantryRevision"] != nil,
               !live.capabilities.contains("pantry_lots") { throw ClientError.accessEnded }
        }
        guard start == generation else { throw ClientError.cancelled }
        guard operation.memberID == memberID else { throw ClientError.accessEnded }
        let receipt: ShopperReceipt = try await perform("commands", method: "POST", body: operation.bytes, omitSelectedShop: envelope.kind == "shop.create")
        if envelope.kind == "meal.chooseTonight" {
            if case .object(let second) = envelope.body["second"] {
                guard let occurrence = receipt.secondOccurrenceId, second["occurrenceId"] == .string(occurrence.uuidString.lowercased()) else { throw ClientError.invalidResponse }
            } else if receipt.secondOccurrenceId != nil { throw ClientError.invalidResponse }
            guard UUID(uuidString: receipt.operationId) != nil, receipt.shopId == envelope.shopId, receipt.kind == envelope.kind,
                  receipt.disposition == "meal_chosen", receipt.authorityEpoch == envelope.base.authorityEpoch,
                  envelope.base.shopRevision < Int.max, receipt.shopRevision == envelope.base.shopRevision + 1,
                  let occurrence = receipt.occurrenceId, envelope.body["occurrenceId"] == .string(occurrence.uuidString.lowercased())
            else { throw ClientError.invalidResponse }
        }
        if envelope.kind == "amendment.recordResponse" { try receipt.validateAmendment(envelope) }
        if envelope.kind == "mealRecovery.apply" { try receipt.validateRecovery(envelope) }
        if envelope.kind.hasPrefix("cook.") { try receipt.validateCookCompletion(envelope) }
        if envelope.kind.hasPrefix("pantry.") { try receipt.validatePantry(envelope) }
        if envelope.kind.hasPrefix("cookCopy.") { try receipt.validateCookCopy(envelope) }
        if envelope.kind.hasPrefix("delivery.") {
            guard case .integer(let revision) = envelope.body["supplyRevision"], (0..<Int(Int32.max)).contains(revision),
                  let sourceID = receipt.sourceId, receipt.supplyRevision == revision + 1, receipt.disposition == "recorded",
                  receipt.shopId == envelope.shopId, receipt.kind == envelope.kind, receipt.authorityEpoch == envelope.base.authorityEpoch,
                  receipt.shopRevision == envelope.base.shopRevision else { throw ClientError.invalidResponse }
            if envelope.kind == "delivery.reserve", UUID(uuidString: receipt.operationId) == nil { throw ClientError.invalidResponse }
            if envelope.kind == "delivery.register" {
                guard UUID(uuidString: receipt.operationId) == sourceID else { throw ClientError.invalidResponse }
            } else if envelope.body["sourceId"] != .string(sourceID.uuidString.lowercased()) { throw ClientError.invalidResponse }
        }
        if let binding = operation.sharedDemandBinding { try binding.validateReceipt(receipt, envelope: envelope) }
        return receipt
    }
    /// For other native service adapters; returning a token never grants a role.
    public func currentDeviceToken(householdID: String, memberID: String) async throws -> String {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        let start = generation
        guard selectedGrantID == nil, self.householdID == householdID, self.memberID == memberID, let enrollment else { throw ClientError.accessEnded }
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        guard access.identity.subject == subject else { throw ClientError.accessEnded }
        return enrollment.deviceToken
    }
    public func setRequestQueuePermission(_ enabled: Bool) async throws -> HouseholdBootstrap {
        let value: HouseholdBootstrap = try await perform("devices/current/request-queue", method: "PUT", body: encoded(["enabled":enabled]))
        guard value.canSetRequestQueue == true, value.requestQueueEnabled == enabled, (value.requestQueueGrant != nil) == enabled, (value.requestQueueUntil != nil) == enabled else { throw ClientError.invalidResponse }
        return value
    }
    public func prepare(envelope: CommandEnvelope, bootstrap: HouseholdBootstrap, requestQueueGrant: UUID? = nil) throws -> PendingOperation {
        guard let enrollment, let householdID, bootstrap.household.id == householdID,
              bootstrap.memberId == memberID else { throw ClientError.accessEnded }
        return try PendingOperation(envelope: envelope, householdID: householdID, memberID: bootstrap.memberId, deviceID: enrollment.deviceId, requestQueueGrant: requestQueueGrant)
    }
    public func execute(_ operation: PendingOperation) async throws -> OwnReceipt {
        let start = generation
        guard let enrollment, operation.householdID == householdID, operation.deviceID == enrollment.deviceId else { throw ClientError.accessEnded }
        let envelope = try JSONDecoder().decode(CommandEnvelope.self, from: operation.bytes)
        guard envelope.clientKey == operation.clientKey,
              ["request.send", "request.edit", "request.withdraw"].contains(envelope.kind) else { throw ClientError.configuration }
        // Bootstrap revalidates the present member; stored actor/device identity cannot be silently replaced on retry.
        let projection = try await bootstrap()
        guard start == generation else { throw ClientError.cancelled }
        guard projection.memberId == operation.memberID else { throw ClientError.accessEnded }
        // The server may recover an exact committed receipt after a grant ends.
        // It checks the original generation before executing any new intent.
        return try await perform("commands", method: "POST", body: operation.bytes, requestQueueGrant: operation.requestQueueGrant)
    }
    public func previewInvitation(subject: String, token: String, adultAttestation: Bool) async throws -> InvitationOffer {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        guard adultAttestation, InvitationOffer.isCompleteToken(token) else { throw ClientError.configuration }
        let start = generation
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        guard access.identity.subject == subject else { throw ClientError.accessEnded }
        struct Input: Encodable { let token: String; let adultAttestation: Bool }
        let offer: InvitationOffer = try await transport.json(request(base: configuration.baseURL, path: "v1/invites/preview",
            method: "POST", token: access.accessToken, body: encoded(Input(token: token, adultAttestation: true))))
        guard generation == start else { throw ClientError.cancelled }
        guard !offer.householdLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              offer.householdLabel.count <= 80 else { throw ClientError.invalidResponse }
        return offer
    }
    public func executeMembership(_ intent: MembershipIntent) async throws -> MembershipReceipt {
        guard childAdoptionBinding == nil else { throw ClientError.accessEnded }
        let start = generation
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        guard access.identity.subject == intent.subject else { throw ClientError.accessEnded }
        if intent.kind == .create {
            struct Key: Decodable { let clientKey: String }
            guard try JSONDecoder().decode(Key.self, from: intent.bytes).clientKey == intent.id else { throw ClientError.configuration }
        }
        var membershipRequest = request(base: configuration.baseURL,
            path: intent.kind == .create ? "v1/households" : "v1/invites/redeem", method: "POST", token: access.accessToken, body: intent.bytes)
        if intent.kind == .redeem, let language = intent.defaultAliasLanguage, ["en", "es"].contains(language) {
            membershipRequest.setValue(language, forHTTPHeaderField: "Accept-Language")
        }
        let value: MembershipReceipt = try await transport.json(membershipRequest)
        guard generation == start else { throw ClientError.cancelled }
        if intent.kind == .redeem { try intent.validateRedemptionReceipt(value) }
        return value
    }
    private func authorizeAdmin() async throws {
        let value = try await bootstrap()
        guard ["organizer", "shopper"].contains(value.role), value.capabilities.contains("household_admin"), selectedGrantID == nil else { throw ClientError.accessEnded }
    }
    public func members() async throws -> HouseholdMembers {
        let start = generation; try await authorizeAdmin(); guard start == generation else { throw ClientError.cancelled }
        return try await perform("members", method: "GET")
    }
    public func createAdultInvitation(expiresInHours: Int, dinner: InvitationDinnerTarget? = nil) async throws -> IssuedInvitation {
        guard (1...168).contains(expiresInHours) else { throw ClientError.configuration }
        let start = generation; try await authorizeAdmin(); guard start == generation else { throw ClientError.cancelled }
        struct Input: Encodable { let kind = "adult_contributor"; let expiresInHours: Int; let dinner: InvitationDinnerTarget? }
        return try await perform("invites", method: "POST", body: encoded(Input(expiresInHours: expiresInHours, dinner: dinner)))
    }
    public func shopForDinnerInvitation(_ invite: UUID, scope: HouseholdBootstrap) async throws -> UUID {
        let start = generation
        let live = try await bootstrap()
        guard generation == start, live == scope, live.enrolled, live.grantId == nil, live.canSelectShop == true else {
            throw ClientError.accessEnded
        }
        struct Target: Decodable { let inviteId, shopId: UUID; let expiresAt: String }
        // The service resolves the invitation's own shop and rechecks the named planner there.
        // Read only its routing fields until the user has selected that authorized shop.
        let target: Target = try await perform("invites/\(invite.uuidString.lowercased())/dinner", method: "GET", omitSelectedShop: true)
        guard generation == start, target.inviteId == invite, let until = HistoryValidation.date(target.expiresAt),
              until > Date() else { throw ClientError.accessEnded }
        return target.shopId
    }
    public func invitedDinner(_ invite: UUID, scope: HouseholdBootstrap) async throws -> InvitedDinner {
        let start = generation
        let live = try await bootstrap()
        guard generation == start, scope == live, live.enrolled, live.grantId == nil,
              live.capabilities.contains("meal_proposals"), let shop = live.shopId.flatMap(UUID.init(uuidString:))
        else { throw ClientError.accessEnded }
        let value: InvitedDinner = try await perform("invites/\(invite.uuidString.lowercased())/dinner", method: "GET")
        guard generation == start, value.inviteId == invite, value.shopId == shop,
              value.occurrence.revision > 0, let expiry = HistoryValidation.date(value.expiresAt), expiry > Date()
        else { throw ClientError.invalidResponse }
        try value.occurrence.meal.validatePlanning()
        return value
    }
    public func managedInvitations() async throws -> ManagedInvitations {
        let start = generation; try await authorizeAdmin(); guard start == generation else { throw ClientError.cancelled }
        return try await perform("invites", method: "GET")
    }
    public func managedHelperViews() async throws -> ManagedHelperViews {
        let start = generation; let value = try await bootstrap(); guard start == generation else { throw ClientError.cancelled }
        guard selectedGrantID == nil, value.capabilities.contains("household_admin") || value.role == "shopper" else { throw ClientError.accessEnded }
        return try await perform("views", method: "GET")
    }
    public func revoke(_ kind: RevocationKind, targetID: String) async throws -> RevocationReceipt {
        guard UUID(uuidString: targetID) != nil else { throw ClientError.configuration }
        let start = generation; let value = try await bootstrap()
        guard start == generation else { throw ClientError.cancelled }
        guard selectedGrantID == nil, value.capabilities.contains("household_admin") || (kind == .view && value.role == "shopper") else { throw ClientError.accessEnded }
        struct Input: Encodable { let kind: RevocationKind; let targetId: String }
        return try await perform("revocations", method: "POST", body: encoded(Input(kind: kind, targetId: targetID)))
    }
    public func createHelperView(shopID: String, projection: HelperProjection, mode: String, expiresInHours: Int) async throws -> IssuedInvitation {
        guard ["read", "edit"].contains(mode), (1...168).contains(expiresInHours) else { throw ClientError.configuration }
        let start = generation; try await authorizeShopper(shopID: shopID); guard start == generation else { throw ClientError.cancelled }
        struct Input: Encodable { let shopId: String; let mode: String; let expiresInHours: Int; let shopLabel: String; let language: String; let items: [HelperInstruction] }
        return try await perform("views", method: "POST", body: encoded(Input(shopId: shopID, mode: mode, expiresInHours: expiresInHours,
            shopLabel: projection.shopLabel, language: projection.language, items: projection.items)))
    }
    public func currentHelperView(grantID: String) async throws -> HelperView {
        guard UUID(uuidString: grantID) != nil, selectedGrantID == grantID else { throw ClientError.accessEnded }
        let start = generation
        let value: HelperView = try await perform("v1/views/\(grantID)/current", method: "GET", absolutePath: true)
        guard generation == start else { throw ClientError.cancelled }
        guard let helperAccess, value.grantId == grantID, UUID(uuidString: value.shopId) == helperAccess.shopID,
              let expiry = householdTimestamp(value.expiresAt), expiry > Date(),
              ["read", "edit"].contains(value.mode), value.canPropose == (value.mode == "edit"),
              !value.canPropose || helperAccess.canPropose else {
            _ = clearLocalScope()
            throw ClientError.accessEnded
        }
        guard value.revision > 0, validHelperTimestamp(value.asOf) else { throw ClientError.invalidResponse }
        return value
    }
    public func prepareHelperProposal(grantID: String, baseRevision: Int, correction: String) async throws -> HelperProposalIntent {
        let start = generation
        let view = try await currentHelperView(grantID: grantID)
        guard start == generation else { throw ClientError.cancelled }
        guard view.canPropose, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        guard view.revision == baseRevision else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
        return try .init(householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId,
                         grantID: grantID, baseRevision: baseRevision, correction: correction)
    }
    public func executeHelperProposal(_ intent: HelperProposalIntent) async throws -> HelperProposalReceipt {
        let start = generation
        guard intent.householdID == householdID, intent.memberID == memberID, intent.deviceID == enrollment?.deviceId,
              intent.grantID == selectedGrantID else { throw ClientError.accessEnded }
        guard let baseRevision = intent.reviewedRevision else { throw ClientError.configuration }
        let view = try await currentHelperView(grantID: intent.grantID)
        guard start == generation else { throw ClientError.cancelled }
        guard view.canPropose else { throw ClientError.accessEnded }
        let receipt: HelperProposalReceipt = try await perform("v1/views/\(intent.grantID)/proposals", method: "POST", body: intent.bytes, absolutePath: true)
        guard receipt.grantId == intent.grantID, receipt.baseRevision == baseRevision, receipt.status == "pending",
              UUID(uuidString: receipt.proposalId) != nil else { throw ClientError.invalidResponse }
        return receipt
    }
    public func managedHelperProjection(grantID: String, shopID: String) async throws -> ManagedHelperProjection {
        guard UUID(uuidString: grantID) != nil, selectedGrantID == nil else { throw ClientError.configuration }
        let start = generation; try await authorizeShopper(shopID: shopID)
        guard start == generation else { throw ClientError.cancelled }
        let result: ManagedHelperProjection = try await perform("views/\(grantID)", method: "GET")
        guard result.grantId == grantID, result.shopId == shopID, result.revision > 0,
              ["read", "edit"].contains(result.mode), validHelperTimestamp(result.asOf), validHelperTimestamp(result.expiresAt)
        else { throw ClientError.invalidResponse }
        do { try result.projection.validateReviewed() } catch { throw ClientError.invalidResponse }
        return result
    }
    public func managedHelperProposal(grantID: String, proposalID: String, shopID: String) async throws -> HelperProposal {
        guard UUID(uuidString: proposalID) != nil else { throw ClientError.configuration }
        let start = generation
        _ = try await managedHelperProjection(grantID: grantID, shopID: shopID)
        guard start == generation else { throw ClientError.cancelled }
        let result: HelperProposal = try await perform("views/\(grantID)/proposals/\(proposalID)", method: "GET")
        guard result.proposalId == proposalID, result.grantId == grantID, result.proposalRevision > 0,
              result.baseRevision > 0, validHelperTimestamp(result.createdAt),
              ["pending", "reviewed", "dismissed"].contains(result.status) else { throw ClientError.invalidResponse }
        if result.status == "pending" {
            guard result.resolution == nil else { throw ClientError.invalidResponse }
        } else {
            guard let resolution = result.resolution, UUID(uuidString: resolution.mutationId) != nil,
                  resolution.revision > 0, validHelperTimestamp(resolution.resolvedAt),
                  resolution.decision == (result.status == "reviewed" ? "replaced" : "dismissed") else { throw ClientError.invalidResponse }
        }
        return result
    }
    public func prepareHelperReview(current: ManagedHelperProjection, proposal: HelperProposal? = nil,
                                    decision: HelperReviewDecision, projection: HelperProjection? = nil) async throws -> HelperReviewIntent {
        let start = generation
        let fresh = try await managedHelperProjection(grantID: current.grantId, shopID: current.shopId)
        guard start == generation else { throw ClientError.cancelled }
        guard fresh == current else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
        if let proposal {
            guard proposal.grantId == current.grantId, proposal.status == "pending", proposal.proposalRevision > 0 else { throw ClientError.configuration }
            let freshProposal = try await managedHelperProposal(grantID: current.grantId, proposalID: proposal.proposalId, shopID: current.shopId)
            guard start == generation else { throw ClientError.cancelled }
            guard freshProposal == proposal else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
        }
        guard let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return try HelperReviewIntent(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId,
                                      current: current, proposal: proposal, decision: decision, projection: projection)
    }
    public func executeHelperReview(_ intent: HelperReviewIntent) async throws -> HelperReviewReceipt {
        try intent.validate()
        let start = generation
        guard selectedGrantID == nil, intent.subject == subject, intent.householdID == householdID,
              intent.memberID == memberID, intent.deviceID == enrollment?.deviceId else { throw ClientError.accessEnded }
        // Revalidate live shopper/grant authority, but allow the original base to replay a committed receipt.
        _ = try await managedHelperProjection(grantID: intent.grantID, shopID: intent.shopID)
        guard start == generation else { throw ClientError.cancelled }
        guard intent.subject == subject, intent.householdID == householdID, intent.memberID == memberID,
              intent.deviceID == enrollment?.deviceId else { throw ClientError.accessEnded }
        let path = intent.proposalID.map { "views/\(intent.grantID)/proposals/\($0)/resolve" } ?? "views/\(intent.grantID)/replacements"
        let receipt: HelperReviewReceipt = try await perform(path, method: "POST", body: intent.bytes)
        try receipt.validate(for: intent)
        return receipt
    }
    /// Replaying the durable mutation returns its original receipt, even after later projection edits.
    /// A proposal status read alone cannot prove that this particular action committed.
    public func reconcileHelperReview(_ intent: HelperReviewIntent) async throws -> HelperReviewReceipt {
        try await executeHelperReview(intent)
    }
    public func helperProposals(grantID: String, cursor: String? = nil) async throws -> HelperProposals {
        guard UUID(uuidString: grantID) != nil, selectedGrantID == nil else { throw ClientError.configuration }
        if let cursor, UUID(uuidString: cursor) == nil { throw ClientError.configuration }
        let page: HelperProposals = try await perform("views/\(grantID)/proposals", method: "GET",
            query: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        guard page.proposals.count <= 100, page.proposals.allSatisfy({ $0.grantId == grantID }),
              page.nextCursor == nil || (page.nextCursor != cursor && page.nextCursor == page.proposals.last?.id)
        else { throw ClientError.invalidResponse }
        return page
    }
    public func guardianConsents() async throws -> GuardianConsents {
        guard selectedGrantID == nil else { throw ClientError.accessEnded }
        return try await perform("guardian/consents", method: "GET")
    }
    public func withdrawConsent(consentID: String) async throws -> ConsentWithdrawalReceipt {
        guard UUID(uuidString: consentID) != nil, selectedGrantID == nil else { throw ClientError.configuration }
        return try await perform("guardian/consents/\(consentID)/revoke", method: "POST", body: Data("{}".utf8))
    }
    public func revokeCurrentDevice() async throws {
        guard let householdID, let enrollment else { return }
        let start = generation
        do {
            let access = try await auth.access()
            guard start == generation else { throw ClientError.cancelled }
            var req = request(base: configuration.baseURL, path: "v1/households/\(householdID)/devices/current",
                              method: "DELETE", token: access.accessToken)
            req.setValue(enrollment.deviceToken, forHTTPHeaderField: "X-Device-Token")
            _ = try await transport.send(req)
            if start == generation { await clearScope() }
        } catch {
            if start == generation { await clearScope() }
            throw error
        }
    }
    // These routes independently verify current budget read scope, shopper-only
    // mutations and paid seats where required.
    // Historical shops need not be the bootstrap's currently active shop.
    private func historyContext() async throws {
        guard selectedGrantID == nil else { throw ClientError.accessEnded }
        let start = generation
        let scope = try await bootstrap()
        guard generation == start else { throw ClientError.cancelled }
        guard selectedGrantID == nil, !["helper", "editor"].contains(scope.role),
              subject != nil, memberID != nil, enrollment != nil else { throw ClientError.accessEnded }
    }
    private func historyRead<T: Decodable & Sendable>(_ path: String, method: String = "GET", body: Data? = nil, query: [URLQueryItem] = []) async throws -> T {
        let start = generation; try await historyContext()
        guard generation == start else { throw ClientError.cancelled }
        return try await perform(path, method: method, body: body, query: query)
    }
    private func historyCursor(_ cursor: String?) throws -> [URLQueryItem] {
        if let cursor { guard HistoryValidation.ids([cursor]) else { throw ClientError.configuration }; return [.init(name: "cursor", value: cursor)] }
        return []
    }
    private func validateHistoryPage(ids: [String], next: String?, cursor: String?, limit: Int) throws {
        guard ids.count <= limit, HistoryValidation.uniqueIDs(ids),
              !ids.contains(where: { id in cursor.map { HistoryValidation.sameID(id, $0) } == true }) else { throw ClientError.invalidResponse }
        if let next {
            guard ids.count == limit, let last = ids.last, HistoryValidation.sameID(next, last),
                  cursor.map({ !HistoryValidation.sameID($0, next) }) ?? true else { throw ClientError.invalidResponse }
        }
    }
    public func historyOwnedShops(cursor: String? = nil) async throws -> HistoryOwnedShopPage {
        let query = try [.init(name: "scope", value: "history-owned")] + historyCursor(cursor)
        let page: HistoryOwnedShopPage = try await historyRead("shops", query: query)
        try validateHistoryPage(ids: page.shops.map(\.shopId), next: page.nextCursor, cursor: cursor, limit: 50)
        guard page.shops.allSatisfy({ $0.role == "shopper" && ["draft", "frozen", "placed", "closed"].contains($0.phase) && $0.revision > 0 && $0.authorityEpoch > 0 && HistoryValidation.date($0.createdAt) != nil }) else { throw ClientError.invalidResponse }
        return page
    }
    public func historyReadableShops(cursor: String? = nil) async throws -> HistoryReadableShopPage {
        let page: HistoryReadableShopPage = try await historyRead("history-readable-shops", query: historyCursor(cursor))
        try validateHistoryPage(ids: page.shopIds, next: page.nextCursor, cursor: cursor, limit: 50)
        return page
    }
    public func priceObservations(cursor: String? = nil) async throws -> HistoryPriceObservationPage {
        let page: HistoryPriceObservationPage = try await historyRead("price-observations", query: historyCursor(cursor))
        try validateHistoryPage(ids: page.observations.map(\.id), next: page.nextCursor, cursor: cursor, limit: 100)
        do { for observation in page.observations { try observation.validate() } } catch { throw ClientError.invalidResponse }
        return page
    }
    public func priceObservation(observationID: String) async throws -> HistoryPriceObservation {
        guard HistoryValidation.ids([observationID]) else { throw ClientError.configuration }
        struct Response: Decodable, Sendable { let observation: HistoryPriceObservation }
        let response: Response = try await historyRead("price-observations/\(observationID)")
        guard HistoryValidation.sameID(response.observation.id, observationID) else { throw ClientError.invalidResponse }
        do { try response.observation.validate() } catch { throw ClientError.invalidResponse }
        return response.observation
    }
    public func budgetHistory(shopIDs: [String], currency: String = "USD") async throws -> HistoryPermittedSubtotal {
        guard GroceryWireCurrency.supports(currency), shopIDs.count <= 100, HistoryValidation.uniqueIDs(shopIDs) else { throw ClientError.configuration }
        struct Input: Encodable { let shopIds: [String]; let currency: String? }
        struct Response: Decodable, Sendable { let permitted: HistoryPermittedSubtotal }
        let response: Response = try await historyRead("budget-history", method: "POST", body: encoded(Input(shopIds: shopIDs, currency: currency == "USD" ? nil : currency)))
        guard response.permitted.currency == currency else { throw ClientError.invalidResponse }
        try response.permitted.validate(allowedShopIDs: shopIDs)
        return response.permitted
    }
    public func budgetPeriods(cursor: String? = nil) async throws -> HistoryBudgetPeriodPage {
        let page: HistoryBudgetPeriodPage = try await historyRead("budget-periods", query: historyCursor(cursor))
        try validateHistoryPage(ids: page.periods.map(\.periodId), next: page.nextCursor, cursor: cursor, limit: 50)
        guard page.periods.allSatisfy({ $0.revision > 0 && HistoryValidation.date($0.updatedAt) != nil && $0.heading?.valid != false }) else { throw ClientError.invalidResponse }
        return page
    }
    public func savedBudgetPeriod(periodID: String) async throws -> HistorySavedBudgetPeriod {
        guard HistoryValidation.ids([periodID]) else { throw ClientError.configuration }
        let result: HistorySavedBudgetPeriod = try await historyRead("budget-periods/\(periodID)/record")
        try result.validate(id: periodID); return result
    }
    public func budgetPeriod(periodID: String) async throws -> HistoryPeriodResponse {
        guard HistoryValidation.ids([periodID]) else { throw ClientError.configuration }
        let result: HistoryPeriodResponse = try await historyRead("budget-periods/\(periodID)")
        switch result {
        case .permittedOnly(let subtotal): try subtotal.validate()
        case .complete(let complete): try complete.validate(id: periodID)
        }
        return result
    }
    private func requireWritableHistorySources(_ ids: [String]) async throws {
        let start = generation
        var remaining = Set(ids.map { $0.lowercased() })
        var cursor: String?
        var cursors = Set<String>()
        while !remaining.isEmpty {
            let page = try await historyOwnedShops(cursor: cursor)
            guard generation == start else { throw ClientError.cancelled }
            remaining.subtract(page.shops.map { $0.shopId.lowercased() })
            if remaining.isEmpty { return }
            guard let next = page.nextCursor else {
                throw ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil)
            }
            guard cursors.insert(next.lowercased()).inserted else { throw ClientError.invalidResponse }
            cursor = next
        }
    }
    private func matchesHistory(subject: String, household: String, member: String, device: String) throws {
        guard selectedGrantID == nil, self.subject == subject, householdID == household, memberID == member, enrollment?.deviceId == device else { throw ClientError.accessEnded }
    }
    public func authorizePriceObservation(_ intent: PriceObservationIntent) async throws {
        try intent.validate()
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        let start = generation
        try await requireWritableHistorySources([intent.observation.shopId])
        guard generation == start else { throw ClientError.cancelled }
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
    }
    public func preparePriceObservation(_ observation: HistoryPriceObservation) async throws -> PriceObservationIntent {
        try observation.validate()
        let start = generation; try await requireWritableHistorySources([observation.shopId])
        guard generation == start else { throw ClientError.cancelled }
        guard let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return try .init(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId, observation: observation)
    }
    public func executePriceObservation(_ intent: PriceObservationIntent) async throws -> PriceObservationReceipt {
        let start = generation; try await authorizePriceObservation(intent)
        guard generation == start else { throw ClientError.cancelled }
        let receipt: PriceObservationReceipt = try await perform("price-observations", method: "POST", body: intent.bytes)
        guard receipt.recorded, HistoryValidation.sameID(receipt.observationId, intent.observation.id), HistoryValidation.sameID(receipt.shopId, intent.observation.shopId) else { throw ClientError.invalidResponse }
        return receipt
    }
    public func authorizeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws {
        try intent.validate()
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        let start = generation
        let permitted = try await budgetHistory(shopIDs: intent.period.shopIds, currency: intent.period.currency)
        guard generation == start else { throw ClientError.cancelled }
        guard permitted.shops.count == intent.period.shopIds.count else { throw ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil) }
        var sources = intent.period.shopIds
        if intent.baseRevision > 0 {
            let current = try await budgetPeriod(periodID: intent.period.id)
            guard generation == start else { throw ClientError.cancelled }
            // A cached pending envelope must not restore details hidden by current source access.
            guard case .complete(let saved) = current, saved.period.currency == intent.period.currency else { throw ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil) }
            sources += saved.period.shopIds
        }
        try await requireWritableHistorySources(sources)
        guard generation == start else { throw ClientError.cancelled }
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
    }
    public func prepareBudgetPeriod(_ period: HistoryBudgetPeriod, baseRevision: Int) async throws -> BudgetPeriodIntent {
        try period.validate(); guard baseRevision >= 0, baseRevision < Int.max else { throw ClientError.configuration }
        let start = generation
        let permitted = try await budgetHistory(shopIDs: period.shopIds, currency: period.currency)
        guard generation == start else { throw ClientError.cancelled }
        guard permitted.shops.count == period.shopIds.count else { throw ClientError.service(status: 404, code: "unavailable", correlationID: nil, retryAfter: nil) }
        var sources = period.shopIds
        if baseRevision > 0 {
            let current = try await savedBudgetPeriod(periodID: period.id)
            guard generation == start else { throw ClientError.cancelled }
            sources += current.period.shopIds
            guard current.period.currency == period.currency else { throw ClientError.configuration }
            guard current.revision == baseRevision else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
            for old in current.period.reservations where old.state != .reserved {
                guard period.reservations.contains(old) else { throw ClientError.service(status: 409, code: "reservation_final", correlationID: nil, retryAfter: nil) }
            }
        }
        try await requireWritableHistorySources(sources)
        guard generation == start else { throw ClientError.cancelled }
        guard let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return try .init(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId, baseRevision: baseRevision, period: period)
    }
    public func executeBudgetPeriod(_ intent: BudgetPeriodIntent) async throws -> BudgetPeriodReceipt {
        let start = generation; try await authorizeBudgetPeriod(intent)
        guard generation == start else { throw ClientError.cancelled }
        let receipt: BudgetPeriodReceipt = try await perform("budget-periods", method: "POST", body: intent.bytes)
        guard receipt.saved, HistoryValidation.sameID(receipt.periodId, intent.period.id), receipt.revision == intent.baseRevision + 1 else { throw ClientError.invalidResponse }
        return receipt
    }

    public func placementShop(shopID: String) async throws -> ShopperShop {
        guard HistoryValidation.ids([shopID]) else { throw ClientError.configuration }
        let current: ShopperShop = try await perform("shops/\(shopID)/placement-reports/current-shop", method: "GET")
        guard HistoryValidation.sameID(current.shopId, shopID), current.shopRevision > 0, current.authorityEpoch > 0 else { throw ClientError.invalidResponse }
        return current
    }
    public func preparePlacementSnapshot(reviewed: ShopperShop) async throws -> PlacementPreparedSnapshot {
        let start = generation
        let current = try await placementShop(shopID: reviewed.shopId)
        guard generation == start else { throw ClientError.cancelled }
        guard current == reviewed else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
        let window = try await replayWindow()
        guard generation == start else { throw ClientError.cancelled }
        guard selectedGrantID == nil, let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return try .init(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId,
                         snapshot: reviewed, replayWindow: window, capturedAt: ISO8601DateFormatter().string(from: Date()))
    }
    private func matchPlacementScope(subject: String, household: String, member: String, device: String) throws {
        guard selectedGrantID == nil, self.subject == subject, householdID == household, memberID == member, enrollment?.deviceId == device else { throw ClientError.accessEnded }
    }
    public func executePlacementReport(_ intent: PlacementReportIntent) async throws -> PlacementReporterReceipt {
        try intent.validate()
        try matchPlacementScope(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        // Historical reporting is intentionally independent of current shopper authority and current selection.
        // The service still checks the live actor/device, original replay window and recorded authority epoch.
        let receipt: PlacementReporterReceipt = try await perform("commands", method: "POST", body: intent.bytes, reportingShopID: intent.shopID)
        try receipt.validate(); return receipt
    }
    public func placementReportStatus(_ intent: PlacementReportIntent) async throws -> PlacementReporterStatus? {
        try intent.validate()
        try matchPlacementScope(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        struct Response: Decodable, Sendable { let status: PlacementReporterStatus? }
        let response: Response = try await perform("shops/\(intent.shopID)/placement-reports/mine/\(intent.id)", method: "GET",
            query: [.init(name: "commandDigest", value: intent.commandDigest)], reportingShopID: intent.shopID)
        try response.status?.validate(intent); return response.status
    }
    public func pendingPlacementReports(shopID: String, cursor: String? = nil) async throws -> PlacementReportPage {
        if let cursor, !HistoryValidation.ids([cursor]) { throw ClientError.configuration }
        guard HistoryValidation.ids([shopID]) else { throw ClientError.configuration }
        let page: PlacementReportPage = try await perform("shops/\(shopID)/placement-reports", method: "GET", query: cursor.map { [.init(name: "cursor", value: $0)] } ?? [])
        guard HistoryValidation.sameID(page.shopId, shopID), page.shopRevision > 0, page.authorityEpoch > 0,
              ["draft", "frozen", "placed", "closed"].contains(page.phase), page.reports.count <= 5,
              HistoryValidation.uniqueIDs(page.reports.map(\.reportId)), page.reports.allSatisfy({ $0.state == "pending_reconciliation" && $0.reportId != cursor }),
              page.nextCursor == nil || (page.reports.count == 5 && page.nextCursor == page.reports.last?.reportId && page.nextCursor != cursor) else { throw ClientError.invalidResponse }
        for report in page.reports { try report.validate(shopID: shopID) }
        return page
    }
    public func placementReport(shopID: String, reportID: String) async throws -> PlacementReportDetail {
        guard HistoryValidation.ids([reportID]) else { throw ClientError.configuration }
        guard HistoryValidation.ids([shopID]) else { throw ClientError.configuration }
        let detail: PlacementReportDetail = try await perform("shops/\(shopID)/placement-reports/\(reportID)", method: "GET")
        guard HistoryValidation.sameID(detail.shopId, shopID), detail.report.reportId == reportID, detail.shopRevision > 0, detail.authorityEpoch > 0,
              ["draft", "frozen", "placed", "closed"].contains(detail.phase) else { throw ClientError.invalidResponse }
        try detail.report.validate(shopID: shopID); return detail
    }
    public func preparePlacementReview(page: PlacementReportPage, report: PlacementPendingReport, choice: PlacementReviewChoice) async throws -> PlacementReviewIntent {
        let start = generation
        let current = try await placementReport(shopID: page.shopId, reportID: report.reportId)
        guard generation == start else { throw ClientError.cancelled }
        guard current.shopRevision == page.shopRevision, current.authorityEpoch == page.authorityEpoch, current.phase == page.phase,
              current.frozenRevision == page.frozenRevision, current.report == report else { throw ClientError.service(status: 409, code: "stale_base", correlationID: nil, retryAfter: nil) }
        let window = try await replayWindow()
        guard generation == start else { throw ClientError.cancelled }
        guard let subject, let householdID, let memberID, let enrollment else { throw ClientError.accessEnded }
        return try .init(subject: subject, householdID: householdID, memberID: memberID, deviceID: enrollment.deviceId,
                         page: page, report: report, choice: choice, replayWindow: window)
    }
    public func executePlacementReview(_ intent: PlacementReviewIntent) async throws -> PlacementReviewReceipt {
        try intent.validate()
        try matchPlacementScope(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        let receipt: PlacementReviewReceipt = try await perform("commands", method: "POST", body: intent.bytes)
        try receipt.validate(intent); return receipt
    }

    public func clearScope() async { _ = clearLocalScope() }
    /// Synchronous within the actor so a server denial can prove which new
    /// cleared generation it created before any re-enrollment can interleave.
    private func clearLocalScope() -> UUID {
        generation = UUID(); authorizedTonightSession = nil; enrollment = nil; enrollmentSessionID = nil; householdID = nil; subject = nil; memberID = nil; selectedGrantID = nil; selectedShopID = nil; helperAccess = nil; childAdoptionBinding = nil
        try? deviceVault.clear()
        return generation
    }
    public func submitSharedContentAction(_ action: SharedContentAction, reviewed scope: HouseholdBootstrap) async throws -> SharedContentReceipt {
        guard scope.supportsSharedContentSafety, scope.household.id == householdID, scope.memberId == memberID,
              scope.grantId == selectedGrantID, selectedShopID == nil || scope.shopId.flatMap(UUID.init(uuidString:)) == selectedShopID else { throw ClientError.accessEnded }
        if selectedGrantID != nil {
            guard action.source.kind == .instruction, action.source.id == selectedGrantID?.lowercased() else { throw ClientError.accessEnded }
        }
        if childAdoptionBinding != nil, action.source.kind != .clarification { throw ClientError.accessEnded }
        let reportingShop: String?
        switch action.source.kind {
        case .homeItem:
            guard scope.capabilities.contains("home_item_checks"), scope.grantId == nil,
                  ["contributor", "organizer"].contains(scope.role), let shop = scope.shopId.flatMap(UUID.init(uuidString:))
            else { throw ClientError.accessEnded }
            reportingShop = shop.uuidString.lowercased()
        case .mealChange, .fallbackRecipe:
            guard scope.role == "shopper", scope.grantId == nil, let shop = scope.shopId.flatMap(UUID.init(uuidString:))
            else { throw ClientError.accessEnded }
            reportingShop = shop.uuidString.lowercased()
        default: reportingShop = nil
        }
        let receipt: SharedContentReceipt = try await perform("moderation/actions", method: "POST", body: encoded(action),
                                                              reportingShopID: reportingShop)
        guard receipt.status == (action.action == .report ? .received : .blocked) else { throw ClientError.invalidResponse }
        return receipt
    }
    func perform<T: Decodable & Sendable>(_ path: String, method: String, body: Data? = nil,
                                                 query: [URLQueryItem] = [], absolutePath: Bool = false, omitSelectedShop: Bool = false, reportingShopID: String? = nil, requestQueueGrant: UUID? = nil, maximumResponseBytes: Int? = nil, trackingLease: SharedTrackingTransportLease? = nil) async throws -> T {
        let start = generation
        guard let householdID, let enrollment else { throw ClientError.sessionNeeded }
        if let selectedGrantID, path != "bootstrap", (method != "POST" || path != "moderation/actions"),
           path != "v1/views/\(selectedGrantID)/current", path != "v1/views/\(selectedGrantID)/proposals" { throw ClientError.accessEnded }
        if childAdoptionBinding != nil {
            guard !absolutePath, selectedGrantID == nil, selectedShopID == nil, reportingShopID == nil, requestQueueGrant == nil else {
                throw ClientError.accessEnded
            }
            switch (method, path) {
            case ("POST", "moderation/actions"):
                guard let body, let source = try? JSONDecoder().decode(ChildSafetySource.self, from: body), source.source.kind == .clarification else { throw ClientError.accessEnded }
            case ("GET", "bootstrap"), ("GET", "requests/mine"), ("GET", "requests/pickups"), ("POST", "replay-windows"):
                break
            case ("POST", "commands"):
                guard let body, let envelope = try? JSONDecoder().decode(CommandEnvelope.self, from: body),
                      ["request.send", "request.edit", "request.withdraw"].contains(envelope.kind) else { throw ClientError.accessEnded }
            default: throw ClientError.accessEnded
            }
        }
        let access = try await auth.access()
        guard generation == start else { throw ClientError.cancelled }
        guard access.identity.subject == subject else { await clearScope(); throw ClientError.accessEnded }
        if let child = childAdoptionBinding, access.providerSessionID != child.sessionID { throw ClientError.accessEnded }
        var req = request(base: configuration.baseURL, path: "v1/households/\(householdID)/\(path)",
                          method: method, token: access.accessToken, body: body)
        req.setValue("1", forHTTPHeaderField: "X-Shared-Content-Safety")
        req.setValue("USD,MXN", forHTTPHeaderField: "X-Grocery-Currencies")
        if absolutePath { req.url = configuration.baseURL.appendingPathComponent(path) }
        req.setValue(enrollment.deviceToken, forHTTPHeaderField: "X-Device-Token")
        req.setValue(householdID, forHTTPHeaderField: "X-Household-ID")
        if let selectedGrantID { req.setValue(selectedGrantID, forHTTPHeaderField: "X-View-Grant-ID") }
        if let requestQueueGrant { req.setValue(requestQueueGrant.uuidString.lowercased(), forHTTPHeaderField: "X-Request-Queue-Grant") }
        if let reportingShopID { req.setValue(reportingShopID, forHTTPHeaderField: "X-Shop-ID") }
        else if let selectedShopID, !omitSelectedShop { req.setValue(selectedShopID.uuidString.lowercased(), forHTTPHeaderField: "X-Shop-ID") }
        if !query.isEmpty {
            var components = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)!
            components.queryItems = query; req.url = components.url
        }
        do {
            let result: T = try await transport.json(req, maximumResponseBytes: maximumResponseBytes)
            guard generation == start else { throw ClientError.cancelled }
            if let child = childAdoptionBinding {
                let current = try await auth.childInvitationAccess()
                guard generation == start else { throw ClientError.cancelled }
                guard current.binding == child else { throw ClientError.accessEnded }
            }
            return result
        } catch {
            guard generation == start else { throw ClientError.cancelled }
            if let error = error as? ClientError, error == .accessEnded || error == .sessionNeeded {
                let lease = trackingLease.flatMap { lease in
                    lease.generation == start && (try? sharedDemandContext(shopID: lease.shopID)) == lease.context ? lease : nil
                }
                let cleared = clearLocalScope()
                if let lease { throw SharedTrackingAccessInvalidated(lease: lease, clearedGeneration: cleared, underlying: error) }
            }
            throw error
        }
    }
}

/// An atomic, device-private outbox. Saving here is not a shared commit, and callers must show waiting until a receipt arrives.
public actor OperationOutbox {
    private let url: URL
    public init(url: URL) { self.url = url }
    public func operations() throws -> [PendingOperation] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([PendingOperation].self, from: Data(contentsOf: url))
    }
    public func append(_ operation: PendingOperation) throws {
        var all = try operations()
        if let old = all.first(where: { $0.id == operation.id }) {
            guard old == operation else { throw ClientError.service(status: 409, code: "key_reused", correlationID: nil, retryAfter: nil) }
            return
        }
        all.append(operation); try save(all)
    }
    public func remove(_ id: String) throws { try save(operations().filter { $0.id != id }) }
    public func purge(householdID: String, memberID: String) throws {
        try save(operations().filter { $0.householdID != householdID || $0.memberID != memberID })
    }
    /// Atomically remove only the exact rows observed by the caller. New keys
    /// and changed content survive a delayed cleanup from an older session.
    public func removeIfUnchanged(_ expected: [PendingOperation]) throws {
        let matches = Dictionary(grouping: expected, by: \.id)
        try save(operations().filter { operation in !(matches[operation.id]?.contains(operation) ?? false) })
    }
    public func purge() throws { try save([]) }
    private func save(_ all: [PendingOperation]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS)
        try encoded(all).write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try encoded(all).write(to: url, options: [.atomic])
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var protectedURL = url; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protectedURL.setResourceValues(values)
    }
}

private struct StoredEnrollment: Codable {
    let householdID: String; let subject: String; let device: DeviceEnrollment; let grantID: String?; let shopID: UUID?
    var childMemberID: String? = nil
    var childBinding: ChildInvitationBinding? = nil
    var sessionID: String? = nil

    func matchesSession(_ access: AdultAccess) -> Bool {
        guard let current = access.providerSessionID else { return true }
        if let previous = sessionID ?? childBinding?.sessionID { return previous == current }
        // Legacy records have no session ID. A refresh can resume that device;
        // a newly verified OTP starts a different provider session.
        return !access.verifiedWithCode
    }
}

extension HouseholdService {
    public func familyDecision(shopID: UUID, id: UUID) async throws -> FamilyDecisionRecord {
        let path = "shops/\(shopID.uuidString.lowercased())/decisions/\(id.uuidString.lowercased())"
        let record: FamilyDecisionRecord = try await historyRead(path)
        try record.validate()
        guard record.id == id, record.shopId == shopID else { throw ClientError.invalidResponse }
        return record
    }

    /// The explicit shop restriction sent with history requests. An account's
    /// default projected shop may exist even when this header is absent.
    public var decisionSearchShopID: UUID? { selectedShopID }

    public func familyDecisions(dish: String?, product: String?, occasion: String?, cursor: UUID?) async throws -> FamilyDecisionPage {
        var query: [URLQueryItem] = []
        for (name, value) in [("dish",dish),("product",product),("occasion",occasion)] {
            if let value {
                guard !value.isEmpty, value.utf16.count <= 120 else { throw ClientError.configuration }
                query.append(.init(name: name, value: value))
            }
        }
        if let cursor { query.append(.init(name: "cursor", value: cursor.uuidString.lowercased())) }
        let page: FamilyDecisionPage = try await historyRead("decisions", query: query)
        let ids = page.decisions.map(\.id)
        guard ids.count <= 50, Set(ids).count == ids.count, !ids.contains(where: { $0 == cursor }),
              page.nextCursor == nil || (page.nextCursor == ids.last && page.nextCursor != cursor) else { throw ClientError.invalidResponse }
        for record in page.decisions {
            try record.validate()
            if let selectedShopID, record.shopId != selectedShopID { throw ClientError.invalidResponse }
        }
        return page
    }

    public func prepareFamilyDecision(shopID: UUID, id: UUID?, action: FamilyDecisionAction) async throws -> FamilyDecisionIntent {
        let start = generation
        try await historyContext()
        guard start == generation, let subject, let householdID, let memberID, let enrollment,
              selectedShopID == nil || selectedShopID == shopID else { throw ClientError.accessEnded }
        switch action {
        case .create: guard id == nil else { throw ClientError.configuration }
        case .observe, .promote: guard id != nil else { throw ClientError.configuration }
        }
        let key = UUID()
        let intent = FamilyDecisionIntent(id: key, subject: subject, householdID: householdID, memberID: memberID,
            deviceID: enrollment.deviceId, shopID: shopID, recordID: id ?? key, action: action)
        try intent.validate()
        return intent
    }

    public func executeFamilyDecision(_ intent: FamilyDecisionIntent) async throws -> FamilyDecisionRecord {
        let start = generation
        try intent.validate()
        try await historyContext()
        guard start == generation, selectedShopID == nil || selectedShopID == intent.shopID else { throw ClientError.accessEnded }
        try matchesHistory(subject: intent.subject, household: intent.householdID, member: intent.memberID, device: intent.deviceID)
        let record: FamilyDecisionRecord = try await perform(intent.path, method: "POST", body: intent.body())
        try record.validate()
        guard record.shopId == intent.shopID, record.id == intent.recordID else { throw ClientError.invalidResponse }
        switch intent.action {
        case .create(let input):
            guard record.version == 1, record.scope == .oneShop, record.decision == input.decision, record.kind == input.kind,
                  record.dish == input.dish, record.product == input.product, record.occasion == input.occasion,
                  record.outcome == input.outcome else { throw ClientError.invalidResponse }
        case .observe(let version, let text):
            guard record.version == version + 1, record.outcome == text else { throw ClientError.invalidResponse }
        case .promote(let version):
            guard record.version == version + 1, record.scope == .lasting else { throw ClientError.invalidResponse }
        }
        return record
    }
}

private struct ChildSafetySource: Decodable { let source: SharedMessageSource }
