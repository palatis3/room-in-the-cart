import SwiftUI
import Combine
import CoreDomain

/// Root owns the runtime permission provider and the purchase phase. This feature
/// never reconstructs either from a restored document or an entitlement flag.
struct DinnerPlanningHome: View {
    @ObservedObject private var ledger: LedgerModel
    @StateObject private var model: DinnerFeatureModel
    @State private var startingPickup = false
    var needsPantrySetup: Bool
    let pickupOpening: DinnerPickupOpeningState
    init(ledger: LedgerModel, access: @escaping DinnerFeatureModel.AccessProvider,
         phase: @escaping (UUID) -> BasketPhase, ideaCatalog: [MealTemplate] = [], runtimeChanges: AnyPublisher<Void, Never>? = nil,
         basketPrepAccess: @escaping () -> Bool = { false }, milestoneAccess: @escaping () -> Bool = { false }, needsPantrySetup: Bool = false,
         pickupOpening: DinnerPickupOpeningState = .ready) {
        self.ledger = ledger
        self.pickupOpening = pickupOpening
        self.needsPantrySetup = needsPantrySetup
        let model = DinnerFeatureModel(store: ledger, access: access, phase: phase, ideaCatalog: ideaCatalog,
            basketPrepAccess: basketPrepAccess, milestoneAccess: milestoneAccess)
        model.observe(ledger.objectWillChange)
        if let runtimeChanges { model.observeRuntime(runtimeChanges) }
        _model = StateObject(wrappedValue: model)
    }
    var body: some View {
        DinnerWorkspaceView(model: model, needsPantrySetup: needsPantrySetup, pickupOpening: pickupOpening,
                            startPickup: { startingPickup = true }) { LedgerSaveStatus(model: ledger) }
            .sheet(isPresented: $startingPickup) { NavigationStack { LedgerNewShopView(model: ledger) } }
            .environment(\.currentDinnerPlanner, model)
            .environment(\.timeZone, TimeZone(identifier: model.shop?.basis.timeZoneIdentifier ?? "") ?? .current)
            .task { await ledger.open() }
    }
}
extension LedgerModel: DinnerWorkspaceStore {}

private struct CurrentDinnerPlannerKey: EnvironmentKey {
    static let defaultValue: DinnerFeatureModel? = nil
}
extension EnvironmentValues {
    var currentDinnerPlanner: DinnerFeatureModel? {
        get { self[CurrentDinnerPlannerKey.self] }
        set { self[CurrentDinnerPlannerKey.self] = newValue }
    }
}

/// A ready pickup still requires the feature's normal per-shop access checks.
enum DinnerPickupOpeningState: Equatable {
    case ready, opening, denied, pantryRecovery, failed(String)

    @MainActor init(pickup: PickupModel, authorized: Bool, retryAvailable: Bool) {
        if pickup.ready {
            self = .ready
        } else if !authorized {
            self = .denied
        } else if pickup.pantryRouteAvailable || pickup.pantryRestartAvailable {
            self = .pantryRecovery
        } else if let error = pickup.error {
            self = .failed(error)
        } else if retryAvailable {
            self = .failed(pTr("Could not open saved pickups. Retry; existing records have not been replaced."))
        } else {
            self = .opening
        }
    }
}

private struct DinnerPickupOpeningStatus: View {
    let state: DinnerPickupOpeningState
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.privatePantryRetry) private var retryPrivatePantry

    var body: some View {
        switch state {
        case .ready:
            EmptyView()
        case .opening:
            ProgressView(ledgerText("Opening your pickups…"))
                .accessibilityIdentifier("dinner.openingPickup")
        case .denied:
            Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
        case .pantryRecovery:
            NavigationLink(pantryText("My Pantry")) { AdultPantryTab() }
        case .failed(let message):
            Text(verbatim: message).foregroundStyle(Theme.error)
            Button(pTr("Retry opening")) {
                if let retryPrivatePantry { retryPrivatePantry() }
                else { Task { await pickup.load() } }
            }.accessibilityIdentifier("dinner.retryOpeningPickup")
        }
    }
}

private enum TonightSelection: Hashable {
    case planned(UUID)
    case cooked(UUID)
}

struct DinnerFirstListOrigin: Identifiable {
    let id = UUID()
    let workspace: UUID
    let owner: CapturePrivateIdentity
    let accessGeneration: UUID

    @MainActor func matches(ledger: LedgerModel, access: WorkspaceAccess, household: HouseholdModel) -> Bool {
        UIApplication.shared.isProtectedDataAvailable && ledger.ready && !ledger.hasPendingLedgerDeletion &&
            ledger.sourceWorkspaceID == workspace && access.generation == accessGeneration &&
            household.projection?.grantId == nil && CapturePrivateIdentity.current(access: access, household: household) == owner
    }
}

