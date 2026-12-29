import CoreDomain
import SwiftUI

func listCostText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ListCost")
}

func listCostFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: listCostText(key), locale: .current, arguments: arguments)
}

extension ListCost {
    var missingLabel: String {
        missing == 1 ? listCostText("1 item needs a price") :
            listCostFormat("%lld items need prices", Int64(missing))
    }
    var title: String {
        guard rows.contains(where: { $0.picked != nil || $0.estimate != nil }) else { return listCostText("Estimate my list") }
        return listCostFormat(missing > 0 ? "Partial subtotal · %@" : "List estimate · %@", moneyText(subtotal))
    }
    var breakdown: String {
        guard missing > 0 else {
            return listCostFormat("%@ picked + about %@ left", moneyText(picked), moneyText(remaining))
        }
        // A sum of zero can mean every price is missing. Only show amounts backed by a price.
        var amounts = [String]()
        if rows.contains(where: { $0.picked != nil }) {
            amounts.append(listCostFormat("Priced items in cart · %@", moneyText(picked)))
        }
        if rows.contains(where: { $0.estimate != nil }) {
            amounts.append(listCostFormat("Estimates entered for items left · %@", moneyText(remaining)))
        }
        return amounts.joined(separator: "\n")
    }
}

struct ListCostLink: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    var pantry = ShoppingDinnerPantry()
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @State private var presenting = false

    var body: some View {
        if scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
           !model.isRecoveredCopy, model.firstListStore != nil, model.shop?.id == shop.id,
           household.projection?.grantId == nil, CapturePrivateIdentity.current(access: access, household: household) != nil {
            let status = pantry.status(in: shop, ledger: model)
            let cost = ListCost(shop: shop, layout: model.workspace.listLayout, covered: status.covered, pending: status.pendingIDs)
            if !cost.rows.isEmpty {
                Button { presenting = true } label: {
                    ShopActionLabel(cost.title, detail: cost.missing > 0 ? cost.missingLabel : cost.breakdown,
                                    systemImage: "list.bullet.rectangle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("listCost.open")
                .disabled(model.saving || model.hasPendingSave)
                .privacySensitive()
                .sheet(isPresented: $presenting) {
                    PrivateShoppingSheet(model: model) { ListCostReview(model: model, shopID: shop.id) }
                }
            }
        }
    }
}

private struct ListCostReview: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    var pantry = ShoppingDinnerPantry()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @State private var flexible = Set<UUID>()
    @State private var editor: PriceDraft?
    @State private var showingCap = false

    private var paid: Bool { membership.model(for: household.membershipSession)?.hasPaidAccess == true }

    var body: some View {
        WorkingForm {
            if authorize(), !model.isRecoveredCopy, let shop = model.shop, shop.id == shopID {
                let status = pantry.status(in: shop, ledger: model)
                let cost = ListCost(shop: shop, layout: model.workspace.listLayout, covered: status.covered, pending: status.pendingIDs)
                let packages = shop.itemPackages
                summary(cost, shop: shop)
                if paid, cost.overage != nil { suggestion(cost) }
                Section {
                    ForEach(cost.rows) { row in
                        item(row, shop: shop, packages: packages[row.id] ?? [])
                    }
                } header: {
                    Text(listCostText("Groceries"))
                } footer: {
                    Text(listCostText("Enter a rough total for what’s left. Record picked prices in the store view."))
                }
                if model.needsListSaveRecovery { LedgerSaveStatus(model: model, showsLastSave: false) }
            }
        }
        .privacySensitive()
        .navigationTitle(listCostText("List estimate")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ledgerText("Done")) { dismiss() }.accessibilityIdentifier("listCost.done")
            }
        }
        .task { if !pickup.ready { await pickup.load() } }
        .sheet(isPresented: $showingCap) {
            PrivateShoppingSheet(model: model) {
                if authorize(), let shop = model.shop, shop.id == shopID, !model.isRecoveredCopy,
                   pickup.canEditPrivateShoppingList(shopID) {
                    LedgerFactsView(model: model, shop: shop, capFirst: true)
                }
            }
        }
        .sheet(item: $editor) { draft in
            NavigationStack {
                if authorize(), model.sourceWorkspaceID == draft.workspaceID, model.shop?.id == draft.shopID {
                    ListPriceEditor(model: model, draft: draft)
                }
            }
            .privacySensitive()
        }
    }

    private func summary(_ cost: ListCost, shop: ShoppingLedger) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(cost.title).marketJournalTitle(.title2).monospacedDigit()
                    .accessibilityIdentifier("listCost.subtotal")
                if cost.rows.contains(where: { $0.picked != nil || $0.estimate != nil }) {
                    Text(cost.breakdown).font(.headline).monospacedDigit()
                }
                if cost.missing > 0 {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "questionmark.circle").accessibilityHidden(true)
                        Text(cost.missingLabel).accessibilityIdentifier("listCost.missing")
                    }
                    .foregroundStyle(Theme.warning)
                }
                if cost.deferred > 0 {
                    Text(listCostFormat("Left for next time · %lld", Int64(cost.deferred)))
                }
                Divider()
                if let cap = shop.basis.cap, shop.basis.capScope == .wholeShop {
                    LabeledContent(listCostText("List limit"), value: moneyText(cap))
                }
                if let fees = cost.fees {
                    LabeledContent(shelfText("Known fees"), value: moneyText(fees))
                } else { Text(shelfText("Fees unknown.")) }
                if let gap = cost.overage {
                    Text(shelfFormat("%@ over the limit so far", moneyText(gap))).foregroundStyle(Theme.warning)
                } else if let margin = cost.marginBeforeUnknowns {
                    Text(listCostFormat("%@ to the limit before tax and unpriced costs", moneyText(margin)))
                        .monospacedDigit()
                        .accessibilityIdentifier("listCost.margin")
                }
            }.fixedSize(horizontal: false, vertical: true).shopPaper()
            if pickup.canEditPrivateShoppingList(shopID) {
                Button { showingCap = true } label: {
                    Label(ledgerText("Spending cap"), systemImage: "slider.horizontal.3")
                }
                .disabled(model.saving || model.hasPendingSave)
                .accessibilityIdentifier("listCost.cap")
            }
        } footer: {
            Text(listCostText("This subtotal leaves out tax, fees and missing prices. Known fees count toward the limit."))
        }
    }

    @ViewBuilder private func item(_ row: ListCost.Row, shop: ShoppingLedger, packages: [BasketPackage]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: row.line.name).font(.headline)
            if let quantity = shop.tripAmountLabel(row.line, measure: row.requested.map { TripMeasure(need: $0, packages: packages) }) {
                Text(verbatim: quantity).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if row.line.inStorePickedAt != nil {
                if let price = row.picked { Text(listCostFormat("Picked · %@", moneyText(price))).monospacedDigit() }
                else { Label(listCostText("Check the picked price in store"), systemImage: "questionmark.circle").foregroundStyle(Theme.warning) }
            }
            if row.pending {
                Text(dinnerText("Review before buying")).foregroundStyle(Theme.warning)
            } else if row.stillNeeded {
                Button {
                    guard authorize(), pickup.canEditPrivateShoppingList(shopID), let workspaceID = model.sourceWorkspaceID else { return }
                    editor = PriceDraft(row: row, shop: shop, workspace: model.workspace,
                                        workspaceID: workspaceID, revision: model.revision)
                } label: {
                    Label(row.estimate.map { listCostFormat("About %@ left", moneyText($0)) } ?? listCostText("Add a rough price"),
                          systemImage: row.estimate == nil ? "plus.circle" : "pencil")
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(verbatim: row.line.name + " · " +
                    (row.estimate.map { listCostFormat("About %@ left", moneyText($0)) } ?? listCostText("Add a rough price"))))
                .accessibilityIdentifier("listCost.edit.\(row.id)")
                .disabled(!pickup.canEditPrivateShoppingList(shopID) || model.saving || model.hasPendingSave)
            }
        }
    }

    private func suggestion(_ cost: ListCost) -> some View {
        let eligible = cost.rows.filter { $0.canWait && ($0.estimate?.minorUnits ?? 0) > 0 }
        return Section {
            if eligible.isEmpty {
                Text(listCostText("No flexible groceries to suggest. Dinner ingredients stay on your list."))
            } else {
                DisclosureGroup(listCostText("What could wait?")) {
                    ForEach(eligible) { row in
                        Toggle(isOn: Binding(get: { flexible.contains(row.id) }, set: { include in
                            if include { flexible.insert(row.id) } else { flexible.remove(row.id) }
                        })) { Text(verbatim: row.line.name) }
                    }
                }
                if let row = cost.suggestion(flexible: flexible), let total = row.estimate {
                    Text(listCostFormat("Waiting on %@ could save about %@. Your dinners stay the same.", row.line.name, moneyText(total)))
                }
            }
        } footer: {
            Text(listCostText("Preview only. Your list stays as it is."))
        }
    }
}

