import SwiftUI
import CoreDomain
import UIKit

func weekPlanText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "WeekComparison") }
func weekPlanFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: weekPlanText(key), locale: .current, arguments: arguments)
}

struct WeekComparisonLink: View {
    @ObservedObject var model: DinnerFeatureModel
    let shop: ShoppingLedger
    let start: Date

    var body: some View {
        DinnerDecisionButton(model: model, title: HouseholdTool.weekPlans.title,
            identifier: "dinner.weekPlans", systemImage: HouseholdTool.weekPlans.symbol,
            detail: model.paid ? kitchenPlanText("Suggest four dinners using your pantry, prices and open nights.") : weekPlanText("Try a change to one night with your own recipes.")) {
            WeekComparisonView(model: model, shop: shop, start: start)
        }.disabled(!model.editable)
    }
}

struct WeekComparisonSummary: View {
    let review: WeekComparison.Review

    var body: some View {
        let complete = review.unpriced == 0 && review.allChargesEntered
        VStack(alignment: .leading, spacing: 7) {
            DinnerAmountRow(weekPlanText(complete ? "Estimated checkout" : "Known costs"),
                            value: dinnerMoney(review.knownAmount), symbol: "basket")
            DinnerAmountRow(weekPlanText("Prep time"),
                value: review.prepMinutes.map { weekPlanFormat("%lld min", Int64($0)) } ?? dinnerPlanText("Time unknown"),
                symbol: "clock")
            if review.unpriced > 0 {
                Text(weekPlanFormat("Missing prices or quantities · %lld", Int64(review.unpriced))).foregroundStyle(Theme.warning)
            }
            if !review.allChargesEntered {
                Text(weekPlanText("Final charges still need review.")).foregroundStyle(Theme.secondary)
            }
            if let cap = review.cap {
                if let known = review.knownAmount, known > cap {
                    Text(weekPlanFormat("Over the %@ cap", dinnerMoney(cap))).foregroundStyle(Theme.warning)
                } else if complete {
                    Text(weekPlanFormat("Within the %@ cap", dinnerMoney(cap))).foregroundStyle(Theme.onSelection)
                } else {
                    Text(weekPlanFormat("The %@ cap is unconfirmed.", dinnerMoney(cap))).foregroundStyle(Theme.warning)
                }
            }
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true)
    }
}