struct DinnerWorkspaceView<SaveStatus: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: DinnerFeatureModel
    @Environment(\.pickupLedger) private var liveLedger
    @Environment(\.dinnerHousehold) private var household
    var needsPantrySetup = false
    var pickupOpening: DinnerPickupOpeningState = .ready
    let startPickup: () -> Void
    @ViewBuilder let saveStatus: () -> SaveStatus
    @State private var weekStart = Date()
    @State private var showWeekGrid = false
    @State private var tonightSelection: TonightSelection?
    @State private var choosingRecipeSource = false
    private struct RecipeEditor: Identifiable {
        let id = UUID()
        let recipe: MealTemplate?
        var pasteEntry = false
    }
    @State private var editingRecipe: RecipeEditor?
    @State private var handoff: MealTemplate?
    private struct PlannerSheet: Identifiable {
        enum Destination {
            case tonight
            case firstDinner(DinnerFeatureModel.ChosenMealsOrigin)
            case chosen(DinnerFeatureModel.ChosenMealsOrigin)
            case library(DinnerFeatureModel.ChosenMealsOrigin)
            case rotations(DinnerFeatureModel.ChosenMealsOrigin)
        }
        let id = UUID()
        let destination: Destination
    }
    private struct FirstDinner {
        let source: DinnerFirstListOrigin
        let shopID: UUID
    }
    @EnvironmentObject private var workspaceAccess: WorkspaceAccess
    @State private var firstList: DinnerFirstListOrigin?
    @State private var firstDinner: FirstDinner?
    @State private var listSheetClosed = true
    @State private var plannerSheet: PlannerSheet?
    @AccessibilityFocusState private var rotationsFocused: Bool
    @State private var returningToRotationsButton = false
    var body: some View {
        List {
            Group {
                if !model.store.ready {
                    ProgressView()
                } else if pickupOpening == .opening {
                    DinnerPickupOpeningStatus(state: pickupOpening)
                } else if model.shop == nil {
                    if let library = privateRecipeLibrary, let first = library.workspace.mealTemplates.first {
                        Section {
                            VStack(alignment: .leading, spacing: 16) {
                                DinnerTonightHeading(eyebrow: tonightText("Recipe library"), title: nil,
                                    detail: tonightText("Free reusable dinner")) {
                                    Text(verbatim: first.title).font(.system(.title2, design: .serif, weight: .semibold))
                                }
                                Button(dinnerText("Plan this dinner")) { handoff = first }
                                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.planSaved")
                                recipeEditorButton(recipe: first, featured: true)
                            }.padding(.vertical, 6)
                            reusableCookLink(library, recipe: first)
                            firstDinnerButton
                            availableTonightLink
                        }
                        Section {
                            ForEach(library.workspace.mealTemplates.dropFirst()) { recipe in
                                recipeEditorButton(recipe: recipe)
                            }
                            recipeSourceButton(library)
                        }
                    } else {
                        Section {
                            VStack(alignment: .leading, spacing: 16) {
                                DinnerTonightHeading(title: dinnerText(model.workspace.shops.isEmpty ? "No dinner planned" : "No pickup selected"),
                                    detail: dinnerText("Choose a shopping list to plan a night, or save a recipe for later.")) { EmptyView() }
                                if let library = privateRecipeLibrary {
                                    firstDinnerButton
                                    recipeSourceButton(library).buttonStyle(.borderless)
                                }
                            }.padding(.vertical, 6)
                            availableTonightLink
                        }
                    }
                    Section {
                        startPickupButton
                        if let household { HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.planTogether") }
                        if let liveLedger, liveLedger.ready, model.store === liveLedger {
                            RecordsRecoveryLink(accessibilityID: "dinner.recipeFiles", dinnerModel: model)
                        }
                    } header: {
                        Text(dinnerText("Plan"))
                    }
                } else if pickupOpening != .ready {
                    DinnerPickupOpeningStatus(state: pickupOpening)
                } else if !model.accessAvailable {
                    Section { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
                } else if let shop = model.shop {
                    Section {
                        DinnerTonightPlan(model: model, shop: shop) { tonightSelection = $0 }
                        addManualDinner
                        availableTonightLink
                    }
                    Section(dinnerText("My dinner plan")) {
                        NavigationLink {
                            DinnerWeekView(model: model, shopID: shop.id, weekStart: $weekStart,
                                showWeekGrid: $showWeekGrid, saveStatus: saveStatus)
                        } label: {
                            WorkingRouteLabel(dinnerText("This week"), detail: dinnerText("Choose a night or see a meal you already planned."), systemImage: "calendar")
                        }.accessibilityIdentifier("dinnerWeekEntry")
                        if #available(iOS 18, *) {
                            NavigationLink { DinnerLibraryView(model: model) } label: { libraryLabel }
                                .accessibilityIdentifier("dinnerLibrary")
                        } else {
                            Button {
                                if let origin = model.chosenMealsOrigin { plannerSheet = PlannerSheet(destination: .library(origin)) }
                            } label: { libraryLabel }.accessibilityIdentifier("dinnerLibrary")
                        }
                        if let household { HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.planTogether") }
                    }
                    if model.preview != nil {
                        Section { DinnerDecisionButton(model: model, title: dinnerText("Review pending dinner changes"), identifier: "dinnerPending", preservePending: false) { DinnerPreviewView(model: model) } }
                    }
                    planningTools
                    recipeTools
                    if model.budgetVisible {
                        Section(dinnerText("Grocery costs")) {
                            if model.basketPrepAccess(), model.localIdeaWorkspaceID != nil, model.phaseProvider(shop.id) == .draft {
                                DinnerDecisionButton(model: model, title: dinnerPlanText("Three dinners, one basket"), identifier: "dinner.threeNightBasket", systemImage: "basket") {
                                    ThreeDinnerBasketView(model: model, shop: shop)
                                }
                            }
                            DinnerDecisionButton(model: model, title: dinnerText("Price a dinner plan or compare pairings"), identifier: "dinnerPairings", systemImage: "chart.bar") {
                                DinnerScenarioEditor(model: model, shop: shop)
                            }
                            NavigationLink { DinnerQuotesView(model: model) } label: {
                                WorkingRouteLabel(dinnerText("Compare two store trips"), systemImage: "cart")
                            }
                            if model.paid, model.localIdeaWorkspaceID != nil {
                                NavigationLink { WeeklyCostReviewView(model: model) } label: {
                                    WorkingRouteLabel(dinnerText("Weekly costs and outcomes"), systemImage: "calendar")
                                }
                            }
                        }.disabled(!model.editable)
                    }
                    if model.basketPrepAccess(), model.localIdeaWorkspaceID != nil {
                        DinnerPrepAgenda(model: model)
                    }
                    Section(dinnerText("Earlier plans")) {
                        if #available(iOS 18, *) {
                            NavigationLink { DinnerAllMealsView(model: model) } label: { earlierLabel }
                                .accessibilityIdentifier("dinner.earlier")
                        } else {
                            Button {
                                if let origin = model.chosenMealsOrigin { plannerSheet = PlannerSheet(destination: .chosen(origin)) }
                            } label: { earlierLabel }.accessibilityIdentifier("dinner.earlier")
                        }
                        NavigationLink { FamilyDecisionsEntry(localShopID: shop.id) } label: {
                            WorkingRouteLabel(HistoryCopy.text("Family decision history"), systemImage: "person.2")
                        }
                    }.disabled(!model.editable)
                }
                if let household { HouseholdTonightLink(household: household) }
                if let liveLedger, liveLedger.ready, model.store === liveLedger, model.basketPrepAccess() {
                    Section {
                        NavigationLink(dinnerText("Private meal preferences")) { PrivateMealPreferencesEntry(ledger: liveLedger) }
                            .accessibilityIdentifier("dinner.mealPreferences")
                    }
                }
                DinnerFeedback(model: model)
                Section { saveStatus() }
            }.listRowBackground(Theme.surface)
        }.workingSurface().navigationTitle(dinnerText("Dinners")).navigationBarTitleDisplayMode(.inline).listStyle(.insetGrouped)
        .navigationDestination(item: $tonightSelection) { selection in
            switch selection {
            case .planned(let id): DinnerOccurrenceView(model: model, occurrenceID: id)
            case .cooked(let id): DinnerCookedPortionsView(model: model, id: id)
            }
        }
        .onChange(of: model.shop?.id) { _, _ in
            tonightSelection = nil
            openFirstDinnerIfReady()
        }
        .onChange(of: model.chosenMealsOrigin) { _, _ in openFirstDinnerIfReady() }
        .onChange(of: pickupOpening) { _, _ in openFirstDinnerIfReady() }
        .sheet(item: $firstList, onDismiss: {
            listSheetClosed = true
            openFirstDinnerIfReady()
        }) { source in
            if let ledger = privateRecipeLibrary, let household {
                DinnerFirstListPicker(ledger: ledger, access: workspaceAccess, household: household,
                                      source: source, permitsPlanning: model.basketPrepAccess) { id in
                    firstDinner = FirstDinner(source: source, shopID: id)
                }
            } else { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
        }
        .sheet(item: $plannerSheet, onDismiss: {
            if returningToRotationsButton {
                returningToRotationsButton = false
                rotationsFocused = true
            }
        }) { sheet in
            switch sheet.destination {
            case .tonight:
                NavigationStack {
                    TonightEntry(pantryDiscovery: true).toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ledgerText("Close")) { plannerSheet = nil }
                        }
                    }
                }
            case .firstDinner(let origin):
                DinnerScopedPlannerSheet(model: model, origin: origin, protectsManualEdits: true,
                                         close: { plannerSheet = nil }) {
                    DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true, reviewPresentation: .inPlace)
                }
                .presentationDetents([.large])
            case .chosen(let origin):
                DinnerScopedPlannerSheet(model: model, origin: origin, close: { plannerSheet = nil }) {
                    DinnerAllMealsView(model: model)
                }
            case .library(let origin):
                DinnerScopedPlannerSheet(model: model, origin: origin, close: { plannerSheet = nil }) {
                    DinnerLibraryView(model: model)
                }
            case .rotations(let origin):
                DinnerScopedPlannerSheet(model: model, origin: origin, protectsManualEdits: true,
                                         close: { plannerSheet = nil }) {
                    DinnerRotationsView(model: model, weekStart: weekStart)
                }
                .environment(\.advanceToDinnerApply, nil)
                .environment(\.closeDinnerDecision, nil)
                .presentationDetents([.large])
            }
        }
        .sheet(item: $editingRecipe) { editor in
            if let library = privateRecipeLibrary {
                NavigationStack { DinnerPrivateRecipeEditor(ledger: library, recipe: editor.recipe, pasteEntry: editor.pasteEntry) }
            }
        }
        .sheet(item: $handoff) { recipe in NavigationStack { SavedDinnerHandoffView(recipe: recipe) } }
    }

    private var privateOwner: CapturePrivateIdentity? {
        guard let household, privateRecipeLibrary != nil else { return nil }
        return CapturePrivateIdentity.current(access: workspaceAccess, household: household)
    }

    private func permitsFirstList(_ source: DinnerFirstListOrigin) -> Bool {
        guard let ledger = privateRecipeLibrary, let household else { return false }
        return source.matches(ledger: ledger, access: workspaceAccess, household: household)
    }

    private func openFirstDinnerIfReady() {
        guard listSheetClosed, let firstDinner else { return }
        guard permitsFirstList(firstDinner.source), model.shop?.id == firstDinner.shopID else {
            self.firstDinner = nil
            return
        }
        guard pickupOpening == .ready, let origin = model.chosenMealsOrigin else { return }
        self.firstDinner = nil
        plannerSheet = PlannerSheet(destination: .firstDinner(origin))
    }

    @ViewBuilder private var firstDinnerButton: some View {
        if let workspace = privateRecipeLibrary?.sourceWorkspaceID, let owner = privateOwner {
            Button {
                firstDinner = nil
                listSheetClosed = false
                firstList = DinnerFirstListOrigin(workspace: workspace, owner: owner, accessGeneration: workspaceAccess.generation)
            } label: {
                Label(dinnerText("Plan a dinner"), systemImage: "calendar.badge.plus")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(PrimaryAction()).disabled(!model.editable)
            .accessibilityIdentifier("dinner.firstPlan")
        }
    }

    private var addManualDinner: some View {
        Group {
            if #available(iOS 18, *) {
                NavigationLink { DinnerTemplateEditor(model: model, purpose: .manual) } label: {
                    Label(dinnerText("Add a manual dinner"), systemImage: "plus")
                }.accessibilityIdentifier("dinnerManual")
            } else {
                // Pushing the editor from the live Tonight row stalls layout on iOS 17.
                DinnerDecisionButton(model: model, title: dinnerText("Add a manual dinner"), identifier: "dinnerManual") {
                    DinnerTemplateEditor(model: model, purpose: .manual, isDecisionRoot: true,
                                         reviewPresentation: .inPlaceClosingDecisionOnSave)
                }
            }
        }.buttonStyle(PrimaryAction()).disabled(!model.editable)
    }

    private var libraryLabel: some View {
        WorkingRouteLabel(dinnerText("Dinner library"), detail: dinnerText("Your saved recipes and dinners."), systemImage: "books.vertical")
    }

    private var earlierLabel: some View {
        WorkingRouteLabel(dinnerText("All chosen dinners, including earlier dates"), systemImage: "clock")
    }

    private var planningTools: some View {
        Section(dinnerText("Plan another night")) {
            DinnerDecisionButton(model: model, title: dinnerText("Choose dinners from last week"), identifier: "dinner.repeatWeek", systemImage: "calendar.badge.clock") {
                DinnerRepeatWeekView(model: model, initialDate: weekStart)
            }
            if model.paid {
                ForEach(model.state.rotations) { rotation in
                    DinnerDecisionButton(model: model, title: dinnerFormat("Choose nights from %@", rotation.title),
                                         identifier: "dinner.rotation.nights." + rotation.id.uuidString, systemImage: "calendar") {
                        DinnerRotationReview(model: model, rotation: rotation, initialStart: weekStart)
                    }
                }
            }
            if #available(iOS 18, *) {
                NavigationLink { DinnerRotationsView(model: model, weekStart: weekStart) } label: { rotationsLabel }
                    .accessibilityIdentifier("dinner.rotations")
            } else {
                Button {
                    guard let origin = model.chosenMealsOrigin else { return }
                    returningToRotationsButton = true
                    plannerSheet = PlannerSheet(destination: .rotations(origin))
                } label: { rotationsLabel }
                .accessibilityIdentifier("dinner.rotations")
                .accessibilityFocused($rotationsFocused)
            }
            NavigationLink { DinnerIdeasView(model: model) } label: {
                WorkingRouteLabel(dinnerText("Review a dinner idea"), systemImage: "fork.knife")
            }
            NavigationLink { DinnerReservationView(model: model) } label: {
                WorkingRouteLabel(dinnerText("Protect a lunch or side"), systemImage: "takeoutbag.and.cup.and.straw")
            }
        }.disabled(!model.editable)
    }

    private var rotationsLabel: some View {
        WorkingRouteLabel(dinnerText("Dinner rotations"), detail: dinnerText("Save a named set of dinners with a Household planning seat."),
                          systemImage: "arrow.triangle.2.circlepath")
    }

    private var recipeTools: some View {
        Section(dinnerText("Recipes")) {
            if let library = privateRecipeLibrary {
                if let recipe = library.workspace.mealTemplates.first {
                    Button { handoff = recipe } label: {
                        WorkingRouteLabel(recipe.title, detail: dinnerText("Plan a saved dinner"), systemImage: "calendar.badge.plus")
                    }.accessibilityIdentifier("dinner.planSaved")
                    reusableCookLink(library, recipe: recipe)
                }
                recipeSourceButton(library).disabled(!model.editable)
            }
            NavigationLink { RecipeCaptureEntry(model: model) } label: {
                WorkingRouteLabel(captureText("Review a recipe from text or photo"), systemImage: "doc.viewfinder")
            }.disabled(!model.editable).accessibilityIdentifier("dinner.scanRecipe")
        }
    }

    private func reusableCookLink(_ ledger: LedgerModel, recipe: MealTemplate) -> some View {
        NavigationLink(recordsText("Cook this recipe")) {
            ReusableDinnerCookingEntry(ledger: ledger, recipe: recipe) {
                model.store === ledger && model.basketPrepAccess() && ledger.workspace.mealTemplates.first?.id == recipe.id
            }
        }.accessibilityIdentifier("cooking.openReusableDinner")
    }

    private func recipeEditorButton(recipe: MealTemplate, featured: Bool = false) -> some View {
        Button { editingRecipe = RecipeEditor(recipe: recipe) } label: {
            if featured {
                Label(dinnerText("Edit saved recipe"), systemImage: "pencil")
                    .accessibilityLabel(dinnerFormat("Edit saved recipe, %@", recipe.title))
            } else {
                Text(verbatim: recipe.title).font(.system(.title3, design: .serif, weight: .semibold))
            }
        }.accessibilityIdentifier("dinner.savedRecipe." + recipe.id.uuidString)
    }

    private func recipeSourceButton(_ ledger: LedgerModel) -> some View {
        let title = dinnerText(ledger.workspace.mealTemplates.isEmpty ? "Save a recipe" : "Replace Free reusable dinner")
        return Button { choosingRecipeSource = true } label: {
            if typeSize.isAccessibilitySize {
                Text(verbatim: title).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } else {
                Label(title, systemImage: "book")
            }
        }.accessibilityIdentifier("dinner.saveFirstRecipe")
            .confirmationDialog(title, isPresented: $choosingRecipeSource, titleVisibility: .visible) {
                Button(dinnerText("Write a recipe")) { startRecipeEntry(pasteEntry: false) }
                Button(dinnerText("Paste ingredients and steps")) { startRecipeEntry(pasteEntry: true) }
                Button(ledgerText("Cancel"), role: .cancel) {}
            }
    }

    private func startRecipeEntry(pasteEntry: Bool) {
        guard privateRecipeLibrary != nil, model.shop == nil || (model.accessAvailable && model.editable) else { return }
        editingRecipe = RecipeEditor(recipe: nil, pasteEntry: pasteEntry)
    }

    private var privateRecipeLibrary: LedgerModel? {
        guard let liveLedger, model.store === liveLedger, model.basketPrepAccess() else { return nil }
        return liveLedger
    }

    private var startPickupButton: some View {
        Button(action: startPickup) {
            JournalActionLabel(ledgerText("Start pickup"), systemImage: "cart.badge.plus")
        }
        .accessibilityIdentifier("dinnerStartPickup")
    }

    @ViewBuilder private var availableTonightLink: some View {
        if let liveLedger, liveLedger.ready, model.store === liveLedger {
            tonightLink
            SavedCatalogRecipesLink()
        }
    }

    private var tonightLink: some View {
        Group {
            if #available(iOS 18, *) {
                NavigationLink { TonightEntry(pantryDiscovery: true) } label: { tonightLabel }
            } else {
                // Pushing from this observed list can stall during layout on iOS 17.
                Button { plannerSheet = PlannerSheet(destination: .tonight) } label: { tonightLabel }
            }
        }.accessibilityIdentifier("dinner.tonight")
    }

    private var tonightLabel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(pantryText("What can I make?"), systemImage: "fork.knife")
            if needsPantrySetup { Text(dinnerText("Set up My Pantry to use food you have at home.")).font(.footnote).foregroundStyle(Theme.secondary) }
        }
    }
}

