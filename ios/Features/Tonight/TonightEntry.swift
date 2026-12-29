import SwiftUI
import CoreDomain
import RecordArchive
import DeviceSurfaces

extension MealIngredient {
    var reviewedAmountLabel: String {
        if checkedWithoutAmount == true { return tonightText("Checked by hand · unmeasured") }
        if let reviewedGroceryCountLabel { return reviewedGroceryCountLabel }
        if let quantity, quantity.unit == .cup, quantity.amount > .zero, quantity.amount < .one {
            return cookingQuantity(quantity)
        }
        return ledgerQuantity(quantity)
    }
}

func tonightText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Tonight") }

/// Both tabs enter the same private workspace. No selected pickup is required.
struct TonightEntry: View {
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @StateObject private var model: TonightMealModel

    let pantryDiscovery: Bool
    let quickDinner: Bool
    let showDiscoveryLink: Bool
    let savedCatalogRecipe: MealTemplate?
    @State private var discoveryRecipeID: UUID?
    @State private var checkingQuickDinner = false
    private enum DiscoveryCollection { case pantry, cookbook }
    @State private var discoveryCollection = DiscoveryCollection.pantry
    private struct RecountRoute: Identifiable {
        let id = UUID()
        let scope: Scope
        let lot: InventoryLot
        let ingredient: MealIngredient
        let covered: [MealIngredient]
        let model: PantryModel
        let links: TonightMealModel.RecountLinks?
        let returnToRecipe: Bool
    }
    @State private var recountRoute: RecountRoute?
    @State private var savedRecount: (RecountRoute, Int64)?
    @State private var returnToIdea: UUID?
    @State private var showAllIdeas = false
    @State private var ideaQuery = ""
    @State private var ideaFilter: TonightMealModel.IdeaFilter = .all
    private static let initialIdeaCount = 4
    @AccessibilityFocusState private var focusedIdea: UUID?
    @State private var loadedScope: Scope?
    @State private var discoveryRead: DiscoveryRead?
    @State private var refreshQueued = false
    @State private var readInterrupted = false

    init(batch: TonightMealModel.Batch? = nil, pantryDiscovery: Bool = false, showDiscoveryLink: Bool = true,
         savedCatalogRecipe: MealTemplate? = nil, quickDinner: Bool = false) {
        self.quickDinner = quickDinner
        self.pantryDiscovery = pantryDiscovery || quickDinner
        self.showDiscoveryLink = showDiscoveryLink
        self.savedCatalogRecipe = savedCatalogRecipe
        _model = StateObject(wrappedValue: TonightMealModel(batch: batch))
    }
    @State private var suggestedSecond: PantryMealMatcher.Review?
    private enum ChoiceSection: Hashable { case destination, review, saved }
    private enum RecipeSection { case matches, needsReview }
    private struct OpenRecipe {
        let id: UUID
        let section: RecipeSection
        let index: Int
    }
    private struct IngredientAnchor: Hashable {
        let recipe: UUID
        let ingredient: UUID
    }
    @State private var openRecipe: OpenRecipe?
    @State private var requestedIngredient: IngredientAnchor?
    @AccessibilityFocusState private var focusedIngredient: IngredientAnchor?
    private struct GroceryRoute: Identifiable {
        let recipe: MealTemplate
        let ingredient: UUID
        let scope: Scope
        var discoveryMatch: PantryMealMatcher.Review?
        var basis: LedgerCanonicalPackStockEvidence.Basis?
        var confirmedAbsent = Set<UUID>()
        var id: UUID { ingredient }
    }
    @State private var groceryRoute: GroceryRoute?
    @State private var groceryReturn: GroceryRoute?
    @State private var requestedSection: ChoiceSection?
    @AccessibilityFocusState private var focusedSection: ChoiceSection?
    @State private var choosing: MealTemplate?
    @State private var sourceToReview: TonightMealModel.Source?
    private enum RecipeEntry: String, Identifiable {
        case type, paste, example
        var id: Self { self }
    }
    @State private var recipeEntry: RecipeEntry?
    @State private var recipeToMatch: MealTemplate?
    @State private var recipeToReview: MealTemplate?
    private struct FoodRoute: Identifiable {
        let food: TonightMealModel.Food
        let scope: Scope
        let input: TonightMealModel.Input
        var id: UUID { food.id }
    }
    @State private var foodToReview: FoodRoute?
    @State private var destination: UUID?
    @State private var newTitle = ""
    @State private var newShopCurrency: Currency = .groceryDefault()
    @State private var query = ""
    @State private var pinnedOnly = false
    @State private var plannedDate = Date()
    @State private var includeMatchedProducts = true
    @State private var linkedReceipt: (shop: UUID, meal: UUID, owner: UUID, hasProducts: Bool)?
    @State private var preview: TonightPlanChoice.Review?
    @State private var message: String?
    @State private var appliedRecipeID: UUID?
    @State private var applying = false
    @State private var localProductGeneration: UUID?
    @ObservedObject private var productMemoryStore = PantryDigestStore.shared.recipeProductMemory
    @ObservedObject private var packMemory = PantryDigestStore.shared.packMemory
    @ObservedObject private var home = AdultHomeSummaryStore.shared
    private var homeAccess: PantryDigestAccess? {
        guard !pantryDiscovery, model.batch == nil, scope != nil, let child else { return nil }
        return .current(pickup: pickup, access: access, household: household, child: child)
    }
    private func refreshHome() {
        guard model.batch == nil, let current = homeAccess, let ledgerID = ledger.sourceWorkspaceID,
              (try? home.refreshPlannedTonight(access: current, ledger: ledger, pickup: pickup)) == false else { return }
        home.refreshTonight(model, access: current, ledgerID: ledgerID) {
            try TonightHomeBasis.current(ledger: ledger, pickup: pickup)
        }
    }
    struct Scope: Equatable {
        let adult: CapturePrivateIdentity
        let inventory: UUID
        let ledger: UUID
        let generation: UUID
        var accessGeneration: UUID?
        var householdGeneration: UUID?

        var tasteScope: TonightProductMemory.Scope {
            .init(ledger: ledger, pantry: inventory, owner: adult.mealFeedbackOwner)
        }
    }
    struct DiscoveryRead: Equatable {
        let scope: Scope
        let basis: LedgerCanonicalPackStockEvidence.Basis

        func isCurrent(scope: Scope?, basis: LedgerCanonicalPackStockEvidence.Basis?) -> Bool {
            self.scope == scope && self.basis == basis
        }

        /// The recipe library can suspend after the pantry snapshot is taken. Coalesce intervening
        /// stock updates by rereading the latest basis before displaying the result.
        @MainActor static func readLatest(scope: Scope, authorize: () -> Bool,
                                          currentBasis: () -> LedgerCanonicalPackStockEvidence.Basis?,
                                          read: () async -> LedgerCanonicalPackStockEvidence.Basis?) async -> Self? {
            while authorize() {
                guard let loaded = await read(), authorize(), let latest = currentBasis() else { return nil }
                if loaded == latest { return Self(scope: scope, basis: loaded) }
            }
            return nil
        }
    }

    private var currentDiscoveryRead: Bool { discoveryIsCurrent() }

    private func discoveryIsCurrent(committing key: String? = nil) -> Bool {
        // The ledger reauthorizes *after* it reserves its own pending write.
        // Only that exact review may validate through the reservation.
        guard !ledger.hasPendingSave || (key != nil && key == ledger.pendingSaveKey),
              let discoveryRead, model.input?.basis == discoveryRead.basis, !model.failed,
              model.input?.workspace == ledger.workspace, !pickup.hasPendingSave else { return false }
        return discoveryRead.isCurrent(scope: scope, basis: currentPantryBasis)
    }

