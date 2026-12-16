import CoreDomain
import LocalStore
import SwiftUI

/// A saved purchase supplies the identities, including row IDs reconciled during a rescan.
struct SavedCouponReceipt {
    let header: ReviewedReceiptHeader
    let rows: [ReviewedReceiptDecision]
    let pickupIDs: Set<UUID>

    func permits(shop: ShoppingLedger) -> Bool {
        header.currencyCode == shop.basis.currency.rawValue && (pickupIDs.isEmpty || pickupIDs.contains(shop.id))
    }

    var products: [ReviewedReceiptDecision] {
        rows.filter { row in
            guard [.stored, .keptSome, .linked, .eaten].contains(row.kind),
                  !CouponReceiptEvidence.isDiscountLine(row.original) else { return false }
            let kind = ReceiptPrintedEvidence(.init(originalText: row.original), knownStorage: [:]).kind
            return kind != .adjustment && kind != .date
        }
    }

    var discounts: [ReviewedReceiptDecision] {
        guard let currency = Currency(rawValue: header.currencyCode) else { return [] }
        return rows.filter { $0.kind == .chargeOrReturn && CouponReceiptEvidence.isDiscountLine($0.original, currency: currency) }
    }

    func evidence(itemID: UUID?, day: MealDay, check: CouponPackCheck,
                  discount: CouponReceiptEvidence.Discount) -> CouponReceiptEvidence? {
        guard let item = products.first(where: { $0.id == itemID }) else { return nil }
        if case .printed(let id, let wording, let amount) = discount {
            guard amount.currency.rawValue == header.currencyCode, id != item.id,
                  discounts.contains(where: { $0.id == id && $0.original == wording }),
                  CouponReceiptEvidence.shows(amount: amount, in: wording) else { return nil }
        }
        return CouponReceiptEvidence(receiptID: header.id, itemLineID: item.id, itemWording: item.original,
                                     day: day, check: check, discount: discount)
    }

    @MainActor static func load(header: ReviewedReceiptHeader, from pantry: PantryModel,
                                authorize: @MainActor () -> Bool) async throws -> Self {
        var rows: [ReviewedReceiptDecision] = []
        var cursor: UUID?
        repeat {
            guard !Task.isCancelled, authorize() else { throw PantryReceiptError.stale }
            let page = try await pantry.reviewedReceiptDecisions(header.id, after: cursor)
            guard authorize() else { throw PantryReceiptError.stale }
            rows += page
            cursor = page.count == 50 ? page.last?.id : nil
        } while cursor != nil
        guard !rows.isEmpty else { throw PantryReceiptError.stale }
        // Stock evidence can carry the originating shopping list across a later visit from history.
        let acquired = Set(rows.filter { $0.lotID != nil }.map(\.id))
        var pickups = Set<UUID>()
        if !acquired.isEmpty {
            repeat {
                guard !Task.isCancelled, authorize() else { throw PantryReceiptError.stale }
                let page = try await pantry.receiptHistory(after: cursor, receiptID: header.id)
                guard authorize() else { throw PantryReceiptError.stale }
                for fact in page where acquired.contains(fact.lineID) {
                    if let pickup = fact.savedPickup { pickups.insert(pickup.id) }
                }
                cursor = page.count == 30 ? page.last?.id : nil
            } while cursor != nil
        }
        return Self(header: header, rows: rows.sorted { $0.ordinal < $1.ordinal }, pickupIDs: pickups)
    }
}

struct ReceiptCouponReviewLink: View {
    enum Source {
        case draftTerms
        case purchase(PantryModel, ReviewedReceiptHeader)

        func couponLines(in shop: ShoppingLedger, pickupID: UUID?) -> [ShoppingLine] {
            guard pickupID == nil || pickupID == shop.id else { return [] }
            return shop.lines.filter { line in
                guard !line.isTrashed, let coupon = line.pinnedCoupon else { return false }
                if !line.isHandled { return true }
                // After handling a grocery, only its own purchase can open the missing discount.
                guard case .purchase(_, let header) = self else { return false }
                return coupon.missingQualifyingDiscount && coupon.receipt?.receiptID == header.id
            }
        }
    }
    let source: Source
    let pickupID: UUID?
    let authorize: @MainActor () -> Bool
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @State private var reviewing = false

    private var readOnly: Bool {
        if case .draftTerms = source { return true }
        return false
    }