private struct DinnerFirstListPicker: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var access: WorkspaceAccess
    @ObservedObject var household: HouseholdModel
    let source: DinnerFirstListOrigin
    let permitsPlanning: @MainActor () -> Bool
    let selected: (UUID) -> Void
    @State private var creating: Bool
    @State private var presented = false
    @Environment(\.dismiss) private var dismiss

    init(ledger: LedgerModel, access: WorkspaceAccess, household: HouseholdModel, source: DinnerFirstListOrigin,
         permitsPlanning: @escaping @MainActor () -> Bool, selected: @escaping (UUID) -> Void) {
        self.ledger = ledger
        self.access = access
        self.household = household
        self.source = source
        self.permitsPlanning = permitsPlanning
        self.selected = selected
        _creating = State(initialValue: ledger.workspace.shops.isEmpty)
    }

    private var authorized: Bool {
        permitsPlanning() && source.matches(ledger: ledger, access: access, household: household)
    }

    private func canChooseList() -> Bool { presented && authorized && ledger.shop == nil }

    private func continueWithList(_ id: UUID) {
        guard presented, authorized, ledger.shop?.id == id else { return }
        selected(id)
    }

    var body: some View {
        NavigationStack {
            if !authorized {
                Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close")) { dismiss() } } }
            } else if creating {
                LedgerNewShopView(model: ledger, namingShoppingList: true,
                                  authorize: canChooseList, onShopSelected: continueWithList)
            } else {
                WorkingForm {
                    Section {
                        ForEach(ledger.workspace.shops) { shop in
                            Button(shop.title) {
                                Task {
                                    await ledger.selectShop(shop.id, authorize: canChooseList,
                                        onSelected: { id in continueWithList(id); dismiss() })
                                }
                            }
                        }
                        Button(dinnerText("Create shopping list")) { creating = true }
                    }
                    LedgerSaveStatus(model: ledger, showsLastSave: false)
                }
                .disabled(ledger.saving)
                .navigationTitle(dinnerText("Choose a shopping list"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
            }
        }
        .onAppear { presented = true }
        .onDisappear { presented = false }
        .interactiveDismissDisabled(ledger.saving)
    }
}

/// The Dinners root owns the selected week and presentation, so popping this
/// destination or switching tabs keeps the same local calendar context.
struct DinnerWeekView<SaveStatus: View>: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var shopID: UUID
    @Binding var weekStart: Date
    @Binding var showWeekGrid: Bool
    @ViewBuilder let saveStatus: () -> SaveStatus
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    private enum Destination: Hashable { case meal(UUID), cooked(UUID), addMeal(MealDay), note(MealDay), reservation }
    @State private var destination: Destination?

    init(model: DinnerFeatureModel, shopID: UUID, weekStart: Binding<Date>,
         showWeekGrid: Binding<Bool>, @ViewBuilder saveStatus: @escaping () -> SaveStatus) {
        self.model = model; _shopID = State(initialValue: shopID)
        _weekStart = weekStart; _showWeekGrid = showWeekGrid; self.saveStatus = saveStatus
    }

    var body: some View {
        Group {
            if model.shop?.id == shopID {
                VStack(spacing: 0) {
                    weekList
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                    Theme.canvas.frame(height: 8)
                        .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                        .accessibilityHidden(true)
                }
            } else {
                pickupChanged
            }
        }
        .navigationTitle(dinnerText("This week"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .dinnerAccess(model)
            .navigationDestination(item: $destination) { selection in
                if model.shop?.id == shopID {
                    switch selection {
                    case .addMeal(let day): DinnerTemplateEditor(model: model, purpose: .manual, initialDay: day)
                    case .meal(let id): DinnerOccurrenceView(model: model, occurrenceID: id)
                    case .cooked(let id): DinnerCookedPortionsView(model: model, id: id)
                    case .note(let day): DinnerNoteView(model: model, day: day)
                    case .reservation: DinnerReservationView(model: model)
                    }
                } else { pickupChanged }
            }
    }

    private var weekList: some View {
        List {
            Section {
                if let shop = model.shop { Text(shop.title).font(.headline) }
                if model.phaseProvider(shopID) == .draft {
                    DinnerDecisionButton(model: model, title: dinnerText("Repeat last week"), identifier: "week.repeat") {
                        DinnerRepeatWeekView(model: model, initialDate: weekStart, useSelectedStart: true)
                    }.disabled(!model.editable)
                }
                if pickup.selectedID == shopID, pickup.journey?.basket?.phase == .reportedPlaced {
                    NavigationLink(pTr("Record what came home")) {
                        if model.shop?.id == shopID, model.accessAvailable, pickup.selectedID == shopID,
                           pickup.journey?.basket?.phase == .reportedPlaced {
                            PickupArrivalView(model: pickup)
                        } else { pickupChanged }
                    }
                        .accessibilityIdentifier("week.arrival")
                }
                Button(dinnerText("Protect a lunch or side")) { destination = .reservation }
                    .disabled(!model.editable)
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(dinnerText("Week starting")).font(.headline)
                    DatePicker(dinnerText("Week starting"), selection: $weekStart, displayedComponents: .date)
                        .datePickerStyle(.compact).labelsHidden().fixedSize().accessibilityIdentifier("dinnerWeekStart")
                }
                Picker(dinnerText("Week display"), selection: $showWeekGrid) {
                    Text(dinnerText("List")).tag(false)
                    Text(dinnerText("Grid")).tag(true)
                }.pickerStyle(.segmented).accessibilityIdentifier("dinnerWeekDisplay")
                if let shop = model.shop, let start = try? MealDay(date: weekStart, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
                   let week = try? model.week(start: start),
                   case .success(let current) = currentMeals {
                    Text(dinnerFormat("Week time zone: %@", DinnerWeekDate.zoneLabel(start, locale: locale)))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("dinner.weekZone")
                    if showWeekGrid {
                        weekGrid(week.days, in: shop, current: current)
                    } else {
                        ForEach(week.days, id: \.day) { day in
                            dayContent(day, in: shop, current: current).padding(.vertical, 6).buttonStyle(.borderless)
                        }
                    }
                    if !current.unscheduled.isEmpty {
                        Text(dinnerText("Unscheduled")).font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(current.unscheduled) { meal in mealLink(meal) }
                    }
                } else { Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                    .accessibilityIdentifier("dinner.currentMealsUnavailable") }
            } header: {
                Text(dinnerText("Week")).font(.headline).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            if model.preview != nil {
                Section { DinnerDecisionButton(model: model, title: dinnerText("Review pending dinner changes"), identifier: "dinnerPending", preservePending: false) { DinnerPreviewView(model: model) } }
            }
            DinnerFeedback(model: model)
            Section { saveStatus() }
        }.listStyle(.insetGrouped).scrollContentBackground(.hidden).background(Theme.canvas)
    }

    private var currentMeals: Result<DinnerCurrentMeals, Error> { Result { try model.currentMeals(pickup: pickup) } }
    private func weekGrid(_ days: [DinnerMealWeek.Day], in shop: ShoppingLedger, current: DinnerCurrentMeals) -> some View {
        let rowLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        // List rows keep each pair's accessibility elements stable as text size changes.
        return ForEach(days.indices.filter { $0.isMultiple(of: 2) }, id: \.self) { start in
            rowLayout {
                ForEach(days[start..<min(start + 2, days.count)], id: \.day) { day in
                    dayContent(day, in: shop, current: current)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
                }
            }.buttonStyle(.borderless)
        }
    }
    private var pickupChanged: some View {
        ContentUnavailableView(dinnerText("Pickup selection changed"), systemImage: "arrow.triangle.2.circlepath",
            description: Text(dinnerText("Return to the original pickup to review this week.")))
    }
    private func dayContent(_ day: DinnerMealWeek.Day, in shop: ShoppingLedger, current: DinnerCurrentMeals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(DinnerWeekDate.label(day.day, locale: locale)).font(.headline).accessibilityAddTraits(.isHeader)
            if DinnerWeekDate.changesOffset(on: day.day, weekStart: weekStart) {
                Text(dinnerFormat("Time change: %@", DinnerWeekDate.zoneLabel(day.day, locale: locale)))
                    .font(.caption)
            }
            ForEach(current.on(day.day)) { meal in mealLink(meal, calendarZone: day.day.timeZoneIdentifier) }
            ForEach(current.cooked(on: day.day)) { claim in
                Button { destination = .cooked(claim.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        DinnerCookedPortionsLabel(claim: claim)
                        savedZone(claim.cookedDinner?.day, calendarZone: day.day.timeZoneIdentifier)
                    }
                }
                    .buttonStyle(.borderless).accessibilityIdentifier("dinner.leftover.\(claim.id)")
            }
            ForEach(day.notes) { note in
                VStack(alignment: .leading) {
                    Text(dinnerNoteKind(note.kind)).font(.subheadline.bold())
                    if !note.text.isEmpty { Text(note.text) }
                    savedZone(note.day, calendarZone: day.day.timeZoneIdentifier)
                }.accessibilityElement(children: .combine)
            }
            ForEach(day.protectedContributionIDs, id: \.self) { id in
                if let source = shop.contributions.first(where: { $0.id == id && $0.removedAt == nil }),
                   case .protectedNeed(let purpose) = source.source {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(dinnerFormat("Protected: %@ · %@", source.productName, dinnerQuantity(source.quantity)))
                        Text(dinnerFormat("Purpose: %@", purpose)).font(.subheadline)
                        let savedDay = model.state.protectedDays.first { $0.shopID == shop.id && $0.contributionID == id }?.day
                        savedZone(savedDay, calendarZone: day.day.timeZoneIdentifier)
                    }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerProtected-\(id)")
                }
            }
            if model.editable, model.phaseProvider(shop.id) == .draft {
                Button { destination = .addMeal(day.day) } label: {
                    Label(dinnerText("Plan one dinner"), systemImage: "calendar.badge.plus")
                        .frame(minHeight: 44, alignment: .leading)
                }.buttonStyle(.borderless)
                    .accessibilityLabel(dinnerFormat("Plan a dinner for %@", DinnerWeekDate.label(day.day, locale: locale)))
                    .accessibilityIdentifier("dinnerDayAdd-\(day.day.iso8601)")
            }
            Button { destination = .note(day.day) } label: {
                Text(dinnerText("Add or edit a day note")).frame(minHeight: 44, alignment: .leading)
            }.buttonStyle(.borderless)
                .accessibilityIdentifier("dinnerDayNote-\(day.day.year)-\(day.day.month)-\(day.day.day)")
        }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private func savedZone(_ day: MealDay?, calendarZone: String) -> some View {
        if let day, day.timeZoneIdentifier != calendarZone {
            Text(dinnerFormat("Saved time zone: %@", DinnerWeekDate.zoneLabel(day, locale: locale)))
                .font(.caption)
        }
    }
    private func mealLink(_ meal: DinnerCurrentMeal, calendarZone: String? = nil) -> some View {
        // Several calendar actions share one List row in Grid. Explicit selection
        // avoids the row-wide NavigationLink activation choosing a different day.
        Button { destination = .meal(meal.id) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.title).font(.headline)
                Text(dinnerFormat("Servings: %@", meal.servings.description))
                if let calendarZone { savedZone(meal.scheduledDay, calendarZone: calendarZone) }
                if meal.isHidden { Text(dinnerText("Hidden dinner")) }
            }.frame(minHeight: 44, alignment: .leading)
        }.buttonStyle(.borderless).accessibilityIdentifier("dinnerOccurrence-\(meal.id)")
    }
}

