import CoreDomain
import SwiftUI

func tripReminderText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "TripReminders")
}

private func tripReminderFormat(_ key: String, _ value: String) -> String {
    String(format: tripReminderText(key), locale: .current, value)
}

struct TripRequestSummary: View {
    let shop: ShoppingLedger
    let line: ShoppingLine

    var body: some View {
        if shop.mainTripReasonID == line.id {
            Label(tripReminderText("Main reason for this trip"), systemImage: "flag")
                .font(.subheadline).accessibilityIdentifier("tripReason.marker")
        }
    }
}

struct TripItemSettingsLink: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    @State private var showing = false

    var body: some View {
        if !line.isTrashed && !line.isHandled && (!line.isChecked || line.emptyJug != nil || shop.mainTripReasonID == line.id) {
            Button {
                showing = true
            } label: {
                Label(tripReminderText("Trip reminders"), systemImage: "checklist")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("tripReminders.edit")
            .sheet(isPresented: $showing) {
                PrivateShoppingSheet(model: model) {
                    TripReminderEditor(model: model, shopID: shop.id, lineID: line.id)
                }
            }
        }
    }
}

private struct TripReminderEditor: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WorkingForm {
            if let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }) {
                let marked = shop.mainTripReasonID == line.id
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: line.name).marketJournalTitle(.title2).accessibilityAddTraits(.isHeader)
                    Text(verbatim: shop.title).font(.subheadline).foregroundStyle(Theme.secondary)
                }
                if marked || !line.isChecked {
                    Section(tripReminderText("Main reason for this trip")) {
                        if let other = shop.lines.first(where: { $0.id == shop.mainTripReasonID && $0.id != lineID && !$0.isTrashed }) {
                            Text(tripReminderFormat("Current main reason: %@", other.name))
                        }
                        Button(marked ? tripReminderText("Remove main reason") : tripReminderFormat("Make %@ the main reason", line.name)) {
                            Task {
                                await model.editShop(key: "trip-reason-\(lineID)", shopID: shopID,
                                    authorize: { authorize() && model.shop?.id == shopID }) { current in
                                    try current.setMainTripReason(marked ? nil : lineID, replacing: shop.mainTripReasonID, expectedRevision: shop.revisionID)
                                }
                            }
                        }.accessibilityIdentifier("tripReminders.mainReason")
                        .disabled(model.saving || model.hasPendingSave)
                    }
                }
                Section(tripReminderText("Before leaving home")) {
                    Button(line.emptyJug == nil ? tripReminderText("Remind me to bring the empty jug") : tripReminderText("Remove empty jug reminder")) {
                        Task {
                            await model.editShop(key: "trip-jug-setup-\(lineID)", shopID: shopID,
                                authorize: { authorize() && model.shop?.id == shopID }) { current in
                                try current.setEmptyJug(line.emptyJug == nil ? .toPack : nil, replacing: line.emptyJug, for: lineID, expectedRevision: shop.revisionID)
                            }
                        }
                    }.accessibilityIdentifier("tripReminders.emptyJug")
                    .disabled(model.saving || model.hasPendingSave)
                }
            }
            if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model) }
        }
        .navigationTitle(tripReminderText("Trip reminders"))
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() }.accessibilityIdentifier("tripReminders.closeEditor") } }
    }
}

struct TripDepartureSection: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    @Environment(\.shoppingListAuthorization) private var authorize

    var body: some View {
        let lines = shop.departureReminderLines
        if !lines.isEmpty {
            Section(tripReminderText("Before leaving home")) {
                ForEach(lines) { line in
                    let packed = line.emptyJug == .packed
                    Button {
                        Task {
                            await model.editShop(key: "trip-pack-\(line.id)", shopID: shop.id,
                                authorize: { authorize() && model.shop?.id == shop.id }) { current in
                                try current.setEmptyJug(packed ? .toPack : .packed, replacing: line.emptyJug, for: line.id, expectedRevision: shop.revisionID)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(tripReminderFormat("Empty jug for %@", line.name), systemImage: packed ? "checkmark.square" : "square")
                            Text(packed ? tripReminderText("Packed · Undo") : tripReminderText("Mark packed"))
                                .font(.subheadline)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("tripReminders.pack-\(line.id)")
                }
            }
        }
    }
}

/// The private list can reach this checklist before the shopper enters in-store mode.
struct TripDepartureLink: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    @State private var showing = false

    var body: some View {
        if !shop.departureReminderLines.isEmpty {
            Button { showing = true } label: {
                Label(tripReminderText("Before leaving home"), systemImage: "door.left.hand.open")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("tripReminders.departure")
            .sheet(isPresented: $showing) {
                PrivateShoppingSheet(model: model) {
                    WorkingForm {
                        if let current = model.shop, current.id == shop.id {
                            TripDepartureSection(model: model, shop: current)
                        }
                        if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model) }
                    }
                    .navigationTitle(tripReminderText("Bring from home"))
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { showing = false }.accessibilityIdentifier("tripReminders.closeDeparture") } }
                }
            }
        }
    }
}

