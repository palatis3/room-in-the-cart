import CoreDomain
import SwiftUI

struct PantryMinimumsView: View {
    @ObservedObject var model: PantryModel
    let scope: PantryDigestScope
    @Environment(\.pantryDigestAccess) private var currentAccess
    @EnvironmentObject private var pickup: PickupModel
    @ObservedObject private var store = PantryDigestStore.shared
    // A change in another scene must never become the baseline of an open edit.
    private struct Selection {
        let foodID: UUID
        let original: PantryStapleMinimum?
    }
    @State private var selection: Selection?
    @State private var amount = ""
    @State private var unit = UnitOfMeasure.count
    @State private var afterHolds = true
    @State private var error = false
    @State private var choosingUnit = false
    @State private var saving = false
    @FocusState private var editingAmount: Bool

    private var access: PantryDigestAccess? {
        guard let currentAccess, currentAccess.scope == scope, currentAccess.authorized(),
              model.snapshot?.state.workspaceID == scope.origin else { return nil }
        return currentAccess
    }
    private var products: [InventoryLot] {
        var seen = Set<UUID>()
        return (model.snapshot?.lots ?? []).sorted {
            ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString)
        }.filter { seen.insert($0.foodID).inserted }
    }
    private var quantity: Quantity? { try? DinnerEntry.quantity(amount, unit: unit) }

    private func unresolvedProducts(in snapshot: PantryRepository.Snapshot) -> Set<UUID> {
        guard let context = try? pickup.pantryReviewContext(), context.snapshot.state == snapshot.state,
              let live = try? PantryLiveStockProjection.buildGlobal(snapshot: snapshot, mapping: context.mapping, at: context.asOf) else {
            return Set(snapshot.lots.map(\.foodID))
        }
        return Set(live.lots.compactMap { lot in
            lot.issues.contains(where: {
                switch $0 { case .receiptNotCurrent, .receiptEvidenceUnresolved, .receiptIneligible: true; default: false }
            }) ? lot.current.foodID : nil
        })
    }

    var body: some View {
        WorkingForm {
            if let access, let snapshot = model.snapshot, let doc = try? store.document(scope) {
                let foods = products
                if foods.isEmpty {
                    Text(pantryText("Add food to My Pantry before setting a minimum."))
                        .fixedSize(horizontal: false, vertical: true).pantryPaper()
                } else {
                    minimumEntry(foods, snapshot: snapshot, doc: doc, access: access)
                }
                let unresolved = unresolvedProducts(in: snapshot)
                let placed = PantryPlacedProductLinks(journeys: pickup.journeys)
                ForEach(doc.minimums ?? []) { target in
                    if let lot = foods.first(where: { $0.foodID == target.foodID }) {
                        let link = target.productLink(in: scope)
                        let linked = placed.byProduct[link] ?? []
                        let uncertain = placed.uncertain.contains(link) || !unresolved.isDisjoint(with: linked.union([target.foodID]))
                        let missing = uncertain ? nil : try? target.shortfall(lots: snapshot.lots, projection: snapshot.availability, linkedLineIDs: linked)
                        let incoming = placed.uncertain.contains(link) ? nil : try? target.incoming(pickup.journeys, linkedLineIDs: linked)
                        let shopping = target.proposal(shortfall: missing, incoming: incoming)
                        Section {
                            LabeledContent(pantryText(target.afterHolds ? "Minimum available after holds" : "Minimum total on hand"),
                                           value: pantryBatchQuantity(target.target))
                                .monospacedDigit()
                            LabeledContent(pantryText("Confirmed incoming from linked orders"), value: pantryBatchQuantity(incoming))
                                .monospacedDigit()
                            if pickup.journeys.contains(where: { $0.closedAt == nil && $0.pickup != nil }) {
                                Text(pantryText("Check older or unlinked orders separately.")).font(.footnote)
                            }
                            if let shopping {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(pantryText("Amount to review for shopping")).font(.subheadline)
                                    Text(pantryBatchQuantity(shopping)).font(.title2.weight(.semibold)).monospacedDigit()
                                }
                                .foregroundStyle(Theme.onSelection)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(Theme.selection, in: RoundedRectangle(cornerRadius: 12))
                                .accessibilityElement(children: .combine)
                            } else {
                                Text(pantryText("Check the amount before choosing a shopping quantity.")).foregroundStyle(Theme.warning)
                            }
                            if shopping?.amount != .zero {
                                PantryRestockActions(model: model, lot: lot, sourceCurrent: {
                                    guard let live = self.access, let latest = try? store.document(live.scope) else { return false }
                                    let current = PantryPlacedProductLinks(journeys: pickup.journeys)
                                    return latest.minimums?.contains(target) == true && model.snapshot?.state == snapshot.state &&
                                        current.byProduct[link] == placed.byProduct[link] && current.uncertain.contains(link) == placed.uncertain.contains(link) &&
                                        (placed.uncertain.contains(link) || (try? target.incoming(pickup.journeys, linkedLineIDs: linked)) == incoming) &&
                                        self.unresolvedProducts(in: snapshot) == unresolved
                                }, suggestedAmount: shopping, productLink: link, showCheckDates: false)
                            }
                            Button(pantryText("Remove minimum"), role: .destructive) {
                                do {
                                    try store.updateMinimum(target, next: nil, foodID: target.foodID, access: access)
                                    if selection?.foodID == target.foodID { selection = nil; amount = "" }
                                    error = false
                                } catch { self.error = true }
                            }
                            .disabled(saving)
                        } header: {
                            Text(verbatim: lot.name).marketJournalTitle(.title3)
                        }
                    }
                }
                if error { Text(pantryText("Food or reservations changed. Refresh and review again before saving.")).foregroundStyle(Theme.warning) }
            } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(pantryText("Staple minimums")).privacySensitive()
    }

    private func minimumEntry(_ foods: [InventoryLot], snapshot: PantryRepository.Snapshot,
                              doc: PantryDigestDocument, access: PantryDigestAccess) -> some View {
        let names = Dictionary(grouping: foods) { $0.name.lowercased() }
        let food = foods.first { $0.foodID == selection?.foodID }
        let saved = doc.minimums?.first { $0.foodID == selection?.foodID }
        let stale = selection?.original != saved
        let choice = Binding<UUID?>(get: { selection?.foodID }, set: { id in
            editingAmount = false
            error = false
            guard let lot = foods.first(where: { $0.foodID == id }) else {
                selection = nil
                amount = ""
                return
            }
            let original = doc.minimums?.first { $0.foodID == lot.foodID }
            selection = Selection(foodID: lot.foodID, original: original)
            unit = original?.target.unit ?? lot.unit
            afterHolds = original?.afterHolds ?? true
            amount = original.map { pantryBatchAmount($0.target.amount) } ?? ""
        })
        let valid = quantity.map { $0.amount > .zero } == true
        return Section {
            Picker(pantryText("Food identity"), selection: choice) {
                Text(pantryText("Choose a saved food")).tag(nil as UUID?)
                ForEach(foods) { lot in
                    let duplicate = names[lot.name.lowercased(), default: []].count > 1
                    Text(verbatim: duplicate ? lot.name + " · " + String(lot.foodID.uuidString.suffix(8)) : lot.name)
                        .tag(Optional(lot.foodID))
                }
            }
            if let food, let selection {
                if stale {
                    Text(pantryText("This minimum changed while you were editing.")).foregroundStyle(Theme.warning)
                    Button(pantryText("Reload minimum")) { choice.wrappedValue = food.foodID }
                }
                WorkingField(pantryText("Minimum amount"), onTitleTap: { editingAmount = true }) {
                    TextField(pantryText("Minimum amount"), text: $amount, prompt: Text(""))
                        .keyboardType(.numbersAndPunctuation).focused($editingAmount)
                        .submitLabel(.done).textFieldStyle(WorkingInputStyle()).monospacedDigit()
                }
                if !amount.isEmpty && !valid {
                    Text(pantryText("Enter an amount greater than zero, like 2 or 1/2."))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
                PantryUnitPicker(selection: unit, id: "pantry.minimum.unit") {
                    editingAmount = false
                    choosingUnit = true
                }
                .sheet(isPresented: $choosingUnit) {
                    NavigationStack {
                        PantryUnitChoices(selection: $unit)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(pantryText("Cancel")) { choosingUnit = false }
                                }
                            }
                    }
                }
                Toggle(pantryText("Count only stock available after holds"), isOn: $afterHolds)
                Button(pantryText("Save minimum")) {
                    guard !saving, !stale, let quantity, valid else { return }
                    editingAmount = false
                    saving = true
                    let old = selection.original
                    let next = PantryStapleMinimum(foodID: food.foodID, anchorLotID: food.id, target: quantity, afterHolds: afterHolds)
                    Task {
                        defer { saving = false }
                        do {
                            try await model.verifyDigestLot(food, origin: scope.origin, inventoryRevision: snapshot.state.revision)
                            try store.updateMinimum(old, next: next, foodID: food.foodID, access: access)
                            self.selection = nil; amount = ""; error = false
                        } catch { self.error = true }
                    }
                }
                .buttonStyle(PrimaryAction())
                .disabled(!model.canEdit || !valid || stale)
            }
        } header: {
            Text(pantryText("Set a minimum")).marketJournalTitle(.title3)
        }
        .disabled(saving)
    }
}

