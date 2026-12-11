import CoreDomain
import HouseholdClient
import SwiftUI

/// Keep the household, placed order and physical stock on the same reviewed versions.
struct PantryLotReview {
    let delivery: SharedDeliveryPage
    let pantry: SharedPantryPage
    let lot: SharedPantryPage.Lot

    @MainActor init?(model: HouseholdShopModel, shopID: UUID, lotID: UUID) {
        guard model.canReadPantry, let delivery = model.deliveryRecord, let pantry = model.pantryRecord,
              delivery.shopId == shopID, pantry.shopId == shopID, pantry.shopRevision == delivery.shopRevision,
              pantry.placedRevision == delivery.placedRevision, pantry.authorityEpoch == delivery.authorityEpoch,
              pantry.supplyRevision == delivery.supplyRevision, let lot = pantry.lots.first(where: { $0.id == lotID }) else { return nil }
        self.delivery = delivery
        self.pantry = pantry
        self.lot = lot
    }
}

struct SharedPantryLotView: View {
    @ObservedObject var model: HouseholdShopModel
    let shopID: UUID
    let lotID: UUID
    @State private var observing = false
    @State private var error: String?

    private var record: PantryLotReview? { PantryLotReview(model: model, shopID: shopID, lotID: lotID) }

    var body: some View {
        WorkingForm {
            if let record {
                let lot = record.lot
                Section {
                    HouseholdBatchHeading(name: lot.foodName, location: lot.location,
                                          quantity: lot.observation?.quantity, selected: lot.selected)
                        .accessibilityElement(children: .combine)
                    if let date = lot.observation.flatMap({ serviceDate($0.confirmedAt) }) {
                        LabeledContent(ht("Confirmed at"), value: date.formatted())
                    }
                    if let date = lot.useFirstAt.flatMap(serviceDate) {
                        LabeledContent(ht("Use first by"), value: date.formatted()).font(.headline)
                    }
                    if let date = lot.storedAt.flatMap(serviceDate) {
                        LabeledContent(ht("Stored at"), value: date.formatted())
                    }
                    if !lot.exclusionTags.isEmpty {
                        LabeledContent(ht("Food exclusions"), value: lot.exclusionTags.joined(separator: ", "))
                    }
                    LabeledContent(ht("Batch reference"), value: String(lotID.uuidString.suffix(8)))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                .monospacedDigit()
                .privacySensitive()
                if model.shop?.phase == "placed" && model.pending == nil {
                    if lot.origin == "manual" {
                        Button(ht("Review usable stock")) { observing = true }
                            .buttonStyle(PrimaryAction())
                            .accessibilityIdentifier("pantry.observe")
                    } else {
                        Text(ht("This batch follows its original delivery. Correct its usable quantity in What came home for that order."))
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true).pantryPaper()
                    }
                    Section {
                        Button(lot.selected ? ht("Remove from this shop") : ht("Use this batch for this shop")) {
                            Task {
                                let saved = await model.savePantry(.select(lot: lotID, selected: !lot.selected),
                                                                   reviewed: record.pantry, delivery: record.delivery)
                                error = saved ? nil : model.notice ?? ht("Refresh deliveries and review the current record.")
                            }
                        }
                        .disabled(model.busy || (lot.selected && !lot.matches.isEmpty))
                        .accessibilityIdentifier("pantry.select")
                        if lot.selected {
                            NavigationLink {
                                SharedPantryMatches(model: model, shopID: shopID, lotID: lotID)
                            } label: {
                                PantryRouteLabel(ht("Meal ingredient matches"), systemImage: "fork.knife")
                            }
                            .accessibilityIdentifier("pantry.matches")
                        }
                    } header: {
                        Text(pantryText("For this shop")).marketJournalTitle(.title3)
                    } footer: {
                        if lot.selected && !lot.matches.isEmpty {
                            Text(ht("Release reservations and remove this shop’s ingredient matches before removing the batch."))
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(Theme.error) }
            } else { Text(ht("Refresh deliveries and review the current record.")) }
        }
        .navigationTitle(record?.lot.foodName ?? ht("Pantry and freezer"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $observing) {
            if let record { SharedPantryObservationView(model: model, record: record) }
        }
    }
}

private struct SharedPantryObservationView: View {
    @ObservedObject var model: HouseholdShopModel
    @State private var record: PantryLotReview
    @Environment(\.dismiss) private var dismiss
    @State private var literal = ""
    @State private var unit = UnitOfMeasure.count
    @State private var checked: Checked?
    @State private var previewing = false
    @State private var error: String?
    @FocusState private var editing: HouseholdStockField?

    private struct Checked {
        let edit: SharedPantryEdit
        let preview: SharedPantryObservationPreview
        let quantity: SharedMealQuantity?
    }

    init(model: HouseholdShopModel, record: PantryLotReview) {
        self.model = model
        _record = State(initialValue: record)
        if let q = record.lot.observation?.quantity, let oldUnit = UnitOfMeasure(rawValue: q.unit),
           let amount = try? Rational(Int64(q.amount.numerator), Int64(q.amount.denominator)) {
            _literal = State(initialValue: amount.description)
            _unit = State(initialValue: oldUnit)
        }
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    WorkingRecordHeading(record.lot.foodName, detail: pantryLocation(record.lot.location),
                                         systemImage: householdPantrySymbol(record.lot.location))
                    LabeledContent(ht("Previously confirmed"), value: deliveryQuantityText(record.lot.observation?.quantity))
                    if let checked {
                        LabeledContent(ht("New usable quantity"), value: deliveryQuantityText(checked.quantity))
                            .font(.headline)
                    }
                } header: {
                    BrandScopeLabel(householdPantryText("Household pantry"), systemImage: "person.2").textCase(nil)
                }
                .monospacedDigit()
                .privacySensitive()
                if let checked {
                    Section {
                        if checked.preview.otherShopsAffected {
                            Label(ht("This change also affects food committed to another shop."), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                        } else if checked.preview.otherShopsCommitted {
                            Text(ht("Another shop uses this batch. Its covered quantities stay the same."))
                                .foregroundStyle(Theme.secondary)
                        }
                        ForEach(Array(checked.preview.needs.enumerated()), id: \.offset) { _, row in
                            mealImpact(row)
                        }
                        if checked.preview.needs.isEmpty {
                            Text(ht("This batch has no linked needs in this shop.")).foregroundStyle(Theme.secondary)
                        }
                    } header: {
                        Text(ht("Effect on linked meals")).marketJournalTitle(.title2)
                    }
                    Button(ht("Edit quantity"), systemImage: "pencil") { self.checked = nil; error = nil }
                        .disabled(model.busy)
                } else {
                    HouseholdStockQuantity(title: ht("New usable quantity"), identifier: "pantry.amount",
                                           literal: $literal, unit: $unit, focus: $editing)
                    if previewing { ProgressView(ht("Checking service…")) }
                }
                if let error { Text(error).foregroundStyle(Theme.error) }
            }
            .keyboardDoneAction(visible: editing != nil, title: tr("Done")) { editing = nil }
            .navigationTitle(ht("Review usable stock"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() }.disabled(model.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    if let checked {
                        Button(ht("Confirm")) { Task { await confirm(checked) } }
                            .disabled(model.busy).accessibilityIdentifier("pantry.confirmObservation")
                    } else {
                        Button(ht("Preview")) { editing = nil; Task { await preview() } }
                            .disabled(model.busy || previewing).accessibilityIdentifier("pantry.preview")
                    }
                }
            }
            .interactiveDismissDisabled(model.busy)
        }
    }

    @ViewBuilder
    private func mealImpact(_ row: SharedPantryObservationPreview.Need) -> some View {
        if let meal = record.delivery.meals?.first(where: { $0.id == row.occurrenceId && $0.revision == row.mealRevision }),
           let plan = meal.meal.planning, let ingredient = plan.ingredients.first(where: { $0.id == row.ingredientId }) {
            VStack(alignment: .leading, spacing: 7) {
                Text(verbatim: meal.meal.title).marketJournalTitle(.title3)
                Text(sharedMealScheduleText(meal.meal.day)).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(verbatim: ingredient.name).font(.headline)
                let groups = plan.groups.filter { row.groupIds.contains($0.id) }.map(\.name)
                if !groups.isEmpty {
                    Text(groups.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Divider()
                impact(ht("Covered before"), row.beforeCovered, row.required)
                impact(ht("Covered after"), row.afterCovered, row.required).fontWeight(.semibold)
                impact(ht("Missing before"), row.beforeMissing, row.required)
                impact(ht("Missing after"), row.afterMissing, row.required).fontWeight(.semibold)
                ForEach(row.afterReservations, id: \.reservationId) { promise in
                    if let before = row.beforeReservations.first(where: { $0.reservationId == promise.reservationId }) {
                        let source = record.pantry.lots.first(where: { $0.id == promise.sourceId })?.foodName
                            ?? record.delivery.sources.first(where: { $0.id == promise.sourceId })?.foodName
                        Divider()
                        if let source { Text(verbatim: source).font(.headline) }
                        impact(ht("Reserved quantity"), promise.requested, row.required)
                        impact(ht("Available for this reservation before"), before.backed, row.required)
                        impact(ht("Available for this reservation after"), promise.backed, row.required).fontWeight(.semibold)
                    }
                }
            }
            .monospacedDigit()
            .padding(.vertical, 6)
            .privacySensitive()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("pantry.impact." + ([row.occurrenceId, row.ingredientId] + row.groupIds).map(\.uuidString).joined(separator: "."))
        }
    }

    private func impact(_ label: String, _ fraction: SharedDeliveryCoverage.Fraction?, _ requirement: SharedMealQuantity?) -> some View {
        let u = requirement.flatMap { UnitOfMeasure(rawValue: $0.unit) }
        let amount = fraction.flatMap { f in u.map { f.quantityText(unit: $0) } }
        return LabeledContent(label, value: amount ?? ht("Unknown"))
    }

    private func preview() async {
        guard !previewing else { return }
        previewing = true
        defer { previewing = false }
        let currentLiteral = literal, currentUnit = unit
        do {
            let value = try DinnerEntry.quantity(literal, unit: unit).map {
                SharedMealQuantity(amount: .init(numerator: Int($0.amount.numerator), denominator: Int($0.amount.denominator)),
                                   unit: unit.rawValue, originalLiteral: $0.originalLiteral)
            }
            let edit = SharedPantryEdit.observe(lot: record.lot.id, previous: record.lot.observation?.observationId,
                                                confirmedAt: Date(), quantity: value)
            _ = try edit.body(reviewed: record.pantry, delivery: record.delivery)
            let proposed = try await model.previewPantryObservation(edit, reviewed: record.pantry, delivery: record.delivery)
            guard literal == currentLiteral, unit == currentUnit else { return }
            checked = .init(edit: edit, preview: proposed, quantity: value)
            error = nil
        } catch {
            self.error = ht("Check the quantity and refresh the batch before reviewing again.")
        }
    }

    private func confirm(_ checked: Checked) async {
        if await model.savePantry(checked.edit, reviewed: record.pantry, delivery: record.delivery, preview: checked.preview) {
            dismiss()
        } else {
            error = model.notice ?? ht("Refresh deliveries and review the current record.")
        }
    }
}
