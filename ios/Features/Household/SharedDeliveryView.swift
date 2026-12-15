import CoreDomain
import HouseholdClient
import SwiftUI

private enum DeliveryForm: Identifiable {
    case register(SharedDeliveryPage.Line)
    case arrival(SharedDeliveryPage.Source)
    case usable(SharedDeliveryPage.Source)

    var id: String {
        switch self {
        case .register(let line): return "line." + line.id.uuidString
        case .arrival(let source): return "arrival." + source.id.uuidString
        case .usable(let source): return "usable." + source.id.uuidString
        }
    }
    var title: String {
        switch self {
        case .register: return ht("Add a delivery")
        case .arrival: return ht("Record arrival")
        case .usable: return ht("Usable amount")
        }
    }
}

func deliveryQuantityText(_ value: SharedMealQuantity?) -> String {
    guard let value, let unit = UnitOfMeasure(rawValue: value.unit),
          let amount = try? Rational(Int64(value.amount.numerator), Int64(value.amount.denominator)) else { return dinnerText("Quantity unresolved") }
    if unit == .count { return deliveryCountText(amount) }
    return dinnerQuantity(.init(amount: amount, unit: unit, originalLiteral: value.originalLiteral))
}

func deliveryCountText(_ amount: Rational, language: String? = nil) -> String {
    pQuantity(amount.description, unit: .count, singular: amount == .one, language: language,
              properFraction: amount > .zero && amount < .one)
}

extension SharedDeliveryCoverage.Fraction {
    /// The service validates these as unsigned decimal integers with no leading zeros.
    /// Length and lexical order preserve exact comparisons beyond Int64 and Decimal.
    var isPositiveProperFraction: Bool {
        let n = numerator.utf8, d = denominator.utf8
        return numerator != "0" && (n.count < d.count || (n.count == d.count && n.lexicographicallyPrecedes(d)))
    }

    func quantityText(unit: UnitOfMeasure, language: String? = nil) -> String {
        pQuantity(formatted, unit: unit, singular: numerator == denominator, language: language,
                  properFraction: isPositiveProperFraction)
    }
}