struct DinnerFeedback: View {
    @ObservedObject var model: DinnerFeatureModel
    @AccessibilityFocusState private var errorFocused: Bool
    var body: some View {
        if let error = model.error { Section { Text(error).foregroundStyle(Theme.error).accessibilityIdentifier("dinnerError").accessibilityFocused($errorFocused)
            .onAppear { errorFocused = true }.onChange(of: error) { _, _ in errorFocused = true } } }
        if let notice = model.notice { Section { Text(notice).accessibilityIdentifier("dinnerNotice") } }
    }
}
struct DinnerPreviewView: View {
    @ObservedObject var model: DinnerFeatureModel
    var showsToolbarCancel = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeDinnerDecision) private var close
    @State private var detailedReviewID: UUID?
    @State private var saved: SavedSchedule?
    @AccessibilityFocusState private var savedFocused: Bool

    private struct SavedSchedule {
        let identity: DinnerFeatureModel.EditorIdentity
        let reviewID: UUID
        let mealIDs: [UUID]
    }

    private var savedMeals: [MealOccurrence]? {
        guard let saved, model.accessAvailable, model.editorIdentity == saved.identity,
              let shop = model.shop, model.state.applyReceipts.contains(where: {
                  $0.id == saved.reviewID && $0.appliedBy == saved.identity.actorID && $0.proposal.shopID == shop.id
              }) else { return nil }
        let meals = saved.mealIDs.compactMap { id in shop.mealOccurrences.first { $0.id == id && $0.removedAt == nil } }
        return meals.count == saved.mealIDs.count ? meals : nil
    }

    @ViewBuilder private func scheduleFacts(_ meal: MealOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: meal.title).font(.headline)
            if let day = meal.scheduledDay, let date = day.date {
                Text(date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: day.timeZoneIdentifier) ?? .current)))
            }
            Text(dinnerFormat("Servings: %@", meal.servings.description))
        }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-" + meal.id.uuidString)
    }

    private func finish() { if let close { close() } else { dismiss() } }
    private func cancel() {
        guard !model.busy else { return }
        model.cancelPreview()
        finish()
    }
    var body: some View {
        List {
            Group {
                if let meals = savedMeals {
                    Section {
                        let confirmation = dinnerText(meals.count == 3 ? "Three dinners added" : "Dinner changes saved.")
                        Label(confirmation, systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(confirmation)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityFocused($savedFocused)
                            .accessibilityIdentifier("dinner.schedule.saved")
                            .onAppear { savedFocused = true }
                        ForEach(meals) { meal in
                            scheduleFacts(meal)
                            if meals.count == 3 {
                                ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                                    Text(dinnerProtectedServings(group))
                                }
                            }
                        }
                        Button(ledgerText("Done")) { finish() }.accessibilityIdentifier("dinner.schedule.done")
                    }
                } else if let preview = model.preview, model.canReviewPreview,
                          detailedReviewID != preview.proposal.id, model.canApply, let workspaceID = model.localIdeaWorkspaceID,
                          let meal = preview.unchangedGroceriesForScheduleEdit(in: model.workspace, workspaceID: workspaceID) {
                    Section {
                        scheduleFacts(meal)
                        let ingredientIDs = Set(meal.ingredientContributionIDs)
                        let names = preview.projectedContributions.filter { ingredientIDs.contains($0.id) && $0.removedAt == nil }.map(\.productName)
                        Text(names.count <= 2 && !names.isEmpty
                            ? dinnerFormat("The grocery amounts for %@ stay the same.", ListFormatter.localizedString(byJoining: names))
                            : dinnerFormat("Grocery amounts stay the same for %lld ingredients.", Int64(names.count)))
                            .accessibilityIdentifier("dinner.schedule.groceries")
                        Button(dinnerText("Save dinner plan")) {
                            guard let identity = model.editorIdentity else { return }
                            Task {
                                if await model.applyPreview() {
                                    saved = SavedSchedule(identity: identity, reviewID: preview.proposal.id, mealIDs: [meal.id])
                                }
                            }
                        }.buttonStyle(PrimaryAction()).disabled(!model.canApply)
                            .accessibilityIdentifier("dinnerApply")
                    }
                    Section {
                        Button(dinnerText("Show full review")) { detailedReviewID = preview.proposal.id }
                            .accessibilityIdentifier("dinner.schedule.showFull")
                        Button(dinnerText("Cancel preview"), role: .cancel, action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinnerCancelPreview")
                    }
                } else if let preview = model.preview, model.canReviewPreview {
                    if let detail = model.currentSwapReview {
                        DinnerSwapEvidenceView(review: detail, showPrices: model.budgetVisible, showBasket: model.canReadSwapBasket)
                    }
                    Section {
                        Text(dinnerText("Review before applying")).font(.title2.bold())
                        Text(dinnerText("Only the changes listed here will be applied. Cancel keeps your saved pickup unchanged."))
                        if preview.proposal.isIsolatedPreview { Text(dinnerText("Exploration only. This preview cannot be applied.")) }
                        if preview.needsPurchaseAmendment { Text(dinnerText("This basket is locked. Save a proposal for a purchase amendment.")) }
                        if model.sharedPreview { Text(dinnerText("Shared changes need an authorized server commit. You can save this proposal on this device.")) }
                    }
                    Section(dinnerText("Dinners")) {
                        ForEach(preview.projectedMeals.filter { preview.changedOccurrenceIDs.contains($0.id) }) { meal in
                            let movesDate = preview.proposal.changes.contains {
                                if case .move(let id, _) = $0 { return id == meal.id }
                                return false
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(meal.title).font(.headline)
                                Text(meal.removedAt == nil ? dinnerFormat("Servings: %@", meal.servings.description) : dinnerText("Remove chosen dinner"))
                                if movesDate, let original = model.shop?.mealOccurrences.first(where: { $0.id == meal.id }) {
                                    Text(dinnerFormat("Before: %@", original.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled")))
                                    Text(dinnerFormat("After: %@", meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled")))
                                    Text(dinnerText("The dinner and its serving groups move together. Grocery quantities and separate protected reservations stay as saved. Review any cook instructions already shared for this dinner."))
                                } else {
                                    Text(meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"))
                                }
                                ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                                    Text(dinnerProtectedServings(group))
                                }
                            }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewMeal-\(meal.id)")
                        }
                    }
                    if let plan = preview.proposal.repeatWeek, !plan.staples.isEmpty {
                        Section(dinnerText("Staples for this pickup")) {
                            ForEach(plan.staples, id: \.review.source) { row in
                                VStack(alignment: .leading) {
                                    Text(verbatim: row.review.line.name).font(.headline)
                                    switch row.choice {
                                    case .skip: Text(dinnerText("Skipped"))
                                    case .alreadyHandled: Text(dinnerText("Already handled"))
                                    case .needed: LabeledContent(dinnerText("Needed"), value: dinnerQuantity(row.quantity))
                                    }
                                }.accessibilityElement(children: .combine)
                            }
                        }
                    }
                    let allocations = preview.proposal.changes.compactMap { change -> DinnerAdjustment? in
                        if case .adjust(let adjustment) = change, adjustment.portionBindings != nil { return adjustment }
                        return nil
                    }
                    if !allocations.isEmpty {
                        Section(dinnerText("Resulting ingredient portions")) {
                            ForEach(allocations, id: \.occurrenceID) { adjustment in
                                ForEach(adjustment.portionBindings ?? []) { binding in
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(preview.projectedContributions.first { $0.id == binding.contributionID }?.productName ?? "")
                                            .font(.headline)
                                        if let group = adjustment.groups.first(where: { $0.id == binding.groupID }) {
                                            Text(group.name)
                                            if group.isProtected { Text(dinnerText("Protected group")) }
                                        }
                                        if let old = model.state.portionBindings.first(where: { $0.id == binding.id }) {
                                            Text(dinnerFormat("Before: %@", dinnerQuantity(old.quantity)))
                                        }
                                        Text(dinnerFormat("After: %@", dinnerQuantity(binding.quantity)))
                                    }.accessibilityElement(children: .combine)
                                        .accessibilityIdentifier("dinnerManualReviewBinding.\(binding.id)")
                                }
                            }
                        }
                    }
                    let atHome = preview.confirmedAtHomeLineIDs
                    Section(dinnerText("Grocery needs")) {
                        if preview.changedContributionIDs.isEmpty, preview.proposal.changes.contains(where: { change in
                            if case .adjust = change { return true }
                            return false
                        }) {
                            Text(dinnerText("The grocery amounts on this list stay the same."))
                        }
                        ForEach(preview.projectedContributions.filter { preview.changedContributionIDs.contains($0.id) && !atHome.contains($0.lineID) }) { source in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(source.productName).font(.headline)
                                if let old = model.shop?.contributions.first(where: { $0.id == source.id }) {
                                    Text(dinnerFormat("Before: %@", dinnerQuantity(old.quantity)))
                                } else { Text(dinnerText("New need")) }
                                Text(source.removedAt == nil ? dinnerFormat("After: %@", dinnerQuantity(source.quantity)) : dinnerText("Remove this dinner need"))
                                if case .protectedNeed(let purpose) = source.source {
                                    Text(dinnerText("Protected need"))
                                    Text(dinnerFormat("Purpose: %@", purpose))
                                    if let reservation = preview.proposal.changes.compactMap({ change -> DinnerReservation? in
                                        if case .reserve(let value) = change, value.contributionID == source.id { return value }
                                        return nil
                                    }).first {
                                        Text(reservation.day.map(dinnerDay) ?? dinnerText("Unscheduled"))
                                    }
                                }
                            }.accessibilityElement(children: .combine).accessibilityIdentifier("dinnerPreviewNeed-\(source.id)")
                        }
                    }
                    let homeRows = preview.projectedContributions.filter { preview.changedContributionIDs.contains($0.id) && atHome.contains($0.lineID) }
                    if !homeRows.isEmpty {
                        Section(dinnerText("Already at home for this dinner")) {
                            ForEach(homeRows) { source in Text(verbatim: source.productName) }
                            Text(dinnerText("Kept in the recipe. You can put it back on the shopping list in Handled."))
                        }
                    }
                    if preview.reviewsGuestPurchases {
                        DinnerGuestPurchaseReview(model: model, preview: preview)
                    }
                    if model.budgetVisible, let basis = preview.budgetBasis,
                       preview.proposal.changes.contains(where: { if case .adoptBasis = $0 { return true }; return false }) {
                        Section(dinnerText("Reviewed store basis")) {
                            Text(basis.branch)
                            if let slot = basis.slot {
                                Text(dinnerFormat("Store slot: %@",dinnerStoreSlot(slot, zoneID: basis.timeZoneIdentifier)))
                                    .accessibilityIdentifier("quoteAdoptionSlot")
                            } else {
                                Text(basis.timeZoneIdentifier)
                            }
                            Text(dinnerText("Changing store facts invalidates the current quote. The reviewed comparison remains in history."))
                        }
                    }
                    DinnerSharedProposalEntry(model: model, preview: preview)
                    Section {
                        Button(dinnerText(preview.proposal.tool == .threeDinnerBasket ? "Add 3 dinners" : "Apply once")) {
                            let identity = model.editorIdentity
                            let chosen = preview.proposal.changes.compactMap { change -> UUID? in
                                if case .choose(let meal) = change { return meal.occurrenceID }
                                return nil
                            }
                            Task {
                                guard await model.applyPreview() else { return }
                                if preview.proposal.tool == .threeDinnerBasket, let identity, chosen.count == 3 {
                                    saved = SavedSchedule(identity: identity, reviewID: preview.proposal.id, mealIDs: chosen)
                                } else { finish() }
                            }
                        }
                            .disabled(!model.canApply).accessibilityIdentifier("dinnerApply")
                        Button(dinnerText("Save proposal on this device")) { Task { _ = await model.savePreviewAsProposal() } }
                            .disabled(!model.editable || preview.proposal.isIsolatedPreview)
                        Button(dinnerText("Cancel preview"), role: .cancel, action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinnerCancelPreview")
                    }
                } else { Section { Text(dinnerText("No dinner changes are waiting for review.")) } }
                DinnerFeedback(model: model)
            }.listRowBackground(Theme.surface)
        }.workingSurface()
            .navigationTitle(dinnerText(savedMeals.map { $0.count == 1 ? "Dinner" : "Dinners" } ?? "Dinner preview"))
            .toolbar {
                if showsToolbarCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dinnerText("Cancel"), action: cancel)
                            .disabled(model.busy).accessibilityIdentifier("dinner.preview.cancel")
                    }
                }
            }
            .preference(key: DinnerScheduleReceiptVisible.self, value: savedMeals != nil)
            .dinnerAccess(model)
    }
}
func dinnerNoteKind(_ kind: DinnerWeekNote.Kind) -> String {
    switch kind {
    case .away: return dinnerText("Away night")
    case .guests: return dinnerText("Guests")
    case .side: return dinnerText("Side")
    case .carryoverReview: return dinnerText("Carryover to review")
    }
}

