import SwiftUI
import CoreDomain

/// The private source must stay the same while membership is open. A seat
/// change alone does not invalidate that source or authorize a different shop.
@MainActor struct ThreeDinnerBasketOpening {
    let origin: DinnerFeatureModel.ChosenMealsOrigin?
    let shopID: UUID
    let revision: UUID
    let planningRevision: UUID

    struct Setup {
        let days: [Date]
        let selected: Set<UUID>
    }

    init(model: DinnerFeatureModel, shop: ShoppingLedger) {
        origin = model.chosenMealsOrigin
        shopID = shop.id
        revision = shop.revisionID
        planningRevision = model.state.revisionID
    }

    func matches(_ model: DinnerFeatureModel) -> Bool {
        guard let origin, origin == model.chosenMealsOrigin, model.basketPrepAccess(),
              model.localIdeaWorkspaceID != nil, model.budgetVisible,
              let shop = model.shop, shop.id == shopID, shop.revisionID == revision,
              model.state.revisionID == planningRevision, model.phaseProvider(shopID) == .draft
        else { return false }
        return true
    }

    /// Initial paid entry and an explicit start after gaining access use the
    /// same recipe filter and the shop's current local day.
    func setup(_ model: DinnerFeatureModel) -> Setup? {
        guard matches(model), model.paid, let shop = model.shop else { return nil }
        let recipes = Self.eligibleRecipes(model)
        var templates = Set<UUID>()
        let distinctRecipes = recipes.filter { templates.insert($0.template.id).inserted }
        let selected = Set(distinctRecipes.prefix(12).map(\.id))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: shop.basis.timeZoneIdentifier) ?? .current
        let today = calendar.startOfDay(for: model.clock())
        let dates = Array((0..<366).lazy.compactMap { offset -> Date? in
            guard let date = calendar.date(byAdding: .day, value: offset, to: today),
                  let day = try? MealDay(date: date, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
                  !shop.mealOccurrences.contains(where: { $0.removedAt == nil && $0.scheduledDay?.hasSameCivilDate(as: day) == true }),
                  !model.state.weekNotes.contains(where: { $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day) }) else { return nil }
            return date
        }.prefix(3))
        return Setup(days: dates + Array(repeating: today, count: 3 - dates.count), selected: selected)
    }

    static func eligibleRecipes(_ model: DinnerFeatureModel) -> [AcceptedDinner] {
        model.state.acceptedDinners.filter {
            !$0.template.ingredients.isEmpty && MealEligibilityPolicy.evaluate(profile: model.mealPreferences, template: $0.template).eligible
        }
    }
}

