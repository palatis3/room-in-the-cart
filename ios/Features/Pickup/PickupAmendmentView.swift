import SwiftUI
import CoreDomain

struct PickupAmendmentSection: View {
    @ObservedObject var model: PickupModel
    let shopID: UUID
    let placement: ReportedPlacement
    @EnvironmentObject private var access: WorkspaceAccess

    var body: some View {
        if access.unlocked, let journey = model.journey, journey.id == shopID,
           journey.basket?.placements.first == placement {
            if let base = PickupAmendmentBase(journey: journey, workspaceID: model.sourceWorkspaceID, actorID: access.localActorID) {
                Section {
                    NavigationLink {
                        PickupAmendmentEditor(model: model, base: base)
                    } label: {
                        ShopActionLabel(pTr("Record a retailer-confirmed change"), systemImage: "square.and.pencil")
                    }
                    .accessibilityLabel(pTr("Record a retailer-confirmed change"))
                    .accessibilityIdentifier("pickup.amendment.open")
                }
            }
        }
    }
}

struct PickupAmendmentHistory: View {
    let basket: BasketPlan
    let changesFocused: AccessibilityFocusState<Bool>.Binding
    @EnvironmentObject private var access: WorkspaceAccess

    var body: some View {
        if !basket.amendments.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    if basket.effectiveOrderLines?.isEmpty == true {
                        Text(pTr("All ordered items were cancelled.")).font(.headline)
                    }
                    Text(pTr("Recheck the amended checkout total with the retailer."))
                        .foregroundStyle(Theme.warning)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityFocused(changesFocused)
                .id(basket.id)
                ForEach(basket.effectiveOrderLines ?? []) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: line.name).font(.headline)
                        Text(pQuantity(line.quantity)).monospacedDigit()
                        Text(pickupOfferPriceText(line.expectedCost))
                            .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                HistoryHeading(pTr("Current confirmed order"), symbol: "basket")
            }
            ForEach(Array(basket.amendments.enumerated().reversed()), id: \.element.id) { index, event in
                Section {
                    Text(verbatim: event.retailerReference).font(.headline).textSelection(.enabled).privacySensitive()
                    LabeledContent(pTr("Reported by"), value: pickupReporterLabel(event.recordedByLocalActorID, localActorID: access.localActorID))
                    LabeledContent(pTr("Retailer confirmed at"), value: event.confirmedAt.formatted(date: .long, time: .shortened))
                    AmendmentChanges(before: index == 0 ? basket.reportedOrderLines ?? [] : basket.amendments[index - 1].lines,
                                     after: event.lines)
                } header: {
                    HistoryHeading(pTr("Retailer confirmation"), symbol: "doc.text")
                }
            }
        }
    }
}

private struct AmendmentChanges: View {
    let before: [BasketLine]
    let after: [BasketLine]

    var body: some View {
        ForEach(PickupAmendmentDelta.differences(from: before, to: after)) { change in
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: change.after?.name ?? change.before?.name ?? "").font(.headline)
                if let before = change.before {
                    Text(pTr("Previously ordered")).font(.subheadline).foregroundStyle(Theme.secondary)
                    Text(pQuantity(before.quantity))
                    Text(pickupOfferPriceText(before.expectedCost)).font(.subheadline)
                    Divider()
                }
                if let after = change.after {
                    Text(pTr("Confirmed by the retailer")).font(.subheadline.weight(.semibold))
                    Text(pQuantity(after.quantity)).font(.headline)
                    Text(pickupOfferPriceText(after.expectedCost)).font(.subheadline)
                } else {
                    Text(pTr("Removed from this order")).fontWeight(.medium).foregroundStyle(Theme.warning)
                }
            }
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .shopPaper().privacySensitive()
        }
    }
}

private struct AmendmentLineSelection: Identifiable {
    let id: UUID
    let line: BasketLine?

    init(_ line: BasketLine? = nil) {
        id = line?.id ?? UUID()
        self.line = line
    }
}

