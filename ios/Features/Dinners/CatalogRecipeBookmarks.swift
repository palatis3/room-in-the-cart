import CoreDomain
import SwiftUI

func bookmarkText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "CatalogRecipeBookmarks")
}

private struct BookmarkScope: Equatable {
    let adult: CapturePrivateIdentity
    let workspace: UUID
    let generation: UUID
}

@MainActor private struct BookmarkAccess: DynamicProperty {
    @EnvironmentObject var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    var scope: BookmarkScope? {
        guard scene == .active, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              ledger.ready, !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection,
              household.projection?.grantId == nil, let workspace = ledger.sourceWorkspaceID,
              let adult = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return BookmarkScope(adult: adult, workspace: workspace, generation: access.generation)
    }

    func bookmarks(for origin: BookmarkScope) -> [CatalogRecipeBookmark] {
        guard scope == origin else { return [] }
        return ledger.workspace.catalogRecipeBookmarks.filter { $0.owner == origin.adult.mealFeedbackOwner }
    }
}

struct CatalogRecipeBookmarkButton: View {
    let recipe: MealTemplate
    private let saveTitle: String?
    private var access = BookmarkAccess()
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var removeFor: CatalogRecipeBookmark?
    @State private var removed: CatalogRecipeBookmark?
    @State private var notice: String?
    @State private var saving = false

    init(recipe: MealTemplate, saveTitle: String? = nil) {
        self.recipe = recipe
        self.saveTitle = saveTitle
    }

    var body: some View {
        content.onChange(of: access.scope) { _, _ in notice = nil; removeFor = nil; removed = nil }
    }

