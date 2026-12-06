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

struct DinnerFeedback: View {
    @ObservedObject var model: DinnerFeatureModel
    @AccessibilityFocusState private var errorFocused: Bool
    var body: some View {
        if let error = model.error { Section { Text(error).foregroundStyle(Theme.error).accessibilityIdentifier("dinnerError").accessibilityFocused($errorFocused)
            .onAppear { errorFocused = true }.onChange(of: error) { _, _ in errorFocused = true } } }
        if let notice = model.notice { Section { Text(notice).accessibilityIdentifier("dinnerNotice") } }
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
