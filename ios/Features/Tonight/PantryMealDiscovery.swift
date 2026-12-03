import CoreDomain
import SwiftUI

func pantryMealText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryMealDiscovery")
}

private func mealFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: pantryMealText(key), locale: .current, arguments: values)
}

private func pantryMealStatus(_ idea: TonightMealModel.PantryIdea?) -> String {
    guard let idea else { return pantryMealText("Pantry not checked") }
    switch idea.readiness {
    case .ready: return idea.review.hasHandCheckedIngredients ? tonightText("Measured ingredients covered") : pantryMealText("Ready from your pantry")
    case .missingOne, .missingSeveral:
        if let row = idea.missingIngredients.first, idea.missingIngredients.count == 1,
           let shortage = row.confirmedShoppingShortfall ?? row.ingredient.quantity {
            return mealFormat("Still needed: %1$@ of %2$@", ledgerQuantity(shortage), row.ingredient.name)
        }
        return mealFormat("%lld ingredients still needed", Int64(idea.missingIngredients.count))
    case .needsReview:
        if !idea.review.eligibility.blocked.isEmpty { return pantryMealText("Check meal preferences") }
        if let row = idea.uncertainIngredients.first {
            return mealFormat("Check %@", row.ingredient.name)
        }
        return pantryMealText("Check before cooking")
    }
}

private struct MealFacts: View {
    let recipe: MealTemplate

    var body: some View {
        let portions = mealFormat("Serves %@", amountText(recipe.servings))
        let time = recipe.leadTimeMinutes.map { mealFormat("%lld min", Int64($0)) } ?? pantryMealText("Time unknown")
        Text(verbatim: time + " · " + portions).font(.subheadline).foregroundStyle(Theme.secondary)
    }
}

private struct MealStatus: View {
    let idea: TonightMealModel.PantryIdea?
    var body: some View {
        let ready = idea?.readiness == .ready
        Label(pantryMealStatus(idea), systemImage: ready ? "checkmark.circle.fill" : "circle.dotted")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ready ? Theme.onSelection : Theme.action)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(ready ? Theme.selection : Theme.canvas, in: RoundedRectangle(cornerRadius: 8))
            .fixedSize(horizontal: false, vertical: true)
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
                        .foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                MealFacts(recipe: recipe)
                MealStatus(idea: idea)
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
    let actionIssue: DinnerPlanningError?
    let authorize: () -> Bool
    let choose: (PantryMealMatcher.Review) -> Void
    let shop: (PantryMealMatcher.Review, PantryMealMatcher.IngredientReview) -> Void
    let edit: (MealTemplate) -> Void
    let inspectFood: (TonightMealModel.Food) -> Void
    @ViewBuilder let memory: (MealIngredient) -> Memory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedStep: Int?
    private enum Anchor: Hashable { case step(Int) }
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var error: String?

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
                                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("pantryMeals.detail." + recipe.id.uuidString)
                                MealFacts(recipe: recipe)
                                MealStatus(idea: current).accessibilityIdentifier("pantryMeals.state." + recipe.id.uuidString)
                                if let current, model.isBundledRecipe(recipe),
                                   current.review.eligibility.unresolved.contains(.ingredientsUnknown) {
                                    Text(pantryMealText("This recipe lists the main ingredients. Check the labels on your packages for your saved food restrictions before cooking."))
                                        .font(.subheadline).foregroundStyle(Theme.secondary)
                                }
                            }.padding(.vertical, 4)
                            if let lot = model.selectedLot, let use = current?.review.projectedUse(from: lot) {
                                LabeledContent(tonightText("Would use from this batch"), value: ledgerQuantity(use.used))
                                LabeledContent(tonightText("Unreserved amount left afterward"), value: ledgerQuantity(use.remaining))
                            }
                            if !instructions.isEmpty, catalogOnly || current?.readiness == .ready {
                                Button(pantryMealText("View cooking steps")) {
                                    if reduceMotion { scroll.scrollTo(Anchor.step(0), anchor: .top) }
                                    else { withAnimation { scroll.scrollTo(Anchor.step(0), anchor: .top) } }
                                    if UIAccessibility.isVoiceOverRunning {
                                        Task { await Task.yield(); focusedStep = 0 }
                                    }
                                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.viewMethod")
                            }
                        }
                        if let current {
                            pantryEvidence(current)
                        } else {
                            Section(pantryMealText("Ingredients")) {
                                ForEach(recipe.ingredients) { ingredient in
                                    VStack(alignment: .leading) {
                                        Text(verbatim: ingredient.name).font(.headline)
                                        Text(verbatim: ingredient.reviewedAmountLabel).foregroundStyle(Theme.secondary)
                                    }.accessibilityElement(children: .combine)
                                }
                                Text(pantryMealText("Set up My Pantry to check what’s available for this meal."))
                            }
                        }
                        method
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
                        if let current { kitchen(current) }
                        if let error { Text(verbatim: error).foregroundStyle(Theme.error) }
                    } else {
                        Text(tonightText("Refresh before reviewing this match."))
                    }
                }.listRowBackground(Theme.surface)
            }.listStyle(.insetGrouped).workingSurface()
        }
            .navigationTitle(pantryMealText("Recipe")).navigationBarTitleDisplayMode(.inline)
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
                                if authorize(), self.idea?.review == current.review { shop(current.review, row) }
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
            let title = tonightText("Reviewed pantry match")
            let selection = model.matches[recipe.id]?[ingredient.id]
            let selected = foods.first { $0.id == selection }
            let picker = Picker(title, selection: Binding(get: { model.matches[recipe.id]?[ingredient.id] }, set: { food in
                change { try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food) }
            })) {
                Text(tonightText("Not matched")).tag(UUID?.none)
                ForEach(foods) { food in
                    let name = food.packLabel ?? food.name
                    let sameName = foods.contains { $0.id != food.id && ($0.packLabel ?? $0.name) == name }
                    Text(verbatim: sameName ? name + " · " + food.detail : name).tag(Optional(food.id))
                }
            }
            let id = "tonight.match." + ingredient.id.uuidString
            if typeSize.isAccessibilitySize {
                journalStackedMenu(title, value: selected.map { $0.packLabel ?? $0.name } ?? tonightText("Not matched"), id: id) {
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
                ForEach(candidates, id: \.0.id) { ingredient, food in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: mealFormat("%1$@ → %2$@", ingredient.name, food.packLabel ?? food.name))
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

    @ViewBuilder private func kitchen(_ current: TonightMealModel.PantryIdea) -> some View {
        Section(pantryMealText("Kitchen and preferences")) {
            if let required = recipe.eligibilityEvidence?.requiredAppliances, !required.isEmpty {
                Text(verbatim: mealFormat("Equipment: %@", required.formatted(.list(type: .and))))
                if model.requiresEquipmentCheck(for: recipe) {
                    Button(pantryMealText("I have this equipment")) {
                        change { try model.confirmEquipment(for: recipe) }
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