struct DinnerScopedPlannerSheet<Content: View>: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var hasManualEdits = false
    let origin: DinnerFeatureModel.ChosenMealsOrigin
    var protectsManualEdits = false
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let saving = pickup.saving || model.store.saving || (protectsManualEdits && model.busy)
        let access = model.chosenMealsAccess(for: origin, saving: saving)
        let allowed = access == .visible
        ZStack {
            NavigationStack {
                content()
                    .toolbar {
                        if !protectsManualEdits || (!hasManualEdits && !model.busy) {
                            ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close"), action: close) }
                        }
                    }
            }
            // Planning temporarily pauses during an authorized write. Keep the
            // saved receipt's navigation alive while covering the private content.
            .opacity(allowed ? 1 : 0).allowsHitTesting(allowed).accessibilityHidden(!allowed)
            if access == .coveredWhileSaving {
                ProgressView(ledgerText("Saving…"))
            } else if access == .close {
                VStack(spacing: 16) {
                    Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
                    Button(ledgerText("Close"), action: close)
                }.padding()
            }
        }
        .onPreferenceChange(DinnerManualEditsVisible.self) { hasManualEdits = $0 }
        .interactiveDismissDisabled(protectsManualEdits && (hasManualEdits || model.busy))
        .onChange(of: access, initial: true) { _, current in
            if current == .close { close() }
        }
    }
}

