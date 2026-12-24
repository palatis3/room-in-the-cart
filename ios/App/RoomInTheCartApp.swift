import CoreDomain
import SwiftUI
import DeviceSurfaces

private struct PrivatePantryRetryKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}
extension EnvironmentValues {
    var privatePantryRetry: (@MainActor () -> Void)? {
        get { self[PrivatePantryRetryKey.self] }
        set { self[PrivatePantryRetryKey.self] = newValue }
    }
}

#if DEBUG && (CONTRIBUTOR_CAPTURE_UI_FIXTURE || DINNER_DECISION_UI_FIXTURE)
// The dedicated test build supplies its isolated @main from UITestSupport.
#else
@main struct RoomInTheCartApp: App {
    @UIApplicationDelegateAdaptor private var notificationDelegate: SurfaceNotificationDelegate
    init() {
        #if RELEASE && APP_SIGNPOST_CAPTURE_CONTROL && targetEnvironment(simulator)
        RITCAppCaptureProbe.install()
        #endif
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--ui-testing"), args.contains("--test-shopping-add-intent") {
            Task { @MainActor in
                let intent = AddGroceryItemIntent()
                intent.wording = "2 kg rice"
                _ = try? await intent.perform()
            }
        }
        #endif
        // Keep inactive navigation labels legible against both system bar appearances.
        UITabBar.appearance().unselectedItemTintColor = UIColor(named: "secondary") ?? .secondaryLabel
    }
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if Set(["--ui-testing", "--household-trip-fixture"]).isSubset(of: ProcessInfo.processInfo.arguments) {
                HouseholdTripFixture(notificationDelegate: notificationDelegate)
            } else if Set(["--ui-testing", "--meal-language-fixture"]).isSubset(of: ProcessInfo.processInfo.arguments) {
                MealLanguageFixture()
            } else { primaryWindow }
            #else
            primaryWindow
            #endif
        }
    }

    @ViewBuilder private var primaryWindow: some View {
        if #available(iOS 26.2, *), Bundle.main.object(forInfoDictionaryKey: "RITCRegionalAgeCheckEnabled") as? String == "YES" {
            RegionalAgeCheckWindow { approvedURL, access in
                GroceryWindow(notificationDelegate: notificationDelegate, approvedURL: approvedURL, accountAccess: access)
            }
        } else {
            GroceryWindow(notificationDelegate: notificationDelegate)
        }
    }
}

#endif

@MainActor private final class PrivatePantryRuntime: ObservableObject {
    static let mutationGate = PantryMutationGate()
    private var identity: CapturePrivateIdentity?
    private var generation = UUID()

    func update(_ next: CapturePrivateIdentity?) {
        if identity != next { identity = next; generation = UUID() }
    }

    func authorization(for adult: CapturePrivateIdentity, access: WorkspaceAccess, household: HouseholdModel,
                       child: GuardianChildCoordinator) -> @MainActor () -> Bool {
        let original = generation
        return { [weak self, weak access, weak household, weak child] in
            guard let self, let access, let household, let child else { return false }
            return self.identity == adult && self.generation == original && !child.presented &&
                household.projection?.grantId == nil && CapturePrivateIdentity.current(access: access, household: household) == adult
        }
    }
}

/// Observe activation in the window that receives widget and shortcut URLs.
struct GroceryWindow: View {
    let notificationDelegate: SurfaceNotificationDelegate
    @StateObject private var model = AppModel()
    @StateObject private var ledger = LedgerModel(inventoryProjectionsEnabled: true, mutationGate: PrivatePantryRuntime.mutationGate, usesLivePantry: true)
    @StateObject private var pickup = PickupModel(mutationGate: PrivatePantryRuntime.mutationGate, usesLivePantry: true)
    @StateObject private var household: HouseholdModel

