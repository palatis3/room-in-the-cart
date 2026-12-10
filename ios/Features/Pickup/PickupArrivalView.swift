import SwiftUI
import UIKit
import CoreDomain

/// Default arrival keys are stable across reopening an order. Only an explicit new delivery creates a new automatic segment.
struct ArrivalDeliveryReferences: Equatable {
    var receipt = ""
    var segment = ""
    private var additionalSegment: UUID?

    mutating func startAnother() {
        additionalSegment = UUID()
        segment = ""
    }

    func key(orderID: UUID, line: PickupOrderLine) -> ReceiptKey {
        let event = receipt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? orderID.uuidString : receipt
        let part = segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? additionalSegment?.uuidString ?? "1" : segment
        return ReceiptKey(sourceEventID: event, orderLineID: line.id, branchID: line.branchID, segmentID: part)
    }

    func canRecord(_ key: ReceiptKey, in pickup: PickupLedger) -> Bool {
        if additionalSegment != nil { return true }
        let previous = pickup.receipts.filter { $0.key.orderLineID == key.orderLineID }
        return previous.isEmpty || previous.contains { $0.key == key }
    }
}

struct ArrivalLineEntry: Equatable {
    var references: ArrivalDeliveryReferences
    var occurred: Date
    let lineID: UUID?
    var disposition: ReceiptDisposition = .received {
        didSet { if disposition != oldValue { matched = false } }
    }
    var item: String {
        didSet { if item != oldValue { matched = false } }
    }
    var received = ""
    var usable = ""
    var unit: UnitOfMeasure {
        didSet { if unit != oldValue { matched = false } }
    }
    var matched = false
    var observationID = UUID()

    init(line: PickupOrderLine? = nil, references: ArrivalDeliveryReferences = .init(), occurred: Date = Date()) {
        self.references = references
        self.occurred = occurred
        lineID = line?.id
        item = line?.name ?? ""
        unit = line?.ordered.unit ?? .count
    }
}

extension ArrivalLineEntry {
    func evidence(for line: PickupOrderLine, orderID: UUID) throws -> (ReceiptFragment, UsableObservation?) {
        guard lineID == line.id else { throw PickupError.unknownOrderLine }
        let key = references.key(orderID: orderID, line: line)
        if disposition == .noFill {
            let zero = Quantity(amount: .zero, unit: line.ordered.unit, originalLiteral: "0")
            return (.init(key: key, itemName: line.name, received: zero, disposition: .noFill, receivedAt: occurred), nil)
        }
        guard !item.isEmpty, let amount = try ComparisonModel.quantity(received, unit) else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        let fragment = ReceiptFragment(key: key, itemName: item, received: amount, disposition: disposition, receivedAt: occurred)
        let observation = try ComparisonModel.quantity(usable, unit).map {
            UsableObservation(id: observationID, receipt: key, usable: $0, confirmedAt: occurred, confirmedMatchToOrderLine: matched)
        }
        return (fragment, observation)
    }
}

/// Only the current private editing session retains unsaved fields. No receipt is written by navigation.
struct ArrivalDrafts {
    var orderID: UUID?
    var entries: [UUID: ArrivalLineEntry] = [:]
    var lastEdited: UUID?
}

func arrivalLineLabel(_ line: PickupOrderLine, in order: [PickupOrderLine], language: String? = nil) -> String {
    let label = line.name + " · " + pQuantity(line.ordered, language: language)
    guard order.contains(where: {
        $0.id != line.id && $0.name == line.name && $0.ordered.amount == line.ordered.amount && $0.ordered.unit == line.ordered.unit
    }), let offset = order.firstIndex(where: { $0.id == line.id }) else { return label }
    let format = language.map { pCook("Order line %lld", language: $0) } ?? pTr("Order line %lld")
    return label + " · " + String(format: format, Int64(offset + 1))
}

struct PickupArrivalView: View {
    private enum Field: Hashable { case item, received, usable, evidence, segment }
    @FocusState private var focused: Field?
    @ObservedObject var model: PickupModel
    @State private var entry = ArrivalLineEntry()
    @State private var initialEntry = ArrivalLineEntry()
    @State private var confirmingNoFill = false
    @State private var editingGeneration: UUID?
    @State private var showingReferences = false
    @State private var entryOrderID: UUID?
    @State private var formError: String?

