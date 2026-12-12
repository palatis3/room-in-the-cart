import CoreDomain
import SwiftUI

func shelfText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "InStoreBudget")
}

func shelfFormat(_ key: String, _ args: CVarArg...) -> String {
    String(format: shelfText(key), locale: .current, arguments: args)
}

extension ShoppingLedger {
    /// A price applies to the cumulative pick, even when part of the order is still outstanding.
    func pricedPickQuantity(_ line: ShoppingLine) -> String? {
        if let packages = packagePickSummary(line) { return packages }
        guard let picked = try? pickedQuantity(forLineID: line.id) else { return nil }
        if !line.isChecked, let requested = try? quantity(forLineID: line.id),
           let remaining = try? outstandingQuantity(forLineID: line.id) {
            return tripFormat("%@ of %@ picked · %@ still needed", ledgerQuantity(picked),
                              ledgerQuantity(requested), ledgerQuantity(remaining))
        }
        return shelfFormat("Picked · %@", ledgerQuantity(picked))
    }
}

extension PickedShelfPrice {
    /// A weight rate already specifies a physical quantity. A per-pack count alone
    /// cannot establish what that pack contains.
    func comparisonOffer(product: String) -> ShelfPriceOffer? {
        guard unit.dimension == .mass else { return nil }
        let basis = Quantity(amount: .one, unit: unit, originalLiteral: "")
        return ShelfPriceOffer(product: product, variant: "", pack: .init(perPackage: basis),
                              amountMinor: rate.minorUnits, currency: rate.currency.rawValue, eligibility: "", tax: nil)
    }

    /// Price entry asks for a measurement in the rate's unit. An imported record can use a different weight unit.
    func editableMeasurement(locale: Locale) -> String {
        guard let measured, let exact = try? measured.converted(to: unit) else { return "" }
        let original = measured.originalLiteral
        let canonical = original.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        if measured.unit == unit, (try? ComparisonModel.quantity(canonical, unit))?.amount == exact {
            return original
        }
        return exact.description
    }
}

private enum PickPriceMode: String, CaseIterable {
    case total, pack, weight
    var label: String {
        switch self {
        case .total: shelfText("Whole line")
        case .pack: shelfText("Per pack")
        case .weight: shelfText("By weight")
        }
    }
}