    var body: some View {
        if authorize(), scene == .active, UIApplication.shared.isProtectedDataAvailable,
           child?.presented != true, household.projection?.grantId == nil,
           CapturePrivateIdentity.current(access: access, household: household) != nil,
           ledger.ready, !ledger.hasPendingLedgerDeletion,
           ledger.workspace.shops.contains(where: { !source.couponLines(in: $0, pickupID: pickupID).isEmpty }) {
            Button {
                reviewing = true
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    PantryRouteLabel(shelfText(readOnly ? "Pinned coupon terms" : "Review pinned coupons"), systemImage: "tag")
                    if readOnly, let first = ledger.workspace.shops.lazy.compactMap({ source.couponLines(in: $0, pickupID: pickupID).first }).first,
                       let pin = first.pinnedCoupon {
                        Text(verbatim: first.name).font(.headline)
                        Text(couponTermsLabel(pin.terms) + " · " + shelfFormat("Valid through %@", ledgerMealDay(pin.terms.validThrough)))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier(readOnly ? "receipt.couponTerms" : "receipt.reviewCoupons")
            .sheet(isPresented: $reviewing) {
                PrivateShoppingSheet(model: ledger) {
                    ReceiptCouponList(model: ledger, source: source, pickupID: pickupID, receiptAuthorized: authorize)
                }
            }
        }
    }
}

private struct ReceiptCouponList: View {
    @ObservedObject var model: LedgerModel
    let source: ReceiptCouponReviewLink.Source
    let pickupID: UUID?
    let receiptAuthorized: @MainActor () -> Bool
    @Environment(\.shoppingListAuthorization) private var privateAuthorized
    @Environment(\.dismiss) private var dismiss
    @State private var saved: SavedCouponReceipt?
    @State private var failed = false

    private func authorized() -> Bool { receiptAuthorized() && privateAuthorized() }

    var body: some View {
        JournalList {
            if authorized() {
                switch source {
                case .draftTerms:
                    HistoryPanel(shelfText("Before you save the receipt"),
                                 detail: shelfText("Select the purchased item and include its printed coupon line. Save the receipt, then review the discount."),
                                 pose: .search, tint: DinnerTint.honey)
                case .purchase(_, let header):
                    ReviewedReceiptHeading(header: header)
                    if failed {
                        Button { Task { await load() } } label: {
                            ShopActionLabel(putawayText("Could not load receipt decisions.") + " " + pantryText("Retry"),
                                            systemImage: "arrow.clockwise")
                        }
                    } else if let saved {
                        if saved.products.isEmpty {
                            Text(shelfText("This purchase has no saved item line to check against a coupon."))
                                .font(.callout).foregroundStyle(Theme.secondary)
                        } else if !model.workspace.shops.contains(where: { saved.permits(shop: $0) && !source.couponLines(in: $0, pickupID: pickupID).isEmpty }) {
                            Text(shelfText("No pinned coupons match this purchase’s shopping list and currency."))
                                .font(.callout).foregroundStyle(Theme.secondary)
                        }
                    } else { ProgressView() }
                }
                ForEach(model.workspace.shops) { shop in
                    let lines = source.couponLines(in: shop, pickupID: pickupID)
                    if !lines.isEmpty, saved?.permits(shop: shop) != false {
                        Section {
                            ForEach(lines) { line in
                                if let pin = line.pinnedCoupon { couponRow(shop, line, pin) }
                            }
                        } header: {
                            HistoryHeading([shop.title, shop.currentStop.name].filter { !$0.isEmpty }.joined(separator: " · "),
                                           symbol: "basket")
                        }
                    }
                }
            }
        }
        .navigationTitle(shelfText("Pinned coupon terms"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .task { await load() }
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() } } }
    }

    @ViewBuilder private func couponRow(_ shop: ShoppingLedger, _ line: ShoppingLine, _ pin: PinnedShopCoupon) -> some View {
        if !line.isHandled, case .purchase(let pantry, _) = source, let saved,
           !saved.products.isEmpty || pin.receipt != nil {
            NavigationLink {
                ReceiptCouponEditor(model: model, shop: shop, line: line, coupon: pin,
                                    pantry: pantry, saved: saved, authorize: authorized)
            } label: { terms(line, pin) }
            .accessibilityIdentifier("receipt.couponItem." + line.id.uuidString.lowercased())
        } else { terms(line, pin) }
        if let saved, pin.missingQualifyingDiscount, pin.receipt?.receiptID == saved.header.id {
            CouponRecoveryLink(model: model, shopID: shop.id, line: line, authorize: authorized)
        }
    }

    private func terms(_ line: ShoppingLine, _ pin: PinnedShopCoupon) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ShopValuePair {
                Text(verbatim: line.name).font(.headline)
                Text(pin.clipped ? shelfText("Clipped") : shelfText("To clip"))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
            }
            Text(couponTermsLabel(pin.terms))
            Text(shelfFormat("Valid through %@", ledgerMealDay(pin.terms.validThrough)))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if pin.receipt != nil {
                ReceiptPerforation()
                CouponReceiptResult(coupon: pin)
            }
        }
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
    }

    private func load() async {
        guard case .purchase(let pantry, let header) = source, authorized() else { return }
        do {
            saved = try await SavedCouponReceipt.load(header: header, from: pantry, authorize: authorized)
            failed = false
        } catch { saved = nil; failed = true }
    }
}