struct DinnerAllMealsView: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @State private var query = ""
    @Environment(\.locale) private var locale

    private func matches(_ title: String, day: MealDay?) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return true }
        return title.localizedStandardContains(term) ||
            day.map { DinnerWeekDate.label($0, locale: locale).localizedStandardContains(term) || $0.iso8601.contains(term) } == true
    }

    private var currentMeals: Result<DinnerCurrentMeals, Error> { Result { try model.currentMeals(pickup: pickup) } }
    var body: some View {
        List {
            Group {
                Section {
                    Text(currentDinnerText("Chosen dinners show their current meal and date. Original purchases and earlier reusable templates remain preserved."))
                    NavigationLink(dinnerText("Dinner library")) { DinnerLibraryView(model: model) }
                }
                switch currentMeals {
                case .success(let current):
                let cooked = current.cooked.filter { matches($0.name, day: $0.cookedDinner?.day) }
                let meals = current.all.filter { matches($0.title, day: $0.scheduledDay) }
                if cooked.isEmpty, meals.isEmpty {
                    Text(dinnerText(query.isEmpty ? "No dinners on this list yet." : "No matching dinners on this list."))
                }
                ForEach(cooked) { claim in
                    NavigationLink { DinnerCookedPortionsView(model: model, id: claim.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            DinnerCookedPortionsLabel(claim: claim)
                            if let day = claim.cookedDinner?.day { Text(dinnerDay(day)) }
                        }
                    }
                }
                ForEach(meals) { meal in
                    NavigationLink { DinnerOccurrenceView(model: model, occurrenceID: meal.id) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(meal.title).font(.headline)
                            Text(meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"))
                            if meal.isHidden { Text(dinnerText("Hidden dinner")) }
                        }
                    }.accessibilityIdentifier("dinnerOccurrence-\(meal.id)")
                }
                case .failure:
                    Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                        .accessibilityIdentifier("dinner.currentMealsUnavailable")
                }
            }.listRowBackground(Theme.surface)
        }.workingSurface()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: dinnerText("Find by dinner name or date"))
            .navigationTitle(dinnerText("All chosen dinners")).dinnerAccess(model)
    }
}

