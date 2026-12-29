import CoreDomain
import SwiftUI

func pantryMealText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryMealDiscovery")
}

private func mealFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: pantryMealText(key), locale: .current, arguments: values)
}

func pantrySuggestionLabel(_ idea: TonightMealModel.PantryIdea) -> String {
    mealFormat("Possible ingredients: %@", idea.candidateNames.formatted(.list(type: .and)))
}

func pantryMealStatus(_ idea: TonightMealModel.PantryIdea?, showPossibleNames: Bool = false) -> String {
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
        if !idea.candidateNames.isEmpty {
            return showPossibleNames ? pantrySuggestionLabel(idea) : pantryMealText("Check ingredients and amounts")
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

func cookingQuantity(_ quantity: Quantity) -> String {
    if quantity.unit == .cup, quantity.amount > .zero, quantity.amount < .one {
        return mealFormat("%@ cup", cookingAmount(quantity.amount))
    }
    return cookingAmount(quantity.amount) + " " + pantryUnit(quantity.unit, singular: quantity.amount > .zero && quantity.amount <= .one)
}

/// Preserve ledger wording for whole counts and use cooking fractions for partial amounts.
func mealBatchQuantity(_ quantity: Quantity) -> String {
    quantity.amount.denominator > 1 ? cookingQuantity(quantity) : ledgerQuantity(quantity)
}

/// A comparison against one measured portion only. It cannot credit inventory,
/// infer a package conversion or authorize a shopping amount.
func recipePortionShortfall(required: Quantity?, measurements: [Quantity]) -> Quantity? {
    guard let required, required.amount > .zero, measurements.count == 1, let measured = measurements.first,
          measured.unit == required.unit, measured.amount > .zero, measured.amount < required.amount,
          let difference = try? required.amount.subtracting(measured.amount) else { return nil }
    return Quantity(amount: difference, unit: required.unit, originalLiteral: difference.description)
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
    let highlights = held.isEmpty && idea.candidateNames.isEmpty ? possible.map { [$0] } ?? [] : held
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

struct MealFacts: View {
    let recipe: MealTemplate

    var body: some View {
        let portions = mealFormat("Serves %@", amountText(recipe.servings))
        let time = recipe.leadTimeMinutes.map { mealFormat("%lld min", Int64($0)) } ?? pantryMealText("Time unknown")
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Image(systemName: "clock").accessibilityHidden(true)
                    Text(verbatim: time)
                }
                HStack(spacing: 6) {
                    Image(systemName: "person.2").accessibilityHidden(true)
                    Text(verbatim: portions)
                }
            }.fixedSize()
            Text(verbatim: time + " · " + portions)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.medium)).monospacedDigit()
        .foregroundStyle(Theme.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: time + " · " + portions))
    }
}