private struct ReceiptCouponEditor: View {
    enum DiscountEntry: Hashable { case unknown, absent, printed }
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    let coupon: PinnedShopCoupon
    let pantry: PantryModel
    let saved: SavedCouponReceipt
    let authorize: @MainActor () -> Bool
    @State private var revision: UUID
    @State private var productRow: UUID?
    @State private var discountRow: UUID?
    @State private var discount: DiscountEntry
    @State private var amount: String
    @State private var count: String
    @State private var size: CouponPackCheck.Size
    @State private var legacyPurchaseDate: Date?
    @State private var checking = false
    @State private var sourceChanged = false
    @FocusState private var field: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine, coupon: PinnedShopCoupon,
         pantry: PantryModel, saved: SavedCouponReceipt, authorize: @escaping @MainActor () -> Bool) {
        self.model = model; self.shop = shop; self.line = line; self.coupon = coupon
        self.pantry = pantry; self.saved = saved; self.authorize = authorize
        _revision = State(initialValue: shop.revisionID)
        let evidence = coupon.receipt.flatMap { $0.receiptID == saved.header.id ? $0 : nil }
        _productRow = State(initialValue: evidence?.itemLineID)
        _count = State(initialValue: evidence?.check.packCount.map(String.init) ?? "")
        _size = State(initialValue: evidence?.check.size ?? .unknown)
        switch evidence?.discount {
        case .printed(let id, _, let amount) where evidence?.savings != nil:
            _discount = State(initialValue: .printed); _discountRow = State(initialValue: id)
            _amount = State(initialValue: (Decimal(amount.minorUnits) / 100).description)
        case .absent:
            _discount = State(initialValue: .absent); _amount = State(initialValue: "")
        default:
            _discount = State(initialValue: .unknown); _amount = State(initialValue: "")
        }
    }

    private var day: MealDay? {
        let zone = coupon.terms.validThrough.timeZoneIdentifier
        if let day = saved.header.purchaseDay { return MealDay(iso8601: day, timeZoneIdentifier: zone) }
        if let legacyPurchaseDate { return try? MealDay(date: legacyPurchaseDate, timeZoneIdentifier: zone) }
        return coupon.receipt.flatMap { $0.receiptID == saved.header.id ? $0.day : nil }
    }

    private func evidence(from source: SavedCouponReceipt) -> CouponReceiptEvidence? {
        guard authorize(), source.permits(shop: shop), let day,
              let check = CouponCheckFields.check(count: count, size: size) else { return nil }
        let result: CouponReceiptEvidence.Discount
        switch discount {
        case .unknown: result = .unverified
        case .absent: result = .absent
        case .printed:
            guard let row = source.discounts.first(where: { $0.id == discountRow }),
                  let value = try? ComparisonModel.money(amount.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."), currency: shop.basis.currency)
            else { return nil }
            result = .printed(lineID: row.id, wording: row.original, amount: value)
        }
        return source.evidence(itemID: productRow, day: day, check: check, discount: result)
    }

    var body: some View {
        WorkingForm {
            if authorize() {
                Section {
                    CouponTermsSummary(coupon: coupon)
                } header: {
                    HistoryHeading(line.name, symbol: "tag")
                }
                Section { ReviewedReceiptHeading(header: saved.header) }
                if let previous = coupon.receipt, previous.receiptID != saved.header.id {
                    Text(shelfText("This coupon is linked to another purchase. Clear its receipt link to review this purchase."))
                } else if coupon.recovery != nil {
                    CouponReceiptResult(coupon: coupon)
                    Text(couponText("To correct the receipt evidence, clear the link first."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                } else {
                    if saved.header.purchaseDay == nil, coupon.receipt?.receiptID != saved.header.id {
                        let zone = TimeZone(identifier: coupon.terms.validThrough.timeZoneIdentifier) ?? .current
                        ReceiptDatePicker(title: pantryText("Purchase date"), identifier: "receipt.couponPurchaseDate",
                            date: Binding(get: { legacyPurchaseDate ?? saved.header.date }, set: { legacyPurchaseDate = $0 }))
                            .environment(\.timeZone, zone)
                        Toggle(pantryText("I checked the purchase date."), isOn: Binding(
                            get: { legacyPurchaseDate != nil },
                            set: { legacyPurchaseDate = $0 ? (legacyPurchaseDate ?? saved.header.date) : nil }))
                            .toggleStyle(LabeledRowToggleStyle())
                    }
                    itemSection
                    discountSection
                    if sourceChanged {
                        Text(shelfText("The saved receipt changed. Reopen the purchase to review its lines."))
                            .foregroundStyle(Theme.warning)
                    }
                    Button(shelfText("Save receipt coupon review")) { Task { await save() } }
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(evidence(from: saved) == nil || checking || model.saving || model.hasPendingSave)
                        .accessibilityIdentifier("receipt.couponSave")
                }
                if coupon.receipt != nil {
                    ClearCouponReceiptButton(model: model, shopID: shop.id, lineID: line.id, revision: revision,
                                             authorize: authorize, didClear: { dismiss() })
                }
                if model.error != nil || model.hasPendingSave { LedgerSaveStatus(model: model, showsLastSave: false) }
            }
        }
        .navigationTitle(shelfText("Receipt coupon"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .keyboardDoneAction(visible: field, title: pantryText("Done"), identifier: "receipt.couponKeyboardDone") { field = false }
    }

    private var itemSection: some View {
        Section {
            // These decisions preserve the printed evidence. Later price corrections live in purchase history.
            lineMenu(shelfText("Purchased item line"), rows: saved.products, selection: $productRow, id: "receipt.couponProduct")
            CouponCheckFields(termsSize: coupon.terms.qualifyingSize, count: $count, size: $size).focused($field)
            if let day {
                Text(couponStatusLabel(coupon.terms.qualification(on: day,
                    check: productRow == nil ? nil : CouponCheckFields.check(count: count, size: size))))
                    .font(.body.weight(.semibold))
            }
        } header: {
            HistoryHeading(shelfText("Check against the receipt"), symbol: "basket")
        }
    }

    private var discountSection: some View {
        Section {
            let discounts = saved.discounts
            Picker(shelfText("Discount on receipt"), selection: $discount) {
                Text(shelfText("Unverified")).tag(DiscountEntry.unknown)
                Text(shelfText("I checked the receipt and found no discount")).fixedSize(horizontal: false, vertical: true)
                    .tag(DiscountEntry.absent)
                if !discounts.isEmpty {
                    Text(shelfText("I found the printed discount")).fixedSize(horizontal: false, vertical: true)
                        .tag(DiscountEntry.printed)
                }
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("receipt.couponOutcome")
            if discounts.isEmpty {
                Text(shelfText("To add a printed coupon line, review the receipt again and include that line in this purchase."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            if discount == .printed {
                lineMenu(shelfText("Printed discount line"), rows: discounts, selection: $discountRow, id: "receipt.couponDiscountLine")
                WorkingField(shelfFormat("Discount amount shown (%@)", shop.basis.currency.rawValue)) {
                    workingTextField(shelfFormat("Discount amount shown (%@)", shop.basis.currency.rawValue), text: $amount).keyboardType(.decimalPad)
                        .focused($field).accessibilityIdentifier("receipt.couponAmount")
                }
                if !amount.isEmpty && evidence(from: saved) == nil {
                    Text(shelfText("Check the amount against the selected printed line.")).font(.footnote).foregroundStyle(Theme.warning)
                }
            }
        } header: {
            HistoryHeading(shelfText("Discount on receipt"), symbol: "tag")
        } footer: {
            Text(shelfText("Reviewing a coupon leaves your paid receipt total unchanged."))
        }
    }

    private func lineMenu(_ title: String, rows: [ReviewedReceiptDecision], selection: Binding<UUID?>, id: String) -> some View {
        let placeholder = shelfText("Choose a receipt line")
        let wording = rows.first { $0.id == selection.wrappedValue }?.original
        return journalStackedMenu(title, value: wording ?? placeholder, id: id) {
            Picker(title, selection: selection) {
                Text(placeholder).tag(nil as UUID?)
                ForEach(rows) { row in Text(verbatim: row.original).tag(Optional(row.id)) }
            }.pickerStyle(.inline)
        }
    }

    private func save() async {
        guard !checking, let reviewed = evidence(from: saved) else { return }
        checking = true
        defer { checking = false }
        do {
            let current = try await SavedCouponReceipt.load(header: saved.header, from: pantry, authorize: authorize)
            guard evidence(from: current) == reviewed, let state = pantry.snapshot?.state else { throw PantryReceiptError.stale }
            if await model.editShop(key: "receipt-coupon-\(line.id)", shopID: shop.id,
                                    authorize: { authorize() && pantry.snapshot?.state == state }, { ledger in
                try ledger.reviewCouponReceipt(lineID: line.id, expectedRevision: revision, evidence: reviewed)
            }) { dismiss() }
        } catch { sourceChanged = true }
    }
}
