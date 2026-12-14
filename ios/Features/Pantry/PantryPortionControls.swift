import CoreDomain
import SwiftUI
import LocalStore

struct PantryPortionControls: View {
    @ObservedObject var model: PantryModel
    let lot: InventoryLot
    let allowSplit: Bool
    @State private var moving = false
    @State private var discarding = false
    @State private var moved = ""
    @State private var moveUnit: UnitOfMeasure?
    @State private var discarded = ""
    @State private var reason = ""
    @State private var destination: InventoryLocation?

    private var free: Quantity? { model.snapshot?.availability.lots.first { $0.id == lot.id }?.free }
    private var moveAmount: Quantity? { try? DinnerEntry.quantity(moved, unit: moveUnit ?? lot.unit) }
    private var canMove: Bool {
        guard let moveAmount, let free, let physical = lot.count.quantity,
              let amount = try? moveAmount.converted(to: lot.unit) else { return false }
        return amount > .zero && amount <= free.amount && amount < physical.amount
    }
    private var discardAmount: Quantity? { try? DinnerEntry.quantity(discarded, unit: lot.unit) }
    private var productDiscards: Int {
        (model.snapshot?.lots ?? []).filter { $0.foodID == lot.foodID }.reduce(0) { $0 + ($1.discardedTimes ?? 0) }
    }

    private var validDiscard: Bool {
        lot.count.quantity?.amount != .zero && reason.utf8.count <= 256 && validDiscardAmount
    }

    private var validDiscardAmount: Bool {
        if discarded.isEmpty { return true }
        guard let discardAmount, let count = lot.count.quantity else { return false }
        return discardAmount.amount > .zero && discardAmount.amount <= count.amount
    }

    private func amountField(_ title: String, text: Binding<String>) -> some View {
        WorkingField(title) {
            TextField("", text: text, prompt: Text(pantryText("For example, 1/2")))
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .font(.body.monospacedDigit())
                .submitLabel(.done)
        }
    }