struct TripFinishButton: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let inspect: (UUID) -> Void
    let finish: () -> Void
    @Environment(\.shoppingListAuthorization) private var authorize
    @State private var review: ShoppingLedger?
    private struct DinnerReview: Identifiable {
        let id: UUID
        let workspace: UUID
    }
    @State private var dinnerReview: DinnerReview?
    @State private var inspectAfterDismiss: (line: UUID, workspace: UUID)?
    init(model: LedgerModel, shopID: UUID, inspect: @escaping (UUID) -> Void, finish: @escaping () -> Void) {
        self.model = model
        self.shopID = shopID
        self.inspect = inspect
        self.finish = finish
    }

    private func dinnerRows(_ shop: ShoppingLedger) -> [(dinner: AisleDinner, rows: [ShoppingLine])] {
        let excluded = dinnerPantry.status(in: shop, ledger: model).covered.union(shop.handCheckedOnlyLineIDs)
        return AisleDinner.choices(in: shop).compactMap { dinner in
            let lines = dinner.stillOnList(in: shop, excluding: excluded)
            return lines.isEmpty ? nil : (dinner, lines)
        }
    }


    var body: some View {
        Button(ledgerText("Done")) {
            // A pending save can be retried from the list. Closing this presentation
            // must also remain available while that save is unresolved.
            guard !model.saving, !model.hasPendingSave, model.error == nil,
                  let shop = model.shop, shop.id == shopID, authorize()
            else { finish(); return }
            if let workspace = model.sourceWorkspaceID, !dinnerRows(shop).isEmpty {
                dinnerReview = DinnerReview(id: shop.revisionID, workspace: workspace)
            } else if shop.outstandingMainTripReason != nil { review = shop }
            else if shop.mainTripReasonID != nil { finishReviewed(shop) }
            else { finish() }
        }
        .accessibilityIdentifier("tripReminders.finish")
        .sheet(item: $dinnerReview, onDismiss: {
            defer { inspectAfterDismiss = nil }
            if let target = inspectAfterDismiss, authorize(), model.sourceWorkspaceID == target.workspace,
               let shop = model.shop, shop.id == shopID, shop.lines.contains(where: { $0.id == target.line && !$0.isTrashed && !$0.isHandled }) { inspect(target.line) }
        }) { target in
            NavigationStack {
                Group {
                    if authorize(), model.sourceWorkspaceID == target.workspace, let shop = model.shop,
                       shop.id == shopID, shop.revisionID == target.id {
                        JournalList {
                            Section {
                                Text(verbatim: shop.currentStop.name.isEmpty ? shop.title : shop.currentStop.name)
                                    .font(.headline)
                                Text(tripReminderText("These dinner groceries are still on your list."))
                            }
                            if let reason = shop.outstandingMainTripReason {
                                Section(tripReminderText("Main reason for this trip")) { reviewButton(reason) }
                            }
                            ForEach(dinnerRows(shop), id: \.dinner.id) { entry in
                                Section(entry.dinner.title) { ForEach(entry.rows) { reviewButton($0) } }
                            }
                            Button(tripReminderText("Keep on list and finish")) {
                                guard authorize(), model.sourceWorkspaceID == target.workspace,
                                      model.shop?.revisionID == target.id else { return }
                                dinnerReview = nil
                                if shop.mainTripReasonID != nil { finishReviewed(shop) }
                                else { finish() }
                            }
                            .accessibilityIdentifier("tripReminders.finishWithDinner")
                        }.navigationTitle(tripReminderText("Before you leave"))
                    } else {
                        Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
                    }
                }.toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(tripReminderText("Keep shopping")) { dinnerReview = nil }
                    }
                }
            }
        }
        .alert(tripReminderText("Main reason for this trip"), isPresented: Binding(
            get: { review != nil }, set: { if !$0 { review = nil } }), presenting: review) { shop in
                if let line = shop.outstandingMainTripReason {
                    Button(tripReminderText("Review item")) {
                        guard authorize(), model.shop?.id == shopID, model.shop?.revisionID == shop.revisionID, model.shop?.mainTripReasonID == line.id else { return }
                        inspect(line.id)
                    }
                    Button(tripReminderText("Keep on list and finish")) { finishReviewed(shop) }
                    Button(tripReminderText("Keep shopping"), role: .cancel) {}
                }
            } message: { shop in
                if let line = shop.outstandingMainTripReason { Text(tripReminderFormat("%@ is still on your list.", line.name)) }
            }
    }

    private func reviewButton(_ line: ShoppingLine) -> some View {
        Button {
            guard authorize(), let target = dinnerReview, model.sourceWorkspaceID == target.workspace,
                  model.shop?.id == shopID, model.shop?.revisionID == target.id else { return }
            inspectAfterDismiss = (line.id, target.workspace)
            dinnerReview = nil
        } label: {
            Label(line.name, systemImage: "list.bullet")
                .frame(minHeight: 44)
        }
    }

    private func finishReviewed(_ shop: ShoppingLedger) {
        Task {
            let saved = await model.editShop(key: "finish-trip-reason-\(shopID)", shopID: shopID,
                authorize: { authorize() && model.shop?.id == shopID }) { current in
                try current.setMainTripReason(nil, replacing: shop.mainTripReasonID, expectedRevision: shop.revisionID)
            }
            if saved && authorize() && model.shop?.id == shopID { finish() }
        }
    }
}
