import SwiftUI
import Combine
import StoreKit
import HouseholdClient

enum HouseholdSettingsDestination: Hashable { case membership, adultSetup }

enum MembershipOrigin {
    case settings, household, help, priorStaples, rotations, dinners, example, comparison

    var isDinnerPlanning: Bool {
        switch self {
        case .dinners, .rotations, .comparison, .example: true
        case .settings, .household, .help, .priorStaples: false
        }
    }

    var returnTitle: String {
        switch self {
        case .settings: GuardianCopy.text("Back to Settings")
        case .household: mtr("Back to household")
        case .help: mtr("Back to membership help")
        case .priorStaples: mtr("Back to prior staples")
        case .rotations: mtr("Back to dinner rotations")
        case .dinners: mtr("Back to dinners")
        case .example: mtr("Back to the example")
        case .comparison: mtr("Return to dinner comparison")
        }
    }
}

struct HouseholdDiscoveryLink: View {
    @ObservedObject var household: HouseholdModel
    let accessibilityID: String
    @Environment(\.guardianChildCoordinator) private var child
    var origin: MembershipOrigin = .dinners
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var entryFocused: Bool
    @State private var showingMembership = false

    var body: some View {
        if household.canOpenMembership, child?.presented != true {
            let model = membership.model(for: household.membershipSession)
            let hasSeat = model?.hasPaidAccess == true
            Group {
                if origin == .dinners, hasSeat, household.canOpenSharedDinnerPlanning {
                    NavigationLink {
                        DinnerSharedPlanningEntry(household: household)
                    } label: {
                        WorkingRouteLabel(ht("Shared meal plan"), systemImage: "calendar")
                    }
                } else {
                    Button { showingMembership = true } label: {
                        HStack(spacing: 6) {
                            if model?.showsPurchaserControls == true, model?.canManageSeats == true {
                                WorkingRouteLabel(mtr("Named adult seats"), detail: mtr("Review who can plan with your subscription."), systemImage: "person.2")
                            } else if hasSeat {
                                WorkingRouteLabel(mtr("Your planning access"), detail: mtr("Your adult planning seat is ready."), systemImage: "person.2")
                            } else if origin.isDinnerPlanning {
                                WorkingRouteLabel(mtr("Annual Household membership"),
                                                  detail: mtr("Plan dinners together and save rotations."), systemImage: "person.2")
                            } else {
                                WorkingRouteLabel(mtr("See Household membership"),
                                                  detail: mtr("Save a dinner rotation and review the groceries it adds."), systemImage: "person.2")
                            }
                            if !origin.isDinnerPlanning || !typeSize.isAccessibilitySize {
                                Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            .accessibilityIdentifier(accessibilityID)
            .accessibilityFocused($entryFocused)
            .sheet(isPresented: $showingMembership, onDismiss: { entryFocused = true }) {
                NavigationStack {
                    MembershipEntryView(household: household, origin: origin, onReturn: { showingMembership = false })
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ht("Close")) { showingMembership = false }
                            }
                        }
                }
            }
        }
    }
}

/// The app owns the coordinator; navigating away leaves transaction observation running.
struct MembershipEntryView: View {
    @ObservedObject var household: HouseholdModel
    var usesSettingsPath = false
    let origin: MembershipOrigin
    var onReturn: (() -> Void)?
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
                    } else if origin.isDinnerPlanning {
                        DinnerMembershipSummary {
                            if membership.failure {
                                Text(mtr("Annual offer unavailable"))
                                    .accessibilityIdentifier("membership.storefrontGuidance")
                            } else {
                                ProgressView(mtr("Checking your household access…"))
                            }
                        }
                        if !typeSize.isAccessibilitySize { freeButton.buttonStyle(MembershipReturnButtonStyle()) }
                        if membership.failure { verificationRetry }
                    } else if membership.failure {
                        MembershipHeading(title: mtr("Membership needs verification"), symbol: "arrow.clockwise")
                        verificationRetry
                        freeButton.buttonStyle(MembershipReturnButtonStyle())
                    } else {
                        MembershipHeading(title: mtr("Your planning access"), symbol: "person.crop.circle")
                        ProgressView(mtr("Checking your household access…"))
                        freeButton.buttonStyle(MembershipReturnButtonStyle())
                    }
                    if household.membershipSession != nil {
                        Divider()
                        MembershipFreeTools()
                        if origin.isDinnerPlanning {
                            Text(mtr("Save a private dinner rotation and review the groceries it adds."))
                        } else {
                            MembershipBenefits()
                        }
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
                    if typeSize.isAccessibilitySize, household.membershipSession == nil || origin.isDinnerPlanning {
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

    @ViewBuilder private var verificationRetry: some View {
        Text(tr("Membership could not be verified. Your Free work is still available."))
        Button(mtr("Check membership again")) { Task { await membership.retry() } }
            .buttonStyle(PrimaryAction()).disabled(household.busy)
    }

    @ViewBuilder private var dinnerCatalog: some View {
        DinnerMembershipSummary {
            if scenePhase == .active, let catalogOffer, catalogOffer.canQuoteNewSubscription() {
                Text(String(format: mtr("%@ per year"), catalogOffer.displayPrice))
                    .monospacedDigit().accessibilityIdentifier("membership.catalogPrice")
            } else if checkingCatalog {
                ProgressView(mtr("Checking the App Store price…"))
            } else if catalogOffer != nil {
                Text(mtr("Annual offer unavailable"))
                    .accessibilityIdentifier("membership.storefrontGuidance")
            } else {
                Text(mtr("App Store price unavailable"))
                    .accessibilityIdentifier("membership.priceGuidance")
            }
        }
        if !typeSize.isAccessibilitySize { freeButton.buttonStyle(MembershipReturnButtonStyle()) }
        if !checkingCatalog {
            if let catalogOffer, catalogOffer.canQuoteNewSubscription(), scenePhase == .active {
                Text(mtr("Open your household to check whether you can subscribe at this App Store price."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else if catalogOffer?.storefrontCountryCode == "MEX" {
                Text(mtr("Free planning is available in Mexico. Open your household to check your planning access."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else if catalogOffer == nil, MembershipConfiguration.fromBundle().productID != nil {
                retryCatalogPrice
            }
        }
        Text(mtr("Save a private dinner rotation and review the groceries it adds."))
        if origin != .example { MembershipSampleLink() }
        MembershipAccessNotes()
    }

    @ViewBuilder private var standardCatalog: some View {
        MembershipHeading(title: mtr("Plan dinners together"), symbol: "person.2")
        MembershipPlanPanel {
            if scenePhase == .active, let catalogOffer, catalogOffer.canQuoteNewSubscription() {
                Text(String(format: mtr("Household · %@ per year for up to two named adult planners"), catalogOffer.displayPrice))
                    .font(.headline).accessibilityIdentifier("membership.catalogPrice")
                Text(mtr("Open your household to check whether you can subscribe at this App Store price."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else {
                Text(mtr("Household Annual includes up to two named adult planners."))
                    .font(.headline).accessibilityIdentifier("membership.annualSeats")
            }
            MembershipPlanningJobs()
            MembershipSampleLink()
            if checkingCatalog {
                ProgressView(mtr("Checking the App Store price…"))
            } else if let catalogOffer, !catalogOffer.canQuoteNewSubscription() {
                Text(catalogOffer.storefrontCountryCode == "MEX"
                     ? mtr("Free planning is available in Mexico. Open your household to check your planning access.")
                     : mtr("New annual subscriptions are unavailable on this storefront. You can keep planning for free."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("membership.storefrontGuidance")
            } else if catalogOffer == nil {
                Text(household.membershipEntryRoute.priceGuidance)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("membership.priceGuidance")
                if MembershipConfiguration.fromBundle().productID != nil {
                    retryCatalogPrice
                }
            }
            MembershipAccessNotes()
        }
    }

    private var householdEntry: some View {
        VStack(alignment: .leading, spacing: 14) {
            if origin.isDinnerPlanning {
                dinnerCatalog
            } else {
                standardCatalog
            }
            MembershipFreeTools()
            if !origin.isDinnerPlanning, !typeSize.isAccessibilitySize {
                freeButton.buttonStyle(MembershipReturnButtonStyle())
            }
            switch household.membershipEntryRoute {
            case .signIn:
                householdSetup(mtr("Sign in to check my offer")).buttonStyle(PrimaryAction())
            case .chooseHousehold:
                householdSetup(mtr("Choose a household")).buttonStyle(PrimaryAction())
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

    private var retryCatalogPrice: some View {
        Button(mtr("Check App Store price again"), action: requestCatalogRefresh)
            .frame(minHeight: 44)
            .accessibilityIdentifier("membership.retryCatalogPrice")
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
        Button(origin.returnTitle, action: continuePlanning)
            .accessibilityIdentifier("membership.free")
    }

    private func continuePlanning() {
        if let onReturn { onReturn() } else { dismiss() }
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
