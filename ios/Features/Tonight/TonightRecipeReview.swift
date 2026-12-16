import SwiftUI
import CoreDomain
import RecordArchive

/// Show a pasted ordinal just once beside the review's own step number.
/// Keep the source, decimal measurements and nonmatching numbers intact.
func dinnerStepBody(_ instruction: String, number: Int) -> String {
    for prefix in ["\(number).", "\(number))"] {
        guard instruction.hasPrefix(prefix) else { continue }
        let suffix = instruction.dropFirst(prefix.count)
        guard suffix.first?.isWhitespace == true else { continue }
        let body = suffix.drop(while: { $0.isWhitespace })
        if !body.isEmpty { return String(body) }
    }
    return instruction
}

/// Explicitly approves numeric facts from a source. The original imported text
/// remains in Records. Reusable dinners have their own allowance.
struct TonightRecipeReview: View {
    @ObservedObject var ledger: LedgerModel
    let source: TonightMealModel.Source?
    var template: MealTemplate? = nil
    var pasteEntry = false
    var startsWithExample = false
    @State private var sourceText = ""
    @State private var pastedText: String?
    @State private var familySource: RecipeSourceEvidence?
    @State private var sourceInstructions = ""
    @State private var lineReview = FamilyRecipeLineReview()
    let currentIdentity: @MainActor () -> CapturePrivateIdentity?
    var matchSavedRecipe: ((MealTemplate) -> Void)? = nil
    var canCookSaved: (() -> Bool)? = nil
    var pendingImport: (@MainActor () -> Bool)? = nil
    var opensShopping = false
    @State private var addedGroceries = false
    @Environment(\.dismiss) private var dismiss
    @State private var identity: CapturePrivateIdentity?
    @State private var origin: UUID?
    @State private var original: LedgerWorkspace?
    @State private var title = ""
    @State private var servings = ""
    @State private var minutes = ""
    @State private var ingredients: [Ingredient] = []
    @State private var initialSourceRows: [MealIngredient] = []
    @State private var details = ""
    @State private var appliances = ""
    @State private var brands = ""
    @State private var detailsReviewed = false
    @State private var appliancesReviewed = false
    @State private var brandsReviewed = false
    @State private var effort: MealEffort?
    @State private var candidate: MealTemplate?
    @State private var editingReviewedField: String?
    @State private var savedRecipe: MealTemplate?
    @State private var replacingFavoriteID: String?
    @State private var savedDinnerDestination: SavedDinnerHandoffLink.Destination?
    @State private var showRestrictions = false
    @AccessibilityFocusState private var savedHeadingFocused: Bool
    @AccessibilityFocusState private var focusedSourceLine: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var error: String?
    @State private var invalidServings = false
    @State private var invalidAmountID: UUID?
    @State private var invalidInput: (field: String, message: String)?
    @FocusState private var focusedInput: String?
    @State private var busy = false
    @State private var confirmDiscard = false
    @State private var initialDraft: RecipeDraft?

    private struct Ingredient: Identifiable, Equatable {
        var id = UUID()
        var name = ""
        var amount = ""
        var unit: UnitOfMeasure = .count
        var sourceLineID: Int?
        var originalWording: String?
        var originalQuantity: Quantity?
        var checkedWithoutAmount = false
        init() {}
        init(_ row: MealIngredient) {
            id = row.id; name = row.name; unit = row.quantity?.unit ?? .count
            amount = row.quantity?.amount.description ?? ""
            originalQuantity = row.quantity
            originalWording = row.originalWording; checkedWithoutAmount = row.checkedWithoutAmount == true
        }
        @MainActor var positiveQuantity: Quantity? {
            guard let quantity = try? DinnerEntry.quantity(amount, unit: unit, preserving: originalQuantity), quantity.amount > .zero else { return nil }
            return quantity
        }
    }

    /// Compare the actual form values, including an unfinished amount like "1/".
    /// Review, validation and keyboard state alone never change the draft.
    private struct RecipeDraft: Equatable {
        let title, servings, minutes, instructions: String
        let ingredients: [Ingredient]
        let details, appliances, brands: String
        let detailsReviewed, appliancesReviewed, brandsReviewed: Bool
        let effort: MealEffort?
    }

    private var draft: RecipeDraft {
        RecipeDraft(title: title, servings: servings, minutes: minutes, instructions: sourceInstructions,
                    ingredients: ingredients, details: details, appliances: appliances, brands: brands,
                    detailsReviewed: detailsReviewed, appliancesReviewed: appliancesReviewed,
                    brandsReviewed: brandsReviewed, effort: effort)
    }

    private var authorized: Bool {
        identity != nil && currentIdentity() == identity && ledger.sourceWorkspaceID == origin
    }
    private var isNewManualRecipe: Bool { source == nil && template == nil && !pasteEntry }
    private var editingExistingRecipe: Bool { template != nil || source != nil }

