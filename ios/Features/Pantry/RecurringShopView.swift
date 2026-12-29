import CoreDomain
import LocalStore
import SwiftUI

func recurringText(_ key: String, _ arguments: CVarArg...) -> String {
    let copy = String(localized: String.LocalizationValue(key), table: "RecurringShop")
    return arguments.isEmpty ? copy : String(format: copy, locale: .current, arguments: arguments)
}

struct RecurringShopLink: View {
    @ObservedObject var model: PantryModel
    @EnvironmentObject private var household: HouseholdModel

    var body: some View {
        if household.canOpenMembership, model.permitsReceiptSource {
            NavigationLink {
                RecurringShopView(model: model)
            } label: {
                HistoryRouteLabel(recurringText("Check repeat groceries"),
                    detail: recurringText("Household · See what’s due, skip this trip or choose when to check again."),
                    symbol: "arrow.triangle.2.circlepath", tint: DinnerTint.sage)
            }
            .accessibilityIdentifier("recurringShop.open")
        }
    }
}

private struct RecurringShopView: View {
    @ObservedObject var model: PantryModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    var membership = SharedWeekAccess()
    @State private var saving = false
    @State private var failed = false
    @State private var review: Review?
    @State private var saved: RecurringShop.Change?
    @State private var changed = false
    @State private var refresh = UUID()
    @State private var nextTrip = Date()
    @State private var targetID: UUID?
    @State private var first = ShoppingLedger(title: ledgerText("Shopping list"))
    @State private var selections: [String: RecurringShop.Selection] = [:]
    @State private var keepKit = false
    @State private var kitName = recurringText("Regular buys")
    @State private var preview: RecurringShop.Change?
    @State private var openList = false
    @AccessibilityFocusState private var focused: Bool

    private struct Scope: Equatable {
        let seat: SharedWeekSeat
        let adult: CapturePrivateIdentity
        let accessGeneration: UUID
        let modelGeneration: UUID
        let pickupGeneration: UUID
        let ledgerID: UUID
    }

    private struct Review {
        let owner: Scope
        let plan: RecurringShop
        let basis: LedgerCanonicalPackStockEvidence.Basis
        let ledgerRevision: Int64
        let lists: PantryRecheck.Lists
        let today: Date
    }

    private struct Load: Equatable {
        let scope: Scope?
        let refresh: UUID
    }

