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
            Label(tripReminderText("Main reason for this trip"), systemImage: "flag.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                .accessibilityIdentifier("tripReason.marker")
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
                ShopActionLabel(tripReminderText("Trip reminders"), systemImage: "checklist")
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
            if authorize(), let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }) {
                let marked = shop.mainTripReasonID == line.id
                Section {
                    HistoryPanel(line.name, detail: shop.title, pose: .book, tint: DinnerTint.sage)
                } footer: {
                    Text(shopText("These reminders appear in Shop. No alerts are scheduled."))
                }
                if marked || !line.isChecked {
                    Section {
                        if let other = shop.lines.first(where: { $0.id == shop.mainTripReasonID && $0.id != lineID && !$0.isTrashed }) {
                            Text(tripReminderFormat("Current main reason: %@", other.name))
                        }
                        Text(shopText("Tap Done in the store to review this item if you still need it. Finishing clears the flag."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        let title = marked ? tripReminderText("Remove main reason") : tripReminderFormat("Make %@ the main reason", line.name)
                        Button {
                            Task {
                                await model.editShop(key: "trip-reason-\(lineID)", shopID: shopID,
                                    authorize: { authorize() && model.shop?.id == shopID }) { current in
                                    try current.setMainTripReason(marked ? nil : lineID, replacing: shop.mainTripReasonID, expectedRevision: shop.revisionID)
                                }
                            }
                        } label: {
                            ShopActionLabel(title, systemImage: marked ? "flag.slash" : "flag")
                        }.accessibilityLabel(title).accessibilityIdentifier("tripReminders.mainReason")
                        .disabled(model.saving || model.hasPendingSave)
                    } header: {
                        HistoryHeading(tripReminderText("Main reason for this trip"), symbol: marked ? "flag.fill" : "flag")
                    }
                }
                Section {
                    let title = line.emptyJug == nil ? tripReminderText("Remind me to bring the empty jug") : tripReminderText("Remove empty jug reminder")
                    Button {
                        Task {
                            await model.editShop(key: "trip-jug-setup-\(lineID)", shopID: shopID,
                                authorize: { authorize() && model.shop?.id == shopID }) { current in
                                try current.setEmptyJug(line.emptyJug == nil ? .toPack : nil, replacing: line.emptyJug, for: lineID, expectedRevision: shop.revisionID)
                            }
                        }
                    } label: {
                        ShopActionLabel(title, systemImage: line.emptyJug == nil ? "plus.circle" : "minus.circle")
                    }.accessibilityLabel(title).accessibilityIdentifier("tripReminders.emptyJug")
                    .disabled(model.saving || model.hasPendingSave)
                } header: {
                    HistoryHeading(tripReminderText("Before leaving home"), symbol: "door.left.hand.open")
                } footer: {
                    Text(shopText("Packing a jug leaves the grocery on your list."))
                }
            } else {
                Text(shopText("The list changed. Return to Shop to review it again."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model) }
        }
        .navigationTitle(tripReminderText("Trip reminders")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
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
            Section {
                ForEach(lines) { line in
                    let packed = line.emptyJug == .packed
                    let title = tripReminderFormat("Empty jug for %@", line.name)
                    let action = packed ? tripReminderText("Packed · Undo") : tripReminderText("Mark packed")
                    Button {
                        Task {
                            await model.editShop(key: "trip-pack-\(line.id)", shopID: shop.id,
                                authorize: { authorize() && model.shop?.id == shop.id }) { current in
                                try current.setEmptyJug(packed ? .toPack : .packed, replacing: line.emptyJug, for: line.id, expectedRevision: shop.revisionID)
                            }
                        }
                    } label: {
                        ShopActionLabel(title, detail: action, systemImage: packed ? "checkmark.square.fill" : "square")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.saving || model.hasPendingSave)
                    .accessibilityLabel([title, action].joined(separator: ", "))
                    .accessibilityIdentifier("tripReminders.pack-\(line.id)")
                }
            } header: {
                HistoryHeading(tripReminderText("Before leaving home"), symbol: "door.left.hand.open")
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
        let lines = shop.departureReminderLines
        if !lines.isEmpty {
            Button { showing = true } label: {
                let packed = lines.filter { $0.emptyJug == .packed }.count
                ShopActionLabel(tripReminderText("Before leaving home"),
                                detail: shopFormat("Packed · %lld of %lld", Int64(packed), Int64(lines.count)),
                                systemImage: "door.left.hand.open")
            }
            .accessibilityIdentifier("tripReminders.departure")
            .sheet(isPresented: $showing) {
                PrivateShoppingSheet(model: model) {
                    WorkingForm {
                        if let current = model.shop, current.id == shop.id {
                            let reminders = current.departureReminderLines
                            let packed = reminders.filter { $0.emptyJug == .packed }.count
                            Section {
                                HistoryPanel(current.title,
                                             detail: shopFormat("Packed · %lld of %lld", Int64(packed), Int64(reminders.count)),
                                             pose: .basket, tint: DinnerTint.sage)
                            } footer: {
                                Text(shopText("Packing a jug leaves the grocery on your list."))
                            }
                            TripDepartureSection(model: model, shop: current)
                        } else {
                            Text(shopText("The list changed. Return to Shop to review it again."))
                        }
                        if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model) }
                    }
                    .privacySensitive()
                    .navigationTitle(tripReminderText("Bring from home")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { showing = false }.accessibilityIdentifier("tripReminders.closeDeparture") } }
                }
            }
        }
    }
}