    private var hasUnsavedRecipe: Bool {
        guard savedRecipe == nil, authorized else { return false }
        if pasteEntry { return !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if let initialDraft { return draft != initialDraft }
        guard isNewManualRecipe else { return false }
        func hasText(_ text: String) -> Bool { text.contains { !$0.isWhitespace } }
        return [title, servings, minutes, sourceInstructions].contains(where: hasText)
            || detailsReviewed || appliancesReviewed || brandsReviewed || effort != nil
            || ingredients.contains { hasText($0.name) || hasText($0.amount) || $0.unit != .count || $0.checkedWithoutAmount }
    }

    private func cancel() {
        guard !busy else { return }
        if hasUnsavedRecipe { confirmDiscard = true } else { dismiss() }
    }

    // Preserve imported links and timers on structured steps. Plain native instructions can be entered or revised here.
    private var editsPlainSteps: Bool {
        source == nil && template?.recipeSteps?.contains(where: \.hasReviewedDetails) != true
    }

    private var needsFavoriteSwap: Bool {
        guard let original, template.map(original.mealTemplates.contains) != true else { return false }
        return !original.hasRoomForFavorite
    }
    private var replacingFavorite: DinnerFavorite? {
        original?.dinnerFavorites.first { $0.id == replacingFavoriteID }
    }
    private var screenTitle: String {
        if savedRecipe != nil { return tonightText("Recipe saved") }
        if candidate != nil { return tonightText("recipe.review.screenTitle") }
        if pasteEntry { return familySource == nil ? dinnerText("Paste a recipe") : tonightText("Review a recipe") }
        if template != nil { return tonightText("Edit recipe") }
        if source != nil { return tonightText("Review a recipe") }
        return tonightText("Enter a recipe")
    }

    var body: some View {
        ScrollViewReader { scroll in form(scroll) }
            .sheet(item: $savedDinnerDestination) { destination in
                if authorized, let savedRecipe {
                    SavedDinnerHandoffLink.screen(savedRecipe, destination)
                }
            }
    }

    private func form(_ scroll: ScrollViewProxy) -> some View {
        Group {
            if !authorized { Text(tonightText("Unlock your private workspace to review tonight’s meals.")) }
            else {
                WorkingForm {
                    if let savedRecipe {
                        savedSummary(savedRecipe, scroll: scroll)
                    } else if let candidate {
                        reviewedRecipe(candidate)
                    } else if pasteEntry && familySource == nil {
                        pasteForm(scroll)
                    } else {
                        recipeEditor(scroll)
                    }
                    if let error {
                        Text(verbatim: error).foregroundStyle(Theme.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if ledger.saving || ledger.hasPendingSave || ledger.error != nil {
                        LedgerSaveStatus(model: ledger, showsLastSave: false) {
                            if let candidate { confirmSaved(candidate) }
                        }
                    } else {
                        Text(ledgerText("Local to this iPhone")).font(.footnote)
                    }
                }
                .textFieldStyle(WorkingInputStyle())
                .onChange(of: candidate != nil) { _, reviewing in
                    if reviewing {
                        if let field = editingReviewedField {
                            scroll.scrollTo(reviewAnchor(for: field), anchor: .center)
                            editingReviewedField = nil
                        } else {
                            scroll.scrollTo(reviewAnchor(for: "title"), anchor: .top)
                        }
                    } else if let field = editingReviewedField {
                        advance(to: field, using: scroll)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if focusedInput != nil || (editingReviewedField != nil && candidate == nil) {
                        HStack {
                            if focusedInput == "pastedSource" {
                                reviewPasteButton(scroll)
                            } else if editingReviewedField != nil {
                                Button(tonightText("Review changes")) { review(scroll) }
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("tonight.recipe.reviewChanges")
                            } else if let nextInput {
                                Button { advance(to: nextInput, using: scroll) } label: {
                                    ViewThatFits(in: .horizontal) {
                                        Text(tonightText("Next")).fixedSize()
                                        Image(systemName: "arrow.forward")
                                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .accessibilityLabel(tonightText("Next"))
                                .accessibilityIdentifier("tonight.recipe.keyboardNext")
                            }
                            Spacer()
                            if focusedInput != nil {
                                Button { focusedInput = nil } label: {
                                    Text(ledgerText("Done")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                                }
                                .accessibilityIdentifier("tonight.recipe.keyboardDone")
                            }
                        }
                        .font(.body.weight(.semibold))
                        .padding(.horizontal)
                        .background(.bar)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .disabled(busy)
            }
        }.navigationTitle(screenTitle)
            .navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
            .interactiveDismissDisabled(hasUnsavedRecipe || busy)
            .alert(tonightText(editingExistingRecipe ? "Discard changes to this recipe?" : "Discard this unsaved recipe?"),
                   isPresented: $confirmDiscard) {
                Button(tonightText("Keep editing"), role: .cancel) {}
                Button(editingExistingRecipe ? dinnerText("Discard changes") : tonightText("Discard recipe"),
                       role: .destructive) { dismiss() }
            } message: {
                if addedGroceries { Text(recipeShopText("Groceries you added will stay on your list.")) }
            }
            .toolbar {
                if savedRecipe == nil || !authorized {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(addedGroceries ? ledgerText("Done") : tonightText("Cancel"), action: cancel)
                            .disabled(busy)
                            .accessibilityIdentifier("tonight.recipe.cancel")
                    }
                }
            }
            .onAppear {
                guard identity == nil else { return }
                // Capture the prefilled values once. Parsing an import again would generate new row IDs.
                defer {
                    if editingExistingRecipe || startsWithExample { initialDraft = draft }
                }
                identity = currentIdentity(); origin = ledger.sourceWorkspaceID; original = ledger.workspace
                title = template?.title ?? source?.recipe.title ?? ""
                if let template {
                    sourceInstructions = template.recipeSteps?.map(\.instruction).joined(separator: "\n") ?? ""
                    servings = ledgerAmountInput(template.servings)
                    minutes = template.leadTimeMinutes.map(String.init) ?? ""
                    ingredients = template.ingredients.map(Ingredient.init)
                    let facts = template.eligibilityEvidence
                    detailsReviewed = facts?.reviewedIngredientDetails != nil; details = facts?.reviewedIngredientDetails?.joined(separator: "\n") ?? ""
                    appliancesReviewed = facts?.requiredAppliances != nil; appliances = facts?.requiredAppliances?.joined(separator: "\n") ?? ""
                    brandsReviewed = facts?.brands != nil; brands = facts?.brands?.joined(separator: "\n") ?? ""
                    effort = facts?.effort
                    return
                }
                if let source, source.recipe.ingredients.count > 200 {
                    ingredients = []; error = tonightText("This source exceeds the supported recipe size. Review a smaller recipe in History before continuing.")
                } else if let source {
                    servings = source.recipe.suggestedServings?.description ?? ""
                    initialSourceRows = source.recipe.ingredients.map(ImportedRecipe.ingredientDraft)
                    ingredients = initialSourceRows.map(Ingredient.init)
                    if opensShopping, !servings.isEmpty, !ingredients.isEmpty,
                       ingredients.allSatisfy({ $0.positiveQuantity != nil }) {
                        review(scroll)
                    }
                } else if startsWithExample {
                    title = tonightText("Tomato pasta")
                    ingredients = [tonightText("Pasta"), tonightText("Tomatoes")].map { name in
                        var row = Ingredient()
                        row.name = name
                        return row
                    }
                } else { ingredients = [Ingredient()] }
            }
    }

    @ViewBuilder private func savedSummary(_ savedRecipe: MealTemplate, scroll: ScrollViewProxy) -> some View {
        Section {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 7) {
                    Label(ledgerText("Saved on this iPhone"), systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        .accessibilityFocused($savedHeadingFocused)
                        .accessibilityIdentifier("tonight.recipe.saved")
                    Text(verbatim: savedRecipe.title).marketJournalTitle(.title2)
                    MealFacts(recipe: savedRecipe)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if !typeSize.isAccessibilitySize { DinnerPear(.checked, size: 64) }
            }.dinnerPaper(DinnerTint.sage)
                .listRowInsets(EdgeInsets())
                .id("savedHeading")
            if let notes = retainedNotes(savedRecipe) { recipeNotes(notes) }
            if let matchSavedRecipe {
                Button(tonightText("Check this recipe against My Pantry")) {
                    guard authorized, ledger.workspace.mealTemplates.contains(savedRecipe) else { return }
                    matchSavedRecipe(savedRecipe)
                    dismiss()
                }
                .accessibilityIdentifier("tonight.recipe.returnToMatches")
            }
            if addedGroceries {
                Label(recipeShopText("Recipe saved. Your groceries are on the list."), systemImage: "basket.fill")
                    .foregroundStyle(Theme.action)
                Button(dinnerText("Plan this dinner")) { savedDinnerDestination = .plan }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.planSaved")
            } else {
                SavedDinnerHandoffLink.actions { savedDinnerDestination = $0 }
            }
            if let canCookSaved, canCookSaved(), ledger.workspace.favoriteTemplates.contains(savedRecipe),
               savedRecipe.recipeSteps?.isEmpty == false {
                NavigationLink {
                    ReusableDinnerCookingEntry(ledger: ledger, recipe: savedRecipe) {
                        authorized && canCookSaved() && ledger.workspace.favoriteTemplates.contains(savedRecipe)
                    }
                } label: {
                    WorkingRouteLabel(recordsText("Cook this recipe"), systemImage: "frying.pan")
                }.accessibilityIdentifier("tonight.recipe.cookSaved")
            }
            Button(ledgerText("Done")) { dismiss() }.frame(minHeight: 44)
                .accessibilityIdentifier("tonight.recipe.done")
        }
        .onAppear {
            scroll.scrollTo("savedHeading", anchor: .top)
            savedHeadingFocused = true
        }
    }

    @ViewBuilder private func reviewedRecipe(_ candidate: MealTemplate) -> some View {
        Section {
            editableFact(ledgerText("Dinner title"), value: candidate.title, field: "title") {
                Text(verbatim: candidate.title).font(Theme.editorialFont(.title2, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let template, original?.mealTemplates.contains(template) != true {
                Text(tonightText("This saves a reviewed Free copy. The accepted recipe and previously chosen dinners keep their original facts."))
            }
            reviewedFact(ledgerText("Servings"), amountText(candidate.servings), field: "servings")
            if let minutes = candidate.leadTimeMinutes {
                reviewedFact(tonightText("Preparation time"), Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes])),
                             field: "minutes", identifier: "tonight.recipe.reviewedMinutes")
            }
        }
        Section {
            ForEach(candidate.ingredients) { ingredient in
                let field = ingredient.quantity == nil ? "ingredient-\(ingredient.id)" : ingredient.id.uuidString
                reviewedFact(ingredient.name, ingredient.reviewedAmountLabel, field: field)
            }
        } header: {
            DinnerSectionTitle(ledgerText("Ingredients"), symbol: "list.bullet")
        }
        if (pasteEntry || source != nil) && template == nil {
            RecipeShoppingReview(recipe: candidate, ledger: ledger, authorize: {
                authorized && pendingImport?() != false && self.candidate == candidate
            }, verifySource: {
                if let source, pendingImport == nil {
                    let current = try await TonightRecipeLibrary.read(authorize: { authorized })
                    guard current.contains(source) else { throw TonightMealModel.Failure.recipeChanged }
                }
            }, didAdd: { workspace in
                guard authorized, original?.mealTemplates == workspace.mealTemplates,
                      original?.dinnerPlanning == workspace.dinnerPlanning else { return }
                original = workspace
                addedGroceries = true
            })
            .id(candidate.id)
        }
        if candidate.sourceEvidence != nil || candidate.recipeSteps?.isEmpty == false {
            Section {
                if let instructions = candidate.recipeSteps?.map(\.instruction).joined(separator: "\n"), !instructions.isEmpty {
                    if editsPlainSteps || familySource != nil {
                        let field = lineReview.rows.first(where: { $0.use == .step }).map { "source-step-\($0.id)" } ?? "instructions"
                        editableFact(dinnerText("Cooking instructions"), value: instructions, field: field) {
                            instructionSummary(candidate.recipeSteps ?? [])
                        }
                    } else {
                        instructionSummary(candidate.recipeSteps ?? [])
                    }
                }
                if let notes = retainedNotes(candidate) { recipeNotes(notes) }
                if !lineReview.undecided.isEmpty {
                    Text(verbatim: pendingLineCount)
                }
                if let evidence = candidate.sourceEvidence { RecipeSourceDisclosure(evidence: evidence) }
            }
        }
        if pendingImport != nil {
            Section {
                Text(recipeShopText("Your original stays in the import review. Save it there to keep a copy."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if !addedGroceries {
                    Button(ledgerText("Done")) { dismiss() }
                        .disabled(ledger.hasPendingSave || ledger.saving)
                }
            }
        } else {
            favoriteActions(candidate)
        }
    }

    @ViewBuilder private func favoriteActions(_ candidate: MealTemplate) -> some View {
        Section {
            if let template, original?.mealTemplates.contains(template) == true {
                Text(tonightText("Saving updates this recipe in your library."))
            } else if needsFavoriteSwap, let original {
                Text(favoriteText("Choose a favorite to replace. The previous recipe stays in your library."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Picker(favoriteText("Replace favorite"), selection: $replacingFavoriteID) {
                    Text(favoriteText("Choose a dinner")).tag(String?.none)
                    ForEach(original.dinnerFavorites) { dinner in
                        Text(verbatim: dinner.template.title).tag(Optional(dinner.id))
                    }
                }.accessibilityIdentifier("dinner.favorite.replace")
            } else {
                Text(favoriteText("Save as one of three favorites. Your shopping list stays the same."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            Button(needsFavoriteSwap ? favoriteText("Save and switch favorite") : tonightText("Save reviewed recipe")) {
                Task { await save(candidate) }
            }.buttonStyle(PrimaryAction())
                .disabled(busy || ledger.hasPendingSave || (needsFavoriteSwap && replacingFavorite == nil))
                .accessibilityIdentifier("tonight.recipe.save")
            Button(tonightText("Keep editing")) { self.candidate = nil }.disabled(busy)
        }
    }

    @ViewBuilder private func pasteForm(_ scroll: ScrollViewProxy) -> some View {
        Section {
            DinnerBanner(dinnerText("Recipe text"),
                         detail: tonightText("Start with the title and servings. Put each ingredient and step on a new line."),
                         pose: .book)
                .listRowInsets(EdgeInsets())
        }
        Section {
            PasteButton(payloadType: String.self) { strings in
                guard authorized, let text = strings.first else { return }
                pastedText = text
                sourceText = text
                error = nil
            }.accessibilityIdentifier("dinner.recipe.systemPaste")
            TextEditor(text: $sourceText)
                .font(.body)
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .focused($focusedInput, equals: "pastedSource")
                .frame(minHeight: 180)
                .padding(8)
                .modifier(WorkingInputBorder(isFocused: focusedInput == "pastedSource"))
                .accessibilityLabel(dinnerText("Recipe text"))
                .accessibilityIdentifier("dinner.recipe.sourceText")
            if let pastedText, pastedText != sourceText {
                DisclosureGroup(captureText("Original recipe source")) {
                    Text(verbatim: pastedText).textSelection(.enabled)
                }
            }
            if focusedInput != "pastedSource" { reviewPasteButton(scroll) }
        }
    }

    @ViewBuilder private func recipeEditor(_ scroll: ScrollViewProxy) -> some View {
        if let evidence = familySource ?? template?.sourceEvidence {
            Section {
                RecipeSourceDisclosure(evidence: evidence)
                if let template, let notes = retainedNotes(template) { recipeNotes(notes) }
            }
        }
        if lineReview.rows.contains(where: { $0.suggestedUse == nil }) {
            Section(dinnerText("Choose how to use these lines")) {
                lineChoices
            }
        }
        if let source {
            Section(tonightText("Original saved source")) {
                Text(source.recipe.title)
                Text(source.recipe.yieldText)
                ForEach(Array(source.recipe.ingredients.enumerated()), id: \.offset) { _, line in Text(line) }
                Text(tonightText("Check the suggested amounts against the original recipe. Enter servings and review any unmeasured ingredients."))
            }
        }
        Section {
            if startsWithExample {
                Text(tonightText("Example recipe · Edit the ingredients and amounts for your kitchen."))
            }
            if isNewManualRecipe {
                HStack(spacing: 10) {
                    Text(typeSize.isAccessibilitySize ? dinnerText("Save before closing or restarting the app.") :
                         tonightText("Review the recipe, then save it on this iPhone. Closing the editor or restarting the app clears unsaved entries."))
                        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("tonight.recipe.saveNotice")
                    if !typeSize.isAccessibilitySize { DinnerPear(.book, size: 64) }
                }.dinnerPaper().listRowInsets(EdgeInsets())
            }
            WorkingField(ledgerText("Dinner title")) {
                TextField(ledgerText("Dinner title"), text: $title,
                          prompt: Text(dinnerText("e.g. Bean tacos")).foregroundStyle(Theme.secondary))
                    .focused($focusedInput, equals: "title")
                    .submitLabel(.next)
                    .onSubmit { advance(to: "servings", using: scroll) }
                    .accessibilityIdentifier("tonight.recipe.title")
                    .onChange(of: title) { _, _ in clearIssue("title") }
            }
            .dinnerInputRow($focusedInput, field: "title")
            .id("title")
            inputIssue("title")
            WorkingField(tonightText("Servings (required)")) {
                TextField(ledgerText("Servings"), text: $servings,
                          prompt: Text(dinnerText("e.g. 2")).foregroundStyle(Theme.secondary))
                    .keyboardType(.numbersAndPunctuation)
                    .focused($focusedInput, equals: "servings")
                    .submitLabel(.next)
                    .onSubmit { advance(to: "minutes", using: scroll) }
                    .accessibilityIdentifier("tonight.recipe.servings")
                    .onChange(of: servings) { _, _ in invalidServings = false }
            }
            .dinnerInputRow($focusedInput, field: "servings")
            .id("servings")
            if invalidServings {
                Label(tonightText("Enter how many people this recipe serves."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("tonight.recipe.servingsError")
            }
            WorkingField(tonightText("Prep time in minutes (optional)")) {
                TextField(tonightText("Prep time in minutes (optional)"), text: $minutes, prompt: Text(verbatim: ""))
                    .keyboardType(.numberPad)
                    .focused($focusedInput, equals: "minutes")
                    .accessibilityIdentifier("tonight.recipe.minutes")
                    .onChange(of: minutes) { _, _ in clearIssue("minutes") }
            }
            .dinnerInputRow($focusedInput, field: "minutes")
            .id("minutes")
            inputIssue("minutes")
        } header: {
            if !isNewManualRecipe { DinnerSectionTitle(tonightText("Recipe"), symbol: "book") }
        }
        Section {
            ForEach(Array(visibleIngredients.enumerated()), id: \.element.id) { index, ingredient in
                let row = dinnerDraftBinding(ingredient, in: $ingredients)
                let field = "ingredient-\(ingredient.id)"
                if let wording = ingredient.originalWording {
                    Text(verbatim: wording).font(.subheadline).foregroundStyle(Theme.secondary)
                }
                WorkingField(String(format: tonightText("Ingredient %lld"), Int64(index + 1))) {
                    TextField(tonightText("Ingredient"), text: row.name, prompt: Text(verbatim: ""))
                        .focused($focusedInput, equals: field)
                        .onChange(of: ingredient.name) { _, _ in clearIssue(field) }
                        .submitLabel(ingredient.checkedWithoutAmount ? .done : .next)
                        .onSubmit {
                            if ingredient.checkedWithoutAmount { focusedInput = nil }
                            else { advance(to: ingredient.id.uuidString, using: scroll) }
                        }
                        .accessibilityIdentifier("tonight.recipe.ingredient")
                }
                .dinnerInputRow($focusedInput, field: field)
                .id(field)
                inputIssue(field)
                if invalidAmountID == ingredient.id {
                    Label(amountError(for: ingredient), systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning)
                        .accessibilityIdentifier("tonight.recipe.amountError")
                }
                Toggle(tonightText("Use without a measured amount"), isOn: row.checkedWithoutAmount)
                    .toggleStyle(LabeledRowToggleStyle())
                    .accessibilityLabel(ingredient.name.isEmpty ? tonightText("Use without a measured amount") :
                        ingredient.name + ", " + tonightText("Use without a measured amount"))
                    .accessibilityIdentifier("tonight.recipe.manual." + ingredient.id.uuidString)
                    .onChange(of: ingredient.checkedWithoutAmount) { _, checked in
                        if checked && invalidAmountID == ingredient.id { invalidAmountID = nil }
                    }
                if !ingredient.checkedWithoutAmount {
                    LedgerQuantityFields(amount: row.amount, unit: row.unit,
                        amountFocus: ($focusedInput, ingredient.id.uuidString), amountLabel: tonightText("Amount (required)"))
                    .onChange(of: ingredient.amount) { _, _ in
                        if invalidAmountID == ingredient.id, ingredient.positiveQuantity != nil { invalidAmountID = nil }
                    }
                }
            }
            .onDelete(perform: deleteIngredients)
            inputIssue("addIngredient")
            Button {
                let next = Ingredient()
                ingredients.append(next)
                clearIssue("addIngredient")
                Task { @MainActor in
                    await Task.yield()
                    guard authorized, visibleIngredients.last?.id == next.id else { return }
                    advance(to: "ingredient-\(next.id)", using: scroll)
                }
            } label: {
                Label(tonightText("Add ingredient"), systemImage: "plus")
                    .font(.body.weight(.semibold)).foregroundStyle(Theme.action)
                    .frame(minHeight: 44)
            }.id("addIngredient")
        } header: {
            DinnerSectionTitle(ledgerText("Ingredients"), symbol: "list.bullet")
        }
        if pasteEntry || editsPlainSteps {
            Section {
                ForEach($lineReview.rows) { $line in
                    if line.use == .step {
                        TextField(dinnerText("Cooking instructions"), text: $line.instruction, axis: .vertical)
                            .focused($focusedInput, equals: "source-step-\(line.id)")
                            .id("source-step-\(line.id)")
                    }
                }
                TextField(dinnerText("Cooking instructions"), text: $sourceInstructions, axis: .vertical)
                    .lineLimit(2...8)
                    .focused($focusedInput, equals: "instructions").id("instructions")
            } header: {
                DinnerSectionTitle(dinnerText("Cooking instructions"), symbol: "list.number")
            } footer: {
                Text(tonightText("Use a new line for each step."))
            }
        }
        Section {
            DisclosureGroup(isExpanded: $showRestrictions) {
                restrictionFields
            } label: { Text(tonightText("Ingredients, brands and equipment (optional)")) }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: tonightText("Ingredients, brands and equipment (optional)"),
                identifier: "tonight.recipe.restrictions"))
        }
        Button(tonightText("Review recipe facts")) { review(scroll) }
            .buttonStyle(PrimaryAction())
            .accessibilityIdentifier("tonight.recipe.review")
    }

    private var nextInput: String? {
        switch focusedInput {
        case "title": return "servings"
        case "servings": return "minutes"
        case "minutes": return visibleIngredients.first.map { "ingredient-\($0.id)" }
        default:
            if let ingredient = ingredients.first(where: { "ingredient-\($0.id)" == focusedInput }), !ingredient.checkedWithoutAmount {
                return ingredient.id.uuidString
            }
            return nil
        }
    }

    private func advance(to field: String, using scroll: ScrollViewProxy) {
        scroll.scrollTo(field, anchor: .center)
        focusedInput = field
    }

    @ViewBuilder private func inputIssue(_ field: String) -> some View {
        if let invalidInput, invalidInput.field == field {
            Label(invalidInput.message, systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("tonight.recipe.fieldError." + field)
        }
    }

    private func clearIssue(_ field: String) {
        if invalidInput?.field == field { invalidInput = nil }
    }

    private func prompt(_ field: String, message: String, scroll: ScrollViewProxy) {
        error = nil
        invalidInput = (field, message)
        if field == "addIngredient" {
            focusedInput = nil
            scroll.scrollTo(field, anchor: .center)
        } else {
            advance(to: field, using: scroll)
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func reviewedFact(_ label: String, _ value: String, field: String, identifier: String? = nil) -> some View {
        editableFact(label, value: value, field: field, identifier: identifier) { fact(label, value) }
    }

    private func editableFact<Content: View>(_ label: String, value: String, field: String, identifier: String? = nil,
                                            @ViewBuilder content: () -> Content) -> some View {
        Button {
            editingReviewedField = field
            candidate = nil
        } label: {
            HStack(spacing: 12) {
                content().frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "pencil").font(.body).foregroundStyle(Theme.action).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ledger.hasPendingSave)
        .accessibilityLabel(String(format: tonightText("Edit %@"), label) + ", " + value)
        .accessibilityIdentifier(identifier ?? "tonight.recipe.review." + field)
        .id(reviewAnchor(for: field))
    }

    private func reviewAnchor(for field: String) -> String {
        // Measured and unmeasured ingredients share the same review row.
        "review-" + (field.hasPrefix("ingredient-") ? String(field.dropFirst("ingredient-".count)) : field)
    }

    @ViewBuilder private func fact(_ label: String, _ value: String) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: label).font(.headline)
                Text(verbatim: value)
            }
            .accessibilityElement(children: .combine)
        } else {
            LabeledContent(label, value: value)
        }
    }

    @ViewBuilder private var restrictionFields: some View {
        Text(tonightText("Leave details unknown unless you reviewed them. Recipe details never confirm the ingredients or brand of a pantry product."))
        Toggle(tonightText("I reviewed all ingredient details"), isOn: $detailsReviewed)
        if detailsReviewed {
            TextField(tonightText("Complete ingredient details, one per line"), text: $details, axis: .vertical)
                .focused($focusedInput, equals: "details")
        }
        Toggle(tonightText("I reviewed required appliances"), isOn: $appliancesReviewed)
        if appliancesReviewed {
            TextField(tonightText("Required appliances, one per line; empty means none"), text: $appliances, axis: .vertical)
                .focused($focusedInput, equals: "appliances")
        }
        Toggle(tonightText("I reviewed recipe brands"), isOn: $brandsReviewed)
        if brandsReviewed {
            TextField(tonightText("Brands, one per line; empty means none"), text: $brands, axis: .vertical)
                .focused($focusedInput, equals: "brands")
        }
        DinnerOptionField(title: tonightText("Preparation effort")) {
            Picker(tonightText("Preparation effort"), selection: $effort) {
                Text(tonightText("Unknown")).tag(MealEffort?.none)
                ForEach(MealEffort.allCases, id: \.self) { Text(tonightText($0.rawValue)).tag(Optional($0)) }
            }
        }
    }

    private var visibleIngredients: [Ingredient] {
        guard familySource != nil else { return ingredients }
        let active = Set(lineReview.rows.filter { $0.use == .ingredient }.map(\.id))
        return ingredients.filter { $0.sourceLineID.map(active.contains) ?? true }
    }

    private func deleteIngredients(_ offsets: IndexSet) {
        let removed = offsets.map { visibleIngredients[$0] }
        for row in removed {
            if let id = row.sourceLineID,
               lineReview.rows.contains(where: { $0.id == id && $0.suggestedUse == nil }) {
                lineReview.choose(nil, for: id)
            } else {
                ingredients.removeAll { $0.id == row.id }
            }
        }
    }

    private var pendingLineCount: String {
        String(format: dinnerText("Lines still in the original only: %lld"), Int64(lineReview.undecided.count))
    }

    private func instructionSummary(_ steps: [RecipeStep]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(dinnerText("Cooking instructions")).font(.headline)
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: (index + 1).formatted() + ".").fontWeight(.semibold)
                        .foregroundStyle(Theme.action).monospacedDigit()
                    Text(verbatim: dinnerStepBody(step.instruction, number: index + 1))
                }
            }
        }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
    }

    private func retainedNotes(_ recipe: MealTemplate) -> String? {
        if familySource != nil { return lineReview.notes.isEmpty ? nil : lineReview.notes }
        return recipe.sourceEvidence != nil && !recipe.notes.isEmpty ? recipe.notes : nil
    }

    private func recipeNotes(_ text: String) -> some View {
        VStack(alignment: .leading) {
            Text(dinnerText("Recipe notes")).font(.headline)
            Text(verbatim: text)
                .accessibilityIdentifier("dinner.recipe.keptNotes")
        }
    }

    @ViewBuilder private var lineChoices: some View {
        Text(verbatim: pendingLineCount).accessibilityIdentifier("dinner.recipe.pendingLines")
        ForEach(lineReview.rows.filter { $0.suggestedUse == nil }) { row in
            Menu {
                ForEach(FamilyRecipeLine.Use.allCases, id: \.self) { use in
                    Button(choiceTitle(use)) { classify(use, row: row) }
                        .accessibilityIdentifier("dinner.recipe.use." + use.rawValue)
                }
                if row.use != nil {
                    Button(choiceTitle(nil)) { classify(nil, row: row) }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: row.wording).foregroundStyle(.primary)
                    Label(choiceTitle(row.use), systemImage: "chevron.up.chevron.down").font(.subheadline)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: row.wording))
            .accessibilityValue(Text(verbatim: choiceTitle(row.use)))
            .accessibilityIdentifier("dinner.recipe.sourceLine.\(row.id)")
            .accessibilityFocused($focusedSourceLine, equals: row.id)
            if lineReview.lastChangedID == row.id {
                Button(dinnerText("Undo last line choice")) {
                    guard authorized, let restored = lineReview.undo() else { return }
                    focusedSourceLine = restored
                    UIAccessibility.post(notification: .announcement, argument: dinnerText("Line choice undone."))
                }
                .accessibilityIdentifier("dinner.recipe.undoLine")
            }
        }
    }

    private func choiceTitle(_ use: FamilyRecipeLine.Use?) -> String {
        switch use {
        case .ingredient: dinnerText("Use as ingredient")
        case .step: dinnerText("Use as step")
        case .note: dinnerText("Keep as note")
        case nil: dinnerText("Leave in original only")
        }
    }

    private func classify(_ use: FamilyRecipeLine.Use?, row: FamilyRecipeLine) {
        guard authorized else { return }
        if use == .ingredient { clearIssue("addIngredient") }
        if use == .ingredient, !ingredients.contains(where: { $0.sourceLineID == row.id }) {
            var entry = Ingredient(ImportedRecipe.ingredientDraft(row.wording, classifiedAsIngredient: true))
            entry.sourceLineID = row.id
            let index = ingredients.firstIndex { ($0.sourceLineID ?? Int.max) > row.id } ?? ingredients.endIndex
            ingredients.insert(entry, at: index)
        }
        lineReview.choose(use, for: row.id)
        error = nil
    }

    private func reviewPasteButton(_ scroll: ScrollViewProxy) -> some View {
        Button(dinnerText("Review pasted recipe")) {
            focusedInput = nil
            proposeFamilyRecipe(scroll)
        }
        .buttonStyle(PrimaryAction())
        .disabled(sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityIdentifier("dinner.recipe.reviewPaste")
    }

    private func proposeFamilyRecipe(_ scroll: ScrollViewProxy) {
        guard authorized else { return }
        do {
            let captureID = UUID()
            let originalPaste = pastedText.flatMap {
                try? RecipeSourceEvidence(captureID: captureID, originalText: $0, kind: .pasted)
            }
            let evidence = try originalPaste ?? RecipeSourceEvidence(captureID: captureID, originalText: sourceText, kind: .typed)
            let draft = try RecipeOCRParser.draft(sourceText, familyNote: true)
            guard draft.ingredientLines.count <= 200 else { throw ScanFailure.invalidText }
            familySource = evidence
            title = draft.title
            servings = draft.servings
            minutes = draft.prepMinutes.map(String.init) ?? ""
            lineReview = FamilyRecipeLineReview(draft.familyLines)
            ingredients = draft.familyLines.filter { $0.use == .ingredient }.map { line in
                var entry = Ingredient(ImportedRecipe.ingredientDraft(line.wording))
                entry.sourceLineID = line.id
                return entry
            }
            if ingredients.isEmpty && lineReview.undecided.isEmpty { ingredients = [Ingredient()] }
            error = nil
            if !title.isEmpty, !servings.isEmpty, lineReview.undecided.isEmpty,
               ingredients.allSatisfy({ $0.positiveQuantity != nil }) {
                review(scroll)
            }
        } catch { self.error = tonightText("This source exceeds the supported recipe size. Review a smaller recipe in History before continuing.") }
    }

    private func confirmSaved(_ recipe: MealTemplate) {
        guard authorized, ledger.workspace.mealTemplates.contains(recipe) else { return }
        savedRecipe = recipe
        error = nil
    }

    private func lines(_ text: String) -> [String] { text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } }
    private func amountError(for ingredient: Ingredient) -> String {
        let name = ingredient.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return tonightText("Enter an ingredient amount greater than zero.") }
        return String(format: tonightText("Enter an amount greater than zero for %@."), name)
    }
    private func review(_ scroll: ScrollViewProxy) {
        do {
            guard (source?.recipe.ingredients.count ?? 0) <= 200, authorized else { throw TonightMealModel.Failure.unavailable }
            invalidInput = nil
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                prompt("title", message: tonightText("Give your recipe a title."), scroll: scroll)
                return
            }
            guard let servings = try? LedgerEntry.rational(servings), servings > .zero else {
                error = nil
                invalidServings = true
                advance(to: "servings", using: scroll)
                UIAccessibility.post(notification: .announcement, argument: tonightText("Enter how many people this recipe serves."))
                return
            }
            let amount = minutes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard amount.isEmpty || Int(amount).map({ $0 >= 0 }) == true else {
                prompt("minutes", message: tonightText("Enter whole minutes or leave the time blank."), scroll: scroll)
                return
            }
            guard !visibleIngredients.isEmpty else {
                prompt("addIngredient", message: tonightText("Add at least one ingredient."), scroll: scroll)
                return
            }
            var rows: [MealIngredient] = []
            for ingredient in visibleIngredients {
                guard !ingredient.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    prompt("ingredient-\(ingredient.id)", message: tonightText("Enter the ingredient name."), scroll: scroll)
                    return
                }
                let quantity = ingredient.checkedWithoutAmount ? nil : ingredient.positiveQuantity
                guard ingredient.checkedWithoutAmount || quantity != nil else {
                    error = nil
                    invalidAmountID = ingredient.id
                    advance(to: ingredient.id.uuidString, using: scroll)
                    UIAccessibility.post(notification: .announcement, argument: amountError(for: ingredient))
                    return
                }
                let prior = template?.ingredients.first { $0.id == ingredient.id }
                rows.append(MealIngredient(id: ingredient.id, name: ingredient.name, quantity: quantity,
                    notes: prior?.notes ?? "", exclusions: prior?.exclusions ?? [], originalWording: ingredient.originalWording,
                    checkedWithoutAmount: ingredient.checkedWithoutAmount))
            }
            // Keep the identity of an edited saved recipe. Accepted versions are immutable.
            let editingFree = template.flatMap { selected in original?.mealTemplates.first(where: { $0 == selected }) }
            var result = MealTemplate(id: editingFree?.id ?? UUID(), title: title, servings: servings,
                ingredients: rows, notes: template?.notes ?? source.map { [$0.recipe.yieldText, $0.recipe.notes].filter { !$0.isEmpty }.joined(separator: "\n") } ?? "",
                sourceURL: template?.sourceURL ?? source?.recipe.sourceURL, exclusions: template?.exclusions ?? [],
                revision: (editingFree?.revision ?? -1) + 1, servingGroups: template?.servingGroups ?? [],
                leadTimeMinutes: Int(amount), completedSteps: template?.completedSteps ?? [], sourceEvidence: template?.sourceEvidence ?? familySource)
            if familySource != nil {
                let instructions = lineReview.instructions.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } + lines(sourceInstructions)
                result.recipeSteps = instructions.map { RecipeStep($0) }
                result.notes = lineReview.notes
            } else if editsPlainSteps, sourceInstructions != (template?.recipeSteps?.map(\.instruction).joined(separator: "\n") ?? "") {
                result.recipeSteps = lines(sourceInstructions).map { RecipeStep($0) }
            } else if let template, let steps = template.recipeSteps {
                result.recipeSteps = RecipeStep.rebinding(steps, from: template.ingredients, to: rows)
            } else if let source, !source.recipe.steps.isEmpty {
                // Each imported instruction initially targets an index in the source ingredient list.
                let sourceRows = initialSourceRows
                result.recipeSteps = RecipeStep.rebinding(source.recipe.cookingSteps, from: sourceRows, to: rows)
            }
            var evidence = MealEligibilityEvidence()
            evidence.reviewedIngredientDetails = detailsReviewed ? lines(details) : nil
            evidence.requiredAppliances = appliancesReviewed ? lines(appliances) : nil
            evidence.brands = brandsReviewed ? lines(brands) : nil
            evidence.effort = effort
            result.eligibilityEvidence = evidence
            try result.validate()
            focusedInput = nil; invalidAmountID = nil
            candidate = result; error = nil
        } catch { self.error = tonightText("Enter a title, positive servings and ingredient amounts, and valid reviewed details.") }
    }
    @MainActor private func save(_ candidate: MealTemplate) async {
        guard pendingImport == nil, authorized, let original, !busy else { return }
        busy = true; defer { busy = false }
        do {
            if let source {
                let current = try await TonightRecipeLibrary.read(authorize: { authorized })
                guard current.contains(source) else { throw TonightMealModel.Failure.recipeChanged }
            }
            guard authorized else { throw TonightMealModel.Failure.unavailable }
            if let template {
                guard original.mealTemplates.contains(template) || original.dinnerPlanning.acceptedDinners.contains(where: { $0.template == template }) else { throw TonightMealModel.Failure.recipeChanged }
            }
            let ok = await ledger.change(key: "tonight-recipe-\(candidate.id)-\(candidate.revision)", reviewedPantryBasis: nil,
                authorize: { authorized }) { workspace in
                guard workspace == original else { throw TonightMealModel.Failure.stale }
                try TonightMealModel.saveReviewedTemplate(candidate, editing: template, replacing: replacingFavorite, in: &workspace)
                if let source, let owner = identity?.mealFeedbackOwner {
                    let sourcePin = CookSoonPin(owner: owner, recipe: .imported(source.id))
                    if workspace.cookSoonPins.contains(sourcePin) {
                        try workspace.setCookSoon(sourcePin, pinned: false)
                        try workspace.setCookSoon(.init(owner: owner, recipe: .reviewed(candidate.id)), pinned: true)
                    }
                }
            }
            if ok && authorized { confirmSaved(candidate) }
            else { error = tonightText("Recipe was not confirmed. Review changed information or the pending save.") }
        } catch { self.error = tonightText("The saved source or private workspace changed. Open the review again.") }
    }
}
