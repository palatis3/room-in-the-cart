import SwiftUI
import UIKit
import HouseholdClient

struct HouseholdSettingsView: View {
    @ObservedObject var model: HouseholdModel
    var continuesAfterWorkspaceLock = false
    var showsMembershipDiscovery = false
    var adultSetupOnly = false
    var restoringMembership = false
    @State private var visibleEntry: UUID?
    @State private var openedPantry: PantrySheet?
    #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
    var storeQuoteFixtureControls: AnyView?
    #endif
    @State private var openedQuotes: QuoteSheet?
    @State private var guardianSheet: GuardianSheet?

    private struct GuardianSheet: Identifiable {
        let id = UUID()
        let scope: GuardianRuntimeScope?
        let lifecycle: HouseholdLifecycleModel
    }
    private struct QuoteSheet: Identifiable {
        let scope: StoreQuoteScope
        var id: StoreQuoteScope { scope }
    }
    private struct PantrySheet: Identifiable {
        let id = UUID()
        let scope: HouseholdPantryRuntime
    }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var workspace: WorkspaceAccess
    @Environment(\.scenePhase) private var scenePhase
    private enum SignInField { case email, code }
    @FocusState private var signInField: SignInField?
    @State private var signInKeyboardVisible = false
    @State private var pendingVerification: VerificationOrigin?
    private struct VerificationOrigin: Equatable {
        let entry: UUID
        let account: ObjectIdentifier
        let generation: UUID
        let workspace: UUID
        let restoringMembership: Bool
        let creatingAdultAccount: Bool
        let adultDeclaration: Bool
    }
    @FocusState private var lastCallItemFocused: Bool
    @AccessibilityFocusState private var resultFocused: Bool
    @State private var requestReview: RequestReviewPresentation?
    @State private var resultBeforeReview: String?
    private struct RequestReviewPresentation: Identifiable {
        let id = UUID()
        let scope: ContributorRequestScope
        let capture: Bool
    }
    var body: some View {
        Group {
            if model.accountAccess == .privatePlanning {
                WorkingForm { PrivatePlanningAccountOptions() }
                    .navigationTitle(ht("Household"))
            } else if !model.locked, let scope = model.projection, scope.grantId != nil {
                if let lifecycle = model.lifecycle {
                    HouseholdHelperView(model: lifecycle, expectedScope: scope)
                        .id(scope.grantId)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                NavigationLink {
                                    WorkingForm { accountControls }
                                        .navigationTitle(ht("Account"))
                                } label: { Label(ht("Account"), systemImage: "person.crop.circle") }
                                    .accessibilityIdentifier("household.cookAccount")
                            }
                        }
                } else {
                    ProgressView(ht("Checking service…"))
                }
            } else { householdForm }
        }
        .sheet(item: $openedQuotes) { opened in
            VStack(spacing: 0) {
                #if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
                storeQuoteFixtureControls
                #endif
                NavigationStack {
                    if model.storeQuoteScope == opened.scope {
                        SharedStoreQuotesView(household: model)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(ht("Close")) { openedQuotes = nil }
                                        .accessibilityIdentifier("sharedQuotes.close")
                                }
                            }
                    }
                }
            }
        }
        .onChange(of: model.storeQuoteScope) { _, scope in
            if let openedQuotes, openedQuotes.scope != scope { self.openedQuotes = nil }
        }
        .sheet(item: $openedPantry) { opened in
            NavigationStack {
                if model.householdPantryScope == opened.scope, let service = model.service {
                    HouseholdPantryView(household: model, scope: opened.scope, service: service)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ht("Done")) { openedPantry = nil }
                                    .accessibilityIdentifier("household.closePantry")
                            }
                        }
                }
            }
        }
        .onChange(of: model.householdPantryScope) { _, scope in
            if let openedPantry, openedPantry.scope != scope { self.openedPantry = nil }
        }
        .sheet(item: $guardianSheet) { opened in
            NavigationStack {
                Group {
                    if model.lifecycle === opened.lifecycle, model.guardianRuntimeScope == opened.scope, !model.locked,
                       !opened.lifecycle.isHelper {
                        GuardianControlsEntry(household: model, lifecycle: opened.lifecycle)
                    } else {
                        Text(GuardianCopy.text("Guardian access must be checked again. Unlock your household account."))
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ht("Done")) { guardianSheet = nil }
                            .accessibilityIdentifier("guardian.closeControls")
                    }
                }
            }
        }
        .onChange(of: model.guardianRuntimeScope) { _, scope in
            if let guardianSheet, guardianSheet.scope != scope { self.guardianSheet = nil }
        }
        .onChange(of: scenePhase) { _, value in
            if value != .active { pendingVerification = nil }
            if value == .background { model.lock() }
        }
    }

    private var showsAdultSignIn: Bool { model.configured && !model.locked && model.identity == nil }

    private var householdForm: some View {
        WorkingForm {
            if let scope = model.projection, !scope.enrolled {
                Section { Text(ht("Access has ended. Choose an available workspace.")) }
            } else if model.projection == nil, model.configured, !model.locked {
                Section {
                    if restoringMembership {
                        WorkingRecordHeading(ht("Return to your household"),
                            detail: ht("Choose the household with your plan. If you’re still a member, you don’t need an invitation."),
                            systemImage: "arrow.clockwise")
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("household.restoreHeading")
                    } else {
                        WorkingRecordHeading(ht("Join or create a household"),
                            detail: ht("Your lists and meal plans stay on this iPhone when you join."),
                            systemImage: "person.2")
                    }
                }
            }
            if !model.configured {
                Section {
                    Text(ht("Sending a request to someone else requires access to their household."))
                    Text(ht("You can make a private shopping list, compare packs and plan dinners on this iPhone without an account."))
                        .foregroundStyle(Theme.secondary)
                } header: {
                    Text(ht("Household sign-in is unavailable"))
                        .marketJournalTitle(.title2).textCase(nil)
                }
            } else if model.locked {
                Section(ht("Protected account")) {
                    Button(ht("Unlock household access")) { Task { await model.unlock() } }
                        .buttonStyle(PrimaryAction())
                    Button(ht("Sign out")) { Task { await model.signOut() } }
                }
            } else if model.identity == nil {
                Section(ht("Adult sign-in")) {
                    if restoringMembership {
                        Text(ht(model.emailOTPEnabled
                            ? "Sign in with the adult account you used for this plan. Creating a new account won’t restore it."
                            : "Resume the adult account saved on this iPhone for this plan."))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("household.adultRestoreGuide")
                    } else {
                        Text(ht(model.emailOTPEnabled
                            ? "Have an invitation? Sign in as an adult, then enter the code and check your role."
                            : "Use an adult account saved on this iPhone. Enter your invitation code after you connect."))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("household.adultJoinGuide")
                    }
                    Button(ht("Resume saved account")) {
                        let entry = visibleEntry
                        Task {
                            await model.unlock {
                                restoringMembership && continuesAfterWorkspaceLock && entry != nil && entry == visibleEntry
                            }
                        }
                    }
                    .accessibilityIdentifier("household.resumeAccount")
                    if model.emailOTPEnabled {
                        if !restoringMembership {
                            Picker(ht("Account access"), selection: $model.creatingAdultAccount) {
                                Text(ht("Sign in")).tag(false)
                                Text(ht("Create an account")).tag(true)
                            }.pickerStyle(.segmented)
                        }
                        WorkingField(ht("Email")) {
                            TextField(ht("Email"), text: $model.email)
                                .focused($signInField, equals: .email)
                                .textFieldStyle(WorkingInputStyle())
                                .textContentType(.emailAddress).keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                        }
                        if !restoringMembership, model.creatingAdultAccount {
                            Toggle(ht("I confirm I am 18 or older"), isOn: $model.adultSignInConfirmed)
                                .disabled(model.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .accessibilityIdentifier("household.adultEmailDeclaration")
                        }
                        Button(ht("Email me a code")) { Task { await model.sendCode(existingAccountOnly: restoringMembership) } }
                            .disabled(!model.canRequestAdultCode || model.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if model.codeSent && (!restoringMembership || !model.creatingAdultAccount) {
                            WorkingField(ht("Email sign-in code")) {
                                SecureField(ht("Email sign-in code"), text: Binding(get: { model.code }, set: { value in
                                    if model.code != value { pendingVerification = nil }
                                    model.code = value
                                }))
                                    .focused($signInField, equals: .code)
                                    .textFieldStyle(WorkingInputStyle())
                                    .textContentType(.oneTimeCode).keyboardType(.numberPad).privacySensitive()
                            }
                            Button(ht("Verify code"), action: requestVerification)
                                .disabled(model.code.isEmpty || pendingVerification != nil)
                        }
                    } else {
                        Text(ht("Email sign-in is unavailable. You can still use your private shopping tools."))
                        Text(ht("No saved account? Use a device where you can sign in, or get help below."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("household.noSavedAccount")
                    }
                    if let notice = model.notice { Text(notice).accessibilityIdentifier("household.notice") }
                }
            } else {
                if model.workspaceListState == .unavailable {
                    Section(ht("Choose household")) {
                        Text(ht("Your household list could not be loaded. Check your connection and try again."))
                        Button(ht("Retry loading households")) { Task { await model.retryWorkspaceList() } }
                            .accessibilityIdentifier("household.workspaces.retry")
                    }
                }
                if let projection = model.projection, projection.enrolled {
                    Section {
                        HouseholdScopeHeading(scope: projection)
                    }
                    Section {
                        SharedPickingLink(household: model)
                        HouseholdCheckLink(household: model)
                        CookingStepHandoffLink(household: model)
                        if projection.canSelectShop == true || projection.selectionRequired == true {
                            NavigationLink(ht("Choose shared shop")) { HouseholdShopSelector(household: model) }
                        }
                        if model.canReviewHouseholdRequests {
                            NavigationLink(ht("Review family requests")) { HouseholdInboxView(model: model) }
                            if !model.guardianChildOnly, projection.grantId == nil {
                                if model.sharedSafetyChannel() != nil {
                                    Text(ht("To report a message or block its sender, open Review family requests. Choose Report or block beside an eligible request from someone else."))
                                        .accessibilityIdentifier("household.requestSafety.available")
                                } else {
                                    Text(ht("Reporting messages and blocking senders are unavailable with your current household access. You can find Support under Help and privacy."))
                                        .accessibilityIdentifier("household.requestSafety.unavailable")
                                }
                            }
                        }
                    }
                    if projection.capabilities.contains("own_requests"), projection.shopId != nil || model.selectedRequestPickupID != nil || model.editing != nil || model.followingUp != nil {
                        if model.editing == nil, model.followingUp == nil,
                           let shop = model.selectedRequestPickupID ?? projection.shopId.flatMap(UUID.init(uuidString:)),
                           model.adultRequestScope(shop: shop, capability: "adult_last_call") != nil {
                            AdultShopLastCall(household: model, shopID: shop) { late in
                                model.forNextShop = late
                                lastCallItemFocused = true
                            }
                        }
                        Section(model.contributorDraftTitle) {
                            if let task = model.contributorPickupTask {
                                switch task {
                                case .requestOnly:
                                    Text(ht("You can request groceries for free. The shopper reviews requests. You can’t change this pickup’s shared meal plan."))
                                        .accessibilityIdentifier("household.pickupAccess")
                                case .canProposeMeals(let scope):
                                    Text(ht("You can request groceries for free and propose meals for this pickup. The shopper reviews requests."))
                                        .accessibilityIdentifier("household.pickupAccess")
                                    NavigationLink(ht("Open this pickup’s shared meal plan")) {
                                        ContributorPickupMealPlan(household: model, scope: scope)
                                    }.accessibilityIdentifier("household.pickupMealPlan")
                                }
                            }
                            if model.editing != nil || model.followingUp != nil { Button(ht("Cancel edit")) { model.cancelEdit() } }
                            if model.followingUp != nil { Text(ht("This follow-up leaves the accepted request unchanged.")) }
                            TextField(ht("Item"), text: $model.item)
                                .accessibilityLabel(ht("Item")).focused($lastCallItemFocused)
                            TextField(ht("Quantity, optional"), text: $model.quantity)
                                .accessibilityLabel(ht("Quantity, optional"))
                            if model.requestRequiresNextShop {
                                Text(ht("Request for next shop"))
                            } else if model.editing == nil {
                                Toggle(ht("Ask for next shop"), isOn: $model.forNextShop)
                            }
                            Button(ht("Review request before sending")) {
                                openRequestReview(capture: false)
                            }.buttonStyle(PrimaryAction()).disabled(!canSend).accessibilityIdentifier("household.request.review")
                            Button(ht("Capture and review a request")) {
                                openRequestReview(capture: true)
                            }.disabled(model.contributorRequestScope == nil).accessibilityIdentifier("household.request.capture")
                            delivery
                        }
                    } else if projection.capabilities.contains("own_requests") {
                        switch model.delivery {
                        case .waiting, .needsReview, .received:
                            Section(ht("My requests")) { delivery }
                        default: EmptyView()
                        }
                    }
                    if projection.capabilities.contains("own_requests"), projection.shopId != nil || !model.requests.isEmpty {
                        Section(ht("My requests")) {
                            ForEach(model.requests) { request in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(request.originalItem).font(.headline)
                                    if let quantity = request.ownQuantity { Text(quantity) }
                                    RequestReadTimeLabel(asOf: model.requestReadTimes.rows[request.id])
                                    if let proposed = model.pendingCorrection(for: request) {
                                        LabeledContent(ht("Correction on this device"), value: proposed)
                                    }
                                    AdultProductReferenceLink(household: model, request: request)
                                    TripSubstitutionLink(household: model, request: request)
                                    if request.fromPreviousShop == true { Text(ht("From an earlier pickup")) }
                                    Text(shopperRequestStatus(request)).font(.body.weight(.semibold))
                                    if let outcome = request.purchaseOutcome { Text(purchaseStatus(outcome)) }
                                    else if request.status == "added" { Text(ht("Purchase still unknown.")).foregroundStyle(Theme.secondary) }
                                    if let clarification = request.clarification {
                                        Text(verbatim: clarification)
                                        if request.canReportClarification == true, let field = SharedMessageField(.clarification, request.id, request.revision, .question, clarification) {
                                            SharedSafetyButton(channel: model.sharedSafetyChannel(), fields: [field])
                                        }
                                    }
                                    if request.ownActionAllowed {
                                        OwnRequestEditActions(model: model, request: request)
                                    } else if request.status != "withdrawn" {
                                        Button(ht("Send a follow-up")) { model.followUp(request) }.buttonStyle(.borderless)
                                    }
                                }.accessibilityElement(children: projection.supportsSharedContentSafety || projection.capabilities.contains("adult_product_reference") || projection.capabilities.contains("trip_substitutions") ? .contain : .combine)
                                .accessibilityIdentifier("household.ownRequest." + request.id)
                            }
                            if model.requests.isEmpty {
                                Text(ht("No received requests in this view."))
                                RequestReadTimeLabel(asOf: model.requestReadTimes.emptyPage)
                            }
                            if model.nextRequestCursor != nil {
                                Button(ht("Load more requests")) { Task { await model.loadMoreRequests() } }
                            }
                        }
                    }
                    if let lifecycle = model.lifecycle { HouseholdInvitedDinnerEntry(household: model, model: lifecycle, scope: projection) }
                    Section(ht("Connected household")) {
                        if #available(iOS 18, *) {
                            HouseholdPantryLink(household: model)
                        } else if let scope = model.householdPantryScope, model.service != nil {
                            // Pushing the pantry from this form can stall iOS 17 during layout.
                            Button(householdPantryText("Household pantry")) { openedPantry = PantrySheet(scope: scope) }
                                .accessibilityIdentifier("household.pantry")
                        }
                        HouseholdMealPreferencesLink(household: model)
                        if model.membershipSession != nil {
                            NavigationLink {
                                MembershipEntryView(household: model, origin: .household)
                            } label: {
                                WorkingRouteLabel(tr("Household membership"), systemImage: "person.2")
                            }
                            .accessibilityIdentifier("household.membership")
                        }
                        if projection.canSetRequestQueue == true {
                            Button(ht(projection.requestQueueEnabled ? "Turn off and clear unsent offline requests" : "Allow offline requests on this iPhone for up to 24 hours")) {
                                Task { await model.setRequestQueuePermission(!projection.requestQueueEnabled) }
                            }.disabled(model.busy).accessibilityIdentifier("household.request.queuePermission")
                        }
                        Button(ht("Refresh household")) { Task { await model.refresh() } }
                        if model.sharedShop != nil {
                            NavigationLink {
                                HouseholdShopView(model: model)
                            } label: {
                                WorkingRouteLabel(ht("Open shared household shop"), systemImage: "cart")
                            }
                        }
                        if let scope = model.storeQuoteScope {
                            if #available(iOS 18, *) {
                                NavigationLink(StoreQuoteCopy.text("Two entered store quotes")) { SharedStoreQuotesView(household: model) }
                                    .accessibilityIdentifier("sharedShop.storeQuotes")
                            } else {
                                // The iOS 17 household Form can stall while pushing the quote Form.
                                Button(StoreQuoteCopy.text("Two entered store quotes")) { openedQuotes = QuoteSheet(scope: scope) }
                                    .accessibilityIdentifier("sharedShop.storeQuotes")
                            }
                        }
                        if model.canOpenSharedDinnerPlanning {
                            NavigationLink {
                                DinnerSharedPlanningEntry(household: model)
                            } label: {
                                WorkingRouteLabel(ht("Shared meal plan"),
                                    detail: ht("Dinner ideas, dates and proposed changes"), systemImage: "calendar")
                            }.accessibilityIdentifier("household.sharedMealPlan")
                        }
                    }
                    if let lifecycle = model.lifecycle {
                        Section(ht("Household access")) {
                            if lifecycle.canAdminister { NavigationLink(ht("People and invitations")) { HouseholdPeopleView(model: lifecycle) } }
                            if lifecycle.canShare || lifecycle.canAdminister { NavigationLink(ht("Manage shared views")) { HouseholdManagedViewsView(model: lifecycle) } }
                            if !lifecycle.isHelper {
                                if #available(iOS 18, *) {
                                    NavigationLink(ht("Guardian controls")) { GuardianControlsEntry(household: model, lifecycle: lifecycle) }
                                } else {
                                    // iOS 17 can stall when pushing this form from the protected household stack.
                                    Button(ht("Guardian controls")) {
                                        guardianSheet = GuardianSheet(scope: model.guardianRuntimeScope, lifecycle: lifecycle)
                                    }
                                }
                            }
                            if lifecycle.canReviewDevices {
                                NavigationLink(DeviceManagementCopy.text("Household devices")) {
                                    if let devices = lifecycle.makeDevicesModel() { HouseholdDevicesView(model: devices) }
                                }.accessibilityIdentifier("household.devices.settingsEntry")
                            }
                        }
                    }
                } else {
                    if let email = model.identity?.email {
                        Section(ht("Signed in as")) {
                            Text(verbatim: email).privacySensitive()
                            Button(ht("Use another account")) { Task { await model.signOut() } }
                        }
                    }
                    if !model.workspaces.isEmpty {
                        Section(ht("Choose household")) {
                            Toggle(ht("Keep my existing work private on this phone"), isOn: $model.keepLocalPrivate)
                            if !model.keepLocalPrivate {
                                Text(ht("Turn on the privacy switch above, then tap your household name."))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                                    .accessibilityIdentifier("household.chooseInstructions")
                            }
                            ForEach(model.workspaces) { workspace in
                                Button(workspace.label) {
                                    let entry = visibleEntry
                                    Task {
                                        await model.join(workspace, restoringMembership: restoringMembership) {
                                            continuesAfterWorkspaceLock && entry != nil && entry == visibleEntry
                                        }
                                    }
                                }
                                .disabled(!model.keepLocalPrivate)
                            }
                        }
                    }
                    if model.workspaceListState == .loaded, model.workspaces.isEmpty {
                        Text(ht("This account has no active household access. Your private work stays on this phone."))
                    }
                    if let lifecycle = model.lifecycle {
                        HouseholdSetupSections(model: lifecycle, showsNewSetup: !restoringMembership && model.workspaceListState == .loaded)
                    }
                }
            }
            if !adultSetupOnly, model.projection?.grantId == nil {
                Section(GuardianCopy.text("Child sign-in")) {
                    GuardianChildEntryButton(household: model)
                }
            }
            if !model.configured || (!model.locked && model.identity == nil) {
                Section { PrivateListSharingGuide() }
            }
            if showsMembershipDiscovery, model.identity == nil {
                HouseholdDiscoveryLink(household: model, accessibilityID: "household.planTogether", origin: .household)
            }
            accountControls
            // Shop selection briefly clears the projection. Keep this destination
            // mounted while it rechecks the new scope before showing records.
            if !model.locked, model.identity != nil, model.projection?.grantId == nil {
                Section {
                    NavigationLink(HistoryCopy.text("Prices and period budgets")) {
                        HistoryRecordsEntryView(household: model)
                    }.accessibilityIdentifier("household.priceBudgetHistory")
                }
            }
            if !model.locked, model.identity != nil, model.projection?.grantId == nil {
                Section {
                    NavigationLink(PlacementCopy.text("Store order outcomes")) { PlacementRecordsEntryView(household: model) }
                        .accessibilityIdentifier("household.placementReports")
                }
            }
            HelpSettingsSection().environmentObject(model)
            if !showsAdultSignIn, let notice = model.notice { Section { Text(notice).accessibilityIdentifier("household.notice") } }
            if model.busy { ProgressView(ht("Checking service…")) }
        }
        .onAppear {
            visibleEntry = UUID()
            if restoringMembership { model.prepareMembershipRecovery() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if showsAdultSignIn { signInKeyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            signInKeyboardVisible = false
            if let pendingVerification { verify(pendingVerification) }
        }
        .onChange(of: verificationOrigin) { _, origin in
            if pendingVerification != origin { pendingVerification = nil }
        }
        .onDisappear {
            visibleEntry = nil
            pendingVerification = nil
            signInKeyboardVisible = false
            model.lifecycle?.invalidateInvitationPreview()
        }
        .disabled(model.busy)
        .navigationTitle(ht("Household"))
        .sheet(item: $requestReview, onDismiss: {
            resultFocused = model.draftDelivery.hasNewRequestResult(since: resultBeforeReview)
            resultBeforeReview = nil
        }) { selected in
            NavigationStack { ContributorRequestCaptureView(household: model, scope: selected.scope, capture: selected.capture) }
        }
    }

    private var verificationOrigin: VerificationOrigin? {
        guard let visibleEntry, scenePhase == .active, showsAdultSignIn, model.emailOTPEnabled,
              !model.busy, model.codeSent, !model.code.isEmpty,
              !restoringMembership || !model.creatingAdultAccount else { return nil }
        return VerificationOrigin(entry: visibleEntry, account: ObjectIdentifier(model), generation: model.generation,
                                  workspace: workspace.generation, restoringMembership: restoringMembership,
                                  creatingAdultAccount: model.creatingAdultAccount, adultDeclaration: model.adultSignInConfirmed)
    }

    private func requestVerification() {
        guard pendingVerification == nil, let origin = verificationOrigin else { return }
        pendingVerification = origin
        // First sign-in can replace this navigation stack. Keep the secure field
        // mounted while UIKit finishes dismissing its software keyboard.
        let waitForKeyboard = signInField != nil && signInKeyboardVisible
        signInField = nil
        if !waitForKeyboard { verify(origin) }
    }

    private func verify(_ origin: VerificationOrigin) {
        Task { @MainActor in
            guard pendingVerification == origin else { return }
            pendingVerification = nil
            guard verificationOrigin == origin else { return }
            await model.verifyCode(existingAccountOnly: origin.restoringMembership) {
                continuesAfterWorkspaceLock && origin.entry == visibleEntry
            }
        }
    }

    @ViewBuilder private var accountControls: some View {
        if !model.locked, model.identity != nil {
            Section(ht("Account")) {
                if let scope = model.projection, scope.enrolled, scope.grantId == nil, ["shopper", "organizer"].contains(scope.role) {
                    Button(ht("Return to private shopping")) {
                        workspace.protect()
                        model.lock()
                        dismiss()
                    }.accessibilityIdentifier("household.returnToPrivate")
                }
                Button(ht("Sign out"), role: .destructive) { Task { await model.signOut() } }
                Button(ht("Sign out all devices"), role: .destructive) { Task { await model.signOut(allDevices: true) } }
            }
        }
        Section {
            if let exit = model.householdExit, model.identity != nil, !model.locked, model.projection?.grantId == nil {
                NavigationLink(ht("Leave a household")) { HouseholdExitView(account: model, exit: exit) }
            }
            NavigationLink(ht("Account deletion")) {
                if let deletion = model.accountDeletion {
                    AccountDeletionView(account: model, deletion: deletion)
                } else {
                    WorkingForm {
                        Section { Text(ht("Account deletion is unavailable on this iPhone. Open Support in Settings for help.")) }
                        AccountDeletionScope()
                        GuardianDeletionSupportSection()
                    }.navigationTitle(ht("Account deletion"))
                }
            }.accessibilityIdentifier("household.accountDeletion")
        }
    }

    private func openRequestReview(capture: Bool) {
        // Finish the draft field's editing callbacks before presenting its review.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if let scope = model.contributorRequestScope {
            resultBeforeReview = model.delivery.requestResultID
            requestReview = .init(scope: scope, capture: capture)
        }
    }
    private var canSend: Bool {
        guard !model.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return model.contributorRequestScope != nil
    }
    @ViewBuilder private var delivery: some View {
        switch model.draftDelivery {
        case .localDraft: Text(ht("Draft on this iPhone."))
        case .waiting:
            Label(model.waitingRequestText, systemImage: "clock").accessibilityFocused($resultFocused)
            Button(ht("Retry the same request")) { Task { await model.retry() } }
        case .needsReview:
            Text(ht("Review needed. Check received requests before creating a new request.")).accessibilityFocused($resultFocused)
            if model.canReviewRejectedCorrection {
                ContributorCorrectionButton(model: model)
            }
            Button(ht("I checked received requests; clear this retry")) { Task { await model.discardPendingAfterReview() } }
        case .received(let receipt): Label(receipt.contributorDeliveryLabel, systemImage: "checkmark.circle").accessibilityFocused($resultFocused)
        case .accessEnded: Text(ht("Household access has ended or needs sign-in."))
        }
    }

}

