import SwiftUI
import CoreDomain

func onePackText(_ key: String, _ args: CVarArg...) -> String {
    let format = String(localized: String.LocalizationValue(key), table: "OnePack")
    return args.isEmpty ? format : String(format: format, locale: .current, arguments: args)
}

struct OnePackView<Detail: View>: View {
    typealias Result = OnePackPlanner.Result
    @ObservedObject var model: TonightMealModel
    let origin: TonightEntry.Scope
    let current: (String?) -> Bool
    let refresh: () async -> Void
    let detail: (UUID) -> Detail
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @State private var maximum = ""
    @State private var entered: [OnePackPlanner.Key: OnePackPlanner.Quote] = [:]
    @State private var editing: Result?
    @State private var reviewing: Result?
    @State private var saving = false
    @State private var message: String?
    @FocusState private var focused: Bool

    private var paid: Bool { membership.model?.hasPaidAccess == true }
    private var planner: OnePackPlanner? {
        guard current(nil), pickup.pantryReadIsCurrent, let pantry = pickup.pantrySnapshot,
              pantry.state.workspaceID == origin.inventory,
              var value = model.onePackPlanner(workspaceID: origin.ledger, hasPaidTools: paid) else { return nil }
        value.reservations = pantry.reservations
        for journey in pickup.journeys {
            for cook in journey.cookedMeals ?? [] where cook.isActive && cook.draft.shopID == journey.id {
                value.accountForCook(cook.draft, remainingUnresolved: cook.remainingUnresolvedUseIDs)
            }
        }
        return value
    }

