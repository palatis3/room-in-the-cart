import SwiftUI
import CoreDomain

struct StapleApprovalView: View {
    @ObservedObject var ledger: LedgerModel
    let shopID: UUID
    let lineID: UUID
    @State private var purpose: String
    @State private var revision: UUID
    @Environment(\.dismiss) private var dismiss
    init(ledger: LedgerModel, shop: ShoppingLedger, line: ShoppingLine) {
        self.ledger = ledger; shopID = shop.id; lineID = line.id
        _purpose = State(initialValue: line.stapleApproval?.purpose ?? "")
        _revision = State(initialValue: shop.revisionID)
    }
    var body: some View {
        WorkingForm {
            if let shop = ledger.shop, shop.id == shopID, let line = shop.lines.first(where: { $0.id == lineID }) {
                let missingStore = shop.basis.branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Section {
                    Text(verbatim: line.name).marketJournalTitle(.title2)
                    if missingStore {
                        Label(ledgerText("Enter this pickup’s store before remembering a staple."), systemImage: "storefront")
                            .foregroundStyle(Theme.warning)
                    } else {
                        LabeledContent(ledgerText("Store"), value: shop.basis.branch)
                    }
                    WorkingField(ledgerText("Purpose for a future pickup")) {
                        TextField("", text: $purpose, axis: .vertical).textFieldStyle(WorkingInputStyle())
                    }
                } footer: {
                    Text(ledgerText("Remembering a staple keeps its purpose and store. You decide again how much to buy on a later trip."))
                }
                if !ledger.isRecoveredCopy { StapleProductLink(name: line.name) }
                Button(ledgerText("Remember this staple")) { save(purpose) }
                    .buttonStyle(PrimaryAction())
                    .disabled(purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || purpose.count > 512 ||
                              missingStore || shop.revisionID != revision || ledger.hasPendingSave)
                if let old = line.stapleApproval {
                    LabeledContent(ledgerText("Remembered store"), value: old.branch)
                    Button(ledgerText("Forget this staple"), role:.destructive) { save(nil) }.disabled(shop.revisionID != revision)
                }
                if shop.revisionID != revision { Text(ledgerText("Reopen this item to review its current details.")) }
            }
            LedgerSaveStatus(model: ledger, onRetried: { dismiss() })
        }.navigationTitle(ledgerText("Staple for future pickups")).disabled(ledger.saving)
    }
    private func save(_ value: String?) {
        Task {
            let saved = await ledger.editShop(key:"approve-staple-\(lineID)",shopID:shopID) { shop in
                guard shop.revisionID == revision else { throw LedgerError.stalePreview }
                try shop.approveStaple(lineID:lineID,purpose:value)
            }
            if saved { dismiss() }
        }
    }
}