private struct ContributorPickupMealPlan: View {
    @ObservedObject var household: HouseholdModel
    let scope: SharedMealChangeScope

    var body: some View {
        if household.contributorPickupTask == .canProposeMeals(scope) {
            DinnerSharedPlanningEntry(household: household)
        } else {
            Text(ht("Refresh the household and check meal planning access."))
        }
    }
}

struct ContributorCorrectionButton: View {
    @ObservedObject var model: HouseholdModel
    @State private var replacement: HouseholdModel.DraftReplacement?

    var body: some View {
        Button(ht("Review my correction")) {
            if let draft = model.correctionReplacingDraft {
                replacement = draft
            } else {
                Task { await model.reviewRejectedCorrection() }
            }
        }
        .confirmationDialog(ht("Replace your current draft with the saved correction?"), isPresented: Binding(
            get: { replacement != nil }, set: { if !$0 { replacement = nil } }
        ), titleVisibility: .visible, presenting: replacement) { draft in
            Button(ht("Replace draft"), role: .destructive) {
                Task { await model.reviewRejectedCorrection(replacing: draft) }
            }
            Button(ht("Cancel"), role: .cancel) {}
        }
        .onChange(of: model.correctionReplacingDraft) { _, _ in replacement = nil }
    }
}

struct OwnRequestEditActions: View {
    @ObservedObject var model: HouseholdModel
    let request: OwnRequest
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                model.edit(request)
            } label: {
                Label(ht("Edit request"), systemImage: "pencil")
                    .foregroundStyle(Theme.action)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            Divider()
            ContributorWithdrawalButton(model: model, request: request)
        }
    }
}