    @State private var invitedDinner: InvitedDinnerLink?
    @State private var publicDinner: PublicDinnerLink?
    private let approvedURL: Binding<URL?>?
    init(notificationDelegate: SurfaceNotificationDelegate, household: HouseholdModel? = nil, approvedURL: Binding<URL?>? = nil, accountAccess: HouseholdAccountAccess = .declarationRequired) {
        self.approvedURL = approvedURL
        self.notificationDelegate = notificationDelegate
        _household = StateObject(wrappedValue: household ?? HouseholdModel(accountAccess: accountAccess))
    }
    @StateObject private var access = WorkspaceAccess()
    @StateObject private var membership = MembershipCoordinator()
    @StateObject private var surfaces = DeviceSurfacesComposition()
    @StateObject private var navigation = NavigationRestorationModel()
    @StateObject private var guardianChild = GuardianChildCoordinator()
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var pantryRuntime = PrivatePantryRuntime()
    private enum PermissionScope: Equatable {
        case pantry(PantryVoicePromptScope)
        case recipeCamera(RecipeCameraPromptScope)
        case grocerySpeech(GrocerySpeechPermissionScope)
    }
    @StateObject private var permissionWindow = SystemPermissionWindow<PermissionScope>()
    @State private var pantryOpenAttempt = UUID()
    @State private var failedPantryScope: PantryOpenScope?
    #if DEBUG && targetEnvironment(simulator)
    @StateObject private var recoveryFixture = PrivatePickupRecoveryFixture()
    #endif
    @AppStorage("appearance") private var appearance = "system"
    var body: some View {
        Group {
            if scenePhase != .active && access.isProtected && !retainsPermissionPrompt {
                Theme.canvas.ignoresSafeArea()
            } else {
                root
                    .opacity(retainsPermissionPrompt ? 0 : 1)
                    .allowsHitTesting(!retainsPermissionPrompt)
                    .accessibilityHidden(retainsPermissionPrompt)
                    .background { if retainsPermissionPrompt { PantryVoicePrivacyCover() } }
            }
        }.environment(\.pantryVoicePrompt, PantryVoicePromptAccess(holdsPresentation: {
            UIApplication.shared.applicationState != .background && permissionWindow.holdsPresentation(voicePromptScope.map(PermissionScope.pantry))
        }, begin: {
            guard let scope = voicePromptScope, pickup.pantryRouteAvailable else { return nil }
            return permissionWindow.begin(.pantry(scope), phase: scenePhase)
        }, nextPermission: { permissionWindow.nextPermission($0) },
           ready: { permissionWindow.recognitionReady($0, appActive: UIApplication.shared.applicationState == .active) },
           cancel: { permissionWindow.cancel($0) }))
        .modifier(DinnerPrepAlertRuntime(ledger: ledger, pickup: pickup, access: access, household: household, child: guardianChild))
        .modifier(PantryDigestRuntime(pickup: pickup, ledger: ledger, access: access, household: household, child: guardianChild,
                                      retainedScope: { retainedPantryDigestScope }))
            .environment(\.pantryDigestPermissionPrompt, digestPermissionPrompt)
            .environment(\.recipeCameraPermissionPrompt, recipeCameraPermissionPrompt)
            .environment(\.grocerySpeechPermission, grocerySpeechPermission)
            .environment(\.pickupLedger, ledger)
            .environment(\.offersDuplicateAssistance, true)
            .environment(\.privatePantryRetry, pantryRetry)
            .sheet(item: $publicDinner) { link in
                if !guardianChild.presented { PublicDinnerReader(link: link) }
            }
            .sheet(item: $invitedDinner) { link in
                if !guardianChild.presented {
                    NavigationStack {
                        InvitedDinnerLanding(household: household, link: link)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(ht("Close")) { invitedDinner = nil }
                                }
                            }
                    }
                }
            }
            .modifier(StapleProductsRuntime())
            .environmentObject(model)
            .environmentObject(ledger).environmentObject(pickup)
            .environmentObject(household).environment(\.cookingHandoffHousehold, household).environmentObject(access)
            .environmentObject(membership).environmentObject(surfaces).environmentObject(navigation)
            .environmentObject(guardianChild)
            .environment(\.guardianChildCoordinator, guardianChild)
            .tint(Theme.action)
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
            .task {
                if guardianChild.presented {
                    guardianChild.enforcePrivacyBoundary(adult: household, access: access, surfaces: surfaces)
                } else if !access.unlocked { surfaces.background() }
                navigation.bind(app: model, ledger: ledger, household: household, access: access)
                pickup.bindCookLedger(ledger)
                membership.bind(to: household)
                surfaces.bind(ledger: ledger, pickup: pickup, household: household, access: access,
                              sceneActive: scenePhase == .active && !guardianChild.presented)
                let child = guardianChild, routing = navigation, deviceSurfaces = surfaces
                notificationDelegate.bind { [weak child, weak routing, weak deviceSurfaces] handle in
                    guard child?.presented == false else { return }
                    routing?.preferIncomingLink()
                    deviceSurfaces?.receiveReminderTap(handle)
                }
                if guardianChild.presented { await guardianChild.resume() }
                else { await openAdultWorkspace() }
            }
            .modifier(GroceryURLDelivery(approvedURL: approvedURL) { url in
                guard !guardianChild.presented else { return }
                let scheme = Bundle.main.object(forInfoDictionaryKey: SurfaceInfo.schemeKey) as? String
                if let link = PublicDinnerLink(url: url, scheme: scheme) {
                    publicDinner = link
                } else if let link = InvitedDinnerLink(url: url, scheme: scheme) {
                    invitedDinner = link
                } else { navigation.preferIncomingLink(); surfaces.handle(url: url) }
            })
            .onChange(of: surfaces.destination?.id) { _, _ in
                // App Intents can arrive without a URL, before the adult workspace is ready.
                // Anchor the sheet only once its authorized grocery destination is available.
                switch surfaces.destination {
                case .shopping, .capture: navigation.preferIncomingLink()
                default: break
                }
            }
            .sheet(item: Binding(get: { scenePhase == .active && !guardianChild.presented ? surfaces.destination : nil },
                                 set: { surfaces.destination = $0 })) { destination in
                NavigationStack {
                    DeviceSurfacesDestination(composition: surfaces, destination: destination,
                                              ledger: ledger, pickup: pickup, household: household)
                }.environment(\.pickupLedger, ledger)
                    .modifier(StapleProductsRuntime())
                    .environment(\.guardianChildCoordinator, guardianChild)
                    .environmentObject(model)
                    .environmentObject(ledger).environmentObject(pickup)
                    .environmentObject(household).environment(\.cookingHandoffHousehold, household).environmentObject(access)
                    .environmentObject(membership).environmentObject(surfaces).environmentObject(navigation)
            }
            .modifier(HouseholdWorkspaceProtection(household: household, access: access))
            .onDisappear { membership.stop(); household.lock() }
            .onChange(of: privatePantryIdentity) { previous, identity in
                pantryRuntime.update(identity)
                if previous != nil { pickup.suspendPrivatePantry() }
            }
            .task(id: scenePhase) {
                if scenePhase == .active {
                    try? await PrivateReceiptInbox.expireOnForeground()
                    await GuestErrandVault.expireOnForeground()
                }
            }
            .task(id: scenePhase == .active ? membership.model?.renewal : nil) {
                guard scenePhase == .active, let model = membership.model, let renewal = model.renewal else { return }
                await model.renewWhileActive(renewal)
            }
            .task(id: pantryOpenScope) { await openPrivatePantry(pantryOpenScope) }
            .onChange(of: household.joinedDinnerDestination) { _, invite in
                if !guardianChild.presented, let invite { invitedDinner = InvitedDinnerLink(id: invite) }
            }
            .onChange(of: household.deviceReminderPersona) { _, _ in surfaces.scopeChanged() }
            .onChange(of: guardianChild.presented) { _, childActive in
                if childActive {
                    ledger.clearReceiptRequests()
                    publicDinner = nil
                    invitedDinner = nil
                    navigation.suspend()
                    guardianChild.enforcePrivacyBoundary(adult: household, access: access, surfaces: surfaces)
                }
            }
            .onChange(of: access.unlocked) { _, unlocked in
                if !unlocked { ledger.clearReceiptRequests() }
                if unlocked && !guardianChild.presented { Task { await openAdultWorkspace() } }
            }
            .onChange(of: scenePhase) { _, phase in
                permissionWindow.sceneChanged(phase)
                if phase == .background {
                    ledger.clearReceiptRequests()
                    guardianChild.suspend()
                    navigation.suspend(); surfaces.background(); access.background(); household.lock()
                }
                if phase == .active {
                    if guardianChild.presented {
                        guardianChild.enforcePrivacyBoundary(adult: household, access: access, surfaces: surfaces)
                        Task { await guardianChild.resume() }
                    } else {
                        navigation.resume(); membership.foreground()
                        Task { await openAdultWorkspace() }
                    }
                }
            }
    }
    @ViewBuilder private var root: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--receipt-file-source-fixture") {
            ReceiptFileSourceFixture()
        } else if recoveryFixture.requested && recoveryFixture.phase != .ready {
            if recoveryFixture.phase == .failed { Text(verbatim: "Recovery fixture setup failed") }
            else { ProgressView() }
        } else { RootView() }
        #else
        RootView()
        #endif
    }

    private var voicePromptScope: PantryVoicePromptScope? {
        guard UIApplication.shared.isProtectedDataAvailable, !guardianChild.presented, household.projection?.grantId == nil,
              let adult = CapturePrivateIdentity.current(access: access, household: household),
              let origin = pickup.sourceWorkspaceID, let ledgerOrigin = ledger.sourceWorkspaceID, !ledger.hasPendingLedgerDeletion else { return nil }
        // Inventory and the shopping ledger have independent database origins.
        return PantryVoicePromptScope(adult: adult, origin: origin, ledger: ledgerOrigin, generation: pickup.privatePantryGeneration)
    }

    private var grocerySpeechScope: GrocerySpeechPermissionScope? {
        guard UIApplication.shared.isProtectedDataAvailable, !guardianChild.presented, household.projection?.grantId == nil,
              let adult = CapturePrivateIdentity.current(access: access, household: household), ledger.ready,
              let workspace = ledger.sourceWorkspaceID, !ledger.hasPendingLedgerDeletion else { return nil }
        return GrocerySpeechPermissionScope(adult: adult, workspace: workspace, shop: ledger.shop?.id, generation: access.generation)
    }

    private var grocerySpeechPermission: PantryNotificationPresenter? {
        guard let original = grocerySpeechScope else { return nil }
        return { request in
            try await permissionWindow.request(in: .grocerySpeech(original), phase: scenePhase,
                currentScope: { grocerySpeechScope.map(PermissionScope.grocerySpeech) },
                appActive: { UIApplication.shared.applicationState == .active }, request: request)
        }
    }

    private var digestPermissionPrompt: PantryDigestPermissionPrompt? {
        guard let original = voicePromptScope else { return nil }
        return PantryDigestPermissionPrompt(scope: .init(origin: original.origin, identity: original.adult)) { request in
            try await permissionWindow.request(in: .pantry(original), phase: scenePhase,
                currentScope: { voicePromptScope.map(PermissionScope.pantry) }, appActive: { UIApplication.shared.applicationState == .active },
                request: request)
        }
    }

    private var recipeCameraScope: RecipeCameraPromptScope? {
        .current(ledger: ledger, access: access, household: household, childPresented: guardianChild.presented)
    }

    private var recipeCameraPermissionPrompt: RecipeCameraPermissionPrompt? {
        guard let original = recipeCameraScope else { return nil }
        return RecipeCameraPermissionPrompt(scope: original, present: { request in
            try await permissionWindow.request(in: .recipeCamera(original), phase: scenePhase,
                currentScope: { recipeCameraScope.map(PermissionScope.recipeCamera) },
                appActive: { UIApplication.shared.applicationState == .active }, request: request)
        }, holdsPresentation: {
            UIApplication.shared.applicationState != .background && recipeCameraScope == original &&
                permissionWindow.holdsPresentation(.recipeCamera(original))
        })
    }

    private var retainsPermissionPrompt: Bool {
        guard permissionWindow.token != nil, scenePhase == .inactive else { return false }
        return permissionWindow.retains(grocerySpeechScope.map(PermissionScope.grocerySpeech), phase: scenePhase) ||
            permissionWindow.retains(voicePromptScope.map(PermissionScope.pantry), phase: scenePhase) ||
            permissionWindow.retains(recipeCameraScope.map(PermissionScope.recipeCamera), phase: scenePhase)
    }

    private var retainedPantryDigestScope: PantryDigestScope? {
        guard let scope = voicePromptScope, permissionWindow.retains(.pantry(scope), phase: scenePhase) else { return nil }
        return .init(origin: scope.origin, identity: scope.adult)
    }

    private var privatePantryIdentity: CapturePrivateIdentity? {
        guard scenePhase == .active || retainsPermissionPrompt, !guardianChild.presented, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }

    private struct PantryOpenScope: Equatable {
        let adult: CapturePrivateIdentity?
        let ledgerReady: Bool
        let ledgerOrigin: UUID?
        let attempt: UUID
    }
    private var pantryOpenScope: PantryOpenScope {
        PantryOpenScope(adult: privatePantryIdentity, ledgerReady: ledger.ready, ledgerOrigin: ledger.sourceWorkspaceID, attempt: pantryOpenAttempt)
    }
    private var pantryRetry: (@MainActor () -> Void)? {
        guard let failed = failedPantryScope, failed == pantryOpenScope, failed.adult != nil,
              !ledger.hasPendingLedgerDeletion, !pickup.pantryRestartAvailable, !pickup.pantryCleanupPending else { return nil }
        return {
            guard failed == pantryOpenScope, privatePantryIdentity == failed.adult else { return }
            failedPantryScope = nil
            pantryOpenAttempt = UUID()
        }
    }
    private func recordPantryFailure(_ expected: PantryOpenScope) {
        guard !Task.isCancelled, expected == pantryOpenScope, expected.adult != nil,
              !ledger.hasPendingLedgerDeletion, !pickup.pantryRestartAvailable, !pickup.pantryCleanupPending else { return }
        failedPantryScope = expected
    }
    @MainActor private func openPrivatePantry(_ scope: PantryOpenScope) async {
        guard !Task.isCancelled else { return }
        failedPantryScope = nil
        pantryRuntime.update(scope.adult)
        guard let identity = scope.adult else { return }
        Diagnostics.record(.pantryScopeEntered)
        if !scope.ledgerReady {
            if !ledger.hasPendingLedgerDeletion { await ledger.open() }
            if !ledger.ready && !ledger.opening {
                Diagnostics.record(.pantryLedgerOpeningFailed)
                recordPantryFailure(scope)
            }
            return  // Publishing ready starts a new task bound to the opened ledger.
        }
        let current = pantryRuntime.authorization(for: identity, access: access, household: household, child: guardianChild)
        let prompt = permissionWindow
        let authorize = { @MainActor in
            current() && prompt.allowsPantryAction(appActive: UIApplication.shared.applicationState == .active)
        }
        guard authorize(), !Task.isCancelled, ledger.sourceWorkspaceID == scope.ledgerOrigin else { return }
        do {
            let persona = ReceiptAcquisition.identity(["private-receipt-aliases", identity.actorID.uuidString,
                identity.subject ?? "", identity.householdID ?? "", identity.memberID ?? ""])
            let draftOwner = ReceiptAcquisition.identity(["private-receipt-drafts", persona.uuidString, identity.role ?? "local"])
            try await pickup.bindPrivatePantry(ledger: ledger, receiptAliasPersona: persona, receiptDraftOwner: draftOwner,
                privateDinnerActorID: identity.subject == nil && identity.householdID == nil ? identity.actorID : nil, authorize: authorize)
            if !pickup.ready { await pickup.load() }
            if pickup.pantryRouteAvailable { Diagnostics.record(.pantryRouteReady) }
            else if !pickup.pantryRestartAvailable {
                Diagnostics.record(.pantryRouteUnavailable)
                recordPantryFailure(scope)
            }
            #if DEBUG && targetEnvironment(simulator)
            if authorize() { await recoveryFixture.prepare(ledger: ledger, pickup: pickup) }
            #endif
        } catch {
            guard authorize(), !Task.isCancelled else { return }
            recordPantryFailure(scope)
            Diagnostics.record(.pantryBindingUnavailable)
            pickup.error = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
        }
    }

    @MainActor private func openAdultWorkspace() async {
        guard scenePhase == .active, !guardianChild.presented, access.unlocked else { return }
        if !model.ready { await model.open() }
        guard !guardianChild.presented, access.unlocked else { return }
        if !ledger.ready { await ledger.open() }
        guard scenePhase == .active, !guardianChild.presented, access.unlocked else { return }
        navigation.resume()
        await surfaces.foreground()
    }
}

