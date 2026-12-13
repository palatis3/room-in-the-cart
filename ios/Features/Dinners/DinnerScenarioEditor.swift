import SwiftUI
import CoreDomain

struct DinnerScenarioEditor: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pickupLedger) private var linkedLedger
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var draft: DinnerScenarioDraft
    @State private var reviewed: DinnerReviewedScenarios?
    @State private var leftoverChoices: [UUID:UUID] = [:]
    @State private var showReview = false
    @State private var conflicts: [String] = []
    @State private var target: UUID?
    @State private var library: DinnerLibraryPairings?
    @State private var libraryAlternatives: [DinnerScenario] = []
    init(model: DinnerFeatureModel, shop: ShoppingLedger) {
        self.model = model
        var initial = DinnerScenarioDraft(shop: shop, state: model.state)
        #if DEBUG && DINNER_DECISION_UI_FIXTURE
        let reviewedLibrary = try? DinnerDecisionUIFixture.seed(&initial, shop: shop, state: model.state)
        _library = State(initialValue: reviewedLibrary)
        #endif
        _target = State(initialValue: initial.meals.first { !$0.protected && $0.currentDinnerID != nil }?.id)
        _draft = State(initialValue: initial)
    }
    private func reviewScenarios() {
        do {
            guard model.editable, model.budgetVisible, let shop = model.shop else { throw DinnerPlanningError.forbidden }
            guard leftoversCurrent else { throw DinnerPlanningError.stalePreview }
            if let library {
                guard target == library.target else { throw DinnerPlanningError.stalePreview }
                let (baseline, alternatives, cap, excluded) = try library.build(draft, shop: shop, state: model.state)
                guard let first = alternatives.first else { return }
                conflicts = excluded; libraryAlternatives = alternatives
                reviewed = DinnerReviewedScenarios(shopID: shop.id, baseRevision: shop.revisionID, planningRevision: model.state.revisionID,
                                                  current: baseline, candidate: first, cap: cap)
            } else { conflicts = []; libraryAlternatives = []; reviewed = try draft.build(shop: shop, state: model.state) }
            showReview = true
        } catch { model.report(error) }
    }
    private func findCandidates(offset: Int) {
        guard let target, let shop = model.shop else { return }
        do { library = try DinnerLibraryPairings.prepare(&draft, target: target, shop: shop, state: model.state, offset: offset) }
        catch { library = nil; model.report(error) }
    }
    private var currentPickup: PickupJourney? {
        guard let ledger = linkedLedger, ledger.sourceWorkspaceID == model.store.sourceWorkspaceID else { return nil }
        return pickup.journeys.first { $0.id == draft.shopID }
    }
    private var canonicalSupply: DinnerPantrySupply.Snapshot? {
        try? DinnerPantrySupply.read(pickup: pickup, workspaceID: model.localIdeaWorkspaceID,
            linkedWorkspaceID: linkedLedger?.sourceWorkspaceID, shopID: draft.shopID)
    }
    private var leftoversCurrent: Bool {
        guard !draft.reviewedLeftovers.isEmpty else { return true }
        if pickup.pantryIsActive {
            guard let reviewed = draft.leftoverPantryBasis else { return false }
            return canonicalSupply?.basis == reviewed
        }
        return draft.leftoverPantryBasis == nil && draft.leftoverRevision == currentPickup?.revision
    }
    @ViewBuilder private var availableBudget: some View {
        if model.budgetVisible, let basis = model.shop?.basis {
            Section {
                Text(dinnerFormat("Amount available for %@: %@", dinnerBudgetScope(basis.capScope), dinnerMoney(basis.cap)))
                    .font(.headline).monospacedDigit().foregroundStyle(Theme.action)
                if let reserve = basis.fixedReserve { Text(dinnerFormat("Reserve recorded separately: %@", dinnerMoney(reserve))) }
                Text(dinnerText("The entered cap is already the amount available for its scope. A recorded reserve is not subtracted again."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                DinnerSectionTitle(dinnerText("Available budget"), symbol: "wallet.pass")
            }
        }
    }
    var body: some View {
        let canonical = canonicalSupply
        let lots = canonical.map { DinnerLibraryPairings.unreservedLots(canonical: $0) }
            ?? (pickup.pantryIsActive ? [] : currentPickup.flatMap { try? DinnerLibraryPairings.unreservedLots($0, at: Date()) } ?? [])
        WorkingForm {
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(dinnerText("Scenario evidence"))
                        .font(.title2.bold())
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                if let shop = model.shop {
                    JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                        .foregroundStyle(Theme.secondary)
                }
                DinnerBanner(dinnerText("What would each dinner plan cost?"),
                    detail: dinnerText("Match each ingredient to a product. Compare whole packs at checkout with the value of the portions you use."),
                    pose: .math)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if !model.paid {
                    Text(dinnerText("Explore pairings for free. To change your list by hand, add a dinner below."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                NavigationLink(dinnerText("Add a manual dinner")) { DinnerTemplateEditor(model: model, purpose: .manual) }
            }
            if model.state.acceptedDinners.isEmpty {
                Section { NavigationLink(dinnerText("Accept a dinner before comparing scenarios")) { DinnerTemplateEditor(model: model, purpose: .reusable) } }
                availableBudget
            } else {
                Section {
                    Button(dinnerText("Load chosen dinners and protected serving groups")) {
                        guard let shop = model.shop else { return }
                        do {
                            let meals = try DinnerLibraryPairings.scheduledMeals(shop: shop, state: model.state)
                            if !meals.isEmpty { draft.meals = meals; target = meals.first(where: { !$0.protected })?.id; library = nil; draft.matches = [] }
                        } catch { model.report(error) }
                    }
                    let title = dinnerText("Commitment to replace in the comparison")
                    WorkingField(title) {
                        Picker(title, selection: $target) {
                            Text(dinnerText("Choose a meal")).tag(UUID?.none)
                            ForEach(draft.meals.filter { !$0.protected }) { meal in
                                Text(verbatim: meal.name.isEmpty ? dinnerText("Commitment name") : meal.name)
                                    .tag(Optional(meal.id))
                            }
                        }.labelsHidden().pickerStyle(.menu)
                    }
                    .onChange(of: target) { _, newTarget in
                        if library?.target != newTarget { library = nil }
                    }
                    Button(dinnerText("Find accepted dinners not chosen for this pickup")) {
                        findCandidates(offset: 0)
                    }.buttonStyle(PrimaryAction(journal: true)).disabled(target == nil)
                    if let library {
                        if library.candidates.isEmpty {
                            Text(library.allAcceptedDinnersChosen
                                 ? dinnerText("No new pairing; these dinners are already selected.")
                                 : dinnerText("The remaining dinners have protected portions that do not fit this meal."))
                                .accessibilityIdentifier("dinnerPairingEmpty")
                        } else {
                            Text(dinnerText("Review each candidate’s ingredient matches and complete plan timing below."))
                        }
                        if library.pageOffset > 0 { Button(dinnerText("Previous candidate group")) { findCandidates(offset: max(0,library.pageOffset-32)) } }
                        if library.excludedByLimit > 0 {
                            Text(dinnerFormat("Untested alternatives: %d", library.excludedByLimit))
                            Button(dinnerText("Next candidate group")) { findCandidates(offset: library.pageOffset+32) }
                        }
                    }
                } header: {
                    DinnerSectionTitle(dinnerText("Which dinner do you want to compare?"), symbol: "arrow.left.arrow.right")
                }
                DinnerScenarioMealFields(model: model, draft: $draft)
                    .onChange(of: draft.meals) { _, meals in
                        library = nil
                        if !meals.contains(where: { $0.id == target && !$0.protected }) {
                            target = meals.first { !$0.protected && $0.currentDinnerID != nil }?.id
                        }
                    }
                availableBudget
                Section {
                    Text(dinnerText("Prepare matches after choosing recipes and portions. Then explicitly select the same food identity only where those ingredients really are interchangeable."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button(dinnerText("Prepare required ingredient matches")) {
                        do { try draft.prepareMatches(accepted: model.state.acceptedDinners); library = nil; reviewed = nil }
                        catch { model.report(error) }
                    }
                    ForEach(draft.matches) { match in
                        let fields = dinnerDraftBinding(match, in: $draft.matches)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(match.recipeName).font(.subheadline).foregroundStyle(Theme.secondary)
                            DinnerAmountRow(match.ingredientName, value: dinnerQuantity(match.quantity)).font(.headline)
                            Picker(dinnerText("Reviewed food identity"), selection: fields.foodID) {
                                Text(dinnerText("Select a food identity")).tag(UUID?.none)
                                ForEach(draft.foods) { food in Text(food.name.isEmpty ? dinnerText("Unnamed food identity") : food.name).tag(Optional(food.id)) }
                            }
                        }.padding(.vertical, 5)
                    }
                    Toggle(dinnerText("I reviewed recipe yields and the resulting ingredient quantities"), isOn: $draft.recipeYieldsReviewed)
                    Text(dinnerText("Unknown recipe amounts remain unresolved. For a protected serving group, accept a manually reviewed recipe version before changing its total yield."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: {
                    DinnerSectionTitle(dinnerText("Explicit recipe ingredient matches"), symbol: "link")
                }
                Section {
                    Text(dinnerText("Create each food identity explicitly. A confirmed lot is shared once across every matched need; outside reservations are protected first."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    ForEach($draft.foods) { $food in
                        NavigationLink {
                            DinnerFoodEvidenceEditor(food: $food, currency: draft.currency, usesFreePantryStock: draft.leftoverPantryBasis != nil
                                && draft.reviewedLeftovers.contains { $0.foodID == food.id })
                        } label: {
                            let name = food.name.isEmpty ? dinnerText("Name and review this food") : food.name
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: name).font(.headline)
                                if model.budgetVisible, let price = try? DinnerEntry.money(food.packPrice, currency: draft.currency) {
                                    DinnerAmountRow(dinnerText("Price per pack"), value: dinnerMoney(price)).font(.subheadline)
                                }
                            }
                        }
                    }
                    Button(dinnerText("Add a reviewed food identity")) { draft.foods.append(DinnerFoodEvidenceDraft()) }.disabled(draft.foods.count >= 100)
                } header: {
                    DinnerSectionTitle(dinnerText("Food identities, stock and usable packs"), symbol: "shippingbox")
                }
                if pickup.pantryIsActive && canonical == nil {
                    Section {
                        Text(pantryText("Could not load a complete pantry. No partial availability is shown."))
                    } header: {
                        DinnerSectionTitle(dinnerText("Confirmed unreserved leftovers"), symbol: "refrigerator")
                    }
                }
                if !lots.isEmpty {
                    Section {
                        ForEach(lots) { lot in
                            VStack(alignment: .leading, spacing: 6) {
                                DinnerAmountRow(lot.name, value: dinnerQuantity(lot.usable)).font(.headline)
                                Text(lot.confirmedAt.formatted()).font(.footnote).foregroundStyle(Theme.secondary)
                                Picker(dinnerText("Reviewed food identity"), selection: $leftoverChoices[lot.id]) {
                                    Text(dinnerText("Do not use this lot")).tag(UUID?.none)
                                    ForEach(draft.foods) { food in
                                        Text(food.name.isEmpty ? dinnerText("Unnamed food identity") : food.name).tag(Optional(food.id))
                                    }
                                }
                            }
                        }
                        Button(dinnerText("Use only the reviewed leftover balances")) {
                            guard !pickup.pantryIsActive || (canonical != nil && canonicalSupply?.basis == canonical?.basis) else {
                                model.report(DinnerPlanningError.stalePreview); return
                            }
                            draft.reviewedLeftovers = lots.compactMap { lot in
                                guard let food = leftoverChoices[lot.id] else { return nil }
                                return .init(id: lot.id,foodID: food,name: lot.name,usable: lot.usable,confirmedAt: lot.confirmedAt,source: lot.source)
                            }
                            if canonical != nil {
                                let linked = Set(draft.reviewedLeftovers.map(\.foodID))
                                for index in draft.foods.indices where linked.contains(draft.foods[index].id) {
                                    draft.foods[index].stockConfirmed = false
                                    draft.foods[index].outsideAmount = ""
                                }
                            }
                            draft.leftoverRevision = draft.reviewedLeftovers.isEmpty || canonical != nil ? nil : currentPickup?.revision
                            draft.leftoverPantryBasis = draft.reviewedLeftovers.isEmpty ? nil : canonical?.basis
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Confirmed unreserved leftovers"), symbol: "refrigerator")
                    }
                }
                if !draft.reviewedLeftovers.isEmpty {
                    Button(dinnerText("Remove linked leftovers from this comparison")) { draft.reviewedLeftovers = []; draft.leftoverRevision = nil; draft.leftoverPantryBasis = nil; leftoverChoices = [:] }
                }
                DinnerScenarioBasketFields(draft: $draft)
                DinnerScenarioContextFields(draft: $draft)
                Section {
                    ScenarioField(dinnerText("Current plan hands-on minutes, optional"), text: $draft.currentHands)
                    ScenarioField(dinnerText("Current plan remaining lead minutes, optional"), text: $draft.currentLead)
                    if let libraryBinding = Binding($library) {
                        ForEach(libraryBinding.candidates) { $candidate in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.title).marketJournalTitle(.headline)
                                if let saved = model.state.acceptedDinners.first(where: { $0.id == candidate.id })?.template.leadTimeMinutes {
                                    Text(dinnerFormat("Saved elapsed preparation: %d minutes", saved))
                                        .font(.subheadline).monospacedDigit()
                                }
                            }.listRowBackground(DinnerTint.lavender)
                            ScenarioField(dinnerText("Candidate hands-on minutes, optional"), text: $candidate.hands)
                            ScenarioField(dinnerText("Candidate remaining lead minutes, optional"), text: $candidate.lead)
                            Toggle(dinnerText("I checked that the required advance steps are already complete"), isOn: $candidate.advanceStepsReviewed)
                        }
                    } else {
                        ScenarioField(dinnerText("Candidate hands-on minutes, optional"), text: $draft.candidateHands)
                        ScenarioField(dinnerText("Candidate remaining lead minutes, optional"), text: $draft.candidateLead)
                    }
                    ScenarioField(dinnerText("Available minutes, optional"), text: $draft.availableMinutes)
                    Text(dinnerText("Enter the remaining elapsed preparation after any completed steps. Missing timing cannot prove a plan is feasible."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: {
                    DinnerSectionTitle(dinnerText("Preparation timing"), symbol: "timer")
                }
                if library == nil {
                    Section {
                        Button(dinnerText("Review complete scenarios"), action: reviewScenarios)
                            .buttonStyle(PrimaryAction()).disabled(!model.editable)
                    }
                }
            }
            DinnerFeedback(model: model)
        }.navigationTitle(dynamicTypeSize.isAccessibilitySize ? "" : dinnerText("Scenario evidence"))
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                if let library, !library.candidates.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button(dinnerText("Review"), action: reviewScenarios)
                            .disabled(!model.editable)
                            .accessibilityIdentifier("dinnerScenarioReview")
                    }
                }
            }
            .navigationDestination(isPresented: $showReview) {
                if leftoversCurrent, let reviewed, let shop = model.shop, reviewed.shopID == shop.id, reviewed.baseRevision == shop.revisionID,
                   reviewed.planningRevision == model.state.revisionID {
                    DinnerScenarioReviewView(model: model, current: reviewed.current, alternatives: libraryAlternatives.isEmpty ? [reviewed.candidate] : libraryAlternatives,
                        selectedAcceptedDinnerIDs: DinnerLibraryPairings.chosen(in: shop, state: model.state).union(reviewed.current.acceptedDinnerIDs), cap: reviewed.cap, excludedByRules: conflicts, library: library, reviewedPantryBasis: draft.leftoverPantryBasis)
                } else { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
            }
            .dinnerAccess(model, budget: true, keepsOrigin: true)
    }
}
/// Assumptions must still have a label once the shopper has entered a value.
private struct ScenarioField: View {
    let title: String
    @Binding var text: String
    @FocusState private var focused: Bool

    init(_ title: String, text: Binding<String>) {
        self.title = title
        _text = text
    }

    var body: some View {
        WorkingField(title, onTitleTap: { focused = true }) {
            TextField(title, text: $text, prompt: Text(verbatim: ""))
                .textFieldStyle(WorkingInputStyle())
                .focused($focused)
        }
    }
}

private struct DinnerScenarioMealFields: View {
    @ObservedObject var model: DinnerFeatureModel
    @Binding var draft: DinnerScenarioDraft
    var body: some View {
        Section {
            ForEach(draft.meals) { meal in
                let fields = dinnerDraftBinding(meal, in: $draft.meals)
                VStack(alignment: .leading, spacing: 8) {
                    ScenarioField(dinnerText("Commitment name"), text: fields.name)
                    ScenarioField(dinnerText("Required portions"), text: fields.portions)
                    recipePicker(dinnerText("Current accepted recipe"), selection: fields.currentDinnerID)
                    recipePicker(dinnerText("Candidate accepted recipe"), selection: fields.candidateDinnerID)
                    Toggle(dinnerText("Protected commitment"), isOn: fields.protected)
                    Toggle(dinnerText("Assign a date"), isOn: fields.scheduled)
                    if meal.scheduled {
                        DatePicker(dinnerText("Dinner date"), selection: fields.date, displayedComponents: .date)
                            .environment(\.timeZone, TimeZone(identifier: draft.zone) ?? .current)
                    }
                    Button(dinnerText("Remove commitment"), role: .destructive) { draft.meals.removeAll { $0.id == meal.id } }
                        .buttonStyle(.borderless).frame(minHeight: 44)
                }.padding(.vertical, 5)
            }
            Button(dinnerText("Add meal commitment")) { draft.meals.append(DinnerScenarioMealDraft()) }.disabled(draft.meals.count >= 30)
            Text(dinnerText("An unselected recipe leaves that meal unresolved. Both plans use these same portions and dates."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        } header: {
            DinnerSectionTitle(dinnerText("Same meal commitments"), symbol: "fork.knife")
        }
    }
    private func recipePicker(_ title: String, selection: Binding<UUID?>) -> some View {
        WorkingField(title) {
            Picker(title, selection: selection) {
                Text(dinnerText("Not yet selected")).tag(UUID?.none)
                ForEach(model.state.acceptedDinners) { dinner in Text(dinner.template.title).tag(Optional(dinner.id)) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
}
private struct DinnerScenarioBasketFields: View {
    @Binding var draft: DinnerScenarioDraft
    var body: some View {
        Section {
            Text(dinnerText("Enter each remaining line cost after excluding the compared recipe purchases. Both plans reuse these exact lines. Review zero explicitly if a listed line is fully represented by the compared recipes."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach($draft.baseline) { $line in
                VStack(alignment: .leading) {
                    Text(line.name).font(.headline)
                    ScenarioField(dinnerFormat("Complete unchanged line cost in %@, optional", draft.currency.rawValue), text: $line.cost)
                    if !draft.feeThreshold.isEmpty { Toggle(dinnerText("Counts toward the fee threshold"), isOn: $line.feeEligible) }
                }
            }
            ForEach($draft.essentials) { $line in
                VStack(alignment: .leading) {
                    ScenarioField(dinnerText("Household essential"), text: $line.name)
                    ScenarioField(dinnerFormat("Essential cost in %@, optional", draft.currency.rawValue), text: $line.cost)
                    if !draft.feeThreshold.isEmpty {
                        Toggle(dinnerText("Counts toward the fee threshold"), isOn: $line.feeEligible)
                    }
                }
            }.onDelete { draft.essentials.remove(atOffsets: $0) }
            Button(dinnerText("Include a household essential")) {
                draft.essentials.append(DinnerBaselineCostDraft(id: UUID(), name: ""))
            }
            Toggle(dinnerText("Every other dinner, lunch, side and staple is included once"), isOn: $draft.baselineComplete)
            Toggle(dinnerText("Compared recipe purchases are excluded from these remaining line costs"), isOn: $draft.baselineExcludesComparedRecipes)
        } header: {
            DinnerSectionTitle(dinnerText("Unchanged basket costs"), symbol: "basket")
        }
        Section {
            ScenarioField(dinnerFormat("All checkout fees in %@, optional", draft.currency.rawValue), text: $draft.fee)
            ScenarioField(dinnerText("Fee waived at eligible subtotal, optional"), text: $draft.feeThreshold)
            ScenarioField(dinnerFormat("Tax in %@, optional", draft.currency.rawValue), text: $draft.tax)
            ScenarioField(dinnerFormat("Deposits in %@, optional", draft.currency.rawValue), text: $draft.deposits)
            Text(dinnerText("Enter the fixed fee or the fee below a confirmed waiver threshold. Review complex discounts separately."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        } header: {
            DinnerSectionTitle(dinnerText("Taxes, fees and deposits"), symbol: "receipt")
        }
    }
}
private struct DinnerScenarioContextFields: View {
    @Binding var draft: DinnerScenarioDraft
    var body: some View {
        Section {
            ScenarioField(dinnerText("Retailer name or identifier"), text: $draft.store)
            ScenarioField(dinnerText("Branch"), text: $draft.branch)
            Picker(dinnerText("Mode"), selection: $draft.mode) {
                Text(dinnerText("Pickup")).tag(ShoppingMode.pickup)
                Text(dinnerText("Delivery")).tag(ShoppingMode.delivery)
                Text(dinnerText("In store")).tag(ShoppingMode.inStore)
            }
            let zone = TimeZone(identifier: draft.zone) ?? .current
            DatePicker(dinnerText("Store slot"), selection: $draft.slot)
                .environment(\.timeZone, zone)
            if zone != .current { Text(verbatim: zone.identifier) }
            ScenarioField(dinnerText("Evidence source"), text: $draft.source)
            DatePicker(dinnerText("Observed at"), selection: $draft.observedAt)
        } header: {
            DinnerSectionTitle(dinnerText("Shared store and evidence basis"), symbol: "storefront")
        }
    }
}
private struct DinnerFoodEvidenceEditor: View {
    @Binding var food: DinnerFoodEvidenceDraft
    let currency: Currency
    let usesFreePantryStock: Bool
    var body: some View {
        WorkingForm {
            Section {
                ScenarioField(dinnerText("Food name"), text: $food.name)
                Text(dinnerText("Use this identity only for ingredients and packs you explicitly reviewed as the same food."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                DinnerSectionTitle(dinnerText("Reviewed food identity"), symbol: "magnifyingglass")
            }
            if usesFreePantryStock {
                Text(dinnerText("This food uses confirmed free pantry stock. Its held portions are already excluded."))
            } else {
                Section {
                    ScenarioField(dinnerText("Usable amount at home, optional"), text: $food.stockAmount)
                    DinnerUnitPicker(unit: $food.stockUnit)
                    Picker(dinnerText("Stock source"), selection: $food.stockSource) {
                        Text(dinnerText("Pantry")).tag(ConfirmedStockSource.pantry)
                        Text(dinnerText("Freezer")).tag(ConfirmedStockSource.freezer)
                        Text(dinnerText("Manual confirmation")).tag(ConfirmedStockSource.manual)
                    }
                    DatePicker(dinnerText("Stock confirmed at"), selection: $food.stockDate)
                    Toggle(dinnerText("I confirmed this dated usable amount"), isOn: $food.stockConfirmed)
                    Text(dinnerText("Unconfirmed stock is not allocated. No pantry quantity is guessed."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: {
                    DinnerSectionTitle(dinnerText("Confirmed usable stock"), symbol: "refrigerator")
                }
                Section {
                    ScenarioField(dinnerText("Amount reserved for other needs, optional"), text: $food.outsideAmount)
                    DinnerUnitPicker(unit: $food.outsideUnit)
                    Toggle(dinnerText("I reviewed all outside reservations; blank means none"), isOn: $food.outsideReservationsReviewed)
                    Text(dinnerText("Outside reservations are allocated before these dinner demands and are counted only once."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: {
                    DinnerSectionTitle(dinnerText("Protect needs outside this comparison"), symbol: "lock")
                }
            }
            Section {
                ScenarioField(dinnerText("Pack description"), text: $food.packLabel)
                Toggle(dinnerText("Counts toward the fee threshold"), isOn: $food.feeEligible)
                ScenarioField(dinnerText("Confirmed usable amount per pack, optional"), text: $food.packAmount)
                DinnerUnitPicker(unit: $food.packUnit)
                Toggle(dinnerText("Usable pack yield reviewed"), isOn: $food.yieldReviewed)
                ScenarioField(dinnerFormat("Price of one pack in %@, optional", currency.rawValue), text: $food.packPrice)
                Picker(dinnerText("Required product availability"), selection: $food.availability) {
                    Text(dinnerText("Unknown")).tag(0)
                    Text(dinnerText("Reviewed available")).tag(1)
                    Text(dinnerText("Unavailable")).tag(2)
                }
                ScenarioField(dinnerText("Maximum available packs, optional"), text: $food.maximumPacks)
                Text(dinnerText("Use reviewed usable quantities. Bone, peel, liquid loss and cooking yield are never inferred. Incompatible units remain unresolved."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                DinnerSectionTitle(dinnerText("One usable pack"), symbol: "shippingbox")
            }
        }.navigationTitle(dinnerText("Food evidence")).scrollDismissesKeyboard(.interactively)
    }
}