struct StapleRecallView: View {
    @ObservedObject var ledger: LedgerModel
    let targetID: UUID
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child
    @State private var store = ""
    @State private var purpose = ""
    @State private var review: ReviewedStaple?
    @State private var showsMembership = false
    @State private var showsKits = false
    @AccessibilityFocusState private var membershipFocused: Bool
    private var permitted: Bool {
        access.unlocked && household.canOpenMembership && (household.projection.map { ["shopper","organizer"].contains($0.role) && $0.grantId == nil } ?? true)
            && membership.model(for: household.membershipSession)?.hasPaidAccess == true
    }
    private var editable: Bool {
        ledger.shop?.id == targetID && pickup.canEditPrivateShoppingList(targetID)
    }
    private var privatePlanningOnly: Bool {
        household.accountAccess == .privatePlanning && household.identity == nil && household.projection == nil
    }
    private var manualEntry: some View {
        ScrollView {
            // Keep the editor mounted while the keyboard resizes the viewport at large text sizes.
            VStack(alignment: .leading, spacing: 16) {
                if editable, CapturePrivateIdentity.current(access: access, household: household) != nil {
                    if let target = ledger.shop, household.projection == nil {
                        let title = privateListLabel(target, among: ledger.workspace.shops)
                        ShopHeading(title, pose: .basket)
                    }
                    LedgerQuickGroceryEntry(model: ledger).shopPaper()
                    if !ledger.isRecoveredCopy { PinnedProductsLink() }
                    if !ledger.workspace.shoppingLists.kits.isEmpty {
                        Button { showsKits = true } label: {
                            JournalActionLabel(shoppingText("Shopping kits"), systemImage: "basket")
                        }
                    }
                } else {
                    Text(ledgerText("Open a current draft pickup to review staples for it."))
                }
                Divider()
                WorkingRecordHeading(ledgerText("Find staples from past trips"),
                    detail: ledgerText("A planning seat lets you find staples you saved by store or purpose. You choose what to add. You can always enter groceries by hand on an editable list."),
                    systemImage: "basket")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("staples.recallAccess")
                if household.canOpenMembership {
                    Button { showsMembership = true } label: {
                        JournalActionLabel(ledgerText("Household membership"), systemImage: "person.2")
                    }
                    .accessibilityFocused($membershipFocused)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .workingSurface()
        .modifier(QuickGroceryKeyboardInset())
    }
    private var recalledStaples: some View {
        JournalList {
            if !editable {
                Text(ledgerText("Open a current draft pickup to review staples for it."))
            } else if let target = ledger.shop {
                let items = ledger.workspace.priorStaples(for: targetID)
                ShopHeading(privateListLabel(target, among: ledger.workspace.shops),
                            detail: ledgerText("Review staples you saved on this iPhone. Only this list changes when you add or skip an item."))
                if !ledger.isRecoveredCopy { PinnedProductsLink() }
                Section(tripText("Previous trips")) {
                    Picker(ledgerText("Remembered store"), selection: $store) {
                        Text(ledgerText("All remembered stores")).tag("")
                        ForEach(Array(Set(items.map(\.approval.branch) + [store])).filter { !$0.isEmpty }.sorted(),id:\.self) { Text($0).tag($0) }
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary).accessibilityHidden(true)
                        TextField(ledgerText("Filter by purpose"), text: $purpose)
                            .textFieldStyle(.plain).submitLabel(.search)
                    }.frame(minHeight: 44)
                }
                let filtered = items.filter { (store.isEmpty || $0.approval.branch == store) &&
                    (purpose.isEmpty || $0.approval.purpose.localizedCaseInsensitiveContains(purpose)) }
                if items.isEmpty {
                    Text(ledgerText("Open an item from a previous trip and save its store and purpose to find it here."))
                } else if filtered.isEmpty {
                    Text(ledgerText("No saved staples match this store and purpose."))
                    Button(ledgerText("Show all saved staples")) { store = ""; purpose = "" }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("staples.clearFilters")
                }
                ForEach(filtered) { item in
                    Button { review = item } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.line.name).font(.headline).foregroundStyle(Theme.ink)
                                Text(verbatim: "\(item.approval.purpose) · \(item.approval.branch)")
                                if let date = item.line.handledAt {
                                    Text(ledgerText("Previously handled") + " · " + date.formatted(date: .abbreviated, time: .omitted))
                                } else if let date = item.line.checkedAt {
                                    Text(ledgerText("Previously checked") + " · " + date.formatted(date: .abbreviated, time: .omitted))
                                } else {
                                    Text(ledgerText("Previously on the active list"))
                                }
                            }
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.action).accessibilityHidden(true)
                        }
                        .contentShape(Rectangle()).accessibilityElement(children: .combine)
                    }
                }
            }
        }.listStyle(.plain)
    }
    var body: some View {
        Group {
            if !access.unlocked || household.locked || child?.presented == true || household.guardianChildOnly ||
                !(household.canOpenMembership || privatePlanningOnly) {
                JournalList { Text(mtr("This view is unavailable.")) }.listStyle(.plain)
            } else if permitted {
                recalledStaples
            } else {
                manualEntry
            }
        }.navigationTitle(ledgerText("Review prior staples"))
            .onAppear { store = ledger.shop?.basis.branch.trimmingCharacters(in:.whitespacesAndNewlines) ?? "" }
            .onChange(of: permitted && editable) { _, allowed in
                if !allowed {
                    review = nil
                    store = ""
                    purpose = ""
                }
            }
            .task { await pickup.load() }
            .sheet(isPresented: $showsKits) {
                PrivateShoppingSheet(model: ledger) { ShoppingKitsView(model: ledger, shopID: targetID) }
            }
            .sheet(isPresented: $showsMembership, onDismiss: { membershipFocused = true }) {
                NavigationStack {
                    MembershipEntryView(household: household, origin: .priorStaples, onReturn: { showsMembership = false })
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(tr("Done")) { showsMembership = false }
                            }
                        }
                }.presentationDetents([.large])
            }
            .sheet(item: $review) { item in
                NavigationStack {
                    if permitted && editable {
                        StapleReviewSheet(ledger:ledger, item:item, authorize:{ permitted && editable })
                    } else {
                        Text(ledgerText("Reopen the current list to check your planning access."))
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(ledgerText("Cancel")) { review = nil }
                                }
                            }
                    }
                }
            }
    }
}