/// Keep the amount beside a short name and below a long one, without truncating either.
struct MealIngredientLine: View {
    let ingredient: MealIngredient
    var body: some View {
        let name = Text(verbatim: ingredient.name)
        let amount = Text(verbatim: ingredient.reviewedAmountLabel)
            .fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.action)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                name.fixedSize()
                Spacer(minLength: 0)
                amount.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                name
                amount
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

enum MealReadingAnchor: Hashable {
    case summary, step(Int)
}

/// Both reading routes use the same jump targets and respect the system's motion preference.
struct MealReadingActions: View {
    let recipe: MealTemplate
    let showsBookmark: Bool
    let hasSteps: Bool
    let scroll: ScrollViewProxy
    let identifier: String
    let focusFirstStep: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = typeSize > .large
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        layout {
            if showsBookmark { CatalogRecipeBookmarkButton(recipe: recipe) }
            if hasSteps {
                Button {
                    if reduceMotion { scroll.scrollTo(MealReadingAnchor.step(0), anchor: .top) }
                    else { withAnimation { scroll.scrollTo(MealReadingAnchor.step(0), anchor: .top) } }
                    if UIAccessibility.isVoiceOverRunning {
                        Task { @MainActor in await Task.yield(); focusFirstStep() }
                    }
                } label: {
                    Text(pantryMealText("View cooking steps"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.action)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityIdentifier(identifier)
            }
        }
        if showsBookmark {
            PublicDinnerShare(recipe: recipe)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
        }
    }
}

struct MealReturnToRecipe: View {
    let scroll: ScrollViewProxy
    let complete: Bool
    let focusTitle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                if reduceMotion { scroll.scrollTo(MealReadingAnchor.summary, anchor: .top) }
                else { withAnimation { scroll.scrollTo(MealReadingAnchor.summary, anchor: .top) } }
                if UIAccessibility.isVoiceOverRunning {
                    Task { @MainActor in await Task.yield(); focusTitle() }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.up").accessibilityHidden(true)
                    Text(pantryMealText("Back to recipe summary"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.borderless)
                .accessibilityIdentifier("pantryMeals.backToSummary")
            if complete {
                Text(pantryMealText("These checkmarks reset when you leave the recipe."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MealMethodHeading: View {
    let total: Int
    let checked: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pantryMealText("Method")).marketJournalTitle(.title3)
                if total > 0 {
                    Text(verbatim: checked == total ? pantryMealText("All steps checked. Enjoy!") :
                         checked == 0 ? pantryMealText("Tap each step as you go.") :
                         mealFormat("Steps checked · %1$lld of %2$lld", Int64(checked), Int64(total)))
                        .font(.subheadline).foregroundStyle(checked == total ? Theme.action : Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if total > 0 {
                DinnerPear(checked == total ? .checked : .cook, size: typeSize.isAccessibilitySize ? 40 : 52,
                           acknowledgement: checked)
            }
        }.textCase(nil).accessibilityElement(children: .combine)
    }
}

/// This checklist is a place marker while reading. It never records a cooked dinner or changes stock.
struct MealInstructionRow: View {
    let index: Int
    let instruction: String
    @Binding var checked: Set<Int>
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let marked = checked.contains(index)
        Button {
            if marked { checked.remove(index) }
            else { checked.insert(index) }
        } label: {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                Group {
                    if marked { Image(systemName: "checkmark") }
                    else { Text(verbatim: (index + 1).formatted()) }
                }
                .font(.subheadline.bold()).monospacedDigit()
                .padding(.horizontal, 6).padding(.vertical, 3)
                .frame(minWidth: 30, minHeight: 30)
                .foregroundStyle(marked ? Theme.onSelection : Theme.action)
                .background(marked ? Theme.selection : Theme.action.opacity(0.09), in: Capsule())
                Text(verbatim: instruction)
                    .foregroundStyle(Theme.ink).lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: mealFormat("Step %lld", Int64(index + 1)) + ". " + instruction))
        .accessibilityAddTraits(marked ? .isSelected : [])
        .accessibilityHint(pantryMealText(marked ? "Uncheck this step." : "Check off this step for this visit."))
    }
}

struct PantryMealStatusView: View {
    let idea: TonightMealModel.PantryIdea?
    var body: some View {
        let ready = idea?.readiness == .ready
        let highlighted = idea != nil && !ready
        let symbol: String = switch idea?.readiness {
        case .ready: "checkmark.circle.fill"
        case .needsReview: "questionmark.circle"
        case .missingOne, .missingSeveral: "cart"
        case nil: "circle.dotted"
        }
        VStack(alignment: .leading, spacing: 6) {
            Label(pantryMealStatus(idea), systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(highlighted ? Theme.action : Theme.ink)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(ready ? DinnerTint.sage : highlighted ? DinnerTint.lavender : Theme.canvas,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            if let idea {
                ForEach(Array(pantryCardEvidence(idea).enumerated()), id: \.offset) { _, line in
                    Text(verbatim: line).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Illustration belongs only to the unchanged bundled rice dish. Saved versions can change identity or ingredients.
func pantryMealHasPhoto(_ recipe: MealTemplate, bundled: Bool) -> Bool {
    bundled && recipe == DinnerPatternCatalog.patterns.first
}

/// The image fills the available width without widening the list row.
struct MealPhoto: View {
    let height: CGFloat
    var body: some View {
        Color.clear.frame(height: height)
            .overlay { Image(decorative: "PantryRiceBowls").resizable().scaledToFill() }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct PantryMealIdeaRow: View {
    let recipe: MealTemplate
    let idea: TonightMealModel.PantryIdea?
    let pantryHint: String?
    let showsPhoto: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 9) {
                if showsPhoto { MealPhoto(height: 142) }
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: recipe.title).font(Theme.editorialFont(.title3))
                        .foregroundStyle(Theme.ink).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.action).accessibilityHidden(true)
                }
                MealFacts(recipe: recipe)
                PantryMealStatusView(idea: idea)
                if let reason = idea?.tasteReason {
                    Text(verbatim: reason.label).font(.footnote).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let pantryHint {
                    Text(verbatim: pantryHint).font(.subheadline).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
            .accessibilityHint(pantryMealText("Open the recipe to review ingredients and steps."))
            .accessibilityIdentifier("pantryMeals.idea." + recipe.id.uuidString)
    }
}

struct PantryMealIdeaDetail<Memory: View>: View {
    @ObservedObject var model: TonightMealModel
    let recipe: MealTemplate
    let catalogOnly: Bool
    let refreshing: Bool
    let bundled: Bool
    let actionIssue: DinnerPlanningError?
    let authorize: () -> Bool
    let choose: (PantryMealMatcher.Review) -> Void
    let hasShoppingReceipt: (UUID) -> Bool
    let shop: (PantryMealMatcher.Review, PantryMealMatcher.IngredientReview) -> Void
    let edit: (MealTemplate) -> Void
    let inspectFood: (TonightMealModel.Food) -> Void
    let recount: (InventoryLot, MealIngredient) -> Void
    @ViewBuilder let memory: (MealIngredient) -> Memory
    @Environment(\.verticalSizeClass) private var heightClass
    @AccessibilityFocusState private var focusedStep: Int?
    @AccessibilityFocusState private var summaryFocused: Bool
    @AccessibilityFocusState private var titleFocused: Bool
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
    @State private var checkedSteps = Set<Int>()
    @State private var portionRoute: MealPortionRoute?
    @State private var checkedPortions: [UUID: [UUID: MealPortionCheck]] = [:]

    private var idea: TonightMealModel.PantryIdea? {
        catalogOnly ? nil : model.pantryIdeas.first { $0.review.recipe == recipe }
    }

    private func shoppingTitle(saved: Bool) -> String {
        saved ? pantryMealText("View what you added") : pantryMealText("Review missing amount for shopping")
    }

    private var instructions: [String] {
        (recipe.recipeSteps ?? []).map(\.instruction).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let current = idea
        ScrollViewReader { scroll in
            let details = JournalList(sectionSpacing: 14) {
                Group {
                    if catalogOnly || current != nil {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(verbatim: recipe.title).marketJournalTitle(.title)
                                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("pantryMeals.detail." + recipe.id.uuidString)
                                    .accessibilityFocused($titleFocused)
                                MealFacts(recipe: recipe)
                                if pantryMealHasPhoto(recipe, bundled: bundled) {
                                    MealPhoto(height: current.map(equipmentIsNext) == true ? 88 : 132)
                                }
                                PantryMealStatusView(idea: current).accessibilityFocused($summaryFocused)
                                    .accessibilityIdentifier("pantryMeals.state." + recipe.id.uuidString)
                                if let current {
                                    if equipmentIsNext(current) {
                                        equipmentButton(scroll).buttonStyle(PrimaryAction())
                                    }
                                    forKitchen(current)
                                    if current.readiness == .missingOne, let row = current.missingIngredients.first, actionIssue == nil {
                                        Button(shoppingTitle(saved: hasShoppingReceipt(row.id))) {
                                            shop(current.review, row)
                                        }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.reviewShortfall")
                                    }
                                }
                                if let current, model.isBundledRecipe(recipe),
                                   current.review.eligibility.unresolved.contains(.ingredientsUnknown) {
                                    Text(pantryMealText("This recipe lists the main ingredients. Check the labels on your packages for your saved food restrictions before cooking."))
                                        .font(.subheadline).foregroundStyle(Theme.secondary)
                                }
                                MealReadingActions(recipe: recipe, showsBookmark: bundled, hasSteps: !instructions.isEmpty,
                                                   scroll: scroll, identifier: "pantryMeals.viewMethod") { focusedStep = 0 }
                            }.padding(.vertical, 4).id(MealReadingAnchor.summary)
                            if let lot = model.selectedLot, let use = current?.review.projectedUse(from: lot) {
                                LabeledContent(tonightText("Would use from this batch"), value: mealBatchQuantity(use.used))
                                LabeledContent(tonightText("Unreserved amount left afterward"), value: mealBatchQuantity(use.remaining))
                            }
                        }
                        if let current, current.review.eligibility.eligible, let input = model.input {
                            suggestedMatches(current, scroll: scroll)
                            portionChecks(current, input: input)
                        }
                        Section {
                            ForEach(recipe.ingredients) { ingredient in
                                MealIngredientLine(ingredient: ingredient)
                            }
                        } header: {
                            DinnerSectionTitle(pantryMealText("Ingredients"), symbol: "list.bullet")
                        } footer: {
                            if catalogOnly {
                                Text(pantryMealText("Set up My Pantry to check what’s available for this meal."))
                            }
                        }
                        method(scroll)
                        if let current { pantryEvidence(current) }
                        if current != nil, let actionIssue {
                            if actionIssue == .paidAccessRequired {
                                WorkingRecordHeading(mtr("You can still read this recipe"),
                                                     detail: mtr("You can plan by hand for free. For automatic grocery changes, use one of your three favorites or check your Household planning access."),
                                                     systemImage: "book")
                                    .accessibilityIdentifier("pantryMeals.planningAccess")
                            } else {
                                Text(tonightText("Refresh before reviewing this match.")).foregroundStyle(Theme.secondary)
                            }
                        } else if !pinPlan {
                            planAction(current)
                        }
                        if let current { kitchen(current, scroll: scroll) }
                        if let error { Text(verbatim: error).foregroundStyle(Theme.error) }
                    } else {
                        Text(tonightText("Refresh before reviewing this match."))
                    }
                }.listRowBackground(Theme.surface)
            }.listStyle(.insetGrouped)
            // Give the pinned action its own layout and hit area. Insetting
            // a List allowed the bottom food row to extend under this button.
            VStack(spacing: 0) {
                details.clipped()
                if pinPlan && (catalogOnly || current != nil) {
                    planAction(current)
                        .padding(.horizontal).padding(.vertical, 8)
                        .background(.bar)
                }
            }
            // Preserve the List and its scroll anchor across the paired-store read.
            // Hide all previous claims and actions, including from accessibility.
            .opacity(refreshing ? 0 : 1)
            .disabled(refreshing).allowsHitTesting(!refreshing).accessibilityHidden(refreshing)
            .overlay {
                if refreshing {
                    VStack(spacing: 12) {
                        Text(verbatim: recipe.title).marketJournalTitle(.title2)
                        ProgressView(tonightText("Refreshing recipes and pantry…"))
                    }.padding()
                }
            }
        }
            .onChange(of: recipe) { _, _ in checkedSteps = [] }
            .onChange(of: refreshing) { _, pending in
                if pending { formChoice = nil }
            }
            .onChange(of: model.input) { old, new in
                guard old != new else { return }
                checkedPortions = [:]
                portionRoute = nil
                formChoice = nil
            }
            .navigationTitle(pantryMealText("Recipe")).navigationBarTitleDisplayMode(.inline)
            .sheet(item: $portionRoute) { route in
                NavigationStack {
                    if (refreshing && model.input == route.input) || portionIsCurrent(route) {
                        MealPortionEditor(route: route) { checked in
                            guard portionIsCurrent(route) else { return false }
                            checkedPortions[route.ingredient.id, default: [:]][route.lot.id] = checked
                            portionRoute = nil
                            return true
                        }
                        .opacity(refreshing ? 0 : 1).disabled(refreshing)
                        .allowsHitTesting(!refreshing).accessibilityHidden(refreshing)
                        .overlay { if refreshing { ProgressView(tonightText("Refreshing recipes and pantry…")) } }
                    } else {
                        Text(tonightText("Refresh before reviewing this match."))
                        Button(ledgerText("Done")) { portionRoute = nil }
                    }
                }.privacySensitive()
            }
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

    private var pinPlan: Bool { !typeSize.isAccessibilitySize && heightClass != .compact }

    @ViewBuilder private func planAction(_ current: TonightMealModel.PantryIdea?) -> some View {
        if actionIssue == nil {
            if let current, current.readiness != .needsReview, model.canPlanFromPantry(current.review) {
                Button(pantryMealText("Plan this dinner")) {
                    guard authorize(), self.idea?.review == current.review else { return }
                    choose(current.review)
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.plan")
            } else if bundled, model.batch == nil, current == nil || current?.readiness == .needsReview,
                      current?.review.eligibility.eligible != false {
                NavigationLink(pantryMealText("Plan this dinner")) {
                    SavedDinnerHandoffView(recipe: recipe, isCatalog: true)
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.planByDate")
            }
        }
    }

    private func portionIsCurrent(_ route: MealPortionRoute) -> Bool {
        guard authorize(), !model.busy, model.input == route.input, recipe == route.recipe,
              pickup.pantrySnapshot?.lots.contains(route.lot) == true, let current = idea,
              current.review.eligibility.eligible, current.review == route.review else { return false }
        return model.portionLots(for: route.ingredient, in: current).contains(route.lot)
    }

    private func currentMeasurements(for ingredient: MealIngredient) -> [UUID: MealPortionCheck] {
        guard let checks = checkedPortions[ingredient.id] else { return [:] }
        return checks.filter { id, check in
            check.route.ingredient == ingredient && check.route.lot.id == id && portionIsCurrent(check.route)
        }
    }

    @ViewBuilder private func portionChecks(_ current: TonightMealModel.PantryIdea, input: TonightMealModel.Input) -> some View {
        let rows = current.review.numericIngredients.filter { !model.portionLots(for: $0.ingredient, in: current).isEmpty }
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    let lots = model.portionLots(for: row.ingredient, in: current)
                    let checks = currentMeasurements(for: row.ingredient)
                    ForEach(lots) { lot in
                        let route = MealPortionRoute(recipe: recipe, ingredient: row.ingredient, lot: lot,
                                                     input: input, review: current.review)
                        Button {
                            guard portionIsCurrent(route) else { return }
                            portionRoute = route
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: lot.name).font(.headline).foregroundStyle(Theme.ink)
                                    Text(verbatim: route.batchLabel).font(.subheadline).foregroundStyle(Theme.secondary)
                                    if let check = checks[lot.id] {
                                        Text(verbatim: mealFormat("Measured for this recipe: %@", cookingQuantity(check.measured)))
                                        if !row.needsShoppingCountReview, let needed = row.ingredient.quantity,
                                           let shortfall = recipePortionShortfall(required: needed, measurements: checks.values.map(\.measured)) {
                                            Text(verbatim: mealFormat("This batch is %1$@ short of the %2$@ needed.",
                                                                      cookingQuantity(shortfall), cookingQuantity(needed)))
                                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink)
                                                .accessibilityIdentifier("pantryMeals.portionShortfall." + lot.id.uuidString)
                                        }
                                    } else {
                                        Text(verbatim: route.prompt)
                                    }
                                }.fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).foregroundStyle(Theme.action)
                            .accessibilityIdentifier("pantryMeals.portion." + row.id.uuidString + "." + lot.id.uuidString)
                    }
                }
            } header: {
            DinnerSectionTitle(pantryMealText("Check by batch"), symbol: "scalemass")
            } footer: {
                Text(pantryMealText("These measurements are just for this recipe. They don’t change your pantry or count as confirmed stock."))
            }.listRowBackground(Theme.surface)
        }
    }

    @ViewBuilder private func forKitchen(_ idea: TonightMealModel.PantryIdea) -> some View {
        if idea.needsThawCheck {
            Text(pantryMealText("Check the package instructions and the form the recipe needs. Only update storage if you moved the food."))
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
            let lots = model.recountLots(for: food, in: pickup.pantrySnapshot?.lots ?? [])
            if !lots.isEmpty {
                ForEach(lots) { lot in
                    Button {
                        if authorize(), self.idea?.review == idea.review { recount(lot, row.ingredient) }
                    } label: {
                        Label(mealFormat("Check %1$@ · %2$@", lot.name, pantryPlacePath(lot.location, lot.namedPlace)), systemImage: "scalemass")
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.recount." + lot.id.uuidString)
                }
            }
        }
    }

    @ViewBuilder private func pantryEvidence(_ current: TonightMealModel.PantryIdea) -> some View {
        Section {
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
                        let absent = model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id)
                        if ingredient.checkedWithoutAmount != true && !absent {
                            reviewFormSuggestion(row)
                            matchPicker(ingredient)
                            memory(ingredient)
                        }
                        if absent {
                            Button(pantryMealText("Check this ingredient again")) {
                                change { try model.recheckIngredient(row.ingredient, in: recipe) }
                            }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                        }
                        if current.missingIngredients.contains(where: { $0.id == row.id }) {
                            let saved = hasShoppingReceipt(row.id)
                            Button {
                                shop(current.review, row)
                            } label: {
                                Label(shoppingTitle(saved: saved), systemImage: saved ? "list.bullet.rectangle" : "cart.badge.plus")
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
            DinnerSectionTitle(pantryMealText("From your pantry"), symbol: "cabinet")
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
                        Text(verbatim: mealFormat("Free in this batch: %@", mealBatchQuantity(lot.usable)))
                    }
                }
            }.font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    private func evidence(_ row: PantryMealMatcher.IngredientReview) -> String {
        if row.ingredient.checkedWithoutAmount == true { return tonightText("Checked by hand · unmeasured") }
        if row.needsShoppingCountReview { return mealFormat("Check how %@ is counted.", row.ingredient.name) }
        if model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) { return pantryMealText("You confirmed none is available.") }
        if !row.hasConfirmedStock {
            let checks = currentMeasurements(for: row.ingredient)
            if checks.count == 1, let check = checks.values.first {
                return mealFormat("You measured %@ for this recipe. It hasn’t been counted as pantry stock.", cookingQuantity(check.measured))
            }
            if checks.count > 1 {
                return pantryMealText("You measured these batches separately for this recipe. The measurements haven’t been counted as pantry stock.")
            }
        }
        guard let foodID = row.foodID else { return pantryMealText("Choose the matching pantry food.") }
        guard !row.hasUnresolvedStock, row.covered || model.input?.partiallyUncountedFoods.contains(foodID) != true, let coverage = row.coverage, coverage.issues.isEmpty, let amount = coverage.allocated else {
            return pantryMealText("Check the pantry amount.")
        }
        let assigned = Quantity(amount: amount, unit: coverage.unit, originalLiteral: amount.description)
        return mealFormat("Free stock credited: %@", mealBatchQuantity(assigned))
    }

    @ViewBuilder private func reviewFormSuggestion(_ row: PantryMealMatcher.IngredientReview) -> some View {
        if bundled, row.foodID == nil, let input = model.input {
            let foods = model.candidateFoods(for: row.ingredient, in: recipe)
            if foods.contains(where: { !model.canLinkGroupedFood($0, to: row.ingredient, in: recipe) }) {
                Text(pantryMealText("These batches have different labels. Check their forms in My Pantry before using them together."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else if foods.count == 1, let food = foods.first,
                      model.suggestedFoods(for: row.ingredient, in: recipe).isEmpty {
                Button(mealFormat("Check %@", food.packLabel ?? food.name)) {
                    guard authorize(), model.input == input else { return }
                    formChoice = FormChoice(ingredient: row.ingredient, food: food, input: input)
                }.buttonStyle(.borderless).frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("pantryMeals.checkForm." + row.id.uuidString)
                Button(pantryMealText("Skip this match")) {
                    change { try model.declineSuggestion(for: row.ingredient, in: recipe) }
                }.buttonStyle(.borderless)
                    .lineLimit(nil).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityLabel(mealFormat("Skip match for %@", row.ingredient.name))
            }
        }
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
                        .disabled(!model.canLinkGroupedFood(food, to: ingredient, in: recipe))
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

    @ViewBuilder private func suggestedMatches(_ current: TonightMealModel.PantryIdea, scroll: ScrollViewProxy) -> some View {
        let candidates = current.uncertainIngredients.compactMap { row -> (MealIngredient,TonightMealModel.Food)? in
            guard row.foodID == nil, !model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: row.id) else { return nil }
            let foods = model.suggestedFoods(for: row.ingredient, in: recipe)
            guard foods.count == 1, let food = foods.first,
                  model.candidateFoods(for: row.ingredient, in: recipe).count == 1 else { return nil }
            return (row.ingredient,food)
        }
        if !candidates.isEmpty {
            Section {
                Text(pantryMealText("These matches are for this visit. To keep one, choose “Remember for this recipe” on that ingredient."))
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
                        }.buttonStyle(.borderless)
                            .lineLimit(nil).multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 44, alignment: .leading)
                            .accessibilityLabel(mealFormat("Skip match for %@", ingredient.name))
                    }
                }
                Button(pantryMealText("Confirm these food matches")) {
                    change {
                        try model.confirmSuggestions(Dictionary(uniqueKeysWithValues: candidates.map { ($0.0.id,$0.1.id) }), for: recipe)
                        if let idea, equipmentIsNext(idea) { showSummary(scroll) }
                    }
                }.buttonStyle(PrimaryAction())
                    .lineLimit(nil).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("pantryMeals.confirmMatches")
            } header: {
                DinnerSectionTitle(pantryMealText("Possible pantry matches"), symbol: "cabinet")
            }
        }
    }

    @ViewBuilder private func method(_ scroll: ScrollViewProxy) -> some View {
        Section {
            if !instructions.isEmpty {
                ForEach(Array(instructions.enumerated()), id: \.offset) { i, instruction in
                    MealInstructionRow(index: i, instruction: instruction, checked: $checkedSteps)
                        .id(MealReadingAnchor.step(i))
                        .accessibilityFocused($focusedStep, equals: i)
                        .accessibilityIdentifier("pantryMeals.step." + String(i))
                }
                MealReturnToRecipe(scroll: scroll, complete: checkedSteps.count == instructions.count) { titleFocused = true }
            } else { Text(pantryMealText("No cooking steps saved.")) }
        } header: {
            MealMethodHeading(total: instructions.count, checked: checkedSteps.count)
                .accessibilityIdentifier("pantryMeals.method")
        }
        if instructions.isEmpty, !recipe.notes.isEmpty {
            Section(pantryMealText("Recipe notes")) { Text(verbatim: recipe.notes) }
        }
    }

    // Keep the answer next to the question when the status asks about a
    // specific appliance. Never promote it over an unresolved food check.
    private func equipmentIsNext(_ current: TonightMealModel.PantryIdea) -> Bool {
        current.readiness == .needsReview && current.review.eligibility.eligible &&
            current.uncertainIngredients.isEmpty && current.candidateNames.isEmpty &&
            !current.needsThawCheck && current.needsEquipmentCheck && model.requiresEquipmentCheck(for: recipe)
    }

    private func showSummary(_ scroll: ScrollViewProxy) {
        Task { @MainActor in
            await Task.yield()
            guard !refreshing, idea != nil else { return }
            scroll.scrollTo(MealReadingAnchor.summary, anchor: .top)
            if UIAccessibility.isVoiceOverRunning { summaryFocused = true }
        }
    }

    private func equipmentButton(_ scroll: ScrollViewProxy) -> some View {
        Button(pantryMealText("I have this equipment")) {
            change {
                try model.confirmEquipment(for: recipe)
                showSummary(scroll)
            }
        }
        .accessibilityValue((recipe.eligibilityEvidence?.requiredAppliances ?? []).formatted(.list(type: .and)))
        .accessibilityIdentifier("pantryMeals.confirmEquipment")
    }

    @ViewBuilder private func kitchen(_ current: TonightMealModel.PantryIdea, scroll: ScrollViewProxy) -> some View {
        Section(pantryMealText("Kitchen and preferences")) {
            if let required = recipe.eligibilityEvidence?.requiredAppliances, !required.isEmpty {
                Text(verbatim: mealFormat("Equipment: %@", required.formatted(.list(type: .and))))
                if !equipmentIsNext(current), model.requiresEquipmentCheck(for: recipe) {
                    equipmentButton(scroll)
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
                    LabeledContent(pantryText("Storage location"), value: pantryPlacePath(lot.location, lot.namedPlace))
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
                        Button(mealFormat("Review a measured %@", mealBatchQuantity(required))) {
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

/// Storage and the units on a package say nothing about whether a food is cooked.
/// Only suggest draining when both the package and the recipe support it.
func mealPortionPrompt(batch: String, ingredient: String) -> String {
    let name = batch.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    let words = name.split { !$0.isLetter }
    let canned = words.contains("canned") || words.contains(where: { $0.hasPrefix("enlatad") }) ||
        zip(words, words.dropFirst()).contains { $0 == "en" && $1 == "lata" }
    if canned, let token = DinnerPatternCatalog.publicToken(for: ingredient),
       ["corn", "cooked_beans", "tuna"].contains(token) {
        return pantryMealText("Check the drained amount")
    }
    return pantryMealText("Check the form and amount")
}

/// A cook's measurement for one dish is a temporary recipe note. It must
/// never become a package conversion, a global count, or a grocery shortfall.
private struct MealPortionRoute: Identifiable {
    let id = UUID()
    let recipe: MealTemplate
    let ingredient: MealIngredient
    let lot: InventoryLot
    let input: TonightMealModel.Input
    let review: PantryMealMatcher.Review

    var batchLabel: String {
        let place = pantryPlacePath(lot.location, lot.namedPlace)
        let amount = lot.count.quantity.map(mealBatchQuantity) ?? pantryCount(lot.count, estimate: lot.countWording)
        let duplicates = input.reviewLots.filter {
            $0.name == lot.name && $0.location == lot.location && $0.namedPlace == lot.namedPlace
        }
        guard duplicates.count > 1 else { return place + " · " + amount }
        return place + " · " + amount + " · " + lot.confirmedAt.formatted(date: .abbreviated, time: .shortened)
            + " · " + String(lot.id.uuidString.suffix(4))
    }

    var prompt: String { mealPortionPrompt(batch: lot.name, ingredient: ingredient.name) }
}

private struct MealPortionCheck {
    let route: MealPortionRoute
    let measured: Quantity
}

private struct MealPortionEditor: View {
    let route: MealPortionRoute
    let confirm: (MealPortionCheck) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var reviewing = false
    @State private var stale = false
    @FocusState private var focused: Bool

    private var measured: Quantity? {
        guard let unit = route.ingredient.quantity?.unit, let amount = try? ListQuantityParser.numericAmount(text),
              amount > .zero else { return nil }
        return Quantity(amount: amount, unit: unit, originalLiteral: text)
    }

    var body: some View {
        ScrollViewReader { scroll in
            content
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    guard focused, !reviewing else { return }
                    scroll.scrollTo("portion.entry", anchor: .center)
                }
        }
    }

    private var content: some View {
        JournalList {
            Section(pantryMealText("Your batch")) {
                Text(verbatim: route.lot.name).marketJournalTitle(.title2)
                Text(verbatim: route.batchLabel)
                Text(verbatim: route.prompt).foregroundStyle(Theme.secondary)
            }
            Section(pantryMealText("For this recipe")) {
                LabeledContent(route.ingredient.name, value: route.ingredient.reviewedAmountLabel)
                if let unit = route.ingredient.quantity?.unit {
                    let label = mealFormat("Measured amount in %@", pantryUnit(unit, singular: false))
                    if reviewing, let measured {
                        LabeledContent(label, value: cookingQuantity(measured))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: label).font(.headline)
                            TextField(pantryMealText("Enter a number or fraction"), text: $text)
                                .focused($focused).submitLabel(.done).onSubmit { focused = false }
                                .keyboardType(.numbersAndPunctuation).textFieldStyle(WorkingInputStyle())
                                .accessibilityLabel(Text(verbatim: label)).accessibilityIdentifier("pantryMeals.portionAmount")
                            if !text.isEmpty, measured == nil {
                                Text(pantryMealText("Enter an amount greater than zero.")).foregroundStyle(Theme.error)
                            }
                        }.id("portion.entry")
                    }
                }
                Text(pantryMealText("These measurements are just for this recipe. They don’t change your pantry or count as confirmed stock."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            Section {
                if stale {
                    Text(tonightText("Refresh before reviewing this match."))
                } else if reviewing, let measured {
                    Button(pantryMealText("Confirm for this recipe")) {
                        stale = !confirm(.init(route: route, measured: measured))
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pantryMeals.portionConfirm")
                    Button(pantryMealText("Edit amount")) { reviewing = false }
                } else {
                    Button(pantryMealText("Review ingredient"), action: beginReview)
                        .buttonStyle(PrimaryAction()).disabled(measured == nil)
                        .accessibilityIdentifier("pantryMeals.portionReview")
                }
            }
        }
        .navigationTitle(pantryMealText(reviewing ? "Review ingredient" : "Check ingredient"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focused && !reviewing {
                HStack(spacing: 12) {
                    Button(ledgerText("Done")) { focused = false }
                        .frame(minWidth: 44, minHeight: 44)
                    Spacer(minLength: 0)
                    Button(pantryText("Review"), action: beginReview)
                        .fontWeight(.semibold)
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(measured == nil || stale)
                        .accessibilityLabel(pantryMealText("Review ingredient"))
                        .accessibilityIdentifier("pantryMeals.portionKeyboardReview")
                }
                .padding(.horizontal).background(.bar)
            }
        }
    }

    private func beginReview() {
        guard measured != nil, !reviewing, !stale else { return }
        focused = false
        reviewing = true
    }
}
