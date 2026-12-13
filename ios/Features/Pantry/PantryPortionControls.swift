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

private struct PantryDiscardHistory: View {
    @ObservedObject var model: PantryModel
    let foodID: UUID
    @State private var rows: [PantryDiscardRow] = []
    @State private var loaded: InventoryState?
    @State private var failed = false

    var body: some View {
        JournalList {
            if model.canEdit, let basis = model.snapshot?.state, loaded == basis {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(pantryBatchQuantity(row.amount)).font(.headline).monospacedDigit()
                        if let reason = row.reason { Text(verbatim: reason) }
                        Text(row.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        Text(pantryFormat("Batch %@", String(row.lotID.uuidString.suffix(8))))
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            } else if failed || !model.canEdit { Text(pantryText("This review is unavailable. Return to My Pantry.")) }
            else { ProgressView() }
        }
        .task(id: model.snapshot?.state) {
            rows = []; loaded = nil; failed = false
            guard let basis = model.snapshot?.state, model.canEdit else { return }
            do {
                let result = try await model.discardHistory(foodID: foodID, basis: basis)
                guard !Task.isCancelled else { return }
                rows = result; loaded = basis
            } catch { if !Task.isCancelled { failed = true } }
        }
        .navigationTitle(pantryText("Discard history")).privacySensitive()
    }
}