extension ShoppingDinnerPantry.Status {
    /// The exit sheet is another route into picking. It must agree with the aisle.
    func dinnerRowsBeforeLeaving(in shop: ShoppingLedger) -> [(dinner: AisleDinner, rows: [ShoppingLine])] {
        let excluded = excludedFromBuying.union(shop.handCheckedOnlyLineIDs)
        return AisleDinner.choices(in: shop).compactMap { dinner in
            let lines = dinner.stillOnList(in: shop, excluding: excluded)
            return lines.isEmpty ? nil : (dinner, lines)
        }
    }

    func mainReasonBeforeLeaving(in shop: ShoppingLedger) -> ShoppingLine? {
        guard let line = shop.outstandingMainTripReason, !excludedFromBuying.contains(line.id) else { return nil }
        return line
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

    private func status(_ shop: ShoppingLedger) -> ShoppingDinnerPantry.Status {
        dinnerPantry.status(in: shop, ledger: model)
    }

    private func mayClearReason(_ shop: ShoppingLedger) -> Bool {
        guard let id = shop.mainTripReasonID else { return false }
        // A pending review has not resolved the original reason to shop.
        return !status(shop).pendingIDs.contains(id)
    }

    var body: some View {
        Button(ledgerText("Done")) {
            // A pending save can be retried from the list. Closing this presentation
            // must also remain available while that save is unresolved.
            guard !model.saving, !model.hasPendingSave, model.error == nil,
                  let shop = model.shop, shop.id == shopID, authorize()
            else { finish(); return }
            if let workspace = model.sourceWorkspaceID, !status(shop).dinnerRowsBeforeLeaving(in: shop).isEmpty {
                dinnerReview = DinnerReview(id: shop.revisionID, workspace: workspace)
            } else if status(shop).mainReasonBeforeLeaving(in: shop) != nil { review = shop }
            else if mayClearReason(shop) { finishReviewed(shop) }
            else { finish() }
        }
        .accessibilityIdentifier("tripReminders.finish")
        .sheet(item: $dinnerReview, onDismiss: {
            defer { inspectAfterDismiss = nil }
            if let target = inspectAfterDismiss, authorize(), model.sourceWorkspaceID == target.workspace,
               let shop = model.shop, shop.id == shopID,
               !status(shop).excludedFromBuying.contains(target.line),
               shop.lines.contains(where: { $0.id == target.line && !$0.isTrashed && !$0.isHandled && !$0.isChecked }) {
                inspect(target.line)
            }
        }) { target in
            NavigationStack {
                Group {
                    if authorize(), model.sourceWorkspaceID == target.workspace, let shop = model.shop,
                       shop.id == shopID, shop.revisionID == target.id {
                        JournalList {
                            Section {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: shop.title).marketJournalTitle(.title2)
                                    if !shop.currentStop.name.isEmpty {
                                        Text(shopFormat("Current stop · %@", shop.currentStop.name)).font(.subheadline)
                                    }
                                    Text(tripReminderText("These dinner groceries are still on your list."))
                                        .font(.subheadline).foregroundStyle(Theme.secondary)
                                }
                            }
                            if let reason = status(shop).mainReasonBeforeLeaving(in: shop) {
                                Section { reviewButton(reason, shop: shop) } header: {
                                    HistoryHeading(tripReminderText("Main reason for this trip"), symbol: "flag.fill")
                                }
                            }
                            ForEach(status(shop).dinnerRowsBeforeLeaving(in: shop), id: \.dinner.id) { entry in
                                Section {
                                    ForEach(entry.rows) { reviewButton($0, shop: shop) }
                                } header: {
                                    HistoryHeading(entry.dinner.title, symbol: "fork.knife")
                                }
                            }
                            if mayClearReason(shop) {
                                Text(shopText("Finishing clears the main reason for this trip."))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                            Button(tripReminderText("Keep on list and finish")) {
                                guard authorize(), model.sourceWorkspaceID == target.workspace,
                                      model.shop?.id == shopID, model.shop?.revisionID == target.id else { return }
                                dinnerReview = nil
                                if mayClearReason(shop) { finishReviewed(shop) }
                                else { finish() }
                            }
                            .buttonStyle(PrimaryAction())
                            .accessibilityIdentifier("tripReminders.finishWithDinner")
                        }.privacySensitive().navigationTitle(tripReminderText("Before you leave"))
                    } else {
                        Text(shopText("The list changed. Return to Shop to review it again."))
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
                if let line = status(shop).mainReasonBeforeLeaving(in: shop) {
                    Button(tripReminderText("Review item")) {
                        guard authorize(), let current = model.shop, current.id == shopID, current.revisionID == shop.revisionID,
                              status(current).mainReasonBeforeLeaving(in: current)?.id == line.id else { return }
                        inspect(line.id)
                    }
                    Button(tripReminderText("Keep on list and finish")) { finishReviewed(shop) }
                    Button(tripReminderText("Keep shopping"), role: .cancel) {}
                }
            } message: { shop in
                if let line = status(shop).mainReasonBeforeLeaving(in: shop) { Text(tripReminderFormat("%@ is still on your list.", line.name)) }
            }
    }

    private func reviewButton(_ line: ShoppingLine, shop: ShoppingLedger) -> some View {
        Button {
            guard authorize(), let target = dinnerReview, model.sourceWorkspaceID == target.workspace,
                  model.shop?.id == shopID, model.shop?.revisionID == target.id,
                  !status(shop).excludedFromBuying.contains(line.id) else { return }
            inspectAfterDismiss = (line.id, target.workspace)
            dinnerReview = nil
        } label: {
            let amount = line.hasPartialTripPick ? shop.pricedPickQuantity(line) : shop.shoppingRowQuantity(for: line)
            ShopActionLabel(line.name, detail: amount, systemImage: "info.circle")
        }
        .accessibilityHint(tripReminderText("Review item"))
    }

    private func finishReviewed(_ shop: ShoppingLedger) {
        Task {
            let saved = await model.editShop(key: "finish-trip-reason-\(shopID)", shopID: shopID,
                authorize: { authorize() && model.shop?.id == shopID }) { current in
                guard mayClearReason(current) else { throw LedgerError.stalePreview }
                try current.setMainTripReason(nil, replacing: shop.mainTripReasonID, expectedRevision: shop.revisionID)
            }
            if saved && authorize() && model.shop?.id == shopID { finish() }
        }
    }
}