private struct PickupAmendmentEditor: View {
    @ObservedObject var model: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.dismiss) private var dismiss
    @State private var base: PickupAmendmentBase
    @State private var lines: [BasketLine]
    @State private var editing: AmendmentLineSelection?
    @State private var removals: [(index: Int, line: BasketLine)] = []
    @State private var reference = ""
    @State private var confirmedAt = Date()
    @State private var review: PickupAmendmentReview?
    @FocusState private var referenceFocused: Bool

    init(model: PickupModel, base: PickupAmendmentBase) {
        self.model = model
        _base = State(initialValue: base)
        _lines = State(initialValue: base.lines)
    }

    private var canAccess: Bool {
        access.unlocked && access.localActorID == base.actorID && model.sourceWorkspaceID == base.workspaceID &&
            model.selectedID == base.shopID && model.journey?.basket?.placements.first?.id == base.placementID
    }

    var body: some View {
        WorkingForm {
            if canAccess {
                if model.hasPendingSave {
                    if let review, model.hasPendingRetailerAmendment(review) {
                        Text(pTr("This retailer amendment is waiting to save.")).foregroundStyle(Theme.warning)
                    } else {
                        Text(pTr("Finish the earlier change in Pickup before recording this amendment."))
                            .foregroundStyle(Theme.warning)
                    }
                } else {
                    PickupSaveStatus(model: model)
                }
                if let review {
                    Section(pTr("Retailer confirmation")) {
                        Text(verbatim: review.event.retailerReference).font(.headline).privacySensitive()
                        LabeledContent(pTr("Retailer confirmed at"), value: review.event.confirmedAt.formatted())
                        AmendmentChanges(before: base.lines, after: review.event.lines)
                    }
                    Button(pTr(model.hasPendingSave ? "Retry this amendment" : "Confirm retailer amendment")) {
                        Task {
                            if await model.confirmRetailerAmendment(review, currentActor: {
                                access.unlocked ? access.localActorID : nil
                            }) { dismiss() }
                        }
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pickup.amendment.confirm")
                        .disabled(model.hasPendingSave && !model.hasPendingRetailerAmendment(review))
                    Button(pTr("Edit this review")) { self.review = nil }.frame(minHeight: 44).disabled(model.hasPendingSave)
                } else {
                    Section {
                        Text(pTr("Enter only changes the retailer confirmed. Record arrivals and payments separately."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        ForEach(lines) { line in
                            let title = String(format: pTr("Edit %@"), line.name)
                            let detail = pQuantity(line.quantity) + " · " + pickupOfferPriceText(line.expectedCost)
                            Button { referenceFocused = false; editing = AmendmentLineSelection(line) } label: {
                                ShopActionLabel(title, detail: detail, systemImage: "pencil")
                            }
                            .accessibilityLabel(title).accessibilityValue(detail)
                        }
                        if let removal = removals.last {
                            let title = shopFormat("Undo removal of %@", removal.line.name)
                            Button {
                                guard canAccess, let last = removals.popLast() else { return }
                                lines.insert(last.line, at: min(last.index, lines.count))
                            } label: {
                                ShopActionLabel(title, systemImage: "arrow.uturn.backward")
                            }
                            .accessibilityLabel(title)
                            .disabled(model.hasPendingSave)
                            .accessibilityIdentifier("pickup.amendment.undoRemoval")
                        }
                        Button { referenceFocused = false; editing = AmendmentLineSelection() } label: {
                            ShopActionLabel(pTr("Add a confirmed item"), systemImage: "plus")
                        }
                        .accessibilityLabel(pTr("Add a confirmed item"))
                    }
                    Section(pTr("Retailer confirmation")) {
                        WorkingField(pTr("Retailer reference or confirmation details"), onTitleTap: { referenceFocused = true }) {
                            TextField("", text: $reference)
                                .textFieldStyle(WorkingInputStyle()).autocorrectionDisabled()
                                .focused($referenceFocused).accessibilityIdentifier("pickup.amendment.reference")
                                .submitLabel(.done).onSubmit { referenceFocused = false }
                                .privacySensitive()
                        }
                        DatePicker(pTr("Retailer confirmed at"), selection: $confirmedAt, in: ...Date())
                    }
                    Button(pTr("Review confirmed changes")) {
                        referenceFocused = false
                        let event = ConfirmedAmendment(id: UUID(), placementID: base.placementID, previousAmendmentID: base.predecessor,
                            lines: lines, confirmedAt: confirmedAt, retailerReference: reference, recordedByLocalActorID: base.actorID)
                        review = PickupAmendmentReview(base: base, event: event)
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("pickup.amendment.preview")
                        .disabled(model.hasPendingSave || reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || base.lines == lines)
                }
            }
        }
        .navigationTitle(pTr("Amend placed order"))
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: referenceFocused, title: pTr("Done")) { referenceFocused = false }
        .disabled(model.saving)
        .sheet(item: $editing) { selection in
            if canAccess, let journey = model.journey {
                AmendmentLineEditor(selection: selection, currency: journey.currency) { updated in
                    guard canAccess else { return }
                    if let index = lines.firstIndex(where: { $0.id == selection.id }) {
                        if let updated { lines[index] = updated }
                        else { removals.append((index, lines.remove(at: index))) }
                    } else if let updated { lines.append(updated) }
                    editing = nil
                }
            }
        }
        .onChange(of: canAccess) { _, active in
            if !active { editing = nil; dismiss() }
        }
    }
}

private struct AmendmentLineEditor: View {
    let selection: AmendmentLineSelection
    let currency: Currency
    let save: (BasketLine?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var amount: String
    @State private var unit: UnitOfMeasure
    @State private var price = ""
    @State private var invalid = false
    @FocusState private var focused: Field?
    private enum Field { case name, amount, price }

    init(selection: AmendmentLineSelection, currency: Currency, save: @escaping (BasketLine?) -> Void) {
        self.selection = selection
        self.currency = currency
        self.save = save
        _name = State(initialValue: selection.line?.name ?? "")
        _amount = State(initialValue: selection.line?.quantity.amount.description ?? "")
        _unit = State(initialValue: selection.line?.quantity.unit ?? .count)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if selection.line == nil {
                    WorkingField(pTr("Item name"), onTitleTap: { focused = .name }) {
                        TextField("", text: $name)
                            .textFieldStyle(WorkingInputStyle())
                            .focused($focused, equals: .name)
                            .submitLabel(.next).onSubmit { focused = .amount }
                    }
                } else if let line = selection.line {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: name).marketJournalTitle(.title2)
                        Text(pQuantity(line.quantity)).monospacedDigit()
                        Text(pickupOfferPriceText(line.expectedCost))
                            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                WorkingField(pTr("Confirmed ordered amount"), onTitleTap: { focused = .amount }) {
                    TextField("", text: $amount)
                        .textFieldStyle(WorkingInputStyle())
                        .focused($focused, equals: .amount).accessibilityIdentifier("pickup.amendment.amount")
                }
                Picker(pTr("Unit"), selection: $unit) {
                    ForEach(UnitOfMeasure.allCases.filter { selection.line?.quantity.unit.dimension == nil ||
                        $0.dimension == selection.line?.quantity.unit.dimension }, id: \.self) { Text(pTr($0.rawValue)).tag($0) }
                }
                WorkingField(String(format: pTr("Confirmed line total (%@), if provided"), currency.rawValue),
                             onTitleTap: { focused = .price }) {
                    TextField("", text: $price)
                        .textFieldStyle(WorkingInputStyle())
                        .keyboardType(.decimalPad).focused($focused, equals: .price)
                }
                if selection.line != nil {
                    Text(shopText("If you change the quantity or unit, leave the price blank only when the new total is unknown."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                if invalid {
                    Text(pTr("Enter an item, a positive exact amount and a valid line total if provided."))
                        .foregroundStyle(Theme.error)
                }
                Button(pTr("Keep line for review")) { keepLine() }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("pickup.amendment.keepLine")
                if selection.line != nil {
                    Button(pTr("Remove from the amended order"), role: .destructive) { save(nil) }
                }
            }
            .navigationTitle(pTr("Confirmed order line"))
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pTr("Cancel")) { dismiss() } } }
            .keyboardDoneAction(visible: focused != nil, title: pTr("Done")) { focused = nil }
        }
    }

    private func keepLine() {
        do {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let entered = try LedgerEntry.quantity(amount, unit), entered.amount > .zero else {
                invalid = true
                return
            }
            let old = selection.line
            let sameAmount = old?.quantity.amount == entered.amount && old?.quantity.unit == unit
            let quantity = sameAmount ? old?.quantity ?? entered : entered
            let cost: CostEvidence
            if let money = try ComparisonModel.money(price, currency: currency) {
                cost = .exact(money)
            } else if sameAmount, let old {
                cost = old.expectedCost
            } else {
                cost = .unknown(reason: pTr("Retailer line total not confirmed"))
            }
            save(BasketLine(id: selection.id, name: old?.name ?? trimmed, quantity: quantity, expectedCost: cost,
                            itemExclusions: old?.itemExclusions ?? [], packages: sameAmount ? old?.packages ?? [] : []))
        } catch { invalid = true }
    }
}
