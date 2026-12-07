#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE && targetEnvironment(simulator)
import SwiftUI

/// The contributor app supplies an isolated enrolled adult. Billing stays in memory.
/// No launch argument supplies identity, credentials, a service origin or entitlements.
struct MembershipUIFixtureRoot: View {
    @State private var household: HouseholdModel?
    @State private var billing: MembershipFixtureBilling?
    @State private var failed = false

    var body: some View {
        Group {
            if failed {
                Text(verbatim: "Membership fixture unavailable").accessibilityIdentifier("fixture.failure")
            } else if let household, let billing {
                MembershipFixturePage(household: household, billing: billing)
            } else {
                ProgressView()
            }
        }
        .task {
            guard household == nil else { return }
            let args = ProcessInfo.processInfo.arguments
            guard args.contains("--ui-testing"), let index = args.firstIndex(of: "--membership-fixture"),
                  args.indices.contains(index + 1), let scenario = MembershipFixtureScenario(rawValue: args[index + 1])
            else { failed = true; return }
            do {
                let shopper = try await S17FixtureState.recoveryShopper()
                guard let session = shopper.membershipSession, session.serviceURL.host == "s17-household.invalid" else {
                    throw MembershipFailure.signInRequired
                }
                billing = MembershipFixtureBilling(session: session, scenario: scenario)
                household = shopper
            } catch { failed = true }
        }
        .environment(\.openURL, OpenURLAction { _ in .discarded })
    }
}

private struct MembershipFixturePage: View {
    @ObservedObject var household: HouseholdModel
    @StateObject private var coordinator: MembershipCoordinator
    let billing: MembershipFixtureBilling
    @State private var returned = false

    init(household: HouseholdModel, billing: MembershipFixtureBilling) {
        self.household = household
        self.billing = billing
        _coordinator = StateObject(wrappedValue: MembershipCoordinator { session, _ in
            guard session == billing.session else { throw MembershipFailure.signInRequired }
            return billing.makeModel()
        })
    }

    var body: some View {
        NavigationStack {
            if coordinator.failure || household.membershipSession != billing.session {
                Text(verbatim: "Membership session unavailable").accessibilityIdentifier("fixture.failure")
            } else if returned {
                // Keep counters out of the real page and its accessibility traversal.
                let model = coordinator.model(for: household.membershipSession)
                let access = model?.hasPaidAccess == true
                let manages = model?.canManageSeats == true
                Text(verbatim: billing.report + " access=\(access) manages=\(manages)")
                    .accessibilityIdentifier("membership.fixture.result")
            } else if let model = coordinator.model(for: household.membershipSession), model.state.snapshot != nil {
                MembershipEntryView(household: household,
                                    origin: ProcessInfo.processInfo.arguments.contains("--membership-dinners") ? .dinners : .settings,
                                    onReturn: { returned = true })
            } else {
                ProgressView()
            }
        }
        .environmentObject(coordinator)
        .environmentObject(household)
        .task { coordinator.bind(to: household) }
    }
}

private enum MembershipFixtureScenario: String {
    case us, mx, restore, pending, seat, unseated, grace, expired, transfer, duplicate, dropped
    case retry, revoked, stale, held
}

/// Deliberately no verified transactions or receipt delivery. A pending purchase can
/// never create a seat. Only the transfer cases mutate their synthetic roster.
@MainActor private final class MembershipFixtureBilling: MembershipStorefront, MembershipEntitlementService {
    let session: MembershipSession
    private let scenario: MembershipFixtureScenario
    private let account = UUID()
    private let purchaseToken = UUID()
    private let reference = Date()
    private let product = "fixture.membership.annual"
    private let viewer: MembershipSeat
    private let ana = MembershipSeat(userID: "ana", displayName: "Ana Sol", isAdult: true)
    private let blair = MembershipSeat(userID: "blair", displayName: "Blair Chen", isAdult: true)
    private var seatOnly: Bool { scenario == .seat || scenario == .unseated }
    private var committed = false
    private var claims = 0, purchases = 0, syncs = 0, contacts = 0, writes = 0
    private var reads = 0, postWriteReads = 0, postWriteRosters = 0, unexpected = 0

    init(session: MembershipSession, scenario: MembershipFixtureScenario) {
        self.session = session
        self.scenario = scenario
        viewer = MembershipSeat(userID: session.memberID, displayName: "Casey Lee", isAdult: true)
    }

    var report: String {
        "unexpected=\(unexpected) claims=\(claims) purchases=\(purchases) syncs=\(syncs) contacts=\(contacts) "
            + "writes=\(writes) reads=\(reads) postReads=\(postWriteReads) postRosters=\(postWriteRosters)"
    }

    func makeModel() -> MembershipModel {
        let context = MembershipContext(purchaserID: session.memberID, purchaserName: session.accountName,
                                        householdID: session.householdID, householdName: session.householdName,
                                        appAccountToken: seatOnly ? nil : account)
        let configuration = MembershipConfiguration(productID: product, privacyURL: URL(string: "https://example.invalid/privacy"),
                                                    termsURL: URL(string: "https://example.invalid/terms"))
        return MembershipModel(configuration: configuration, context: context, service: self, storefront: self)
    }

