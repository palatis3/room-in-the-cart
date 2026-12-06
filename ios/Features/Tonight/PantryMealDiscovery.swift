import CoreDomain
import SwiftUI

func pantryMealText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryMealDiscovery")
}

private func mealFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: pantryMealText(key), locale: .current, arguments: values)
}

func pantryMealStatus(_ idea: TonightMealModel.PantryIdea?) -> String {
    guard let idea else { return pantryMealText("Pantry not checked") }
    switch idea.readiness {
    case .ready: return idea.review.hasHandCheckedIngredients ? tonightText("Measured ingredients covered") : pantryMealText("Ready from your pantry")
    case .missingOne, .missingSeveral:
        if let row = idea.missingIngredients.first, idea.missingIngredients.count == 1,
           let shortage = row.confirmedShoppingShortfall ?? row.ingredient.quantity {
            return mealIngredientShortfall(shortage, ingredient: row.ingredient.name)
        }
        return mealFormat("%lld ingredients still needed", Int64(idea.missingIngredients.count))
    case .needsReview:
        if !idea.review.eligibility.eligible { return pantryMealText("Check meal preferences") }
        if let row = idea.uncertainIngredients.first(where: \.needsShoppingCountReview) {
            return mealFormat("Check how %@ is counted.", row.ingredient.name)
        }
        if idea.needsThawCheck { return pantryMealText("Check the frozen ingredient before cooking.") }
        if idea.uncertainIngredients.count == 1, let row = idea.uncertainIngredients.first, row.foodID != nil {
            return mealFormat("Check the amount of %@", row.ingredient.name)
        }
        if let row = idea.uncertainIngredients.first {
            return mealFormat("Check %@", row.ingredient.name)
        }
        if idea.needsEquipmentCheck {
            let required = idea.review.recipe.eligibilityEvidence?.requiredAppliances ?? []
            return required.isEmpty ? pantryMealText("Check the kitchen equipment.") :
                mealFormat("Check the equipment: %@", required.formatted(.list(type: .and)))
        }
        if idea.needsMethod {
            return pantryMealText(idea.review.recipe.recipeSteps?.contains(where: {
                !$0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) == true ? "Cooking instructions incomplete." : "No cooking steps saved.")
        }
        return pantryMealText("Check before cooking")
    }
}

private func cookingQuantity(_ quantity: Quantity) -> String {
    if quantity.unit == .cup, quantity.amount > .zero, quantity.amount < .one {
        return mealFormat("%@ cup", cookingAmount(quantity.amount))
    }
    return cookingAmount(quantity.amount) + " " + pantryUnit(quantity.unit, singular: quantity.amount > .zero && quantity.amount <= .one)
}

/// Availability describes one pantry food, never the amount already allocated
/// to a recipe. Keep individual batches separate, even for mixed measurements.
private func pantryMatchSummary(_ evidence: TonightMealModel.PantryMatchEvidence,
                                ingredient: String, suggested: Bool) -> String {
    switch evidence {
    case .ambiguous:
        return mealFormat("Several pantry foods could match %@. Choose one to check its amount.", ingredient)
    case let .food(_, name, reserved, availability):
        var parts = [suggested ? mealFormat("Possible match · %@", name) : name]
        if reserved { parts.append(pantryMealText("Reservation recorded")) }
        switch availability {
        case .unknown:
            parts.append(pantryMealText("Available amount unknown"))
        case .noneFree:
            parts.append(pantryMealText("None available"))
        case let .measured(batches, partiallyUncounted):
            let amounts = batches.map(cookingQuantity).formatted(.list(type: .and))
            parts.append(mealFormat(batches.count == 1 ? "Available · %@" : "Available by batch · %@", amounts))
            if partiallyUncounted { parts.append(pantryMealText("Other batches still need a count")) }
        }
        return parts.joined(separator: " · ")
    }
}

/// Use the same reviewed rows on the feed and detail. A question about the stove
/// must never erase a measured deficit, and an uncertain stock total has no deficit.
@MainActor private func pantryCardEvidence(_ idea: TonightMealModel.PantryIdea) -> [String] {
    let recipe = idea.review.recipe
    var lines: [String] = []
    // A reservation must be visible even when a different ingredient needs review.
    // Keep other suggestions brief on the card. Each has its own row in the recipe.
    let rows = idea.review.numericIngredients
    let held = rows.filter { idea.evidenceByIngredient[$0.id]?.hasReservation == true }
    let possible = rows.first { $0.foodID == nil && idea.evidenceByIngredient[$0.id] != nil }
    let highlights = held.isEmpty ? possible.map { [$0] } ?? [] : held
    for row in highlights {
        guard let evidence = idea.evidenceByIngredient[row.id] else { continue }
        let line = pantryMatchSummary(evidence, ingredient: row.ingredient.name, suggested: row.foodID == nil)
        if !lines.contains(line) { lines.append(line) }
    }
    if let row = idea.uncertainIngredients.first(where: \.needsShoppingCountReview) {
        lines.append(mealFormat("Recipe needs %@. Check that the pantry count uses the same measure.", row.ingredient.reviewedAmountLabel))
    }
    if let row = idea.uncertainIngredients.first(where: { $0.foodID != nil && !$0.needsShoppingCountReview }), let needed = row.ingredient.quantity {
        let key = recipe.servings == .one ? "For %1$@ serving, you need %2$@ of %3$@. Check how much is available." :
            "For %1$@ servings, you need %2$@ of %3$@. Check how much is available."
        lines.append(mealFormat(key,
            amountText(recipe.servings), cookingQuantity(needed), row.ingredient.name))
    }
    for row in idea.missingIngredients {
        guard let shortage = row.confirmedShoppingShortfall ?? (row.foodID == nil ? row.ingredient.quantity : nil) else { continue }
        if idea.readiness != .missingOne { lines.append(mealIngredientShortfall(shortage, ingredient: row.ingredient.name)) }
        if let count = row.ingredient.reviewedGroceryCountLabel {
            lines.append(mealFormat("Recipe needs %@", count))
        } else if let coverage = row.coverage, !row.hasUnresolvedStock, coverage.issues.isEmpty,
           let available = coverage.allocated, let required = coverage.needed {
            let free = Quantity(amount: available, unit: coverage.unit, originalLiteral: available.description)
            let need = Quantity(amount: required, unit: coverage.unit, originalLiteral: required.description)
            let key = recipe.servings == .one ? "%1$@ available for this ingredient · %2$@ needed for %3$@ serving." :
                "%1$@ available for this ingredient · %2$@ needed for %3$@ servings."
            lines.append(mealFormat(key,
                cookingQuantity(free), cookingQuantity(need), amountText(recipe.servings)))
        }
    }
    return lines
}

private struct MealFacts: View {
    let recipe: MealTemplate

    var body: some View {
        let portions = mealFormat("Serves %@", amountText(recipe.servings))
        let time = recipe.leadTimeMinutes.map { mealFormat("%lld min", Int64($0)) } ?? pantryMealText("Time unknown")
        Text(verbatim: time + " · " + portions).font(.subheadline).foregroundStyle(Theme.secondary)
    }
}

struct PantryMealStatusView: View {
    let idea: TonightMealModel.PantryIdea?
    var body: some View {
        let ready = idea?.readiness == .ready
        let symbol: String = switch idea?.readiness {
        case .ready: "checkmark.circle.fill"
        case .needsReview: "questionmark.circle"
        case .missingOne, .missingSeveral: "cart"
        case nil: "circle.dotted"
        }
        VStack(alignment: .leading, spacing: 6) {
            Label(pantryMealStatus(idea), systemImage: symbol)
                .font(.headline)
            if let idea {
                ForEach(Array(pantryCardEvidence(idea).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(.subheadline)
                }
            }
        }
        .foregroundStyle(ready ? Theme.onSelection : Theme.ink)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(ready ? Theme.selection : Theme.canvas, in: RoundedRectangle(cornerRadius: 12))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Illustration belongs only to the unchanged bundled rice dish. Saved versions can change identity or ingredients.
func pantryMealHasPhoto(_ recipe: MealTemplate, bundled: Bool) -> Bool {
    bundled && recipe == DinnerPatternCatalog.patterns.first
}

struct PantryMealIdeaRow: View {
    let recipe: MealTemplate
    let idea: TonightMealModel.PantryIdea?
    let pantryHint: String?
    let showsPhoto: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                if showsPhoto {
                    Color.clear.frame(height: 138)
                        .overlay { Image(decorative: "PantryRiceBowls").resizable().scaledToFill().accessibilityHidden(true) }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: recipe.title).font(.system(.title3, design: .serif, weight: .semibold))
                        .foregroundStyle(Theme.ink).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                MealFacts(recipe: recipe)
                PantryMealStatusView(idea: idea)
                if let pantryHint { Text(verbatim: pantryHint).font(.subheadline).foregroundStyle(Theme.secondary) }
            }
            .padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
            .accessibilityIdentifier("pantryMeals.idea." + recipe.id.uuidString)
    }
}

struct PantryMealIdeaDetail<Memory: View>: View {
    @ObservedObject var model: TonightMealModel
    let recipe: MealTemplate
    let catalogOnly: Bool
    let bundled: Bool
    let actionIssue: DinnerPlanningError?
    let authorize: () -> Bool
    let choose: (PantryMealMatcher.Review) -> Void
    let shop: (PantryMealMatcher.Review, PantryMealMatcher.IngredientReview) -> Void
    let edit: (MealTemplate) -> Void
    let inspectFood: (TonightMealModel.Food) -> Void
    let recount: (InventoryLot, MealIngredient) -> Void
    @ViewBuilder let memory: (MealIngredient) -> Memory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedStep: Int?
    @AccessibilityFocusState private var summaryFocused: Bool
    private enum Anchor: Hashable { case summary, step(Int) }
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var error: String?
    private struct FormChoice {
        let ingredient: MealIngredient
        let food: TonightMealModel.Food
        let input: TonightMealModel.Input
    }
    @State private var formChoice: FormChoice?

    private var idea: TonightMealModel.PantryIdea? {
        catalogOnly ? nil : model.pantryIdeas.first { $0.review.recipe == recipe }
    }

    private var instructions: [String] {
        (recipe.recipeSteps ?? []).map(\.instruction).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let current = idea
        ScrollViewReader { scroll in
            List {
                Group {
                    if catalogOnly || current != nil {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(verbatim: recipe.title).marketJournalTitle(.title)
                                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("pantryMeals.detail." + recipe.id.uuidString)
                                MealFacts(recipe: recipe)
                                if pantryMealHasPhoto(recipe, bundled: bundled) {
                                    Color.clear.frame(height: 112)
                                        .overlay { Image(decorative: "PantryRiceBowls").resizable().scaledToFill() }
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                        .accessibilityHidden(true)
                                }
                                PantryMealStatusView(idea: current).accessibilityFocused($summaryFocused)
                                    .accessibilityIdentifier("pantryMeals.state." + recipe.id.uuidString)
                                if let current {
                                    forKitchen(current)
                                    if current.readiness == .missingOne, let row = current.missingIngredients.first, actionIssue == nil {
                                        Button(pantryMealText("Review missing amount for shopping")) {
                                            shop(current.review, row)
                                        }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.reviewShortfall")
                                    }
                                }
                                if bundled { CatalogRecipeBookmarkButton(recipe: recipe) }
                                if let current, model.isBundledRecipe(recipe),
                                   current.review.eligibility.unresolved.contains(.ingredientsUnknown) {
                                    Text(pantryMealText("This recipe lists the main ingredients. Check the labels on your packages for your saved food restrictions before cooking."))
                                        .font(.subheadline).foregroundStyle(Theme.secondary)
                                }
                            }.padding(.vertical, 4).id(Anchor.summary)
                            if let lot = model.selectedLot, let use = current?.review.projectedUse(from: lot) {
                                LabeledContent(tonightText("Would use from this batch"), value: ledgerQuantity(use.used))
                                LabeledContent(tonightText("Unreserved amount left afterward"), value: ledgerQuantity(use.remaining))
                            }
                            if !instructions.isEmpty {
                                let steps = Button(pantryMealText("View cooking steps")) {
                                    if reduceMotion { scroll.scrollTo(Anchor.step(0), anchor: .top) }
                                    else { withAnimation { scroll.scrollTo(Anchor.step(0), anchor: .top) } }
                                    if UIAccessibility.isVoiceOverRunning {
                                        Task { await Task.yield(); focusedStep = 0 }
                                    }
                                }.accessibilityIdentifier("pantryMeals.viewMethod")
                                if catalogOnly || current?.readiness == .ready {
                                    steps.buttonStyle(PrimaryAction())
                                } else {
                                    steps.frame(minHeight: 44)
                                }
                            }
                        }
                        if catalogOnly || current?.readiness != .ready {
                            Section(pantryMealText("Ingredients")) {
                                ForEach(recipe.ingredients) { ingredient in
                                    LabeledContent(ingredient.name, value: ingredient.reviewedAmountLabel)
                                        .accessibilityElement(children: .combine)
                                }
                                if catalogOnly {
                                    Text(pantryMealText("Set up My Pantry to check what’s available for this meal."))
                                }
                            }
                        }
                        method
                        if let current { pantryEvidence(current) }
                        if current != nil, let actionIssue {
                            Text(actionIssue == .paidAccessRequired
                                 ? pantryMealText("You can read this saved recipe. Planning or shopping from it requires Household.")
                                 : tonightText("Refresh before reviewing this match."))
                                .foregroundStyle(Theme.secondary)
                        } else if let current, current.readiness != .needsReview, TonightMealModel.canChoose(current.review) {
                            Section {
                                Button(pantryMealText("Plan this dinner")) {
                                    guard authorize(), self.idea?.review == current.review else { return }
                                    choose(current.review)
                                }.frame(minHeight: 44, alignment: .leading).accessibilityIdentifier("pantryMeals.plan")
                            }
                        }
                        if bundled, actionIssue == nil, current == nil || current?.readiness == .needsReview,
                           current?.review.eligibility.eligible != false {
                            NavigationLink(pantryMealText("Plan this dinner")) {
                                SavedDinnerHandoffView(recipe: recipe, isCatalog: true)
                            }.accessibilityIdentifier("pantryMeals.planByDate")
                        }
                        if let current {
                            kitchen(current) {
                                Task { @MainActor in
                                    await Task.yield()
                                    scroll.scrollTo(Anchor.summary, anchor: .top)
                                    if UIAccessibility.isVoiceOverRunning { summaryFocused = true }
                                }
                            }
                        }
                        if let error { Text(verbatim: error).foregroundStyle(Theme.error) }
                    } else {
                        Text(tonightText("Refresh before reviewing this match."))
                    }
                }.listRowBackground(Theme.surface)
            }.listStyle(.insetGrouped).workingSurface()
        }
            .navigationTitle(pantryMealText("Recipe")).navigationBarTitleDisplayMode(.inline)
            .confirmationDialog(pantryMealText("Confirm the ingredient form"),
                isPresented: Binding(get: { formChoice != nil }, set: { if !$0 { formChoice = nil } }),
                titleVisibility: .visible, presenting: formChoice) { choice in
                Button(mealFormat("I checked: this is %@", choice.ingredient.name)) {
                    change {
                        guard model.input == choice.input else { throw TonightMealModel.Failure.stale }
                        try model.match(recipeID: recipe.id, ingredientID: choice.ingredient.id, foodID: choice.food.id)
                    }
                }
                Button(pantryMealText("I’m not sure yet"), role: .cancel) {}
            } message: { choice in
                Text(verbatim: mealFormat("Your entry is %1$@. This recipe calls for %2$@.", choice.food.name, choice.ingredient.name))
            }
    }

    @ViewBuilder private func forKitchen(_ idea: TonightMealModel.PantryIdea) -> some View {
        if idea.needsThawCheck {
            Text(pantryMealText("Check that the frozen food is in the form the recipe calls for. After it is ready to use, update that batch’s storage in My Pantry and return here."))
                .font(.subheadline)
            NavigationLink(tonightText("Open My Pantry")) { PantrySetupView(pickup: pickup, ledger: ledger) }
        }
        let covered = idea.review.ingredients.filter(\.covered)
        if !covered.isEmpty {
            let foods = covered.map { row -> String in
                let ingredient = row.ingredient
                guard let quantity = ingredient.quantity else { return ingredient.name }
                if quantity.unit == .count && ingredient.reviewedGroceryCountLabel == nil {
                    return cookingAmount(quantity.amount) + " " + ingredient.name
                }
                let amount = ingredient.reviewedGroceryCountLabel ?? cookingQuantity(quantity)
                return mealFormat("%1$@ of %2$@", amount, ingredient.name)
            }
            Text(verbatim: mealFormat("Covered by your pantry: %@", foods.formatted(.list(type: .and))))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("pantryMeals.covered")
        }
        if let row = idea.uncertainIngredients.first(where: { $0.foodID != nil && !$0.needsShoppingCountReview }),
           let food = row.foodID, row.ingredient.quantity != nil {
            let lots = pickup.pantrySnapshot?.lots.filter { $0.foodID == food && $0.count.quantity == nil } ?? []
            if !lots.isEmpty {
                ForEach(lots) { lot in
                    Button {
                        if authorize(), self.idea?.review == idea.review { recount(lot, row.ingredient) }
                    } label: {
                        Label(mealFormat("Check %1$@ · %2$@", lot.name, pantryLocationName(lot.location)), systemImage: "scalemass")
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.recount." + lot.id.uuidString)
                }
            }
        }
    }

    @ViewBuilder private func pantryEvidence(_ current: TonightMealModel.PantryIdea) -> some View {
        Section {
            if current.review.eligibility.eligible {
                suggestedMatches(current)
            }
            ForEach(recipe.ingredients) { ingredient in
                let row = current.review.ingredients.first { $0.id == ingredient.id }
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: ingredient.name).font(.headline)
                    Text(verbatim: mealFormat("Recipe needs %@", ingredient.reviewedAmountLabel))
                    if let row {
                        if let stock = current.evidenceByIngredient[row.id], row.foodID != nil || stock == .ambiguous {
                            Text(verbatim: pantryMatchSummary(stock, ingredient: ingredient.name, suggested: false))
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("pantryMeals.stock." + ingredient.id.uuidString)
                        }
                        Text(verbatim: evidence(row)).font(.subheadline).foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("pantryMeals.evidence." + ingredient.id.uuidString)
                        if ingredient.checkedWithoutAmount != true {
                            matchPicker(ingredient)
                            memory(ingredient)
                        }
                        if model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) {
                            Button(pantryMealText("Check this ingredient again")) {
                                change { try model.match(recipeID: recipe.id, ingredientID: row.id, foodID: nil) }
                            }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                        }
                        if current.missingIngredients.contains(where: { $0.id == row.id }) {
                            Button {
                                shop(current.review, row)
                            } label: {
                                Label(pantryMealText("Review missing amount for shopping"), systemImage: "cart.badge.plus")
                                    .frame(minHeight: 44, alignment: .leading)
                            }.buttonStyle(.borderless).disabled(actionIssue != nil)
                                .accessibilityIdentifier("pantryMeals.shortfall." + row.id.uuidString)
                        } else if row.foodID == nil, ingredient.quantity != nil, current.review.eligibility.eligible {
                            Button(pantryMealText("I have none of this ingredient")) {
                                change { try model.confirmAbsent(recipeID: recipe.id, ingredientID: ingredient.id) }
                            }.buttonStyle(.borderless)
                                .frame(minHeight: 44, alignment: .leading)
                                .accessibilityIdentifier("pantryMeals.absent." + ingredient.id.uuidString)
                        }
                    }
                    // A preference check can withhold all allocation rows until the product facts are reviewed.
                    if let foodID = model.matches[recipe.id]?[ingredient.id],
                       let input = model.input, let food = input.foods.first(where: { $0.id == foodID }) {
                        stockDetails(food, input: input)
                        Button(tonightText("Review this food’s ingredient and brand details")) {
                            if authorize() { inspectFood(food) }
                        }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                    }
                }.padding(.vertical, 3)
            }
        } header: {
            Text(pantryMealText("From your pantry"))
        } footer: {
            Text(pantryMealText("Credited amounts use confirmed stock left after reservations. Each portion is counted once for this recipe."))
        }
    }

    @ViewBuilder private func stockDetails(_ food: TonightMealModel.Food, input: TonightMealModel.Input) -> some View {
        DisclosureGroup(pantryMealText("Pantry counts")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: food.detail).font(.subheadline)
                if input.reservedFoods.contains(food.id) { Text(pantryMealText("A reservation is recorded for this food.")) }
                if !input.unresolvedFoods.contains(food.id) {
                    ForEach(input.freeLots.filter { $0.foodID == food.id }) { lot in
                        Text(verbatim: mealFormat("Free in this batch: %@", ledgerQuantity(lot.usable)))
                    }
                }
            }.font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    private func evidence(_ row: PantryMealMatcher.IngredientReview) -> String {
        if row.ingredient.checkedWithoutAmount == true { return tonightText("Checked by hand · unmeasured") }
        if row.needsShoppingCountReview { return mealFormat("Check how %@ is counted.", row.ingredient.name) }
        if model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) { return pantryMealText("You confirmed none is available.") }
        guard let foodID = row.foodID else { return pantryMealText("Choose the matching pantry food.") }
        guard !row.hasUnresolvedStock, row.covered || model.input?.partiallyUncountedFoods.contains(foodID) != true, let coverage = row.coverage, coverage.issues.isEmpty, let amount = coverage.allocated else {
            return pantryMealText("Check the pantry amount.")
        }
        let assigned = Quantity(amount: amount, unit: coverage.unit, originalLiteral: amount.description)
        return mealFormat("Free stock credited: %@", ledgerQuantity(assigned))
    }

    @ViewBuilder private func matchPicker(_ ingredient: MealIngredient) -> some View {
        let foods = model.input?.foods ?? []
        if !foods.isEmpty {
            let title = mealFormat("Which pantry food is %@?", ingredient.name)
            let selection = model.matches[recipe.id]?[ingredient.id]
            let selected = foods.first { $0.id == selection }
            let picker = Picker(title, selection: Binding(get: { model.matches[recipe.id]?[ingredient.id] }, set: { food in
                if bundled, let input = model.input, let selected = foods.first(where: { $0.id == food }),
                   !(ingredient.formNames ?? [ingredient.name]).contains(where: selected.hasRecordedName) {
                    guard authorize() else { return }
                    formChoice = FormChoice(ingredient: ingredient, food: selected, input: input)
                } else {
                    change { try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food) }
                }
            })) {
                Text(pantryMealText("I’m not sure yet")).tag(UUID?.none)
                ForEach(foods) { food in
                    let name = food.packLabel ?? food.name
                    let sameName = foods.contains { $0.id != food.id && ($0.packLabel ?? $0.name) == name }
                    Text(verbatim: sameName ? name + " · " + food.detail : name).tag(Optional(food.id))
                }
            }
            let id = "tonight.match." + ingredient.id.uuidString
            if typeSize.isAccessibilitySize {
                journalStackedMenu(title, value: selected.map { $0.packLabel ?? $0.name } ?? pantryMealText("I’m not sure yet"), id: id) {
                    picker.pickerStyle(.inline)
                }
            } else { picker.accessibilityIdentifier(id) }
        }
    }

    @ViewBuilder private func suggestedMatches(_ current: TonightMealModel.PantryIdea) -> some View {
        let candidates = current.uncertainIngredients.compactMap { row -> (MealIngredient,TonightMealModel.Food)? in
            guard row.foodID == nil, !model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) else { return nil }
            let foods = model.suggestedFoods(for: row.ingredient, in: recipe)
            guard foods.count == 1, let food = foods.first else { return nil }
            return (row.ingredient,food)
        }
        if !candidates.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(pantryMealText("Possible pantry matches")).font(.headline)
                Text(pantryMealText("Only confirmed matches count toward this recipe."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(candidates, id: \.0.id) { ingredient, food in
                    VStack(alignment: .leading, spacing: 2) {
                        if let stock = current.evidenceByIngredient[ingredient.id] {
                            if TonightMealModel.Food.nameKey(food.packLabel ?? food.name) != TonightMealModel.Food.nameKey(ingredient.name) {
                                Text(verbatim: ingredient.name).fontWeight(.medium)
                            }
                            Text(verbatim: pantryMatchSummary(stock, ingredient: ingredient.name, suggested: false))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("pantryMeals.suggestion." + ingredient.id.uuidString)
                        }
                        Button(pantryMealText("Skip this match")) {
                            change { try model.declineSuggestion(for: ingredient, in: recipe) }
                        }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                            .accessibilityLabel(mealFormat("Skip match for %@", ingredient.name))
                    }
                }
                Button(pantryMealText("Confirm these food matches")) {
                    change { try model.confirmSuggestions(Dictionary(uniqueKeysWithValues: candidates.map { ($0.0.id,$0.1.id) }), for: recipe) }
                }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("pantryMeals.confirmMatches")
            }
        }
    }

    @ViewBuilder private var method: some View {
        Section {
            if !instructions.isEmpty {
                ForEach(Array(instructions.enumerated()), id: \.offset) { i, instruction in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: (i + 1).formatted() + ".").fontWeight(.semibold).foregroundStyle(Theme.action)
                        Text(verbatim: instruction).frame(maxWidth: .infinity, alignment: .leading)
                    }.id(Anchor.step(i)).accessibilityElement(children: .combine)
                        .accessibilityFocused($focusedStep, equals: i)
                        .accessibilityIdentifier("pantryMeals.step." + String(i))
                }
            } else { Text(pantryMealText("No cooking steps saved.")) }
        } header: {
            Text(pantryMealText("Method")).accessibilityIdentifier("pantryMeals.method")
        }
        if instructions.isEmpty, !recipe.notes.isEmpty {
            Section(pantryMealText("Recipe notes")) { Text(verbatim: recipe.notes) }
        }
    }

    @ViewBuilder private func kitchen(_ current: TonightMealModel.PantryIdea, showResult: @escaping () -> Void) -> some View {
        Section(pantryMealText("Kitchen and preferences")) {
            if let required = recipe.eligibilityEvidence?.requiredAppliances, !required.isEmpty {
                Text(verbatim: mealFormat("Equipment: %@", required.formatted(.list(type: .and))))
                if model.requiresEquipmentCheck(for: recipe) {
                    Button(pantryMealText("I have this equipment")) {
                        change {
                            try model.confirmEquipment(for: recipe)
                            showResult()
                        }
                    }.accessibilityIdentifier("pantryMeals.confirmEquipment")
                }
            }
            ForEach(Array((current.review.eligibility.blocked + current.review.eligibility.unresolved + current.review.eligibility.softDifferences).enumerated()), id: \.offset) { _, issue in
                Text(verbatim: tonightIssue(issue))
            }
            if model.input?.workspace.dinnerPlanning.privateMealPreferences == nil {
                Text(tonightText("No private preference profile is saved. Restrictions have not been checked."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            NavigationLink(tonightText("Private meal preferences")) { PrivateMealPreferencesEntry(ledger: ledger) }
            NavigationLink(tonightText("Open My Pantry")) { PantrySetupView(pickup: pickup, ledger: ledger) }
            if !model.isBundledRecipe(recipe) {
                Button(tonightText("Review recipe facts")) { if authorize() { edit(recipe) } }
            }
        }
    }

    private func change(_ update: () throws -> Void) {
        guard authorize() else { error = tonightText("Refresh before reviewing this match."); return }
        do { try update(); error = nil } catch { self.error = tonightText("Refresh before reviewing this match.") }
    }
}

/// Open the same reviewed stock editor and exact-lot transaction used on the pantry shelf.
struct PantryMealRecount: View {
    @ObservedObject var model: PantryModel
    let lot: InventoryLot
    let ingredient: MealIngredient
    let covered: [MealIngredient]
    let accessAllowed: Bool
    let currentLot: () -> Bool
    let allowsRecipePreview: () -> Bool
    let saved: (Int64) -> Void
    @State private var sheet: PantrySheet?
    @Environment(\.dismiss) private var dismiss

    private var recipePreview: String? {
        guard allowsRecipePreview(), currentLot(), let review = model.review, case .manual = lot.source,
              let required = ingredient.quantity, review.command.lotID == lot.id,
              review.before.lots.filter({ $0.foodID == lot.foodID }) == [lot],
              !review.before.reservations.contains(where: { $0.foodID == lot.foodID && $0.state != .released }),
              review.affectedReservations.isEmpty,
              let availability = review.proposedAvailability.lots.first(where: { $0.id == lot.id }),
              availability.issues.isEmpty, let free = availability.free, free.unit == required.unit,
              let remaining = try? required.amount.subtracting(free.amount) else { return nil }
        if remaining <= .zero { return mealFormat("This amount would cover %@ for this recipe.", ingredient.name) }
        let shortage = Quantity(amount: remaining, unit: required.unit, originalLiteral: remaining.description)
        return mealIngredientShortfall(shortage, ingredient: ingredient.name)
    }

    var body: some View {
        JournalList {
            if model.phase == .idle || model.busy && model.snapshot == nil {
                ProgressView(pantryText("Working…"))
            } else if accessAllowed, currentLot(), model.snapshot?.lots.contains(lot) == true {
                Section {
                    Text(verbatim: lot.name).marketJournalTitle(.title2)
                    LabeledContent(pantryText("Storage location"), value: pantryLocationName(lot.location))
                    LabeledContent(pantryText("Previously recorded"), value: pantryCount(lot.count))
                        .accessibilityElement(children: .combine).accessibilityIdentifier("pantryMeals.previousCount")
                    Text(verbatim: mealFormat("Recipe needs %@", ingredient.reviewedAmountLabel))
                    Text(pantryMealText("Measure the total in this container. You’ll review the pantry update before saving it."))
                }
                if allowsRecipePreview(), !covered.isEmpty {
                    Section(pantryMealText("Already covered")) {
                        ForEach(covered) { item in LabeledContent(item.name, value: item.reviewedAmountLabel) }
                    }
                }
                Section {
                    if let required = ingredient.quantity, lot.unit == required.unit {
                        Button(mealFormat("Review a measured %@", ledgerQuantity(required))) {
                            guard currentLot(), model.canEdit else { return }
                            Task { await model.prepare(lotID: lot.id, action: .recount(required.amount.description, lot.unit)) }
                        }.buttonStyle(PrimaryAction()).disabled(!model.canEdit)
                        .accessibilityIdentifier("pantryMeals.measuredRequirement")
                    }
                    Button(pantryMealText("I measured a different amount")) {
                        guard currentLot(), model.canEdit else { return }
                        sheet = .recount(lot.id)
                    }.disabled(!model.canEdit).accessibilityIdentifier("pantryMeals.differentAmount")
                    Button(pantryMealText("I’m not sure yet")) { dismiss() }
                }
                if let notice = model.notice { Text(pantryNotice(notice)) }
            } else {
                Text(tonightText("Refresh before reviewing this match."))
                Button(ledgerText("Done")) { dismiss() }
            }
        }
        .navigationTitle(pantryText("Recount food")).navigationBarTitleDisplayMode(.inline)
        .modifier(PantryEntryPresentation(model: model, accessAllowed: accessAllowed, sheet: $sheet,
            loadsOnAppearance: false, recipePreview: recipePreview, didSave: {
                guard model.savedLotID == lot.id, let revision = model.snapshot?.state.revision else { return }
                saved(revision)
            }))
        .task { if accessAllowed { await model.loadForReceiptComparison() } }
        .privacySensitive()
    }
}