struct ContributorWithdrawalButton: View {
    @ObservedObject var model: HouseholdModel
    let request: OwnRequest
    @State private var reviewed: OwnRequest?

    var body: some View {
        Button(role: .destructive) {
            reviewed = request
        } label: {
            Label(ht("Withdraw request"), systemImage: "minus.circle")
                .foregroundStyle(Theme.error)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
            .accessibilityIdentifier("household.withdrawRequest")
            .buttonStyle(.borderless)
            .disabled(model.busy)
            .alert(ht("Withdraw this request?"), isPresented: Binding(
                get: { reviewed != nil }, set: { if !$0 { reviewed = nil } }
            ), presenting: reviewed) { original in
                Button(ht("Withdraw request"), role: .destructive) {
                    Task { await model.withdraw(original) }
                }
                Button(ht("Cancel"), role: .cancel) {}
            } message: { original in
                Text(verbatim: [original.originalItem, original.ownQuantity].compactMap { $0 }.joined(separator: " · "))
            }
            .onChange(of: request) { _, _ in reviewed = nil }
    }
}


/// Uses only the household and pickup returned for the current adult workspace.
struct HouseholdScopeHeading: View {
    let scope: HouseholdBootstrap
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: scope.household.label)
                .marketJournalTitle(.title2)
                .privacySensitive()
                .accessibilityIdentifier("household.scope.name")
            if let shop = scope.shopId {
                BrandScopeLabel(ht("Pickup") + " · " + String(shop.prefix(8)), systemImage: "bag")
                .accessibilityIdentifier("household.scope.pickup")
            }
            if scope.role == "shopper", scope.shopId != nil {
                Text(ht("You’re doing the shopping for this pickup."))
            } else if scope.capabilities.contains("household_admin") {
                Text(mtr("Household organizer"))
            } else if scope.capabilities.contains("own_requests") {
                Text(ht("You can send grocery requests."))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }
}