private struct DinnerTonightPlan: View {
    @ObservedObject var model: DinnerFeatureModel
    let shop: ShoppingLedger
    let open: (TonightSelection) -> Void
    @EnvironmentObject private var pickup: PickupModel

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            if let day = try? MealDay(date: timeline.date, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
               let current = try? model.currentMeals(pickup: pickup) {
                let away = model.state.weekNotes.contains { $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day) }
                let meals = current.on(day).filter { meal in
                    guard !meal.isHidden else { return false }
                    if case .original(let original) = meal { return original.carryover == nil }
                    return true
                }
                let cooked = current.cooked(on: day)
                DinnerTonightHeading(title: away ? dinnerText("Night away") :
                    meals.isEmpty && cooked.isEmpty ? dinnerText("No dinner planned") : nil, detail: shop.title, date: timeline.date) {
                    if !away {
                        ForEach(cooked) { claim in
                            Button { open(.cooked(claim.id)) } label: {
                                DinnerCookedPortionsLabel(claim: claim).foregroundStyle(Theme.ink)
                            }.buttonStyle(.borderless)
                        }
                        ForEach(meals) { meal in
                            Button { open(.planned(meal.id)) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: meal.title).font(.system(.title2, design: .serif, weight: .semibold))
                                        .foregroundStyle(Theme.ink)
                                    Text(dinnerFormat("Servings: %@", meal.servings.description))
                                        .font(.body).foregroundStyle(Theme.secondary)
                                }.frame(minHeight: 44, alignment: .leading)
                            }.buttonStyle(.borderless)
                                .accessibilityIdentifier("dinner.tonight.meal.\(meal.id)")
                        }
                    }
                }
            } else {
                Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
            }
        }.padding(.vertical, 6)
    }
}