struct RootView: View {
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var guardianChild
    var body: some View {
        if let guardianChild {
            GuardianBoundaryRoot(coordinator: guardianChild) { adultRoot }
        } else { adultRoot }
    }
    @ViewBuilder private var adultRoot: some View {
        if household.usesScopedHouseholdRoot {
            NavigationStack { HouseholdSettingsView(model: household) }
        } else if !access.unlocked {
            WorkspaceUnlockView(access: access, household: household, childExitNotice: guardianChild?.message)
        } else { tabs }
    }
    private var tabs: some View { RestorableAdultTabs() }
}

private struct GuardianBoundaryRoot<AdultRoot: View>: View {
    @ObservedObject var coordinator: GuardianChildCoordinator
    let adultRoot: () -> AdultRoot
    var body: some View {
        if coordinator.presented { GuardianChildRootView(coordinator: coordinator) }
        else { adultRoot() }
    }
}

private extension PickupModel {
    var pantryCleanupPending: Bool {
        guard let stores = pantryErasureStores else { return false }
        return PantryErasureCoordinator.hasPendingCleanup(in: stores.configuration.erasureJournalDirectory,
                                                         originID: stores.inventory.workspaceID)
    }
}

/// A tab can be selected while the private stores are opening or the pantry is retired.
struct AdultPantryTab: View {
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.pantryVoicePrompt) private var voicePrompt
    @Environment(\.privatePantryRetry) private var retry

    var body: some View {
        Group {
            if pickup.pantryRouteAvailable || voicePrompt?.holdsPresentation() == true {
                PantrySetupView(pickup: pickup, ledger: ledger)
            } else if pickup.pantryRestartAvailable {
                WorkingForm { PantryRestartButton(pickup: pickup) }
                    .navigationTitle(quickGroceryText("Pantry"))
            } else if let retry {
                WorkingForm {
                    Button(pantryText("Retry opening My Pantry"), action: retry)
                        .accessibilityIdentifier("pantry.retryOpen")
                }.navigationTitle(quickGroceryText("Pantry"))
            } else if household.projection?.grantId == nil,
                      CapturePrivateIdentity.current(access: access, household: household) != nil {
                if ledger.hasPendingLedgerDeletion || pickup.pantryCleanupPending {
                    WorkingForm {
                        Text(quickGroceryText("Finish the pending cleanup in History to reopen this workspace."))
                        RecordsRecoveryLink(accessibilityID: "pantry.recovery")
                    }.navigationTitle(quickGroceryText("Pantry"))
                } else {
                    ProgressView(quickGroceryText("Opening Pantry…"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Theme.canvas).navigationTitle(quickGroceryText("Pantry"))
                }
            } else {
                WorkingForm {
                    Section {
                        Text(pantryText("Your private pantry stays on this iPhone. Open Household to continue with your account."))
                            .fixedSize(horizontal: false, vertical: true)
                        NavigationLink {
                            HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true)
                        } label: {
                            Label(ht("Household"), systemImage: "person.2")
                        }
                        .accessibilityIdentifier("pantry.openHousehold")
                    }
                }
                .navigationTitle(quickGroceryText("Pantry"))
            }
        }
    }
}