struct PantryStandingChecksView: View {
    let scope: PantryDigestScope
    @Environment(\.pantryDigestAccess) private var currentAccess
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @ObservedObject private var store = PantryDigestStore.shared
    @State private var name = ""
    @State private var weeks = 1
    @State private var first = Date()
    @FocusState private var editingName: Bool
    @State private var busy = false
    @State private var error = false

    private var access: PantryDigestAccess? {
        guard scene == .active, let currentAccess, currentAccess.scope == scope, currentAccess.authorized() else { return nil }
        return currentAccess
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            WorkingForm {
                if let access, let doc = try? store.document(scope) {
                    Section {
                        WorkingField(pantryText("Food name"), onTitleTap: { editingName = true }) {
                            TextField(pantryText("Food name"), text: $name, prompt: Text(""))
                                .textFieldStyle(WorkingInputStyle()).focused($editingName)
                                .submitLabel(.done)
                                .accessibilityIdentifier("pantry.standing.name")
                        }
                        DatePicker(pantryText("First check"), selection: $first, displayedComponents: .date)
                        Stepper(weeks == 1 ? pantryText("Every week") : pantryFormat("Every %lld weeks", Int64(weeks)), value: $weeks, in: 1...12)
                            .monospacedDigit()
                        Button(pantryText("Save stock check")) {
                            editingName = false
                            do {
                                let day = try MealDay(date: first, timeZoneIdentifier: TimeZone.current.identifier)
                                let check = try PantryStandingCheck(name: name, weeks: weeks, first: day)
                                try store.updateStandingCheck(nil, next: check, access: access)
                                name = ""; error = false
                            } catch { self.error = true }
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(PantryRestockReview.foodName(name).isEmpty)
                    } header: {
                        Text(pantryText("Schedule a stock check")).marketJournalTitle(.title3)
                    }
                    ForEach((doc.standingChecks ?? []).sorted { ($0.next.iso8601, $0.name) < ($1.next.iso8601, $1.name) }) { check in
                        Section {
                            PantryRouteLabel(pantryText(check.due(at: clock.date) ? "Check now" : "Next check"),
                                             detail: dinnerDay(check.next), systemImage: "calendar.badge.clock")
                            if let last = check.lastAnswer {
                                let answer = switch last {
                                case .have: pantryText("Already have it")
                                case .skipped: pantryText("Skipped")
                                case .shopping: pantryText("Marked for shopping")
                                }
                                LabeledContent(pantryText("Last check"), value: answer)
                                    .accessibilityIdentifier("pantry.standing.lastAnswer")
                            }
                            if check.due(at: clock.date) {
                                if check.adding == nil {
                                    Button { answer(check, .have, access) } label: {
                                        Label(pantryText("Already have it"), systemImage: "checkmark.circle")
                                    }
                                    Button(pantryText("Skip this time")) { answer(check, .skipped, access) }
                                }
                                if let destination = destination(for: check) {
                                    let title = ledger.workspace.shops.first { $0.id == destination.shop }?.title ?? ledgerText("Pickup")
                                    Button(pantryFormat("Add to this trip: %@", title)) { add(check, to: destination, access: access) }
                                        .buttonStyle(PrimaryAction())
                                        .accessibilityIdentifier("pantry.standing.add")
                                } else {
                                    Text(pantryText("Choose an open shopping list to review this item."))
                                }
                            }
                            Button(pantryText("Remove stock check"), role: .destructive) {
                                do { try store.updateStandingCheck(check, next: nil, access: access); error = false }
                                catch { self.error = true }
                            }.disabled(busy || ledger.hasPendingSave || ledger.saving)
                        } header: {
                            Text(verbatim: check.name).marketJournalTitle(.title3)
                        }
                    }
                    if error { Text(pantryText("The stock check changed. Review it and try again.")).foregroundStyle(Theme.warning) }
                } else { Text(pantryText("Unlock the authorized private workspace to view pantry food.")) }
            }.disabled(busy).scrollDismissesKeyboard(.interactively)
        }.navigationTitle(pantryText("Standing stock checks")).privacySensitive()
    }

