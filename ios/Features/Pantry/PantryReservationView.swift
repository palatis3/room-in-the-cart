import CoreDomain
import SwiftUI

struct PantryReservationSummary: View {
    let edit: InventoryReservationEdit
    let claim: InventoryReservation?
    @Environment(\.locale) private var locale
    var body: some View {
        switch edit {
        case let .reserve(_, purpose, amount, day):
            Text(purpose).font(.headline)
            LabeledContent(pantryText("Set aside"), value: pantryQuantity(amount))
            if let day { LabeledContent(pantryText("For date"), value: DinnerWeekDate.label(day, locale: locale)) }
        case let .release(id, _, amount):
            Text(claim?.name ?? pantryFormat("Reservation %@", String(id.uuidString.suffix(8)))).font(.headline)
            if let amount { LabeledContent(pantryText("Release amount"), value: pantryQuantity(amount)) }
            else { Text(pantryText("Release this entire reservation")) }
        }
    }
}

struct PantryReservationSection: View {
    @ObservedObject var model: PantryModel
    let lot: InventoryLot
    let availabilityNeedsReview: Bool
    let amountFocus: FocusState<Bool>.Binding
    @Environment(\.locale) private var locale
    @State private var draft: Draft?
    @State private var purpose = ""
    @State private var amount = ""
    @State private var date = Date()
    @State private var includeDate = false
    @State private var releaseAll = false

    private struct Draft {
        let basis: PantryReviewedFood
        let claim: InventoryReservation?
    }