    private var orderLines: [PickupOrderLine] { model.journey?.pickup?.orderLines ?? [] }
    private var selectedLine: PickupOrderLine? { orderLines.first { $0.id == entry.lineID } }
    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            Section {
                Picker(pTr("Original order line"), selection: Binding(get: { entry.lineID }, set: { id in
                    guard id != entry.lineID else { return }
                    keepDraft()
                    var shared = ArrivalDeliveryReferences()
                    shared.receipt = entry.references.receipt
                    shared.segment = entry.references.segment
                    select(id, references: shared)
                    formError = nil
                })) {
                    Text(pTr("Choose a line")).tag(UUID?.none)
                    ForEach(orderLines) { line in Text(verbatim: arrivalLineLabel(line, in: orderLines)).tag(Optional(line.id)) }
                }
                if let line = selectedLine {
                    WorkingRecordHeading(pQuantity(line.ordered), detail: pTr("Confirmed ordered amount"),
                                         systemImage: "shippingbox")
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(pTr("Confirmed ordered amount"))
                        .accessibilityValue(pQuantity(line.ordered))
                }
            } header: {
                Text(pTr("Review discrepancies"))
            } footer: {
                Text(pTr("Unchecked lines remain unverified. Received food and confirmed usable food are separate."))
            }
            Section {
                Picker(pTr("What happened"), selection: Binding(get: { entry.disposition }, set: { next in
                    if next == .noFill && (!entry.received.isEmpty || !entry.usable.isEmpty) {
                        confirmingNoFill = true
                    } else { entry.disposition = next }
                })) {
                    Text(pTr("Received")).tag(ReceiptDisposition.received)
                    Text(pTr("None arrived")).tag(ReceiptDisposition.noFill)
                    Text(pTr("Partial fill")).tag(ReceiptDisposition.partial)
                    Text(pTr("Wrong item")).tag(ReceiptDisposition.wrongItem)
                    Text(pTr("Late arrival")).tag(ReceiptDisposition.late)
                }
                if entry.disposition == .noFill {
                    if let line = selectedLine {
                        LabeledContent(arrivalLineLabel(line, in: orderLines), value: pTr("Received") + " · " + pQuantity(.zero, unit: line.ordered.unit))
                            .accessibilityIdentifier("arrival.zeroPreview")
                        Text(pTr("Usable amount unverified"))
                    }
                } else {
                    WorkingField(pTr("Actual item name")) {
                        TextField("", text: $entry.item)
                            .textFieldStyle(WorkingInputStyle())
                            .focused($focused, equals: .item)
                    }
                    quantityField(pTr("Physical amount received"), text: $entry.received, field: .received)
                    quantityField(pTr("Confirmed usable amount (optional)"), text: $entry.usable, field: .usable)
                    Picker(pTr("Unit"), selection: $entry.unit) { ForEach(UnitOfMeasure.allCases, id: \.self) { Text(pTr($0.rawValue)).tag($0) } }
                    Toggle(pTr("I checked the identity, units and meal constraints"), isOn: $entry.matched)
                }
                DisclosureGroup(pTr("Delivery references (optional)"), isExpanded: $showingReferences) {
                    Text(pTr("Use the receipt number or a label for this part of a split delivery if you have one."))
                    TextField(pTr("Receipt or delivery reference"), text: receiptField($entry.references.receipt))
                        .focused($focused, equals: .evidence)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(pTr("Split delivery reference"), text: receiptField($entry.references.segment))
                        .focused($focused, equals: .segment)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }.accessibilityIdentifier("arrival.references")
                DatePicker(pTr("Actual arrival"), selection: $entry.occurred, in: ...model.stockReviewDate)
                Button(pTr("Save observed arrival")) { save() }.buttonStyle(PrimaryAction())
                    .disabled(model.hasPendingSave || needsAnotherDelivery)
                if needsAnotherDelivery {
                    Text(pTr("An arrival is already saved for this item. Start another delivery to record more, or review the saved arrival below."))
                }
                if let formError { Text(formError).foregroundStyle(Theme.error) }
                Button(pTr("Start another delivery for this item")) {
                    var next = entry.references
                    next.startAnother()
                    entry = ArrivalLineEntry(line: selectedLine, references: next, occurred: model.stockReviewDate)
                    formError = nil
                }.disabled(selectedLine == nil || model.hasPendingSave)
            }
            Section(pTr("Saved arrivals and usable corrections")) {
                ForEach(Array((model.journey?.pickup?.receipts ?? []).enumerated()), id: \.offset) { _, receipt in
                    VStack(alignment: .leading) {
                        Text(receipt.itemName).marketJournalTitle(.title3)
                        Text("\(pTr("Received")): \(pQuantity(receipt.received)) · \(pTr(receipt.disposition.rawValue))")
                            .monospacedDigit()
                        DisclosureGroup(pTr("Saved delivery references")) {
                            LabeledContent(pTr("Receipt or delivery reference"), value: receipt.key.sourceEventID)
                            LabeledContent(pTr("Split delivery reference"), value: receipt.key.segmentID)
                        }
                        LabeledContent(pTr("Actual arrival")) {
                            Text(receipt.receivedAt, format: .dateTime.month().day().year().hour().minute())
                        }
                        if let observation = model.journey?.pickup?.usableObservations.last(where: { $0.receipt == receipt.key }) {
                            Text("\(pTr("Usable")): \(pQuantity(observation.usable))")
                            if receipt.receivedAt > model.stockReviewDate || observation.confirmedAt > model.stockReviewDate {
                                Text(pTr("Future-dated evidence is not counted as available food."))
                            }
                        } else { Text(pTr("Usable amount unverified")) }
                        NavigationLink(pTr("Correct usable amount")) {
                            PickupUsableCorrectionView(model: model, receipt: receipt).id(receipt.key)
                        }
                    }
                }
            }
            NavigationLink(pTr("Review protected portions and repair meals")) { PickupRepairView(model: model) }
        }
        .onChange(of: model.journey?.pickup?.orderID, initial: true) { _, orderID in
            guard orderID != entryOrderID else { return }
            entryOrderID = orderID
            editingGeneration = model.privatePantryGeneration
            if model.arrivalDrafts.orderID != orderID { model.arrivalDrafts = ArrivalDrafts(orderID: orderID) }
            showingReferences = false
            formError = nil
            let remaining = model.journey?.unobservedRetailerLines(at: model.stockReviewDate) ?? []
            let resume = model.arrivalDrafts.lastEdited.flatMap { id in orderLines.first { $0.id == id } }
            select(resume?.id ?? (remaining.count == 1 ? remaining.first?.id : nil))
        }
        .onDisappear { keepDraft() }
        .alert(pTr("Record that none arrived?"), isPresented: $confirmingNoFill) {
            Button(pTr("Use zero received")) { entry.disposition = .noFill }
            Button(pTr("Cancel"), role: .cancel) { }
        } message: {
            Text(pTr("Saving will record zero received. Your typed amounts are kept if you switch back before saving."))
        }
        .keyboardDoneAction(visible: focused != nil, title: pTr("Done"), identifier: "arrival.keyboardDone") { focused = nil }
        .navigationTitle(pTr("What came home"))
        .disabled(model.saving)
    }

    private func quantityField(_ title: String, text: Binding<String>, field: Field) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title)
                .font(.subheadline)
                .accessibilityHidden(true)
            TextField(title, text: text, prompt: Text(verbatim: ""))
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(.numbersAndPunctuation)
                .accessibilityLabel(Text(verbatim: title))
                .focused($focused, equals: field)
        }
        .accessibilityElement(children: .contain)
    }

    private var needsAnotherDelivery: Bool {
        guard let pickup = model.journey?.pickup, let line = selectedLine else { return false }
        return !entry.references.canRecord(entry.references.key(orderID: pickup.orderID, line: line), in: pickup)
    }

    private func receiptField(_ field: Binding<String>) -> Binding<String> {
        Binding(get: { field.wrappedValue }, set: { value in
            guard value != field.wrappedValue else { return }
            if let line = selectedLine, let pickup = model.journey?.pickup,
               pickup.receipts.contains(where: { $0.key == entry.references.key(orderID: pickup.orderID, line: line) }) {
                entry = ArrivalLineEntry(line: line, references: entry.references, occurred: entry.occurred)
                formError = nil
            } else {
                entry.observationID = UUID()
            }
            field.wrappedValue = value
        })
    }

    private func select(_ id: UUID?, references: ArrivalDeliveryReferences = .init()) {
        let line = orderLines.first { $0.id == id }
        let fresh = ArrivalLineEntry(line: line, references: references, occurred: model.stockReviewDate)
        initialEntry = fresh
        entry = line.flatMap { model.arrivalDrafts.entries[$0.id] } ?? fresh
    }

    private func keepDraft() {
        guard let id = entry.lineID, editingGeneration == model.privatePantryGeneration,
              let order = entryOrderID, model.journey?.pickup?.orderID == order,
              model.arrivalDrafts.orderID == order else { return }
        if entry != initialEntry {
            model.arrivalDrafts.entries[id] = entry
            model.arrivalDrafts.lastEdited = id
        }
    }

    private func save() {
        do {
            guard let line = selectedLine, let pickup = model.journey?.pickup, pickup.orderID == entryOrderID else {
                throw CocoaError(.validationMissingMandatoryProperty)
            }
            let reviewed = entry
            let (fragment, observation) = try reviewed.evidence(for: line, orderID: pickup.orderID)
            guard reviewed.references.canRecord(fragment.key, in: pickup) else { return }
            Task {
                guard model.journey?.pickup?.orderID == pickup.orderID, editingGeneration == model.privatePantryGeneration else { return }
                if await model.receive(fragment, usable: observation), model.arrivalDrafts.orderID == pickup.orderID {
                    formError = nil
                    model.arrivalDrafts.entries[line.id] = nil
                    if model.arrivalDrafts.lastEdited == line.id { model.arrivalDrafts.lastEdited = nil }
                    initialEntry = reviewed
                }
            }
        } catch { formError = pTr("Choose an order line and check the arrival details.") }
    }
}
struct PickupOfferView: View {
    @ObservedObject var model: PickupModel
    @State private var editor: OfferEditorSelection?
    private struct OfferEditorSelection: Identifiable {
        let id = UUID()
        let journey: PickupJourney
        let original: PickupOffer?
    }
    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if let journey = model.journey {
                Section(pTr("Store offer")) {
                    Button(pTr("New store offer")) {
                        editor = OfferEditorSelection(journey: journey, original: nil)
                    }.accessibilityIdentifier("pickup.offer.new").frame(minHeight: 44)
                        .disabled(model.saving || model.hasPendingSave || (journey.pickup?.orderLines.isEmpty ?? true))
                    Text(pTr("Open a saved offer to update its pending household preference or retailer response. A new offer creates a separate record."))
                }
                ForEach(journey.offers) { offer in
                    Section {
                        PickupOfferFacts(offer: offer, journey: journey)
                            .accessibilityIdentifier("pickup.offer.saved.\(offer.id.uuidString)")
                        Button(pTr("Review or edit saved offer")) {
                            editor = OfferEditorSelection(journey: journey, original: offer)
                        }.accessibilityIdentifier("pickup.offer.edit.\(offer.id.uuidString)")
                            .frame(minHeight: 44).disabled(model.saving || model.hasPendingSave)
                        if let workspaceID = model.sourceWorkspaceID {
                            ContextualReminderLink(request: .init(target: .offer(workspaceID: workspaceID, journeyID: journey.id, offerID: offer.id),
                                sourceRevision: journey.revision, sourceSavedAt: journey.savedAt))
                                .disabled(model.saving || model.hasPendingSave)
                        }
                        let copyCurrent = offer.evaluation == nil || (try? PickupOfferEvaluation.isCurrent(offer: offer, journey: journey)) == true
                        if copyCurrent {
                            Text(pickupOfferRetailerNote(offer)).textSelection(.enabled)
                        } else {
                            Text(pTr("Review the changed forecast before previewing or copying its retailer note."))
                        }
                        Button(pTr("Copy retailer note without changing decision")) { Task {
                            let note = pickupOfferRetailerNote(offer)
                            let attempt = PickupOfferAction(id: UUID(), offerID: offer.id, kind: .copyAttempted, occurredAt: Date())
                            guard await model.recordReviewedOfferAction(attempt, offer: offer, journeyID: journey.id),
                                  model.journey?.id == journey.id,
                                  model.journey?.offers.first(where: { $0.id == offer.id }) == offer,
                                  !model.saving, !model.hasPendingSave,
                                  offer.evaluation == nil || (try? PickupOfferEvaluation.isCurrent(offer: offer, journey: model.journey ?? journey)) == true else { return }
                            UIPasteboard.general.string = note
                            let copied = PickupOfferAction(id: UUID(), offerID: offer.id, kind: .copied, occurredAt: Date())
                            await model.recordReviewedOfferAction(copied, offer: offer, journeyID: journey.id)
                        } }.accessibilityIdentifier("pickup.offer.copy.\(offer.id.uuidString)")
                            .frame(minHeight: 44).disabled(model.saving || model.hasPendingSave || !copyCurrent)
                    }
                }
            }
        }
        .navigationTitle(pTr("Review store offer"))
        .sheet(item: $editor) { selected in
            NavigationStack { PickupOfferEditorView(model: model, journey: selected.journey, original: selected.original) }
        }
        .onChange(of: model.selectedID) { _, _ in editor = nil }
    }
}