struct SharedDeliveryView: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let shopID: String
    @State private var form: DeliveryForm?
    @State private var choosingLine = false
    @State private var showingCoverage = false
    @State private var matchingSource: SharedDeliveryPage.Source?

    var body: some View {
        WorkingForm {
            if model.canReadDelivery, model.scope.shopId == shopID {
                NavigationLink { SharedFinancialEvidenceView(model: model, shopID: shopID) } label: {
                    HistoryRouteLabel(ht("Shared financial evidence"), symbol: "receipt")
                }.accessibilityIdentifier("delivery.financial")
                if let page = model.deliveryRecord, page.shopId == UUID(uuidString: shopID) {
                    if let inbox = household.shopperInbox, inbox.supportsPurchaseConfirmation,
                       model.scope.capabilities.contains("request_purchase_confirmation"), inbox.shopID == shopID {
                        NavigationLink {
                            RequestPurchasesView(model: model, inbox: inbox, shopID: shopID)
                        } label: {
                            Label(ht("Family request purchases"), systemImage: "person.2")
                        }.accessibilityIdentifier("delivery.requestPurchases")
                    }
                    if ["placed", "closed"].contains(model.shop?.phase ?? ""), model.pending == nil, !page.lines.isEmpty {
                        Button(ht("Add a delivery")) { choosingLine = true }.buttonStyle(PrimaryAction())
                    }
                    if model.canReadMealRecovery, model.shop?.phase == "placed" {
                        NavigationLink {
                            SharedRecoveryDeskView(model: model, household: household, shopID: page.shopId)
                        } label: {
                            HistoryRouteLabel(sharedRecoveryText("Repair a scheduled meal"),
                                              symbol: "arrow.triangle.2.circlepath", tint: DinnerTint.honey)
                        }.accessibilityIdentifier("recovery.open")
                    }
                    if page.coverageAvailable == true, page.meals?.isEmpty == false {
                        Button { showingCoverage = true } label: {
                            HistoryRouteLabel(ht("Delivered food by meal"), symbol: "fork.knife", tint: DinnerTint.sage)
                        }
                    }
                    if model.canReadPantry {
                        NavigationLink {
                            SharedPantryView(model: model, household: household, shopID: page.shopId)
                        } label: {
                            HistoryRouteLabel(ht("Pantry and freezer"), symbol: "cabinet", tint: DinnerTint.sage)
                        }.accessibilityIdentifier("delivery.openPantry")
                    }
                    if page.sources.isEmpty { HistoryPanel(ht("No deliveries recorded yet."), pose: .basket) }
                    ForEach(page.sources) { source in
                        Section {
                            if let line = page.lines.first(where: { $0.id == source.lineId }) {
                                LabeledContent(ht("Ordered item"), value: line.name)
                                if let packs = line.currentOrderedPacks {
                                    LabeledContent(OrderAmendmentCopy.text("Currently ordered packs"), value: packs.formatted())
                                }
                            }
                            LabeledContent(ht("Delivery reference"), value: String(source.segmentKey.uuidString.prefix(8)))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            if !source.exclusionTags.isEmpty { Text(source.exclusionTags.joined(separator: ", ")) }
                            LabeledContent(ht("Arrival time"), value: source.arrival?.arrivedAt.flatMap(serviceDate)?.formatted() ?? ht("Unknown"))
                            LabeledContent(ht("Received quantity"), value: deliveryQuantityText(source.arrival?.received))
                                .monospacedDigit()
                            LabeledContent(ht("Confirmed usable quantity"), value: deliveryQuantityText(source.confirmed?.quantity))
                                .font(.headline).monospacedDigit()
                                .accessibilityIdentifier("delivery.confirmed." + source.id.uuidString)
                            if source.usable != nil, source.usable?.arrivalObservationId != source.arrival?.observationId {
                                Text(ht("The arrival changed. Check the usable quantity again."))
                                    .font(.body.weight(.medium)).foregroundStyle(Theme.warning)
                            }
                            if ["placed", "closed"].contains(model.shop?.phase ?? ""), model.pending == nil {
                                Button(ht("Record arrival")) { form = .arrival(source) }
                                if source.arrival != nil {
                                    Button(ht("Record usable quantity")) { form = .usable(source) }
                                }
                            }
                            if source.matches != nil, page.meals?.contains(where: { $0.meal.planning?.ingredients.isEmpty == false }) == true {
                                Button(ht("Meal ingredient matches")) { matchingSource = source }
                            }
                        } header: {
                            HistoryHeading(source.foodName, symbol: "bag")
                        }
                    }
                }
                Button(ht("Refresh deliveries")) { Task { await refresh() } }
                if let message = model.notice { Text(message) }
                if model.busy { ProgressView() }
            } else { Text(ht("Shared shop access has ended. Return to household settings.")) }
        }
        .navigationTitle(ht("What came home"))
        .disabled(model.busy)
        .task { await model.loadDelivery() }
        .sheet(isPresented: $choosingLine) {
            if model.canReadDelivery, model.scope.shopId == shopID, let page = model.deliveryRecord {
                SharedDeliveryRegistration(model: model, page: page)
            }
        }
        .sheet(isPresented: $showingCoverage) {
            if model.canReadDelivery, model.scope.shopId == shopID, let page = model.deliveryRecord {
                SharedDeliveryCoverageView(model: model, household: household, page: page)
            }
        }
        .sheet(item: $matchingSource) { source in
            if model.canReadDelivery, model.scope.shopId == shopID, let page = model.deliveryRecord {
                DeliveryMealMatches(model: model, source: source, page: page)
            }
        }
        .sheet(item: $form) { action in
            if model.canReadDelivery, model.scope.shopId == shopID, let page = model.deliveryRecord {
                SharedDeliveryEditor(model: model, action: action, page: page)
            }
        }
    }

    private func refresh() async {
        await model.load()
        await model.loadDelivery()
    }
}