    var body: some View {
        Section {
            if let snapshot = model.snapshot {
                let rows = snapshot.availability.reservations(for: lot, among: snapshot.reservations)
                ForEach(rows) { row in
                    let claim = row.reservation
                    if !availabilityNeedsReview || claim.lotID == lot.id {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: claim.name).font(Theme.editorialFont(.title3))
                            LabeledContent(pantryText("Reserved need"), value: pantryQuantity(row.coverage.requested))
                            if let dinner = claim.cookedDinner {
                                LabeledContent(cookCompletionText("Dinner day"), value: dinnerDay(dinner.day))
                            } else if let day = claim.personal?.day {
                                LabeledContent(pantryText("For date"), value: DinnerWeekDate.label(day, locale: locale))
                            }
                            if !availabilityNeedsReview {
                                if let edge = row.allocation {
                                    let portion = Quantity(amount: edge.amount, unit: edge.unit, originalLiteral: edge.amount.description)
                                    coverageAmount("Confirmed from this batch", portion, identifier: "pantry.claimBacking.\(claim.id.uuidString)")
                                } else if claim.lotID == nil {
                                    Text(pantryText("This food still needs a confirmed batch."))
                                }
                                if let shortage = row.coverage.shortfall, shortage.amount > .zero {
                                    coverageAmount("Still needed across batches", shortage, identifier: "pantry.claimShortfall.\(claim.id.uuidString)")
                                        .foregroundStyle(Theme.warning)
                                }
                            }
                            if availabilityNeedsReview || row.coverage.unresolved {
                                Label(pantryText("This reservation needs review. Its promise is not released."), systemImage: "exclamationmark.circle")
                                    .font(.subheadline).foregroundStyle(Theme.warning)
                            }
                            if draft == nil && claim.personal != nil && claim.state == .active {
                                Button { begin(claim: claim) } label: {
                                    JournalActionLabel(pantryText("Release food from this reservation"), systemImage: "minus.circle")
                                }
                                .buttonStyle(.plain)
                                .disabled(!model.canEdit)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                let free = availabilityNeedsReview ? nil : snapshot.availability.lots.first { $0.id == lot.id }?.free
                if let draft {
                    reservationFields(draft, free: free)
                } else {
                    Button { begin(claim: nil) } label: {
                        PantryRouteLabel(pantryText("Reserve food"), detail: free.map {
                            pantryFormat("Available to reserve · %@", pantryBatchQuantity($0))
                        } ?? (availabilityNeedsReview ? nil : pantryText("Recount to check")), systemImage: "bookmark")
                    }
                    .accessibilityIdentifier("pantry.reserve")
                    .disabled(!model.canEdit || free.map { $0.amount > .zero } != true)
                }
            }
        } header: {
            Text(pantryText("Reservations for this batch")).marketJournalTitle(.title3)
        }
        .onChange(of: model.savedLotID) { _, id in if id == lot.id { draft = nil } }
        .onChange(of: model.snapshot?.state.revision) { _, _ in draft = nil }
    }

    @ViewBuilder private func reservationFields(_ draft: Draft, free: Quantity?) -> some View {
        let fullRelease = draft.claim != nil && releaseAll
        let unit = draft.claim?.amount?.unit ?? lot.unit
        let parsed = try? DinnerEntry.quantity(amount, unit: unit)
        let validAmount = fullRelease || (amount.utf8.count <= 64 && parsed.map {
            guard $0.amount > .zero else { return false }
            if let claim = draft.claim { return $0.amount < (claim.amount?.amount ?? .zero) }
            return $0.amount <= (free?.amount ?? .zero)
        } == true)
        let name = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        if let claim = draft.claim {
            Text(verbatim: claim.name).font(.headline)
            LabeledContent(pantryText("Reserved"), value: pantryBatchQuantity(claim.amount))
            Picker(pantryText("Release from reservation"), selection: $releaseAll) {
                Text(pantryText("Release part")).tag(false)
                Text(pantryText("Release the entire reservation")).tag(true)
            }
            .pickerStyle(.inline)
        } else {
            LabeledContent(pantryText("Available for other meals"), value: pantryBatchQuantity(free))
            WorkingField(pantryText("Reservation purpose")) {
                TextField("", text: $purpose, prompt: Text(pantryText("Lunch")))
                    .textFieldStyle(WorkingInputStyle())
                    .submitLabel(.done)
            }
            if name.isEmpty {
                Button(pantryText("Tomorrow’s lunch")) {
                    if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
                        date = tomorrow
                        includeDate = true
                        purpose = pantryText("Lunch")
                    }
                }.frame(minHeight: 44)
            } else if name.utf8.count > 512 {
                Text(pantryText("Shorten the reservation purpose to continue."))
                    .font(.subheadline).foregroundStyle(Theme.error)
            }
            Toggle(pantryText("Set a date"), isOn: $includeDate)
            if includeDate { DatePicker(pantryText("For date"), selection: $date, displayedComponents: .date) }
        }
        if !fullRelease {
            WorkingField(pantryFormat("Amount in %@", pantryUnit(unit))) {
                TextField("", text: $amount, prompt: Text(pantryText("For example, 1/2")))
                    .textFieldStyle(WorkingInputStyle())
                    .keyboardType(.numbersAndPunctuation)
                    .focused(amountFocus)
                    .accessibilityIdentifier("pantry.reservationAmount")
            }
            if !amount.isEmpty && !validAmount {
                Text(pantryText(draft.claim == nil
                    ? "Enter an amount available in this batch after existing reservations."
                    : "Enter less than the reserved amount, or choose to release the entire reservation."))
                    .font(.subheadline).foregroundStyle(Theme.error)
            }
        }
        Button(pantryText("Review reservation")) {
            amountFocus.wrappedValue = false
            Task {
                let action: PantryModel.ReservationAction
                if let claim = draft.claim { action = .release(claim, amount: fullRelease ? nil : amount) }
                else {
                    let day = includeDate ? try? MealDay(date: date, timeZoneIdentifier: TimeZone.current.identifier) : nil
                    guard !includeDate || day != nil else { return }
                    action = .reserve(purpose: purpose, amount: amount, day: day)
                }
                await model.prepareReservation(action, lotID: lot.id, basis: draft.basis)
            }
        }
        .buttonStyle(PrimaryAction())
        .disabled(!model.canEdit || !validAmount || (draft.claim == nil && (name.isEmpty || name.utf8.count > 512)))
        Button(pantryText("Cancel")) { self.draft = nil }.frame(maxWidth: .infinity, minHeight: 44)
    }

    private func coverageAmount(_ text: String, _ amount: Quantity, identifier: String) -> some View {
        LabeledContent(pantryText(text), value: pantryQuantity(amount))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(pantryText(text))
            .accessibilityValue(pantryQuantity(amount))
            .accessibilityIdentifier(identifier)
    }

    private func begin(claim: InventoryReservation?) {
        guard let snapshot = model.snapshot else { return }
        draft = Draft(basis: PantryReviewedFood(id: lot.foodID, name: lot.name, inventoryWorkspaceID: snapshot.state.workspaceID,
                                                inventoryRevision: snapshot.state.revision), claim: claim)
        amount = ""
        purpose = ""
        date = Date()
        includeDate = false
        releaseAll = false
    }
}
