import SwiftUI
import CoreDomain

struct ThreeDinnerBasketView: View {
    @ObservedObject var model: DinnerFeatureModel
    @Environment(\.advanceToDinnerApply) private var advance
    @Environment(\.closeDinnerDecision) private var close
    @Environment(\.dinnerHousehold) private var household
    private struct Opening {
        let editor: DinnerFeatureModel.EditorIdentity?
        let shopID: UUID
        let revision: UUID
        let planningRevision: UUID
        let paid: Bool
    }
    @State private var opening: Opening
    @State private var days: [Date]
    @State private var minutes = ["", "", ""]
    @State private var lunch = 0
    @State private var budget = ""
    @State private var selected: Set<UUID>
    @State private var groceries: [DinnerBasketGroceryDraft] = []
    @State private var plans: [ThreeDinnerBasket.Plan] = []
    @State private var page = 0
    @State private var message: String?
    @State private var searching = false
    @State private var editingFreeDinner = false
    init(model: DinnerFeatureModel, shop: ShoppingLedger) {
        self.model = model
        _opening = State(initialValue: Opening(editor: model.editorIdentity, shopID: shop.id,
            revision: shop.revisionID, planningRevision: model.state.revisionID, paid: model.paid))
        guard model.paid, model.basketPrepAccess(), model.localIdeaWorkspaceID != nil, model.budgetVisible,
              model.phaseProvider(shop.id) == .draft else {
            _selected = State(initialValue: [])
            _days = State(initialValue: [Date](repeating: model.clock(), count: 3))
            return
        }
        let recipes = Self.eligibleRecipes(model)
        var templates = Set<UUID>()
        let distinctRecipes = recipes.filter { templates.insert($0.template.id).inserted }
        _selected = State(initialValue: Set(distinctRecipes.prefix(12).map(\.id)))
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
        _days = State(initialValue: dates + Array(repeating: today, count: 3 - dates.count))
    }
    private var eligibleSource: Bool {
        model.basketPrepAccess() && opening.editor != nil && opening.editor == model.editorIdentity && model.localIdeaWorkspaceID != nil && model.budgetVisible &&
            model.shop?.id == opening.shopID && model.shop?.revisionID == opening.revision && model.state.revisionID == opening.planningRevision &&
            model.phaseProvider(opening.shopID) == .draft
    }
    private var current: Bool { eligibleSource && opening.paid && model.paid }
    private static func eligibleRecipes(_ model: DinnerFeatureModel) -> [AcceptedDinner] {
        model.state.acceptedDinners.filter {
            !$0.template.ingredients.isEmpty && MealEligibilityPolicy.evaluate(profile: model.mealPreferences, template: $0.template).eligible
        }
    }
    private var eligibleRecipes: [AcceptedDinner] { Self.eligibleRecipes(model) }
    private var eligibleCount: Int { Set(eligibleRecipes.map(\.template.id)).count }
    private var selectedCount: Int { Set(recipes.map(\.template.id)).count }
    private var recipes: [AcceptedDinner] { model.state.acceptedDinners.filter { selected.contains($0.id) } }
    var body: some View {
        if editingFreeDinner {
            DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true, isDecisionRoot: true,
                                 reviewPresentation: .inPlaceClosingDecisionOnSave)
                .dinnerAccess(model, budget: true, keepsOrigin: true)
        } else { basket }
    }

    private var basket: some View {
        WorkingForm {
            Text(dinnerPlanText("Three dinners, one basket"))
                .marketJournalTitle(.title).accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("dinner.basket.title")
            if current {
                if page == 0 {
                    if eligibleCount < 3 { insufficientRecipes }
                    else { setup }
                }
                if page == 1 { evidence }
                if page == 2 { results }
                if let message { Text(message).accessibilityAddTraits(.updatesFrequently) }
                DinnerFeedback(model: model)
            } else if eligibleSource && !model.paid && !opening.paid {
                Section {
                    Text(dinnerPlanText("See how two dinners use the same groceries. The example uses fictional prices and leaves your list and week unchanged."))
                    if #available(iOS 18, *) {
                        MembershipSampleLink(household: household)
                    } else {
                        DinnerToolSheetButton(identifier: "membership.sample") { MembershipSampleLabel() } tool: {
                            MembershipDinnerSampleView(household: household)
                        }
                    }
                } header: { Text(dinnerPlanText("Try a sample basket")) }
                Section {
                    if #available(iOS 18, *) {
                        manualDinner
                    } else {
                        // Reuse the decision sheet. Pushing the editor from this live Form stalls on iOS 17.
                        Button(dinnerPlanText("Plan one dinner")) {
                            guard model.editable, eligibleSource, !model.paid, !opening.paid else { return }
                            editingFreeDinner = true
                        }
                        .disabled(!model.editable)
                        .accessibilityIdentifier("dinner.basket.manual")
                    }
                }
            } else {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
                if let close { Button(dinnerPlanText("Return to Dinners"), action: close) }
            }
        }.disabled(searching).overlay { if searching { ProgressView() } }
            .navigationTitle("").navigationBarTitleDisplayMode(.inline)
            .dinnerAccess(model, budget: true)
            .onChange(of: days) { _, _ in message = nil }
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
            NavigationLink(dinnerPlanText("Save a reusable dinner")) {
                DinnerTemplateEditor(model: model, purpose: .reusable)
            }.disabled(!model.editable)
            manualDinner
        } header: { Text(dinnerPlanText("Start with three saved recipes")) }
    }

    @ViewBuilder private var setup: some View {
        ForEach(0..<3, id: \.self) { index in
            Section(dinnerPlanFormat("Night %lld", Int64(index + 1))) {
                DatePicker(dinnerPlanText("Dinner date"), selection: $days[index], displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: model.shop?.basis.timeZoneIdentifier ?? "") ?? .current)
                labeledField(dinnerPlanText("Available minutes (optional)"), text: $minutes[index], keyboard: .numberPad)
            }
        }
        Section {
            DisclosureGroup(dinnerPlanText("Budget and lunch portions")) {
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
        } header: { Text(dinnerPlanText("Saved recipes")) } footer: {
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
                groceries = try DinnerBasketGroceryDraft.prepare(recipes: recipes, shop: shop, history: model.workspace.packSelections, workspace: workspace, preserving: groceries)
                page = 1; message = nil
            } catch { model.report(error) }
        }.buttonStyle(PrimaryAction()).disabled(selectedCount < 3)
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
                if multiple { Toggle(dinnerPlanText("Use the same grocery for these needs"), isOn: $row.combine) }
                if !multiple || row.combine || row.existingLine != nil {
                    DisclosureGroup(dinnerPlanText("Pack and store evidence"), isExpanded: $row.priceDetailsExpanded) {
                        labeledField(dinnerPlanText("Usable quantity per pack"), text: $row.amount, keyboard: .numbersAndPunctuation)
                        Picker(dinnerText("Unit"), selection: $row.unit) {
                            ForEach(UnitOfMeasure.allCases, id: \.self) { Text(dinnerUnit($0)).tag($0) }
                        }
                        labeledField(dinnerFormat("Price per pack in %@", (model.shop?.basis.currency ?? .groceryDefault()).rawValue), text: $row.price, keyboard: .decimalPad)
                        labeledField(dinnerPlanText("Store and pack label"), text: $row.source, keyboard: .default)
                        DatePicker(dinnerPlanText("Price observed"), selection: $row.observed, in: ...Date(), displayedComponents: .date)
                    }
                }
            }
        }
        Button(dinnerPlanText("Find dinner combinations")) { search() }.accessibilityIdentifier("dinner.basket.search")
        Button(dinnerPlanText("Change nights or recipes")) { page = 0; message = nil }
    }
    @ViewBuilder private var results: some View {
        if plans.isEmpty {
            Text(dinnerPlanText("No combination fits these nights, portions, times and known prices."))
            Button(dinnerPlanText("Change nights or recipes")) { page = 0; message = nil }
        }
        ForEach(Array(plans.enumerated()), id: \.offset) { offset, plan in
            Section(dinnerPlanFormat("Option %lld", Int64(offset + 1))) {
                ForEach(Array(plan.meals.enumerated()), id: \.offset) { index, meal in
                    VStack(alignment: .leading) {
                        Text(days[index], style: .date)
                            .environment(\.timeZone, TimeZone(identifier: model.shop?.basis.timeZoneIdentifier ?? "") ?? .current)
                        Text(meal.template.title).font(.headline)
                        Button(dinnerPlanText("Swap this meal")) {
                            var pins: [Int: UUID] = [:]
                            for (i, keep) in plan.meals.enumerated() where i != index { pins[i] = keep.id }
                            search(pins: pins, exclude: [meal.id])
                        }.buttonStyle(.borderless)
                    }
                }
                if lunch > 0 { Text(dinnerPlanFormat("Additional lunch portions per dinner: %lld", Int64(lunch))) }
                switch plan.priceCoverage {
                case .unpriced:
                    Text(dinnerPlanText("No groceries priced yet")).font(.headline)
                    Text(dinnerPlanText("A pack price and usable quantity are needed to estimate the basket."))
                case .partial(let known, let missing):
                    Text(dinnerPlanFormat("Known grocery subtotal · %@", dinnerMoney(known))).font(.headline)
                    Text(dinnerPlanFormat("Unpriced groceries: %lld. The total is uncertain.", Int64(missing)))
                case .complete(let subtotal):
                    Text(dinnerPlanFormat("Estimated grocery subtotal · %@", dinnerMoney(subtotal))).font(.headline)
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
                            if let count = line.packs { Text(dinnerPlanFormat("Whole packs: %lld", count)) }
                            Text(line.cost.map { dinnerMoney($0) } ?? dinnerPlanText("Unpriced"))
                            if let source = line.food.source, !source.isEmpty, let date = line.food.observedAt {
                                Text(source); Text(date, style: .date)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
                Button(dinnerPlanText("Review adding these dinners")) {
                    guard current, let shop = model.shop else { return }
                    do {
                        let changes = try ThreeDinnerBasket.changes(for: plan, days: civilDays(shop), lunch: Rational(Int64(lunch)),
                                                                    lunchName: dinnerPlanText("Reserved lunch"))
                        if model.prepare(changes, tool: .threeDinnerBasket, expectedRevision: opening.revision) { advance?() }
                    } catch { model.report(error) }
                }
            }
        }
        Button(dinnerPlanText("Review groceries and prices")) { page = 1; message = nil }
    }
    private func labeledField(_ label: String, text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline).accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(verbatim: ""))
                .keyboardType(keyboard)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func civilDays(_ shop: ShoppingLedger) throws -> [MealDay] { try days.map { try MealDay(date: $0, timeZoneIdentifier: shop.basis.timeZoneIdentifier) } }
    private func search(pins: [Int: UUID] = [:], exclude: Set<UUID> = []) {
        guard current, let shop = model.shop else { return }
        do {
            let dates = try civilDays(shop), cap = try DinnerEntry.money(budget, currency: shop.basis.currency), holds = try Rational(Int64(lunch))
            let limits = try minutes.map { try DinnerEntry.minutes($0, maximum: 1440) }
            let foods = try groceries.flatMap { try $0.resolved(currency: shop.basis.currency) }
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
                    if !pins.isEmpty && options.isEmpty { message = dinnerPlanText("No other saved meal fits this slot."); return }
                    plans = options; page = 2; message = nil
                } catch { model.report(error) }
            }
        } catch { model.report(error) }
    }
}