private struct DeliveryMealMatches: View {
    @ObservedObject var model: HouseholdShopModel
    let source: SharedDeliveryPage.Source
    @State private var reviewed: SharedDeliveryPage
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    init(model: HouseholdShopModel, source: SharedDeliveryPage.Source, page: SharedDeliveryPage) {
        self.model = model
        self.source = source
        _reviewed = State(initialValue: page)
    }

    var body: some View {
        NavigationStack {
            JournalList {
                ForEach(reviewed.meals ?? []) { occurrence in
                    if let plan = occurrence.meal.planning, !plan.ingredients.isEmpty {
                        Section {
                            ForEach(plan.ingredients) { ingredient in
                                let target = SharedDeliveryPage.IngredientMatch(occurrence: occurrence, ingredient: ingredient)
                                let matched = source.matches?.contains(target) == true
                                NavigationLink {
                                    WorkingForm {
                                        LabeledContent(ht("Food that came home"), value: source.foodName)
                                        LabeledContent(ht("Confirmed usable quantity"), value: deliveryQuantityText(source.confirmed?.quantity))
                                        if !source.exclusionTags.isEmpty {
                                            LabeledContent(ht("Delivery exclusions"), value: source.exclusionTags.joined(separator: ", "))
                                        }
                                        Section(occurrence.meal.title) {
                                            Text(verbatim: sharedMealScheduleText(occurrence.meal.day))
                                            SharedMealPreparationFacts(planning: plan)
                                            LabeledContent(ht("Ingredient quantity"), value: deliveryQuantityText(ingredient.quantity))
                                            if !ingredient.exclusions.isEmpty {
                                                LabeledContent(ht("Ingredient exclusions"), value: ingredient.exclusions.joined(separator: ", "))
                                            }
                                            ForEach(plan.groups.filter { ingredient.groupIds.contains($0.id) }) { group in
                                                if group.protected || occurrence.meal.protected {
                                                    Label(group.name, systemImage: "lock").accessibilityLabel(group.name + ", " + ht("Protected portions"))
                                                } else { Text(group.name) }
                                                groupReservation(group, ingredient: ingredient, target: target, matched: matched)
                                            }
                                        }
                                        if ["placed", "closed"].contains(model.shop?.phase ?? ""), model.pending == nil {
                                            Section {
                                                Button(matched ? ht("Remove ingredient match") : ht("Match this ingredient")) {
                                                    Task { error = await save(.match(source: source.id, ingredient: target, matched: !matched)) }
                                                }
                                                .disabled(model.busy || hasActiveReservation(target))
                                            } footer: {
                                                if hasActiveReservation(target) {
                                                    Text(ht("Release the amounts set aside before removing this match."))
                                                } else {
                                                    Text(ht("Matching identifies the food. Portions are reserved separately."))
                                                }
                                            }
                                        }
                                        if let error { Text(error) }
                                    }
                                    .navigationTitle(ingredient.name)
                                } label: {
                                    if matched { Label(ingredient.name, systemImage: "checkmark.circle").accessibilityValue(ht("Matched")) }
                                    else { Text(ingredient.name) }
                                }
                            }
                        } header: { Text(occurrence.meal.title + " · " + sharedMealScheduleText(occurrence.meal.day)) }
                    }
                }
            }
            .navigationTitle(ht("Meal ingredient matches"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() } } }
        }
        .interactiveDismissDisabled(model.busy)
    }

    private func hasActiveReservation(_ target: SharedDeliveryPage.IngredientMatch) -> Bool {
        source.reservations?.contains { head in
            head.occurrenceId == target.occurrenceId && head.mealRevision == target.mealRevision
                && head.ingredientId == target.ingredientId && head.quantity != nil
        } == true
    }

    @ViewBuilder private func groupReservation(_ group: SharedMealPlanning.Group, ingredient: SharedMealPlanning.Ingredient,
                                               target: SharedDeliveryPage.IngredientMatch, matched: Bool) -> some View {
        let groupAmount = reviewed.reservableQuantity(for: target, group: group.id)
        LabeledContent(ht("Required for group"), value: deliveryQuantityText(groupAmount))
        let head = source.reservations?.first { $0.occurrenceId == target.occurrenceId && $0.mealRevision == target.mealRevision
            && $0.ingredientId == target.ingredientId && $0.groupId == group.id }
        if let reserved = head?.quantity {
            LabeledContent(ht("Set aside from this delivery"), value: deliveryQuantityText(reserved))
        }
        if matched, reviewed.reservationsAvailable == true, ["placed", "closed"].contains(model.shop?.phase ?? ""), model.pending == nil,
           let groupAmount, let unit = UnitOfMeasure(rawValue: groupAmount.unit),
           head?.quantity != nil || source.confirmed != nil {
            NavigationLink {
                DeliveryReservationEditor(model: model, source: source, group: group, ingredient: ingredient, target: target,
                                          required: groupAmount, unit: unit, head: head, reviewed: reviewed, save: save)
            } label: {
                Text(String(format: ht("Review amount to set aside for %@"), group.name))
            }
        }
    }

    private func save(_ edit: SharedDeliveryEdit) async -> String? {
        if await model.saveDelivery(edit, reviewed: reviewed) {
            dismiss()
            if model.pending == nil { await model.loadDelivery() }
            return nil
        }
        return model.notice ?? ht("Refresh deliveries and review the current record.")
    }
}