struct ShopView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.privatePantryRetry) private var retryPrivatePantry
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var surfaces: DeviceSurfacesComposition
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var navigation: NavigationRestorationModel
    private struct InStoreSelection: Identifiable { let id: UUID }
    @State private var inStoreShop: InStoreSelection?
    @State private var shopWithListLink: UUID?
    private static let moreToolsID = "shop.moreTools"
    private static let householdSettingsID = "shop.familySharing"
    @State private var settingsEntry: SettingsEntry?
    @State private var showingMoreTools = false
    @State private var expandedToolsHeight: CGFloat = 0
    @State private var showingSharedTextDrafts = false
    @State private var showingStandingList = false
    @State private var showingFirstList = false
    private struct ExistingBatch: Identifiable {
        let id: UUID
        let workspace: UUID
        let identity: CapturePrivateIdentity
    }
    @State private var existingBatch: ExistingBatch?
    private struct PantryVisit: Identifiable {
        let id = UUID()
        let destination: PantrySetupView.Destination
    }
    @State private var pantryVisit: PantryVisit?
    @Environment(\.pantryVoicePrompt) private var pantryVoicePrompt
    @EnvironmentObject private var pickup: PickupModel
    var body: some View {
        VStack(spacing: 0) {
            // Keep scrolled actions outside the native navigation bar’s accessibility bounds.
            Theme.canvas.frame(height: 1).accessibilityHidden(true)
            ScrollViewReader { reader in
                shopContent
                    .onChange(of: expandedToolsHeight) { previous, height in
                        guard previous == 0, height > 0 else { return }
                        // Start at the disclosure so the first tools and the
                        // way back stay together, even with a short panel.
                        if typeSize.isAccessibilitySize {
                            reader.scrollTo(Self.householdSettingsID, anchor: .center)
                        } else {
                            reader.scrollTo(Self.moreToolsID, anchor: .top)
                        }
                    }
            }
            .clipped()
            // Reserve space above bottom navigation while the scroll view
            // takes its size directly from the available navigation content.
            Theme.canvas.frame(height: 8)
                .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                .accessibilityHidden(true)
        }
        .modifier(QuickGroceryKeyboardInset())
        .workingSurface().navigationTitle(tr("Shop")).navigationBarTitleDisplayMode(.inline)
            .settingsButton(presentation: $settingsEntry)
            .navigationDestination(isPresented: $showingSharedTextDrafts) {
                DeviceSurfacesEntry(composition: surfaces, sharedTextOnly: true)
            }
            .task { await model.refresh() }
            .sheet(item: $inStoreShop) { shop in
                PrivateShoppingSheet(model: ledger) {
                    InStoreShoppingView(model: ledger, shopID: shop.id) { selected in
                        guard inStoreShop?.id == shop.id, navigation.selection == .shop,
                              navigation.shopPath.isEmpty, let workspace = ledger.sourceWorkspaceID else { return }
                        inStoreShop = nil
                        navigation.setPath([.shoppingList(actorID: access.localActorID, workspaceID: workspace, shopID: selected)], for: .shop)
                    }
                }
            }
            .sheet(item: $pantryVisit) { visit in
                NavigationStack {
                    PantrySetupView(pickup: pickup, ledger: ledger, destination: visit.destination)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ht("Close")) { pantryVisit = nil }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingStandingList) {
                PrivateShoppingSheet(model: ledger) { StandingListView(model: ledger) }
            }
            .sheet(item: $existingBatch) { target in
                PrivateShoppingSheet(model: ledger) {
                    if batchIsCurrent(target) {
                        LedgerImportView(model: ledger, shopID: target.id, opensListAfterSave: true,
                            authorizeEntry: { batchIsCurrent(target) }) { savedID in
                            guard batchIsCurrent(target), savedID == target.id else { return }
                            existingBatch = nil
                            navigation.setPath([.shoppingList(actorID: access.localActorID, workspaceID: target.workspace, shopID: savedID)], for: .shop)
                        }
                    } else {
                        ContentUnavailableView(ledgerText("Draft unavailable"), systemImage: "lock",
                            description: Text(ledgerText("Reopen the private shopping list to check the current workspace.")))
                    }
                }
            }
            .sheet(isPresented: $showingFirstList) {
                NavigationStack {
                    FirstListEntry(model: ledger, opensListAfterSave: true) { id in
                        guard access.unlocked, ledger.shop?.id == id, let workspace = ledger.sourceWorkspaceID else { return }
                        showingFirstList = false
                        navigation.setPath([.shoppingList(actorID: access.localActorID, workspaceID: workspace, shopID: id)], for: .shop)
                    }
                }
            }
    }

    private func openBatch() {
        if let id = ledger.shop?.id, let workspace = ledger.sourceWorkspaceID,
           let identity = CapturePrivateIdentity.current(access: access, household: household) {
            existingBatch = ExistingBatch(id: id, workspace: workspace, identity: identity)
        } else if ledger.shop == nil { showingFirstList = true }
    }

    private func batchIsCurrent(_ target: ExistingBatch) -> Bool {
        UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active &&
            ledger.firstListStore != nil && ledger.sourceWorkspaceID == target.workspace && ledger.shop?.id == target.id &&
            child?.presented != true && household.projection?.grantId == nil &&
            CapturePrivateIdentity.current(access: access, household: household) == target.identity
    }

    private func openInStore(_ shopID: UUID) {
        guard ledger.shop?.id == shopID, ledger.ready, !ledger.hasPendingLedgerDeletion else { return }
        inStoreShop = InStoreSelection(id: shopID)
    }

    private var shopContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    LedgerQuickGroceryEntry(model: ledger, prominent: true, openBatch: openBatch, openInStore: openInStore)
                        .onPreferenceChange(ShopListLinkProvided.self) { shopWithListLink = $0 }
                    if let shop = ledger.shop, shopWithListLink != shop.id {
                        RestorableShoppingListLink {
                            Label(quickGroceryText("View shopping list"), systemImage: "list.bullet").frame(minHeight: 44)
                        }
                    }
                }
                if ledger.shop == nil || ledger.firstListStore == nil {
                    // An offer can outlive availability of the inline draft editor.
                    ShopTripAction(shop: ledger.shop, progress: nil, openInStore: openInStore)
                }
                FamilyInboxContextLink()
                // On the empty list, separate writing and dictation from the
                // tools below. Populated lists already have a preview here.
                if ledger.shop == nil && !typeSize.isAccessibilitySize {
                    Divider().padding(.vertical, 6)
                }
                shopTools
                if let saved = [ledger.savedAt, pickup.journeys.first?.savedAt, model.records.first?.savedAt].compactMap({ $0 }).max() {
                    Text(tr("Last local save") + " · " + saved.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(Theme.secondary).accessibilityIdentifier("shop.localSave")
                }
                if !household.locked, let shared = household.sharedShop { ShopSyncStatus(model: shared) }
                if let error = model.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.error)
                    Button(tr("Try again")) { Task { await model.open(); await model.refresh() } }.frame(minHeight: 44)
                }
                if !model.records.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(recordsText("Comparisons on this iPhone")).marketJournalTitle(.title2)
                        VStack(spacing: 0) {
                            ForEach(model.records.prefix(5), id: \.id) { record in
                                SavedRow(record: record, showsDeviceLabel: false, showsPack: true)
                                    .padding(.vertical, 6)
                                if record.id != model.records.prefix(5).last?.id { Divider() }
                            }
                        }
                        .padding(.horizontal, 14)
                        .background { toolPanelBackground }
                    }
                }
            }.frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20).padding(.top, 16)
                .padding(.bottom, showingMoreTools ? 24 : 16)
        }.accessibilityIdentifier("shopContentScroll")
            .shoppingSaveProgress(ledger.saving && ledger.error == nil)
    }

    /// A draft or an in-store pick makes receipt entry useful. Neither is proof of purchase.
    private var showReceiptsWithPrices: Bool {
        guard pickup.pantryRouteAvailable, let shop = ledger.shop else { return false }
        return shop.lines.contains { !$0.isHandled && !$0.isTrashed && $0.inStorePickedAt != nil } ||
            pickup.journeys.contains { $0.id == shop.id && $0.basket != nil }
    }

    private var shopTools: some View {
        VStack(alignment: .leading, spacing: 8) {
            if surfaces.scope != nil, !surfaces.entries.isEmpty {
                Button { showingSharedTextDrafts = true } label: {
                    ShopToolLabel(SurfaceCopy.text("Shared grocery drafts"), "tray.and.arrow.down",
                                  detail: shoppingText("Review groceries sent to this iPhone."))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shop.sharedGroceryDrafts")
            }
            VStack(alignment: .leading, spacing: 0) {
                if ledger.shop == nil {
                    RestorableShoppingListLink {
                        ShopToolLabel(ledgerText("Open shopping list"), "checklist")
                    }
                    Divider()
                }
                NavigationLink { NewComparisonDestination() } label: {
                    ShopToolLabel(tr("Compare pack prices"), "scalemass",
                                  detail: shoppingText("See what you’ll spend and what each unit costs."))
                }.accessibilityIdentifier("newComparison")
                if showReceiptsWithPrices {
                    Divider()
                    receiptShortcut
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .background { toolPanelBackground }
            if ledger.shop != nil {
                FirstListResumeButton(model: ledger, showingEditor: showingFirstList) { showingFirstList = true }
            }
            VStack(alignment: .leading, spacing: 8) {
                DisclosureGroup(isExpanded: $showingMoreTools) { secondaryShopTools } label: {
                    Label(quickGroceryText("More shopping tools"), systemImage: "slider.horizontal.3")
                        .font(.headline).foregroundStyle(Theme.ink)
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: quickGroceryText("More shopping tools"), identifier: Self.moreToolsID))
            }
            .onGeometryChange(for: CGFloat.self) { geometry in
                showingMoreTools ? geometry.size.height : 0
            } action: { height in
                expandedToolsHeight = height
            }
            .id(Self.moreToolsID)
        }
    }

    private var secondaryShopTools: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { settingsEntry = .household } label: {
                ShopToolLabel(quickGroceryText("Household settings"), "person.2",
                              detail: shoppingText("Review household access and planning options."))
            }
            .accessibilityIdentifier(Self.householdSettingsID)
            .id(Self.householdSettingsID)
            Divider()
            if ledger.shop == nil {
                Button { showingStandingList = true } label: {
                    ShopToolLabel(shoppingText("Standing list"), "list.star",
                                  detail: shoppingText("Keep regular buys ready for a future trip."))
                }
                .disabled(!ledger.ready).accessibilityIdentifier("shop.standingList")
                Divider()
            }
            if canReviewPrivateCheckout(ledger: ledger, pickup: pickup) {
                NavigationLink { CheckOneChangeView() } label: {
                    ShopToolLabel(ledger.shop == nil ? CheckOneChangeView.title : tr("Review checkout"), "cart",
                                  detail: ledger.shop == nil ? shoppingText("See how one change affects your pickup total.") : shopText("Check quantities, packs and prices before creating a basket."))
                }.accessibilityIdentifier("shop.checkOneChange")
                Divider()
            }
            if !pickup.journeys.isEmpty {
                NavigationLink { PickupHomeView(model: pickup).environment(\.pickupLedger, ledger) } label: {
                    ShopToolLabel(tr("Pickup, repairs and handoffs"), "shippingbox",
                                  detail: shoppingText("Reopen a pickup, record what arrived or prepare a handoff."))
                }
                Divider()
            }
            NavigationLink { UrgentRepairView(model: pickup).environment(\.pickupLedger, ledger) } label: {
                ShopToolLabel(UrgentRepairView.entryTitle, "fork.knife",
                              detail: shoppingText("Find another way to finish the meal."))
            }.accessibilityIdentifier("urgentRepairShortcut")
            if pickup.pantryRouteAvailable || pantryVoicePrompt?.holdsPresentation() == true || pickup.pantryRestartAvailable || retryPrivatePantry != nil {
                Divider()
                pantryShortcut
            }
            if pickup.pantryRouteAvailable && !showReceiptsWithPrices {
                Divider()
                receiptShortcut
            }
            Divider()
            NavigationLink { DeviceSurfacesEntry(composition: surfaces) } label: {
                ShopToolLabel(SurfaceCopy.text("Device shortcuts"), "iphone",
                              detail: shoppingText("Use widgets and shortcuts on this iPhone."))
            }.accessibilityIdentifier("deviceShortcuts")
        }
        .padding(.horizontal, 12)
        .background { toolPanelBackground }
        .buttonStyle(.plain)
    }

    private var toolPanelBackground: some View {
        let outline = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return outline.fill(Theme.surface)
            .overlay { outline.strokeBorder(contrast == .increased ? Theme.controlEdge : Theme.divider) }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    @ViewBuilder private var receiptShortcut: some View {
        if #available(iOS 18, *), household.projection?.canBrowseHouseholdTonight != true {
            NavigationLink { PantrySetupView(pickup: pickup, ledger: ledger, destination: .receipts) } label: {
                receiptLabel
            }.accessibilityIdentifier("shop.receipts")
        } else {
            Button { pantryVisit = PantryVisit(destination: .receipts) } label: { receiptLabel }
                .accessibilityIdentifier("shop.receipts")
        }
    }

    private var receiptLabel: some View {
        ShopToolLabel(pantryText("Receipt history"), pantryReceiptSymbol,
                      detail: shopText("Add a receipt or reopen a private draft."))
    }

    @ViewBuilder private var pantryShortcut: some View {
        if pickup.pantryRouteAvailable || pantryVoicePrompt?.holdsPresentation() == true {
            if #available(iOS 18, *), household.projection?.canBrowseHouseholdTonight != true {
                NavigationLink { PantrySetupView(pickup: pickup, ledger: ledger) } label: {
                    ShopToolLabel(pantryText("My Pantry"), "cabinet", detail: shoppingText("Check what you already have at home."))
                }.accessibilityIdentifier("shop.myPantry")
            } else {
                // iOS 17 needs a separate presentation when Shop observes pantry setup.
                Button { pantryVisit = PantryVisit(destination: .home) } label: { ShopToolLabel(pantryText("My Pantry"), "cabinet", detail: shoppingText("Check what you already have at home.")) }
                    .accessibilityIdentifier("shop.myPantry")
            }
        } else if pickup.pantryRestartAvailable {
            PantryRestartButton(pickup: pickup)
        } else if let retryPrivatePantry {
            Button(pantryText("Retry opening My Pantry"), action: retryPrivatePantry)
                .frame(minHeight: 44).accessibilityIdentifier("shop.retryMyPantry")
        }
    }
}

/// This stays near the active list, ahead of the rows. Offers and placed orders
/// take priority over picking, even after the final grocery has been checked.
struct ShopTripAction: View {
    let shop: ShoppingLedger?
    let progress: ShopPickingProgress?
    let openInStore: (UUID) -> Void
    @EnvironmentObject private var pickup: PickupModel

    private func pickupDestination<Content: View>(_ id: UUID, @ViewBuilder content: () -> Content) -> some View {
        Group {
            if pickup.selectedID == id { content() }
            else { ProgressView() }
        }
        .onAppear { pickup.selectedID = id }
    }

    @ViewBuilder var body: some View {
        if let shop {
            if !shop.basis.branch.isEmpty {
                Label(shop.basis.branch, systemImage: "storefront").font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let slot = shop.basis.slot, let zone = TimeZone(identifier: shop.basis.timeZoneIdentifier) {
                Text(slot.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)) + " · " + zone.identifier)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if let closed = pickup.journeys.first(where: { $0.id == shop.id })?.closedAt {
                Text(pTr("Closed") + " · " + closed.formatted(date: .abbreviated, time: .shortened))
            } else if let journey = pickup.resumableJourney(for: shop.id) {
                if shop.basis.slot == nil, let slot = journey.context?.slot, !slot.isEmpty {
                    Text(pTr("Pickup or delivery slot") + " · " + slot).font(.subheadline)
                }
                tripAction(journey, shop: shop)
            } else { resumeList(shop) }
        } else if let journey = pickup.resumableJourney(for: nil), !journey.offers.isEmpty {
            tripAction(journey, shop: nil)
        }
    }

