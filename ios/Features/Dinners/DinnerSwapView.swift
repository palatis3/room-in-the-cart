import SwiftUI
import CoreDomain

struct DinnerSwapView: View {
    @ObservedObject var model: DinnerFeatureModel
    let meal: MealOccurrence
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.advanceToDinnerApply) private var advance
    @Environment(\.closeDinnerDecision) private var close
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var owner: DinnerFeatureModel.EditorIdentity?
    @State private var groupID: UUID?
    @State private var options: [DinnerSwapOption] = []
    @State private var selected: UUID?
    @State private var matches: [UUID: UUID] = [:]

    var body: some View {
        WorkingForm {
            if owner == model.editorIdentity, model.accessAvailable {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(dinnerText("Current dinner")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        Text(verbatim: meal.title).marketJournalTitle(.title2)
                        Text(meal.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"))
                        Text(dinnerFormat("Servings: %@", meal.servings.description)).foregroundStyle(Theme.secondary)
                    }.dinnerPaper().listRowInsets(EdgeInsets())
                    if !meal.servingGroups.isEmpty {
                        if meal.servingGroups.contains(where: { !$0.isProtected }) {
                            DinnerOptionField(title: dinnerText("Portion to replace")) {
                                Picker(dinnerText("Portion to replace"), selection: $groupID) {
                                    Text(dinnerText("Choose a portion")).tag(nil as UUID?)
                                    ForEach(meal.servingGroups.filter { !$0.isProtected }) { group in
                                        Text(dinnerFormat("%@ · %@", group.name, dinnerFormat("Servings: %@", group.servings.description)))
                                            .tag(Optional(group.id))
                                    }
                                }
                            }
                        }
                        ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                            Label(dinnerProtectedServings(group), systemImage: "lock.fill").font(.subheadline)
                        }
                    }
                }
                Section {
                    Text(dinnerText(model.paid && model.budgetVisible
                        ? "Review the ingredient changes and any available costs before you swap. Food you set aside stays protected."
                        : "Review the ingredient changes before you swap. Food you set aside stays protected."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if options.contains(where: \.canChoose) {
                        MealChoiceWordingLink(refresh: {
                            if pickup.pantryIsActive { return await pickup.refreshPantryStock() }
                            return pickup.ready
                        }, makeSource: wordingChoices)
                    }
                    if options.contains(where: { !$0.suggestions.isEmpty }) {
                        Text(kitchenPlanText("Dinners with more possible pantry matches appear first. Check each food before using it."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    ForEach(options.filter(\.canChoose)) { optionRow($0) }
                    if options.allSatisfy({ !$0.canChoose }), meal.servingGroups.isEmpty || groupID != nil {
                        Text(dinnerText("Review a recipe for the selected servings in the dinner library. Free includes three favorites."))
                    }
                } header: {
                    DinnerSectionTitle(dinnerText("Replacement dinner"), symbol: "arrow.triangle.2.circlepath")
                }
                if let option = options.first(where: { $0.id == selected && $0.canChoose }) {
                    Section {
                        Text(verbatim: option.title).font(.headline)
                        if !option.template.ingredients.isEmpty {
                            Text(dinnerText("Match only foods you recognize. Leave an ingredient unmatched if you’re unsure."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        ForEach(option.template.ingredients) { ingredient in
                            if let food = option.suggestions.first(where: { $0.amounts[.init(option.template.id, ingredient.id)] != nil }),
                               let amount = ingredient.quantity, matches[ingredient.id] == nil {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: ingredient.name).font(.headline)
                                    Text(kitchenPlanFormat("%@ needed · %@ available", dinnerQuantity(amount), dinnerQuantity(food.free)))
                                        .font(.subheadline)
                                    Button(kitchenPlanFormat("Confirm this food · %@", food.name)) {
                                        matches[ingredient.id] = food.id
                                    }
                                    .buttonStyle(.borderless)
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("swap.confirmFood." + ingredient.id.uuidString)
                                }
                            }
                            ingredientPicker(ingredient, for: option)
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Match replacement ingredients"), symbol: "link")
                    }
                    Button(dinnerText("Review this swap")) {
                        do {
                            let reviewed = try model.prepareSwap(option, pickup: pickup, reviewedFoods: matches)
                            if model.installSwap(reviewed, pickup: pickup) { advance?() }
                        } catch { model.report(error) }
                    }.buttonStyle(PrimaryAction()).disabled(!model.editable).accessibilityIdentifier("swap.preview")
                }
                Section {
                    if !meal.servingGroups.isEmpty, groupID == nil {
                        Text(dinnerText(meal.servingGroups.allSatisfy(\.isProtected)
                            ? "All portions of this dinner are protected." : "Choose the serving group to replace."))
                    } else {
                        let unavailable = options.filter { !$0.canChoose }
                        if !unavailable.isEmpty {
                            DisclosureGroup(dinnerText("Why some dinners are unavailable")) {
                                ForEach(unavailable) { optionRow($0) }
                            }
                        }
                    }
                    NavigationLink(dinnerText("Dinner library")) { DinnerLibraryView(model: model) }
                        .accessibilityIdentifier("swap.library")
                }
                DinnerFeedback(model: model)
            }
        }.navigationTitle(dinnerText("Swap this dinner")).dinnerAccess(model)
            .onAppear {
                guard owner == nil || owner == model.editorIdentity else { close?(); return }
                owner = model.editorIdentity
                reload()
            }
            .onChange(of: groupID) { _, _ in reload() }
            .onChange(of: pickup.pantrySnapshot?.state) { _, _ in
                if owner == model.editorIdentity { reload() }
            }
            .onChange(of: model.paid) { _, _ in
                if owner == model.editorIdentity { reload() }
            }
            .onChange(of: model.editorIdentity) { _, current in if current != owner { close?() } }
    }

    private func optionRow(_ option: DinnerSwapOption) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if selected != option.id { selected = option.id; matches = [:] }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: option.canChoose ? (selected == option.id ? "checkmark.circle.fill" : "circle") : "lock")
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: option.title).font(Theme.editorialFont(.title3))
                        Text(dinnerFormat("Servings: %@", option.template.servings.description)).font(.subheadline)
                        if !option.suggestions.isEmpty {
                            Text(kitchenPlanFormat("Check at home · %@", dinnerGroceryNames(option.suggestions.map(\.name))))
                                .font(.subheadline)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .foregroundStyle(selected == option.id ? Theme.onSelection : Theme.ink)
                .background {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Theme.selection)
                        .opacity(selected == option.id ? 1 : 0)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!option.canChoose)
                .accessibilityAddTraits(selected == option.id ? .isSelected : [])
                .accessibilityIdentifier("swap.option." + option.id.uuidString)
            if let issue = option.issue { Text(issueText(issue)).font(.subheadline).foregroundStyle(Theme.secondary) }
            ForEach(Array((option.eligibility.blocked + option.eligibility.unresolved +
                          option.eligibility.softDifferences).enumerated()), id: \.offset) { _, issue in
                Text(tonightIssue(issue)).font(.subheadline)
            }
        }
    }

    private func ingredientPicker(_ ingredient: MealIngredient, for option: DinnerSwapOption) -> some View {
        let choice = Binding<UUID?>(get: { matches[ingredient.id] }, set: { value in
            guard selected == option.id, groupID == option.groupID else { return }
            matches[ingredient.id] = value
        })
        return DinnerOptionField(title: ingredient.name) {
            Picker(ingredient.name, selection: choice) {
                Text(dinnerText("Leave unmatched")).tag(nil as UUID?)
                ForEach(option.foods) { food in
                    Text(food.name + " · " + food.detail).tag(Optional(food.id))
                }
            }
        }
    }

    private func reload() {
        selected = nil; matches = [:]
        do { options = try model.swapOptions(occurrenceID: meal.id, groupID: groupID, pickup: pickup) }
        catch { options = []; model.report(error) }
    }

    private func wordingChoices() throws -> MealChoiceSource {
        let group = groupID, chosen = selected, reviewedMatches = matches, currentOwner = owner
        return try MealChoiceSource.swap(model, pickup: pickup, occurrence: meal.id, group: group, displayed: options,
            authorized: { currentOwner != nil && model.editorIdentity == currentOwner && groupID == group && selected == chosen && matches == reviewedMatches }) { id in
            if selected != id { selected = id; matches = [:] }
        }
    }

    private func issueText(_ issue: DinnerSwapOption.Issue) -> String {
        switch issue {
        case .servingsMismatch: dinnerText("Review a recipe with the same serving count as this portion.")
        case .protectedTarget: dinnerText("This portion is protected.")
        case .targetNeedsGroup: dinnerText("Choose the serving group to replace.")
        case .linkedTarget: dinnerText("Review the existing grocery links before changing this dinner.")
        case .unavailableRecipe: dinnerText("Review the saved recipe before using it here.")
        case .paidAccessRequired: dinnerText("Add this recipe to your favorites or use an active planning seat.")
        }
    }
}

struct DinnerSwapEvidenceView: View {
    let review: DinnerSwapReview
    let showPrices: Bool
    var showBasket = false
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Text(dinnerText("Current dinner")).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(verbatim: review.original.title).font(.headline)
                Text(review.original.scheduledDay.map(dinnerDay) ?? dinnerText("Unscheduled"))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(dinnerText("Replacement dinner")).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(verbatim: review.replacement.title).marketJournalTitle(.title2)
                Text(dinnerFormat("Servings: %@", review.replacement.servings.description))
            }.dinnerPaper(DinnerTint.sage).listRowInsets(EdgeInsets())
            ForEach(review.ingredients) { ingredient in
                VStack(alignment: .leading) {
                    Text(ingredient.name).font(.headline)
                    LabeledContent(dinnerText("Before"), value: dinnerQuantity(ingredient.before))
                    LabeledContent(dinnerText("After"), value: dinnerQuantity(ingredient.after))
                }.accessibilityElement(children: .combine)
            }
        } header: {
            DinnerSectionTitle(dinnerText("Dinner swap"), symbol: "arrow.triangle.2.circlepath")
        }
        if !review.foods.isEmpty {
            Section(dinnerText("Affected food and packages")) {
                ForEach(review.foods) { food in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(food.name).font(.headline)
                        LabeledContent(dinnerText("Before"), value: dinnerQuantity(food.beforeNeeded))
                        LabeledContent(dinnerText("After"), value: dinnerQuantity(food.afterNeeded))
                        ForEach(Array(food.free.enumerated()), id: \.offset) { _, quantity in
                            LabeledContent(dinnerText("Available"), value: dinnerQuantity(quantity))
                        }
                        ForEach(food.holds) { hold in
                            LabeledContent(hold.protected ? dinnerFormat("Protected for %@", hold.name) : dinnerFormat("Reserved for %@", hold.name),
                                           value: dinnerQuantity(hold.quantity))
                        }
                        if food.unresolved { Text(dinnerText("Available quantity needs review.")) }
                        if let label = food.packageLabel { Text(label) }
                        if let before = food.beforePacks, let after = food.afterPacks {
                            LabeledContent(dinnerText("Packages before and after"),
                                           value: dinnerFormat("%lld to %lld", before, after))
                        } else { Text(dinnerText("Package count needs review.")) }
                        if showPrices {
                            if let price = food.packagePrice { LabeledContent(dinnerText("Price per package"), value: dinnerMoney(price)) }
                            if let source = food.priceSource { Text(source) }
                            if let observed = food.priceDate { Text(observed.formatted(date: .abbreviated, time: .omitted)) }
                            if let before = food.beforeCost, let after = food.afterCost {
                                LabeledContent(dinnerText("Item cost before and after"), value: dinnerFormat("%@ to %@", dinnerMoney(before), dinnerMoney(after)))
                            }
                            Text(dinnerText("Confirm the current price."))
                        }
                    }
                }
            }
        }
        if showPrices, showBasket, let before = review.basketBefore, let after = review.basketAfter,
           let basis = review.preview.budgetBasis {
            Section(dinnerText("Basket after confirmed stock")) {
                LabeledContent(dinnerText("Known grocery subtotal before"), value: dinnerMoney(before.known))
                LabeledContent(dinnerText("Known grocery subtotal after"), value: dinnerMoney(after.known))
                LabeledContent(dinnerText("Unpriced lines before and after"), value: dinnerFormat("%d to %d", before.unpriced.count, after.unpriced.count))
                if let change = try? after.pricedChange(from: before) {
                    LabeledContent(dinnerText("Change in comparable priced groceries"), value: dinnerMoney(change))
                } else { Text(dinnerText("Price coverage changed or is unknown. Review the lines separately.")) }
                if let cap = basis.cap {
                    LabeledContent(dinnerBudgetScope(basis.capScope), value: dinnerMoney(cap))
                    if basis.capScope == .wholeShop, let subtotal = after.known,
                       let difference = try? subtotal.subtracting(cap) {
                        if difference.minorUnits > 0 {
                            LabeledContent(dinnerText("Estimated priced groceries above cap"), value: dinnerMoney(difference))
                        } else {
                            Text(dinnerText("Priced groceries are within the cap. The final checkout amount is unconfirmed."))
                        }
                    }
                }
                Text(dinnerText("Estimates use the reviewed pack prices. Taxes, fees and other checkout adjustments need separate review."))
            }
        }
        if !review.retained.isEmpty {
            Section(dinnerText("Food retained for reuse")) {
                ForEach(review.retained) { lot in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(lot.name).font(.headline)
                        if lot.purchased { Text(dinnerText("Purchased food")) }
                        Text(pantryPlacePath(lot.location, lot.namedPlace) + " · " + pantryCount(lot.count))
                        Text(lot.confirmedAt.formatted(date: .abbreviated, time: .shortened))
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct DinnerSwapUndoSection: View {
    @ObservedObject var model: DinnerFeatureModel
    let receipt: DinnerApplyReceipt
    @EnvironmentObject private var pickup: PickupModel
    @State private var reviewing = false
    var body: some View {
        if let effect = receipt.swapEffect {
            Section(dinnerText("Dinner swap")) {
                if reviewing {
                    LabeledContent(dinnerText("Replacement dinner"), value: effect.replacement.title)
                    LabeledContent(dinnerText("Dinner to restore"), value: effect.original.title)
                    Button(dinnerText("Confirm Undo")) {
                        Task { if await model.undoSwap(receipt, pickup: pickup) { reviewing = false } }
                    }.disabled(!model.editable).accessibilityIdentifier("swap.undo.confirm")
                    Button(dinnerText("Keep this swap")) { reviewing = false }
                } else {
                    Button(dinnerText("Review Undo for this swap")) { reviewing = true }
                        .accessibilityIdentifier("swap.undo.review")
                }
            }
        }
    }
}