private struct DeliveryReservationEditor: View {
    @ObservedObject var model: HouseholdShopModel
    let source: SharedDeliveryPage.Source
    let group: SharedMealPlanning.Group
    let ingredient: SharedMealPlanning.Ingredient
    let target: SharedDeliveryPage.IngredientMatch
    let required: SharedMealQuantity
    let unit: UnitOfMeasure
    let head: SharedDeliveryPage.Reservation?
    let reviewed: SharedDeliveryPage
    let save: (SharedDeliveryEdit) async -> String?
    @State private var amount = ""
    @FocusState private var amountFocused: Bool
    @State private var releasing = false
    @State private var error: String?

    private var proposed: SharedMealQuantity? {
        guard let value = try? DinnerEntry.positive(amount) else { return nil }
        return .init(amount: .init(numerator: Int(value.numerator), denominator: Int(value.denominator)),
                     unit: unit.rawValue, originalLiteral: amount)
    }

    var body: some View {
        WorkingForm {
            Section {
                if let meal = reviewed.meals?.first(where: { $0.id == target.occurrenceId })?.meal {
                    LabeledContent(ht("Meal name"), value: meal.title)
                    Text(verbatim: sharedMealScheduleText(meal.day))
                    if let plan = meal.planning { SharedMealPreparationFacts(planning: plan) }
                }
                LabeledContent(ht("Serving group"), value: group.name)
                LabeledContent(ht("Ingredient"), value: ingredient.name)
                LabeledContent(ht("Required for group"), value: deliveryQuantityText(required))
                LabeledContent(ht("Food that came home"), value: source.foodName)
                LabeledContent(ht("Delivery reference"), value: String(source.segmentKey.uuidString.prefix(8)))
                LabeledContent(ht("Confirmed usable quantity"), value: deliveryQuantityText(source.confirmed?.quantity))
                if let current = head?.quantity {
                    LabeledContent(ht("Set aside from this delivery"), value: deliveryQuantityText(current))
                }
            }
            if source.confirmed != nil || head?.quantity != nil {
                Section {
                    TextField(ht("Amount to set aside"), text: $amount)
                        .focused($amountFocused)
                        .accessibilityIdentifier("delivery.reservation.amount")
                    LabeledContent(ht("Unit"), value: dinnerUnit(unit))
                    if let proposed {
                        LabeledContent(ht("New total set aside"), value: deliveryQuantityText(proposed))
                    }
                } footer: {
                    Text(ht("Enter the total to keep for this group from this delivery."))
                }
            }
            if head?.quantity != nil {
                Button(ht("Release this reservation"), role: .destructive) {
                    amountFocused = false
                    releasing = true
                }
                    .disabled(model.busy)
                    .confirmationDialog(ht("Release this reservation?"), isPresented: $releasing, titleVisibility: .visible) {
                        Button(ht("Release amount set aside"), role: .destructive) { Task { await submit(nil) } }
                        Button(ht("Cancel"), role: .cancel) {}
                    } message: { Text(ht("The group keeps its requirement. This delivery can cover other matched meals.")) }
            }
            if let error { Text(error) }
        }
        .navigationTitle(ht("Set food aside"))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ht(head?.quantity == nil ? "Set aside" : "Update total")) {
                    guard let proposed else { return }
                    amountFocused = false
                    Task { await submit(proposed) }
                }
                .accessibilityLabel(ht(head?.quantity == nil ? "Set aside for this group" : "Update total set aside"))
                .accessibilityIdentifier("delivery.reservation.save")
                .disabled(proposed == nil || model.busy)
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func submit(_ quantity: SharedMealQuantity?) async {
        let edit = SharedDeliveryEdit.reserve(source: source.id, ingredient: target, group: group.id,
                                              previous: head?.reservationId, quantity: quantity)
        do { _ = try edit.body(reviewed: reviewed) }
        catch { self.error = ht("Check the amount, group requirement and usable delivery before saving."); return }
        error = await save(edit)
    }
}