    private func tripAction(_ journey: PickupJourney, shop: ShoppingLedger?) -> some View {
        let now = Date()
        let changes = journey.offers.map(\.deadline.cutoff) + (journey.pickup?.receipts.map(\.receivedAt) ?? [])
        return TimelineView(.explicit([now] + changes.filter { $0 > now }.sorted())) { context in
            if let offer = journey.nextUnfilledOffer(at: context.date) {
                let expired = context.date >= offer.deadline.cutoff
                VStack(alignment: .leading, spacing: 8) {
                    Text(pTr(expired ? "Await pickup · fill still unknown" : "Decision pending before cutoff"))
                        .font(.headline).accessibilityIdentifier("shop.resumeOfferStatus")
                    Text(offer.replacement)
                    Text(pTr("Cutoff") + " · " + pickupOfferCutoffText(offer) + " · " + offer.deadline.timeZoneID)
                        .accessibilityIdentifier("shop.resumeOfferCutoff")
                    NavigationLink(pTr(expired ? "Record what came home" : "Review a store offer")) {
                        pickupDestination(journey.id) {
                            if expired { PickupArrivalView(model: pickup) }
                            else { PickupOfferView(model: pickup) }
                        }
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("shop.resumeOffer")
                }
            } else if journey.basket?.phase == .frozen {
                VStack(alignment: .leading, spacing: 4) {
                    NavigationLink(pTr("Prepare retailer handoff")) {
                        pickupDestination(journey.id) { PickupHandoffView(model: pickup, shopID: journey.id) }
                    }.buttonStyle(PrimaryAction())
                }
            } else if journey.shouldResumeArrival(at: context.date) {
                VStack(alignment: .leading, spacing: 4) {
                    NavigationLink(pTr("Record what came home")) {
                        pickupDestination(journey.id) { PickupArrivalView(model: pickup) }
                    }.buttonStyle(PrimaryAction())
                }
            } else if let shop, journey.basket?.phase != .reportedPlaced {
                resumeList(shop)
            }
        }
    }

    @ViewBuilder private func resumeList(_ shop: ShoppingLedger) -> some View {
        if let mode = progress?.nextStep {
            let stop = shop.currentStop.name
            if !stop.isEmpty, stop != shop.basis.branch {
                Text(verbatim: shopFormat("Current stop · %@", stop))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { openInStore(shop.id) } label: {
                Label(mode.title, systemImage: mode == .basket ? "basket.fill" : "cart")
            }
            .buttonStyle(PrimaryAction())
            .accessibilityIdentifier(mode.identifier)
        }
    }
}

private struct ShopToolLabel: View {
    let title: String
    let symbol: String
    let detail: String?
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, _ symbol: String, detail: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 8) {
            ShopActionLabel(title, detail: detail, systemImage: symbol)
                .padding(.vertical, 9)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondary)
                .accessibilityHidden(true)
        }
        .opacity(enabled ? 1 : 0.65)
        .contentShape(Rectangle())
        // The navigation link owns the target and the action. Give it a single
        // label instead of nesting a second copy of the text inside the link.
        .accessibilityRepresentation {
            Text(verbatim: title).accessibilityHint(detail ?? "")
        }
    }
}

private struct ShopSyncStatus: View {
    @ObservedObject var model: HouseholdShopModel
    var body: some View {
        if model.authorized, let date = model.lastShopSync {
            Text(tr("Last shared shop sync") + " · " + date.formatted(date: .abbreviated, time: .shortened))
                .font(.footnote).accessibilityIdentifier("shop.householdSync")
        }
    }
}

import LocalStore
struct SavedRow: View {
    let record: SavedComparison
    var showsDeviceLabel = true
    var showsPack = false
    var body: some View {
        RestorableSavedComparisonLink(record: record) { packSummary in
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title.isEmpty ? tr("One item") : record.title)
                    .marketJournalTitle(.headline)
                if showsPack, let packSummary {
                    Text(verbatim: packSummary)
                        .font(.subheadline.weight(.medium)).monospacedDigit()
                        .foregroundStyle(Theme.action)
                }
                Text(record.savedAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if showsDeviceLabel {
                    Label(tr("Saved on this iPhone"), systemImage: "lock")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
        }.accessibilityIdentifier("savedComparison")
    }
}

/// Search stays local to the comparison library. Item names are never sent to a search service.
struct SavedComparisonsFinder: View {
    @ObservedObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var oldestFirst = false

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = model.records.filter { record in
            let name = record.title.isEmpty ? tr("One item") : record.title
            return term.isEmpty || name.localizedStandardContains(term)
        }
        JournalList(sectionSpacing: 14) {
            if matches.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            Text(recordsText(term.isEmpty ? "No saved comparisons yet." : "No saved comparisons match this name."))
                                .marketJournalTitle(.title3)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("records.comparisonSearchEmpty")
                            Spacer(minLength: 0)
                            if !typeSize.isAccessibilitySize { DinnerPear(.search, size: 74) }
                        }
                        if !term.isEmpty {
                            Button { query = "" } label: {
                                JournalActionLabel(recordsText("Show all comparisons"), systemImage: "arrow.uturn.backward")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("records.clearComparisonSearch")
                        }
                    }.padding(.vertical, 8)
                }
            } else {
                Section {
                    ForEach(oldestFirst ? Array(matches.reversed()) : matches) { record in
                        SavedRow(record: record, showsDeviceLabel: false, showsPack: true)
                    }
                } header: {
                    HistoryHeading(recordsText("Comparisons on this iPhone"), symbol: "scalemass")
                }
            }
            if !model.unavailableRecords.isEmpty {
                Text(recordsText("Some comparisons could not be read. You can review them in History."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        }
        .privacySensitive()
        .navigationTitle(recordsText("Saved comparisons"))
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .automatic)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(tr("Item name")))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { NewComparisonDestination() } label: {
                    Label(tr("Compare pack prices"), systemImage: "plus")
                }
                .accessibilityIdentifier("records.newComparison")
            }
            if model.records.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker(recordsText("Sort comparisons"), selection: $oldestFirst) {
                            Text(recordsText("Newest first")).tag(false)
                            Text(recordsText("Oldest first")).tag(true)
                        }
                    } label: {
                        Label(recordsText("Sort comparisons"), systemImage: oldestFirst ? "arrow.up" : "arrow.down")
                    }
                    .accessibilityValue(recordsText(oldestFirst ? "Oldest first" : "Newest first"))
                    .accessibilityIdentifier("records.sortComparisons")
                }
            }
        }
    }
}

