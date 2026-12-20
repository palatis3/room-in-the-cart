import SwiftUI
import CoreDomain

struct DinnerIdeaSupplyViews: View {
    @ObservedObject var model: DinnerFeatureModel
    let idea: DinnerIdeaDraft
    let update: (DinnerIdeaFoodEvidence?, UUID) -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pickupLedger) private var ledger
    @State private var editing: MealIngredient?
    @State private var editingBasis: DinnerPantrySupply.Basis?

    var body: some View {
        if let shop = model.shop, let workspaceID = model.localIdeaWorkspaceID {
            let now = Date()
            let journey = ledger?.sourceWorkspaceID == workspaceID ? pickup.journeys.first { $0.id == shop.id && $0.closedAt == nil } : nil
            let canonical = try? DinnerPantrySupply.read(pickup: pickup, workspaceID: workspaceID,
                linkedWorkspaceID: ledger?.sourceWorkspaceID, shopID: shop.id)
            let supplyAvailable = !pickup.pantryIsActive || canonical != nil
            let rows = supplyAvailable ? (try? DinnerIdeaSupplyReview.rows(idea: idea, shop: shop, workspace: model.workspace,
                workspaceID: workspaceID, journey: journey, canonical: canonical, at: now, preferences: model.mealPreferences)) : nil
            VStack(alignment: .leading, spacing: 12) {
                DinnerSectionTitle(dinnerText("Stock and whole packs"), symbol: "shippingbox")
                Text(dinnerText("Only explicitly matched food is credited. Reviewing an idea leaves the shopping list and reservations unchanged."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if let rows {
                    ForEach(rows) { row in
                        Divider()
                        supplyDetails(row)
                        ForEach(row.ingredients) { ingredient in
                            Button {
                                editingBasis = canonical?.basis
                                editing = ingredient
                            } label: {
                                JournalActionLabel(dinnerFormat("Review stock and pack for %@", ingredient.name),
                                                   systemImage: "square.and.pencil")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityIdentifier("ideaSupplyEdit-" + ingredient.id.uuidString)
                        }
                    }
                } else {
                    if pickup.pantryIsActive && !supplyAvailable {
                        Text(pantryText("Could not load a complete pantry. No partial availability is shown."))
                    } else { Text(dinnerText("Review quantities and units before using this estimate.")) }
                }
            }
            .onChange(of: shop.basisRevision) { _, _ in editing = nil }
            .onChange(of: canonical?.basis) { _, _ in editing = nil }
            .onChange(of: supplyAvailable) { _, available in if !available { editing = nil } }
            .sheet(item: $editing) { ingredient in
                if supplyAvailable {
                let evidence = idea.supplyEvidence?.first { $0.id == ingredient.id && $0.ingredientName == ingredient.name &&
                    $0.workspaceID == workspaceID && $0.shopID == shop.id }
                IdeaSupplyEditor(ingredient: ingredient, shop: shop, workspaceID: workspaceID, previous: evidence,
                                 foods: DinnerIdeaSupplyReview.foods(shop: shop, journey: journey, canonical: canonical, at: now), budget: model.budgetVisible) { value in
                    defer { editing = nil }
                    guard model.shop?.id == shop.id, model.shop?.basisRevision == shop.basisRevision,
                          model.localIdeaWorkspaceID == workspaceID, model.editable else { return }
                    do {
                        let current = try DinnerPantrySupply.read(pickup: pickup, workspaceID: workspaceID,
                            linkedWorkspaceID: ledger?.sourceWorkspaceID, shopID: shop.id)
                        guard current?.basis == editingBasis else { throw DinnerPlanningError.stalePreview }
                        update(value, ingredient.id)
                    } catch { model.report(error) }
                }
                }
            }
        } else {
            Text(dinnerText("Private pantry and pack evidence is available in the local shopper workspace."))
        }
    }

    private func supplyDetails(_ row: IdeaSupplyRow) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(row.ingredients.map(\.name).joined(separator: " + ")).marketJournalTitle(.title3)
            if let matched = row.matchedName {
                Text(dinnerFormat("Matched food: %@", matched)).foregroundStyle(Theme.secondary)
            }
            ForEach(Array(row.preferenceResults.enumerated()), id: \.offset) { MealPreferenceIssues(result: $0.element) }
            if row.excludedMatch {
                Text(dinnerText("This food or pack conflicts with the exclusions. Review the match."))
                    .foregroundStyle(Theme.warning)
            }
            Text(dinnerFormat("Recipe needs: %@", dinnerQuantity(row.demand))).fontWeight(.semibold)
            ForEach(row.reservations) { reservation in
                Text(dinnerFormat(reservation.protected ? "Protected for %@: %@" : "Reserved for %@: %@",
                                  reservation.name, dinnerQuantity(reservation.quantity)))
            }
            Text(dinnerFormat("Confirmed stock free for this idea: %@", dinnerQuantity(row.credited)))
            Text(dinnerFormat("Still to cover: %@", dinnerQuantity(row.uncovered)))
                .font(.headline).foregroundStyle(Theme.action)
            Text(dinnerFormat("Usable in one pack: %@", dinnerQuantity(row.pack?.usableQuantity)))
            Text(dinnerFormat("Whole packs for the remainder: %@", row.packs.map(String.init) ?? dinnerText("Unresolved")))
            if model.budgetVisible {
                Text(dinnerFormat("Estimated item cost: %@", dinnerMoney(row.cost)))
                    .font(.headline)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(row.cost == nil ? DinnerTint.honey : DinnerTint.lavender,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                if let source = row.source, let date = row.observedAt {
                    Text(source + " · " + date.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            if row.conflictingPacks {
                Text(dinnerText("These pack observations differ. Review one pack for this food."))
                    .foregroundStyle(Theme.warning)
            }
        }
        .font(.subheadline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

private struct IdeaSupplyEditor: View {
    let ingredient: MealIngredient
    let shop: ShoppingLedger
    let workspaceID: UUID
    let foods: [IdeaSupplyFood]
    let budget: Bool
    let save: (DinnerIdeaFoodEvidence?) -> Void
    private let originalPackQuantity: Quantity?
    @Environment(\.dismiss) private var dismiss
    @State private var foodDetails: MealEligibilityEvidence
    @State private var foodID: UUID?
    @State private var packYield: String
    @State private var unit: UnitOfMeasure
    @State private var price: String
    @State private var source: String
    @State private var observedAt: Date
    @State private var error: String?
    private enum Field { case packYield, price, source }
    @FocusState private var field: Field?

    init(ingredient: MealIngredient, shop: ShoppingLedger, workspaceID: UUID, previous: DinnerIdeaFoodEvidence?,
         foods: [IdeaSupplyFood], budget: Bool, save: @escaping (DinnerIdeaFoodEvidence?) -> Void) {
        self.ingredient = ingredient; self.shop = shop; self.workspaceID = workspaceID
        self.foods = foods; self.budget = budget; self.save = save
        let current = previous.flatMap { $0.basisRevision == shop.basisRevision ? $0 : nil }
        _foodDetails = State(initialValue: current?.foodDetails ?? .init())
        originalPackQuantity = current?.pack?.usableQuantity
        _foodID = State(initialValue: previous?.foodID.flatMap { id in foods.contains { $0.id == id } ? id : nil })
        _packYield = State(initialValue: current?.pack?.usableQuantity?.amount.description ?? "")
        _unit = State(initialValue: current?.pack?.usableQuantity?.unit ?? ingredient.quantity?.unit ?? .count)
        let price = current?.pack?.price
        if budget, let price, price.currency == shop.basis.currency {
            _price = State(initialValue: String(format: "%lld.%02lld", price.minorUnits / 100, price.minorUnits % 100))
        } else { _price = State(initialValue: "") }
        _source = State(initialValue: current?.source ?? "")
        _observedAt = State(initialValue: current?.observedAt ?? Date())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if field != nil {
                    FocusedDoneBar(title: dinnerText("Done"), identifier: "dinnerFocusedKeyboardDone",
                                   containerIdentifier: "dinnerFocusedKeyboardDoneBar") { field = nil }
                }
                supplyForm
            }
            .onChange(of: foodID) { _, _ in foodDetails = .init() }
            .navigationTitle(dinnerText("Review ingredient supply"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(dinnerText("Cancel")) { dismiss() } }
            }
        }
    }

    private var supplyForm: some View {
        WorkingForm {
            Section {
                Text(dinnerText("Review ingredient supply"))
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("ideaSupplyHeading")
                DinnerAmountRow(ingredient.name, value: ingredient.reviewedAmountLabel)
                    .font(.headline).listRowBackground(DinnerTint.lavender)
                Picker(dinnerText("Matched shopping list or pantry food"), selection: $foodID) {
                    Text(dinnerText("No confirmed match")).tag(nil as UUID?)
                    ForEach(foods) { food in Text(food.name + " · " + food.detail).tag(Optional(food.id)) }
                }
                // Native menu selection labels can truncate at accessibility sizes.
                // Mirror the selected option in a wrapping, independently readable row.
                Text(selectedFoodDescription).fixedSize(horizontal: false, vertical: true)
                    .fontWeight(.semibold).foregroundStyle(Theme.action)
                    .accessibilityIdentifier("ideaSupplySelectedFood")
                Text(dinnerText("Check the food identity and exclusions before matching it."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            // Food details belong to the chosen product and reset when the match changes.
            Section {
                MealEvidenceFields(draft: $foodDetails, foodOnly: true)
            } header: {
                DinnerSectionTitle(dinnerText("Reviewed food details"), symbol: "checklist")
            }
            Section {
                supplyField(dinnerText("Usable amount per pack"), value: $packYield,
                            focus: .packYield, identifier: "ideaSupplyYield")
                DinnerUnitPicker(unit: $unit)
                if budget {
                    supplyField(dinnerFormat("Price per pack in %@", shop.basis.currency.rawValue), value: $price,
                                focus: .price, identifier: "ideaSupplyPrice")
                }
                supplyField(dinnerText("Evidence source"), value: $source,
                            focus: .source, identifier: "ideaSupplySource", axis: .vertical)
                DatePicker(dinnerText("Observed at"), selection: $observedAt, in: ...Date())
                Text(dinnerText("Leave missing pack terms blank. An existing current pack review can be used for the matched list food."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                DinnerSectionTitle(dinnerText("Observed pack, optional"), symbol: "shippingbox")
            }
            if let error { Text(error).foregroundStyle(Theme.error) }
            Button(dinnerText("Use these reviewed details")) { apply() }
                .buttonStyle(PrimaryAction(journal: true)).accessibilityIdentifier("ideaSupplyConfirm")
        }
    }

    private var selectedFoodDescription: String {
        foods.first(where: { $0.id == foodID }).map { $0.name + " · " + $0.detail }
            ?? dinnerText("No confirmed match")
    }

    private func supplyField(_ title: String, value: Binding<String>, focus: Field,
                             identifier: String, axis: Axis = .horizontal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            TextField(title, text: value, prompt: Text(""), axis: axis)
                .textFieldStyle(WorkingInputStyle())
                .fixedSize(horizontal: false, vertical: true)
                .focused($field, equals: focus)
                .accessibilityLabel(title).accessibilityIdentifier(identifier)
        }
        // The native form can expose the label and entry as one accessibility
        // frame. Make taps on its label or spacing focus the same editable field.
        .contentShape(Rectangle())
        .onTapGesture { field = focus }
    }

    private func apply() {
        do {
            let quantity = try DinnerEntry.quantity(packYield, unit: unit, preserving: originalPackQuantity)
            let cost = budget ? try DinnerEntry.money(price, currency: shop.basis.currency) : nil
            guard cost.map({ $0.minorUnits >= 0 }) ?? true else { throw DomainError.invalidNumber }
            let hasPack = quantity != nil || cost != nil
            if hasPack, source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw DomainError.invalidNumber }
            guard foodID != nil || hasPack else { save(nil); return }
            let pack = hasPack ? PackOffer(id: ingredient.id.uuidString, label: ingredient.name, usableQuantity: quantity, price: cost) : nil
            var evidence = DinnerIdeaFoodEvidence(ingredient: ingredient, workspaceID: workspaceID, shopID: shop.id,
                basisRevision: shop.basisRevision, foodID: foodID, pack: pack, source: hasPack ? source : nil, observedAt: hasPack ? observedAt : nil)
            if foodDetails != MealEligibilityEvidence() {
                evidence.foodDetails = foodDetails
                evidence.reviewedFoodLabel = foods.first { $0.id == foodID }?.name
            }
            save(evidence)
        } catch { self.error = dinnerText("Check the usable quantity, price and evidence source.") }
    }
}