    private var snapshot: MembershipSnapshot {
        let status: MembershipStatus
        switch scenario {
        case .seat, .transfer, .duplicate, .dropped, .stale: status = .active
        case .grace: status = .grace
        case .expired: status = .expired
        case .retry: status = .billingRetry
        case .revoked: status = .revoked
        default: status = .free
        }
        let seats: [MembershipSeat]
        switch scenario {
        case .transfer, .duplicate, .dropped: seats = [committed ? blair : viewer, ana]
        case .seat, .grace, .stale: seats = [viewer]
        default: seats = []
        }
        let expiry = status == .free ? nil : reference.addingTimeInterval(status == .active ? 864_000 : -86_400)
        return MembershipSnapshot(householdID: session.householdID, purchaserID: scenario == .seat ? ana.id : viewer.id,
                                  revision: status == .free ? 0 : (committed ? 3 : 2), status: status, expiresAt: expiry,
                                  graceExpiresAt: status == .grace ? reference.addingTimeInterval(172_800) : nil,
                                  verifiedAt: reference.addingTimeInterval(-120),
                                  validUntil: reference.addingTimeInterval(scenario == .stale ? -60 : 3600), seats: seats,
                                  checkoutPending: scenario == .held)
    }

    private func reject() -> MembershipFailure {
        unexpected += 1
        return .unavailable
    }

    func fetch(context: MembershipContext) async throws -> MembershipSnapshot {
        guard context.householdID == session.householdID, context.purchaserID == viewer.id else { throw reject() }
        reads += 1
        if committed {
            postWriteReads += 1
            if scenario == .dropped && postWriteReads == 1 { throw MembershipFailure.deliveryPending }
        }
        return snapshot
    }

    func seatCandidates(context: MembershipContext) async throws -> [MembershipSeat] {
        guard context.appAccountToken == account, context.householdID == session.householdID else { throw reject() }
        if committed { postWriteRosters += 1 }
        var adults = [viewer, ana, blair]
        if scenario == .duplicate {
            adults.append(.init(userID: "other-ana", displayName: "  ANA   SOL  ", isAdult: true))
            adults.append(.init(userID: "other-casey", displayName: "Casey Lee", isAdult: true))
        }
        return adults
    }

    func replaceSeat(userID: String?, replacingUserID: String?, context: MembershipContext,
                     revision: Int) async throws -> MembershipSnapshot {
        writes += 1
        guard scenario == .transfer || scenario == .dropped, context.appAccountToken == account,
              context.householdID == session.householdID, context.purchaserID == viewer.id,
              replacingUserID == viewer.id, userID == blair.id, revision == snapshot.revision, !committed
        else { throw reject() }
        committed = true
        if scenario == .dropped { throw MembershipFailure.deliveryPending }
        return snapshot
    }

    func renewalNoticeContact(householdID: String, settingEnabledTo enabled: Bool?) async throws -> RenewalNoticeContact {
        contacts += 1
        guard !seatOnly, householdID == session.householdID, enabled == nil else { throw reject() }
        return .init(scope: .unavailable, emailVerified: true, enabled: false, dispatchEnabled: false)
    }

    func claimCheckout(householdID: String, requestID: UUID, storefront: String) async throws -> MembershipCheckoutClaim {
        claims += 1
        guard scenario == .pending, householdID == session.householdID, storefront == "USA", claims == 1 else { throw reject() }
        return .init(requestID: requestID, appAccountToken: account, purchaseToken: purchaseToken)
    }

    func load(productID: String) async throws -> MembershipOffer {
        guard !seatOnly, productID == product else { throw reject() }
        return .init(productID: product, storefrontCountryCode: scenario == .mx ? "MEX" : "USA",
                     displayName: "Household (test)", displayPrice: scenario == .mx ? "MX$499.00" : "$49.99",
                     periodValue: 1, periodUnit: .year)
    }

    func purchase(appAccountToken: UUID, quotedStorefront: String, sandboxOnly: Bool,
                  stillAuthorized: @MainActor () -> Bool) async throws -> MembershipPurchaseOutcome {
        purchases += 1
        guard scenario == .pending, claims == 1, purchases == 1, appAccountToken == purchaseToken,
              quotedStorefront == "USA", !sandboxOnly, stillAuthorized() else { throw reject() }
        return .pending
    }

    func sync() async throws {
        syncs += 1
        guard !seatOnly else { throw reject() }
        if scenario == .restore && syncs == 1 { throw MembershipFailure.unavailable }
    }

    func updates(for productID: String) -> AsyncStream<MembershipPurchaseOutcome> {
        if seatOnly { unexpected += 1 }
        return AsyncStream { $0.finish() }
    }
    func currentTransactions() async -> [MembershipPurchaseOutcome] {
        if seatOnly { unexpected += 1 }
        return []
    }
    func unfinishedTransactions() async -> [MembershipPurchaseOutcome] {
        if seatOnly { unexpected += 1 }
        return []
    }
    func finish(transactionID: String) async { unexpected += 1 }
    func isVerifiedSandboxApp() async -> Bool { false }
    func submit(_ transaction: SignedMembershipTransaction, context: MembershipContext) async throws -> MembershipDeliveryReceipt { throw reject() }
    func purchaseContext(householdID: String) async throws -> MembershipBillingIdentity { throw reject() }
    func admitSheet(householdID: String, requestID: UUID) async throws { throw reject() }
    func cancelCheckout(householdID: String, requestID: UUID, unopenedOnly: Bool, confirmedFor: UUID?) async throws { throw reject() }
}
#endif