struct ThreeDinnerBasketView: View {
    @ObservedObject var model: DinnerFeatureModel
    @Environment(\.advanceToDinnerApply) private var advance
    @Environment(\.closeDinnerDecision) private var close
    @Environment(\.dinnerHousehold) private var household
    @State private var opening: ThreeDinnerBasketOpening
    @State private var started: Bool
    @State private var days: [Date]
    @State private var minutes = ["", "", ""]
    @State private var lunch = 0
    @State private var budget = ""
    @State private var selected: Set<UUID>
    @State private var groceries: [DinnerBasketGroceryDraft] = []
    @State private var plans: [ThreeDinnerBasket.Plan] = []
    private enum Step: Int { case nights, groceries, combinations }
    private enum ReadingPosition { case groceryHeading, combinationsHeading, reviewButton, searchButton, feedback }
    @State private var step: Step = .nights
    @State private var returning = false
    @FocusState private var field: String?
    @AccessibilityFocusState private var readingPosition: ReadingPosition?
    @State private var message: String?
    @State private var rejectedSwap: UUID?
    @State private var searching = false
    @State private var editingFreeDinner = false
    init(model: DinnerFeatureModel, shop: ShoppingLedger) {
        self.model = model
        let opening = ThreeDinnerBasketOpening(model: model, shop: shop)
        let setup = opening.setup(model)
        _opening = State(initialValue: opening)
        _started = State(initialValue: setup != nil)
        _selected = State(initialValue: setup?.selected ?? [])
        _days = State(initialValue: setup?.days ?? [])
    }
    private var eligibleSource: Bool { opening.matches(model) }
    private var current: Bool { started && eligibleSource && model.paid }
    private var eligibleRecipes: [AcceptedDinner] { ThreeDinnerBasketOpening.eligibleRecipes(model) }
    private var eligibleCount: Int { Set(eligibleRecipes.map(\.template.id)).count }
    private var selectedCount: Int { Set(recipes.map(\.template.id)).count }
    private var recipes: [AcceptedDinner] { eligibleRecipes.filter { selected.contains($0.id) } }
    var body: some View {
        if editingFreeDinner {
            DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true, isDecisionRoot: true,
                                 reviewPresentation: .inPlaceClosingDecisionOnSave)
                .dinnerAccess(model, budget: true, keepsOrigin: true)
        } else { basket }
    }

    private var basket: some View {
        Group {
            if current {
                // Each step owns a Form. Keep the originating Form mounted so Back
                // restores its actual offset, disclosures and controls on both OSes.
                ZStack {
                    page(.nights) {
                        if eligibleCount < 3 { insufficientRecipes } else { setup }
                    }
                    if step != .nights {
                        page(.groceries) { evidence }
                    }
                    if step == .combinations {
                        page(.combinations) { results }
                    }
                }
                .task(id: step) {
                    let destination = step
                    await Task.yield()
                    guard !Task.isCancelled, current, step == destination else { return }
                    switch destination {
                    case .nights: if returning { readingPosition = .reviewButton }
                    case .groceries: readingPosition = returning ? .searchButton : .groceryHeading
                    case .combinations: readingPosition = .combinationsHeading
                    }
                }
            } else { gate }
        }.disabled(searching).overlay { if searching { ProgressView() } }
            .keyboardDoneAction(visible: field != nil, title: ledgerText("Done"), identifier: "dinner.basket.keyboardDone") { field = nil }
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .dinnerAccess(model, budget: true)
            .onChange(of: days) { _, _ in message = nil }
    }

    private func open(_ destination: Step) {
        returning = destination.rawValue < step.rawValue
        readingPosition = nil
        field = nil
        message = nil
        rejectedSwap = nil
        step = destination
    }

    private func page<Content: View>(_ page: Step, @ViewBuilder content: () -> Content) -> some View {
        WorkingForm {
            switch page {
            case .nights: heading("Three dinners, one basket", id: "dinner.basket.title")
            case .groceries:
                heading("Review groceries and prices", id: "dinner.basket.groceriesHeading")
                    .accessibilityFocused($readingPosition, equals: .groceryHeading)
            case .combinations:
                heading("Dinner combinations", id: "dinner.basket.combinationsHeading")
                    .accessibilityFocused($readingPosition, equals: .combinationsHeading)
            }
            if let shop = model.shop, current {
                JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            content()
            if let message, step == page, rejectedSwap == nil { feedback(message) }
            DinnerFeedback(model: model)
        }
        .scrollDismissesKeyboard(.interactively)
        .opacity(step == page ? 1 : 0)
        .allowsHitTesting(step == page)
        .accessibilityHidden(step != page)
    }

    private func feedback(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.warning)
            .accessibilityFocused($readingPosition, equals: .feedback)
            .task(id: text) { readingPosition = .feedback }
    }

    private func heading(_ key: String, id: String) -> some View {
        Text(dinnerPlanText(key))
            .marketJournalTitle(.title).accessibilityAddTraits(.isHeader)
            .fixedSize(horizontal: false, vertical: true)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            .listRowBackground(Color.clear)
            .accessibilityIdentifier(id)
    }

    private var gate: some View {
        WorkingForm {
            heading("Three dinners, one basket", id: "dinner.basket.title")
            if eligibleSource && !started {
                // Keep the sample, membership sheet and manual navigation link
                // mounted until the shopper explicitly chooses the new tool.
                Section {
                    if model.paid {
                        WorkingRecordHeading(dinnerText("Your planning seat is ready"),
                            detail: dinnerText("Choose three open nights and review the groceries before adding anything to your list."),
                            systemImage: "calendar")
                        Button(dinnerText("Start planning three dinners")) {
                            guard !started, !editingFreeDinner, model.editable, let setup = opening.setup(model) else { return }
                            selected = setup.selected
                            days = setup.days
                            started = true
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(!model.editable)
                        .accessibilityIdentifier("dinner.basket.start")
                    } else {
                        WorkingRecordHeading(dinnerText("Plan three nights together"),
                            detail: dinnerText("With a planning seat, choose three open dates, compare saved recipes and review one grocery list before adding the dinners."),
                            systemImage: "calendar")
                            .accessibilityIdentifier("dinner.basket.benefit")
                    }
                }
                Section(dinnerText("Included with Free")) {
                    Text(dinnerText("Add one dinner at a time. You can use the same grocery list for all of them."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if #available(iOS 18, *) {
                        manualDinner
                    } else {
                        // Reuse the decision sheet. Pushing the editor from this live Form stalls on iOS 17.
                        Button(dinnerPlanText("Plan one dinner")) {
                            guard model.editable, eligibleSource, !started else { return }
                            editingFreeDinner = true
                        }
                        .disabled(!model.editable)
                        .accessibilityIdentifier("dinner.basket.manual")
                    }
                }
                Section {
                    Text(dinnerText("The example compares two fictional dinners. Your dates, prices and groceries stay as they are."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if #available(iOS 18, *) {
                        MembershipSampleLink(household: household)
                    } else {
                        DinnerToolSheetButton(identifier: "membership.sample") { MembershipSampleLabel() } tool: {
                            MembershipDinnerSampleView(household: household)
                        }
                    }
                } header: { Text(dinnerPlanText("Try a sample basket")) }
                if let household {
                    Section {
                        HouseholdDiscoveryLink(household: household, accessibilityID: "dinner.basket.membership", origin: .basket)
                    }
                }
            } else {
                Text(dinnerText(eligibleSource && started && !model.paid
                    ? "This basket needs a current planning seat. Return to Dinners to plan one meal at a time."
                    : "The pickup or dinner plan changed. Make a new preview before applying."))
                if let close { Button(dinnerPlanText("Return to Dinners"), action: close) }
            }
        }
    }
    private var manualDinner: some View {
        NavigationLink(dinnerPlanText("Plan one dinner")) {
            DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true,
                                 reviewPresentation: .inPlaceClosingDecisionOnSave)
        }
        .disabled(!model.editable)
        .accessibilityIdentifier("dinner.basket.manual")
    }

    private var insufficientRecipes: some View {
        Section {
            Text(dinnerPlanFormat("Eligible saved recipes: %lld of 3 needed.", Int64(eligibleCount)))
                .marketJournalTitle(.title2)
            Text(dinnerText("Choose different saved dinners with ingredients that meet your meal requirements."))
                .foregroundStyle(Theme.secondary)
            NavigationLink(dinnerPlanText(eligibleCount == 2 ? "Save a third recipe" : "Save a reusable dinner")) {
                DinnerTemplateEditor(model: model, purpose: .reusable)
            }.disabled(!model.editable)
            manualDinner
        } header: { Text(dinnerPlanText("Start with three saved recipes")) }
    }

    @ViewBuilder private var setup: some View {
        Section(dinnerText("Choose three open nights")) {
            Text(dinnerText("Choose dates first. Then check quantities and pack prices before comparing menus."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(0..<3, id: \.self) { index in
                DatePicker(dinnerPlanFormat("Night %lld", Int64(index + 1)), selection: $days[index], displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: model.shop?.basis.timeZoneIdentifier ?? "") ?? .current)
                    .accessibilityIdentifier("dinner.basket.night.\(index)")
            }
        }
        Section(dinnerPlanText("Saved recipes")) {
            ForEach(recipes.prefix(3)) { dinner in
                let duration = dinner.template.leadTimeMinutes.map { dinnerPlanFormat("%lld minutes", Int64($0)) }
                LabeledContent(dinner.template.title, value: duration ?? dinnerPlanText("Time unknown"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if recipes.count > 3 {
                Text(dinnerFormat("Other recipes selected: %d", recipes.count - 3))
            } else if recipes.isEmpty {
                Text(dinnerText("Select at least three different recipes below."))
            }
        }
        Section {
            DisclosureGroup(dinnerPlanText("Time, budget and lunch portions")) {
                ForEach(0..<3, id: \.self) { index in
                    labeledField(dinnerPlanFormat("Night %lld · available minutes", Int64(index + 1)), text: $minutes[index], keyboard: .numberPad)
                }
                labeledField(dinnerPlanFormat("Grocery subtotal budget (%@, optional)", (model.shop?.basis.currency ?? .groceryDefault()).rawValue), text: $budget, keyboard: .decimalPad)
                Stepper(dinnerPlanFormat("Additional lunch portions per dinner: %lld", Int64(lunch)), value: $lunch, in: 0...20)
                Text(dinnerPlanText("Choose three open nights. Each new lunch hold comes from the recipe’s unassigned servings."))
                    .font(.footnote)
            }
        }
        if let shop = model.shop {
            let holds = shop.contributions.filter { $0.removedAt == nil && $0.source.isProtected }
            let meals = shop.mealOccurrences.filter { $0.removedAt == nil && $0.servingGroups.contains(where: \.isProtected) }
            if !holds.isEmpty || !meals.isEmpty {
                Section(dinnerPlanText("Existing holds")) {
                    ForEach(holds) { row in
                        if case .protectedNeed(let purpose) = row.source {
                            Text(dinnerPlanFormat("%@ · %@ · %@", row.productName, dinnerQuantity(row.quantity), purpose))
                        }
                    }
                    ForEach(meals) { meal in
                        ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                            Text(dinnerPlanFormat("%@ · %@ · %@", meal.title, group.name, dinnerFormat("Servings: %@", group.servings.description)))
                        }
                    }
                }
            }
        }
        Section {
            DisclosureGroup(dinnerPlanText("Change selected recipes")) {
                ForEach(eligibleRecipes) { recipe in
                    Toggle(isOn: Binding(get: { selected.contains(recipe.id) }, set: { enabled in
                        if enabled { selected.insert(recipe.id) } else { selected.remove(recipe.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(recipe.template.title)
                            Text(recipe.template.leadTimeMinutes.map { dinnerPlanFormat("%lld minutes", Int64($0)) } ?? dinnerPlanText("Time unknown")).font(.caption)
                        }
                    }.disabled(!selected.contains(recipe.id) && selected.count >= 12)
                }
            }
        } footer: {
            Text(dinnerPlanFormat("Recipes selected: %lld. Choose 3–12. Timed nights need recipes with a saved duration.", Int64(selectedCount)))
        }
        Button(dinnerPlanText("Review groceries and prices")) {
            guard current, let shop = model.shop, let workspace = model.localIdeaWorkspaceID else { return }
            do {
                let dates = try civilDays(shop)
                for (index, day) in dates.enumerated() {
                    let occupied = shop.mealOccurrences.contains { $0.removedAt == nil && $0.scheduledDay?.hasSameCivilDate(as: day) == true }
                    let away = model.state.weekNotes.contains { $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day) }
                    if dates.prefix(index).contains(day) || occupied || away {
                        message = dinnerPlanFormat("Choose a different date for night %lld. Each night must be open and used once.", Int64(index + 1))
                        return
                    }
                }
                _ = try minutes.map { try DinnerEntry.minutes($0, maximum: 1440) }
                _ = try DinnerEntry.money(budget, currency: shop.basis.currency)
                groceries = try DinnerBasketGroceryDraft.prepare(recipes: recipes, shop: shop, history: model.workspace.packSelections,
                                                                 workspace: workspace, preserving: groceries)
                    .sorted { $0.reviewPriority < $1.reviewPriority }
                open(.groceries)
            } catch { model.report(error) }
        }.buttonStyle(PrimaryAction()).disabled(selectedCount < 3)
            .accessibilityIdentifier("dinner.basket.review")
            .accessibilityFocused($readingPosition, equals: .reviewButton)
    }
    @ViewBuilder private var evidence: some View {
        Section { Text(dinnerPlanText("Review the current list and recipe ingredients. Combine rows only when the same product can cover each need. Enter dated pack evidence or leave the price open.")) }
        ForEach($groceries) { $row in
            Section(row.label.name) {
                if row.needsPriceReview {
                    Label(dinnerPlanText("The recipe selection changed. Review this grocery’s pack and price again."),
                          systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.medium))
                }
                if row.existingLine != nil { Text(dinnerPlanFormat("Already on list · %@", dinnerQuantity(row.existingQuantity))) }
                ForEach(row.members) { member in
                    LabeledContent(member.recipeTitle, value: dinnerQuantity(member.quantity))
                }
                if !row.label.notes.isEmpty { Text(row.label.notes) }
                if !row.label.exclusions.isEmpty { Text(dinnerPlanFormat("Exclusions · %@", row.label.exclusions.joined(separator: ", "))) }
                let multiple = row.members.count + (row.existingLine == nil ? 0 : 1) > 1
                if multiple {
                    Toggle(dinnerPlanText("Use the same grocery for these needs"), isOn: $row.combine)
                        .toggleStyle(LabeledRowToggleStyle())
                        .accessibilityIdentifier("dinner.basket.combine." + row.id.uuidString)
                    if !row.combine {
                        Text(dinnerText("Separate recipe needs stay unpriced."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
                if !multiple || row.combine || row.existingLine != nil {
                    if !row.priceDetailsExpanded {
                        packSummary(row)
                    }
                    DisclosureGroup(dinnerPlanText("Pack and store evidence"), isExpanded: $row.priceDetailsExpanded) {
                        labeledField(dinnerPlanText("Usable quantity per pack"), text: $row.amount, keyboard: .numbersAndPunctuation, rowID: row.id)
                        Picker(dinnerText("Unit"), selection: $row.unit) {
                            ForEach(UnitOfMeasure.allCases, id: \.self) { Text(dinnerUnit($0)).tag($0) }
                        }
                        labeledField(dinnerFormat("Price per pack in %@", (model.shop?.basis.currency ?? .groceryDefault()).rawValue), text: $row.price, keyboard: .decimalPad, rowID: row.id)
                        labeledField(dinnerPlanText("Store and pack label"), text: $row.source, keyboard: .default, rowID: row.id)
                        DatePicker(dinnerPlanText("Price observed"), selection: $row.observed, in: ...Date(), displayedComponents: .date)
                    }
                }
            }
        }
        Button(dinnerPlanText("Find dinner combinations")) { search() }
            .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.basket.search")
            .accessibilityFocused($readingPosition, equals: .searchButton)
        Button(dinnerPlanText("Change nights or recipes")) { open(.nights) }
            .accessibilityIdentifier("dinner.basket.backToNights")
    }
    @ViewBuilder private func packSummary(_ row: DinnerBasketGroceryDraft) -> some View {
        if row.price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(dinnerPlanText("Price missing")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
        } else if let price = try? DinnerEntry.money(row.price, currency: row.origin.currency) {
            LabeledContent(dinnerFormat("Price per pack in %@", row.origin.currency.rawValue), value: dinnerMoney(price))
            if let pack = try? DinnerEntry.quantity(row.amount, unit: row.unit), pack.amount > .zero {
                LabeledContent(dinnerPlanText("Usable quantity per pack"), value: dinnerQuantity(pack))
            } else {
                Text(dinnerText("Enter a usable pack size to estimate this grocery.")).foregroundStyle(Theme.warning)
            }
            if row.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(dinnerText("Add the store and pack label to use this price.")).foregroundStyle(Theme.warning)
            } else {
                Text(verbatim: row.source + " · " + row.observed.formatted(date: .abbreviated, time: .omitted))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        } else {
            Text(dinnerText("Check the price per pack.")).foregroundStyle(Theme.warning)
        }
    }

    @ViewBuilder private var results: some View {
        if !plans.isEmpty {
            Text(dinnerText("Swap one dinner to keep the other two. You’ll review all three dates and grocery changes before saving."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        } else {
            Text(dinnerPlanText("No combination fits these nights, portions, times and known prices."))
            Button(dinnerPlanText("Change nights or recipes")) { open(.nights) }
        }
        ForEach(Array(plans.enumerated()), id: \.offset) { offset, plan in
            Section(dinnerPlanFormat("Option %lld", Int64(offset + 1))) {
                ForEach(Array(plan.meals.enumerated()), id: \.offset) { index, meal in
                    VStack(alignment: .leading) {
                        VStack(alignment: .leading) {
                            Text(days[index], style: .date)
                                .environment(\.timeZone, TimeZone(identifier: model.shop?.basis.timeZoneIdentifier ?? "") ?? .current)
                            Text(meal.template.title).font(.headline)
                            ForEach(meal.template.servingGroups.filter(\.isProtected)) { group in
                                Text(dinnerProtectedServings(group))
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("dinner.basket.meal." + meal.id.uuidString)
                        Button(dinnerPlanText("Swap this meal")) {
                            var pins: [Int: UUID] = [:]
                            for (i, keep) in plan.meals.enumerated() where i != index { pins[i] = keep.id }
                            search(pins: pins, exclude: [meal.id])
                        }.buttonStyle(.borderless)
                            .accessibilityLabel(dinnerPlanFormat("Swap %@", meal.template.title))
                        if rejectedSwap == meal.id, let message { feedback(message) }
                    }.accessibilityElement(children: .contain)
                }
                if lunch > 0 { Text(dinnerPlanFormat("Additional lunch portions per dinner: %lld", Int64(lunch))) }
                switch plan.priceCoverage {
                case .unpriced:
                    Text(dinnerPlanText("No groceries priced yet")).font(.headline)
                        .accessibilityIdentifier("dinner.basket.priceCoverage")
                    Text(dinnerPlanText("A pack price and usable quantity are needed to estimate the basket."))
                case .partial(let known, let missing):
                    Text(dinnerPlanFormat("Known grocery subtotal · %@", dinnerMoney(known))).marketJournalTitle(.title2)
                        .accessibilityIdentifier("dinner.basket.priceCoverage")
                    Text(dinnerPlanFormat("Unpriced groceries: %lld. The total is uncertain.", Int64(missing))).accessibilityIdentifier("dinner.basket.missing")
                case .complete(let subtotal):
                    Text(dinnerPlanFormat("Estimated grocery subtotal · %@", dinnerMoney(subtotal))).marketJournalTitle(.title2)
                        .accessibilityIdentifier("dinner.basket.priceCoverage")
                }
                if case .partial = plan.priceCoverage {
                    let missing = plan.lines.filter { $0.cost == nil }.map { $0.food.name }
                    Text(dinnerFormat("Still unpriced · %@", missing.formatted(.list(type: .and))))
                        .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !budget.isEmpty, plan.missing > 0 {
                    Text(dinnerPlanText("Missing prices leave your budget unconfirmed."))
                }
                Text(dinnerPlanText("Grocery estimate before tax, fees and stock deductions.")).font(.footnote)
                DisclosureGroup(dinnerPlanText("Groceries and price sources")) {
                    ForEach(plan.lines) { line in
                        VStack(alignment: .leading) {
                            Text(line.food.name).bold()
                            if !line.recipes.isEmpty { Text(line.recipes.joined(separator: " · ")) }
                            if let count = line.packs, let offer = line.food.offer {
                                Text(dinnerPlanFormat("Whole packs: %lld", count))
                                if let size = offer.usableQuantity, let price = offer.price {
                                    Text(dinnerPlanFormat("%@ per pack · %@", dinnerQuantity(size), dinnerMoney(price)))
                                }
                            }
                            Text(line.cost.map { dinnerMoney($0) } ?? dinnerPlanText("Unpriced"))
                            if let source = line.food.source, !source.isEmpty, let date = line.food.observedAt {
                                Text(source); Text(date, style: .date)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
                Button(dinnerPlanText("Review adding these dinners")) {
                    guard current, model.editable, let shop = model.shop else { return }
                    do {
                        let changes = try ThreeDinnerBasket.changes(for: plan, days: civilDays(shop), lunch: Rational(Int64(lunch)),
                                                                    lunchName: dinnerPlanText("Reserved lunch"))
                        if model.prepare(changes, tool: .threeDinnerBasket, expectedRevision: opening.revision) { advance?() }
                    } catch { model.report(error) }
                }.buttonStyle(PrimaryAction()).disabled(!model.editable)
                    .accessibilityIdentifier("dinner.basket.reviewDinners")
            }
        }
        Button(dinnerPlanText("Back to grocery review")) { open(.groceries) }
            .accessibilityIdentifier("dinner.basket.backToGroceries")
    }
    private func labeledField(_ label: String, text: Binding<String>, keyboard: UIKeyboardType, rowID: UUID? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(verbatim: ""))
                .focused($field, equals: (rowID?.uuidString ?? "") + label)
                .keyboardType(keyboard)
                .textFieldStyle(WorkingInputStyle())
        }
    }

    private func civilDays(_ shop: ShoppingLedger) throws -> [MealDay] { try days.map { try MealDay(date: $0, timeZoneIdentifier: shop.basis.timeZoneIdentifier) } }
    private func search(pins: [Int: UUID] = [:], exclude: Set<UUID> = []) {
        guard current, let shop = model.shop else { return }
        do {
            let dates = try civilDays(shop), cap = try DinnerEntry.money(budget, currency: shop.basis.currency), holds = try Rational(Int64(lunch))
            let limits = try minutes.map { try DinnerEntry.minutes($0, maximum: 1440) }
            var foods: [ThreeDinnerBasket.Food] = []
            for row in groceries {
                do { foods += try row.resolved(currency: shop.basis.currency) }
                catch {
                    message = dinnerPlanFormat("Review the pack size, price and store for %@.", row.label.name)
                    return
                }
            }
            let access = try model.access(for: opening.shopID), state = model.state, choices = recipes, now = model.clock()
            searching = true
            Task {
                defer { searching = false }
                do {
                    let options = try await Task.detached(priority: .userInitiated) {
                        try ThreeDinnerBasket.search(recipes: choices, days: dates, minutes: limits, lunch: holds, budget: cap,
                            foods: foods, shop: shop, state: state, access: access, now: now, pins: pins, exclude: exclude)
                    }.value
                    guard current else { return }
                    rejectedSwap = nil
                    if options.isEmpty, !pins.isEmpty, let replacing = dates.indices.first(where: { pins[$0] == nil }) {
                        rejectedSwap = exclude.first
                        message = dinnerPlanFormat("No other saved dinner fits %@.", dinnerDay(dates[replacing]))
                        return
                    }
                    plans = options
                    if step != .combinations { open(.combinations) } else { message = nil }
                } catch { model.report(error) }
            }
        } catch { model.report(error) }
    }
}