private struct RecentHistoryComparison: View {
    let record: SavedComparison
    let isLatest: Bool
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        RestorableSavedComparisonLink(record: record) { packSummary in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(recordsText(isLatest ? "Latest saved comparison" : "Saved comparison"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                    Text(verbatim: record.title.isEmpty ? tr("One item") : record.title)
                        .marketJournalTitle(.title2)
                    if let packSummary {
                        Text(verbatim: packSummary).font(.headline).monospacedDigit()
                    }
                    Text(record.savedAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !type.isAccessibilitySize { DinnerPear(.math, size: 72) }
            }
            .padding(.vertical, 9)
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("savedComparison")
        .privacySensitive()
        .listRowBackground(DinnerTint.honey)
    }
}

struct RecordsView: View {
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    private var hasSharedRecordsAccess: Bool {
        guard !household.locked, household.identity != nil, household.service != nil,
              let scope = household.projection, scope.enrolled, scope.grantId == nil else { return false }
        return ["organizer", "shopper", "contributor"].contains(scope.role)
    }

    private var hasLocalPlacement: Bool {
        !hasSharedRecordsAccess && (household.canUnlockPlacementEvidence || household.placementEvidenceUnlocked)
    }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            purchases
            GroceriesAndFoodHistorySection(model: ledger, pickup: pickup)
            if !pickup.journeys.isEmpty || hasLocalPlacement {
                pickupRecords
            }
            if hasSharedRecordsAccess, let scope = household.projection {
                sharedRecords(hasShop: scope.shopId != nil)
            }
            Section {
                RecordsRecoveryLink(showsFileSummary: true)
            } header: { HistoryHeading(recordsText("Files and recovery"), symbol: "archivebox") }
            footer: {
                Text(recordsText("Sending a file doesn’t give someone access to your household."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Button { navigation.select(.shop) } label: {
                    HistoryRouteLabel(tr("Shop"), detail: recordsText("Groceries you still need"), symbol: "cart", tint: DinnerTint.sage)
                }.accessibilityIdentifier("records.goToShop")
                Button { navigation.select(.dinners) } label: {
                    HistoryRouteLabel(tr("Dinners"), detail: recordsText("Your meal plan and saved recipes"), symbol: "fork.knife", tint: DinnerTint.honey)
                }.accessibilityIdentifier("records.goToDinners")
            } header: { HistoryHeading(recordsText("Current lists and plans"), symbol: "arrow.up.right") }
        }
        .navigationTitle(tr("History"))
        .settingsButton()
        .task { await model.refresh() }
    }

    private var recentComparison: SavedComparison? {
        guard model.ready, model.error == nil, model.hasLoadedRecords else { return nil }
        return model.records.first
    }

    @ViewBuilder private var purchases: some View {
        if let recent = recentComparison {
            Section {
                RecentHistoryComparison(record: recent, isLatest: model.unavailableRecords.isEmpty)
                    .id(recent.id)
            } header: {
                BrandScopeLabel(recordsText("On this iPhone"), systemImage: "lock").textCase(nil)
            }
        } else if pickup.pantryRouteAvailable {
            Section {
                NavigationLink {
                    PantrySetupView(pickup: pickup, ledger: ledger, destination: .receipts)
                } label: {
                    HistoryReceiptLabel()
                }
                .buttonStyle(HistoryReceiptStyle())
                .listRowBackground(HistoryReceiptPaper())
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("records.privateReceipts")
            }
        }
        Section {
            if pickup.pantryRouteAvailable {
                if recentComparison != nil {
                    NavigationLink {
                        PantrySetupView(pickup: pickup, ledger: ledger, destination: .receipts)
                    } label: {
                        HistoryRouteLabel(recordsText("Receipts and drafts"),
                                          detail: recordsText("Add a receipt, finish a draft or review a purchase."),
                                          symbol: "receipt")
                    }.accessibilityIdentifier("records.privateReceipts")
                }
                NavigationLink {
                    PantrySetupView(pickup: pickup, ledger: ledger, destination: .prices)
                } label: {
                    HistoryRouteLabel(recordsText("Item prices"),
                                      detail: recordsText("Paid prices, shelf prices and quotes"),
                                      symbol: "tag", tint: DinnerTint.sage)
                }.accessibilityIdentifier("records.privatePrices")
            }
            comparisonRoute
        } header: {
            if recentComparison == nil && !pickup.pantryRouteAvailable {
                BrandScopeLabel(recordsText("On this iPhone"), systemImage: "lock").textCase(nil)
            } else if pickup.pantryRouteAvailable {
                HistoryHeading(recordsText(recentComparison == nil ? "Prices and comparisons" : "Receipts and prices"),
                               symbol: "chart.line.uptrend.xyaxis")
            }
        }
        if !model.unavailableRecords.isEmpty {
            Section(tr("Comparisons that need attention")) {
                ForEach(model.unavailableRecords) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.title.flatMap { $0.isEmpty ? nil : $0 } ?? tr("One item")).font(.headline)
                        Text(tr("This comparison could not be read. Its saved data has been kept. Other comparisons are still available."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }.accessibilityElement(children: .combine).privacySensitive()
                }
                if model.error == nil {
                    Button(tr("Try again")) { Task { await model.refresh() } }.frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder private var comparisonRoute: some View {
        if let error = model.error {
            Text(error).foregroundStyle(Theme.error)
            Button(tr("Try again")) {
                Task {
                    if model.ready { await model.refresh() }
                    else { await model.open() }
                }
            }.frame(minHeight: 44)
        } else if !model.hasLoadedRecords {
            ProgressView(recordsText("Loading saved comparisons…"))
        } else if model.ready, let workspace = model.store?.workspaceID {
            if !model.records.isEmpty {
                NavigationLink(value: RestorableDestination.savedComparisons(
                    actorID: access.localActorID, workspaceID: workspace)) {
                    HistoryRouteLabel(recordsText("Saved comparisons"),
                                      detail: recordsText("Find by item name or compare new packs"),
                                      symbol: "scalemass", tint: DinnerTint.honey)
                }.accessibilityIdentifier("records.findComparison")
            } else if model.unavailableRecords.isEmpty {
                NavigationLink {
                    NewComparisonDestination()
                } label: {
                    HistoryRouteLabel(tr("Compare pack prices"),
                                      detail: recordsText("See which pack costs less and save the calculation"),
                                      symbol: "scalemass", tint: DinnerTint.honey)
                }
                .accessibilityLabel(tr("Compare pack prices") + ", " + recordsText("See which pack costs less and save the calculation"))
                .accessibilityIdentifier("records.startComparison")
            }
        }
    }

    private var pickupRecords: some View {
        Section {
            PickupPlacedOrdersLink(model: pickup)
            if pickup.journeys.contains(where: PickupDecisionEvidence.hasRecords) {
                PickupDecisionsLink(shopID: nil)
            }
            if hasLocalPlacement {
                NavigationLink {
                    PlacementRecordsEntryView(household: household)
                } label: {
                    HistoryRouteLabel(PlacementCopy.text("Open my saved placement records"),
                                      detail: recordsText("Unlock reports kept on this iPhone"),
                                      symbol: "lock.doc")
                }.accessibilityIdentifier("records.sharedPlacementReports")
            }
            if !pickup.journeys.isEmpty {
                NavigationLink {
                    PickupHomeView(model: pickup).environment(\.pickupLedger, ledger)
                } label: {
                    HistoryRouteLabel(tr("Pickup, repairs and handoffs"),
                                      detail: recordsText("Continue a pickup or resolve an unfinished step"),
                                      symbol: "bag", tint: DinnerTint.sage)
                }
            }
        } header: { HistoryHeading(pTr("Pickup"), symbol: "bag") }
    }

    @ViewBuilder private func sharedRecords(hasShop: Bool) -> some View {
        Section {
            if household.canChooseSharedShop {
                NavigationLink {
                    HouseholdShopSelector(household: household, includingClosed: true)
                } label: {
                    HistoryRouteLabel(ht("Find a past shared pickup"),
                                      detail: recordsText("Choosing a pickup changes the shared shop across the app"),
                                      symbol: "magnifyingglass")
                }.accessibilityIdentifier("records.chooseSharedPickup")
            } else {
                Text(ht("Your current access doesn’t allow you to change the shared pickup."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("records.sharedPickupLimited")
            }
            if hasShop {
                NavigationLink {
                    HouseholdShopView(model: household)
                } label: {
                    HistoryRouteLabel(ht("Open selected shared pickup"),
                                      detail: recordsText("See the shared pickup you selected"),
                                      symbol: "basket", tint: DinnerTint.sage)
                }.accessibilityIdentifier("records.sharedPickup")
            }
            NavigationLink {
                PlacementRecordsEntryView(household: household)
            } label: {
                HistoryRouteLabel(PlacementCopy.text("Store order outcomes"),
                                  detail: recordsText("What a shopper reported to the household"),
                                  symbol: "doc.text", tint: DinnerTint.honey)
            }.accessibilityIdentifier("records.sharedPlacementReports")
            NavigationLink {
                HistoryRecordsEntryView(household: household)
            } label: {
                HistoryRouteLabel(HistoryCopy.text("Prices and period budgets"),
                                  detail: recordsText("Prices and budgets for shared shops"),
                                  symbol: "chart.bar", tint: DinnerTint.sage)
            }.accessibilityIdentifier("records.priceBudgetHistory")
            if household.decisionAccess != nil {
                NavigationLink {
                    FamilyDecisionsEntry()
                } label: {
                    HistoryRouteLabel(HistoryCopy.text("Family decision history"),
                                      detail: recordsText("Agreements and outcomes recorded for shared shops"),
                                      symbol: "person.2")
                }
            }
        } header: { HistoryHeading(recordsText("Household records"), symbol: "house") }
        if let current = contextualScope(household), current.permits(.managedViews) {
            Section { ManagedViewsContextLink() } header: { HistoryHeading(recordsText("Sharing access"), symbol: "person.2.badge.key") }
        }
    }
}

enum SettingsEntry: Hashable, Identifiable {
    case device, household
    var id: Self { self }
}

private struct SettingsButton: ViewModifier {
    let presentation: Binding<SettingsEntry?>?
    @State private var settingsEntry: SettingsEntry?
    @State private var settingsPath = NavigationPath()

    func body(content: Content) -> some View {
        let presented = presentation ?? $settingsEntry
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { presented.wrappedValue = .device } label: { Image(systemName: "gearshape").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel(tr("Settings")).accessibilityIdentifier("settings")
            }
        }.sheet(item: presented, onDismiss: { settingsPath = NavigationPath() }) { entry in
            NavigationStack(path: $settingsPath) { SettingsView(entry: entry) }
        }
    }
}
extension View {
    func settingsButton(presentation: Binding<SettingsEntry?>? = nil) -> some View {
        modifier(SettingsButton(presentation: presentation))
    }
}

struct SettingsView: View {
    private let entry: SettingsEntry

    init(entry: SettingsEntry = .device) {
        self.entry = entry
    }

    @ObservedObject private var feedbackConsent = LocalPickupFeedbackConsent.shared
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var surfaces: DeviceSurfacesComposition
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("appearance") private var appearance = "system"
    @Environment(\.openURL) private var openURL
    @State private var settingsUnavailable = false
    @AccessibilityFocusState private var settingsErrorFocused: Bool
    @State private var showingFamilyGuide = false
    @State private var dismissSettingsAfterGuide = false
    @State private var showingMembership = false
    @State private var searching = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Match only labels and fixed vocabulary. No private record, invitation or
    // account name is indexed, and the same eligibility gates apply in search.
    private enum Preference: CaseIterable {
        case appearance, language, shortcuts, help, privacy, support, account, child, membership
        case pantry, recovery, corrections, feedback, measurement

        var terms: [String] {
            switch self {
            case .appearance: [tr("Appearance"), tr("Light"), tr("Dark"), tr("Use iPhone appearance"), tr("Theme, dark mode and colors")]
            case .language: [tr("App language: %@"), "English Español Spanish Inglés", tr("Open iPhone settings")]
            case .shortcuts:
                [SurfaceCopy.text("Device shortcuts"), SurfaceCopy.text("Local reminders"),
                 SurfaceCopy.text("Shared grocery drafts"), SurfaceCopy.text("Widgets and Shortcuts"),
                 tr("Reminders, Siri and widgets"), tr("Shortcut, notifications and alerts")]
            case .help: [helpText("Search offline help"), tr("Guides and questions")]
            case .privacy: [helpText("Privacy and data"), tr("Your data"), tr("Personal information and sharing")]
            case .support: [helpText("Contact support"), tr("Help by email")]
            case .account:
                [tr("Household requests"), ht("Account deletion"), tr("Delete account")]
            case .child:
                [GuardianCopy.text("Child permissions"), tr("Household"), tr("Family and guardian controls"),
                 tr("Parental controls and kids")]
            case .membership:
                [tr("Household membership"), tr("Subscription, billing, renew and restore purchases"),
                 mtr("Manage Subscription"), tr("Cancel subscription")]
            case .pantry: [householdPantryText("Household pantry")]
            case .recovery:
                [recordsText("Export or recover records"), recordsText("Data and recovery"),
                 recordsText("Save a copy, restore a file or manage local data"),
                 tr("Your data"), tr("Backup, restore, import and erase"), tr("Local backups")]
            case .corrections:
                [captureText("Spelling corrections"), tr("Your data"), tr("Spelling memory, autocorrect, forget words")]
            case .feedback: [pTr("Offer optional feedback after a pickup"), tr("Feedback")]
            case .measurement: [pTr("Optional household measurement"), tr("Feedback")]
            }
        }

        func matches(_ words: [Substring], including extra: [String] = []) -> Bool {
            guard !words.isEmpty else { return true }
            let index = (terms + extra).joined(separator: " ")
            return words.allSatisfy { index.localizedStandardContains(String($0)) }
        }
    }

    private var accountDetail: String {
        household.accountAccess == .privatePlanning
            ? tr("Subscriptions and account deletion")
            : tr("Sign-in and account settings")
    }

    private var matches: Set<Preference> {
        let words = query.split(whereSeparator: \.isWhitespace)
        return Set(Preference.allCases.filter { item in
            switch item {
            case .account:
                let extra = household.accountAccess == .privatePlanning
                    ? [ht("Manage App Store subscriptions"), tr("Cancel subscription")]
                    : [tr("Account, sign in, invitations, delete account")]
                return item.matches(words, including: [accountDetail] + extra)
            case .shortcuts, .recovery, .corrections:
                guard surfaces.privateAuthorized else { return false }
            case .measurement:
                guard household.identity != nil, let projection = household.projection, projection.grantId == nil, !household.locked else { return false }
            case .membership:
                guard household.canOpenMembership else { return false }
            case .pantry:
                guard household.householdPantryScope != nil, household.service != nil else { return false }
            default: break
            }
            return item.matches(words)
        })
    }

    var body: some View {
        let visible = matches
        WorkingForm {
            if entry == .household { householdSection(visible) }
            if !visible.isDisjoint(with: [.appearance, .language, .shortcuts]) {
                deviceSection(visible)
            }
            if !visible.isDisjoint(with: [.help, .privacy, .support]) {
                HelpSettingsSection(showHelp: visible.contains(.help), showPrivacy: visible.contains(.privacy),
                                    showSupport: visible.contains(.support))
            }
            if entry == .device { householdSection(visible) }
            if visible.contains(.recovery) || visible.contains(.corrections) || !searching {
                Section {
                    if visible.contains(.recovery) { RecordsRecoveryLink(accessibilityID: "settings.recovery", showsFileSummary: true) }
                    if visible.contains(.corrections) { CorrectionSettingsLink() }
                } header: {
                    HistoryHeading(tr("Your data"), symbol: "lock.shield")
                } footer: {
                    Text(tr("Private comparisons and planning stay on this iPhone. Joining a household does not upload existing work."))
                }
            }
            if visible.contains(.feedback) || visible.contains(.measurement) {
                Section {
                    if visible.contains(.feedback) {
                        Toggle(pTr("Offer optional feedback after a pickup"), isOn: Binding(
                            get: { feedbackConsent.enabled(for: pickup.sourceWorkspaceID) },
                            set: { feedbackConsent.setEnabled($0, for: pickup.sourceWorkspaceID) }
                        ))
                        .toggleStyle(LabeledRowToggleStyle())
                        Text(tr("Pickup feedback stays on this iPhone. This choice applies to this workspace and this version of the notice."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    if visible.contains(.measurement) {
                        NavigationLink { MeasurementSettingsView(household: household) } label: {
                            HistoryRouteLabel(pTr("Optional household measurement"), symbol: "chart.bar", tint: DinnerTint.sage)
                        }
                    }
                } header: {
                    HistoryHeading(tr("Feedback"), symbol: "bubble.left.and.text.bubble.right")
                }
            }
            if visible.isEmpty {
                Section {
                    HistoryPanel(tr("No matching settings"), pose: .search)
                        .accessibilityIdentifier("settings.empty")
                    Button(tr("Show all settings")) { endSearch() }
                        .accessibilityIdentifier("settings.showAll")
                }
            }
            #if DEBUG
            if !searching {
                Section(tr("Development")) { NavigationLink(tr("Component gallery")) { ComponentGallery() } }
            }
            #endif
        }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                if searching { searchBar }
            }
            .navigationDestination(for: HouseholdSettingsDestination.self, destination: householdDestination)
            .navigationTitle(tr("Settings"))
            .navigationBarTitleDisplayMode(searching || typeSize.isAccessibilitySize ? .inline : .automatic)
            // Settings can be its own presentation. Reflect a theme choice here
            // immediately, even before the shopper returns to their original tab.
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if searching { endSearch() } else { searching = true }
                    } label: {
                        Image(systemName: searching ? "chevron.backward" : "magnifyingglass").frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(searching ? tr("Close search") : tr("Search settings"))
                    .accessibilityIdentifier("settings.search")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done")) { dismiss() }.accessibilityIdentifier("settings.done")
                }
            }
            // Pushing membership from the Settings Form can loop in iOS 17 collection-cell layout.
            .sheet(isPresented: $showingMembership) {
                NavigationStack {
                    MembershipEntryView(household: household, usesSettingsPath: true, origin: .settings, onReturn: { showingMembership = false })
                        .navigationDestination(for: HouseholdSettingsDestination.self, destination: householdDestination)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button { showingMembership = false } label: {
                                    Label(GuardianCopy.text("Back to Settings"), systemImage: "chevron.backward")
                                        .labelStyle(.iconOnly)
                                }
                            }
                        }
                }
            }
            // Keep the self-sizing guide out of the Settings navigation push on compact iOS.
            .sheet(isPresented: $showingFamilyGuide, onDismiss: {
                if dismissSettingsAfterGuide {
                    dismissSettingsAfterGuide = false
                    dismiss()
                }
            }) {
                NavigationStack {
                    FamilyPermissionGuide(backToSettings: { showingFamilyGuide = false }) {
                        dismissSettingsAfterGuide = true
                        showingFamilyGuide = false
                    }
                }
            }
    }

    private func endSearch() {
        searchFocused = false
        query = ""
        searching = false
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
            let prompt = typeSize.isAccessibilitySize ? tr("Search") : tr("Search settings")
            TextField(tr("Search settings"), text: $query, prompt: Text(prompt).foregroundColor(Theme.secondary))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($searchFocused).submitLabel(.search)
                .onSubmit { searchFocused = false }
                .accessibilityLabel(tr("Search settings"))
                .accessibilityIdentifier("settings.query")
            if !query.isEmpty {
                Button { query = ""; searchFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel(helpText("Clear search"))
                .accessibilityIdentifier("settings.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .modifier(WorkingInputBorder(isFocused: searchFocused))
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(Theme.canvas)
        .onChange(of: searching, initial: true) { _, active in searchFocused = active && query.isEmpty }
        .onDisappear { searchFocused = false }
    }

    private var appearanceMenu: some View {
        let title = tr("Appearance")
        let value = appearance == "light" ? tr("Light") : appearance == "dark" ? tr("Dark") : tr("Use iPhone appearance")
        let symbol = appearance == "light" ? "sun.max.fill" : appearance == "dark" ? "moon.stars.fill" : "circle.lefthalf.filled"
        return Menu {
            Picker(title, selection: $appearance) {
                Label(tr("Use iPhone appearance"), systemImage: "circle.lefthalf.filled").tag("system")
                Label(tr("Light"), systemImage: "sun.max.fill").tag("light")
                Label(tr("Dark"), systemImage: "moon.stars.fill").tag("dark")
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).marketJournalTitle(.title2)
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if !typeSize.isAccessibilitySize {
                            Image(systemName: symbol).accessibilityHidden(true)
                        }
                        Text(value).font(.body.weight(.medium))
                    }.foregroundStyle(Theme.action)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize {
                    let size: CGFloat = typeSize >= .xxLarge ? 48 : 68
                    Image(decorative: "PantryPearHello").resizable().scaledToFit()
                        .frame(width: size, height: size * 1.1)
                        .phaseAnimator([false, true], trigger: appearance) { pear, raised in
                            pear.rotationEffect(.degrees(raised && !reduceMotion ? 6 : 0), anchor: .bottom)
                                .offset(y: raised && !reduceMotion ? -4 : 0)
                        } animation: { raised in
                            reduceMotion ? nil : .easeInOut(duration: raised ? 0.12 : 0.2)
                        }
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .dinnerPaper(appearance == "light" ? DinnerTint.honey : appearance == "dark" ? DinnerTint.lavender : DinnerTint.sage)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title).accessibilityValue(value).accessibilityIdentifier("settings.appearance")
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }

    private func deviceSection(_ visible: Set<Preference>) -> some View {
        Section {
            if visible.contains(.appearance) { appearanceMenu }
            if visible.contains(.language) {
                let language = Bundle.main.preferredLocalizations.first?.hasPrefix("es") == true ? "Español" : "English"
                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url) { opened in settingsUnavailable = !opened }
                } label: {
                    HStack {
                        HistoryRouteLabel(String(format: tr("App language: %@"), language),
                                          detail: tr("Open iPhone settings"), symbol: "globe", tint: DinnerTint.honey)
                        Image(systemName: "arrow.up.forward").font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.action).accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("settings.language")
                if settingsUnavailable {
                    Label(tr("Open Settings on your iPhone and look for Room in the Cart to change its language."), systemImage: "info.circle")
                        .accessibilityFocused($settingsErrorFocused)
                        .onAppear { settingsErrorFocused = true }
                }
            }
            if visible.contains(.shortcuts) {
                NavigationLink { DeviceSurfacesEntry(composition: surfaces) } label: {
                    HistoryRouteLabel(SurfaceCopy.text("Device shortcuts"), detail: tr("Reminders, Siri and widgets"),
                                      symbol: "square.stack.3d.up", tint: DinnerTint.sage)
                }
                .accessibilityLabel(SurfaceCopy.text("Device shortcuts"))
                .accessibilityValue(tr("Reminders, Siri and widgets"))
                .accessibilityIdentifier("settings.shortcuts")
            }
        } header: {
            HistoryHeading(tr("On this iPhone"), symbol: "iphone")
        } footer: {
            if visible.contains(.language) {
                Text(tr("Changing the app language keeps saved prices in their original currency."))
            }
        }
    }

    @ViewBuilder private func householdSection(_ visible: Set<Preference>) -> some View {
        if !visible.isDisjoint(with: [.account, .child, .membership, .pantry]) {
            Section {
                if visible.contains(.account) {
                    NavigationLink {
                        HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true, showsMembershipDiscovery: true)
                    } label: {
                        HistoryRouteLabel(tr("Household requests"), detail: accountDetail,
                                          symbol: "person.2", tint: DinnerTint.sage)
                    }
                    .accessibilityLabel(tr("Household requests"))
                    .accessibilityValue(accountDetail)
                }
                if visible.contains(.child) {
                    Button { showingFamilyGuide = true } label: {
                        HistoryRouteLabel(GuardianCopy.text("Child permissions"), symbol: "hand.raised", tint: DinnerTint.honey)
                    }
                    .accessibilityIdentifier("guardian.familyGuide")
                }
                if visible.contains(.membership) {
                    if #available(iOS 18, *) {
                        NavigationLink(value: HouseholdSettingsDestination.membership) { membershipLabel }
                    } else {
                        Button { showingMembership = true } label: { membershipLabel }
                    }
                }
                if visible.contains(.pantry) { HouseholdPantryLink(household: household) }
            } header: {
                HistoryHeading(tr("Household"), symbol: "house")
            }
        }
    }

    private var membershipLabel: some View {
        HistoryRouteLabel(tr("Household membership"), symbol: "person.crop.circle.badge.checkmark")
    }

    @ViewBuilder private func householdDestination(_ route: HouseholdSettingsDestination) -> some View {
        switch route {
        case .membership: MembershipEntryView(household: household, usesSettingsPath: true, origin: .settings)
        case .adultSetup: HouseholdSettingsView(model: household, continuesAfterWorkspaceLock: true, adultSetupOnly: true)
        }
    }
}

#if DEBUG
struct ComponentGallery: View {
    @State private var rtl = false
    @State private var large = false
    var body: some View {
        WorkingForm {
            Toggle("RTL layout stress", isOn: $rtl)
            Toggle("Largest Dynamic Type", isOn: $large)
            Section("Decision") {
                Text(tr("Item-only comparison")).marketJournalTitle()
                Text("$6.00 USD").font(.largeTitle).monospacedDigit()
                Label(tr("Cost unresolved"), systemImage: "questionmark.circle").foregroundStyle(Theme.warning)
                Button(tr("Save comparison")) {}.buttonStyle(PrimaryAction())
            }
        }.navigationTitle(tr("Component gallery"))
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .dynamicTypeSize(large ? .accessibility5 : .large)
    }
}
#Preview("Shop") { RootView().environmentObject(AppModel()).environmentObject(LedgerModel()).environmentObject(PickupModel()).environmentObject(HouseholdModel()).environmentObject(WorkspaceAccess()).environmentObject(MembershipCoordinator()).environmentObject(DeviceSurfacesComposition()) }
#Preview("Dark / largest type") { RootView().environmentObject(AppModel()).environmentObject(LedgerModel()).environmentObject(PickupModel()).environmentObject(HouseholdModel()).environmentObject(WorkspaceAccess()).environmentObject(MembershipCoordinator()).environmentObject(DeviceSurfacesComposition()).preferredColorScheme(.dark).dynamicTypeSize(.accessibility5) }
#endif

#if RELEASE && APP_SIGNPOST_CAPTURE_CONTROL && targetEnvironment(simulator)
import notify
import os
import Darwin

// Diagnostic-only. The serial queue never polls or writes files inside an envelope.
private final class RITCAppCaptureProbe {
    private static var retained: RITCAppCaptureProbe?
    static func install() {
        let env = ProcessInfo.processInfo.environment
        guard let nonce = env["RITC_CAPTURE_NONCE"] else { return }
        guard nonce.count == 32, nonce.allSatisfy({ $0.isHexDigit }),
              let expected = env["RITC_CAPTURE_DEVICE"],
              let runner = Int32(env["RITC_CAPTURE_RUNNER_PID"] ?? ""), runner > 1 else { return }
        do {
            let probe = try RITCAppCaptureProbe(nonce: nonce, expectedDevice: expected, runnerPID: runner)
            retained = probe
            probe.queue.async { probe.register() }
        } catch { /* The runner's bounded ARM wait fails; no successful ACK exists. */ }
    }

    private let nonce: String
    private let expectedDevice: String
    private let runnerPID: Int32
    private let directory: URL
    private let queue = DispatchQueue(label: "dev.roominthecart.capture-control")
    private let signposter: OSSignposter
    private var commandToken: Int32 = -1
    private var ackToken: Int32 = -1
    private var lastSequence: UInt64 = 0
    private var pending: UInt64?
    private var phase = "registered"
    private var terminalError: String?
    private var interval: OSSignpostIntervalState?
    private var activeID: UInt64?
    private var ledger: [[String: Any]] = []
    private var enabledAtReady = false
    private var epoch = Date().timeIntervalSince1970
    private var acknowledgedCommand: UInt64 = 0

    private init(nonce: String, expectedDevice: String, runnerPID: Int32) throws {
        self.nonce = nonce; self.expectedDevice = expectedDevice; self.runnerPID = runnerPID
        signposter = OSSignposter(subsystem: "dev.roominthecart.appcapture." + nonce, category: "CoverageControl")
        directory = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
            .appendingPathComponent("AppCaptureControl", isDirectory: true)
            .appendingPathComponent(nonce, isDirectory: true)
        // A nonce directory must be new; stale status can never become a new capture.
        guard !FileManager.default.fileExists(atPath: directory.path) else {
            throw NSError(domain: "RITCCapture", code: 1)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func register() {
        guard notify_register_check("dev.roominthecart.capture.\(nonce).ack", &ackToken) == 0,
              notify_set_state(ackToken, 0) == 0,
              notify_register_dispatch("dev.roominthecart.capture.\(nonce).command", &commandToken, queue,
                                       { [weak self] _ in self?.receive() }) == 0 else {
            fail("notification_registration", command: 0); return
        }
        guard ProcessInfo.processInfo.environment["SIMULATOR_UDID"]?.uppercased() == expectedDevice.uppercased()
        else { fail("simulator_identity", command: 0); return }
        do { try status() } catch { fail("initial_status_write", command: 0) }
        // ARM cannot be lost to startup: inspect state after registration as well as notifications.
        receive()
    }

    private func status() throws {
        var value: [String: Any] = [
            "schemaVersion": 1, "nonce": nonce, "stage": phase,
            "pid": getpid(), "parentPID": getppid(), "uid": getuid(), "runnerPID": runnerPID,
            "simulatorUDID": ProcessInfo.processInfo.environment["SIMULATOR_UDID"] ?? "",
            "compiledForSimulator": true, "executable": Bundle.main.executableURL?.path ?? "",
            "subsystem": "dev.roominthecart.appcapture." + nonce, "category": "CoverageControl",
            "lastSequence": lastSequence, "acknowledgedCommand": acknowledgedCommand,
            "enabledAtReady": enabledAtReady, "invocations": ledger, "startedEpoch": epoch,
            "statusEpoch": Date().timeIntervalSince1970
        ]
        if let pending { value["pendingCommand"] = pending }
        if let terminalError { value["error"] = terminalError }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        guard data.count <= 8192 else { throw NSError(domain: "RITCCapture", code: 2) }
        try data.write(to: directory.appendingPathComponent("status.json"), options: .atomic)
    }

    private func acknowledge(_ command: UInt64) throws {
        // A successful acknowledgement requires a completed operation and no terminal error.
        guard terminalError == nil, pending == command else { throw NSError(domain: "RITCCapture", code: 3) }
        guard notify_set_state(ackToken, command | (UInt64(1) << 56)) == 0,
              notify_post("dev.roominthecart.capture.\(nonce).ack") == 0 else {
            throw NSError(domain: "RITCCapture", code: 4)
        }
        acknowledgedCommand = command
        pending = nil
    }

    private func fail(_ reason: String, command: UInt64) {
        if terminalError == nil { terminalError = reason }
        phase = "failed"
        // Error status uses a different top byte. It can never match a success ACK.
        if ackToken >= 0 {
            _ = notify_set_state(ackToken, (command & 0x00ff_ffff_ffff_ffff) | (UInt64(2) << 56))
            _ = notify_post("dev.roominthecart.capture.\(nonce).ack")
        }
        try? status()
        if commandToken >= 0 { notify_cancel(commandToken); commandToken = -1 }
        // Keep failure state available until app exit; cancel only the app's registration at completion.
    }

    private func hostGate(_ expected: String, seconds: Double, command: UInt64) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            var current: UInt64 = 0
            guard notify_get_state(commandToken, &current) == 0, current == command else {
                throw NSError(domain: "RITCCapture.runner_aborted_or_replaced_pending_command", code: 5)
            }
            let file = directory.appendingPathComponent("host-command.txt")
            if let bytes = try? Data(contentsOf: file) {
                guard bytes.count <= 128, let text = String(data: bytes, encoding: .utf8) else {
                    throw NSError(domain: "RITCCapture.host_command_shape", code: 6)
                }
                if text == expected + " " + nonce + "\n" { return }
                if text == "ABORT " + nonce + "\n" {
                    throw NSError(domain: "RITCCapture.host_abort", code: 7)
                }
                // FINISH may still see the previous GO. No other token is accepted.
                guard expected == "Q" && text == "GO " + nonce + "\n" else {
                    throw NSError(domain: "RITCCapture.host_command_nonce_or_phase", code: 8)
                }
            }
            usleep(50_000)
        }
        throw NSError(domain: "RITCCapture.host_gate_deadline", code: 9)
    }

    private func receive() {
        guard terminalError == nil, commandToken >= 0 else { return }
        var command: UInt64 = 0
        guard notify_get_state(commandToken, &command) == 0 else {
            fail("read_command", command: 0); return
        }
        if command == 0 { return }
        // Dispatch delivery can coalesce. Re-reading an already acknowledged identical state is inert.
        // The protocol never reexecutes that command; a fresh sequence is required for every operation.
        if command == acknowledgedCommand { return }
        let operation = command & 0xff
        let sequence = (command >> 8) & 0x00ff_ffff
        let ordinal = (command >> 32) & 0xffff
        guard command >> 48 == 0, sequence == lastSequence + 1, pending == nil else {
            fail("sequence_or_pending_state", command: command); return
        }
        lastSequence = sequence; pending = command
        do {
            switch operation {
            case 1:
                guard phase == "registered", ordinal == 0 else { throw NSError(domain: "RITCCapture.arm_phase", code: 10) }
                phase = "waitingForCollector"; try status()
                try hostGate("GO", seconds: 30, command: command)
                enabledAtReady = signposter.isEnabled
                signposter.emitEvent("CaptureReady")
                phase = "recording"; try status(); try acknowledge(command)
            case 2:
                guard phase == "recording", interval == nil, ordinal == UInt64(ledger.count + 1), ordinal <= 16 else {
                    throw NSError(domain: "RITCCapture.begin_phase", code: 11)
                }
                let id = signposter.makeSignpostID()
                interval = signposter.beginInterval("ObservedInvocation", id: id)
                activeID = id.rawValue
                try acknowledge(command)
            case 3:
                guard phase == "recording", let state = interval, let id = activeID,
                      ordinal == UInt64(ledger.count + 1) else { throw NSError(domain: "RITCCapture.end_phase", code: 12) }
                signposter.endInterval("ObservedInvocation", state)
                ledger.append(["ordinal": ordinal, "signpostID": id, "beginSequence": sequence - 1, "endSequence": sequence])
                interval = nil; activeID = nil
                try acknowledge(command)
            case 4:
                guard phase == "recording", interval == nil, !ledger.isEmpty, ordinal == UInt64(ledger.count) else {
                    throw NSError(domain: "RITCCapture.finish_phase", code: 13)
                }
                signposter.emitEvent("CaptureComplete")
                phase = "waitingForFinalization"; try status()
                try hostGate("Q", seconds: 100, command: command)
                phase = "finished"
                // Persist finished before ACK; the runner may terminate the app immediately after ACK.
                acknowledgedCommand = command
                try status()
                try acknowledge(command)
                notify_cancel(commandToken); commandToken = -1
                notify_cancel(ackToken); ackToken = -1
            default:
                throw NSError(domain: "RITCCapture.abort_or_unknown_operation", code: 14)
            }
        } catch { fail(String(describing: error), command: command) }
    }
}
#endif
