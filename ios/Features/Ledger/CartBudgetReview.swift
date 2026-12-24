import CoreDomain
import SwiftUI

/// The in-store sheet supplies the original adult, workspace and foreground
/// checks. The plan also requires a current paid seat and an editable trip.
struct CartBudgetReview: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let finished: () -> Void
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @State private var checkedPickup = false
    @State private var manualLimit: String?
    @FocusState private var editingLimit: Bool

    private var canEdit: Bool {
        authorize() && !model.isRecoveredCopy && model.shop?.id == shopID && pickup.canEditPrivateShoppingList(shopID)
    }

    private var paid: Bool {
        membership.model(for: household.membershipSession)?.hasPaidAccess == true
    }

    var body: some View {
        Group {
            if canEdit, let shop = model.shop, let workspace = model.sourceWorkspaceID {
                if shop.inStorePickedLines.isEmpty {
                    ContentUnavailableView(shelfText("No items picked yet"), systemImage: "basket",
                        description: Text(shelfText("Pick groceries and enter shelf prices to compare them with your limit.")))
                } else if paid, let session = household.membershipSession {
                    let revision = model.revision
                    CartBudgetPlanner(model: model, shop: shop, finished: finished) {
                        canEdit && paid && household.membershipSession == session &&
                        model.sourceWorkspaceID == workspace && model.revision == revision &&
                        model.shop?.revisionID == shop.revisionID
                    }
                    .id(revision)
                } else {
                    manualReview(shop)
                }
            } else if !pickup.ready && !checkedPickup {
                ProgressView()
            } else {
                Text(shelfText("Reopen the current shopping list to review your cart."))
            }
        }
        .privacySensitive()
        .navigationTitle(shelfText("Trim the cart")).navigationBarTitleDisplayMode(.inline)
        .task {
            if !pickup.ready { await pickup.load() }
            checkedPickup = true
        }
    }

    private func manualReview(_ shop: ShoppingLedger) -> some View {
        let cart = CartBudget(shop: shop)
        let input = Binding(get: { manualLimit ?? cart.savedLimit.map(cartAmountInput) ?? "" }, set: { manualLimit = $0 })
        return WorkingForm {
            CartLimitSection(cart: cart, shop: shop, limit: input, focused: $editingLimit)
            Section {
                Text(shelfText("Household compares lower prices and flexible picks together. You decide what stays."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                HouseholdDiscoveryLink(household: household, accessibilityID: "cartBudget.membership", origin: .cartReview)
            }
            Section(shelfText("Review one item for free")) {
                Text(shelfText("Choose an item and mark it as flexible to preview putting it back."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(cart.items) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        CartPickLabel(line: item.line, price: item.price)
                        InStoreBudgetItemLink(model: model, shop: shop, line: item.line)
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: editingLimit, title: ledgerText("Done")) { editingLimit = false }
    }
}

private struct CartPickLabel: View {
    let line: ShoppingLine
    let price: Money?
    var body: some View {
        ShopValuePair {
            Text(verbatim: line.name).font(.headline)
            if let price {
                Text(moneyText(price)).font(.headline).monospacedDigit()
            } else {
                Text(shoppingText("Excluded from subtotal")).font(.subheadline).foregroundStyle(Theme.warning)
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

private struct CartBudgetPlanner: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let cart: CartBudget
    let finished: () -> Void
    let authorized: @MainActor () -> Bool
    @State private var limit: String
    @State private var options: [UUID: CartBudget.Option]
    @State private var editing: CartBudget.Item?
    @State private var reviewing = false
    @FocusState private var focused: Bool

    init(model: LedgerModel, shop: ShoppingLedger, finished: @escaping () -> Void,
         authorized: @escaping @MainActor () -> Bool) {
        let cart = CartBudget(shop: shop)
        self.model = model
        self.shop = shop
        self.cart = cart
        self.finished = finished
        self.authorized = authorized
        _limit = State(initialValue: cart.savedLimit.map(cartAmountInput) ?? "")
        _options = State(initialValue: model.sourceWorkspaceID.map { cart.initialOptions(in: model.workspace, workspaceID: $0) } ?? [:])
    }

    private var proposal: CartBudgetPlan? {
        guard let cap = try? ComparisonModel.money(cartNumber(limit), currency: shop.basis.currency) else { return nil }
        return try? cart.plan(limit: cap, options: options)
    }

    var body: some View {
        let current = proposal
        WorkingForm {
            CartLimitSection(cart: cart, shop: shop, limit: $limit, focused: $focused)
            CartUnresolvedPrices(cart: cart)
            Section(shelfText("What can change")) {
                Text(shelfText("Keep essentials locked. Pick a lower price or let an item wait. Dinner ingredients stay in the cart."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(cart.items.filter { $0.price != nil }) { item in
                    itemRow(item)
                }
            }
            if model.needsListSaveRecovery { LedgerSaveStatus(model: model, showsLastSave: false) }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !focused, let current, !current.changes.isEmpty {
                Button(shelfFormat("Review changes · %lld", Int64(current.changes.count))) { reviewing = true }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("cartBudget.review")
                    .disabled(model.saving || model.hasPendingSave || !authorized())
                    .padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
        .keyboardDoneAction(visible: focused, title: ledgerText("Done")) { focused = false }
        .sheet(item: $editing) { item in
            NavigationStack {
                if authorized() {
                    CartAlternativeEditor(item: item, current: options[item.id], offer: savedOffer(for: item)) { option in
                        if authorized() { options[item.id] = option }
                    }
                }
            }.privacySensitive()
        }
        .navigationDestination(isPresented: $reviewing) {
            if let current, authorized() {
                CartBudgetApproval(model: model, plan: current, shopID: shop.id, authorized: authorized, finished: finished)
            }
        }
    }

    private func itemRow(_ item: CartBudget.Item) -> some View {
        let option = options[item.id]
        return VStack(alignment: .leading, spacing: 4) {
            CartPickLabel(line: item.line, price: item.price)
            if let amount = shop.pricedPickQuantity(item.line) {
                Text(verbatim: amount).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            ForEach(Array(item.dinners.enumerated()), id: \.offset) { _, name in
                Text(shelfFormat("Needed for %@", name)).font(.footnote).foregroundStyle(Theme.secondary)
            }
            if item.protected {
                Label(shelfText("Protected pick"), systemImage: "lock.fill").font(.subheadline)
            } else if item.canChange {
                Menu {
                    Button { options[item.id] = nil } label: {
                        Label(shelfText("Keep this pick"), systemImage: "lock")
                    }
                    if item.canWait {
                        Button { options[item.id] = .later } label: {
                            Label(shelfText("Can wait until next trip"), systemImage: "clock")
                        }
                    }
                    Button { focused = false; editing = item } label: {
                        Label(shelfText("Compare a lower price"), systemImage: "tag")
                    }
                } label: {
                    HStack(spacing: 7) {
                        if let option, let change = try? item.change(for: option) {
                            Label(cartChangeLabel(change), systemImage: option == .later ? "clock" : "tag")
                        } else {
                            Label(shelfText("Keep this pick"), systemImage: "lock")
                        }
                        Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityHint(Text(verbatim: item.line.name))
                .accessibilityIdentifier("cartBudget.option.\(item.id)")
            }
        }
    }

    private func savedOffer(for item: CartBudget.Item) -> PackOffer? {
        guard let workspace = model.sourceWorkspaceID,
              let selection = try? model.workspace.currentPackSelection(shopID: shop.id, lineID: item.id, workspaceID: workspace),
              !selection.isNoPurchase else { return nil }
        return selection.selectedOffer
    }
}

private func allListPricesRecorded(_ shop: ShoppingLedger?, cart: CartBudget) -> Bool {
    guard let shop, cart.fees != nil, cart.subtotal.priced == cart.subtotal.picked else { return false }
    return shop.purchaseReviewLines.allSatisfy { $0.isChecked || shop.isLeftForNextTrip($0) }
}

private struct CartLimitSection: View {
    let cart: CartBudget
    let shop: ShoppingLedger
    @Binding var limit: String
    let focused: FocusState<Bool>.Binding

    private var gap: Money? {
        guard let value = try? ComparisonModel.money(cartNumber(limit), currency: cart.subtotal.total.currency) else { return nil }
        return try? cart.knownGap(limit: value)
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                Text(pickedSubtotalText(cart.subtotal)).marketJournalTitle(.title2).monospacedDigit()
                CartCharges(cart: cart)
                if let gap, cart.subtotal.priced > 0 {
                    Divider()
                    if gap.minorUnits > 0 {
                        Label(shelfFormat("%@ over the limit so far", moneyText(gap)), systemImage: "cart.badge.minus")
                            .foregroundStyle(Theme.warning)
                    } else if allListPricesRecorded(shop, cart: cart) {
                        Text(shelfText("Known costs are within this limit.")).foregroundStyle(Theme.action)
                    } else {
                        Text(listCostText("Only confirmed costs count toward this comparison.")).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true).shopPaper().listRowInsets(EdgeInsets())
            WorkingField(shelfFormat("Cart limit (%@)", cart.subtotal.total.currency.rawValue), onTitleTap: { focused.wrappedValue = true }) {
                TextField("", text: $limit).textFieldStyle(WorkingInputStyle()).keyboardType(.decimalPad)
                    .focused(focused).accessibilityIdentifier("cartBudget.limit")
            }
            if !limit.isEmpty && gap == nil {
                Text(shelfText("Enter a valid limit with up to two decimal places.")).foregroundStyle(Theme.warning)
            }
        } footer: {
            Text(shelfText("This review leaves your saved spending cap unchanged."))
        }
    }
}

private struct CartCharges: View {
    let cart: CartBudget
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let reserve = cart.reserve {
                Text(dinnerFormat("Reserve recorded separately: %@", moneyText(reserve)))
            }
            if let fees = cart.fees {
                LabeledContent(shelfText("Known fees"), value: moneyText(fees))
            } else { Text(shelfText("Fees unknown.")) }
            Text(shelfText("Tax and groceries still to pick are separate."))
        }.font(.footnote).monospacedDigit().foregroundStyle(Theme.secondary)
    }
}

private struct CartUnresolvedPrices: View {
    let cart: CartBudget
    var body: some View {
        let unknown = cart.items.filter { $0.price == nil }
        if !unknown.isEmpty {
            Section {
                ForEach(unknown) { item in
                    Label(item.line.name, systemImage: "questionmark.circle").foregroundStyle(Theme.warning)
                }
            } header: {
                Text(shelfText("Prices still unknown"))
            } footer: {
                Text(shelfText("These picks are excluded. Enter or confirm each price in Picked items before relying on the estimate."))
            }
        }
    }
}

private func cartNumber(_ text: String) -> String {
    text.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
}

private func cartAmountInput(_ amount: Money) -> String {
    NSDecimalNumber(decimal: Decimal(amount.minorUnits) / 100).stringValue
        .replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
}

private func cartChangeLabel(_ change: CartBudget.Change) -> String {
    if case let .pack(size, _) = change.option, let count = change.packs, let total = change.total {
        return shelfFormat("%lld × %@ · %@", count, ledgerQuantity(size), moneyText(total))
    }
    if let total = change.total { return shelfFormat("Same amount · %@", moneyText(total)) }
    return shelfText("Can wait until next trip")
}

private struct CartAlternativeEditor: View {
    let item: CartBudget.Item
    let offer: PackOffer?
    let accept: (CartBudget.Option) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pack: Bool
    @State private var size: String
    @State private var unit: UnitOfMeasure
    @State private var price: String
    private enum Field { case price, size }
    @FocusState private var focus: Field?

    init(item: CartBudget.Item, current: CartBudget.Option?, offer: PackOffer?, accept: @escaping (CartBudget.Option) -> Void) {
        self.item = item
        self.offer = offer
        self.accept = accept
        var amount: Money?
        var quantity: Quantity?
        switch current {
        case .sameAmount(let total): amount = total
        case let .pack(size, rate): amount = rate; quantity = size
        default: break
        }
        _price = State(initialValue: amount.map(cartAmountInput) ?? "")
        _size = State(initialValue: quantity?.amount.description ?? "")
        _unit = State(initialValue: quantity?.unit ?? item.quantity?.unit ?? .count)
        _pack = State(initialValue: quantity != nil)
    }

    private var change: CartBudget.Change? {
        guard let currency = item.price?.currency,
              let value = try? ComparisonModel.money(cartNumber(price), currency: currency) else { return nil }
        if pack {
            guard let quantity = try? ComparisonModel.quantity(cartNumber(size), unit) else { return nil }
            return try? item.change(for: .pack(size: quantity, rate: value))
        }
        return try? item.change(for: .sameAmount(value))
    }

    var body: some View {
        WorkingForm {
            Section {
                CartPickLabel(line: item.line, price: item.price)
                if let quantity = item.quantity { Text(shelfFormat("Picked · %@", ledgerQuantity(quantity))) }
                Text(shelfText("Use the same food. Check the amount and any discounts at the shelf."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            Section {
                if item.canChangePack {
                    Toggle(shelfText("Different pack size"), isOn: Binding(get: { pack }, set: {
                        pack = $0; price = ""; focus = nil
                    })).accessibilityIdentifier("cartBudget.pack")
                    if let offer, let quantity = offer.usableQuantity, let rate = offer.price,
                       (try? item.change(for: .pack(size: quantity, rate: rate))) != nil {
                        Button(shelfFormat("Check saved pack · %@ for %@", ledgerQuantity(quantity), moneyText(rate))) {
                            pack = true
                            size = quantity.amount.description
                            unit = quantity.unit
                            price = cartAmountInput(rate)
                        }
                    }
                }
                if pack {
                    WorkingField(shelfText("Usable amount per pack"), onTitleTap: { focus = .size }) {
                        TextField("", text: $size).textFieldStyle(WorkingInputStyle()).keyboardType(.decimalPad)
                            .focused($focus, equals: .size).accessibilityIdentifier("cartBudget.size")
                    }
                    Picker(shelfText("Unit"), selection: $unit) {
                        ForEach(UnitOfMeasure.allCases.filter { $0.dimension == item.quantity?.unit.dimension }, id: \.self) { unit in
                            Text(unit.displayName).tag(unit)
                        }
                    }
                }
                if let currency = item.price?.currency {
                    let title = pack ? shelfFormat("Price per pack (%@)", currency.rawValue) : shelfFormat("New line total (%@)", currency.rawValue)
                    WorkingField(title, onTitleTap: { focus = .price }) {
                        TextField("", text: $price).textFieldStyle(WorkingInputStyle()).keyboardType(.decimalPad)
                            .focused($focus, equals: .price).accessibilityIdentifier("cartBudget.price")
                    }
                }
            }
            Section {
                if let change {
                    Text(cartChangeLabel(change)).font(.headline).monospacedDigit()
                    Text(shelfFormat("Lower by %@", moneyText(change.reduction))).foregroundStyle(Theme.action)
                    Button(shelfText("Use this price in the review")) { accept(change.option); dismiss() }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("cartBudget.acceptPrice")
                } else if !price.isEmpty {
                    Text(shelfText("Check the size and price. The total for the full amount must be lower."))
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .navigationTitle(shelfText("Compare a lower price")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
        .keyboardDoneAction(visible: focus != nil, title: ledgerText("Done")) { focus = nil }
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct CartBudgetApproval: View {
    @ObservedObject var model: LedgerModel
    let plan: CartBudgetPlan
    let shopID: UUID
    let authorized: @MainActor () -> Bool
    let finished: () -> Void
    @State private var saveKey = "cart-budget-\(UUID())"

    var body: some View {
        WorkingForm {
            Section {
                VStack(alignment: .leading, spacing: 7) {
                    if plan.source.subtotal.priced < plan.source.subtotal.picked &&
                        plan.changes.filter({ $0.option == .later }).count == plan.source.subtotal.priced {
                        Text(shopText("After putting it back · Subtotal unknown")).marketJournalTitle(.title2)
                    } else {
                        Text(shelfFormat("Known item subtotal · %@ → %@", moneyText(plan.source.subtotal.total), moneyText(plan.after)))
                            .marketJournalTitle(.title2)
                    }
                    LabeledContent(shelfText("Lower prices"), value: moneyText(plan.lowerPrices))
                    LabeledContent(shelfText("Left for next trip"), value: moneyText(plan.deferred))
                    Divider()
                    LabeledContent(shelfText("Cart limit"), value: moneyText(plan.limit))
                    CartCharges(cart: plan.source)
                    if plan.remainingGap.minorUnits > 0 {
                        Label(shelfFormat("Still %@ over", moneyText(plan.remainingGap)), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Theme.warning)
                    } else if allListPricesRecorded(model.shop, cart: plan.source) {
                        Label(shelfText("Known costs are within this limit."), systemImage: "checkmark.circle")
                            .foregroundStyle(Theme.action)
                    } else {
                        Text(listCostText("Only confirmed costs count toward this comparison.")).foregroundStyle(Theme.secondary)
                    }
                }
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                .shopPaper().listRowInsets(EdgeInsets()).accessibilityIdentifier("cartBudget.summary")
            }
            CartUnresolvedPrices(cart: plan.source)
            Section(shelfText("Changes to make")) {
                ForEach(plan.changes) { change in
                    VStack(alignment: .leading, spacing: 5) {
                        CartPickLabel(line: change.item.line, price: change.item.price)
                        Label(cartChangeLabel(change), systemImage: change.option == .later ? "clock" : "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.action)
                        if case let .pack(_, rate) = change.option {
                            Text(shelfFormat("%@ per pack", moneyText(rate))).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
            Section {
                Text(shelfText("Make these changes in your cart first. Items left for later stay on your list. You can undo each change in Item details."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(shelfText("I made these changes")) {
                    Task {
                        guard authorized() else { return }
                        if await model.editShop(key: saveKey, shopID: shopID, authorize: authorized, { shop in
                            try shop.applyCartBudgetPlan(plan)
                        }) { finished() }
                    }
                }
                .buttonStyle(PrimaryAction()).accessibilityIdentifier("cartBudget.apply")
                .disabled(!authorized() || model.saving || model.hasPendingSave)
                if model.needsListSaveRecovery {
                    LedgerSaveStatus(model: model, showsLastSave: false, onRetried: finished, expectedSaveKey: saveKey)
                }
            }
        }
        .navigationTitle(shelfText("Review cart changes")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}
