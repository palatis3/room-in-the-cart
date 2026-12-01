import SwiftUI
import Combine
import StoreKit
import HouseholdClient

private struct MembershipSettingsReturnKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var returnFromMembershipSettings: (@MainActor () -> Void)? {
        get { self[MembershipSettingsReturnKey.self] }
        set { self[MembershipSettingsReturnKey.self] = newValue }
    }
}

enum HouseholdSettingsDestination: Hashable { case membership, adultSetup }

enum MembershipOrigin {
    case general, dinners, example, comparison

    func returnTitle(hasPlanningSeat: Bool = false) -> String {
        switch self {
        case .dinners: mtr("Back to dinners")
        case .example: mtr("Back to the example")
        case .comparison: mtr("Return to dinner comparison")
        case .general: hasPlanningSeat ? mtr("Continue planning") : mtr("Continue planning for free")
        }
    }
}

struct HouseholdDiscoveryLink: View {
    @ObservedObject var household: HouseholdModel
    let accessibilityID: String
    @Environment(\.guardianChildCoordinator) private var child
    var fromSample = false
    @EnvironmentObject private var membership: MembershipCoordinator
    @AccessibilityFocusState private var entryFocused: Bool
    @State private var showingMembership = false

    var body: some View {
        if household.canOpenMembership, child?.presented != true {
            let hasSeat = membership.model(for: household.membershipSession)?.hasPaidAccess == true
            Button { showingMembership = true } label: {
                HStack(spacing: 6) {
                    WorkingRouteLabel(
                        fromSample ? mtr("See Household membership") : mtr("Plan dinners together"),
                        detail: hasSeat ? mtr("Your adult planning seat is ready.") :
                            mtr("Household · Save a dinner rotation and compare your own plans."),
                        systemImage: "person.2"
                    )
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier(accessibilityID)
            .accessibilityFocused($entryFocused)
            .sheet(isPresented: $showingMembership, onDismiss: { entryFocused = true }) {
                NavigationStack {
                    MembershipEntryView(household: household, origin: fromSample ? .example : .dinners)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ht("Close")) { showingMembership = false }
                            }
                        }
                }
                .environment(\.returnFromMembershipSettings, { showingMembership = false })
            }
        }
    }
}

/// The app owns the coordinator; navigating away leaves transaction observation running.
struct MembershipEntryView: View {
    @ObservedObject var household: HouseholdModel
    var usesSettingsPath = false
    var origin: MembershipOrigin = .general
    @Environment(\.returnFromMembershipSettings) private var returnFromSettings
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var catalogOffer: MembershipOffer?
    @State private var checkingCatalog = true
    @State private var catalogRevision = UUID()

    @Environment(\.guardianChildCoordinator) private var child

