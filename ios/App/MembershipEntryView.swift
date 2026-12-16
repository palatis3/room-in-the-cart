import SwiftUI
import Combine
import StoreKit
import HouseholdClient

enum HouseholdSettingsDestination: Hashable { case membership, adultSetup }

enum MembershipOrigin: Equatable {
    case settings, household, help, priorStaples, rotations, dinners, example, comparison, basket
    case tool(HouseholdTool)

    static let weekPlans = Self.tool(.weekPlans)
    static let weekRepair = Self.tool(.weekRepair)
    static let busyWeek = Self.tool(.busyWeek)
    static let cartReview = Self.tool(.cartReview)
    static let recurringShop = Self.tool(.recurringShop)
    static let payday = Self.tool(.payday)
    static let stores = Self.tool(.stores)
    static let packChange = Self.tool(.packChange)

    var isDinnerPlanning: Bool {
        switch self {
        case .dinners, .rotations, .comparison, .example, .basket: true
        case .settings, .household, .help, .priorStaples: false
        case .tool(let tool): tool.area == .dinners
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
        case .basket: mtr("Back to three dinners")
        case .tool(let tool): tool.returnTitle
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
                        HistoryRouteLabel(ht("Shared meal plan"), symbol: "calendar", tint: DinnerTint.sage)
                    }
                } else {
                    Button { showingMembership = true } label: {
                        HStack(spacing: 6) {
                            if model?.showsPurchaserControls == true, model?.canManageSeats == true {
                                HistoryRouteLabel(mtr("Named adult seats"), detail: mtr("Review who can plan with your subscription."), symbol: "person.2")
                            } else if hasSeat {
                                HistoryRouteLabel(mtr("Your planning access"), detail: mtr("Your adult planning seat is ready."), symbol: "person.2", tint: DinnerTint.sage)
                            } else if case let .tool(tool) = origin {
                                HistoryRouteLabel(mtr("See Household membership"), detail: tool.summary, symbol: tool.symbol,
                                                  tint: tool.area.tint)
                            } else if origin.isDinnerPlanning {
                                HistoryRouteLabel(mtr("Annual Household membership"),
                                                  detail: mtr("Plan dinners together and save rotations."), symbol: "person.2")
                            } else {
                                HistoryRouteLabel(mtr("See Household membership"),
                                                  detail: mtr("Save a dinner rotation and review the groceries it adds."), symbol: "person.2")
                            }
                            if !typeSize.isAccessibilitySize {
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
                                let configuration = MembershipConfiguration.fromBundle()
                                guard configuration.isReady, let productID = configuration.productID else {
                                    checkingCatalog = false
                                    return
                                }
                                let offer = try? await StoreKitMembershipStorefront().load(productID: productID)
                                guard !Task.isCancelled, scenePhase == .active, revision == catalogRevision else { return }
                                catalogOffer = offer
                                checkingCatalog = false
                            }
                            .onChange(of: scenePhase) { _, _ in requestCatalogRefresh() }
                    } else {
                        MembershipHeading(title: mtr("Your planning access"), symbol: "person.crop.circle")
                        if membership.failure {
                            MembershipNotice { verificationRetry }
                        } else {
                            ProgressView(mtr("Checking your household access…"))
                        }
                        MembershipFreeTools()
                    }
                    if household.membershipSession == nil {
                        PrivateListSharingGuide()
                        FamilyPermissionGuideLink()
                            .frame(minHeight: 44)
                    }
                    MembershipLegalLinks(configuration: .fromBundle())
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    freeButton.membershipExit()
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

    @ViewBuilder private var catalog: some View {
        if scenePhase == .active, let offer = catalogOffer, offer.canQuoteNewSubscription() {
            MembershipPlanPanel {
                Text(String(format: mtr("%@ per year"), offer.displayPrice))
                    .font(.title.bold()).monospacedDigit()
                    .accessibilityIdentifier("membership.catalogPrice")
                Text(mtr("Open your household to check whether you can subscribe at this App Store price."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
        } else if checkingCatalog {
            ProgressView(mtr("Checking the App Store price…"))
        } else {
            MembershipNotice {
                if let offer = catalogOffer {
                    Text(offer.storefrontCountryCode == "MEX"
                         ? mtr("Free planning is available in Mexico. Open your household to check your planning access.")
                         : mtr("New annual subscriptions are unavailable on this storefront. You can keep planning for free."))
                        .accessibilityIdentifier("membership.storefrontGuidance")
                } else {
                    Text(household.membershipEntryRoute.priceGuidance)
                        .accessibilityIdentifier("membership.priceGuidance")
                    if MembershipConfiguration.fromBundle().isReady { retryCatalogPrice }
                }
            }
        }
    }

    private var householdEntry: some View {
        VStack(alignment: .leading, spacing: 14) {
            MembershipIntro(origin: origin)
            catalog
            if household.membershipEntryRoute != .unavailable {
                MembershipPlanPanel {
                    accessLink(.invitation)
                    Divider()
                    accessLink(.restore)
                }
                adultSetup()
            }
            if origin != .example { MembershipSampleLink().buttonStyle(DinnerPress()) }
            MembershipAccessNotes()
            MembershipFreeTools()
            HouseholdToolsGuide()
        }
    }

    private func accessLink(_ task: MembershipAccessTask) -> some View {
        NavigationLink {
            MembershipAccessGuide(household: household, task: task) { adultSetup(from: task) }
        } label: {
            MembershipRoute(title: task.title, detail: task.detail,
                            symbol: task == .invitation ? "person.badge.plus" : "arrow.clockwise",
                            tint: task == .invitation ? DinnerTint.sage : DinnerTint.honey)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(task == .restore ? "membership.alreadyPaid" : "membership.adultInvitation")
    }

    @ViewBuilder private func adultSetup(from guide: MembershipAccessTask? = nil) -> some View {
        switch household.membershipEntryRoute {
        case .signIn:
            householdSetup(mtr("Sign in to Household"), from: guide).buttonStyle(PrimaryAction())
        case .chooseHousehold:
            householdSetup(mtr("Choose a household"), from: guide).buttonStyle(PrimaryAction())
        case .savedAccountOnly:
            householdSetup(mtr("Saved adult account options"), from: guide).buttonStyle(MembershipReturnButtonStyle())
        case .unavailable:
            EmptyView()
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

    private func householdSetup(_ title: String, from guide: MembershipAccessTask?) -> some View {
        Group {
            // Keep a view-based guide on the stack when the adult returns from setup.
            if usesSettingsPath && guide == nil {
                NavigationLink(title, value: HouseholdSettingsDestination.adultSetup)
            } else {
                NavigationLink(title) {
                    HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true,
                                          adultSetupOnly: true, restoringMembership: guide == .restore)
                }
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