private struct WeekComparisonView: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.dinnerHousehold) private var household
    @Environment(\.advanceToDinnerApply) private var advance
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var opening: ThreeDinnerBasketOpening
    @State private var revision: Int64?
    @State private var startedAt: Date
    @State private var paid: Bool
    @State private var start: Date
    @State private var dates = Set<MealDay>()
    @State private var library: [MealTemplate] = []
    @State private var selected = Set<UUID>()
    @State private var prep: [UUID: String] = [:]
    @State private var allowRepeats = false
    @State private var lunch = 0
    @State private var budget: String
    @State private var charges = ""
    @State private var groceries: [DinnerBasketGroceryDraft] = []
    @State private var plans: [WeekComparison.Plan] = []
    @State private var active = 0
    @State private var locks: [Int: UUID] = [:]
    @State private var edited = Set<Int>()
    @State private var message: String?
    @State private var searching = false
    @State private var rejectedCap: String?
    @State private var manual = false
    @State private var kitchenFoods: [DinnerKitchenFood] = []
    @State private var kitchenBasis: DinnerPantrySupply.Basis?
    @State private var confirmedFoods: Set<UUID> = []
    @State private var checkedPantry = false
    private var reviewedFoods: [DinnerKitchenFood] { kitchenFoods.filter { confirmedFoods.contains($0.id) } }
    @State private var checklist: DinnerKitchenChecklist?
    @State private var checkedRows = Set<DinnerKitchenChecklist.Row.ID>()
    @State private var copied = false
    private enum Step { case setup, prices, results, reviewChecklist, checklist }
    @State private var step = Step.setup
    @FocusState private var field: String?
    @AccessibilityFocusState private var headingFocused: Bool
    @AccessibilityFocusState private var messageFocused: Bool

    init(model: DinnerFeatureModel, shop: ShoppingLedger, start: Date) {
        self.model = model
        _opening = State(initialValue: ThreeDinnerBasketOpening(model: model, shop: shop))
        _revision = State(initialValue: (model.store as? LedgerModel)?.revision)
        _startedAt = State(initialValue: model.clock())
        _paid = State(initialValue: model.paid)
        _start = State(initialValue: max(start, Self.today(shop, at: model.clock())))
        let cap = shop.basis.capScope == .wholeShop ? shop.basis.cap : nil
        _budget = State(initialValue: cap.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? "")
    }

    private static func today(_ shop: ShoppingLedger, at now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: shop.basis.timeZoneIdentifier) ?? .current
        return calendar.startOfDay(for: now)
    }

    private var current: Bool {
        guard let ledger = model.store as? LedgerModel, !ledger.hasPendingPantryProjection,
              !ledger.hasPendingLedgerDeletion else { return false }
        return opening.matches(model) && revision == ledger.revision &&
        pickup.ready && !pickup.hasPendingSave && !pickup.saving &&
        pickup.journeys.first(where: { $0.id == opening.shopID })?.closedAt == nil && (!paid || model.paid)
    }
    private var recipes: [MealTemplate] { library.filter { selected.contains($0.id) } }
    private var needed: Int { paid ? 4 : 1 }

    var body: some View {
        Group {
            if manual {
                DinnerTemplateEditor(model: model, purpose: .manual, planForDay: true, initialDay: dates.first,
                    isDecisionRoot: true, reviewPresentation: .inPlaceClosingDecisionOnSave)
            } else if current, let shop = model.shop {
                page(shop)
            } else {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying.")).padding()
            }
        }
        .privacySensitive()
        .dinnerAccess(model, budget: true, keepsOrigin: true)
    }

    private func page(_ shop: ShoppingLedger) -> some View {
        ScrollViewReader { proxy in
            form(shop)
                .onChange(of: message) { _, value in
                    if value != nil { proxy.scrollTo("weekPlans.error", anchor: .center) }
                }
        }
    }

    private func form(_ shop: ShoppingLedger) -> some View {
        WorkingForm {
            banner(shop)
            if let message {
                Text(verbatim: message).foregroundStyle(Theme.warning)
                    .accessibilityFocused($messageFocused)
                    .task(id: message) { messageFocused = true }
                    .id("weekPlans.error")
                if let rejectedCap, rejectedCap == budget, step == .setup || step == .prices {
                    Button(kitchenPlanText("Compare without this cap")) {
                        budget = ""
                        compare()
                    }
                    .accessibilityIdentifier("weekPlans.retryUncapped")
                }
            }
            switch step {
            case .setup: setup(shop)
            case .prices: priceReview(shop)
            case .results: results
            case .reviewChecklist, .checklist:
                if let checklist { shoppingChecklist(checklist) }
            }
            DinnerFeedback(model: model)
        }
        .id(step)
        .onChange(of: selected) { _, _ in clearKitchen() }
        .onChange(of: pickup.pantrySnapshot?.state) { _, _ in
            if checkedPantry { restartKitchen() }
        }
        .onChange(of: pickup.privatePantryGeneration) { _, _ in
            if checkedPantry { restartKitchen() }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: field != nil, title: ledgerText("Done")) { field = nil }
        .disabled(searching)
        .overlay { if searching { ProgressView(weekPlanText("Comparing plans…")) } }
        .navigationTitle("").navigationBarTitleDisplayMode(.inline)
        .task {
            if library.isEmpty { load(shop) }
            headingFocused = true
        }
    }

    private func banner(_ shop: ShoppingLedger) -> some View {
        let title: String
        switch step {
        case .setup: title = weekPlanText(paid ? "Pick four nights" : "Try one night")
        case .prices: title = dinnerPlanText("Review groceries and prices")
        case .results: title = weekPlanText(paid ? "Your two plans" : "One night, two dinners")
        case .reviewChecklist: title = kitchenPlanText("Review what to buy")
        case .checklist: title = kitchenPlanText("Four dinners · shopping checklist")
        }
        return DinnerBanner(title, detail: dinnerListCaption(dinnerDestinationLabel(shop, in: model.workspace)),
            pose: step == .setup ? .date : step == .prices ? .math : .basket, acknowledgement: dates.count)
            .listRowInsets(EdgeInsets()).accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader).accessibilityFocused($headingFocused)
            .accessibilityIdentifier("weekPlans.heading")
    }

    private func load(_ shop: ShoppingLedger) {
        guard current else { return }
        do {
            let access = try model.access(for: shop.id)
            library = try WeekComparison.eligibleRecipes(workspace: model.workspace, access: access, at: model.clock())
            selected = Set(library.prefix(paid ? 12 : 2).map(\.id))
            allowRepeats = paid && selected.count < 4
            for recipe in library {
                if let minutes = recipe.leadTimeMinutes, minutes <= 1440 { prep[recipe.id] = String(minutes) }
            }
            pickOpenDates(shop)
        } catch { model.report(error) }
    }

    private func week(_ shop: ShoppingLedger) -> [DinnerMealWeek.Day] {
        guard let first = try? MealDay(date: start, timeZoneIdentifier: shop.basis.timeZoneIdentifier) else { return [] }
        return (try? model.week(start: first).days) ?? []
    }

    private func isOpen(_ row: DinnerMealWeek.Day, meals: DinnerCurrentMeals) -> Bool {
        WeekComparison.canPlan(row.day, at: model.clock()) && row.meals.isEmpty && !row.notes.contains(where: { $0.kind == .away }) &&
        meals.on(row.day).isEmpty && meals.cooked(on: row.day).isEmpty
    }

    private func pickOpenDates(_ shop: ShoppingLedger) {
        dates = []
        guard let meals = try? model.currentMeals(pickup: pickup) else { return }
        dates = Set(week(shop).filter { isOpen($0, meals: meals) }.prefix(needed).map(\.day))
    }

    @ViewBuilder private func setup(_ shop: ShoppingLedger) -> some View {
        if library.count >= 2 {
            if paid && pickup.pantryIsActive { kitchenSetup(shop) }
            nights(shop)
            limits(shop)
            recipeSelection
            Section {
                Button(dinnerPlanText("Review groceries and prices")) { openPrices(shop) }
                    .accessibilityIdentifier("weekPlans.prices")
                compareButton
            } footer: {
                Text(weekPlanText("Use your current list and reviewed pack prices. You can check prices before or after comparing."))
            }
        } else {
            Section {
                Text(weekPlanText("Start with two saved recipes that meet your meal preferences and list their ingredients."))
                NavigationLink(dinnerPlanText("Save a reusable dinner")) {
                    DinnerTemplateEditor(model: model, purpose: .reusable)
                }
                manualButton
            }
        }
    }

    private func clearKitchen() {
        kitchenBasis = nil
        kitchenFoods = []
        confirmedFoods = []
        checkedPantry = false
    }

    private func readKitchen(_ shop: ShoppingLedger) throws -> DinnerPantrySupply.Snapshot {
        guard current, paid, model.paid, pickup.recoveryLedger === model.store,
              let supply = try DinnerPantrySupply.read(pickup: pickup, workspaceID: model.localIdeaWorkspaceID,
                  linkedWorkspaceID: pickup.recoveryLedger?.sourceWorkspaceID, shopID: shop.id)
        else { throw DinnerPlanningError.stalePreview }
        return supply
    }

    private func verifyKitchen() throws {
        guard !confirmedFoods.isEmpty else { return }
        guard let shop = model.shop, let kitchenBasis, try readKitchen(shop).basis == kitchenBasis else {
            throw DinnerPlanningError.stalePreview
        }
    }

    private func checkKitchen(_ shop: ShoppingLedger) {
        clearKitchen()
        message = nil
        do {
            let supply = try readKitchen(shop)
            let existing = Set(shop.lines.filter { !$0.isTrashed && !$0.isHandled }.map { DinnerKitchenFood.key($0.name) })
            kitchenFoods = DinnerKitchenFood.candidates(recipes: recipes, supply: supply,
                profile: model.mealPreferences, excluding: existing)
            kitchenBasis = supply.basis
            checkedPantry = true
        } catch { message = kitchenPlanText("Reopen your pantry to check current amounts. You can still compare without them.") }
    }

    private func kitchenSetup(_ shop: ShoppingLedger) -> some View {
        Section {
            if checkedPantry {
                if kitchenFoods.isEmpty {
                    Text(kitchenPlanText("No measured matches outside your current list. You can still compare by cost and time."))
                } else {
                    Text(kitchenPlanText("Confirm the form and available amount for each recipe. Leave anything uncertain off."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    ForEach(kitchenFoods) { food in
                        Toggle(isOn: Binding(get: { confirmedFoods.contains(food.id) }, set: { use in
                            if use { confirmedFoods.insert(food.id) } else { confirmedFoods.remove(food.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: food.name + " · " + dinnerQuantity(food.free)).font(.headline)
                                Text(verbatim: food.titles.joined(separator: " · ")).font(.subheadline)
                            }
                        }.toggleStyle(LabeledRowToggleStyle())
                        .accessibilityIdentifier("weekPlans.food." + food.id.uuidString)
                    }
                }
                Button(kitchenPlanText("Compare without pantry matches")) { clearKitchen() }
            } else {
                Button(kitchenPlanText("Check my pantry for four dinners")) { checkKitchen(shop) }
                    .accessibilityIdentifier("weekPlans.kitchen")
            }
        } header: {
            DinnerSectionTitle(kitchenPlanText("Use food at home"), symbol: "refrigerator")
        } footer: {
            Text(kitchenPlanText("Only available amounts count. Your existing list and food set aside stay separate."))
        }
    }

    private func nights(_ shop: ShoppingLedger) -> some View {
        let rows = week(shop)
        let meals = try? model.currentMeals(pickup: pickup)
        return Section {
            DatePicker(dinnerText("Week starting"), selection: $start, in: Self.today(shop, at: model.clock())..., displayedComponents: .date)
                .environment(\.timeZone, TimeZone(identifier: shop.basis.timeZoneIdentifier) ?? .current)
                .onChange(of: start) { _, _ in pickOpenDates(shop) }
            if let meals {
                ForEach(rows, id: \.day) { row in
                    night(row, meals: meals)
                }
            } else {
                Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
            }
        } header: {
            DinnerSectionTitle(weekPlanFormat("Nights selected · %lld of %lld", Int64(dates.count), Int64(needed)), symbol: "calendar")
        } footer: {
            if let first = rows.first?.day { Text(DinnerWeekDate.zoneLabel(first, locale: locale)) }
            if dates.count != needed { Text(weekPlanText("Select open nights or change the week start.")) }
        }
    }

    private func night(_ row: DinnerMealWeek.Day, meals: DinnerCurrentMeals) -> some View {
        let open = isOpen(row, meals: meals)
        let chosen = dates.contains(row.day)
        let label = DinnerWeekDate.label(row.day, locale: locale)
        return Button {
            if chosen { dates.remove(row.day) }
            else if !paid { dates = [row.day] }
            else if dates.count < needed { dates.insert(row.day) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: open ? (chosen ? "checkmark.circle.fill" : "circle") : "lock.fill")
                    .foregroundStyle(chosen ? Theme.action : Theme.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: label).fontWeight(chosen ? .semibold : .regular)
                    if !WeekComparison.canPlan(row.day, at: model.clock()) {
                        Text(weekPlanText("Past night")).font(.subheadline).foregroundStyle(Theme.secondary)
                    } else if !open {
                        Text(row.notes.contains { $0.kind == .away } ? dinnerText("Away night") : weekPlanText("Already planned"))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!open || (paid && !chosen && dates.count >= needed))
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("weekPlans.day." + row.day.iso8601)
    }

    private func limits(_ shop: ShoppingLedger) -> some View {
        let currency = shop.basis.currency.rawValue
        return Section {
            if paid {
                Text(kitchenPlanText("The cap covers the full list before subtracting pantry food. Check what you still need after comparing."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            input(weekPlanFormat("Grocery cap (%@, optional)", currency), id: "cap", text: $budget)
            DisclosureGroup(weekPlanText("Fees, tax and deposits")) {
                if let fees = shop.basis.knownFees {
                    DinnerAmountRow(weekPlanText("Saved fees"), value: dinnerMoney(fees))
                }
                input(weekPlanFormat("All extra charges (%@)", currency), id: "charges", text: $charges)
                Text(weekPlanText("Enter a fixed total for both plans, including saved fees. Enter 0 for none. Leave blank if charges could change."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            Stepper(dinnerPlanFormat("Additional lunch portions per dinner: %lld", Int64(lunch)), value: $lunch, in: 0...20)
        } header: {
            DinnerSectionTitle(weekPlanText("Budget and lunches"), symbol: "takeoutbag.and.cup.and.straw")
        } footer: {
            Text(weekPlanText("Lunches come from unassigned servings. Existing portions stay protected. The cap only applies to this comparison."))
        }
    }

    private var recipeSelection: some View {
        Section {
            if paid {
                Toggle(weekPlanText("Allow a dinner twice"), isOn: $allowRepeats)
                    .toggleStyle(LabeledRowToggleStyle())
            }
            DisclosureGroup(weekPlanFormat("Recipes and prep time · %lld", Int64(selected.count))) {
                Text(weekPlanText("Prep estimates start with saved recipe times. Edit them to count hands-on minutes. Leave unknown times blank."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                ForEach(library) { recipe in
                    Toggle(isOn: Binding(get: { selected.contains(recipe.id) }, set: { include in
                        if include { selected.insert(recipe.id) } else { selected.remove(recipe.id) }
                    })) {
                        VStack(alignment: .leading) {
                            Text(verbatim: recipe.title).font(.headline)
                            Text(dinnerFormat("Servings: %@", recipe.servings.description)).font(.subheadline)
                        }
                    }
                    .disabled(!selected.contains(recipe.id) && selected.count >= (paid ? 12 : 2))
                    if selected.contains(recipe.id) {
                        input(weekPlanFormat("Prep minutes for %@", recipe.title), id: recipe.id.uuidString,
                              text: Binding(get: { prep[recipe.id] ?? "" }, set: { prep[recipe.id] = $0 }), keyboard: .numberPad)
                    }
                }
            }
        } footer: {
            Text(weekPlanText(paid ? "Choose 4 to 12 recipes, or at least 2 if dinners can repeat." : "Choose two favorites for one date. This preview leaves your list unchanged."))
        }
    }

    private func input(_ name: String, id: String, text: Binding<String>, keyboard: UIKeyboardType = .decimalPad) -> some View {
        WorkingField(name, onTitleTap: { field = id }) {
            TextField(name, text: text, prompt: Text(verbatim: ""))
                .keyboardType(keyboard).focused($field, equals: id)
                .textFieldStyle(WorkingInputStyle()).accessibilityIdentifier("weekPlans." + id)
        }
    }

    private var compareButton: some View {
        Button(confirmedFoods.isEmpty ? weekPlanText(paid ? "Compare plans" : "Compare one night") :
               kitchenPlanText("Suggest my week")) { compare() }
            .buttonStyle(PrimaryAction())
            .disabled(!model.editable || dates.count != needed || selected.count < (paid && !allowRepeats ? 4 : 2))
            .accessibilityIdentifier("weekPlans.compare")
    }

    private func openPrices(_ shop: ShoppingLedger) {
        do {
            try preparePrices(shop)
            open(.prices)
        } catch { model.report(error) }
    }

    private func preparePrices(_ shop: ShoppingLedger) throws {
        guard current, let workspace = model.localIdeaWorkspaceID else { throw DinnerPlanningError.forbidden }
        groceries = try DinnerBasketGroceryDraft.prepare(inputs: recipes.map { ($0.id, $0) }, shop: shop,
            history: model.workspace.packSelections, workspace: workspace, preserving: groceries)
            .sorted { $0.reviewPriority < $1.reviewPriority }
    }

    @ViewBuilder private func priceReview(_ shop: ShoppingLedger) -> some View {
        Section {
            Text(dinnerPlanText("Review the current list and recipe ingredients. Combine rows only when the same product can cover each need. Enter dated pack evidence or leave the price open."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        DinnerBasketGroceryList(groceries: $groceries, field: $field, shop: shop)
        Section {
            compareButton
            Button(dinnerPlanText("Change nights or recipes")) { open(.setup) }
        }
    }

    private func open(_ destination: Step) {
        if destination != .checklist {
            checklist = nil
            checkedRows = []
            copied = false
        }
        field = nil
        message = nil
        model.clearErrorAfterSuccessfulReview()
        step = destination
    }

    @ViewBuilder private var results: some View {
        if plans.count == 2, plans.indices.contains(active) {
            let plan = plans[active]
            let same = plans[0].recipes == plans[1].recipes
            Section {
                if same {
                    Text(weekPlanText("Both priorities lead to the same dinners.")).font(.subheadline)
                }
                ForEach(plans.indices, id: \.self) { index in
                    if !same || index == active { planCard(plans[index], index: index) }
                }
            }
            if paid {
                Section {
                    ForEach(plan.recipes.indices, id: \.self) { index in
                        dinnerRow(plan, index: index)
                    }
                } header: {
                    DinnerSectionTitle(weekPlanText("Edit this plan"), symbol: "calendar")
                } footer: {
                    Text(weekPlanText("Lock a night to keep it in both plans. Swapping a dinner changes only this plan and reprices the whole basket."))
                }
            }
            if paid && !confirmedFoods.isEmpty { kitchenBalances(plan) }
            groceryRows(plan)
            Section {
                if paid {
                    Button(confirmedFoods.isEmpty ? weekPlanText("Review four dinners") :
                           kitchenPlanText("Review dinners with full recipe amounts")) {
                        guard current, model.editable else { return }
                        do { try verifyKitchen() } catch { restartKitchen(); return }
                        guard model.prepareWeek(plan, pickup: pickup,
                            pantryBasis: confirmedFoods.isEmpty ? nil : kitchenBasis) else { return }
                        advance?()
                    }.buttonStyle(PrimaryAction()).disabled(!model.editable)
                        .accessibilityIdentifier("weekPlans.review")
                }
                Button(dinnerPlanText("Review groceries and prices")) { open(.prices) }
                Button(dinnerPlanText("Change nights or recipes")) { open(.setup) }
            } footer: {
                Text(weekPlanText("Estimates use whole packs before pantry deductions. Check store discounts and final charges at checkout."))
            }
            if !paid { freeActions }
        }
    }

    private func planCard(_ plan: WeekComparison.Plan, index: Int) -> some View {
        let selected = active == index
        let title: String
        if !paid { title = plan.recipes[0].title }
        else if edited.contains(index) { title = weekPlanText("Edited plan") }
        else if index == 0 && !confirmedFoods.isEmpty { title = kitchenPlanText("Pantry suggestion") }
        else if index == 0 { title = weekPlanText(plan.review.unpriced == 0 ? "Lowest known cost" : "Cost first") }
        else { title = weekPlanText(plan.review.prepMinutes == nil ? "Prep first" : "Least prep") }
        return Button {
            message = nil
            active = index
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: title).marketJournalTitle(.title3)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(Theme.action)
                        .accessibilityHidden(true)
                }
                WeekComparisonSummary(review: plan.review)
                if paid {
                    Text(verbatim: plan.recipes.map(\.title).joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } else {
                    Text(verbatim: DinnerWeekDate.label(plan.days[0], locale: locale)).font(.subheadline)
                }
            }
            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            .dinnerPaper(selected ? DinnerTint.sage : DinnerTint.lavender)
            .contentShape(Rectangle())
        }
        .buttonStyle(DinnerPress())
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(weekPlanText("Show the full grocery list for this plan."))
        .accessibilityIdentifier("weekPlans.option.\(index)")
    }

    private func dinnerRow(_ plan: WeekComparison.Plan, index: Int) -> some View {
        let recipe = plan.recipes[index]
        let day = DinnerWeekDate.label(plan.days[index], locale: locale)
        let locked = locks[index] != nil
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 18))
        return VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: day).font(.subheadline.bold()).foregroundStyle(Theme.action)
                Text(verbatim: recipe.title).marketJournalTitle(.title3)
                let minutes = prep[recipe.id] ?? ""
                DinnerAmountRow(dinnerFormat("Servings: %@", recipe.servings.description),
                    value: minutes.isEmpty ? dinnerPlanText("Time unknown") : weekPlanFormat("%lld min", Int64(minutes) ?? 0))
                    .font(.subheadline)
                if lunch > 0 {
                    Text(dinnerPlanFormat("Additional lunch portions per dinner: %lld", Int64(lunch)))
                        .font(.subheadline)
                }
                ForEach(recipe.servingGroups.filter(\.isProtected)) { group in
                    Text(dinnerProtectedServings(group)).font(.subheadline)
                }
            }.accessibilityElement(children: .combine)
            layout {
                Button {
                    var pins = locks
                    pins[index] = locked ? nil : recipe.id
                    compare(pins: pins)
                } label: {
                    Label(weekPlanText(locked ? "Unlock" : "Lock"), systemImage: locked ? "lock.open" : "lock")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(weekPlanFormat(locked ? "Unlock %@" : "Lock %@", day))
                .accessibilityIdentifier("weekPlans.lock.\(index)")
                if !locked {
                    let choices = plan.swaps(at: index, among: recipes, locks: locks, allowRepeats: allowRepeats)
                    if choices.isEmpty {
                        Text(weekPlanText("Unlock another night or select another recipe to swap."))
                            .foregroundStyle(Theme.secondary)
                    } else {
                        Menu {
                            ForEach(choices) { option in
                                let title = option.otherDate.map {
                                    weekPlanFormat("Trade with %@ · %@", DinnerWeekDate.label($0, locale: locale), option.title)
                                } ?? option.title
                                Button(title) { compare(pins: option.assignments, swapping: true) }
                            }
                        } label: {
                            Label(dinnerPlanText("Swap this meal"), systemImage: "arrow.left.arrow.right").frame(minHeight: 44)
                        }
                        .accessibilityLabel(dinnerPlanFormat("Swap %@", recipe.title))
                        .accessibilityIdentifier("weekPlans.swap.\(index)")
                    }
                }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 4)
    }

    private func restartKitchen() {
        clearKitchen()
        plans = []
        open(.setup)
        message = kitchenPlanText("Your pantry changed. Check your matches again.")
    }

    @ViewBuilder private func kitchenBalances(_ plan: WeekComparison.Plan) -> some View {
        let balances = reviewedFoods.compactMap { try? $0.balance(for: plan.recipes) }
        let other = DinnerKitchenWeek.otherNeeds(plan, foods: reviewedFoods)
        Section {
            if balances.isEmpty {
                Text(kitchenPlanText("These dinners use none of the foods you confirmed."))
            }
            ForEach(balances) { row in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: row.food.name).font(.headline)
                    Text(kitchenPlanFormat("%@ needed · %@ available", dinnerQuantity(row.needed), dinnerQuantity(row.food.free)))
                    Text(row.gap.amount == .zero ? kitchenPlanText("Enough for these dinners") :
                        kitchenPlanFormat("Still needed · %@", dinnerQuantity(row.gap)))
                        .fontWeight(.semibold)
                    if let (packs, price) = try? row.packEstimate(lines: plan.lines, recipes: plan.recipes) {
                        Text(kitchenPlanFormat("For the shortage · %lld packs · %@", packs, dinnerMoney(price)))
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if !other.isEmpty {
                DisclosureGroup(kitchenPlanText("Other ingredients to check")) {
                    ForEach(other) { item in
                        DinnerAmountRow(item.name, value: dinnerQuantity(item.amount, named: item.name))
                    }
                }
            }
            if !balances.isEmpty {
                Button(kitchenPlanText("Review what to buy")) {
                    guard let review = try? currentChecklist() else { restartKitchen(); return }
                    open(.reviewChecklist)
                    checklist = review
                }.buttonStyle(PrimaryAction()).disabled(!model.editable)
                    .accessibilityIdentifier("weekPlans.checklist.review")
            }
        } header: {
            DinnerSectionTitle(kitchenPlanText("Across four nights"), symbol: "basket")
        } footer: {
            Text(kitchenPlanText("The checklist subtracts food at home. Saving dinners separately keeps full recipe amounts and prices on your list."))
        }
        .accessibilityIdentifier("weekPlans.kitchenBalances")
    }

    private func currentChecklist() throws -> DinnerKitchenChecklist {
        guard current, model.editable, !searching, let shop = model.shop, let kitchenBasis,
              plans.indices.contains(active), !confirmedFoods.isEmpty,
              confirmedFoods == Set(reviewedFoods.map(\.id)) else { throw DinnerPlanningError.stalePreview }
        let plan = plans[active]
        let meals = try model.currentMeals(pickup: pickup)
        let nights = Set(week(shop).filter { isOpen($0, meals: meals) }.map(\.day))
        guard Set(plan.days) == dates, dates.isSubset(of: nights) else { throw DinnerPlanningError.stalePreview }
        return try DinnerKitchenChecklist.make(plan: plan, selected: recipes, confirmed: reviewedFoods,
            supply: readKitchen(shop), basis: kitchenBasis, workspace: model.workspace,
            access: model.access(for: shop.id), phase: model.phaseProvider(shop.id),
            now: model.clock(), lunchName: dinnerPlanText("Reserved lunch"))
    }

    @ViewBuilder private func shoppingChecklist(_ review: DinnerKitchenChecklist) -> some View {
        Section {
            Text(verbatim: review.recipes.map(\.title).joined(separator: " · "))
            Text(verbatim: review.priceLabel).font(.headline).monospacedDigit()
            if review.missing > 0 {
                Text(weekPlanFormat("Missing prices or quantities · %lld", Int64(review.missing)))
                    .foregroundStyle(Theme.warning)
            }
            Text(kitchenPlanText("Excludes existing list items, fees and tax. Check unknown amounts and prices."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        if step == .reviewChecklist {
            Section {
                ForEach(review.balances) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: row.food.name).font(.headline)
                        Text(kitchenPlanFormat("%@ needed · %@ available", dinnerQuantity(row.needed), dinnerQuantity(row.food.free)))
                        Text(row.gap.amount == .zero ? kitchenPlanText("Enough for these dinners") :
                            kitchenPlanFormat("Still needed · %@", dinnerQuantity(row.gap)))
                    }.accessibilityElement(children: .combine)
                }
            } header: { DinnerSectionTitle(kitchenPlanText("Use food at home"), symbol: "refrigerator") }
        }
        Section {
            if review.rows.isEmpty { Text(kitchenPlanText("Enough for these dinners")) }
            ForEach(review.rows) { row in
                if step == .reviewChecklist {
                    Text(verbatim: row.text)
                } else {
                    Toggle(isOn: Binding(get: { checkedRows.contains(row.id) }, set: { checked in
                        if checked { checkedRows.insert(row.id) } else { checkedRows.remove(row.id) }
                        copied = false
                    })) { Text(verbatim: row.text) }.toggleStyle(LabeledRowToggleStyle())
                }
            }
        } header: {
            DinnerSectionTitle(kitchenPlanText("Groceries to buy"), symbol: "basket")
        } footer: {
            Text(kitchenPlanText("Checkmarks last until you leave this checklist. Copy it before going back. No food is reserved and no dinners or list changes are saved."))
        }
        Section {
            if step == .reviewChecklist {
                Button(kitchenPlanText("Use this checklist")) {
                    guard let fresh = try? currentChecklist(), fresh == review else { restartKitchen(); return }
                    open(.checklist)
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("weekPlans.checklist.confirm")
            } else if !review.rows.isEmpty {
                Button(kitchenPlanText("Copy checklist on this iPhone")) {
                    guard let fresh = try? currentChecklist(), fresh == review else { restartKitchen(); return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text": fresh.text(checked: checkedRows)]],
                        options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                    copied = true
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("weekPlans.checklist.copy")
                if copied {
                    Label(kitchenPlanText("Copied on this iPhone for five minutes."), systemImage: "checkmark.circle")
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            Button(kitchenPlanText("Back to dinner plans")) { open(.results) }
                .accessibilityIdentifier("weekPlans.checklist.back")
        }
    }

    private func groceryRows(_ plan: WeekComparison.Plan) -> some View {
        Section {
            DinnerAmountRow(weekPlanText("Priced groceries"), value: dinnerMoney(plan.subtotal))
            DinnerAmountRow(weekPlanText(plan.review.allChargesEntered ? "Extra charges" : "Saved fees"), value: dinnerMoney(plan.charges))
            if plan.review.unpriced > 0 {
                let names = plan.lines.filter { $0.cost == nil }.map(\.food.name)
                Text(dinnerFormat("Still unpriced · %@", dinnerGroceryNames(names)))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            DisclosureGroup(dinnerPlanText("Groceries and price sources")) {
                ForEach(plan.lines) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        DinnerAmountRow(line.food.name, value: line.cost.map { dinnerMoney($0) } ?? dinnerPlanText("Unpriced"))
                            .font(.headline)
                        if !line.recipes.isEmpty { Text(verbatim: line.recipes.joined(separator: " · ")) }
                        if let count = line.packs, let pack = line.food.offer?.usableQuantity, let price = line.food.offer?.price {
                            Text(dinnerPlanFormat("Whole packs: %lld", count))
                            Text(dinnerPlanFormat("%@ per pack · %@", dinnerQuantity(pack), dinnerMoney(price)))
                        }
                        if let source = line.food.source, !source.isEmpty { Text(verbatim: source) }
                        else if line.cost != nil { Text(dinnerText("Recorded shelf price")) }
                        if let date = line.food.observedAt, line.cost != nil { Text(date, style: .date) }
                    }
                    .font(.subheadline).monospacedDigit().accessibilityElement(children: .combine)
                }
            }
        } header: {
            DinnerSectionTitle(weekPlanText("Whole basket"), symbol: "basket")
        }
    }

    private var manualButton: some View {
        Button(dinnerPlanText("Plan one dinner")) { manual = true }
            .disabled(!model.editable)
            .accessibilityIdentifier("weekPlans.manual")
    }

    private var freeActions: some View {
        Section {
            manualButton
            if model.paid, let shop = model.shop {
                Button(HouseholdTool.weekPlans.title) {
                    guard model.paid, current else { return }
                    paid = true
                    load(shop)
                    open(.setup)
                }.buttonStyle(PrimaryAction())
            }
            if let household {
                HouseholdDiscoveryLink(household: household, accessibilityID: "weekPlans.membership", origin: .weekPlans)
            }
        } header: {
            DinnerSectionTitle(weekPlanText("Plan the rest of the week"), symbol: "calendar")
        }
    }

    private func retainedLocks(on days: [MealDay]) -> [Int: UUID] {
        guard let prior = plans.first else { return [:] }
        var result: [Int: UUID] = [:]
        for (position, id) in locks where selected.contains(id) && prior.days.indices.contains(position) {
            if let next = days.firstIndex(of: prior.days[position]) { result[next] = id }
        }
        return result
    }

    private func compare(pins requested: [Int: UUID]? = nil, swapping: Bool = false) {
        guard current, model.paid == paid, model.editable, !searching, let shop = model.shop else { return }
        field = nil
        message = nil
        rejectedCap = nil
        do {
            do { try verifyKitchen() } catch { restartKitchen(); return }
            let available = try model.currentMeals(pickup: pickup)
            let openDays = Set(week(shop).filter { isOpen($0, meals: available) }.map(\.day))
            guard dates.isSubset(of: openDays) else {
                dates.formIntersection(openDays)
                open(.setup)
                message = weekPlanText("Select open nights or change the week start.")
                return
            }
            if step == .setup { try preparePrices(shop) }
            let inputs = try groceries.flatMap { row -> [ThreeDinnerBasket.Food] in
                do { return try row.resolved(currency: shop.basis.currency) }
                catch {
                    message = dinnerPlanFormat("Review the pack size, price and store for %@.", row.label.name)
                    throw error
                }
            }
            let days = dates.sorted { $0.iso8601 < $1.iso8601 }
            let pins = requested ?? retainedLocks(on: days)
            let cap = try DinnerEntry.money(budget, currency: shop.basis.currency)
            let extra = try DinnerEntry.money(charges, currency: shop.basis.currency)
            let recipes = recipes
            let times = try Dictionary(uniqueKeysWithValues: recipes.compactMap { recipe -> (UUID, Int)? in
                guard let value = try DinnerEntry.minutes(prep[recipe.id] ?? "", maximum: 1440) else { return nil }
                return (recipe.id, value)
            })
            let portions = try Rational(Int64(lunch)), repeats = allowRepeats
            let workspace = model.workspace, access = try model.access(for: shop.id)
            let now = model.clock(), began = startedAt
            let confirmed = reviewedFoods
            message = nil
            searching = true
            Task {
                defer { searching = false }
                do {
                    let choices = try await Task.detached(priority: .userInitiated) {
                        func compareLocked(_ locked: [Int: UUID]) throws -> [WeekComparison.Plan] {
                            try WeekComparison.compare(days: days, recipes: recipes, prep: times, lunch: portions,
                                allowRepeats: repeats, locks: locked, foods: inputs, cap: cap, charges: extra,
                                workspace: workspace, access: access, startedAt: began, now: now)
                        }
                        var defaults = try compareLocked(pins)
                        guard !confirmed.isEmpty, !swapping, defaults.count == 2 else { return defaults }
                        var candidates = defaults
                        if let proposal = try DinnerKitchenWeek.propose(recipes: recipes, foods: confirmed,
                            pins: pins, repeats: repeats, lunch: portions),
                           let priced = try compareLocked(proposal).first { candidates.append(priced) }
                        if let preferred = try DinnerKitchenWeek.preferred(candidates, foods: confirmed) {
                            defaults[0] = preferred
                        }
                        return defaults
                    }.value
                    guard current, model.paid == paid, model.editable, reviewedFoods == confirmed else { return }
                    do { try verifyKitchen() } catch { restartKitchen(); return }
                    guard choices.count == 2 else {
                        if paid && cap != nil && !confirmed.isEmpty && !swapping {
                            rejectedCap = budget
                            message = kitchenPlanText("No match with these settings. The cap uses full prices before pantry deductions. Try comparing without it to see what you still need.")
                        } else {
                            message = weekPlanText("No plan fits. Check your cap, selected recipes and lunch portions.")
                        }
                        return
                    }
                    if swapping {
                        plans[active] = choices[active]
                        edited.insert(active)
                    } else {
                        if step != .results { active = 0 }
                        plans = choices
                        locks = pins
                        edited = []
                    }
                    open(.results)
                } catch { model.report(error) }
            }
        } catch {
            if message == nil { message = weekPlanText("Check the dates, amounts and prep times. Nothing has changed.") }
        }
    }
}

/// Count exact occurrence IDs from active cooking confirmations, so another
/// recipe with the same name never completes a scheduled night.
struct WeekComparisonOutcomes: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel

    @MainActor static func latest(_ model: DinnerFeatureModel) -> DinnerApplyReceipt? {
        guard model.paid, model.basketPrepAccess(), model.budgetVisible, let owner = model.localIdeaWorkspaceID,
              let shopper = model.editorIdentity?.actorID, let shop = model.shop else { return nil }
        return model.state.applyReceipts.last {
            $0.proposal.shopID == shop.id && $0.proposal.weekReview != nil && $0.appliedBy == shopper &&
                $0.proposal.namespace == "local:\(owner.uuidString)"
        }
    }

    var body: some View {
        if let receipt = Self.latest(model), let review = receipt.proposal.weekReview, let shop = model.shop {
            Section {
                Text(receipt.appliedAt, style: .date).font(.subheadline)
                WeekComparisonSummary(review: review)
                let elapsed = receipt.appliedAt.timeIntervalSince(review.startedAt)
                if elapsed >= 0, elapsed < 86_400 {
                    DinnerAmountRow(weekPlanText("Time to choose"), value: Duration.seconds(elapsed).formatted(.time(pattern: .hourMinuteSecond)))
                }
                if pickup.ready, !pickup.saving, !pickup.hasPendingSave, pickup.recoveryLedger === model.store {
                    let planned = Set(receipt.proposal.changes.compactMap { change -> UUID? in
                        if case .choose(let dinner) = change { return dinner.occurrenceID }
                        return nil
                    })
                    let journey = pickup.journeys.first { $0.id == shop.id }
                    let cooked = Set((journey?.cookedMeals ?? []).filter(\.isActive).map(\.draft.meal.id))
                    DinnerAmountRow(dinnerText("Confirmed cooked dinners"),
                                    value: "\(planned.intersection(cooked).count) / \(planned.count)")
                }
            } header: {
                DinnerSectionTitle(weekPlanText("Latest four-night plan"), symbol: "calendar")
            }
        }
    }
}