private struct SharedDeliveryRegistration: View {
    @ObservedObject var model: HouseholdShopModel
    let page: SharedDeliveryPage
    @State private var line: SharedDeliveryPage.Line?
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        if let line {
            SharedDeliveryEditor(model: model, action: .register(line), page: page)
        } else {
            NavigationStack {
                List(page.lines.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { line in
                    Button(line.name) { self.line = line }.accessibilityIdentifier("delivery.line." + line.id.uuidString)
                        .listRowBackground(Theme.surface)
                        .listRowSeparatorTint(contrast == .increased ? Theme.controlEdge : Theme.divider)
                }
                .workingSurface()
                .navigationTitle(ht("Ordered item"))
                .searchable(text: $search, prompt: ht("Search ordered items"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() } } }
            }
        }
    }
}

private struct SharedDeliveryEditor: View {
    @ObservedObject var model: HouseholdShopModel
    let action: DeliveryForm
    // Keep all revisions and heads from the moment the editor was opened.
    @State private var reviewed: SharedDeliveryPage
    @State private var name = ""
    @State private var exclusions = ""
    @State private var literal = ""
    @State private var unit = UnitOfMeasure.count
    @State private var hasTime = false
    @State private var time = Date()
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: HouseholdShopModel, action: DeliveryForm, page: SharedDeliveryPage) {
        self.model = model; self.action = action; _reviewed = State(initialValue: page)
        let quantity: SharedMealQuantity?
        switch action {
        case .register: quantity = nil
        case .arrival(let source):
            quantity = source.arrival?.received
            if let arrived = source.arrival?.arrivedAt.flatMap(serviceDate) {
                _time = State(initialValue: arrived); _hasTime = State(initialValue: true)
            }
        case .usable(let source):
            quantity = source.confirmed?.quantity
            if let raw = source.arrival?.received?.unit, let receivedUnit = UnitOfMeasure(rawValue: raw) { _unit = State(initialValue: receivedUnit) }
        }
        if let quantity, let savedUnit = UnitOfMeasure(rawValue: quantity.unit),
           let amount = try? Rational(Int64(quantity.amount.numerator), Int64(quantity.amount.denominator)) {
            _unit = State(initialValue: savedUnit); _literal = State(initialValue: amount.description)
        }
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                switch action {
                case .register(let line):
                    LabeledContent(ht("Ordered item"), value: line.name)
                        .font(.headline)
                    WorkingField(ht("Food that came home")) {
                        TextField(ht("Food that came home"), text: $name, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle())
                    }
                    WorkingField(ht("Exclusions, separated by commas")) {
                        TextField(ht("Exclusions, separated by commas"), text: $exclusions, prompt: Text(verbatim: ""), axis: .vertical)
                            .textFieldStyle(WorkingInputStyle())
                    }
                case .arrival(let source):
                    deliveryIdentity(source)
                    Toggle(ht("Arrival time known"), isOn: $hasTime)
                    if hasTime { DatePicker(ht("Arrival time"), selection: $time) }
                    amountFields(ht("Received quantity"))
                case .usable(let source):
                    deliveryIdentity(source)
                    LabeledContent(ht("Received quantity"), value: deliveryQuantityText(source.arrival?.received))
                    amountFields(ht("Usable quantity"))
                }
                if let error { Text(error).foregroundStyle(Theme.error) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(action.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() }.disabled(model.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ht("Save")) { Task { await save() } }
                        .accessibilityLabel(ht("Save to shared shop"))
                        .disabled(model.busy)
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    private func deliveryIdentity(_ source: SharedDeliveryPage.Source) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: source.foodName).marketJournalTitle(.title3)
            if let line = reviewed.lines.first(where: { $0.id == source.lineId }), line.name != source.foodName {
                LabeledContent(ht("Ordered item"), value: line.name)
            }
            LabeledContent(ht("Delivery reference"), value: String(source.segmentKey.uuidString.prefix(8)))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func amountFields(_ label: String) -> some View {
        Section {
            TextField(label, text: $literal).textFieldStyle(WorkingInputStyle()).accessibilityIdentifier("delivery.amount")
            Picker(ht("Unit"), selection: $unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text(dinnerUnit($0)).tag($0) }
            }
        } header: { HistoryHeading(label, symbol: "scalemass") } footer: { Text(ht("Leave the quantity blank if it is unknown. Enter 0 for a confirmed zero.")) }
    }
    private func quantity() throws -> SharedMealQuantity? {
        guard let value = try DinnerEntry.quantity(literal, unit: unit) else { return nil }
        return .init(amount: .init(numerator: Int(value.amount.numerator), denominator: Int(value.amount.denominator)),
                     unit: unit.rawValue, originalLiteral: value.originalLiteral)
    }
    private func save() async {
        let edit: SharedDeliveryEdit
        do {
            switch action {
            case .register(let line):
                let tags = exclusions.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                edit = .register(lineID: line.id, segment: UUID(), name: name.trimmingCharacters(in: .whitespacesAndNewlines), exclusions: tags)
            case .arrival(let source):
                edit = .arrival(source: source.id, previous: source.arrival?.observationId, observation: UUID(),
                                date: hasTime ? time : nil, received: try quantity())
            case .usable(let source):
                guard let arrival = source.arrival else { throw ClientError.configuration }
                let value = try quantity(), now = Date()
                if value != nil {
                    guard let when = arrival.arrivedAt.flatMap(serviceDate), when <= now, let received = arrival.received,
                          let receivedUnit = UnitOfMeasure(rawValue: received.unit), receivedUnit.dimension == unit.dimension,
                          let converted = try DinnerEntry.quantity(literal, unit: unit)?.converted(to: receivedUnit),
                          converted <= (try Rational(Int64(received.amount.numerator), Int64(received.amount.denominator))) else {
                        error = pTr("Usable amount must be valid and no larger than the received amount."); return
                    }
                }
                edit = .usable(source: source.id, previous: source.usable?.observationId, arrival: arrival.observationId,
                               observation: UUID(), date: now, quantity: value)
            }
            _ = try edit.body(reviewed: reviewed)
        } catch { self.error = ht("Check the food name, exclusions and quantity before saving."); return }
        if await model.saveDelivery(edit, reviewed: reviewed) {
            dismiss()
            if model.pending == nil { await model.loadDelivery() }
        } else { error = model.notice ?? ht("Refresh deliveries and review the current record.") }
    }
}