private struct DinnerTonightHeading<Meals: View>: View {
    var eyebrow: String = tonightText("Tonight")
    let title: String?
    let detail: String
    var date: Date? = nil
    @ViewBuilder var meals: () -> Meals

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let date {
                Text(date, format: .dateTime.weekday(.wide).month(.wide).day())
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
            }
            Text(verbatim: eyebrow)
                .marketJournalTitle(.largeTitle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let title { Text(title).font(.title3.weight(.semibold)) }
            meals()
            Text(verbatim: detail).font(.body).foregroundStyle(Theme.secondary)
        }
    }
}

struct DinnerPasteRecipeButton: View {
    @ObservedObject var ledger: LedgerModel
    @State private var presented = false
    var body: some View {
        Button { presented = true } label: { WorkingRouteLabel(dinnerText("Paste ingredients and steps"), systemImage: "doc.on.clipboard") }
            .accessibilityIdentifier("dinner.pasteRecipe")
            .sheet(isPresented: $presented) {
                NavigationStack { DinnerPrivateRecipeEditor(ledger: ledger, recipe: nil, pasteEntry: true) }
            }
    }
}

private struct DinnerPrivateRecipeEditor: View {
    @ObservedObject var ledger: LedgerModel
    let recipe: MealTemplate?
    var pasteEntry = false
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    var body: some View {
        TonightRecipeReview(ledger: ledger, source: nil, template: recipe, pasteEntry: pasteEntry, currentIdentity: {
            guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
                  child?.presented != true, household.projection?.grantId == nil else { return nil }
            return CapturePrivateIdentity.current(access: access, household: household)
        })
    }
}