private struct PriceDraft: Identifiable {
    let id = UUID()
    let row: ListCost.Row
    let shopID, shopRevision, workspaceID: UUID
    let revision: Int64
    let currency: Currency
    let previous: ListCost.PastPrice?
    let amount: String?
    let pack: LedgerPackSelection?

    init(row: ListCost.Row, shop: ShoppingLedger, workspace: LedgerWorkspace, workspaceID: UUID, revision: Int64) {
        self.row = row
        self.workspaceID = workspaceID
        self.revision = revision
        shopID = shop.id
        shopRevision = shop.revisionID
        currency = shop.basis.currency
        amount = shop.tripAmountLabel(row.line, measure: TripMeasure(shop, line: row.line, packages: shop.itemPackages[row.id] ?? []))
        previous = ListCost.previousPrice(for: row, in: workspace, asOf: Date())
        if row.line.inStorePickedAt == nil,
           let selection = try? workspace.currentPackSelection(shopID: shop.id, lineID: row.id, workspaceID: workspaceID),
           selection.isGrossOnlyPurchase, selection.reviewedAt <= Date() { pack = selection }
        else { pack = nil }
    }
}

private struct ListPriceEditor: View {
    @ObservedObject var model: LedgerModel
    let draft: PriceDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var pickup: PickupModel
    @FocusState private var focused: Bool
    @State private var price: String?
    @State private var wholePacks: Bool?