    private var currentAdult: CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
              UIApplication.shared.applicationState == .active,
              !household.guardianChildOnly, child?.presented != true, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }
    private var scope: Scope? {
        guard let adult = currentAdult,
              let inventory = pickup.sourceWorkspaceID, let ledgerID = ledger.sourceWorkspaceID,
              pickup.pantryRouteAvailable else { return nil }
        return Scope(adult: adult, inventory: inventory, ledger: ledgerID, generation: pickup.privatePantryGeneration,
                     accessGeneration: access.generation, householdGeneration: household.generation)
    }
    private var recipeAuthor: CapturePrivateIdentity? {
        guard ledger.ready, ledger.sourceWorkspaceID != nil, !ledger.hasPendingLedgerDeletion else { return nil }
        return currentAdult
    }

    private var canLoadRecipes: Bool {
        scope != nil && pickup.pantryIsActive && ledger.ready && !ledger.saving && !ledger.hasPendingSave
    }

    var body: some View {
        pantryUpdates
            .sheet(item: $groceryRoute, onDismiss: returnFromGroceries) { route in
                if let match = route.discoveryMatch, let basis = route.basis, scope == route.scope {
                    NavigationStack {
                        SavedDinnerHandoffView(recipe: route.recipe, selectingGroceries: true, initialIngredientID: route.ingredient,
                            shortfall: .init(match: match, basis: basis, generation: route.scope.generation, confirmedAbsent: route.confirmedAbsent,
                                receiptShopID: model.lastShortfallList(recipe: route.recipe, ingredient: route.ingredient,
                                    actor: route.scope.adult, ledgerID: route.scope.ledger, workspace: ledger.workspace)),
                            isCatalog: model.isBundledRecipe(route.recipe), shortfallIsCurrent: { currentShortfall(route, committing: $0) })
                    }
                } else if route.discoveryMatch == nil, scope == route.scope, isCurrentRecipe(route.recipe) {
                    NavigationStack {
                        SavedDinnerHandoffView(recipe: route.recipe, selectingGroceries: true, initialIngredientID: route.ingredient)
                    }
                } else {
                    VStack(spacing: 16) {
                        Text(tonightText("Refresh before reviewing this match."))
                        Button(ledgerText("Done")) { groceryRoute = nil }
                    }
                }
            }
            .sheet(item: $recountRoute) { route in
                if scope == route.scope {
                    NavigationStack {
                        PantryMealRecount(model: route.model, lot: route.lot, ingredient: route.ingredient, covered: route.covered,
                            accessAllowed: scope == route.scope, currentLot: {
                                scope == route.scope && pickup.pantrySnapshot?.lots.first(where: { $0.id == route.lot.id }) == route.lot
                            }, allowsRecipePreview: {
                                guard scope == route.scope, currentDiscoveryRead, let links = route.links,
                                      links.basis == currentPantryBasis, model.input?.ledgerRevision == links.ledgerRevision,
                                      let idea = model.pantryIdeas.first(where: { $0.review.recipe == links.recipe }),
                                      idea.review.eligibility.eligible else { return false }
                                return idea.review.ingredients.filter { $0.foodID == route.lot.foodID }.map(\.id) == [route.ingredient.id]
                            }, saved: { revision in
                                guard scope == route.scope else { return }
                                savedRecount = (route, revision)
                                recountRoute = nil
                                resumeRecount()
                                Task { await refresh() }
                            })
                    }
                } else { Text(tonightText("Refresh before reviewing this match.")) }
            }
            .sheet(item: $foodToReview) { route in
                if canReviewFood(route) {
                    NavigationStack {
                        TonightFoodReview(food: route.food, authorize: { canReviewFood(route) }) { evidence in
                            guard canReviewFood(route) else { throw TonightMealModel.Failure.stale }
                            try model.reviewFood(route.food, evidence: evidence, original: route.input)
                        }
                    }
                } else {
                    Text(tonightText("Refresh before reviewing this match."))
                }
            }
            .sheet(item: $recipeToReview, onDismiss: { Task { await refresh() } }) { recipe in
                NavigationStack { TonightRecipeReview(ledger: ledger, source: nil, template: recipe, currentIdentity: currentIdentity) }
            }
            .sheet(item: $recipeEntry, onDismiss: {
                Task { await refresh(); revealSavedRecipe() }
            }) { entry in
                NavigationStack {
                    TonightRecipeReview(ledger: ledger, source: nil, pasteEntry: entry == .paste, startsWithExample: entry == .example, currentIdentity: { recipeAuthor },
                        matchSavedRecipe: canLoadRecipes ? { recipeToMatch = $0 } : nil)
                }
            }
            .sheet(item: $sourceToReview, onDismiss: { Task { await refresh() } }) { source in
                NavigationStack { TonightRecipeReview(ledger: ledger, source: source, currentIdentity: currentIdentity) }
            }
    }

    private var pantryUpdates: some View {
        libraryUpdates
            .onChange(of: currentPantryBasis) { _, basis in
                guard canLoadRecipes, let basis, basis != model.input?.basis else { return }
                if !applying { preview = nil }
                // A read can suspend while the shelf commits another edit. readLatest
                // handles the active read and this flag covers changes during publication.
                if model.busy { refreshQueued = true } else { Task { await refresh() } }
            }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in
                guard canLoadRecipes else { return }
                preview = nil
                Task { await refresh() }
            }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in
                guard canLoadRecipes else { return }
                preview = nil
                Task { await refresh() }
            }
            .onChange(of: ledger.workspace.dinnerPlanning.privateMealPreferences?.revision) { _, _ in
                model.invalidate(); preview = nil; choosing = nil
                Task { await refresh() }
            }
            .onChange(of: productMemoryStore.generation) { _, generation in
                preview = nil
                guard generation != localProductGeneration else { return }
                model.invalidate()
                Task { await refresh() }
            }
            .onChange(of: packMemory.generation) { _, _ in
                preview = nil
                Task { await refresh() }
            }
            .onChange(of: ledger.workspace.cookSoonPins) { _, _ in
                preview = nil
                Task { await refresh() }
            }
            .onChange(of: ledger.workspace.privateMealFeedback) { _, _ in
                preview = nil
                Task { await refresh() }
            }
    }

    private var libraryUpdates: some View {
        workspaceLifecycle
            .onChange(of: recipeAuthor) { _, _ in recipeEntry = nil }
            .onChange(of: ledger.sourceWorkspaceID) { _, _ in recipeEntry = nil }
            .onChange(of: canLoadRecipes) { _, ready in
                if ready { Task { await refresh() } }
            }
            .onChange(of: ledger.revision) { _, _ in
                guard canLoadRecipes, let previous = model.input?.workspace,
                      (pantryDiscovery && previous != ledger.workspace) ||
                        previous.mealTemplates != ledger.workspace.mealTemplates ||
                        previous.dinnerPlanning.acceptedDinners != ledger.workspace.dinnerPlanning.acceptedDinners else { return }
                Task { await refresh() }
            }
            .onChange(of: model.reviews) { _, _ in refreshHome(); revealSavedRecipe() }
            .onChange(of: home.generation) { _, _ in refreshHome() }
    }

    private var workspaceLifecycle: some View {
        workspaceContent
            .navigationTitle(quickDinner ? quickDinnerText("15 minutes, no shopping") :
                savedCatalogRecipe != nil ? bookmarkText("Bookmarked ideas") : pantryDiscovery ? discoveryTitle : tonightText("Tonight"))
            .navigationDestination(item: $discoveryRecipeID) { id in discoveryDetail(id) }
            .navigationDestination(isPresented: $checkingQuickDinner) { quickDinnerContent }
            .privacySensitive()
            .onChange(of: query) { _, _ in closeRecipe() }
            .onChange(of: ideaQuery) { _, _ in showAllIdeas = false }
            .onChange(of: pinnedOnly) { _, _ in closeRecipe() }
            .onChange(of: showsEmptyLibrary) { _, empty in
                if empty { query = ""; pinnedOnly = false }
            }
            .onDisappear { closeRecipe() }
            .onChange(of: scope) { _, _ in discoveryRecipeID = nil; returnToIdea = nil; checkingQuickDinner = false }
            .onChange(of: discoveryRecipeID) { previous, next in
                if let previous, next == nil, choosing == nil, scope != nil { returnToIdea = previous }
            }
            .task(id: scope) {
                if let scope, loadedScope == scope {
                    if canLoadRecipes, model.input?.basis != currentPantryBasis || model.input?.workspace != ledger.workspace {
                        await refresh()
                    }
                    return
                }
                loadedScope = scope
                discoveryRead = nil
                refreshQueued = false
                readInterrupted = false
                showAllIdeas = false
                ideaQuery = ""
                ideaFilter = .all
                closeRecipe()
                recipeToMatch = nil
                groceryRoute = nil; groceryReturn = nil
                recountRoute = nil; savedRecount = nil; discoveryCollection = .pantry
                localProductGeneration = nil
                linkedReceipt = nil
                appliedRecipeID = nil
                model.invalidate(); preview = nil; choosing = nil; sourceToReview = nil; foodToReview = nil; recipeToReview = nil
                query = ""; pinnedOnly = false; message = nil; newTitle = ""; destination = nil; suggestedSecond = nil; requestedSection = nil
                if scope != nil && pickup.pantryIsActive { await refresh() }
            }
    }

    private var workspaceContent: some View {
        Group {
            if let savedCatalogRecipe, recipeAuthor != nil {
                let current = BundledDinnerRegistry.contains(savedCatalogRecipe, in: DinnerPatternCatalog.patterns, workspace: ledger.workspace)
                let idea = current && currentDiscoveryRead ? model.pantryIdeas.first { $0.review.recipe == savedCatalogRecipe } : nil
                SavedCatalogRecipeDetail(recipe: savedCatalogRecipe, idea: idea, currentEdition: current) {
                    discoveryRecipeID = savedCatalogRecipe.id
                }
            } else if quickDinner, recipeAuthor != nil, !pickup.pantryIsActive {
                Text(tonightText("Set up My Pantry to review recipes against food available at home."))
            } else if model.batch == nil, recipeAuthor != nil, !pickup.pantryIsActive {
                pantrySetupContent
            } else if currentAdult != nil, ledger.opening || (!pickup.ready && pickup.error == nil && !pickup.pantryRouteAvailable && !pickup.pantryRestartAvailable) {
                ProgressView(tonightText("Refreshing recipes and pantry…"))
            } else if scope == nil {
                Text(tonightText("Unlock your private workspace to review tonight’s meals."))
            } else if loadedScope != scope {
                ProgressView(tonightText("Refreshing recipes and pantry…"))
            } else if let batch = model.batch, let scope, batch.originID != scope.inventory {
                Text(tonightText("This batch is no longer in the open pantry."))
            } else if quickDinner {
                quickDinnerContent
            } else {
                scrollableRecipeContent
            }
        }
    }

    private var pantrySetupContent: some View {
        JournalList(sectionSpacing: pantryDiscovery ? 13 : nil) {
            if pantryDiscovery {
                discoveryList(catalogOnly: true)
            } else {
                if showDiscoveryLink { discoveryLink }
                firstRecipeSection
                if scope != nil {
                    plannedMeals
                    Section {
                        Text(tonightText("Set up My Pantry to review recipes against food available at home."))
                        NavigationLink(tonightText("Open My Pantry")) { PantrySetupView(pickup: pickup, ledger: ledger) }
                    }.listRowBackground(Theme.surface)
                }
            }
        }.scrollDismissesKeyboard(.interactively)
    }

    private var scrollableRecipeContent: some View {
        ScrollViewReader { scroll in
            content.task(id: requestedSection) {
                guard let section = requestedSection else { return }
                // The section is inserted above the recipe that opened it.
                await Task.yield()
                guard !Task.isCancelled, requestedSection == section else { return }
                requestedSection = nil
                if section == .saved {
                    guard choosing == nil, message != nil else { return }
                } else {
                    guard choosing != nil, (preview != nil) == (section == .review) else { return }
                }
                scroll.scrollTo(section, anchor: .top)
                focusedSection = section
            }
            .task(id: returnToIdea) {
                guard let id = returnToIdea, choosing == nil,
                      let index = model.pantryIdeas.firstIndex(where: { $0.id == id }) else { return }
                if index >= Self.initialIdeaCount { showAllIdeas = true }
                await Task.yield()
                guard !Task.isCancelled, discoveryRecipeID == nil, choosing == nil else { return }
                scroll.scrollTo(id, anchor: .center)
                if UIAccessibility.isVoiceOverRunning { focusedIdea = id }
                returnToIdea = nil
            }
            .task(id: requestedIngredient) {
                guard let anchor = requestedIngredient else { return }
                await Task.yield()
                guard !Task.isCancelled, openRecipe?.id == anchor.recipe, choosing == nil else { return }
                scroll.scrollTo(anchor, anchor: .center)
                if UIAccessibility.isVoiceOverRunning { focusedIngredient = anchor }
                requestedIngredient = nil
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !pantryDiscovery, choosing == nil, hasRecipeCollection { addRecipeButton }
            }
        }
    }

    @ViewBuilder private var plannedMeals: some View {
        if model.batch == nil, ledger.ready, pickup.ready, !ledger.hasPendingSave, !pickup.hasPendingSave,
           let origin = ledger.sourceWorkspaceID {
            Section {
                TimelineView(.everyMinute) { timeline in
                    if let rows = try? TonightPlannedDinners.meals(workspace: ledger.workspace, ledgerID: origin,
                        journeys: pickup.journeys, now: timeline.date, zone: .current) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(dinnerText("Private dinner plan"), systemImage: "calendar").font(.headline).foregroundStyle(Theme.action)
                                .accessibilityAddTraits(.isHeader)
                            if rows.isEmpty { Text(dinnerText("No dinner planned")).font(.title2.weight(.semibold)) }
                            ForEach(rows) { meal in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: meal.title).font(Theme.editorialFont(.title2))
                                    Text(verbatim: meal.pickup).font(.body).foregroundStyle(Theme.secondary)
                                }.accessibilityElement(children: .combine)
                            }
                        }.padding(.vertical, 6)
                    } else {
                        Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                    }
                }
            }.listRowBackground(Theme.surface)
        }
    }

    private var content: some View {
        JournalList(sectionSpacing: pantryDiscovery && choosing == nil ? 13 : nil) {
            Group {
                if let message {
                    Section {
                        Text(message)
                            .accessibilityIdentifier("tonight.status")
                            .id(ChoiceSection.saved)
                            .accessibilityFocused($focusedSection, equals: .saved)
                        if appliedRecipeID != nil {
                            Text(pantryMealText("Your dinner is saved. The matches below are for the next time you make it."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                                .accessibilityIdentifier("tonight.savedMatchScope")
                        }
                        if let receipt = linkedReceipt, scope?.adult.actorID == receipt.owner,
                           pickup.currentDinnerActorID == receipt.owner, choosing == nil,
                           let shop = ledger.workspace.shops.first(where: { $0.id == receipt.shop }),
                           shop.mealOccurrences.contains(where: { $0.id == receipt.meal && $0.removedAt == nil }) {
                            if ledger.shop?.id == shop.id {
                                if receipt.hasProducts {
                                    DinnerShoppingCheckLink(shopID: receipt.shop, occurrenceID: receipt.meal, linkedProducts: true)
                                }
                                if pantryDiscovery, pickup.pantryIsActive {
                                    NavigationLink(cookCompletionText("Record cooking and leftovers")) {
                                        CookCompletionEntry(ledger: ledger, pickup: pickup, shopID: receipt.shop, mealID: receipt.meal)
                                    }.accessibilityIdentifier("pantryMeals.recordCooking")
                                }
                            } else if let original = scope {
                                Button(dinnerFormat("Switch active shopping list to %@", dinnerDestinationLabel(shop, in: ledger.workspace))) {
                                    Task { await ledger.selectShop(shop.id, authorize: { scope == original && linkedReceipt?.meal == receipt.meal }) }
                                }
                            }
                        }
                    }
                }
                if choosing != nil {
                    dinnerChoice
                } else if pantryDiscovery {
                    discoveryList(catalogOnly: false)
                } else {
                    recipeBrowser
                }
                Section { LedgerSaveStatus(model: ledger) }
            }.listRowBackground(Theme.surface)
        }.listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private var recipeBrowser: some View {
        if showDiscoveryLink, model.batch == nil, !filtering { discoveryLink }
        if model.batch != nil, model.input != nil {
            Section(tonightText("Selected batch")) {
                if let lot = model.selectedLot {
                    LabeledContent(lot.name, value: mealBatchQuantity(lot.usable))
                        .accessibilityIdentifier("tonight.batch.available")
                    Text(tonightText("Available after reservations. Match a recipe ingredient to this food to see how much it can use."))
                    if showDiscoveryLink {
                        NavigationLink(pantryMealText("Find dinners for this batch")) {
                            TonightEntry(batch: model.batch, pantryDiscovery: true)
                        }.accessibilityIdentifier("pantryMeals.browseBatch")
                    }
                } else {
                    Text(tonightText("This batch has no confirmed unreserved quantity. Check its count and reservations in My Pantry."))
                }
            }
        }
        if showsEmptyLibrary {
            firstRecipeSection
            plannedMeals
            Section {
                RecordsRecoveryLink(accessibilityID: "tonight.records")
                NavigationLink(tonightText("About pantry matches")) {
                    JournalList {
                        preferencesLink
                        mealHelp(suggestions: model.suggestions)
                        privacyFacts
                    }
                }
                refreshButton
            }
        } else if hasRecipeCollection {
            let sections = model.recipeSections
            let owner = pinOwner
            let filter = recipeFilter(for: owner)
            let matches = visibleRows(sections.matches, in: .matches, filter: filter)
            let needsReview = visibleRows(sections.needsReview, in: .needsReview, filter: filter)
            let conflicts = model.conflictingRecipes.filter { filter.matches($0.template) }
            let sources = (model.input?.sources ?? []).filter { filter.matches($0) }
            if !filtering { plannedMeals }
            Section {
                PrivateRecipeSearchField(query: $query)
                Toggle(tonightText("Show Cook soon only"), isOn: $pinnedOnly)
            }
            matchedRecipes(matches, conflicts: conflicts, owner: owner)
            recipesNeedingReview(needsReview, owner: owner)
            if filtering {
                if !sources.isEmpty {
                    Section(tonightText("Saved sources to review")) { importedRecipes(sources, owner: owner) }
                }
                if !model.busy, matches.isEmpty, needsReview.isEmpty, sources.isEmpty, conflicts.isEmpty {
                    Section {
                        Text(tonightText("No matching recipes")).accessibilityIdentifier("tonight.recipeNoMatch")
                        Button(tonightText("Clear recipe filters")) { query = ""; pinnedOnly = false }
                            .accessibilityIdentifier("tonight.clearFilters")
                    }
                }
                plannedMeals
            }
            Section(pantryMealText("My recipes")) {
                RecordsRecoveryLink(accessibilityID: "tonight.records")
                if !filtering { importedRecipes(sources, owner: owner) }
                refreshButton
            }
            preferencesLink
            mealHelp(suggestions: sections.matches)
            privacyFacts
        }
        if model.busy || (model.input == nil && !model.failed) {
            ProgressView(tonightText("Refreshing recipes and pantry…"))
        }
        if model.failed {
            Section {
                Text(tonightText("Recipes or pantry changed or could not be read. Refresh before reviewing a meal."))
                refreshButton
                RecordsRecoveryLink(accessibilityID: "tonight.records")
            }
        }
        if let current = homeAccess { AdultHomeSummaryPreference(kind: .tonight, access: current, ledgerID: ledger.sourceWorkspaceID) }
    }

    private var currentPantryBasis: LedgerCanonicalPackStockEvidence.Basis? {
        (try? pickup.pantryReviewContext())?.dinnerBasis
    }

    private var recipesBeforePantrySetup: [MealTemplate] {
        guard let scope, loadedScope == scope else { return DinnerPatternCatalog.patterns }
        let workspace = ledger.workspace
        let saved = TonightMealModel.recipes(in: workspace)
        let savedIDs = Set(workspace.mealTemplates.map(\.id) + workspace.dinnerPlanning.acceptedDinners.map { $0.template.id })
        return saved + DinnerPatternCatalog.patterns.filter { !savedIDs.contains($0.id) }
    }

    private var discoveryTitle: String {
        pantryMealText(model.batch == nil ? "What can I make?" : "Dinners for this batch")
    }

    private var quickDinnerContent: some View {
        let original = scope
        return QuickDinnerView(model: model, current: {
            original != nil && scope == original && loadedScope == original && canLoadRecipes &&
                currentDiscoveryRead && !model.busy && !pickup.saving && !readInterrupted
        }, refresh: refresh, recount: { lot, ingredient, idea in
            guard scope == original else { return }
            beginRecount(lot, ingredient: ingredient, idea: idea, returnToRecipe: false)
        })
    }

    private var quickDinnerLink: some View {
        Button { checkingQuickDinner = true } label: { QuickDinnerLabel() }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("tonight.quickDinner")
    }

    private var discoveryLink: some View {
        Section {
            NavigationLink { TonightEntry(pantryDiscovery: true) } label: {
                Label(pantryMealText("What can I make?"), systemImage: "fork.knife")
            }.accessibilityIdentifier("tonight.discoverMeals")
            if pickup.pantryIsActive { quickDinnerLink }
        }.listRowBackground(Theme.surface)
    }

    @ViewBuilder private func discoveryList(catalogOnly: Bool) -> some View {
        if catalogOnly || currentDiscoveryRead {
            let ideas = discoveryCollection == .cookbook ? model.pantryIdeas : model.discoveryIdeas
            let filter: TonightMealModel.IdeaFilter = catalogOnly || model.batch != nil ||
                (ideaFilter == .different && model.input?.dinnerTaste == nil) ? .all : ideaFilter
            let collection = catalogOnly ? recipesBeforePantrySetup : ideas.filter(filter.includes).map { $0.review.recipe }
            let recipes = collection.filter { $0.matchesRecipeSearch(ideaQuery) }
            if model.batch != nil {
                Section(tonightText("Selected batch")) {
                    if let lot = model.selectedLot {
                        LabeledContent(lot.name, value: mealBatchQuantity(lot.usable))
                            .accessibilityIdentifier("tonight.batch.available")
                        Text(pantryMealText("These meal ideas use this batch or have an ingredient you can match to it."))
                            .foregroundStyle(Theme.secondary)
                    } else if let lot = model.focusedReviewLot {
                        LabeledContent(lot.name, value: pantryCount(lot.count))
                            .accessibilityIdentifier("tonight.batch.available")
                        Text(pantryMealText("Check the amount in this batch before counting it toward a meal."))
                    } else {
                        Text(tonightText("This batch has no confirmed unreserved quantity. Check its count and reservations in My Pantry."))
                    }
                }.listRowBackground(Theme.surface)
            }
            if !catalogOnly, model.batch == nil, ideaQuery.isEmpty {
                Section {
                    quickDinnerLink
                    if let original = scope {
                        NavigationLink {
                            OnePackView(model: model, origin: original, current: { key in
                                scope == original && loadedScope == original && pickup.pantryIsActive &&
                                    ledger.ready && !model.busy && !pickup.saving && !readInterrupted &&
                                    discoveryIsCurrent(committing: key)
                            }, refresh: refresh, detail: { discoveryDetail($0) })
                        } label: {
                            Label(onePackText("One pack, most dinners"), systemImage: "basket")
                                .font(.headline).foregroundStyle(Theme.action)
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .accessibilityIdentifier("tonight.onePack")
                    }
                }.listRowBackground(Theme.surface)
            }
            if !collection.isEmpty || !ideaQuery.isEmpty {
                Section {
                    PrivateRecipeSearchField(query: $ideaQuery, identifier: "pantryMeals.search")
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 8))
                }
            }
            if !catalogOnly, model.batch == nil, let original = scope, let input = model.input {
                Section {
                    DinnerTasteControls(filter: $ideaFilter, taste: input.dinnerTaste) { change in
                        changeTaste(change, input: input, original: original)
                    }.onChange(of: ideaFilter) { _, _ in showAllIdeas = false }
                    if filter != .all && recipes.isEmpty {
                        Text(tasteText("No ideas match this filter.")).foregroundStyle(Theme.secondary)
                        Button(tasteText("Clear filter")) { ideaFilter = .all }.frame(minHeight: 44)
                    }
                }.listRowBackground(Theme.surface)
            }
            if recipes.isEmpty && !ideaQuery.isEmpty && filter == .all {
                Section {
                    DinnerBanner(tonightText("No matching recipes"),
                                 detail: pantryMealText("Try one ingredient or clear your search."), pose: .search)
                        .listRowInsets(EdgeInsets())
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("pantryMeals.heading")
                    Button(pantryMealText("Clear search")) { ideaQuery = "" }
                        .frame(minHeight: 44).accessibilityIdentifier("pantryMeals.clearSearch")
                }
            } else if recipes.isEmpty && (catalogOnly || model.batch != nil) {
                Section {
                    Text(pantryMealText("No meals match the current pantry and preferences."))
                } header: {
                    ideaHeading(nil, first: true)
                }
            } else {
                let limit = showAllIdeas ? recipes.count : Self.initialIdeaCount
                let matches = Dictionary(ideas.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                ForEach(Array(recipes.prefix(limit).enumerated()), id: \.element.id) { index, recipe in
                    let idea = catalogOnly ? nil : matches[recipe.id]
                    Section {
                        ideaButton(recipe, idea: idea, catalogOnly: catalogOnly)
                    } header: {
                        if index == 0 {
                            ideaHeading(model.batch == nil ? idea?.readiness : nil, first: true)
                        } else if !catalogOnly, model.batch == nil, let idea,
                                  idea.readiness != matches[recipes[index - 1].id]?.readiness {
                            ideaHeading(idea.readiness, first: false)
                        }
                    }.listRowBackground(Theme.surface)
                }
            }
            if recipes.count > Self.initialIdeaCount {
                Section {
                    Button { showAllIdeas.toggle() } label: {
                        Label(pantryMealText(showAllIdeas ? "Show fewer dinners" : "See more dinners"),
                              systemImage: showAllIdeas ? "chevron.up" : "chevron.down")
                            .font(.headline).foregroundStyle(Theme.action)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("pantryMeals.more")
                }.listRowBackground(Theme.surface)
            }
            if model.batch == nil, !catalogOnly {
                PantryIdeaAssistance(model: model, current: { currentDiscoveryRead && scope != nil && !ledger.hasPendingPantryProjection },
                                     open: { ideaQuery = ""; discoveryRecipeID = $0 }) {
                    discoveryActions(empty: ideas.isEmpty && ideaQuery.isEmpty)
                }
            }
            libraryLink
            Section {
                if !catalogOnly {
                    preferencesLink
                    refreshButton
                } else if scope != nil {
                    NavigationLink { PantrySetupView(pickup: pickup, ledger: ledger) } label: {
                        WorkingRouteLabel(tonightText("Open My Pantry"),
                            detail: pantryMealText("Browse the recipes now. Set up My Pantry to check your ingredients."),
                            systemImage: "cabinet")
                    }
                }
            } footer: {
                if !catalogOnly && model.batch == nil {
                    Text(pantryText("Dinner ideas update on this iPhone when you save changes in any pantry location."))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.listRowBackground(Theme.surface)
        } else if model.failed || readInterrupted || (model.input != nil && !model.busy && !pickup.saving && !ledger.saving) {
            Section {
                Text(tonightText("Recipes or pantry changed or could not be read. Refresh before reviewing a meal."))
                refreshButton
            }
        } else {
            ProgressView(tonightText("Refreshing recipes and pantry…"))
        }
    }

    private func ideaHeading(_ readiness: TonightMealModel.PantryIdeaReadiness?, first: Bool) -> some View {
        let title = readiness.map(groupTitle) ?? pantryMealText("Meal ideas")
        let symbol: String = switch readiness {
        case .ready: "checkmark.circle"
        case .missingOne, .missingSeveral: "basket"
        case .needsReview: "checklist"
        case nil: "fork.knife"
        }
        return DinnerSectionTitle(title, symbol: symbol)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(first ? "pantryMeals.heading" : "pantryMeals.group." + String(readiness?.rawValue ?? 0))
    }

    private func discoveryActions(empty: Bool) -> some View {
        Section {
            if empty {
                DinnerBanner(pantryMealText(discoveryCollection == .pantry
                    ? "No matching ideas yet" : "No meals match the current pantry and preferences."),
                    detail: pantryMealText("Only confirmed amounts left after reservations count toward a meal."), pose: .search)
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("pantryMeals.heading")
            }
            let browse = Button(pantryMealText(discoveryCollection == .cookbook ? "Back to pantry ideas" : "Browse recipes")) {
                discoveryCollection = discoveryCollection == .cookbook ? .pantry : .cookbook
                showAllIdeas = false
            }.accessibilityIdentifier("pantryMeals.browseRecipes")
            if empty {
                browse.buttonStyle(PrimaryAction())
            } else {
                browse.frame(minHeight: 44)
            }
            if empty, recipeAuthor != nil {
                Button {
                    recipeEntry = .type
                } label: {
                    Label(dinnerText("Write a recipe"), systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }.disabled(ledger.saving || ledger.hasPendingSave)
                    .accessibilityIdentifier("pantryMeals.writeRecipe")
            }
        }.listRowBackground(Theme.surface)
    }

    private var libraryLink: some View {
        Section {
            NavigationLink {
                TonightEntry(batch: model.batch, showDiscoveryLink: false)
            } label: {
                if model.batch == nil {
                    WorkingRouteLabel(pantryMealText("My recipes"),
                        detail: pantryMealText("Write a recipe or review one you saved."), systemImage: "book")
                } else {
                    Text(pantryMealText("Batch planning tools"))
                }
            }.accessibilityIdentifier("pantryMeals.library")
        }.listRowBackground(Theme.surface)
    }

    private func ideaButton(_ recipe: MealTemplate, idea: TonightMealModel.PantryIdea?, catalogOnly: Bool) -> some View {
        let bundled = catalogOnly ? !isCurrentRecipe(recipe) : model.isBundledRecipe(recipe)
        return VStack(alignment: .leading, spacing: 6) {
            PantryMealIdeaRow(recipe: recipe, idea: idea, pantryHint: pantryHint(for: idea),
                showsPhoto: pantryMealHasPhoto(recipe, bundled: bundled)) {
                    guard catalogOnly ? !pickup.pantryIsActive : (currentDiscoveryRead && !model.busy &&
                        model.pantryIdeas.contains(where: { $0.review.recipe == recipe })) else { return }
                    discoveryRecipeID = recipe.id
                }.accessibilityFocused($focusedIdea, equals: recipe.id)
            if !catalogOnly, let idea, idea.uncertainIngredients.count == 1,
               let row = idea.uncertainIngredients.first, !row.needsShoppingCountReview, let food = row.foodID {
                let lots = model.recountLots(for: food, in: pickup.pantrySnapshot?.lots ?? [])
                if lots.count == 1, let lot = lots.first {
                    Button(String(format: pantryMealText("Check %@"), locale: .current, row.ingredient.name)) {
                        beginRecount(lot, ingredient: row.ingredient, idea: idea)
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.cardRecount." + recipe.id.uuidString)
                }
            }
            if bundled { CatalogRecipeBookmarkButton(recipe: recipe) }
            if !catalogOnly, model.batch == nil, let idea, idea.review.eligibility.eligible,
               let original = scope, let input = model.input, input.dinnerTaste != nil {
                let less = idea.tasteReason == .lessOften
                Button {
                    guard let digest = try? model.bindingDigest(recipe) else {
                        message = tasteText("Couldn’t change the order. Refresh and try again.")
                        return
                    }
                    changeTaste(less ? .restore(recipe.id, digest: digest) : .less(recipe.id, digest: digest),
                                input: input, original: original)
                } label: {
                    Label(tasteText(less ? "Show as usual" : "Show less often"),
                          systemImage: less ? "arrow.uturn.backward" : "minus.circle")
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityValue(Text(verbatim: recipe.title))
                .accessibilityIdentifier("pantryMeals.lessOften." + recipe.id.uuidString)
                .disabled(model.busy || ledger.saving || pickup.saving)
            }
        }.id(recipe.id)
            .listRowInsets(EdgeInsets(top: 10, leading: 15, bottom: 8, trailing: 15))
    }

    @MainActor private func changeTaste(_ change: DinnerTaste.Change, input: TonightMealModel.Input, original: Scope) {
        guard let previous = input.dinnerTaste, scope == original else { return }
        do {
            let next = try productMemoryStore.changeTaste(previous, change: change, scope: original.tasteScope) {
                scope == original && loadedScope == original && canLoadRecipes && currentDiscoveryRead &&
                ledger.revision == input.ledgerRevision && !ledger.hasPendingLedgerDeletion &&
                !ledger.hasPendingPantryProjection && !pickup.saving && !model.busy && !applying &&
                model.input == input
            }
            localProductGeneration = productMemoryStore.generation
            let notice: String
            switch change {
            case .reset: ideaFilter = .all; notice = tasteText("Idea order reset.")
            case .useSaved: notice = tasteText("Personal sorting restored.")
            case .less: notice = tasteText("You’ll see this dinner less often.")
            case .restore: notice = tasteText("This dinner is back in its usual order.")
            }
            UIAccessibility.post(notification: .announcement, argument: notice)
            Task { @MainActor in
                guard scope == original else { return }
                await refresh()
                guard scope == original, model.input?.dinnerTaste == next else { return }
                switch change {
                case let .less(id, _), let .restore(id, _):
                    if ideaFilter != .different { returnToIdea = id }
                default: break
                }
            }
        } catch {
            message = tasteText("Couldn’t change the order. Refresh and try again.")
            requestedSection = .saved
        }
    }

    private func groupTitle(_ readiness: TonightMealModel.PantryIdeaReadiness) -> String {
        switch readiness {
        case .ready: pantryMealText("Ready to cook")
        case .needsReview: pantryMealText("Check before cooking")
        case .missingOne: pantryMealText("Missing one ingredient")
        case .missingSeveral: pantryMealText("Missing several ingredients")
        }
    }

    private func pantryHint(for idea: TonightMealModel.PantryIdea?) -> String? {
        guard let idea else { return nil }
        let covered = idea.review.ingredients.filter(\.covered).map(\.ingredient.name)
        var lines: [String] = []
        if !covered.isEmpty {
            lines.append(String(format: pantryMealText("From your pantry: %@"), locale: .current, covered.formatted(.list(type: .and))))
        }
        if !idea.candidateNames.isEmpty { lines.append(pantrySuggestionLabel(idea)) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @ViewBuilder private func discoveryDetail(_ id: UUID) -> some View {
        let catalogOnly = !pickup.pantryIsActive
        let sameScope = scope != nil && loadedScope == scope
        let refreshing = !catalogOnly && sameScope && (model.busy || pickup.saving || ledger.saving)
        let review = model.pantryIdeas.first { $0.review.id == id }
        let recipe = catalogOnly ? recipesBeforePantrySetup.first { $0.id == id } :
            review?.review.recipe ?? (refreshing ? recipesBeforePantrySetup.first { $0.id == id } : nil)
        if recipeAuthor != nil, let recipe, catalogOnly || (sameScope && (refreshing || currentDiscoveryRead)) {
            let original = scope
            PantryMealIdeaDetail(model: model, recipe: recipe, catalogOnly: catalogOnly, refreshing: refreshing,
                bundled: BundledDinnerRegistry.contains(recipe, in: DinnerPatternCatalog.patterns, workspace: ledger.workspace),
                actionIssue: recipeActionIssue(recipe), authorize: {
                original != nil && scope == original && canLoadRecipes && currentDiscoveryRead && !model.busy &&
                    model.input?.workspace == ledger.workspace
            }, choose: { review in
                guard original != nil, scope == original, currentDiscoveryRead, !model.busy,
                      model.pantryIdeas.contains(where: { $0.review == review && $0.readiness != .needsReview }),
                      canChoose(review) else { return }
                discoveryRecipeID = nil
                beginChoice(recipe)
            }, hasShoppingReceipt: { ingredient in
                guard let original, scope == original, currentDiscoveryRead else { return false }
                return model.hasShortfallReceipt(recipe: recipe, ingredient: ingredient, actor: original.adult,
                                                 ledgerID: original.ledger, workspace: ledger.workspace)
            }, shop: { review, row in
                guard let original, scope == original, canLoadRecipes, currentDiscoveryRead, !model.busy,
                      model.pantryIdeas.contains(where: { $0.review == review && $0.missingIngredients.contains(row) }),
                      let basis = model.input?.basis else { return }
                let absent: Set<UUID> = model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) ? [row.id] : []
                let route = GroceryRoute(recipe: recipe, ingredient: row.id, scope: original, discoveryMatch: review,
                                         basis: basis, confirmedAbsent: absent)
                // Opening the sheet is a read. A successful addition has changed the ledger,
                // but its original owner can still reopen the published receipt. The handoff
                // revalidates currentShortfall before preparing or applying any new addition.
                groceryReturn = route
                groceryRoute = route
            }, edit: { recipeToReview = $0 }, inspectFood: openFoodReview,
            recount: { lot, ingredient in
                guard scope == original, let idea = model.pantryIdeas.first(where: { $0.review.recipe == recipe }) else { return }
                beginRecount(lot, ingredient: ingredient, idea: idea)
            }, memory: { ingredient in productMemory(recipe, ingredient: ingredient) })
        } else if sameScope, currentDiscoveryRead, let line = model.declinedBatchLines[id] {
            let original = scope
            JournalList {
                Section {
                    Text(verbatim: line.recipe.title).marketJournalTitle(.title2)
                    Text(pantryMealText("This recipe no longer matches the selected batch."))
                        .accessibilityIdentifier("pantryMeals.batchDeclined")
                    Text(verbatim: line.ingredient.name).font(.headline)
                    if let alternative = line.alternative {
                        LabeledContent(pantryMealText("You chose"), value: alternative.packLabel ?? alternative.name)
                            .accessibilityIdentifier("pantryMeals.alternateFood")
                    } else if model.isConfirmedAbsent(recipeID: id, ingredientID: line.ingredient.id) {
                        Text(pantryMealText("You confirmed none is available."))
                    }
                    Button(pantryMealText(line.alternative == nil ? "Check this ingredient again" : "Remove this match and check again")) {
                        guard scope == original, currentDiscoveryRead, !model.busy, canLoadRecipes else { return }
                        do { try model.reopenBatchLine(line) }
                        catch { Task { await refresh() } }
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.recheckBatch")
                    Button(pantryMealText("Back to pantry ideas")) { discoveryRecipeID = nil }
                        .accessibilityIdentifier("pantryMeals.backToIdeas")
                }
            }.privacySensitive()
        } else {
            VStack(spacing: 16) {
                Text(tonightText("Recipes or pantry changed or could not be read. Refresh before reviewing a meal."))
                    .multilineTextAlignment(.center)
                if sameScope, canLoadRecipes { refreshButton }
                Button(pantryMealText("Back to pantry ideas")) { discoveryRecipeID = nil }
                    .accessibilityIdentifier("pantryMeals.backToIdeas")
            }.padding()
        }
    }

    private func beginRecount(_ lot: InventoryLot, ingredient: MealIngredient, idea: TonightMealModel.PantryIdea,
                              returnToRecipe: Bool = true) {
        guard let scope, currentDiscoveryRead, model.input?.basis == currentPantryBasis,
              model.pantryIdeas.contains(idea), idea.uncertainIngredients.contains(where: { $0.id == ingredient.id && !$0.needsShoppingCountReview && $0.foodID == lot.foodID }),
              model.recountLots(for: lot.foodID, in: pickup.pantrySnapshot?.lots ?? []).contains(lot),
              let pantry = pickup.makePantryModel() else { return }
        recountRoute = RecountRoute(scope: scope, lot: lot, ingredient: ingredient,
            covered: idea.review.ingredients.filter(\.covered).map(\.ingredient), model: pantry,
            links: model.recountLinks(for: idea.review.recipe, includeSaved: !returnToRecipe), returnToRecipe: returnToRecipe)
    }

    private func openFoodReview(_ food: TonightMealModel.Food) {
        guard let scope, let input = model.input, loadedScope == scope, input.basis == currentPantryBasis,
              input.foods.contains(food) else { return }
        foodToReview = FoodRoute(food: food, scope: scope, input: input)
    }

    private func canReviewFood(_ route: FoodRoute) -> Bool {
        scope == route.scope && loadedScope == route.scope && model.input == route.input &&
            currentPantryBasis == route.input.basis && ledger.workspace == route.input.workspace
    }

    private func currentShortfall(_ route: GroceryRoute, committing key: String?) -> Bool {
        guard scope == route.scope, let review = route.discoveryMatch, let basis = route.basis,
              ledger.ready, pickup.pantryIsActive, discoveryIsCurrent(committing: key), currentPantryBasis == basis, model.input?.basis == basis,
              model.input?.workspace.dinnerPlanning.privateMealPreferences == ledger.workspace.dinnerPlanning.privateMealPreferences,
              let current = model.pantryIdeas.first(where: { $0.review == review }),
              let row = current.missingIngredients.first(where: { $0.id == route.ingredient }) else { return false }
        if route.confirmedAbsent.contains(row.id) {
            return model.isConfirmedAbsent(recipeID: review.id, ingredientID: row.id)
        }
        return row.confirmedShoppingShortfall != nil
    }

    private var preferencesLink: some View {
        NavigationLink(tonightText("Private meal preferences")) { PrivateMealPreferencesEntry(ledger: ledger) }
            .accessibilityIdentifier("tonight.preferences")
    }

    @ViewBuilder private func mealHelp(suggestions: [PantryMealMatcher.Review]) -> some View {
        if let original = scope, let ledgerID = ledger.sourceWorkspaceID {
            if suggestions.contains(where: canChoose) {
                wordingLink(following: false)
            }
            TonightExplanationEntry(meals: model, ledgerID: ledgerID,
                authorize: { scope == original && !ledger.saving && !ledger.hasPendingSave },
                refresh: { await refresh() }, choose: { recipe in
                    guard scope == original else { return }
                    beginChoice(recipe)
                })
        }
    }

    private var privacyFacts: some View {
        Section {
            if let input = model.input, input.workspace.dinnerPlanning.privateMealPreferences == nil {
                Text(tonightText("No private preference profile is saved. Restrictions have not been checked."))
            }
            Text(tonightText("This view is private. It does not use a household pantry or change a shopping list while you browse."))
        }
    }

    private var refreshButton: some View {
        Button { Task { await refresh() } } label: {
            Label(tonightText("Refresh recipes and pantry"), systemImage: "arrow.clockwise")
                .frame(minHeight: 44)
        }.disabled(model.busy || applying).accessibilityIdentifier("tonight.refresh")
    }

    @ViewBuilder private var dinnerChoice: some View {
        if let preview {
            Section(tonightText("Review dinner choice")) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(ledgerMealDay(preview.plannedDay), systemImage: "calendar")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                    Text(verbatim: preview.recipe.title).marketJournalTitle(.title2)
                        .accessibilityFocused($focusedSection, equals: .review)
                    MealFacts(recipe: preview.recipe)
                    Label(ledger.workspace.shops.first { $0.id == preview.preview.proposal.shopID }
                        .map { dinnerDestinationLabel($0, in: ledger.workspace) } ?? preview.destinationTitle,
                          systemImage: "basket")
                }.fixedSize(horizontal: false, vertical: true)
                    .dinnerPaper().listRowInsets(EdgeInsets()).id(ChoiceSection.review)
                Text(tonightText(preview.createsPickup ? "Apply creates a new pickup and one dinner. Cancel creates neither." : "Apply adds one dinner to this pickup."))
            }
            if let purchase = preview.purchaseReview {
                Section {
                    if purchase.remaining.isEmpty {
                        Text(dinnerText("No additional amount needed for this dinner."))
                    }
                    ForEach(purchase.remaining) { ingredient in
                        MealIngredientLine(ingredient: ingredient)
                    }
                } header: {
                    DinnerSectionTitle(dinnerText("Still to buy or check"), symbol: "cart")
                }
                if !purchase.matched.isEmpty {
                    Section {
                        ForEach(purchase.matched) { ingredient in
                            MealIngredientLine(ingredient: ingredient)
                        }
                    } header: {
                        DinnerSectionTitle(tonightText("Matched at home for purchase review"), symbol: "cabinet")
                    }
                }
                Text(tonightText("After planning, open Review pantry purchases to confirm which groceries to leave off your list."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else {
                Section {
                    ForEach(preview.recipe.ingredients) { ingredient in
                        MealIngredientLine(ingredient: ingredient)
                    }
                } header: {
                    DinnerSectionTitle(ledgerText("Ingredients"), symbol: "list.bullet")
                }
            }
            Section {
                TonightPricesView(estimate: preview.estimate, hasHandCheckedIngredients: preview.recipe.ingredients.contains { $0.checkedWithoutAmount == true })
                Text(tonightText("Choosing records the full recipe need. It does not consume pantry food or reserve the matched batches."))
                Text(pantryMealText("To reuse a match next time, choose “Remember for this recipe” on the ingredient. Planning alone saves only this dinner."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(tonightText("Apply dinner choice")) { Task { await apply(preview) } }.buttonStyle(PrimaryAction())
                    .disabled(applying || ledger.saving || ledger.hasPendingSave).accessibilityIdentifier("tonight.apply")
                Button(tonightText("Cancel preview")) { self.preview = nil; choosing = nil }.disabled(applying)
            }
        } else if let choosing {
            Section(tonightText("Choose a destination")) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: choosing.title).marketJournalTitle(.title2)
                            .accessibilityFocused($focusedSection, equals: .destination)
                        MealFacts(recipe: choosing)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if !typeSize.isAccessibilitySize { DinnerPear(.date, size: 64) }
                }.dinnerPaper().listRowInsets(EdgeInsets()).id(ChoiceSection.destination)
                Picker(tonightText("Pickup"), selection: $destination) {
                    Text(tonightText("Start a new pickup")).tag(UUID?.none)
                    ForEach(ledger.workspace.shops) { shop in Text(verbatim: dinnerDestinationLabel(shop, in: ledger.workspace)).tag(Optional(shop.id)) }
                }
                DatePicker(tonightText("Plan for a day"), selection: $plannedDate, displayedComponents: .date)
                    .environment(\.timeZone, destinationZone)
                if canLinkProducts(for: choosing) {
                    Toggle(dinnerText("Link matched pantry products for purchase review"), isOn: $includeMatchedProducts)
                        .accessibilityIdentifier("tonight.includeMatchedProducts")
                }
                if destination == nil {
                    WorkingField(tonightText("New pickup name")) {
                        TextField(tonightText("New pickup name"), text: $newTitle, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle()).submitLabel(.done)
                    }
                    GroceryCurrencyPicker(selection: $newShopCurrency)
                }
                Button(tonightText("Preview dinner choice")) { Task { await prepareChoice(choosing) } }
                    .buttonStyle(PrimaryAction(journal: true))
                    .disabled(model.busy || (destination == nil && newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                Button(tonightText("Cancel")) { self.choosing = nil }
            }
        }
    }

    private var showsEmptyLibrary: Bool {
        model.input?.sources.isEmpty == true && !model.hasSavedRecipes && !model.busy && !model.failed
    }

    private var hasRecipeCollection: Bool {
        guard let input = model.input, !model.failed else { return false }
        return model.hasSavedRecipes || !input.sources.isEmpty
    }

    private var firstRecipeSection: some View {
        Section {
            DinnerBanner(pantryMealText("My recipes"),
                         detail: tonightText("Save a recipe you cook. You can then see which ingredients are in My Pantry and which you need."), pose: .book)
                .listRowInsets(EdgeInsets())
            addRecipeButton.buttonStyle(PrimaryAction())
            Button { recipeEntry = .paste } label: {
                Label(dinnerText("Paste a recipe"), systemImage: "doc.on.clipboard")
                    .frame(minHeight: 44)
            }.accessibilityIdentifier("tonight.pasteRecipe")
            Button { recipeEntry = .example } label: {
                Label(tonightText("Explore an editable example"), systemImage: "square.and.pencil")
                    .frame(minHeight: 44)
            }.accessibilityIdentifier("tonight.exampleRecipe")
        }.listRowBackground(Theme.surface)
    }

    private var addRecipeButton: some View {
        Button(tonightText("Add recipe")) { recipeEntry = .type }
            .accessibilityHint(dinnerText("Enter your own recipe"))
            .accessibilityIdentifier("tonight.addRecipe")
    }

    private var filtering: Bool { pinnedOnly || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    @ViewBuilder private func matchedRecipes(_ matches: [PantryMealMatcher.Review],
                                             conflicts: [TonightMealModel.SavedRecipe], owner: PinOwner?) -> some View {
        if !conflicts.isEmpty {
            Section(tonightText("Choose the saved recipe version")) {
                Text(tonightText("These saved copies share a recipe identity but have different facts. Select the exact source before reviewing pantry matches."))
                ForEach(conflicts) { source in
                    VStack(alignment: .leading) {
                        Text(source.template.title).font(.headline)
                        Text(source.acceptedAt.map { tonightText("Accepted dinner") + " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? favoriteText("Saved recipe"))
                        Text(tonightText("Recipe revision") + ": " + source.template.revision.formatted())
                        Button(tonightText("Use this saved version")) {
                            do { try model.selectVersion(source); preview = nil; choosing = nil }
                            catch { message = tonightText("Refresh before reviewing this match.") }
                        }
                        Button(tonightText("Review recipe facts")) { recipeToReview = source.template }
                    }
                }
            }
        }
        if !matches.isEmpty {
            Section {
                ForEach(matches) { review in recipeRow(review, in: .matches, owner: owner) }
            } header: {
                Text(tonightText("Pantry matches to review")).accessibilityIdentifier("tonight.section.matches")
            }
        }
    }

    @ViewBuilder private func recipesNeedingReview(_ rows: [PantryMealMatcher.Review], owner: PinOwner?) -> some View {
        if !rows.isEmpty {
            Section(tonightText("Needs information or a pantry match")) {
                ForEach(rows) { review in recipeRow(review, in: .needsReview, owner: owner) }
            }
        }
    }

    @ViewBuilder private func importedRecipes(_ sources: [TonightMealModel.Source], owner: PinOwner?) -> some View {
        ForEach(sources) { source in
            Button { sourceToReview = source } label: {
                VStack(alignment: .leading) {
                    Text(source.recipe.title)
                    Text(tonightText("Saved source — review servings and ingredient amounts")).font(.caption)
                }
            }.accessibilityIdentifier("tonight.source.\(source.id)")
            pinButton(.imported(source.id), as: owner)
        }
    }

    private func revealSavedRecipe() {
        guard recipeEntry == nil, let recipe = recipeToMatch, scope != nil,
              ledger.workspace.mealTemplates.contains(recipe), model.input?.workspace == ledger.workspace,
              let review = model.reviews.first(where: { $0.recipe == recipe }) else { return }
        recipeToMatch = nil
        if pantryDiscovery {
            guard model.pantryIdeas.contains(where: { $0.review.recipe == recipe }) else {
                message = dinnerText("Review ingredient and appliance details against your meal preferences.")
                return
            }
            discoveryCollection = .cookbook
            discoveryRecipeID = recipe.id
            return
        }
        guard let position = recipePosition(review.id) else { return }
        openRecipe = position
        if let ingredient = recipe.ingredients.first {
            requestedIngredient = IngredientAnchor(recipe: recipe.id, ingredient: ingredient.id)
        }
    }

    private func isCurrentRecipe(_ recipe: MealTemplate) -> Bool {
        ledger.workspace.mealTemplates.contains(recipe) ||
            ledger.workspace.dinnerPlanning.acceptedDinners.contains { $0.template == recipe }
    }

    private func returnFromGroceries() {
        guard let route = groceryReturn else { return }
        groceryReturn = nil
        guard scope == route.scope else { return }
        if route.discoveryMatch != nil {
            // Navigation can suspend the feed's change observers while the
            // grocery sheet is up. Reconcile the committed list on return.
            guard discoveryRecipeID == route.recipe.id, canLoadRecipes,
                  !currentDiscoveryRead || model.input?.ledgerRevision != ledger.revision else { return }
            Task { @MainActor in
                guard scope == route.scope, loadedScope == route.scope,
                      discoveryRecipeID == route.recipe.id, canLoadRecipes else { return }
                await refresh()
            }
            return
        }
        guard isCurrentRecipe(route.recipe), let review = model.reviews.first(where: { $0.recipe == route.recipe }),
              review.ingredients.contains(where: { $0.id == route.ingredient }) else {
            closeRecipe()
            message = tonightText("The recipe changed. Choose an ingredient again.")
            requestedSection = .saved
            return
        }
        if openRecipe?.id != route.recipe.id {
            guard let position = recipePosition(review.id) else { return }
            openRecipe = position
        }
        requestedIngredient = IngredientAnchor(recipe: review.id, ingredient: route.ingredient)
    }

    private func closeRecipe() {
        requestedIngredient = nil
        openRecipe = nil
    }
    private func expansion(_ id: UUID, in section: RecipeSection) -> Binding<Bool> {
        Binding(get: { openRecipe?.id == id }, set: { expanded in
            if expanded {
                guard let position = recipePosition(id, in: section) else { return }
                openRecipe = position
            } else if openRecipe?.id == id {
                closeRecipe()
            }
        })
    }
    @ViewBuilder private func recipeRow(_ review: PantryMealMatcher.Review, in section: RecipeSection,
                                        owner: PinOwner?) -> some View {
        DisclosureGroup(isExpanded: expansion(review.id, in: section)) {
            NavigationLink(dinnerText("Private meal feedback")) {
                MealFeedbackEntry(ledger: ledger, source: .recipe(id: review.id, revision: review.recipe.revision),
                                  title: review.recipe.title)
            }
            Button(tonightText("Review recipe facts")) { recipeToReview = review.recipe }
            pinButton(.reviewed(review.id), as: owner)
            ForEach(Array((review.eligibility.blocked + review.eligibility.unresolved + review.eligibility.softDifferences).enumerated()), id: \.offset) { _, issue in
                Text(tonightIssue(issue))
            }
            ForEach(review.recipe.ingredients) { ingredient in
                let row = review.ingredients.first { $0.id == ingredient.id }
                let foodID = model.matches[review.id]?[ingredient.id]
                VStack(alignment: .leading, spacing: 5) {
                    Text(ingredient.name).font(.headline)
                        .accessibilityFocused($focusedIngredient, equals: IngredientAnchor(recipe: review.id, ingredient: ingredient.id))
                    Text(ingredient.reviewedAmountLabel)
                    if ingredient.checkedWithoutAmount != true {
                        ingredientMatchPicker(review, ingredient: ingredient, foodID: foodID)
                        if let foodID, let food = model.input?.foods.first(where: { $0.id == foodID }) {
                            Text(food.detail).font(.caption)
                            Button(tonightText("Review this food’s ingredient and brand details")) { openFoodReview(food) }
                        }
                        productMemory(review.recipe, ingredient: ingredient)
                        Text(tonightText(row?.hasUnresolvedStock == true ? "Stock count or reservation needs review." :
                            row?.covered == true ? "Covered by currently free pantry food." : "Missing or unresolved quantity — review before choosing."))
                    } else if let foods = model.input?.foods {
                        let namedInPantry = foods.contains { $0.hasRecordedName(ingredient.name) }
                        Text(tonightText(namedInPantry
                            ? "A pantry entry has this name. Check how much you have."
                            : "No matching name in this pantry review. Check what you have."))
                            .foregroundStyle(Theme.secondary)
                    }
                    if let scope, review.eligibility.eligible {
                        Button {
                            let route = GroceryRoute(recipe: review.recipe, ingredient: ingredient.id, scope: scope)
                            groceryReturn = route
                            groceryRoute = route
                        } label: {
                            Label(tonightText("Choose for shopping list"), systemImage: "cart.badge.plus")
                                .frame(minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(Text(verbatim: String(format: tonightText("Choose %@ for shopping list"), ingredient.name)))
                        .accessibilityIdentifier("tonight.grocery." + ingredient.id.uuidString)
                    }
                }.id(IngredientAnchor(recipe: review.id, ingredient: ingredient.id))
            }
            if let use = review.batchUse {
                LabeledContent(tonightText("Would use from this batch"), value: ledgerQuantity(use.used))
                    .accessibilityIdentifier("tonight.batch.used." + review.id.uuidString)
                LabeledContent(tonightText("Unreserved amount left afterward"), value: ledgerQuantity(use.remaining))
                    .accessibilityIdentifier("tonight.batch.remaining." + review.id.uuidString)
                if review.canProjectRemainder {
                    if model.firstRecipeID == review.id {
                        followingMeals(after: review)
                        Button(tonightText("Close second-meal suggestions")) { model.clearPairing() }
                    } else {
                        Button(tonightText("Find a second meal for the remainder")) {
                            do { try model.showFollowingMeals(after: review.id) }
                            catch { message = tonightText("Refresh before reviewing this match.") }
                        }.accessibilityIdentifier("tonight.batch.followUp.\(review.id)")
                    }
                }
            }
            if review.eligibility.eligible {
                Text(tonightText("Similar names are not a match until you review them. Unknown quantities do not count as available."))
                ForEach(review.ingredients.filter { !$0.covered && $0.ingredient.checkedWithoutAmount != true }) { row in
                    Text(tonightText("Missing or not credited") + ": " + row.ingredient.name + " · " +
                        ledgerQuantity(TonightMealModel.missingQuantity(row)))
                        .accessibilityIdentifier("tonight.shortfall." + row.id.uuidString)
                }
                Button(tonightText("Plan for a day")) {
                    beginChoice(review.recipe)
                }.disabled(!canChoose(review) || model.busy || applying)
                    .accessibilityIdentifier("tonight.choose.\(review.id)")
            }
            if let minutes = review.recipe.leadTimeMinutes { Text(tonightText("Reviewed preparation minutes") + ": \(minutes)") }
            else { Text(tonightText("Preparation time has not been reviewed.")) }
            if review.eligibility.eligible, let input = model.input, let ledgerID = ledger.sourceWorkspaceID {
                TonightPricesView(estimate: try? TonightPurchaseEstimate.estimate(review, workspace: input.workspace,
                    workspaceID: ledgerID, shopID: input.workspace.selectedShopID, at: Date()), hasHandCheckedIngredients: review.hasHandCheckedIngredients)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(review.recipe.title).font(Theme.editorialFont(.title3))
                MealFacts(recipe: review.recipe)
                if let lot = model.selectedLot, let use = review.projectedUse(from: lot) {
                    Text(String(format: tonightText("Would use %1$@ of %2$@ available"), locale: Locale.current,
                                amountText(use.used.amount), mealBatchQuantity(lot.usable)))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                }
                if review.eligibility.eligible, !review.measuredIngredientsCovered,
                   !review.numericIngredients.isEmpty {
                    let covered = review.numericIngredients.filter(\.covered).count
                    let linkedNeedsCount = review.numericIngredients.filter { $0.foodID != nil && $0.hasUnresolvedStock }.count
                    if linkedNeedsCount > 0 {
                        Text(String(format: tonightText("Matched ingredients with amounts to check: %lld"), Int64(linkedNeedsCount)))
                            .font(.body)
                    }
                    if appliedRecipeID == review.id && covered == 0 && linkedNeedsCount == 0 {
                        Text(pantryMealText("Next time, check your pantry matches again."))
                            .font(.body).foregroundStyle(Theme.secondary)
                    } else {
                        Text(String(format: tonightText("Ingredients covered at home · %1$lld of %2$lld"),
                                    Int64(covered), Int64(review.numericIngredients.count)))
                            .font(.body).foregroundStyle(Theme.secondary)
                    }
                } else {
                    Text(tonightText(!review.eligibility.eligible ? "Review restrictions and missing information" :
                        review.allIngredientsCovered ? "Ingredients covered — review to choose" :
                        review.measuredIngredientsCovered ? "Measured ingredients covered" : "Review ingredient matches and missing amounts"))
                        .font(.body).foregroundStyle(Theme.secondary)
                }
            }.padding(.vertical, 4)
            .accessibilityElement(children: .combine)
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "tonight.result." + review.id.uuidString))
    }
    @ViewBuilder private func ingredientMatchPicker(_ review: PantryMealMatcher.Review, ingredient: MealIngredient, foodID: UUID?) -> some View {
        let title = tonightText("Reviewed pantry match")
        let id = "tonight.match." + ingredient.id.uuidString
        let foods = model.input?.foods ?? []
        let selected = foods.first { $0.id == foodID }
        let picker = Picker(title, selection: Binding(get: {
            model.matches[review.id]?[ingredient.id]
        }, set: { food in
            do {
                try model.match(recipeID: review.id, ingredientID: ingredient.id, foodID: food)
                preview = nil
                requestedIngredient = IngredientAnchor(recipe: review.id, ingredient: ingredient.id)
            } catch { message = tonightText("Refresh before reviewing this match.") }
        })) {
            Text(tonightText("Not matched")).tag(UUID?.none)
            ForEach(foods) { food in
                let label = food.packLabel ?? food.name
                let tied = foods.contains { $0.id != food.id && ($0.packLabel ?? $0.name) == label }
                Text(verbatim: tied ? label + " · " + food.detail : label).tag(Optional(food.id))
                    .disabled(!model.canLinkGroupedFood(food, to: ingredient, in: review.recipe))
            }
        }
        if typeSize.isAccessibilitySize {
            let value = selected.flatMap { $0.packLabel ?? $0.name } ?? tonightText("Not matched")
            journalStackedMenu(title, value: value, id: id) { picker.pickerStyle(.inline) }
        } else {
            picker.accessibilityIdentifier(id)
        }
    }

    @ViewBuilder private func productMemory(_ recipe: MealTemplate, ingredient: MealIngredient) -> some View {
        if let original = scope, let key = model.matchKey(recipe: recipe, ingredient: ingredient) {
            let stored = model.storedProduct(key)
            let next = model.rememberedCandidate(recipe: recipe, ingredient: ingredient)
            if let next, next != stored {
                Button {
                    Task { await updateProduct(recipe: recipe, ingredient: ingredient, key: key, original: original, previous: stored, next: next) }
                } label: {
                    Text(tonightText(stored == nil ? "Remember for this recipe" : "Change remembered product"))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
                .accessibilityIdentifier("tonight.remember." + ingredient.id.uuidString)
            }
            if let stored {
                Text(tonightText(next == stored ? "Remembered for this recipe" : "Review the remembered product against current stock."))
                    .font(.subheadline)
                Button {
                    Task { await updateProduct(recipe: recipe, ingredient: ingredient, key: key, original: original, previous: stored, next: nil) }
                } label: {
                    Text(tonightText("Forget remembered product"))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .accessibilityIdentifier("tonight.forget." + ingredient.id.uuidString)
            }
        }
    }
    @MainActor private func updateProduct(recipe: MealTemplate, ingredient: MealIngredient, key: RecipeProductMatch.Key,
                                          original: Scope, previous: RecipeProductMatch?, next: RecipeProductMatch?) async {
        guard scope == original, !pantryDiscovery || currentDiscoveryRead, let input = model.input, !applying else { return }
        preview = nil
        applying = true
        defer { applying = false }
        let packGeneration = packMemory.generation
        let authorized = { (next == nil || packMemory.generation == packGeneration) && scope == original && key.owner == original.adult.mealFeedbackOwner && key.pantryID == original.inventory }
        do {
            if next != nil {
                await refresh()
                guard model.input == input, model.rememberedCandidate(recipe: recipe, ingredient: ingredient) == next
                else { throw TonightMealModel.Failure.stale }
            }
            guard ledger.workspace == input.workspace, ledger.ready, !ledger.saving, !ledger.hasPendingSave else {
                throw TonightMealModel.Failure.stale
            }
            let memory = PantryDigestStore.shared.recipeProductMemory
            try memory.replace(previous, with: next,
                scope: .init(ledger: original.ledger, pantry: original.inventory, owner: key.owner), authorized: authorized)
            localProductGeneration = memory.generation
            if next == nil { model.clearSelectionAfterForgetting(key) }
            await refresh()
            if openRecipe?.id == recipe.id {
                requestedIngredient = IngredientAnchor(recipe: recipe.id, ingredient: ingredient.id)
            }
        } catch { message = tonightText("Refresh before reviewing this match.") }
    }
    @ViewBuilder private func followingMeals(after first: PantryMealMatcher.Review) -> some View {
        Text(tonightText("If you make the first meal")).font(.headline)
        Text(tonightText("The second meal uses the remaining pantry food. Its cost includes only extra packages beyond those needed for the first meal."))
            .font(.caption)
        if model.followingMeals.isEmpty {
            Text(tonightText("No other reviewed recipe uses this remainder yet. Check the ingredient matches in your recipe library."))
        }
        if !model.followingMeals.isEmpty { wordingLink(following: true) }
        let ordered = model.followingMeals.sorted { $0 == suggestedSecond && $1 != suggestedSecond }
        ForEach(ordered) { next in
            VStack(alignment: .leading, spacing: 6) {
                Text(next.recipe.title).font(.headline)
                if next == suggestedSecond { Text(mealExplanationText("Selected for local review")) }
                if let use = next.batchUse {
                    LabeledContent(tonightText("Would use from this batch"), value: ledgerQuantity(use.used))
                    LabeledContent(tonightText("Unreserved amount left afterward"), value: ledgerQuantity(use.remaining))
                        .accessibilityIdentifier("tonight.batch.secondRemaining." + next.id.uuidString)
                }
                if let minutes = next.recipe.leadTimeMinutes {
                    LabeledContent(tonightText("Reviewed preparation minutes"), value: minutes.formatted())
                } else {
                    Text(tonightText("Preparation time has not been reviewed."))
                }
                ForEach(Array(next.eligibility.softDifferences.enumerated()), id: \.offset) { _, issue in
                    Text(tonightIssue(issue))
                }
                ForEach(next.ingredients.filter { !$0.covered && $0.ingredient.checkedWithoutAmount != true }) { row in
                    LabeledContent(row.ingredient.name, value: ledgerQuantity(TonightMealModel.missingQuantity(row)))
                }
                if let input = model.input, let workspaceID = ledger.sourceWorkspaceID {
                    SecondMealPricesView(first: first, second: next, input: input, workspaceID: workspaceID,
                                         ledgerRevision: ledger.revision, pairingRevision: model.pairingRevision)
                }
            }.accessibilityElement(children: .contain)
                .accessibilityIdentifier("tonight.batch.second.\(next.id)")
        }
    }
    private func wordingLink(following: Bool) -> some View {
        MealChoiceWordingLink(refresh: {
            await refresh()
            return scope != nil && !model.failed && !applying
        }, makeSource: {
            guard let original = scope, let ledgerID = ledger.sourceWorkspaceID else { throw TonightMealModel.Failure.stale }
            return try MealChoiceSource.tonight(model, ledgerID: ledgerID, following: following,
                authorized: { scope == original && !applying }) { chosen in
                if following {
                    // This is hypothetical stock left after the first meal. Retain the ordinary second-meal comparison.
                    suggestedSecond = chosen
                } else {
                    beginChoice(chosen.recipe)
                }
            }
        })
    }

    private func recipeActionIssue(_ recipe: MealTemplate) -> DinnerPlanningError? {
        do {
            _ = try DinnerPlanningSource(recipe: recipe, workspace: ledger.workspace,
                                         hasPaidTools: membership.model?.hasPaidAccess == true,
                                         catalog: BundledDinnerRegistry.contains(recipe, in: DinnerPatternCatalog.patterns, workspace: ledger.workspace)
                                             ? DinnerPatternCatalog.patterns : nil)
            return nil
        } catch let error as DinnerPlanningError {
            return error
        } catch {
            return .stalePreview
        }
    }

    private func canChoose(_ review: PantryMealMatcher.Review) -> Bool {
        recipeActionIssue(review.recipe) == nil && model.canPlanFromPantry(review)
    }
    private func currentIdentity() -> CapturePrivateIdentity? { scope?.adult }
    @MainActor private func refresh() async {
        guard let original = scope, loadedScope == original, ledger.ready, !ledger.saving, !ledger.hasPendingSave else { return }
        guard !model.busy else { refreshQueued = true; return }
        refreshQueued = false
        readInterrupted = false
        guard model.batch == nil || model.batch?.originID == original.inventory else { return }
        let authorized = { scope == original && !Task.isCancelled }
        let completed = await DiscoveryRead.readLatest(scope: original, authorize: authorized, currentBasis: { currentPantryBasis }) {
            var readBasis: LedgerCanonicalPackStockEvidence.Basis?
            await model.refresh(authorize: authorized) {
                guard authorized(), await pickup.refreshPantryStock(waitForShelf: true), authorized(),
                      let context = try pickup.pantryReviewContext() else { throw TonightMealModel.Failure.unavailable }
                let workspace = ledger.workspace, revision = ledger.revision
                let sources: [TonightMealModel.Source] = pantryDiscovery ? [] : try await TonightRecipeLibrary.read(authorize: authorized)
                guard authorized(), workspace == ledger.workspace, revision == ledger.revision else { throw TonightMealModel.Failure.stale }
                let packs = try? packMemory.recent(.init(origin: original.inventory, identity: original.adult))
                var input = try TonightMealModel.input(workspace: workspace, ledgerRevision: revision, context: context, sources: sources,
                                                       confirmedPacks: packs)
                let owner = original.adult.mealFeedbackOwner
                input.feedbackOwner = owner
                if pantryDiscovery && model.batch == nil && !ledger.hasPendingLedgerDeletion && !ledger.hasPendingPantryProjection {
                    input.dinnerTaste = try? productMemoryStore.taste(original.tasteScope)
                }
                input.rememberedProducts = (try? PantryDigestStore.shared.recipeProductMemory.records(
                    .init(ledger: original.ledger, pantry: original.inventory, owner: owner), in: pantryDiscovery ? nil : workspace)) ?? []
                readBasis = input.basis
                return input
            }
            guard readBasis == model.input?.basis, !model.failed else { return nil }
            return readBasis
        }
        if scope == original, loadedScope == original, completed == nil, !model.busy {
            readInterrupted = true
        }
        if authorized() {
            discoveryRead = completed
            resumeRecount()
            if refreshQueued {
                refreshQueued = false
                Task { @MainActor in
                    guard scope == original, loadedScope == original else { return }
                    await refresh()
                }
            }
        }
    }

    private func resumeRecount() {
        guard let (route, revision) = savedRecount else { return }
        guard scope == route.scope, let links = route.links else { savedRecount = nil; return }
        guard currentDiscoveryRead, let basis = model.input?.basis, basis.inventoryRevision >= revision else { return }
        savedRecount = nil
        do {
            try model.restoreAfterRecount(links, savedRevision: revision)
            if route.returnToRecipe, discoveryRecipeID == nil, pantryDiscovery { discoveryRecipeID = links.recipe.id }
        } catch {
            // A later counter, changed source, or different scope keeps the fresh unresolved state.
        }
    }
    private var destinationZone: TimeZone {
        let zone = ledger.workspace.shops.first(where: { $0.id == destination })?.basis.timeZoneIdentifier
        return zone.flatMap(TimeZone.init(identifier:)) ?? .current
    }
    private typealias PinOwner = (scope: Scope, digest: String)
    private var pinOwner: PinOwner? {
        scope.map { (scope: $0, digest: $0.adult.mealFeedbackOwner) }
    }
    private func recipeFilter(for owner: PinOwner?) -> TonightMealModel.RecipeFilter {
        .init(query: query, pinnedOnly: pinnedOnly, pins: ledger.workspace.cookSoonPins, owner: owner?.digest)
    }
    private func recipePosition(_ id: UUID, in requested: RecipeSection? = nil) -> OpenRecipe? {
        let sections = model.recipeSections
        let section = requested ?? (sections.matches.contains { $0.id == id } ? .matches : .needsReview)
        let ranked = section == .matches ? sections.matches : sections.needsReview
        let rows = visibleRows(ranked, in: section, filter: recipeFilter(for: pinnedOnly ? pinOwner : nil))
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        return OpenRecipe(id: id, section: section, index: index)
    }
    private func visibleRows(_ ranked: [PantryMealMatcher.Review], in section: RecipeSection,
                             filter: TonightMealModel.RecipeFilter) -> [PantryMealMatcher.Review] {
        var rows = ranked.filter { $0.id != openRecipe?.id && filter.matches($0.recipe) }
        // Matching can move a recipe to the other section. Keep this disclosure in its current
        // list slot until it closes, while displaying its live stock and eligibility.
        if let openRecipe, openRecipe.section == section,
           let review = model.reviews.first(where: { $0.id == openRecipe.id }), review.recipe.matchesRecipeSearch(query) {
            rows.insert(review, at: min(openRecipe.index, rows.count))
        }
        return rows
    }
    @ViewBuilder private func pinButton(_ recipe: CookSoonPin.Recipe, as owner: PinOwner?) -> some View {
        if let owner {
            RecipePinButton(ledger: ledger, recipe: recipe, owner: owner.digest,
                            authorize: { scope == owner.scope })
        }
    }
    private func canLinkProducts(for recipe: MealTemplate) -> Bool {
        guard let scope, let input = model.input, input.workspace == ledger.workspace,
              let context = try? pickup.pantryReviewContext(), context.dinnerBasis == input.basis,
              let match = currentChoiceReview(recipe) else { return false }
        return TonightPlanChoice.canLinkProducts(match: match, basis: input.basis, destination: destination,
            workspace: ledger.workspace, pickup: pickup, identity: scope.adult, reservedFoods: context.reservedFoods)
    }

    private func currentChoiceReview(_ recipe: MealTemplate) -> PantryMealMatcher.Review? {
        if pantryDiscovery {
            return model.pantryIdeas.first { $0.review.recipe == recipe && $0.readiness != .needsReview }?.review
        }
        return model.reviews.first { $0.recipe == recipe }
    }

    private func beginChoice(_ recipe: MealTemplate) {
        linkedReceipt = nil
        appliedRecipeID = nil
        closeRecipe()
        plannedDate = Date()
        choosing = recipe
        newShopCurrency = .groceryDefault()
        includeMatchedProducts = true
        destination = ledger.workspace.selectedShopID
        preview = nil
        message = nil
        requestedSection = .destination
    }

    @MainActor private func prepareChoice(_ recipe: MealTemplate) async {
        guard let original = model.input, let originalScope = scope else { return }
        let matches = model.matches[recipe.id, default: [:]]
        let selectedDestination = destination, selectedPreference = includeMatchedProducts
        let selectedCurrency = newShopCurrency
        let includeProducts = selectedPreference && canLinkProducts(for: recipe)
        await refresh()
        guard choosing == recipe, destination == selectedDestination, includeMatchedProducts == selectedPreference,
              destination != nil || newShopCurrency == selectedCurrency else { return }
        do {
            guard scope == originalScope else { throw TonightMealModel.Failure.unavailable }
            try model.assertCurrent(original, recipe: recipe, matches: matches)
            guard let review = currentChoiceReview(recipe), canChoose(review) else { throw TonightMealModel.Failure.stale }
            preview = try TonightPlanChoice.prepare(match: review, pantryBasis: original.basis,
                destinationShopID: destination, newShopTitle: newTitle, newShopCurrency: newShopCurrency, ledger: ledger, pickup: pickup,
                plannedDate: plannedDate, includeMatchedProducts: includeProducts, isCatalog: model.isBundledRecipe(recipe), hasPaidTools: membership.model?.hasPaidAccess == true, currentIdentity: currentIdentity)
            requestedSection = .review
        } catch DinnerPlanningError.paidAccessRequired {
            preview = nil
            message = dinnerText("This assisted tool requires paid access. Manual dinner editing remains available.")
        } catch { preview = nil; message = tonightText("The recipe, preferences, pantry or destination changed. Review the current information again.") }
    }
    @MainActor private func apply(_ review: TonightPlanChoice.Review) async {
        guard !applying, let startingScope = scope else { return }
        applying = true
        let ok = await TonightPlanChoice.apply(review, ledger: ledger, pickup: pickup,
            currentPaidAccess: { membership.model?.hasPaidAccess == true }, currentIdentity: currentIdentity)
        applying = false
        guard scope == startingScope else { return }
        if ok {
            if case .choose(let meal) = review.preview.proposal.changes.first, pantryDiscovery || meal.pantryProducts != nil {
                linkedReceipt = (review.preview.proposal.shopID, meal.occurrenceID, startingScope.adult.actorID, meal.pantryProducts != nil)
            }
            appliedRecipeID = review.recipe.id
            preview = nil; choosing = nil; message = tonightText("One dinner was added to your pickup.")
            requestedSection = .saved
            await refresh()
        }
        else { message = tonightText("Dinner was not confirmed. Review changed information or retry the pending save.") }
    }
}

func tonightIssue(_ issue: MealEligibilityPolicy.Issue) -> String {
    switch issue {
    case .excluded(let term): tonightText("Excluded ingredient") + ": " + term
    case .disliked(let term): tonightText("Preference difference") + ": " + term
    case .appliancesUnavailable(let items): tonightText("Unavailable appliances") + ": " + items.joined(separator: ", ")
    case .brandMismatch: tonightText("Brand preferences differ.")
    case .durationAboveLimit: dinnerText("Total preparation time exceeds your available time.")
    case .durationUnknown: dinnerText("Total elapsed preparation time is unknown.")
    case .effortAboveLimit: tonightText("Preparation effort exceeds your preference.")
    case .ingredientsUnknown: tonightText("Ingredient details need review for your restrictions.")
    case .appliancesUnknown: tonightText("Required appliances have not been reviewed.")
    case .brandsUnknown: tonightText("Brand details have not been reviewed.")
    case .effortUnknown: tonightText("Preparation effort has not been reviewed.")
    }
}
