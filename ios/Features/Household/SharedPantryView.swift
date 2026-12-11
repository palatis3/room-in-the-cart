import CoreDomain
import HouseholdClient
import SwiftUI

struct SharedPantryView: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let shopID: UUID
    @State private var registering = false

    private var delivery: SharedDeliveryPage? {
        guard model.canReadPantry, let record = model.deliveryRecord, record.shopId == shopID else { return nil }
        return record
    }

    var body: some View {
        JournalList {
            if let delivery, let pantry = model.pantryRecord, pantry.shopId == shopID,
               pantry.shopRevision == delivery.shopRevision && pantry.supplyRevision == delivery.supplyRevision &&
               pantry.placedRevision == delivery.placedRevision && pantry.authorityEpoch == delivery.authorityEpoch {
                Section {
                    BrandScopeLabel(householdPantryText("Household pantry"), systemImage: "person.2")
                    if model.shop?.phase == "placed" && model.pending == nil {
                        Button { registering = true } label: {
                            Label(ht("Add food to storage"), systemImage: "plus")
                        }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("pantry.create")
                    }
                    if delivery.meals?.isEmpty == false {
                        NavigationLink {
                            if (delivery.recoveryRevision ?? 0) > 0 {
                                SharedRecoveryCoverageView(model: model, household: household, delivery: delivery)
                            } else {
                                SharedFoodCoverageView(model: model, household: household, page: delivery)
                            }
                        } label: {
                            PantryRouteLabel(ht("Available food by meal"), systemImage: "fork.knife")
                        }
                        .accessibilityIdentifier("pantry.coverage")
                    }
                }
                Section {
                    if pantry.lots.isEmpty {
                        HouseholdEmptyStock()
                    }
                    ForEach(pantry.lots) { lot in
                        NavigationLink {
                            SharedPantryLotView(model: model, shopID: shopID, lotID: lot.lotId)
                        } label: {
                            HouseholdBatchHeading(name: lot.foodName, location: lot.location,
                                                  quantity: lot.observation?.quantity, selected: lot.selected)
                                .accessibilityElement(children: .combine)
                        }
                        .accessibilityIdentifier("pantry.lot." + lot.id.uuidString)
                    }
                } header: {
                    Text(householdPantryText("Stored food")).marketJournalTitle(.title2)
                }
            } else if model.busy { ProgressView(ht("Checking service…")) }
            else { Text(ht("Refresh deliveries and review the current record.")).foregroundStyle(Theme.secondary) }
            if model.canReadPantry {
                if let notice = model.notice { Text(notice).foregroundStyle(Theme.warning) }
                Button(ht("Refresh"), systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .disabled(model.busy)
            }
        }
        .navigationTitle(ht("Pantry and freezer"))
        .task(id: delivery) { if let delivery { await model.loadPantry(reviewed: delivery) } }
        .sheet(isPresented: $registering) {
            if let delivery, let pantry = model.pantryRecord, pantry.shopId == shopID {
                SharedPantryRegistration(model: model, delivery: delivery, pantry: pantry)
            }
        }
    }

    private func refresh() async {
        await model.load()
        await model.loadDelivery()
        if let delivery { await model.loadPantry(reviewed: delivery) }
    }
}

func pantryLocation(_ location: String) -> String {
    switch location {
    case "pantry": ht("Pantry")
    case "fridge": householdPantryText("Refrigerator")
    case "freezer": ht("Freezer")
    default: ht("Unknown")
    }
}

func householdPantrySymbol(_ location: String) -> String {
    switch location {
    case "pantry": "cabinet"
    case "fridge": "refrigerator"
    case "freezer": "snowflake"
    default: "shippingbox"
    }
}

/// Both pantry surfaces describe the same physical batch. Keep counts exact and let
/// long names or units move the count below the name instead of truncating either.
struct HouseholdBatchHeading: View {
    let name: String
    let location: String
    let quantity: SharedMealQuantity?
    var selected = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let food = Text(verbatim: name).font(Theme.editorialFont(.title3)).foregroundStyle(Theme.ink)
        let amount = deliveryQuantityText(quantity)
        let count = Text(amount)
            .accessibilityLabel(quantity == nil ? amount : pantryFormat("Usable %@", amount))
            .font(.headline).monospacedDigit()
            .foregroundStyle(quantity == nil ? Theme.secondary : Theme.ink)
        HStack(alignment: .top, spacing: 12) {
            if !typeSize.isAccessibilitySize {
                PantrySectionIcon(householdPantrySymbol(location))
            }
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        food.fixedSize()
                        Spacer(minLength: 0)
                        count.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        food
                        count
                    }
                }
                Text(pantryLocation(location)).font(.subheadline).foregroundStyle(Theme.secondary)
                if selected {
                    BrandScopeLabel(ht("Selected for this shop"), systemImage: "checkmark.circle.fill", showsSelection: true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .privacySensitive()
    }
}

struct HouseholdEmptyStock: View {
    var body: some View {
        HStack(spacing: 12) {
            PantrySectionIcon("cabinet")
            Text(ht("No household batches recorded."))
                .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
    }
}

enum HouseholdStockField: Hashable { case name, exclusions, quantity }

struct HouseholdStockName: View {
    @Binding var name: String
    let identifier: String
    @FocusState.Binding var focus: HouseholdStockField?