    private func input(_ value: Money) -> String {
        (Decimal(value.minorUnits) / 100).description.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
    }

    private var current: Bool {
        authorize() && model.revision == draft.revision && model.sourceWorkspaceID == draft.workspaceID &&
            model.shop?.id == draft.shopID && model.shop?.revisionID == draft.shopRevision &&
            !model.isRecoveredCopy && pickup.canEditPrivateShoppingList(draft.shopID)
    }

    var body: some View {
        let value = price ?? draft.row.estimate.map(input) ?? ""
        let raw = value.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        let parsed = try? ComparisonModel.money(raw, currency: draft.currency)
        let valid = parsed.map { (0...1_000_000_000).contains($0.minorUnits) } == true
        WorkingForm {
            Section {
                Text(verbatim: draft.row.line.name).marketJournalTitle(.title2)
                if let amount = draft.amount { Text(verbatim: amount) }
                WorkingField(listCostFormat("Total for what’s left (%@)", draft.currency.rawValue)) {
                    TextField("", text: Binding(get: { price ?? draft.row.estimate.map(input) ?? "" }, set: { price = $0 }))
                        .keyboardType(.decimalPad).textFieldStyle(WorkingInputStyle()).focused($focused)
                        .accessibilityIdentifier("listCost.amount")
                }
                // iOS 17 exposes the whole form row as the field. Its center
                // can fall in the padding between the caption and the editor.
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { focused = true })
                if !value.isEmpty && !valid {
                    Text(listCostText("Check the price. Use up to two decimal places.")).foregroundStyle(Theme.warning)
                }
                Button(listCostText("Save estimate")) { if valid, let parsed { save(parsed) } }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("listCost.save")
                    .disabled(!current || !valid || model.saving || model.hasPendingSave)
                if draft.row.estimate != nil {
                    Button(listCostText("Clear estimate")) { save(nil) }.buttonStyle(.borderless)
                        .disabled(!current || model.saving || model.hasPendingSave)
                }
            } footer: {
                Text(listCostText("This estimate stays on your list. Checking an item still needs a shelf price."))
            }
            if let previous = draft.previous {
                Section {
                    Text(verbatim: previous.store)
                    Text(previous.date, style: .date)
                    Text(listCostFormat("%@ for %@", moneyText(previous.total), ledgerQuantity(previous.quantity)))
                    Button(listCostText("Use as my estimate")) {
                        wholePacks = false
                        price = input(previous.total)
                    }
                } header: { Text(listCostText("Last comparable pick")) }
                footer: { Text(listCostText("A past price may have changed. Check the shelf before buying.")) }
            }
            if let pack = draft.pack, let total = pack.selectedResult.totalCost,
               let count = pack.selectedResult.packsToBuy, let size = pack.selectedOffer?.usableQuantity {
                Section {
                    Text(shelfFormat("%lld × %@ · %@", count, ledgerQuantity(size), moneyText(total)))
                    Text(pack.reviewedAt, style: .date)
                    Button(listCostText("Use as my estimate")) {
                        wholePacks = true
                        price = input(total)
                    }
                } header: { Text(listCostText("Reviewed packs")) }
                footer: { Text(listCostText("A past price may have changed. Check the shelf before buying.")) }
            }
            if model.needsListSaveRecovery {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { dismiss() })
            } else if !current {
                Text(shelfText("Reopen the current shopping list to review your cart."))
            }
        }
        .navigationTitle(listCostText("Rough price")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
        .keyboardDoneAction(visible: focused, title: ledgerText("Done")) { focused = false }
    }

    private func save(_ value: Money?) {
        guard current else { return }
        focused = false
        let packaged = wholePacks ?? draft.row.usesWholePacks
        Task {
            let saved = await model.change(key: "list-estimate-\(draft.id)", reviewedPantryBasis: nil, authorize: { current }) { workspace in
                try workspace.setListEstimate(value, lineID: draft.row.id, shopID: draft.shopID,
                                              expectedRevision: draft.shopRevision, wholePacks: packaged)
            }
            if saved { dismiss() }
        }
    }
}