    private func limit(_ planner: OnePackPlanner) -> Money? {
        guard let value = try? DinnerEntry.money(maximum, currency: planner.currency), value.minorUnits >= 0 else { return nil }
        return value
    }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            if let message {
                Text(verbatim: message).font(.headline).foregroundStyle(Theme.ink)
                    .accessibilityIdentifier("onePack.message")
            }
            if model.busy || saving {
                ProgressView(tonightText("Refreshing recipes and pantry…"))
            } else if let planner {
                setup(planner)
                if let maximum = limit(planner) {
                    let rows = planner.ranked(limit: maximum, entered: entered, at: Date())
                    if rows.isEmpty {
                        Text(onePackText("No confirmed one-item gaps yet. Open a dish to check what you have and mark what’s missing."))
                            .foregroundStyle(Theme.secondary)
                    }
                    ForEach(rows) { row in
                        card(row, shop: planner.shop)
                    }
                    checks
                }
            } else {
                Text(tonightText("Recipes or pantry changed or could not be read. Refresh before reviewing a meal."))
                Button(pantryText("Refresh pantry")) { Task { await refresh() } }
            }
        }
        .privacySensitive()
        .navigationTitle(onePackText("One pack, most dinners"))
        .navigationBarTitleDisplayMode(.inline)
        .keyboardDoneAction(visible: focused, title: dinnerText("Done"), identifier: "onePack.done") { focused = false }
        .onChange(of: model.input?.ledgerRevision) { _, _ in reset() }
        .onChange(of: model.input?.basis) { _, _ in reset() }
        .onChange(of: paid) { _, _ in reset() }
        .sheet(item: $editing) { row in
            if let planner, planner.groups.contains(row.group) {
                OnePackEditor(row: row, currency: planner.currency) { quote in
                    guard current(nil) else { return }
                    entered[row.id] = quote
                    message = nil
                }
            } else { Text(tonightText("Refresh before reviewing this match.")) }
        }
        .sheet(item: $reviewing) { row in
            if saving {
                ProgressView()
            } else if let planner, let shop = planner.shop, let limit = limit(planner),
                      planner.ranked(limit: limit, entered: entered, at: Date()).contains(row), let input = model.input {
                OnePackReview(row: row, shop: shop, days: paid ? planner.dates(for: row, from: Date()) : []) { addPack, days in
                    Task { await save(row, original: input, limit: limit, addPack: addPack, days: days) }
                }
            } else { Text(tonightText("Refresh before reviewing this match.")) }
        }
    }

    private func reset() {
        entered = [:]
        editing = nil
        reviewing = nil
    }

    @ViewBuilder private func setup(_ planner: OnePackPlanner) -> some View {
        DinnerBanner(onePackText("What can one more pack buy?"),
            detail: onePackText("Compare one pack at a time. Each dinner uses its full recipe amounts. Reserved food stays set aside."),
            pose: .basket).listRowInsets(EdgeInsets())
        Section {
            WorkingField(onePackText("Maximum extra spend · %@", planner.currency.rawValue), onTitleTap: { focused = true }) {
                TextField("", text: $maximum).textFieldStyle(WorkingInputStyle()).keyboardType(.decimalPad)
                    .focused($focused).accessibilityIdentifier("onePack.limit")
            }
            if limit(planner) == nil && !maximum.isEmpty {
                Text(onePackText("Enter zero or more with up to two decimal places.")).foregroundStyle(Theme.warning)
            }
        } footer: {
            Text(onePackText("Today’s pack prices only. Check availability, fees and tax at checkout."))
        }
    }

    @ViewBuilder private var checks: some View {
        let ideas = model.discoveryIdeas.filter { $0.readiness == .needsReview }
        if !ideas.isEmpty {
            Section {
                ForEach(ideas) { idea in
                    NavigationLink { detail(idea.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: idea.review.recipe.title).font(.headline)
                            Text(pantryMealStatus(idea, showPossibleNames: true)).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }.accessibilityIdentifier("onePack.check." + idea.id.uuidString)
                }
            } header: {
                DinnerSectionTitle(onePackText("Check pantry matches"), symbol: "checklist")
            } footer: {
                Text(onePackText("Confirm the food, usable amounts and equipment in each recipe, then come back here."))
            }
        }
    }

    private func card(_ row: Result, shop: ShoppingLedger?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: row.group.name).marketJournalTitle(.title2)
                if let quote = row.quote, let size = quote.offer.usableQuantity {
                    Text(verbatim: [dinnerQuantity(size, named: row.group.name), quote.offer.price.map { dinnerMoney($0) }]
                        .compactMap { $0 }.joined(separator: " · ")).font(.headline).monospacedDigit()
                    Text(verbatim: [quote.offer.label, quote.source, quote.observed.formatted(date: .abbreviated, time: .shortened)]
                        .joined(separator: " · ")).font(.caption).foregroundStyle(Theme.secondary)
                }
                if row.status == .unknown {
                    Text(onePackText("Price or usable size unknown. Excluded from your budget comparison.")).foregroundStyle(Theme.warning)
                } else if row.status == .overLimit {
                    Text(onePackText("Above your limit")).foregroundStyle(Theme.warning)
                } else if row.status == .insufficient {
                    Text(onePackText("One pack doesn’t cover a reviewed dinner. Check size, units and restrictions.")).foregroundStyle(Theme.warning)
                }
                if !row.nights.isEmpty {
                    let choices = row.alternatives.count == 1 ? onePackText("1 choice") :
                        onePackText("%lld choices", Int64(row.alternatives.count))
                    let nights = row.nights.count == 1 ? onePackText("1 night") :
                        onePackText("%lld nights", Int64(row.nights.count))
                    Text(verbatim: choices + " · " + nights)
                        .font(.headline).foregroundStyle(Theme.action).accessibilityIdentifier("onePack.count")
                    if !row.exhaustive {
                        Text(onePackText("This set fits. A larger combination may also work.")).font(.footnote)
                    }
                    ForEach(row.nights) { dish in dishLink(dish) }
                    if row.nights.count < row.alternatives.count {
                        Divider()
                        Text(onePackText("Other choices instead")).font(.headline)
                        ForEach(row.alternatives.filter { !row.nights.contains($0) }) { dish in dishLink(dish) }
                        if !row.limiting.isEmpty {
                            Text(onePackText("There isn’t enough %@ for all of these dinners.", row.limiting.formatted(.list(type: .and))))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                } else {
                    ForEach(row.group.dishes) { dish in dishLink(dish) }
                }
                Button {
                    editing = row
                } label: {
                    JournalActionLabel(onePackText("Check pack size and price"), systemImage: "tag")
                }.buttonStyle(.borderless).accessibilityIdentifier("onePack.edit")
                if row.status == .withinLimit {
                    if let shop, TonightPlanChoice.phase(pickup, shopID: shop.id) == .draft {
                        Button(onePackText("Review for %@", shop.title)) { reviewing = row }
                            .buttonStyle(PrimaryAction()).accessibilityIdentifier("onePack.review")
                    } else {
                        Text(onePackText("Select an open shopping list to add this pack.")).font(.footnote)
                    }
                }
            }
            .dinnerPaper(row.status == .withinLimit ? DinnerTint.sage : DinnerTint.honey)
            .listRowInsets(EdgeInsets())
        }
    }

    private func dishLink(_ dish: OnePackPlanner.Dish) -> some View {
        NavigationLink { detail(dish.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: dish.recipe.title).font(.headline)
                if let gap = TonightMealModel.missingQuantity(dish.gap) {
                    Text(onePackText("Still needed · %@", mealBatchQuantity(gap))).font(.subheadline)
                }
                ForEach(Array(dish.review.eligibility.softDifferences.enumerated()), id: \.offset) { _, issue in
                    Text(tonightIssue(issue)).font(.footnote)
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }.buttonStyle(.borderless)
    }

    @MainActor private func save(_ row: Result, original: TonightMealModel.Input, limit: Money, addPack: Bool, days: [MealDay]) async {
        guard !saving else { return }
        saving = true
        defer { saving = false; reviewing = nil }
        message = nil
        await refresh()
        guard let planner, original == model.input, let shop = planner.shop, days.isEmpty || paid else {
            message = tonightText("Refresh before reviewing this match.")
            return
        }
        let key = "one-pack-" + UUID().uuidString
        let actor = origin.adult.actorID.uuidString
        let verified = Date()
        let access = DinnerAccessContext(scope: .local(workspaceID: origin.ledger), actorID: actor,
            receiptOwner: origin.adult.mealFeedbackOwner, shopID: shop.id, assignedShopperID: actor,
            canPlan: true, canReadBudget: false, hasPaidTools: paid, roleRevision: 0,
            verifiedAt: verified, validUntil: verified.addingTimeInterval(30))
        let ok = await ledger.change(key: key, reviewedPantryBasis: original.basis, authorize: {
            current(key) && (days.isEmpty || paid) && original == model.input &&
                pickup.pantryReadIsCurrent && pickup.pantrySnapshot?.state.workspaceID == origin.inventory &&
                pickup.pantrySnapshot?.reservations == planner.reservations &&
                TonightPlanChoice.phase(pickup, shopID: shop.id) == .draft &&
                row.quote.map { planner.isCurrent($0.observed, at: Date()) } == true
        }) { workspace in
            guard workspace == original.workspace else { throw DinnerPlanningError.stalePreview }
            workspace = try planner.applying(row, limit: limit, entered: entered, addPack: addPack, days: days, access: access,
                phase: TonightPlanChoice.phase(pickup, shopID: shop.id), now: Date(), catalog: DinnerPatternCatalog.patterns)
        }
        if ok {
            message = days.isEmpty ? onePackText("One pack added to %@.", shop.title) : onePackText("Dinners scheduled in %@.", shop.title)
            await refresh()
        } else { message = ledger.error ?? tonightText("Refresh before reviewing this match.") }
    }
}