    @ViewBuilder private var content: some View {
        if let origin = access.scope {
            let reference = CatalogRecipeBookmark(owner: origin.adult.mealFeedbackOwner, recipeID: recipe.id, revision: recipe.revision)
            let saved = access.ledger.workspace.catalogRecipeBookmarks.contains(reference)
            let current = BundledDinnerRegistry.contains(recipe, in: DinnerPatternCatalog.patterns, workspace: access.ledger.workspace)
            if current || ((saved || removed == reference) && reference.recipe(in: DinnerPatternCatalog.readableEditions, workspace: access.ledger.workspace) == recipe) {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if saved { removeFor = reference }
                        else { Task { await change(reference, origin: origin, removing: false) } }
                    } label: {
                        let action = saved ? bookmarkText("Bookmarked") : removed == reference
                            ? bookmarkText("Undo removal") : (saveTitle ?? bookmarkText("Bookmark idea"))
                        Group {
                            if typeSize.isAccessibilitySize {
                                Text(verbatim: action)
                            } else {
                                HStack(spacing: 7) {
                                    Image(systemName: saved ? "bookmark.fill" : removed == reference ? "arrow.uturn.backward" : "bookmark")
                                        .accessibilityHidden(true)
                                    Text(verbatim: action)
                                }
                            }
                        }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        .lineLimit(nil).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.borderless)
                        .accessibilityAddTraits(saved ? [.isSelected] : [])
                        .accessibilityValue(Text(verbatim: recipe.title))
                        .accessibilityHint(saved ? bookmarkText("Remove this idea from Bookmarked ideas.") : bookmarkText("Keep the original recipe privately without planning a dinner or using a favorite."))
                        .accessibilityIdentifier("dinner.bookmark." + recipe.id.uuidString)
                        .disabled(saving || access.ledger.saving || access.ledger.hasPendingSave)
                        .confirmationDialog(bookmarkText("Remove this bookmark?"), isPresented: Binding(
                            get: { removeFor == reference }, set: { if !$0 { removeFor = nil } }
                        ), titleVisibility: .visible) {
                            Button(bookmarkText("Remove from Bookmarked ideas"), role: .destructive) {
                                Task { await change(reference, origin: origin, removing: true) }
                            }
                            Button(ledgerText("Cancel"), role: .cancel) {}
                        }
                    if let notice {
                        Text(verbatim: notice).font(.footnote).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if notice != nil && access.ledger.hasPendingSave {
                        LedgerSaveStatus(model: access.ledger, showsLastSave: false)
                    }
                }
            } else if saveTitle != nil {
                Text(bookmarkText("This recipe version is unavailable.")).foregroundStyle(Theme.secondary)
            }
        } else if saveTitle != nil {
            Text(publicDinnerText("Open your private workspace to save this recipe."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    @MainActor private func change(_ reference: CatalogRecipeBookmark, origin: BookmarkScope, removing: Bool) async {
        guard !saving, access.scope == origin else { return }
        saving = true
        defer { saving = false }
        let ledger = access.ledger
        let success = await ledger.change(key: "catalog-bookmark-" + recipe.id.uuidString,
            reviewedPantryBasis: nil, authorize: { access.scope == origin }) { workspace in
                if removing { try workspace.removeCatalogRecipe(reference, owner: origin.adult.mealFeedbackOwner) }
                else if removed == reference {
                    try workspace.restoreCatalogRecipe(reference, owner: origin.adult.mealFeedbackOwner,
                                                       readableCatalog: DinnerPatternCatalog.readableEditions)
                } else { try workspace.saveCatalogRecipe(recipe, owner: origin.adult.mealFeedbackOwner, currentCatalog: DinnerPatternCatalog.patterns) }
            }
        guard access.scope == origin else { return }
        if success { removed = removing ? reference : nil }
        notice = success ? bookmarkText(removing ? "Removed from Bookmarked ideas." : "Saved privately in Dinners → Bookmarked ideas.") :
            (ledger.error ?? bookmarkText("Couldn’t save this change. Try again."))
        UIAccessibility.post(notification: .announcement, argument: notice)
    }
}

struct SavedCatalogRecipesLink: View {
    private var access = BookmarkAccess()

    private func detail(_ count: Int) -> String {
        switch count {
        case 0: bookmarkText("Keep dinner ideas here for later.")
        case 1: bookmarkText("1 dinner idea saved privately")
        default: String(format: bookmarkText("%lld dinner ideas saved privately"), locale: .current, Int64(count))
        }
    }

    var body: some View {
        if let origin = access.scope {
            let count = access.ledger.saving || access.ledger.hasPendingSave ? 0 : access.bookmarks(for: origin).count
            NavigationLink {
                SavedCatalogRecipesView(origin: origin)
            } label: {
                WorkingRouteLabel(bookmarkText("Bookmarked ideas"), detail: detail(count),
                                  systemImage: count > 0 ? "bookmark.fill" : "bookmark")
            }.privacySensitive().accessibilityIdentifier("dinner.savedRecipes")
            NavigationLink {
                if access.scope == origin {
                    PublicDinnerCatalog().id(origin.generation)
                } else {
                    Text(bookmarkText("Reopen Bookmarked ideas in your private workspace."))
                }
            } label: {
                WorkingRouteLabel(publicDinnerText("Original recipes"),
                                  detail: publicDinnerText("Find a recipe by title or ingredient."), systemImage: "book")
            }.accessibilityIdentifier("dinner.originalRecipes")
        }
    }
}

private struct SavedCatalogRecipesView: View {
    let origin: BookmarkScope
    private var access = BookmarkAccess()
    @State private var removeUnavailable: CatalogRecipeBookmark?
    @State private var opened: CatalogRecipeBookmark?
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize

    init(origin: BookmarkScope) { self.origin = origin }

    var body: some View {
        Group {
            if access.scope == origin {
                let rows = access.bookmarks(for: origin)
                let visible = rows.filter { reference in
                    if query.isEmpty { return true }
                    guard let recipe = reference.recipe(in: DinnerPatternCatalog.readableEditions,
                                                        workspace: access.ledger.workspace) else { return false }
                    return PublicDinnerLink(recipe: recipe)?.matches(query) ?? recipe.matchesRecipeSearch(query)
                }
                JournalList {
                    if rows.isEmpty {
                        Section {
                            DinnerBanner(bookmarkText("Your recipe shelf"),
                                         detail: bookmarkText("Bookmark an idea to keep the original ingredients and steps here."), pose: .book)
                                .listRowInsets(EdgeInsets())
                        }
                    } else {
                        if rows.count > 1 || !query.isEmpty {
                            Section {
                                PrivateRecipeSearchField(query: $query, identifier: "dinner.bookmarkSearch")
                                    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 8))
                            }
                        }
                        Section {
                            if visible.isEmpty {
                                Text(tonightText("No matching recipes")).foregroundStyle(Theme.secondary)
                                Button(pantryMealText("Clear search")) { query = "" }
                            }
                            ForEach(visible.reversed(), id: \.self) { reference in
                                if let recipe = reference.recipe(in: DinnerPatternCatalog.readableEditions, workspace: access.ledger.workspace) {
                                    Button { opened = reference } label: {
                                        HStack(spacing: 12) {
                                            if !typeSize.isAccessibilitySize, pantryMealHasPhoto(recipe, bundled: true) {
                                                MealPhoto(height: 72).frame(width: 72)
                                            }
                                            VStack(alignment: .leading, spacing: 6) {
                                                Text(verbatim: recipe.title).font(Theme.editorialFont(.title3))
                                                    .fixedSize(horizontal: false, vertical: true)
                                                MealFacts(recipe: recipe)
                                            }.frame(maxWidth: .infinity, alignment: .leading)
                                            Image(systemName: "chevron.forward").font(.footnote.bold())
                                                .foregroundStyle(Theme.action).accessibilityHidden(true)
                                        }.multilineTextAlignment(.leading).padding(.vertical, 5)
                                            .frame(minHeight: 44).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("dinner.savedRecipe." + recipe.id.uuidString)
                                } else {
                                    VStack(alignment: .leading) {
                                        Text(bookmarkText("This recipe version is unavailable."))
                                        Button(bookmarkText("Remove from Bookmarked ideas")) { removeUnavailable = reference }
                                            .buttonStyle(.borderless).frame(minHeight: 44)
                                    }
                                }
                            }
                        } header: {
                            DinnerSectionTitle(bookmarkText("Saved privately"), symbol: "bookmark.fill")
                        }
                    }
                    Section {
                        NavigationLink { TonightEntry(pantryDiscovery: true) } label: {
                            WorkingRouteLabel(bookmarkText("Browse dinner ideas"), systemImage: "fork.knife")
                        }
                    } footer: {
                        Text(bookmarkText("A bookmark leaves your favorites, dinner dates and shopping list unchanged."))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if access.ledger.hasPendingSave || access.ledger.error != nil {
                        LedgerSaveStatus(model: access.ledger, showsLastSave: false)
                    }
                }
                    .scrollDismissesKeyboard(.interactively)
                    .confirmationDialog(bookmarkText("Remove this bookmark?"), isPresented: Binding(
                        get: { removeUnavailable != nil }, set: { if !$0 { removeUnavailable = nil } }
                    ), titleVisibility: .visible, presenting: removeUnavailable) { reference in
                        Button(bookmarkText("Remove from Bookmarked ideas"), role: .destructive) {
                            Task {
                                _ = await access.ledger.change(key: "remove-unavailable-bookmark", reviewedPantryBasis: nil,
                                    authorize: { access.scope == origin }) { workspace in
                                        try workspace.removeCatalogRecipe(reference, owner: origin.adult.mealFeedbackOwner)
                                    }
                            }
                        }
                        Button(ledgerText("Cancel"), role: .cancel) {}
                    }
            } else { Text(bookmarkText("Reopen Bookmarked ideas in your private workspace.")) }
        }.navigationTitle(bookmarkText("Bookmarked ideas")).privacySensitive()
            .onChange(of: access.scope) { _, _ in query = "" }
            .navigationDestination(item: $opened) { reference in
                SavedCatalogRecipeDestination(origin: origin, reference: reference)
            }
    }
}

private struct SavedCatalogRecipeDestination: View {
    let origin: BookmarkScope
    let reference: CatalogRecipeBookmark
    private var access = BookmarkAccess()

    init(origin: BookmarkScope, reference: CatalogRecipeBookmark) {
        self.origin = origin
        self.reference = reference
    }

    var body: some View {
        if access.scope == origin, reference.owner == origin.adult.mealFeedbackOwner,
           let recipe = reference.recipe(in: DinnerPatternCatalog.readableEditions, workspace: access.ledger.workspace) {
            TonightEntry(pantryDiscovery: true, savedCatalogRecipe: recipe)
        } else { Text(bookmarkText("This recipe version is unavailable.")) }
    }
}

struct SavedCatalogRecipeDetail: View {
    let recipe: MealTemplate
    let idea: TonightMealModel.PantryIdea?
    let currentEdition: Bool
    let checkPantry: () -> Void
    @EnvironmentObject private var ledger: LedgerModel
    @State private var planning = false
    @State private var checkedSteps = Set<Int>()
    @AccessibilityFocusState private var focusedStep: Int?
    @AccessibilityFocusState private var titleFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    private var pinPlan: Bool { !typeSize.isAccessibilitySize && heightClass != .compact }
    private var plan: some View {
        Button(dinnerText("Plan this dinner")) { planning = true }
            .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.bookmark.plan")
    }

    var body: some View {
        ScrollViewReader { scroll in
            recipeContent(scroll)
        }
    }

    private func recipeContent(_ scroll: ScrollViewProxy) -> some View {
        let preferences = MealEligibilityPolicy.evaluate(profile: ledger.workspace.dinnerPlanning.privateMealPreferences, template: recipe)
        let steps = recipe.recipeSteps ?? []
        return JournalList(sectionSpacing: 14) {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: recipe.title).marketJournalTitle(.title).fixedSize(horizontal: false, vertical: true)
                        .accessibilityFocused($titleFocused)
                    MealFacts(recipe: recipe)
                    if pantryMealHasPhoto(recipe, bundled: currentEdition) {
                        MealPhoto(height: 132)
                    }
                    if !preferences.blocked.isEmpty {
                        Text(dinnerText("Review ingredient and appliance details against your meal preferences."))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        PantryMealStatusView(idea: idea)
                    }
                    MealReadingActions(recipe: recipe, showsBookmark: true, hasSteps: !steps.isEmpty,
                                       scroll: scroll, identifier: "dinner.bookmark.viewMethod") { focusedStep = 0 }
                }.id(MealReadingAnchor.summary)
                if idea != nil {
                    Button(bookmarkText("Review pantry amounts"), action: checkPantry)
                        .frame(minHeight: 44)
                }
            }
            Section {
                ForEach(recipe.ingredients) { ingredient in
                    MealIngredientLine(ingredient: ingredient)
                }
            } header: {
                DinnerSectionTitle(pantryMealText("Ingredients"), symbol: "list.bullet")
            }
            Section {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    MealInstructionRow(index: index, instruction: step.instruction, checked: $checkedSteps)
                        .id(MealReadingAnchor.step(index))
                        .accessibilityFocused($focusedStep, equals: index)
                        .accessibilityIdentifier("dinner.bookmark.step." + String(index))
                }
                if !steps.isEmpty {
                    MealReturnToRecipe(scroll: scroll, complete: checkedSteps.count == steps.count) { titleFocused = true }
                }
            } header: {
                MealMethodHeading(total: steps.count, checked: checkedSteps.count)
            }
            Section {
                if currentEdition && !preferences.eligible {
                    NavigationLink(tonightText("Private meal preferences")) { PrivateMealPreferencesEntry(ledger: ledger) }
                } else if currentEdition {
                    if !pinPlan { plan }
                } else {
                    Text(bookmarkText("You can read this edition. Open the latest version in What can I make? to plan it."))
                }
            }
        }.navigationTitle(bookmarkText("Bookmarked ideas"))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pinPlan && currentEdition && preferences.eligible {
                    plan.padding(.horizontal).padding(.vertical, 8).background(.bar)
                }
            }
            .onChange(of: recipe) { _, _ in checkedSteps = [] }
            .sheet(isPresented: $planning) { NavigationStack { SavedDinnerHandoffView(recipe: recipe, isCatalog: true) } }
    }
}
