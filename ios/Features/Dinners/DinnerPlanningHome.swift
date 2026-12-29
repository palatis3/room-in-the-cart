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
        // Defer both construction and subscriptions to the StateObject lifetime.
        _model = StateObject(wrappedValue: {
            let model = DinnerFeatureModel(store: ledger, access: access, phase: phase, ideaCatalog: ideaCatalog,
                basketPrepAccess: basketPrepAccess, milestoneAccess: milestoneAccess)
            model.observe(ledger.objectWillChange)
            if let runtimeChanges { model.observeRuntime(runtimeChanges) }
            return model
        }())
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
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.dinnerHousehold) private var household
    var needsPantrySetup = false
    var pickupOpening: DinnerPickupOpeningState = .ready
    let startPickup: () -> Void
    @ViewBuilder let saveStatus: () -> SaveStatus
    @State private var weekStart = Date()
    @State private var showWeekGrid = false
    @State private var tonightSelection: DinnerHomeRoute?
    @State private var browsingIdeas = false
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
            case tonight(quick: Bool)
            case firstDinner(DinnerFeatureModel.ChosenMealsOrigin, MealDay?)
            case proposals(DinnerFeatureModel.ChosenMealsOrigin)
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
    private enum Anchor: Hashable { case tonight, week, recipes, planning, costs, earlier }
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    private var firstPlanShopID: UUID? {
        guard case let .firstDinner(origin, nil) = plannerSheet?.destination else { return nil }
        return origin.shopID
    }

    // The list is already selected while its sheet dismisses. Don't expose a
    // second “Plan a dinner” button between dismissal and the editor appearing.
    private var presentingFirstDinner: Bool {
        (firstDinner != nil && !listSheetClosed) || firstPlanShopID != nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            dinnerList
                .onChange(of: firstPlanShopID) { previous, next in
                    guard let previous, next == nil, model.shop?.id == previous, model.accessAvailable else { return }
                    proxy.scrollTo(Anchor.tonight, anchor: .top)
                }
                .onChange(of: model.shop?.id) { _, id in
                    guard id != nil, model.accessAvailable else { return }
                    proxy.scrollTo(Anchor.tonight, anchor: .top)
                }
                .toolbar {
                    if model.shop != nil, model.store.ready, pickupOpening == .ready, model.accessAvailable {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                jump(tonightText("Tonight"), "moon.stars", .tonight, proxy)
                                jump(dinnerText("This week"), "calendar", .week, proxy)
                                jump(dinnerText("Recipes"), "books.vertical", .recipes, proxy)
                                jump(dinnerText("Dinner tools"), "fork.knife", .planning, proxy)
                                if model.budgetVisible {
                                    jump(dinnerText("Grocery costs"), "basket", .costs, proxy)
                                }
                                jump(dinnerText("Earlier plans"), "clock", .earlier, proxy)
                            } label: {
                                Label(dinnerText("Jump to a dinner section"), systemImage: "list.bullet")
                                    .frame(minWidth: 44, minHeight: 44)
                            }.accessibilityIdentifier("dinner.sections")
                        }
                    }
                }
        }
    }

    private func jump(_ title: String, _ symbol: String, _ anchor: Anchor, _ proxy: ScrollViewProxy) -> some View {
        Button {
            withAnimation(reducedMotion ? nil : .easeInOut(duration: 0.24)) {
                proxy.scrollTo(anchor, anchor: .top)
            }
        } label: { Label(title, systemImage: symbol) }
    }

    private var dinnerList: some View {
        TimelineView(.everyMinute) { timeline in
            dinnerList(at: timeline.date)
        }
    }

    private func dinnerList(at date: Date) -> some View {
        JournalList(sectionSpacing: 16) {
            Group {
                if !model.store.ready {
                    ProgressView()
                } else if pickupOpening == .opening {
                    DinnerPickupOpeningStatus(state: pickupOpening)
                } else if model.shop == nil {
                    beforeFirstList
                } else if pickupOpening != .ready {
                    DinnerPickupOpeningStatus(state: pickupOpening)
                } else if !model.accessAvailable {
                    Section { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
                } else if let shop = model.shop {
                    // Read the same shop-local day and meal state for both sections.
                    let nights = model.chosenMealsOrigin == nil ? nil :
                        DinnerHomeNight.schedule(at: date, shop: shop, model: model, pickup: pickup)
                    DinnerHomeTonight(model: model, shop: shop, open: openDinner, night: nights?.first)
                        .id(Anchor.tonight)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Theme.surface)
                        .listRowSeparator(.hidden)
                    PackedMealsLink(model: model)
                    if model.preview != nil {
                        Section {
                            DinnerDecisionButton(model: model, title: dinnerText("Return to dinner preview"),
                                identifier: "dinnerPending", preservePending: false, systemImage: "list.bullet.clipboard") {
                                DinnerPreviewView(model: model)
                            }
                        }
                    }
                    if !model.savedProposals.isEmpty {
                        Button {
                            if let origin = model.chosenMealsOrigin { plannerSheet = PlannerSheet(destination: .proposals(origin)) }
                        } label: {
                            WorkingRouteLabel(dinnerText("Saved dinner proposals"), systemImage: "doc.text")
                        }.accessibilityIdentifier("dinner.savedProposals")
                    }
                    pantryIdeas
                    Section {
                        DinnerUpcomingNights(model: model, shop: shop, open: openDinner, nights: nights)
                        if model.budgetVisible, model.localIdeaWorkspaceID != nil, model.basketPrepAccess() {
                            if model.phaseProvider(shop.id) == .draft,
                               pickup.journeys.first(where: { $0.id == shop.id })?.closedAt == nil,
                               model.paid || model.workspace.dinnerFavorites.count >= 2 {
                                WeekComparisonLink(model: model, shop: shop, start: weekStart)
                            } else if !model.paid { costExample }
                        }
                    } header: {
                        weekEntry(shop)
                    }.id(Anchor.week)
                    recipeTools.id(Anchor.recipes)
                    if let household {
                        Section { HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.planTogether") }
                    }
                    planningTools.id(Anchor.planning)
                    if model.budgetVisible {
                        Section {
                            if model.basketPrepAccess(), model.localIdeaWorkspaceID != nil, model.phaseProvider(shop.id) == .draft {
                                DinnerDecisionButton(model: model, title: dinnerPlanText("Three dinners, one basket"), identifier: "dinner.threeNightBasket", systemImage: "basket",
                                    detail: dinnerText(model.paid ? "Pick open nights and review one grocery list." : "Plan one dinner or try a two-dinner example.")) {
                                    ThreeDinnerBasketView(model: model, shop: shop)
                                }
                            }
                            DinnerDecisionButton(model: model, title: dinnerText("Price a dinner plan or compare pairings"), identifier: "dinnerPairings", systemImage: "chart.bar",
                                detail: dinnerText("Compare whole packs with the portions you’ll use.")) {
                                DinnerScenarioEditor(model: model, shop: shop)
                            }
                            if let library = privateRecipeLibrary, let household {
                                BakeryBatchLink(ledger: library, household: household)
                            }
                            NavigationLink { DinnerQuotesView(model: model) } label: {
                                WorkingRouteLabel(dinnerText("Compare two store trips"), systemImage: "cart")
                            }
                            if model.paid, model.localIdeaWorkspaceID != nil {
                                NavigationLink { WeeklyCostReviewView(model: model) } label: {
                                    WorkingRouteLabel(dinnerText("Weekly costs and outcomes"), systemImage: "calendar")
                                }
                            }
                        } header: { DinnerSectionTitle(dinnerText("Grocery costs"), symbol: "basket") }
                        .disabled(!model.editable).id(Anchor.costs)
                    }
                    if model.basketPrepAccess(), model.localIdeaWorkspaceID != nil {
                        DinnerPrepAgenda(model: model)
                    }
                    Section {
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
                    } header: { DinnerSectionTitle(dinnerText("Earlier plans"), symbol: "clock") }
                    .disabled(!model.editable).id(Anchor.earlier)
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
        }
        .navigationTitle(dinnerText("Dinners"))
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .allowsHitTesting(!presentingFirstDinner)
        .accessibilityHidden(presentingFirstDinner)
        .overlay {
            if presentingFirstDinner {
                Theme.canvas.overlay { ProgressView(dinnerText("Plan a dinner")) }
            }
        }
        .navigationDestination(isPresented: $browsingIdeas) {
            TonightEntry(pantryDiscovery: true)
        }
        .navigationDestination(item: $tonightSelection) { selection in
            if case .week = selection.action, selection.origin.shopID != model.shop?.id {
                // Let the existing week show its list-changed explanation and native Back.
                dinnerDestination(selection)
            } else if model.chosenMealsAccess(for: selection.origin, saving: model.store.saving || model.busy) != .close {
                dinnerDestination(selection)
            } else {
                Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
            }
        }
        .onChange(of: model.shop?.id) { _, _ in
            if tonightSelection?.isWeek != true { tonightSelection = nil }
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
            case .tonight(let quick):
                NavigationStack {
                    TonightEntry(pantryDiscovery: true, quickDinner: quick).toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ledgerText("Close")) { plannerSheet = nil }
                        }
                    }
                }
            case .firstDinner(let origin, let day):
                DinnerScopedPlannerSheet(model: model, origin: origin, protectsManualEdits: true,
                                         close: { plannerSheet = nil }) {
                    DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true, initialDay: day,
                                         reviewPresentation: .inPlace, focusNameOnOpen: day == nil)
                }
                .presentationDetents([.large])
            case .proposals(let origin):
                DinnerScopedPlannerSheet(model: model, origin: origin, close: { plannerSheet = nil }) {
                    DinnerSavedProposalsView(model: model)
                }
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
                NavigationStack {
                    DinnerPrivateRecipeEditor(ledger: library, recipe: editor.recipe, pasteEntry: editor.pasteEntry,
                        canCookSaved: { model.store === library && model.basketPrepAccess() })
                }
                .presentationDetents([.large])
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
        plannerSheet = PlannerSheet(destination: .firstDinner(origin, nil))
    }

    @ViewBuilder private var firstDinnerButton: some View {
        if let workspace = privateRecipeLibrary?.sourceWorkspaceID, let owner = privateOwner {
            Button {
                firstDinner = nil
                listSheetClosed = false
                firstList = DinnerFirstListOrigin(workspace: workspace, owner: owner, accessGeneration: workspaceAccess.generation)
            } label: {
                DinnerShortcut(title: dinnerText("Plan a dinner"), hint: dinnerText("Choose a night"),
                    symbol: "calendar.badge.plus", tint: DinnerTint.sage)
            }
            .buttonStyle(DinnerPress()).disabled(!model.editable)
            .accessibilityLabel(dinnerText("Plan a dinner"))
            .accessibilityHint(dinnerText("Choose a shopping list, then add your dinner."))
            .accessibilityIdentifier("dinner.firstPlan")
        }
    }

    @ViewBuilder private var beforeFirstList: some View {
        if let library = privateRecipeLibrary, let first = library.workspace.favoriteTemplates.first {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    DinnerBanner(first.title, detail: tonightText("Favorite dinner"), pose: .book)
                    Button(dinnerText("Plan this dinner")) { handoff = first }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.planSaved")
                        .padding(.horizontal, 12).padding(.bottom, 12)
                }
                .listRowInsets(EdgeInsets())
            }
            pantryIdeas
            Section(dinnerText("My recipes")) {
                reusableCookLink(library, recipe: first)
                recipeEditorButton(recipe: first, featured: true)
                ForEach(library.workspace.favoriteTemplates.dropFirst()) { recipe in
                    savedRecipeActions(library, recipe: recipe)
                }
                ForEach(library.workspace.mealTemplates.dropFirst(library.workspace.favoriteTemplates.count)) { recipe in
                    recipeEditorButton(recipe: recipe)
                }
                recipeSourceButton(library)
                bookmarks
            }
            Section { firstDinnerButton.listRowInsets(EdgeInsets()) }
        } else {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            DinnerDayMark(title: tonightText("Tonight"))
                            Spacer()
                            emptyStatus.fixedSize().padding(.trailing, 6)
                        }
                        emptyStatus
                    }
                    if let liveLedger, liveLedger.ready, model.store === liveLedger {
                        tonightLink
                        if pickup.pantryIsActive { quickDinnerButton }
                    }
                    let layout = typeSize >= .xxLarge
                        ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        firstDinnerButton
                        if let library = privateRecipeLibrary {
                            recipeSourceButton(library, shortcut: true)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Theme.canvas)
                .listRowSeparator(.hidden)
            }
            Section { bookmarks }
        }
        Section {
            startPickupButton
            if let library = privateRecipeLibrary, let household {
                BakeryBatchLink(ledger: library, household: household)
            }
            if privateRecipeLibrary != nil, model.workspace.shops.isEmpty { costExample }
            if let household { HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.planTogether") }
            if let liveLedger, liveLedger.ready, model.store === liveLedger {
                RecordsRecoveryLink(accessibilityID: "dinner.recipeFiles", dinnerModel: model)
            }
        } header: { DinnerSectionTitle(dinnerText("Dinner tools"), symbol: "fork.knife") }
    }

    private var emptyStatus: some View {
        Text(dinnerText(model.workspace.shops.isEmpty ? "No dinner planned" : "No pickup selected"))
            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func openDinner(_ selection: DinnerHomeRoute) {
        guard model.chosenMealsAccess(for: selection.origin, saving: false) == .visible else { return }
        switch selection.action {
        case .add(let day):
            guard model.editable, model.preview == nil, let shop = model.shop, model.phaseProvider(shop.id) == .draft,
                  let visible = DinnerHomeNight.schedule(at: .now, shop: shop, model: model, pickup: pickup),
                  visible.dropFirst().contains(where: { $0.day == day && $0.action(canPlan: true) == .add(day) })
            else { return }
            plannerSheet = PlannerSheet(destination: .firstDinner(selection.origin, day))
        case .manual:
            guard model.editable, model.preview == nil else { return }
            tonightSelection = selection
        case .week(let start):
            if let date = start?.date { weekStart = date }
            tonightSelection = selection
        case .planned, .cooked:
            tonightSelection = selection
        }
    }

    @ViewBuilder private func dinnerDestination(_ route: DinnerHomeRoute) -> some View {
        switch route.action {
        case .planned(let id): DinnerOccurrenceView(model: model, occurrenceID: id)
        case .cooked(let id): DinnerCookedPortionsView(model: model, id: id)
        case .manual: DinnerTemplateEditor(model: model, purpose: .manual)
        case .week:
            DinnerWeekView(model: model, shopID: route.origin.shopID, weekStart: $weekStart,
                           showWeekGrid: $showWeekGrid, saveStatus: saveStatus)
        case .add: EmptyView() // Dated entries use the protected editor presentation.
        }
    }

    private func weekEntry(_ shop: ShoppingLedger) -> some View {
        let origin = model.chosenMealsOrigin
        return Button {
            if let origin, model.shop?.id == shop.id {
                openDinner(DinnerHomeRoute(origin: origin, action: .week(nil)))
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(dinnerText("This week")).marketJournalTitle(.title3).foregroundStyle(Theme.ink).fixedSize()
                    Spacer()
                    HStack(spacing: 5) {
                        Text(dinnerText("View week"))
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }.font(.subheadline.bold()).fixedSize()
                }
                HStack(spacing: 6) {
                    Text(dinnerText("View the week")).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").accessibilityHidden(true)
                }
            }
            .foregroundStyle(Theme.action)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .textCase(nil).buttonStyle(.plain)
        .accessibilityLabel(dinnerText("This week"))
        .accessibilityIdentifier("dinnerWeekEntry")
        .listRowInsets(EdgeInsets())
    }

    private var libraryLabel: some View {
        WorkingRouteLabel(dinnerText("My recipes"), detail: dinnerText("Open your dinner library to plan, cook or edit."), systemImage: "books.vertical")
    }

    private var earlierLabel: some View {
        WorkingRouteLabel(dinnerText("All chosen dinners, including earlier dates"), systemImage: "clock")
    }

    private var planningTools: some View {
        Section {
            DinnerDecisionButton(model: model, title: dinnerText("Choose dinners from last week"), identifier: "dinner.repeatWeek", systemImage: "calendar.badge.clock",
                                 detail: dinnerText(model.paid ? "Review dinners and past staples separately." : "Pick meals to repeat and review their groceries.")) {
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
                WorkingRouteLabel(dinnerText("Review a dinner idea"), detail: dinnerText("Adapt a starting recipe before you save it."), systemImage: "fork.knife")
            }
            .accessibilityLabel(dinnerText("Review a dinner idea"))
            .accessibilityHint(dinnerText("Adapt a starting recipe before you save it."))
            NavigationLink { DinnerReservationView(model: model) } label: {
                WorkingRouteLabel(dinnerText("Protect a lunch or side"), detail: dinnerText("Keep these groceries separate from dinner changes."), systemImage: "takeoutbag.and.cup.and.straw")
            }
            .accessibilityLabel(dinnerText("Protect a lunch or side"))
            .accessibilityHint(dinnerText("Keep these groceries separate from dinner changes."))
        } header: { DinnerSectionTitle(dinnerText("Dinner tools"), symbol: "fork.knife") }
        .disabled(!model.editable)
    }

    private var rotationsLabel: some View {
        WorkingRouteLabel(dinnerText("Dinner rotations"), detail: dinnerText(model.paid
                          ? "Set up a repeating menu or plan two cooking sessions."
                          : "Save a named set of dinners with a Household planning seat."),
                          systemImage: "arrow.triangle.2.circlepath")
    }

    private var recipeTools: some View {
        Section {
            if #available(iOS 18, *) {
                NavigationLink { DinnerLibraryView(model: model) } label: { libraryLabel }
                    .accessibilityIdentifier("dinnerLibrary")
            } else {
                Button {
                    if let origin = model.chosenMealsOrigin { plannerSheet = PlannerSheet(destination: .library(origin)) }
                } label: { libraryLabel }.accessibilityIdentifier("dinnerLibrary")
            }
            bookmarks
            if let library = privateRecipeLibrary {
                ForEach(library.workspace.favoriteTemplates) { recipe in
                    savedRecipeActions(library, recipe: recipe)
                }
                recipeSourceButton(library).disabled(!model.editable)
            }
            NavigationLink { RecipeCaptureEntry(model: model) } label: {
                WorkingRouteLabel(captureText("Review a recipe from text or photo"), systemImage: "doc.viewfinder")
            }.disabled(!model.editable).accessibilityIdentifier("dinner.scanRecipe")
        } header: { DinnerSectionTitle(dinnerText("Recipes"), symbol: "books.vertical") }
    }

    @ViewBuilder private func savedRecipeActions(_ library: LedgerModel, recipe: MealTemplate) -> some View {
        Button { handoff = recipe } label: {
            WorkingRouteLabel(recipe.title, detail: dinnerText("Plan a saved dinner"), systemImage: "calendar.badge.plus")
        }.accessibilityIdentifier("dinner.planSaved")
        reusableCookLink(library, recipe: recipe)
        recipeEditorButton(recipe: recipe, featured: true)
    }

    private func reusableCookLink(_ ledger: LedgerModel, recipe: MealTemplate) -> some View {
        NavigationLink {
            ReusableDinnerCookingEntry(ledger: ledger, recipe: recipe) {
                model.store === ledger && model.basketPrepAccess() && ledger.workspace.favoriteTemplates.contains(recipe)
            }
        } label: {
            WorkingRouteLabel(recordsText("Cook this recipe"), systemImage: "frying.pan")
        }.accessibilityIdentifier("cooking.openReusableDinner")
    }

    private func recipeEditorButton(recipe: MealTemplate, featured: Bool = false) -> some View {
        Button { editingRecipe = RecipeEditor(recipe: recipe) } label: {
            if featured {
                Label(dinnerText("Edit saved recipe"), systemImage: "pencil")
                    .accessibilityLabel(dinnerFormat("Edit saved recipe, %@", recipe.title))
            } else {
                Text(verbatim: recipe.title).font(Theme.editorialFont(.title3))
            }
        }.accessibilityIdentifier("dinner.savedRecipe." + recipe.id.uuidString)
    }

    private func recipeSourceButton(_ ledger: LedgerModel, shortcut: Bool = false) -> some View {
        let title = ledger.workspace.dinnerFavorites.isEmpty ? dinnerText("Save a recipe") :
            favoriteText(ledger.workspace.hasRoomForFavorite ? "Add another favorite" : "Switch a favorite")
        return Button { choosingRecipeSource = true } label: {
            if shortcut {
                DinnerShortcut(title: title, hint: dinnerText("Write or paste"), symbol: "book.pages", tint: DinnerTint.honey)
            } else {
                WorkingRouteLabel(title, detail: dinnerText("Write it or paste ingredients and steps."), systemImage: "square.and.pencil")
            }
        }
            .buttonStyle(DinnerPress())
            .accessibilityLabel(title)
            .accessibilityHint(dinnerText("Write it or paste ingredients and steps."))
            .accessibilityIdentifier("dinner.saveFirstRecipe")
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

    private var costExample: some View {
        NavigationLink {
            MembershipDinnerSampleView(household: household)
        } label: {
            WorkingRouteLabel(dinnerText("Compare dinner costs"),
                              detail: dinnerText("Try tacos or soup with sample prices. Your list won’t change."), systemImage: "basket")
        }
        .accessibilityIdentifier("dinner.costExample")
    }

    private var startPickupButton: some View {
        Button(action: startPickup) {
            WorkingRouteLabel(dinnerText("Create shopping list"), detail: dinnerText("Start a list now and choose dinners later."), systemImage: "cart.badge.plus")
        }
        .accessibilityIdentifier("dinnerStartPickup")
    }

    @ViewBuilder private var pantryIdeas: some View {
        if let liveLedger, liveLedger.ready, model.store === liveLedger {
            Section {
                tonightLink.listRowInsets(EdgeInsets())
                if pickup.pantryIsActive { quickDinnerButton }
            }
        }
    }

    @ViewBuilder private var bookmarks: some View {
        if let liveLedger, liveLedger.ready, model.store === liveLedger {
            SavedCatalogRecipesLink()
        }
    }

    private var quickDinnerButton: some View {
        // Refreshing pantry stock temporarily hides the live dinner rows.
        // Present from the same stable sheet owner as the other planner routes.
        Button { plannerSheet = PlannerSheet(destination: .tonight(quick: true)) } label: { QuickDinnerLabel() }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("tonight.quickDinner")
    }

    private var tonightLink: some View {
        Group {
            if #available(iOS 18, *) {
                Button { browsingIdeas = true } label: { tonightLabel }
            } else {
                // Pushing from this observed list can stall during layout on iOS 17.
                Button { plannerSheet = PlannerSheet(destination: .tonight(quick: false)) } label: { tonightLabel }
            }
        }
        .buttonStyle(DinnerPress())
        .accessibilityLabel(pantryText("What can I make?"))
        .accessibilityInputLabels([Text(pantryText("What can I make?")), Text(dinnerText("Find dinner ideas"))])
        .accessibilityHint(discoveryHint)
        .accessibilityIdentifier("dinner.tonight")
    }

    private var discoveryHint: String {
        dinnerText(needsPantrySetup ? "Browse recipes before setting up My Pantry." : "See what you have and what’s missing.")
    }

    private var tonightLabel: some View {
        let firstVisit = model.shop == nil && privateRecipeLibrary?.workspace.mealTemplates.isEmpty != false
        return HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 7) {
                Text(pantryText("What can I make?"))
                    .font(Theme.editorialFont(firstVisit ? .title : .title2))
                    .foregroundStyle(Theme.ink)
                Text(discoveryHint).font(.subheadline).foregroundStyle(Theme.ink)
                if firstVisit {
                    HStack(spacing: 8) {
                        Text(dinnerText("Find dinner ideas"))
                        Image(systemName: "arrow.forward").accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .foregroundStyle(Theme.onAction).background(Theme.action, in: Capsule())
                    .padding(.top, 4)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                DinnerPear(.cook, size: firstVisit ? (typeSize >= .xxLarge ? 82 : 112) : 70)
            }
            if !firstVisit {
                Image(systemName: "chevron.forward").foregroundStyle(Theme.action).accessibilityHidden(true)
            }
        }
        .multilineTextAlignment(.leading)
        .dinnerPaper(DinnerTint.lavender)
        .contentShape(Rectangle())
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
                LedgerNewShopView(model: ledger, namingShoppingList: true, dinnerPlanning: true,
                                  authorize: canChooseList, onShopSelected: continueWithList)
            } else {
                WorkingForm {
                    Section {
                        ForEach(ledger.workspace.shops) { shop in
                            Button(dinnerDestinationLabel(shop, in: ledger.workspace)) {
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

struct DinnerSavedProposalsView: View {
    @ObservedObject var model: DinnerFeatureModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            JournalList {
                DinnerBanner(dinnerText("Saved dinner proposals"), detail: dinnerText("Read-only copies you saved for this grocery list."), pose: .book).listRowInsets(EdgeInsets())
                ForEach(model.savedProposals) { proposal in
                    Section {
                        let lines = Self.lines(for: proposal, shop: model.shop)
                        ForEach(lines.indices, id: \.self) { index in Text(verbatim: lines[index]) }
                    } header: {
                        Text(proposal.createdAt, format: .dateTime.year().month().day().hour().minute())
                    }
                }
            }
        }
        .navigationTitle(dinnerText("Saved dinner proposals"))
        .dinnerAccess(model, keepsOrigin: true)
    }

    // These are the saved author's choices. Never reconstruct a live, applicable preview.
    static func lines(for proposal: DinnerProposal, shop: ShoppingLedger?) -> [String] {
        func mealName(_ id: UUID) -> String {
            shop?.mealOccurrences.first { $0.id == id }?.title ?? dinnerText("Dinner")
        }
        var lines: [String] = []
        for change in proposal.changes {
            switch change {
            case .choose(let meal):
                lines += [meal.template.title, meal.day.map(ledgerMealDay) ?? dinnerText("Unscheduled"),
                          dinnerFormat("Servings: %@", (meal.plannedServings ?? meal.template.servings).description)]
                let omitted = Set(meal.omittedIngredientIDs ?? [])
                for ingredient in meal.template.ingredients where !omitted.contains(ingredient.id) {
                    let amount = ingredient.checkedWithoutAmount == true ? dinnerText("No amount specified") : dinnerQuantity(ingredient.quantity)
                    lines.append([ingredient.name, amount].joined(separator: " · "))
                }
            case .move(let id, let day):
                lines += [mealName(id), day.map(ledgerMealDay) ?? dinnerText("Unscheduled")]
            case .adjust(let edit):
                lines += [mealName(edit.occurrenceID), dinnerFormat("Servings: %@", edit.servings.description)]
                if let day = edit.scheduledDay { lines.append(ledgerMealDay(day)) }
                for amount in edit.quantities {
                    if let item = shop?.contributions.first(where: { $0.id == amount.contributionID }) {
                        lines.append([item.productName, dinnerQuantity(amount.quantity)].joined(separator: " · "))
                    }
                }
            case .remove(let id):
                lines.append([ledgerText("Remove dinner"), mealName(id)].joined(separator: " · "))
            case .reserve(let need):
                lines += [ledgerFormat("Protected: %@", need.purpose), need.name, dinnerQuantity(need.quantity)]
                if let day = need.day { lines.append(ledgerMealDay(day)) }
            case .adoptBasis(let basis):
                lines.append([ledgerText("Proposed pickup details"), basis.mode.ledgerLabel, basis.branch].joined(separator: " · "))
            }
        }
        for staple in proposal.repeatWeek?.staples ?? [] {
            let choice: String
            switch staple.choice {
            case .skip: choice = dinnerText("Skipped")
            case .alreadyHandled: choice = dinnerText("Already handled")
            case .needed: choice = dinnerQuantity(staple.quantity)
            }
            lines.append([staple.review.line.name, choice].joined(separator: " · "))
        }
        return lines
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
        JournalList {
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
                            Text(verbatim: meal.title).marketJournalTitle(.title3)
                            Label(meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"), systemImage: "calendar").font(.subheadline).foregroundStyle(Theme.secondary)
                            if meal.isHidden { Text(dinnerText("Hidden dinner")) }
                        }
                    }.accessibilityIdentifier("dinnerOccurrence-\(meal.id)")
                }
                case .failure:
                    Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                        .accessibilityIdentifier("dinner.currentMealsUnavailable")
                }
            }.listRowBackground(Theme.surface)
        }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: dinnerText("Find by dinner name or date"))
            .navigationTitle(dinnerText("All chosen dinners")).dinnerAccess(model)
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
    var canCookSaved: (() -> Bool)? = nil
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    var body: some View {
        TonightRecipeReview(ledger: ledger, source: nil, template: recipe, pasteEntry: pasteEntry, currentIdentity: {
            guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
                  child?.presented != true, household.projection?.grantId == nil else { return nil }
            return CapturePrivateIdentity.current(access: access, household: household)
        }, canCookSaved: canCookSaved)
    }
}