private struct OnePackEditor: View {
    let row: OnePackPlanner.Result
    let currency: Currency
    let use: (OnePackPlanner.Quote) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var quantity = ""
    @State private var price = ""
    @State private var unit: UnitOfMeasure = .count
    @State private var included = Set<UUID>()

    private var quote: OnePackPlanner.Quote? {
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !included.isEmpty,
              let amount = try? DinnerEntry.quantity(quantity, unit: unit), amount.amount > .zero else { return nil }
        let cost = try? DinnerEntry.money(price, currency: currency)
        guard price.isEmpty || (0...1_000_000_000).contains(cost?.minorUnits ?? -1) else { return nil }
        let dishes = row.group.dishes.filter { included.contains($0.id) }
        guard let first = dishes.first, let basis = first.gap.ingredient.quantity else { return nil }
        let usable = unit == .count ? basis.projectedBalance(amount.amount, named: first.gap.ingredient.name) : amount
        let offer = PackOffer(id: first.gap.id.uuidString, label: name, usableQuantity: usable, price: cost)
        return .init(offer: offer, source: onePackText("Entered for this comparison"), observed: Date(), dishes: dishes)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    WorkingField(onePackText("Product on the shelf")) {
                        TextField("", text: $label).accessibilityIdentifier("onePack.label")
                    }
                    WorkingField(recipeShopText("Usable amount per pack")) {
                        TextField("", text: $quantity).keyboardType(.numbersAndPunctuation).accessibilityIdentifier("onePack.size")
                    }
                    Picker(ledgerText("Unit"), selection: $unit) {
                        ForEach(UnitOfMeasure.allCases.filter { $0.dimension == row.group.unit.dimension }, id: \.self) {
                            Text(dinnerUnit($0)).tag($0)
                        }
                    }
                    WorkingField(recipeShopText("Price per pack · %@", currency.rawValue)) {
                        TextField("", text: $price).keyboardType(.decimalPad).accessibilityIdentifier("onePack.price")
                    }
                } footer: {
                    Text(onePackText("Use the price for buying just one pack today. Leave it blank if you’re unsure."))
                }
                Section {
                    ForEach(row.group.dishes) { dish in
                        Toggle(isOn: Binding(get: { included.contains(dish.id) }, set: { on in
                            if on { included.insert(dish.id) } else { included.remove(dish.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: dish.recipe.title).font(.headline)
                                MealIngredientLine(ingredient: dish.gap.ingredient)
                                if !dish.gap.ingredient.notes.isEmpty { Text(verbatim: dish.gap.ingredient.notes) }
                            }
                        }
                    }
                } header: {
                    Text(onePackText("This product works for"))
                } footer: {
                    Text(onePackText("Check that the form and units on the pack match each selected recipe."))
                }
                Button(onePackText("Compare this pack")) {
                    if let quote { use(quote); dismiss() }
                }.buttonStyle(PrimaryAction()).disabled(quote == nil).accessibilityIdentifier("onePack.compare")
            }
            .textFieldStyle(WorkingInputStyle())
            .navigationTitle(row.group.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tonightText("Cancel")) { dismiss() } }
            }
            .onAppear {
                label = row.quote?.offer.label ?? row.group.name
                unit = row.quote?.offer.usableQuantity?.unit ?? row.group.unit
                quantity = row.quote?.offer.usableQuantity?.amount.description ?? ""
                if let cents = row.quote?.offer.price?.minorUnits { price = String(format: "%lld.%02lld", cents / 100, cents % 100) }
                included = Set((row.quote?.dishes ?? row.group.dishes).map(\.id))
            }
        }.privacySensitive()
    }
}