/// A shared age band that does not establish adulthood can still use local shopping
/// and existing account rights. No household or StoreKit session is opened here.
struct PrivatePlanningAccountOptions: View {
    var body: some View {
        Section {
            Text(ht("Household accounts are for adults. You can keep using your private shopping list, pantry and dinners on this iPhone."))
                .accessibilityIdentifier("household.privatePlanning")
        }
        Section {
            Link(ht("Manage App Store subscriptions"), destination: URL(string: "https://apps.apple.com/account/subscriptions/")!)
            NavigationLink(ht("Account deletion")) {
                ExistingAccountDeletionEntry()
            }.accessibilityIdentifier("household.accountDeletion")
        }
    }
}

private struct ExistingAccountDeletionEntry: View {
    @StateObject private var account = HouseholdModel(accountAccess: .existingAccountDeletion)
    @Environment(\.scenePhase) private var phase
    var body: some View {
        WorkingForm {
            if account.emailOTPEnabled, account.identity == nil || account.locked {
                Section(ht("Account deletion")) {
                    Text(ht("Use the email of your existing account to review deletion. This will not create an account."))
                    TextField(ht("Email"), text: $account.email)
                        .textContentType(.emailAddress).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                    Button(ht("Email me a code")) { Task { await account.sendCode() } }
                        .disabled(account.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if account.codeSent {
                        SecureField(ht("Email sign-in code"), text: $account.code).textContentType(.oneTimeCode).privacySensitive()
                        Button(ht("Verify code")) { Task { await account.verifyCode() } }
                            .disabled(account.code.isEmpty)
                    }
                }
            }
            if let notice = account.notice { Text(notice) }
            if let deletion = account.accountDeletion {
                NavigationLink(ht("Review deletion or check a saved receipt")) {
                    AccountDeletionView(account: account, deletion: deletion)
                }
            } else {
                Text(ht("Account deletion is unavailable on this iPhone. Open Support in Settings for help."))
            }
        }
        .disabled(account.busy)
        .navigationTitle(ht("Account deletion"))
        .onChange(of: phase) { _, phase in if phase == .background { account.lock() } }
    }
}