    var body: some View {
        Group {
            if household.accountAccess == .privatePlanning, child?.presented != true {
                WorkingForm {
                    PrivatePlanningAccountOptions()
                    freeButton
                }.navigationTitle(mtr("Free planning"))
            } else if !household.canOpenMembership || child?.presented == true {
                Text(mtr("This view is unavailable.")).navigationTitle("")
            } else if let model = membership.model(for: household.membershipSession) {
                MembershipView(model: model, household: household, origin: origin,
                               onContinuePlanning: continuePlanning)
                    .onChange(of: model.hasPaidAccess) { before, after in
                        if origin == .comparison, !before, after,
                           membership.model(for: household.membershipSession) === model { continuePlanning() }
                    }
                    .id(ObjectIdentifier(model))
            } else {
                MembershipPage {
                    if household.membershipSession == nil {
                        householdEntry
                            .task(id: scenePhase) {
                                guard scenePhase == .active else { return }
                                for await _ in Storefront.updates {
                                    guard !Task.isCancelled else { return }
                                    requestCatalogRefresh()
                                }
                            }
                            .task(id: catalogRevision) {
                                let revision = catalogRevision
                                guard scenePhase == .active else { return }
                                guard let productID = MembershipConfiguration.fromBundle().productID else {
                                    checkingCatalog = false
                                    return
                                }
                                let offer = try? await StoreKitMembershipStorefront().load(productID: productID)
                                guard !Task.isCancelled, scenePhase == .active, revision == catalogRevision else { return }
                                catalogOffer = offer
                                checkingCatalog = false
                            }
                            .onChange(of: scenePhase) { _, _ in requestCatalogRefresh() }
                    } else if membership.failure {
                        MembershipHeading(title: mtr("Membership needs verification"), symbol: "arrow.clockwise")
                        Text(tr("Membership could not be verified. Your Free work is still available."))
                        Button(mtr("Check membership again")) { Task { await membership.retry() } }
                            .buttonStyle(PrimaryAction()).disabled(household.busy)
                        freeButton.buttonStyle(MembershipReturnButtonStyle())
                    } else {
                        MembershipHeading(title: mtr("Your planning access"), symbol: "person.crop.circle")
                        ProgressView(mtr("Checking your household access…"))
                        freeButton.buttonStyle(MembershipReturnButtonStyle())
                    }
                    if household.membershipSession != nil {
                        Divider()
                        MembershipFreeTools()
                        MembershipBenefits()
                        if origin != .example { MembershipSampleLink() }
                    }
                    if household.membershipSession == nil {
                        Divider()
                        PrivateListSharingGuide()
                        FamilyPermissionGuideLink()
                    }
                    MembershipLegalLinks(configuration: .fromBundle())
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if household.membershipSession == nil, typeSize.isAccessibilitySize {
                        freeButton
                            .buttonStyle(MembershipReturnButtonStyle())
                            .frame(maxWidth: 560)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(.bar)
                    }
                }
                .navigationTitle(tr("Household membership"))
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .workingSurface()
        .task { membership.bind(to: household) }
    }

    private var householdEntry: some View {
        VStack(alignment: .leading, spacing: 14) {
            MembershipHeading(title: mtr("Plan dinners together"), symbol: "person.2")
            MembershipPlanPanel {
                if scenePhase == .active, let catalogOffer {
                    Text(String(format: mtr("Household · %@ per year for up to two named adult planners"), catalogOffer.displayPrice))
                        .font(.headline).accessibilityIdentifier("membership.catalogPrice")
                    Text(mtr("Open your household to check whether you can subscribe at this App Store price."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } else {
                    Text(mtr("Household Annual includes up to two named adult planners."))
                        .font(.headline).accessibilityIdentifier("membership.annualSeats")
                }
                Text(mtr("Repeat a menu you saved, then review what your own dinner plans would add to the list."))
                if origin != .example { MembershipSampleLink() }
                if checkingCatalog {
                    ProgressView(mtr("Checking the App Store price…"))
                } else if catalogOffer == nil {
                    Text(household.membershipEntryRoute.priceGuidance)
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("membership.priceGuidance")
                    if MembershipConfiguration.fromBundle().productID != nil {
                        Button(mtr("Check App Store price again"), action: requestCatalogRefresh)
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("membership.retryCatalogPrice")
                    }
                }
                MembershipAccessNotes()
            }
            MembershipFreeTools()
            if !typeSize.isAccessibilitySize {
                freeButton.buttonStyle(MembershipReturnButtonStyle())
            }
            switch household.membershipEntryRoute {
            case .signIn, .chooseHousehold:
                householdSetup(mtr("Open adult household setup")).buttonStyle(PrimaryAction())
            case .savedAccountOnly:
                householdSetup(mtr("Saved adult account options")).buttonStyle(MembershipReturnButtonStyle())
            case .unavailable:
                EmptyView()
            }
            if household.membershipEntryRoute != .unavailable {
                Text(mtr("To restore a purchase, open the household with the adult account that bought the subscription."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
    }

    private func requestCatalogRefresh() {
        catalogOffer = nil
        checkingCatalog = true
        catalogRevision = UUID()
    }

    private func householdSetup(_ title: String) -> some View {
        Group {
            if usesSettingsPath {
                NavigationLink(title, value: HouseholdSettingsDestination.adultSetup)
            } else {
                NavigationLink(title) { HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true) }
            }
        }.accessibilityIdentifier("membership.accountOptions")
    }

    private var freeButton: some View {
        Button(origin.returnTitle(), action: continuePlanning)
            .accessibilityIdentifier("membership.free")
    }

    private func continuePlanning() {
        if origin == .comparison { dismiss() }
        else if let returnFromSettings { returnFromSettings() } else { dismiss() }
    }
}

enum MembershipEntryRoute {
    case unavailable, savedAccountOnly, signIn, chooseHousehold

    init(configured: Bool, signedIn: Bool, emailSignInEnabled: Bool) {
        if !configured { self = .unavailable }
        else if signedIn { self = .chooseHousehold }
        else if emailSignInEnabled { self = .signIn }
        else { self = .savedAccountOnly }
    }

    var priceGuidance: String {
        switch self {
        case .unavailable:
            helpText("The App Store price is unavailable. You can keep planning for free.")
        case .savedAccountOnly:
            helpText("The App Store price is unavailable. You can resume a saved adult account to check for an offer.")
        case .signIn:
            helpText("The App Store price is unavailable. You can sign in and open your household to check for an offer.")
        case .chooseHousehold:
            helpText("The App Store price is unavailable. Open your household to check for an offer.")
        }
    }
}

extension HouseholdModel: MembershipSessionSource {
    var membershipEntryRoute: MembershipEntryRoute {
        MembershipEntryRoute(configured: configured, signedIn: identity != nil, emailSignInEnabled: emailOTPEnabled)
    }

    var canOpenMembership: Bool {
        guard accountAccess.allowsHousehold, !guardianChildOnly, !locked else { return false }
        guard let projection else { return true }
        return projection.grantId == nil && ["organizer", "shopper", "contributor"].contains(projection.role)
    }

    var membershipSession: MembershipSession? {
        guard canOpenMembership, let identity, let projection, projection.enrolled, let serviceURL else { return nil }
        return MembershipSession(subjectID: identity.subject, memberID: projection.memberId,
            accountName: identity.email, householdID: projection.household.id,
            householdName: projection.household.label, serviceURL: serviceURL)
    }

    func refreshMembershipAuthorization() async { await refresh() }

    func membershipAccessToken() async throws -> String {
        try await membershipCredential { try await adultAccessToken() }
    }

    func membershipDeviceToken() async throws -> String {
        try await membershipCredential { try await deviceAccessToken() }
    }

    private func membershipCredential(_ read: () async throws -> String) async throws -> String {
        do { return try await read() }
        catch let error as ClientError {
            switch error {
            case .sessionNeeded, .accessEnded: throw MembershipFailure.signInRequired
            default: throw error
            }
        }
    }

    var membershipSessionChanges: AnyPublisher<MembershipSessionEvent, Never> {
        Publishers.Merge3($projection.map { _ in MembershipSessionEvent.projection },
            $identity.map { _ in MembershipSessionEvent.identity },
            $locked.map { _ in MembershipSessionEvent.lock }).eraseToAnyPublisher()
    }
}