private struct OnePackReview: View {
    let row: OnePackPlanner.Result
    let shop: ShoppingLedger
    let days: [MealDay]
    let save: (Bool, [MealDay]) -> Void
    @State private var schedule = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    if let offer = row.quote?.offer {
                        Text(verbatim: offer.label).marketJournalTitle(.title2)
                        LabeledContent(dinnerQuantity(offer.usableQuantity, named: row.group.name), value: dinnerMoney(offer.price))
                    }
                    Label(onePackText("Add one pack to %@", shop.title), systemImage: "basket")
                        .accessibilityIdentifier("onePack.add")
                    if shop.lines.contains(where: { !$0.isTrashed && !$0.isHandled &&
                        TonightMealModel.Food.nameKey($0.name) == TonightMealModel.Food.nameKey(row.group.name) }) {
                        Text(onePackText("A similar item is on this list. Adding a pack creates a separate line."))
                            .foregroundStyle(Theme.warning)
                    }
                }
                if !days.isEmpty {
                    Section {
                        Toggle(onePackText("Schedule these dinners"), isOn: $schedule)
                            .accessibilityIdentifier("onePack.schedule")
                        ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: DinnerWeekDate.label(day, locale: .current)).font(.subheadline)
                                Text(verbatim: row.nights[index].recipe.title).font(.headline)
                                MealFacts(recipe: row.nights[index].recipe)
                            }
                        }
                    } footer: {
                        Text(onePackText("Scheduling protects this pack on your list. Future pack comparisons set aside the pantry amounts for these dinners. Check freshness before cooking."))
                    }
                }
                Button(onePackText("Save to %@", shop.title), action: { save(true, schedule ? days : []) })
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("onePack.save")
            }
            .navigationTitle(shop.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tonightText("Cancel")) { dismiss() } }
            }
        }.privacySensitive()
    }
}