    private func answer(_ check: PantryStandingCheck, _ value: PantryStandingCheck.Answer, _ access: PantryDigestAccess) {
        do { try store.updateStandingCheck(check, next: check.answering(value, at: Date()), access: access); error = false }
        catch { self.error = true }
    }

    private func destination(for check: PantryStandingCheck) -> PantryStandingCheck.Destination? {
        guard access != nil, ledger.ready, pickup.ready, !ledger.hasPendingLedgerDeletion,
              let workspace = ledger.sourceWorkspaceID else { return nil }
        if let pending = check.adding { return pending.workspace == workspace ? pending : nil }
        if let id = ledger.workspace.selectedShopID,
           ledger.workspace.shops.contains(where: { $0.id == id }),
           !pickup.journeys.contains(where: { $0.id == id && $0.closedAt != nil }) {
            return .init(workspace: workspace, shop: id, createFirst: false)
        }
        guard ledger.workspace.shops.isEmpty else { return nil }
        return .init(workspace: workspace, shop: ReceiptAcquisition.identity(["first-stock-check-shop", check.occurrence.uuidString]), createFirst: true)
    }

    private func add(_ check: PantryStandingCheck, to target: PantryStandingCheck.Destination, access: PantryDigestAccess) {
        guard !busy, access.authorized(), destination(for: check) == target, check.due(at: Date()) else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                var staged = check
                staged.adding = target
                if check.adding == nil { try store.updateStandingCheck(check, next: staged, access: access) }
                let expected = staged
                @MainActor func stillCurrent() -> Bool {
                    access.authorized() && ledger.sourceWorkspaceID == target.workspace &&
                        (try? store.document(scope).standingChecks?.contains(expected)) == true
                }
                guard stillCurrent() else { throw PantryDigestFailure.changed }
                let existing = ledger.workspace.shops.first { $0.id == target.shop }
                let alreadyCommitted = existing?.importBatches.contains { $0.id == check.occurrence } == true
                if !alreadyCommitted {
                    @MainActor func destinationCurrent() -> Bool {
                        stillCurrent() && !pickup.journeys.contains { $0.id == target.shop && $0.closedAt != nil }
                    }
                    guard destinationCurrent() else { throw PantryDigestFailure.changed }
                    if let existing {
                        guard ledger.workspace.selectedShopID == existing.id else { throw PantryDigestFailure.changed }
                        let saved = await ledger.editShop(key: "standing-check-" + check.occurrence.uuidString, shopID: existing.id,
                            authorize: { destinationCurrent() && ledger.workspace.selectedShopID == existing.id }) { shop in
                                try check.addToTrip(&shop)
                            }
                        guard saved else { throw PantryDigestFailure.changed }
                    } else {
                        guard target.createFirst, ledger.workspace.shops.isEmpty else { throw PantryDigestFailure.changed }
                        let shop = ShoppingLedger(id: target.shop, title: ledgerText("Pickup"))
                        let preview = try check.shoppingPreview(for: shop)
                        guard await ledger.addQuickGrocery(preview, selectedShopID: nil, workspaceID: target.workspace,
                                                          authorize: { destinationCurrent() }) else { throw PantryDigestFailure.changed }
                    }
                }
                guard stillCurrent() else { throw PantryDigestFailure.changed }
                try store.updateStandingCheck(expected, next: expected.answering(.shopping, at: Date()), access: access)
                error = false
            } catch { self.error = true }
        }
    }
}