struct InStorePriceEditor: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    let createList: (String, Currency) -> Void
    private let originalShelf: PickedShelfPrice?
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    private enum Field: Hashable { case amount, measurement, discount }
    @FocusState private var field: Field?
    @State private var mode: PickPriceMode
    @State private var amount: String
    @State private var discount: String
    @State private var measurement: String
    @State private var unit: UnitOfMeasure
    @State private var membership: Bool
    @State private var weighted: Bool
    @State private var confirmed: Bool
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var priceAccess
    @State private var showingNewList = false
    @State private var comparing = false
    @State private var comparisonDate = Date()
    @State private var enteredRate = false
    @State private var revision: UUID

    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine, createList: @escaping (String, Currency) -> Void) {
        self.model = model
        self.shop = shop
        self.line = line
        self.createList = createList
        _revision = State(initialValue: shop.revisionID)
        let price = shop.priceForCurrentPick(lineID: line.id)
        let shelf = price?.shelf
        originalShelf = shelf
        _mode = State(initialValue: shelf.map { $0.unit == .count ? .pack : .weight } ?? .total)
        _amount = State(initialValue: (shelf?.rate ?? price?.total).map { (Decimal($0.minorUnits) / 100).description } ?? "")
        _discount = State(initialValue: price?.discount.map { (Decimal($0.minorUnits) / 100).description } ?? "")
        _measurement = State(initialValue: shelf?.editableMeasurement(locale: .current) ?? "")
        _unit = State(initialValue: shelf.flatMap { $0.unit.dimension == .mass ? $0.unit : nil } ?? .pound)
        _membership = State(initialValue: price?.membership ?? false)
        _weighted = State(initialValue: price?.weighted ?? false)
        _confirmed = State(initialValue: price?.conditionsConfirmed ?? false)
    }

    private struct Entry {
        let total: Money?
        let shelf: PickedShelfPrice?
        let discount: Money?
        let net: Money?
    }

    private var needsConfirmation: Bool { membership || mode == .total && weighted }

    private func entry(ignoringDiscount: Bool = false) throws -> Entry {
        let separator = Locale.current.decimalSeparator ?? "."
        let value = try ComparisonModel.money(amount.replacingOccurrences(of: separator, with: "."), currency: shop.basis.currency)
        if let value, !(0...1_000_000_000).contains(value.minorUnits) { throw LedgerError.invalid("pickedPrice") }
        let reduction = try ComparisonModel.money(
            ignoringDiscount ? "" : discount.replacingOccurrences(of: separator, with: "."), currency: shop.basis.currency)
        guard mode != .total else {
            return try Entry(total: value, shelf: nil, discount: reduction,
                             net: PickedLinePrice.netPrice(total: value, discount: reduction))
        }
        guard let value else { throw LedgerError.invalid("shelfRate") }
        let basis = mode == .pack ? UnitOfMeasure.count : unit
        let literal = measurement.trimmingCharacters(in: .whitespacesAndNewlines)
        let measured: Quantity?
        if let originalShelf, originalShelf.unit == basis, literal == originalShelf.editableMeasurement(locale: .current) {
            measured = originalShelf.measured
        } else {
            let parsed = try ComparisonModel.quantity(literal.replacingOccurrences(of: separator, with: "."), basis)
            measured = parsed.map { Quantity(amount: $0.amount, unit: basis, originalLiteral: literal) }
        }
        let shelf = PickedShelfPrice(rate: value, unit: basis, measured: measured)
        let total = try shelf.lineTotal()
        return try Entry(total: total, shelf: shelf, discount: reduction,
                         net: PickedLinePrice.netPrice(total: total, discount: reduction))
    }

    var body: some View {
        if showingNewList {
            LedgerNewShopView(model: model, namingShoppingList: true,
                              currencyList: .init(currency: alternateCurrency,
                                                  cancel: { showingNewList = false }, submit: createList),
                              authorize: { authorize() && model.shop?.id == shop.id })
        } else {
            priceForm
        }
    }

    private var priceForm: some View {
        let draft = try? entry()
        return WorkingForm {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: line.name).marketJournalTitle(.title2)
                    if let quantity = shop.pricedPickQuantity(line) {
                        Text(verbatim: quantity).font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Picker(shelfText("Price basis"), selection: $mode) {
                    ForEach(PickPriceMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }.accessibilityIdentifier("inStorePriceBasis")
                if mode == .weight {
                    Picker(shelfText("Price per"), selection: $unit) {
                        ForEach([UnitOfMeasure.pound, .ounce, .kilogram, .gram], id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
                priceInput(amountLabel, text: $amount, field: .amount, id: "inStoreAmount")
                if mode != .total {
                    let label = mode == .pack ? shelfText("Packs picked") : shelfFormat("Measured weight (%@)", unit.displayName)
                    priceInput(label, text: $measurement, field: .measurement, id: "inStoreMeasuredAmount")
                } else {
                    Toggle(shoppingText("Sold by weight"), isOn: $weighted)
                }
                priceInput(shelfFormat("Confirmed discount to subtract (%@, optional)", shop.basis.currency.rawValue),
                           text: $discount, field: .discount, id: "inStoreDiscount")
                if line.pinnedCoupon != nil {
                    Text(shopText("A pinned coupon won’t change the price. Enter the discount once for the whole line."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                Toggle(shoppingText("Member price"), isOn: $membership)
                if needsConfirmation {
                    Toggle(shoppingText("I confirmed the applicable total"), isOn: $confirmed)
                }
                priceReview(draft)
            }
            if authorize(), model.shop?.revisionID == revision, priceAccess?.authorized() == true,
               enteredRate, mode == .weight, !membership, discount.isEmpty, line.pinnedCoupon == nil,
               let offer = draft?.shelf?.comparisonOffer(product: line.name) {
                Button {
                    field = nil
                    comparisonDate = Date()
                    comparing = true
                } label: {
                    ShopActionLabel(pantryText("Compare with my last purchase"), systemImage: "clock.arrow.circlepath")
                }.accessibilityIdentifier("inStorePrice.comparePurchase")
                .sheet(isPresented: $comparing) {
                    NavigationStack {
                        Group {
                            if authorize(), model.shop?.revisionID == revision, priceAccess?.authorized() == true {
                                PickedPriceComparison(pickup: pickup, offer: offer, store: shop.currentStop.name, asOf: comparisonDate)
                                    .id(pickup.pantrySnapshot?.state.revision)
                            } else { Text(pantryText("Private price history is unavailable.")) }
                        }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Done")) { comparing = false } } }
                    }
                }
            }
            if model.hasPendingSave || model.error != nil {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { dismiss() })
            }
            Button(saveTitle(draft), action: savePrice)
                .buttonStyle(PrimaryAction())
                .disabled(draft == nil || model.hasPendingSave || model.saving)
            Section { currencyButton }
        }
        .privacySensitive()
        .navigationTitle(shoppingText("Picked item price")).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) { keyboardActions }
        .onChange(of: mode) { _, _ in amount = ""; measurement = ""; discount = ""; confirmed = false }
        .onChange(of: discount) { _, _ in confirmed = false }
        .onChange(of: membership) { _, _ in confirmed = false }
        .onChange(of: weighted) { _, _ in confirmed = false }
        .onChange(of: amount) { _, _ in confirmed = false; enteredRate = true }
        .onChange(of: measurement) { _, _ in confirmed = false }
        .onChange(of: unit) { _, _ in amount = ""; measurement = ""; confirmed = false }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
    }

    private var currencyButton: some View {
        let current = shelfFormat("List currency · %@", shop.basis.currency.rawValue)
        let other = shelfFormat("Start a list in %@", alternateCurrency.rawValue)
        return Button {
            field = nil
            showingNewList = true
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(current).foregroundStyle(Theme.secondary).fixedSize()
                    Spacer(minLength: 8)
                    Text(other).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(current).foregroundStyle(Theme.secondary)
                    Text(other)
                }
            }
            .font(.subheadline).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(other).accessibilityValue(current)
        .accessibilityIdentifier("inStorePrice.otherCurrency")
        .disabled(model.saving || model.hasPendingSave)
    }

    private func priceInput(_ title: String, text: Binding<String>, field target: Field, id: String) -> some View {
        WorkingField(title, onTitleTap: { field = target }) {
            TextField(title, text: text, prompt: Text(verbatim: ""))
                .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                .keyboardType(target == .measurement && mode == .pack ? .numberPad : .decimalPad)
                .focused($field, equals: target).accessibilityIdentifier(id)
        }
    }

    @ViewBuilder private func priceReview(_ draft: Entry?) -> some View {
        if let draft, let net = draft.net {
            VStack(alignment: .leading, spacing: 5) {
                if let discount = draft.discount, let total = draft.total {
                    Text(shopFormat("Before discount · %@", moneyText(total)))
                    Text(shelfFormat("Line discount · %@", moneyText(discount)))
                    Divider()
                }
                Text(shelfFormat("Picked line total · %@", moneyText(net)))
                    .font(.headline).foregroundStyle(Theme.ink)
                if needsConfirmation && !confirmed {
                    Text(shopText("Excluded from the subtotal until you confirm the total."))
                        .foregroundStyle(Theme.warning)
                } else {
                    Text(shopText("Included in the basket estimate when saved."))
                }
            }
            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .shopPaper()
        } else if !discount.isEmpty, (try? entry(ignoringDiscount: true)) != nil {
            Text(shelfText("Enter a discount that fits within the picked line price.")).foregroundStyle(Theme.error)
        } else if mode != .total && amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Text(shopText("Enter the shelf price first.")).font(.footnote).foregroundStyle(Theme.secondary)
        } else if draft == nil {
            Text(shelfText("Check the shelf price and picked amount. Use a whole number for packs."))
                .foregroundStyle(Theme.error)
        } else {
            Text(mode == .total ? shoppingText("Enter the total for all packs or the weighed amount. Leave blank for unknown.")
                 : shelfText("This pick stays unpriced until you enter the measured amount."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    private func saveTitle(_ draft: Entry?) -> String {
        guard let draft, draft.net == nil else { return shoppingText("Save price") }
        return draft.shelf == nil ? shopText("Save as unpriced") : shopText("Save unit price only")
    }

    @ViewBuilder private var keyboardActions: some View {
        if field != nil {
            HStack {
                if field == .amount, mode == .total, !membership, !weighted,
                   discount.isEmpty, line.pinnedCoupon == nil, let total = try? entry().total {
                    let title = shelfFormat("Save total %@", moneyText(total))
                    Button(action: savePrice) {
                        ViewThatFits(in: .horizontal) {
                            Text(title).fixedSize()
                            Text(shelfText("Save total"))
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel(title)
                    .disabled(model.hasPendingSave || model.saving)
                    .accessibilityIdentifier("inStoreSaveLineTotal")
                } else if field == .amount, mode != .total {
                    Button { field = .measurement } label: {
                        Text(mode == .pack ? shelfText("Packs picked") : shelfText("Measured weight"))
                            .frame(minHeight: 44)
                    }
                }
                Spacer(minLength: 4)
                Button { field = nil } label: {
                    Image(systemName: "keyboard.chevron.compact.down").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(quickGroceryText("Dismiss keyboard"))
                .accessibilityIdentifier("inStoreAmountDone")
            }
            .font(.body.weight(.semibold)).padding(.horizontal).background(.bar)
        }
    }

    private func savePrice() {
        guard authorize(), !model.saving, !model.hasPendingSave, let value = try? entry() else { return }
        let isWeighted = mode == .weight || mode == .total && weighted
        let conditionsConfirmed = confirmed || mode == .weight && !membership && value.total != nil
        Task {
            if await model.editShop(key: "picked-price-\(line.id)", shopID: shop.id, authorize: authorize, { current in
                guard model.workspace.selectedShopID == shop.id, current.basis.currency == shop.basis.currency else { throw LedgerError.stalePreview }
                try current.recordPickedPrice(lineID: line.id, expectedRevision: revision, total: value.total,
                    membership: membership, weighted: isWeighted, conditionsConfirmed: conditionsConfirmed,
                    shelf: value.shelf, discount: value.discount)
            }) { dismiss() }
        }
    }

    private var alternateCurrency: Currency { shop.basis.currency == .usd ? .mxn : .usd }

    private var amountLabel: String {
        switch mode {
        case .total: shoppingFormat("Total for this picked amount (%@)", shop.basis.currency.rawValue)
        case .pack: shelfFormat("Price per pack (%@)", shop.basis.currency.rawValue)
        case .weight: shelfFormat("Price per %@ (%@)", unit.comparisonLabel(for: .one), shop.basis.currency.rawValue)
        }
    }
}


enum PickedPriceReader {
    case opening, unavailable, ready(PantryModel)

    @MainActor mutating func open(authorized: Bool, makePantry: () -> PantryModel?) {
        guard authorized, let pantry = makePantry() else { self = .unavailable; return }
        self = .ready(pantry)
    }
}

private struct PickedPriceComparison: View {
    @ObservedObject var pickup: PickupModel
    let offer: ShelfPriceOffer
    let store: String
    let asOf: Date
    @Environment(\.pantryDigestAccess) private var access
    @State private var reader = PickedPriceReader.opening

    private func openReader() {
        reader.open(authorized: access?.authorized() == true, makePantry: pickup.makePantryModel)
    }

    var body: some View {
        WorkingForm {
            if access?.authorized() == true {
                Text(verbatim: offer.product).font(.headline)
                switch reader {
                case .opening: ProgressView(pantryText("Looking up paid prices"))
                case .unavailable:
                    Text(pantryText("Private price history is unavailable."))
                    Button(pantryText("Try again"), action: openReader)
                        .accessibilityIdentifier("inStorePrice.retryComparison")
                case .ready(let pantry):
                    ShelfPaidPriceView(model: pantry, offer: offer, asOf: asOf, store: store)
                }
            }
        }
        .task { openReader() }
        .navigationTitle(pantryText("Compare with my last purchase"))
        .privacySensitive()
    }
}