private struct StapleReviewSheet: View {
    @ObservedObject var ledger: LedgerModel
    let item: ReviewedStaple
    let authorize: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var amount: String
    @State private var unit: UnitOfMeasure
    @State private var handledLineID: UUID?
    @State private var buyer = ""

    init(ledger: LedgerModel, item: ReviewedStaple, authorize: @escaping () -> Bool) {
        self.ledger = ledger; self.item = item; self.authorize = authorize
        let source = ledger.workspace.shops.first { $0.id == item.source.shopID }
        let quantity = try? source?.quantity(forLineID:item.line.id)
        _amount = State(initialValue:quantity?.amount.description ?? "")
        _unit = State(initialValue:quantity?.unit ?? .count)
    }
    var body: some View {
        WorkingForm {
            Section {
                Text(item.line.name).marketJournalTitle(.title2)
                LabeledContent(ledgerText("Purpose"), value:item.approval.purpose)
                LabeledContent(ledgerText("Remembered store"), value:item.approval.branch)
            }
            if !ledger.isRecoveredCopy { StapleProductLink(name: item.line.name) }
            if let target = ledger.shop, target.id == item.targetID {
                LabeledContent(tripText("For this trip"), value: privateListLabel(target, among: ledger.workspace.shops))
            }
            Text(ledgerText("Review the quantity for this pickup. Enter its price separately after adding the item."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            WorkingField(ledgerText("Amount for this pickup, blank if unknown")) {
                TextField("", text: $amount).textFieldStyle(WorkingInputStyle())
            }
            Picker(ledgerText("Unit"), selection:$unit) {
                ForEach(UnitOfMeasure.allCases,id:\.self) { Text($0.displayName).tag($0) }
            }
            let duplicate = ledger.shop?.matchingStapleLine(named:item.line.name) != nil
            if duplicate {
                Text(ledgerText("This name is already on this pickup, including its history. Inspect the existing item before changing it."))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            Button(ledgerText("Add reviewed need to this pickup")) { apply(.needed) }
                .buttonStyle(PrimaryAction()).disabled(duplicate || ledger.hasPendingSave)
            if let shop = ledger.shop, !shop.openStapleMatches(named: item.line.name).isEmpty {
                Section(ledgerText("Bought by someone else")) {
                    Picker(ledgerText("Item bought on this list"), selection: $handledLineID) {
                        Text(ledgerText("Choose a list item")).tag(nil as UUID?)
                        ForEach(shop.openStapleMatches(named: item.line.name)) { line in
                            let title = ledgerFormat("Item %lld: %@", Int64(line.originalOrder + 1), line.name)
                            let quantity = ledgerQuantity(try? shop.quantity(forLineID: line.id))
                            let purposes = shop.contributions(forLineID: line.id).filter { $0.source.isMeal || $0.source.isProtected }
                                .map { ledgerSourceLabel($0, shop: shop) }.joined(separator: ", ")
                            Text(verbatim: [title, quantity, line.notes, purposes].filter { !$0.isEmpty }.joined(separator: " · ")).tag(Optional(line.id))
                        }
                    }
                    TextField(ledgerText("Handled by"), text: $buyer).submitLabel(.done)
                    Button(ledgerText("Mark this list item handled")) {
                        guard let handledLineID else { return }
                        apply(.alreadyHandled, handledLine: .init(lineID: handledLineID, boughtBy: buyer))
                    }.disabled(handledLineID == nil || buyer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || buyer.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count > 512)
                }
            } else {
                Button(ledgerText("Already handled for this pickup")) { apply(.alreadyHandled) }
            }
            Button(ledgerText("Skip on this pickup")) { apply(.skip) }
            LedgerSaveStatus(model:ledger, onRetried:{ dismiss() })
        }.navigationTitle(ledgerText("Review staple")).disabled(ledger.saving || !authorize())
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
    }
    private func apply(_ choice: StapleChoice, handledLine: HandledStapleLine? = nil) {
        Task {
            let saved = await ledger.change(key:"recall-\(item.targetID)-\(item.line.id)") { workspace in
                guard authorize() else { throw LedgerError.stalePreview }
                let quantity = choice == .needed ? try ComparisonModel.quantity(amount,unit) : nil
                try workspace.applyStaple(item,choice:choice,quantity:quantity,handledLine:handledLine,at:Date())
            }
            if saved { dismiss() }
        }
    }
}