    var body: some View {
        WorkingField(ht("Food name"), onTitleTap: { focus = .name }) {
            TextField(ht("Food name"), text: $name, prompt: Text(""))
                .textFieldStyle(WorkingInputStyle())
                .focused($focus, equals: .name)
                .accessibilityIdentifier(identifier)
        }
    }
}

struct HouseholdStockExclusions: View {
    @Binding var exclusions: String
    @FocusState.Binding var focus: HouseholdStockField?

    var body: some View {
        WorkingField(ht("Food exclusions, one per line"), onTitleTap: { focus = .exclusions }) {
            TextField(ht("Food exclusions, one per line"), text: $exclusions, prompt: Text(""), axis: .vertical)
                .textFieldStyle(WorkingInputStyle())
                .focused($focus, equals: .exclusions)
                .lineLimit(1...5)
        }
    }
}

struct HouseholdStockQuantity: View {
    let title: String
    let identifier: String
    @Binding var literal: String
    @Binding var unit: UnitOfMeasure
    @FocusState.Binding var focus: HouseholdStockField?

    var body: some View {
        Section {
            WorkingField(title, onTitleTap: { focus = .quantity }) {
                TextField(title, text: $literal, prompt: Text(""))
                    .textFieldStyle(WorkingInputStyle())
                    .monospacedDigit()
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .quantity)
                    .accessibilityIdentifier(identifier)
            }
            Picker(ht("Unit"), selection: $unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text(dinnerUnit($0)).tag($0) }
            }
        } footer: {
            Text(ht("Leave the quantity blank if it is unknown. Enter 0 for a confirmed zero."))
        }
    }
}

struct HouseholdStockDates: View {
    @Binding var knownStored: Bool
    @Binding var storedAt: Date
    @Binding var knownUseFirst: Bool
    @Binding var useFirstAt: Date

    var body: some View {
        Toggle(ht("Storage date known"), isOn: $knownStored)
        if knownStored { DatePicker(ht("Stored at"), selection: $storedAt, in: ...Date.now) }
        Toggle(ht("Use-first date known"), isOn: $knownUseFirst)
        if knownUseFirst { DatePicker(ht("Use first by"), selection: $useFirstAt) }
    }
}

private struct SharedPantryRegistration: View {
    @ObservedObject var model: HouseholdShopModel
    @State private var delivery: SharedDeliveryPage
    @State private var pantry: SharedPantryPage
    @Environment(\.dismiss) private var dismiss
    @State private var source: UUID?
    @State private var name = ""
    @State private var exclusions = ""
    @State private var location = "pantry"
    @State private var knowStored = false
    @State private var storedAt = Date()
    @State private var knowUseFirst = false
    @State private var useFirstAt = Date()
    @State private var error: String?
    @FocusState private var editingField: HouseholdStockField?

    init(model: HouseholdShopModel, delivery: SharedDeliveryPage, pantry: SharedPantryPage) {
        self.model = model
        _delivery = State(initialValue: delivery)
        _pantry = State(initialValue: pantry)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    Picker(ht("Food source"), selection: $source) {
                        Text(ht("Food already at home")).tag(nil as UUID?)
                        ForEach(delivery.sources.filter { item in item.confirmed != nil && !pantry.lots.contains { $0.lotId == item.id } }) { item in
                            Text(item.foodName + " · " + item.segmentKey.uuidString.prefix(8)).tag(Optional(item.id))
                        }
                    }
                    if source == nil {
                        HouseholdStockName(name: $name, identifier: "pantry.name", focus: $editingField)
                    }
                    Picker(ht("Storage location"), selection: $location) {
                        Text(ht("Pantry")).tag("pantry")
                        Text(ht("Freezer")).tag("freezer")
                    }.accessibilityIdentifier("pantry.location")
                } header: {
                    BrandScopeLabel(householdPantryText("Household pantry"), systemImage: "person.2").textCase(nil)
                } footer: {
                    Text(ht("Choose the recorded delivery when storing food from this order. It keeps one physical count."))
                }
                Section {
                    HouseholdStockDates(knownStored: $knowStored, storedAt: $storedAt,
                                        knownUseFirst: $knowUseFirst, useFirstAt: $useFirstAt)
                    if source == nil {
                        HouseholdStockExclusions(exclusions: $exclusions, focus: $editingField)
                    }
                } header: {
                    Text(pantryText("Storage details")).marketJournalTitle(.title3)
                }
                if let error { Text(error).foregroundStyle(Theme.error) }
            }
            .keyboardDoneAction(visible: editingField != nil, title: tr("Done")) { editingField = nil }
            .navigationTitle(ht("Add food to storage"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() }.disabled(model.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ht("Store food")) { editingField = nil; Task { await save() } }
                        .disabled(model.busy || (source == nil && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        .accessibilityIdentifier("pantry.saveBatch")
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    private func save() async {
        let edit: SharedPantryEdit
        if let source {
            edit = .storeDelivery(source: source, location: location, storedAt: knowStored ? storedAt : nil,
                                  useFirstAt: knowUseFirst ? useFirstAt : nil)
        } else {
            let tags = exclusions.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            edit = .create(location: location, storedAt: knowStored ? storedAt : nil, useFirstAt: knowUseFirst ? useFirstAt : nil,
                           name: name.trimmingCharacters(in: .whitespacesAndNewlines), exclusions: tags)
        }
        if await model.savePantry(edit, reviewed: pantry, delivery: delivery) {
            dismiss()
        } else { error = model.notice ?? ht("Refresh deliveries and review the current record.") }
    }
}