    private var adult: CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
              child?.presented != true, !household.guardianChildOnly, household.projection?.grantId == nil,
              model.permitsReceiptSource, !ledger.isRecoveredCopy else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }

    private var scope: Scope? {
        guard let adult, let seat = membership.seat(in: household), let ledgerID = ledger.sourceWorkspaceID,
              ledger.ready, !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection,
              let origin = pickup.sourceWorkspaceID,
              pickup.ready, model.snapshot?.state.workspaceID == origin else { return nil }
        return Scope(seat: seat, adult: adult, accessGeneration: access.generation,
                     modelGeneration: model.generation, pickupGeneration: pickup.privatePantryGeneration, ledgerID: ledgerID)
    }

    private var choices: [ShoppingLedger] {
        ledger.workspace.shops.isEmpty ? [first] : ledger.workspace.shops.filter { pickup.canEditPrivateShoppingList($0.id) }
    }

    private var lists: PantryRecheck.Lists {
        let closed = Set(pickup.journeys.filter { $0.closedAt != nil }.map(\.id))
        let shared = PantryRestockReview.householdNeeds(household, closed: closed)
        return .init(workspace: ledger.workspace, closed: closed, requests: shared.requests, shared: shared.lines)
    }

    private func current(_ review: Review) -> Bool {
        guard scope == review.owner, ledger.revision == review.ledgerRevision, lists == review.lists,
              let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: review.owner.ledgerID),
              model.snapshot?.state == context.snapshot.state,
              context.snapshot.state.workspaceID == review.basis.originID,
              context.snapshot.state.revision == review.basis.inventoryRevision,
              Calendar.current.startOfDay(for: context.asOf) == review.today else { return false }
        let heads = context.mapping.sourceHeads.map {
            LedgerCanonicalPackStockEvidence.SourceHead(journeyID: $0.id, revision: $0.revision)
        }.sorted { $0.journeyID.uuidString < $1.journeyID.uuidString }
        return heads == review.basis.sourceHeads
    }

    var body: some View {
        JournalList(sectionSpacing: 14) {
            if adult == nil {
                Text(pantryText("Unlock the authorized private workspace to view pantry food."))
            } else if membership.seat(in: household) == nil {
                HistoryPanel(recurringText("Your next shopping list"),
                             detail: recurringText("Household checks 30 days of reviewed receipts against your pantry and meal plans. You choose what goes on the list."),
                             pose: .basket, tint: DinnerTint.sage)
                HouseholdDiscoveryLink(household: household, accessibilityID: "recurringShop.membership", origin: .recurringShop)
                manual
            } else if saving {
                ProgressView(ledgerText("Saving…"))
            } else if ledger.hasPendingSave {
                Text(recurringText("Check the pending change in Shop before adding anything else."))
            } else if let review, review.owner == scope {
                if let saved {
                    confirmation(saved)
                } else if !current(review) {
                    reload
                } else if let preview {
                    finalReview(preview, review)
                } else {
                    editor(review)
                }
            } else if failed || scope == nil {
                reload
            } else {
                ProgressView(recurringText("Checking receipts and pantry counts…"))
            }
        }
        .navigationTitle(recurringText("Recurring shop"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .scrollDismissesKeyboard(.interactively)
        .privacySensitive()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refresh = UUID()
        }
        .task(id: membership.deadline(in: household)) { await membership.observeExpiry(in: household) }
        .task(id: Load(scope: scope, refresh: refresh)) { await load(scope) }
        .navigationDestination(isPresented: $openList) {
            if let saved, ledger.shop?.id == saved.destination.id { LedgerHomeView(model: ledger) }
        }
    }

    private var manual: some View {
        NavigationLink {
            PutawayHistory(model: model)
        } label: {
            HistoryRouteLabel(recurringText("Choose items from one receipt"),
                              detail: recurringText("Shop again by hand for free."), symbol: pantryReceiptSymbol, tint: DinnerTint.honey)
        }
        .accessibilityIdentifier("recurringShop.manual")
    }

    private var reload: some View {
        Section {
            Text(recurringText("Check the latest purchases, pantry counts and lists before continuing."))
            Button(recurringText("Refresh recurring shop")) { refresh = UUID() }
                .frame(minHeight: 44).accessibilityIdentifier("recurringShop.refresh")
            manual
        }
    }

    private func load(_ owner: Scope?) async {
        review = nil
        preview = nil
        saved = nil
        selections.removeAll()
        keepKit = false
        kitName = recurringText("Regular buys")
        failed = false
        changed = false
        guard let owner else { return }
        do {
            guard !ledger.saving, !ledger.hasPendingSave,
                  let context = try pickup.quickGroceryPantryContext(ledgerWorkspaceID: owner.ledgerID),
                  context.snapshot.state == model.snapshot?.state else { throw LedgerError.stalePreview }
            let history = try await RecurringShop.History.read(model: model, state: context.snapshot.state,
                now: context.asOf, calendar: .current, authorized: { scope == owner })
            guard !Task.isCancelled, scope == owner else { return }
            let stock = try PantryLiveStockProjection.buildGlobal(snapshot: context.snapshot, mapping: context.mapping, at: context.asOf)
            let basis = LedgerCanonicalPackStockEvidence.Basis(originID: stock.basis.originID,
                inventoryRevision: stock.basis.inventoryRevision,
                sourceHeads: stock.basis.sourceHeads.map { .init(journeyID: $0.journeyID, revision: $0.storeRevision) })
            let open = lists
            let needs = pickup.journeys.filter { $0.closedAt == nil }.flatMap(\.stockNeeds)
            let plan = RecurringShop(history: history, stock: stock.lots.map { .init(lot: $0.current, free: $0.free) },
                                     lists: open, needs: needs, reservations: context.snapshot.reservations, workspace: ledger.workspace,
                                     shopper: .init(owner: owner.adult.mealFeedbackOwner, pantry: basis.originID))
            let result = Review(owner: owner, plan: plan, basis: basis, ledgerRevision: ledger.revision, lists: open, today: history.today)
            guard current(result) else { throw LedgerError.stalePreview }
            // Even confirmed zero is a reason to ask. Only an explicit choice can add a row.
            targetID = choices.first { $0.id == ledger.workspace.selectedShopID }?.id ?? (choices.count == 1 ? choices.first?.id : nil)
            nextTrip = history.today
            review = result
        } catch {
            if !Task.isCancelled, scope == owner { failed = true }
        }
    }

    @ViewBuilder private func editor(_ review: Review) -> some View {
        let plan = review.plan
        if plan.repeated == 0 {
            HistoryPanel(recurringText("Still learning your staples"),
                         detail: recurringText("Review the same grocery on at least two different shopping days in the last 30 days to see a pattern."),
                         pose: .book, tint: DinnerTint.honey)
            manual
        } else if choices.isEmpty {
            Text(recurringText("Open a draft shopping list in Shop, then return to review your staples."))
        } else {
            Section {
                HistoryPanel(recurringText("Regular buys · %@", plan.repeated.formatted()),
                    detail: recurringText("Receipts in 30 days · %@\nAlready planned or stocked · %@", plan.receipts.formatted(), plan.covered.formatted()),
                    pose: .basket, tint: DinnerTint.sage)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("recurringShop.summary")
                DatePicker(recurringText("Next trip"), selection: $nextTrip, in: review.today..., displayedComponents: .date)
                    .accessibilityIdentifier("recurringShop.trip")
                if ledger.workspace.shops.isEmpty {
                    Text(recurringText("We’ll create your first list when you add items.")).font(.subheadline)
                } else {
                    Picker(ledgerText("Shopping list"), selection: $targetID) {
                        Text(recurringText("Choose a list")).tag(UUID?.none)
                        ForEach(choices) { shop in
                            Text(verbatim: privateListLabel(shop, among: choices)).tag(Optional(shop.id))
                        }
                    }.accessibilityIdentifier("recurringShop.destination")
                }
            }
            if let target = choices.first(where: { $0.id == targetID }) {
                let groups = plan.groups(through: nextTrip, destination: target)
                if let date = plan.nextAsk(in: target) {
                    Label(recurringText("Next deferred check · %@", date.formatted(date: .long, time: .omitted)),
                          systemImage: "calendar")
                        .accessibilityIdentifier("recurringShop.nextAsk")
                }
                if groups.isEmpty {
                    Text(recurringText("Nothing else looks due by this trip. Try a later date or pick items from a receipt."))
                    if let next = plan.nextDate(after: nextTrip, destination: target) {
                        Button(recurringText("Show what’s due by %@", next.formatted(date: .abbreviated, time: .omitted))) {
                            nextTrip = next
                        }.frame(minHeight: 44).accessibilityIdentifier("recurringShop.nextDate")
                    }
                    manual
                } else {
                    let due = groups.flatMap(\.rows)
                    Label(recurringText("To check for this trip · %@", due.count.formatted()), systemImage: "list.bullet")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("recurringShop.due")
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.rows) { row in
                                RecurringShopItem(row: row, today: review.today, selection: Binding(get: {
                                    selections[row.id] ?? .init(choice: .undecided)
                                }, set: { selections[row.id] = $0 }))
                            }
                        } header: {
                            if group.rows.count > 1 {
                                HistoryHeading(recurringText("Together on two receipts"), symbol: "basket")
                            }
                        }
                    }
                    actions(due, target, review)
                }
            }
        }
    }

    @ViewBuilder private func actions(_ rows: [RecurringShop.Row], _ target: ShoppingLedger, _ review: Review) -> some View {
        let additions = rows.filter { selections[$0.id]?.choice == .add }
        let skips = rows.filter { selections[$0.id]?.choice == .skip }
        let asks = rows.filter { selections[$0.id]?.choice == .askLater }
        let creating = target.id == first.id
        let invalid = additions.contains { row in
            guard let selected = selections[row.id], !selected.amount.isEmpty else { return false }
            return (try? selected.quantity()) == nil
        }
        Section {
            if !additions.isEmpty {
                Toggle(recurringText("Save these additions as a shopping kit"), isOn: $keepKit)
                    .accessibilityIdentifier("recurringShop.kit")
                if keepKit {
                    WorkingField(shoppingText("Kit name")) {
                        TextField("", text: $kitName).textFieldStyle(WorkingInputStyle())
                    }
                    if additions.count > 100 { Text(shopText("Choose up to 100 items per kit.")).foregroundStyle(Theme.warning) }
                }
            }
            if changed {
                Text(recurringText("Check the quantities and list, then review again.")).foregroundStyle(Theme.warning)
            }
            if creating && additions.isEmpty && !skips.isEmpty {
                Text(recurringText("Skipping needs a list. Add an item to start one or choose a date to check again."))
                    .foregroundStyle(Theme.warning)
            }
            Button(recurringText("Review changes · %@", (additions.count + skips.count + asks.count).formatted())) {
                do {
                    preview = try .init(rows: rows, selections: selections, shop: target, creating: creating,
                                        kitName: keepKit && !additions.isEmpty ? kitName : nil,
                                        shopper: review.plan.shopper, today: review.today)
                    changed = false
                    focused = true
                } catch { changed = true }
            }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(invalid || ledger.saving || (additions.isEmpty && skips.isEmpty && asks.isEmpty) ||
                      (creating && additions.isEmpty && !skips.isEmpty) ||
                      (keepKit && !additions.isEmpty && (additions.count > 100 || kitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)))
            .accessibilityIdentifier("recurringShop.review")
        } footer: {
            Text(recurringText("Skip applies to this list. A date pauses checks across your lists. Undecided items stay unchanged."))
        }
    }

    private func deferredDates(_ change: RecurringShop.Change) -> some View {
        ForEach(change.asks) { ask in
            if let date = ask.day.date {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: ask.name).font(.headline)
                    Text(recurringText("Ask again on %@", date.formatted(date: .long, time: .omitted)))
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func finalReview(_ change: RecurringShop.Change, _ review: Review) -> some View {
        Section {
            HistoryPanel(change.draft == nil ? recurringText("Check again later") : recurringText("For %@", listTitle(change)),
                         detail: change.draft == nil ? recurringText("Your shopping list stays unchanged.") : nextTrip.formatted(date: .long, time: .omitted),
                         pose: .book, tint: DinnerTint.honey)
                .accessibilityElement(children: .combine).accessibilityFocused($focused)
            ForEach(change.additions) { item in
                GroceryNameAndAmount(name: item.name, amount: item.quantity.map { ledgerQuantity($0) } ?? recurringText("Set amount later"))
            }
            if !change.skipped.isEmpty {
                LabeledContent(recurringText("Skip this trip"), value: change.skipped.formatted(.list(type: .and)))
            }
            deferredDates(change)
            if let kit = change.kit { LabeledContent(shoppingText("Shopping kits"), value: kit.name) }
            Text(recurringText("Receipt prices, meal plans and pantry counts stay as they are."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if changed { Text(recurringText("Check the quantities and list, then review again.")).foregroundStyle(Theme.warning) }
            Button(recurringText("Save reviewed changes")) {
                Task { await save(change, review) }
            }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(ledger.saving || ledger.hasPendingSave)
            .accessibilityIdentifier("recurringShop.save")
            Button(recurringText("Edit selection")) { preview = nil; changed = false }.frame(minHeight: 44)
        }
    }

    private func listTitle(_ change: RecurringShop.Change) -> String {
        guard let shop = ledger.workspace.shops.first(where: { $0.id == change.destination.id }) else { return change.destination.title }
        return privateListLabel(shop, among: ledger.workspace.shops)
    }

    private func confirmation(_ change: RecurringShop.Change) -> some View {
        Section {
            HistoryPanel(change.draft == nil ? recurringText("Check dates saved") : recurringText("Saved to %@", listTitle(change)),
                         detail: change.draft == nil ? recurringText("Your shopping list stays unchanged.") :
                            recurringText("Added · %@\nSkipped · %@", change.additions.count.formatted(), change.skipped.count.formatted()),
                         pose: .checked, tint: DinnerTint.sage, acknowledgement: change.additions.count)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("recurringShop.saved")
                .accessibilityFocused($focused)
            deferredDates(change)
            if let kit = change.kit {
                Text(recurringText("Find %@ in Shopping kits for your next trip.", kit.name))
            }
            if change.draft != nil, let owner = review?.owner, pickup.canEditPrivateShoppingList(change.destination.id) {
                Button {
                    Task {
                        let id = change.destination.id
                        let allowed: @MainActor () -> Bool = {
                            scope == owner && ledger.workspace.shops.contains { $0.id == id } && pickup.canEditPrivateShoppingList(id)
                        }
                        guard allowed() else { return }
                        if ledger.shop?.id != id { await ledger.selectShop(id, authorize: allowed) }
                        if allowed(), ledger.shop?.id == id { openList = true }
                    }
                } label: {
                    HistoryRouteLabel(ledgerText("Open shopping list"), symbol: "cart")
                }
                .disabled(ledger.saving || ledger.hasPendingSave)
            }
            Button(recurringText("Check another trip")) { refresh = UUID() }.frame(minHeight: 44)
        }
    }

    private func save(_ change: RecurringShop.Change, _ review: Review) async {
        guard !saving, current(review), preview?.id == change.id else { return }
        saving = true
        defer { saving = false }
        let authorized: @MainActor () -> Bool = {
            current(review) && (change.creating ? ledger.workspace.shops.isEmpty :
                pickup.canEditPrivateShoppingList(change.destination.id))
        }
        let success = await ledger.change(key: "recurring-shop-\(change.id)", reviewedPantryBasis: review.basis,
                                          authorize: authorized) { workspace in
            try change.apply(to: &workspace)
        }
        guard scope == review.owner else { return }
        if success {
            saved = change
            preview = nil
            focused = true
        } else { changed = true }
    }
}

private struct RecurringShopItem: View {
    let row: RecurringShop.Row
    let today: Date
    @Binding var selection: RecurringShop.Selection

    private var details: String {
        let staple = row.staple
        if staple.irregular { return recurringText("Timing varies · %@ shopping days", staple.purchaseDays.formatted()) }
        if staple.purchaseDays == 2 {
            if staple.interval == 1 { return recurringText("Two trips a day apart. Timing is uncertain.") }
            return recurringText("Two trips, %@ days apart. Timing is uncertain.", staple.interval.formatted())
        }
        if staple.interval == 1 { return recurringText("About once a day · %@ shopping days", staple.purchaseDays.formatted()) }
        return recurringText("About every %@ days · %@ shopping days", staple.interval.formatted(), staple.purchaseDays.formatted())
    }

    private var count: String {
        switch row.count {
        case .empty: recurringText("Last confirmed count was zero.")
        case .held: recurringText("You have food set aside. Check what’s left.")
        case .uncertain: recurringText("Check how much you have at home.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.staple.name).marketJournalTitle(.title3)
                Text(verbatim: row.staple.merchant + " · " + row.staple.lastDay.formatted(date: .abbreviated, time: .omitted))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Text(details).font(.subheadline).monospacedDigit()
                if !row.freeByBatch.isEmpty {
                    let amounts = row.freeByBatch.map { pantryBatchQuantity($0) }.formatted(.list(type: .and))
                    Text(recurringText("Available at last check · %@", amounts)).font(.subheadline).monospacedDigit()
                }
                Text(count).font(.subheadline.weight(.medium))
                if row.skippedTrips >= 2 {
                    Text(recurringText("Skipped on %@ trips. Add only if you need it.", row.skippedTrips.formatted()))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
            picker
            if selection.choice == .askLater, let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) {
                DatePicker(recurringText("Ask again"), selection: Binding(
                    get: { selection.askOn ?? tomorrow }, set: { selection.askOn = $0 }
                ), in: tomorrow..., displayedComponents: .date)
                .accessibilityLabel(recurringText("Check %@ again", row.staple.name))
                .accessibilityIdentifier("recurringShop.askOn")
            }
            if selection.choice == .add {
                DisclosureGroup(recurringText("Quantity for this trip")) {
                    WorkingField(shoppingText("Quantity (optional)")) {
                        TextField("", text: $selection.amount).textFieldStyle(WorkingInputStyle())
                            .accessibilityLabel(recurringText("Quantity for %@", row.staple.name))
                    }
                    Picker(shoppingText("Unit"), selection: $selection.unit) {
                        ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    if !selection.amount.isEmpty, (try? selection.quantity()) == nil {
                        Text(recurringText("Enter a positive amount or leave it blank.")).foregroundStyle(Theme.warning)
                    }
                }.frame(minHeight: 44)
            }
        }.padding(.vertical, 4)
    }

    private var picker: some View {
        Picker(recurringText("Choice for %@", row.staple.name), selection: Binding(
            get: { selection.choice },
            set: { choice in
                selection.choice = choice
                if choice == .askLater && selection.askOn == nil {
                    selection.askOn = Calendar.current.date(byAdding: .day, value: 7, to: today)
                }
            }
        )) {
            Text(recurringText("Undecided")).tag(RecurringShop.Choice.undecided)
            Text(recurringText("Add")).tag(RecurringShop.Choice.add)
            Text(recurringText("Skip this trip")).tag(RecurringShop.Choice.skip)
            Text(recurringText("Ask again later")).tag(RecurringShop.Choice.askLater)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityLabel(recurringText("Choice for %@", row.staple.name))
        .frame(minHeight: 44)
        .accessibilityIdentifier("recurringShop.choice")
    }
}