    @ViewBuilder private var transfer: some View {
        if allowSplit, let free, free.amount > .zero {
            LabeledContent(pantryText("Available for other meals"), value: pantryBatchQuantity(free))
            amountField(pantryText("Amount to move"), text: $moved)
            if lot.unit == .count {
                LabeledContent(pantryText("Unit"), value: pantryEntryUnit(.count))
            } else {
                Picker(pantryText("Unit"), selection: Binding(get: { moveUnit ?? lot.unit }, set: { moveUnit = $0 })) {
                    ForEach(UnitOfMeasure.allCases.filter { $0.dimension == lot.unit.dimension }, id: \.self) {
                        Text(pantryEntryUnit($0)).tag($0)
                    }
                }
            }
            if !moved.isEmpty && !canMove {
                Text(pantryText("Move only what’s available and leave some in this batch."))
                    .font(.subheadline).foregroundStyle(Theme.error)
            }
            Picker(pantryText("Move to"), selection: $destination) {
                Text(pantryText("Choose a place")).tag(nil as InventoryLocation?)
                ForEach(InventoryLocation.allCases.filter { $0 != lot.location }, id: \.self) {
                    Text(pantryLocationName($0)).tag(Optional($0))
                }
            }
            Button(pantryText("Review transfer")) {
                guard canMove, let moveAmount, let destination, destination != lot.location else { return }
                Task { await model.preparePortion(.split(amount: moveAmount, destination: destination, lotID: UUID(),
                                                          eventID: UUID(), observationID: UUID()), from: lot) }
            }
            .buttonStyle(PrimaryAction())
            .disabled(!canMove || destination == nil || destination == lot.location)
        } else {
            Text(pantryText("Recount this batch and review its reservations before moving part of it."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder private var discard: some View {
        if let count = lot.count.quantity {
            LabeledContent(pantryText("Previously recorded"), value: pantryBatchQuantity(count))
        }
        amountField(pantryText("Amount discarded (optional)") + " · " + pantryUnit(lot.unit), text: $discarded)
        if discarded.isEmpty {
            Label(pantryText("Without a measured amount, the remaining count becomes unknown."), systemImage: "info.circle")
                .font(.subheadline).foregroundStyle(Theme.warning)
        } else if lot.count.quantity == nil {
            Text(pantryText("This batch needs a measured count before you can subtract an amount."))
                .font(.subheadline).foregroundStyle(Theme.error)
        } else if !validDiscardAmount {
            Text(pantryText("Enter more than zero and no more than the recorded amount."))
                .font(.subheadline).foregroundStyle(Theme.error)
        }
        WorkingField(pantryText("Reason (optional)")) {
            TextField("", text: $reason, axis: .vertical).lineLimit(1...4).textFieldStyle(WorkingInputStyle())
                .accessibilityIdentifier("pantry.discardReason")
        }
        if reason.utf8.count > 256 {
            Text(pantryText("Shorten the reason to continue.")).font(.subheadline).foregroundStyle(Theme.error)
        }
        Button(pantryText("Review discard")) {
            guard validDiscard else { return }
            let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            let action = InventoryPortionAction.discard(amount: discardAmount, reason: note.isEmpty ? nil : note)
            Task { await model.preparePortion(action, from: lot) }
        }
        .buttonStyle(PrimaryAction()).disabled(!validDiscard)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $moving) {
            transfer
        } label: {
            PantryRouteLabel(pantryText("Move some"), systemImage: "arrow.triangle.branch")
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pantry.moveSome"))
        DisclosureGroup(isExpanded: $discarding) {
            discard
        } label: {
            PantryRouteLabel(pantryText("Discarded"), systemImage: "trash")
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pantry.discarded"))
        .disabled(lot.count.quantity?.amount == .zero)
        if productDiscards > 0 {
            NavigationLink {
                PantryDiscardHistory(model: model, foodID: lot.foodID)
            } label: {
                LabeledContent(pantryText("Recorded discards for this product"), value: productDiscards.formatted())
            }
        }
        if let undo = lot.discardUndo {
            Button {
                Task { await model.preparePortion(.undoDiscard(eventID: undo.eventID), from: lot) }
            } label: {
                JournalActionLabel(pantryText("Undo discard"), systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.plain)
        }
    }
}

struct PantryPortionSummary: View {
    let action: InventoryPortionAction
    var body: some View {
        switch action {
        case let .split(quantity, destination, _, _, _):
            LabeledContent(pantryFormat("Move to %@", pantryLocationName(destination)), value: pantryQuantity(quantity))
        case let .discard(quantity, reason):
            LabeledContent(pantryText("Discarded"), value: pantryQuantity(quantity))
            if let reason { Text(verbatim: reason) }
        case .undoDiscard: Text(pantryText("Undo discard"))
        }
    }
}

/// Discards belong to a product, even when several batches share it. Resolve only the
/// chosen product's events, including undo, through the same reader as the batch screen.
struct PantryDiscardProducts: View {
    @ObservedObject var pickup: PickupModel
    let original: PantryFoodHistoryBasis
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @State private var loaded: PantryModel?
    @State private var failed = false
    @State private var attempt = UUID()

    private var current: Bool {
        PantryFoodHistoryBasis.current(pickup: pickup, access: access, scene: scene) == original
    }

    private struct Product: Identifiable {
        let id: UUID
        let name: String
        let batches: String
    }

    private func products(_ lots: [InventoryLot]) -> [Product] {
        let recorded = lots.filter { ($0.discardedTimes ?? 0) > 0 }
        return Dictionary(grouping: recorded, by: \.foodID).compactMap { id, group -> Product? in
            guard let first = group.first else { return nil }
            let batches = group.count == 1 ? pantryFormat("Batch %@", String(first.id.uuidString.suffix(8)))
                : pantryFormat("Batches with discards · %@", group.count.formatted())
            return Product(id: id, name: first.name, batches: batches)
        }.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
        }
    }

    var body: some View {
        Group {
            if !current {
                Text(pantryText("This review is unavailable. Return to My Pantry."))
            } else if let loaded, loaded.canEdit, let snapshot = loaded.snapshot, snapshot.state == original.state {
                let foods = products(snapshot.lots)
                if foods.count == 1, let only = foods.first {
                    PantryDiscardHistory(model: loaded, foodID: only.id, authorized: { current })
                } else {
                    JournalList {
                        ForEach(foods) { product in
                            NavigationLink {
                                PantryDiscardHistory(model: loaded, foodID: product.id, authorized: { current })
                            } label: {
                                HistoryRouteLabel(product.name, detail: product.batches, symbol: "shippingbox", tint: DinnerTint.honey)
                            }.accessibilityIdentifier("records.foodDiscarded.product." + product.id.uuidString)
                        }
                    }
                }
            } else if failed {
                Button(pantryText("Try again")) { attempt = UUID() }.frame(minHeight: 44)
            } else {
                ProgressView(pantryText("Working…"))
            }
        }
        .navigationTitle(pantryText("Discard history")).privacySensitive()
        .task(id: attempt) {
            guard current, loaded == nil else { return }
            failed = false
            guard let model = pickup.makePantryModel() else { failed = true; return }
            await model.loadDigestReview(waitForShelfRead: true) { current }
            guard !Task.isCancelled, current else { return }
            guard model.canEdit, model.snapshot?.state == original.state else { failed = true; return }
            loaded = model
        }
    }
}

private struct PantryDiscardHistory: View {
    @ObservedObject var model: PantryModel
    let foodID: UUID
    var authorized: @MainActor () -> Bool = { true }
    @State private var rows: [PantryDiscardRow] = []
    @State private var loaded: InventoryState?
    @State private var failed = false

    var body: some View {
        JournalList {
            if authorized(), model.canEdit, let basis = model.snapshot?.state, loaded == basis {
                if let lot = model.snapshot?.lots.first(where: { $0.foodID == foodID }) {
                    Section {
                        HistoryPanel(lot.name,
                                     detail: pantryFormat("Recorded discards · %@", rows.count.formatted()),
                                     pose: .date, tint: DinnerTint.honey)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("pantry.discardCount")
                    }
                }
                if rows.isEmpty { Text(pantryText("No discards recorded for this food.")) }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 7) {
                        ShopValuePair {
                            Text(row.amount == nil ? pantryText("Amount unknown") : pantryBatchQuantity(row.amount))
                                .font(.headline).monospacedDigit()
                            Text(row.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        if let reason = row.reason { Text(verbatim: reason).foregroundStyle(Theme.ink) }
                        Text(pantryFormat("Batch %@", String(row.lotID.uuidString.suffix(8))))
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("pantry.discardEvent." + row.id.uuidString)
                }
            } else if !authorized() || failed || !model.canEdit { Text(pantryText("This review is unavailable. Return to My Pantry.")) }
            else { ProgressView() }
        }
        .task(id: model.snapshot?.state) {
            rows = []; loaded = nil; failed = false
            guard authorized(), let basis = model.snapshot?.state, model.canEdit else { return }
            do {
                let result = try await model.discardHistory(foodID: foodID, basis: basis)
                guard !Task.isCancelled, authorized(), model.snapshot?.state == basis else { return }
                rows = result; loaded = basis
            } catch { if !Task.isCancelled { failed = true } }
        }
        .navigationTitle(pantryText("Discard history")).privacySensitive()
    }
}
