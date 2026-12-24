import CoreDomain
import SwiftUI

/// The flyer is a private comparison. Opening it does not pin a coupon or change a pick.
struct FlyerReviewLink: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let excluded: Set<UUID>
    @State private var session: Session?

    private struct Session: Identifiable {
        let id = UUID()
        let shop: ShoppingLedger
        let excluded: Set<UUID>
    }

    var body: some View {
        Group {
            if !model.isRecoveredCopy, shop.lines.contains(where: {
                FlyerItem.active($0, in: shop, excluding: excluded)
            }) {
                Button {
                    session = Session(shop: shop, excluded: excluded)
                } label: {
                    ShopActionLabel(flyerText("Check a flyer against this list"), systemImage: "newspaper")
                }
                .accessibilityIdentifier("flyer.open")
                .sheet(item: $session) { snapshot in
                    PrivateShoppingSheet(model: model) {
                        if model.shop?.id == snapshot.shop.id, model.shop?.revisionID == snapshot.shop.revisionID,
                           excluded == snapshot.excluded {
                            FlyerReview(shop: snapshot.shop, excluded: snapshot.excluded)
                        } else {
                            Text(receiptJourneyText("The stop or access changed. Return to the list to start again."))
                        }
                    }
                }
            }
        }
    }
}

struct InStoreBudgetSummary: View {
    let shop: ShoppingLedger
    let subtotal: PickedCartSubtotal
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if subtotal.picked > subtotal.priced {
                Text(verbatim: missingTotals)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .fontWeight(.semibold).foregroundStyle(Theme.warning)
            }
            if let cap = shop.basis.cap {
                let scope = shop.basis.capScope == .wholeShop && shop.basis.mode == .inStore
                    ? shopText("Whole shop") : shop.basis.capScope.ledgerLabel
                Text(shelfFormat("Limit · %@ · %@", moneyText(cap), scope)).foregroundStyle(Theme.ink)
            }
            if subtotal.picked > 0 || knownFees != nil {
                Text(shelfText("Tax is separate.") + " " + (knownFees.map { shelfFormat("Fees · %@", moneyText($0)) }
                    ?? shelfText("Fees unknown.")))
            }
        }
        .font(.footnote).monospacedDigit().foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var missingTotals: String {
        let count = subtotal.picked - subtotal.priced
        if count == 1, let grocery = shop.inStorePickedLines.first(where: {
            shop.priceForCurrentPick(lineID: $0.id)?.includedTotal == nil
        }) {
            if shop.priceForCurrentPick(lineID: grocery.id)?.total != nil {
                return shopFormat("Confirm total · %@", grocery.name)
            }
            return shopFormat("Missing total · %@", grocery.name)
        }
        return shopFormat("Excluded from subtotal · %lld", Int64(count))
    }

    private var knownFees: Money? {
        shop.basis.mode == .inStore && shop.currentStop.name == shop.basis.branch ? shop.basis.knownFees : nil
    }
}

struct InStoreCouponPickLabel: View {
    let coupon: PinnedShopCoupon
    let line: ShoppingLine
    var body: some View {
        let state = coupon.clipped ? shelfText("Clipped") : shelfText("To clip")
        VStack(alignment: .leading, spacing: 2) {
            Text(state + " · " + couponTermsLabel(coupon.terms))
            if let day = try? MealDay(date: Date(), timeZoneIdentifier: coupon.terms.validThrough.timeZoneIdentifier) {
                let check = coupon.checkedAt == line.inStorePickedAt ? coupon.pickCheck : nil
                let result = coupon.terms.qualification(on: day, check: check)
                Text(couponStatusLabel(result))
                    .foregroundStyle(result == .expired || result == .wrongSizeOrCount ? Theme.warning : Theme.secondary)
            }
        }.font(.footnote).foregroundStyle(Theme.secondary)
    }
}

struct InStoreBudgetItemLink: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine

    var body: some View {
        NavigationLink {
            InStoreBudgetItem(model: model, shopID: shop.id, lineID: line.id)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                let title = line.inStorePickedAt == nil && line.pinnedCoupon == nil ? shelfText("Pin a coupon") : shelfText("Budget and coupon")
                ShopActionLabel(title, detail: line.flexiblePick == true ? shelfText("Flexible pick") : nil, systemImage: "tag")
                if let coupon = line.pinnedCoupon {
                    InStoreCouponPickLabel(coupon: coupon, line: line)
                }
            }.frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityHint(Text(line.name))
        .accessibilityIdentifier("inStoreBudget-\(line.id)")
    }
}

private struct InStoreBudgetItem: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @State private var preview: BudgetDeferralPreview?
    @State private var previewRevision: UUID?

    var body: some View {
        WorkingForm {
            if authorize(), let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }) {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: line.name).marketJournalTitle(.title2)
                        if line.inStorePickedAt != nil {
                            if let picked = shop.pricedPickQuantity(line) { Text(verbatim: picked) }
                            if let net = shop.priceForCurrentPick(lineID: line.id)?.includedTotal {
                                Text(shelfFormat("Picked line total · %@", moneyText(net))).font(.headline)
                            } else {
                                Text(shoppingText("Excluded from subtotal")).foregroundStyle(Theme.warning)
                            }
                        } else if let quantity = try? shop.quantity(forLineID: line.id) {
                            Text(shelfFormat("Requested · %@", ledgerQuantity(quantity)))
                        }
                    }
                    .font(.subheadline).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                }
                if line.inStorePickedAt != nil {
                    budgetSection(shop, line: line)
                }
                Section(shelfText("Item coupon")) {
                    if let pin = line.pinnedCoupon {
                        CouponTermsSummary(coupon: pin)
                        if pin.receipt != nil {
                            CouponReceiptResult(coupon: pin)
                            if pin.missingQualifyingDiscount {
                                CouponRecoveryLink(model: model, shopID: shop.id, line: line, authorize: authorize)
                            }
                            ClearCouponReceiptButton(model: model, shopID: shop.id, lineID: line.id,
                                                     revision: shop.revisionID, authorize: authorize)
                        }
                    }
                    if line.pinnedCoupon?.receipt == nil {
                        NavigationLink {
                            InStoreCouponEditor(model: model, shop: shop, line: line)
                        } label: {
                            ShopActionLabel(line.pinnedCoupon == nil ? shelfText("Pin a coupon") : shelfText("Review coupon conditions"),
                                            systemImage: "tag")
                        }
                    }
                }
            }
            if model.error != nil || model.hasPendingSave { LedgerSaveStatus(model: model, showsLastSave: false) }
        }.navigationTitle(shelfText("Budget and coupon")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }

    @ViewBuilder private func budgetSection(_ shop: ShoppingLedger, line: ShoppingLine) -> some View {
        Section(shelfText("What can wait")) {
            let impact = shop.budgetDinnerImpact(for: line.id)
            ForEach(Array(impact.dinners.enumerated()), id: \.offset) { _, dinner in
                Text(shelfFormat("Needed for %@", dinner))
            }
            if impact.protected {
                Label(shelfText("Set aside for a protected need"), systemImage: "lock")
            } else {
                Toggle(shelfText("Flexible pick"), isOn: Binding(get: { line.flexiblePick == true }, set: { flexible in
                    preview = nil
                    Task {
                        _ = await model.editShop(key: "flexible-\(line.id)", shopID: shop.id, authorize: authorize) { ledger in
                            guard model.workspace.selectedShopID == shop.id else { throw LedgerError.stalePreview }
                            try ledger.setBudgetFlexible(lineID: line.id, expectedRevision: shop.revisionID, flexible: flexible)
                        }
                    }
                }))
                if line.flexiblePick == true {
                    if let preview, previewRevision == shop.revisionID {
                        deferralReview(preview)
                        Button(shelfText("Leave for next time")) {
                            Task {
                                if await model.editShop(key: "leave-for-next-trip-\(line.id)", shopID: shop.id, authorize: authorize, { ledger in
                                    guard model.workspace.selectedShopID == shop.id else { throw LedgerError.stalePreview }
                                    try ledger.leaveForNextTrip(lineID: line.id, expectedRevision: shop.revisionID)
                                }) { dismiss() }
                            }
                        }.buttonStyle(PrimaryAction()).accessibilityIdentifier("inStoreLeaveForNextTime")
                        Button(ledgerText("Cancel")) { self.preview = nil }
                    } else {
                        Button {
                            preview = try? shop.previewBudgetDeferral(lineID: line.id)
                            previewRevision = shop.revisionID
                        } label: {
                            ShopActionLabel(shelfText("Preview putting it back"), systemImage: "cart.badge.minus")
                        }
                        .accessibilityLabel(shelfText("Preview putting it back"))
                    }
                } else {
                    Text(shopText("Mark this pick as flexible to see how putting it back would change your subtotal."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
        }.disabled(model.saving || model.hasPendingSave)
    }

    private func deferralReview(_ preview: BudgetDeferralPreview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if preview.after.picked > 0 && preview.after.priced == 0 {
                Text(pickedSubtotalText(preview.before)).foregroundStyle(Theme.secondary)
                Text(shopText("After putting it back · Subtotal unknown")).font(.headline)
            } else if preview.before.priced == 0 {
                Text(pickedSubtotalText(preview.before)).foregroundStyle(Theme.secondary)
                Text(pickedSubtotalText(preview.after)).font(.headline)
            } else {
                Text(shelfFormat("Known item subtotal · %@ → %@", moneyText(preview.before.total), moneyText(preview.after.total)))
                    .font(.headline)
            }
            Text(shelfFormat("Unpriced picks after putting it back · %lld", Int64(preview.after.picked - preview.after.priced)))
            Divider()
            Text(shelfText("The item stays on your list for another trip."))
            Text(shopText("Use Undo in Item details to restore this pick."))
                .foregroundStyle(Theme.secondary)
        }
        .font(.subheadline).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .shopPaper()
    }
}

func couponTermsLabel(_ terms: ShopCouponTerms) -> String {
    [shelfFormat("Minimum packs · %lld", Int64(terms.minimumPacks)), terms.qualifyingSize].filter { !$0.isEmpty }.joined(separator: " · ")
}

func couponStatusLabel(_ status: CouponQualification) -> String {
    switch status {
    case .uncertain: shelfText("Coupon match uncertain")
    case .wrongSizeOrCount: shelfText("Wrong size or pack count")
    case .expired: shelfText("Coupon expired")
    case .qualifies: shelfText("Meets the coupon conditions")
    }
}

struct CouponTermsSummary: View {
    let coupon: PinnedShopCoupon
    var body: some View {
        Text(coupon.clipped ? shelfText("Clipped") : shelfText("To clip"))
        Text(couponTermsLabel(coupon.terms))
        Text(shelfFormat("Valid through %@", ledgerMealDay(coupon.terms.validThrough)))
        if let url = coupon.terms.retailerURL { Link(shelfText("Retailer coupon"), destination: url) }
    }
}

struct CouponReceiptResult: View {
    let coupon: PinnedShopCoupon
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        if let receipt = coupon.receipt {
            let zone = TimeZone(identifier: receipt.day.timeZoneIdentifier) ?? .gmt
            let date = dates.civilDay(receipt.day.iso8601, zone: zone, style: .complete)
            Text(shelfFormat("Receipt dated %@", date + " · " + receipt.day.timeZoneIdentifier)).font(.footnote)
            Text(verbatim: receipt.itemWording).font(.footnote)
            Text(couponStatusLabel(coupon.terms.qualification(on: receipt.day, check: receipt.check)))
            switch receipt.discount {
            case .unverified: Text(shelfText("Receipt discount unverified"))
            case .absent:
                Text(coupon.missingQualifyingDiscount ? shelfText("Qualifying discount missing from receipt") : shelfText("No discount found on receipt"))
            case .printed(_, let wording, _):
                if let amount = receipt.savings {
                    Text(shelfFormat("Discount on receipt · %@", moneyText(amount)))
                    Text(verbatim: wording).font(.footnote)
                } else { Text(shelfText("Receipt discount unverified")) }
            }
        }
    }
}

struct ClearCouponReceiptButton: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    let revision: UUID
    let authorize: @MainActor () -> Bool
    var didClear: () -> Void = {}
    @State private var confirming = false

    var body: some View {
        Button(role: .destructive) {
            confirming = true
        } label: {
            Text(shelfText("Clear receipt link")).frame(minHeight: 44).contentShape(Rectangle())
        }
        .disabled(model.saving || model.hasPendingSave || !authorize())
        .accessibilityIdentifier("receipt.couponClear")
        .confirmationDialog(shelfText("Clear this coupon’s receipt link?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(shelfText("Clear receipt link"), role: .destructive) {
                Task {
                    if await model.editShop(key: "clear-coupon-receipt-\(lineID)", shopID: shopID, authorize: authorize, { ledger in
                        try ledger.clearCouponReceipt(lineID: lineID, expectedRevision: revision)
                    }) { didClear() }
                }
            }
            Button(ledgerText("Cancel"), role: .cancel) { }
        } message: {
            if model.workspace.shops.first(where: { $0.id == shopID })?.lines
                .first(where: { $0.id == lineID })?.pinnedCoupon?.recovery != nil {
                Text(couponText("Clearing this link also removes the store note, follow-up and any recorded credit. The coupon stays pinned."))
            } else {
                Text(shelfText("The coupon stays pinned. You can link it to another saved purchase."))
            }
        }
    }
}

struct CouponCheckFields: View {
    let termsSize: String
    @Binding var count: String
    @Binding var size: CouponPackCheck.Size
    var body: some View {
        WorkingField(shelfText("Actual pack count")) {
            workingTextField(shelfText("Actual pack count"), text: $count).keyboardType(.numberPad)
        }
        if !termsSize.isEmpty {
            Picker(shelfText("Package size"), selection: $size) {
                Text(shelfText("Uncertain")).tag(CouponPackCheck.Size.unknown)
                Text(shelfText("Matches the coupon")).tag(CouponPackCheck.Size.matches)
                Text(shelfText("Different size")).tag(CouponPackCheck.Size.different)
            }
        }
    }
    static func check(count: String, size: CouponPackCheck.Size) -> CouponPackCheck? {
        guard !count.isEmpty else { return CouponPackCheck(packCount: nil, size: size) }
        guard let value = Int(count), (0...10_000).contains(value) else { return nil }
        return CouponPackCheck(packCount: value, size: size)
    }
}

private struct InStoreCouponEditor: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    @State private var revision: UUID
    @State private var termsSize: String
    @State private var minimum: String
    @State private var validThrough: Date
    @State private var retailer: String
    @State private var clipped: Bool
    @State private var count: String
    @State private var size: CouponPackCheck.Size
    @FocusState private var field: Bool
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine) {
        self.model = model; self.shop = shop; self.line = line
        let coupon = line.pinnedCoupon
        _revision = State(initialValue: shop.revisionID)
        _termsSize = State(initialValue: coupon?.terms.qualifyingSize ?? "")
        _minimum = State(initialValue: String(coupon?.terms.minimumPacks ?? 1))
        _validThrough = State(initialValue: coupon?.terms.validThrough.date ?? Date())
        _retailer = State(initialValue: coupon?.terms.retailerURL?.absoluteString ?? "")
        _clipped = State(initialValue: coupon?.clipped ?? false)
        let check = coupon?.checkedAt == line.inStorePickedAt ? coupon?.pickCheck : nil
        _count = State(initialValue: check?.packCount.map(String.init) ?? "")
        _size = State(initialValue: check?.size ?? .unknown)
    }

    private var proposed: ShopCouponTerms? {
        let address = retailer.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = address.isEmpty ? nil : URL(string: address)
        guard let minimum = Int(minimum), address.isEmpty || url != nil,
              let day = try? MealDay(date: validThrough, timeZoneIdentifier: couponZone) else { return nil }
        let terms = ShopCouponTerms(qualifyingSize: termsSize.trimmingCharacters(in: .whitespacesAndNewlines),
            minimumPacks: minimum, validThrough: day, retailerURL: url)
        return (try? terms.validate()) != nil ? terms : nil
    }

    private var couponZone: String {
        line.pinnedCoupon?.terms.validThrough.timeZoneIdentifier ?? shop.basis.timeZoneIdentifier
    }

    var body: some View {
        WorkingForm {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: line.name).marketJournalTitle(.title2)
                    Text(shopText("Pin the terms here. Enter any confirmed discount in the picked item price."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                WorkingField(shelfText("Qualifying size or variant")) {
                    workingTextField(shelfText("Qualifying size or variant"), text: $termsSize).focused($field)
                }
                WorkingField(shelfText("Minimum pack count")) {
                    workingTextField(shelfText("Minimum pack count"), text: $minimum).keyboardType(.numberPad).focused($field)
                }
                VStack(alignment: .leading, spacing: 4) {
                    DatePicker(shelfText("Valid through"), selection: $validThrough, displayedComponents: .date)
                        .environment(\.timeZone, TimeZone(identifier: couponZone) ?? .current)
                    Text(verbatim: couponZone).font(.footnote).foregroundStyle(Theme.secondary)
                }
                WorkingField(shelfText("Retailer link (optional)")) {
                    workingTextField(shelfText("Retailer link (optional)"), text: $retailer).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().keyboardType(.URL).focused($field)
                }
                Toggle(shelfText("Clipped"), isOn: $clipped)
            }
            if line.inStorePickedAt != nil {
                Section(shelfText("Check picked packs")) {
                    CouponCheckFields(termsSize: termsSize, count: $count, size: $size).focused($field)
                    if CouponCheckFields.check(count: count, size: size) == nil {
                        Text(shopText("Enter a whole number from 0 to 10,000 or leave the pack count blank."))
                            .foregroundStyle(Theme.error)
                    } else if let terms = proposed, let day = try? MealDay(date: Date(), timeZoneIdentifier: couponZone) {
                        Text(couponStatusLabel(terms.qualification(on: day, check: CouponCheckFields.check(count: count, size: size))))
                            .font(.headline)
                    }
                }
            }
            if proposed == nil { Text(shelfText("Check the minimum pack count and retailer link.")).foregroundStyle(Theme.error) }
            if model.error != nil || model.hasPendingSave { LedgerSaveStatus(model: model, showsLastSave: false) }
            Button(shelfText("Save coupon")) { if let proposed { save(proposed) } }
                .buttonStyle(PrimaryAction())
                .disabled(proposed == nil || CouponCheckFields.check(count: count, size: size) == nil || model.saving || model.hasPendingSave)
            if line.pinnedCoupon != nil {
                Button(shelfText("Remove coupon"), role: .destructive) { save(nil) }.disabled(model.saving || model.hasPendingSave)
            }
        }.navigationTitle(shelfText("Item coupon")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: termsSize) { _, _ in size = .unknown }
        .keyboardDoneAction(visible: field, title: ledgerText("Done"), identifier: "inStoreCouponKeyboardDone") { field = false }
    }
    private func save(_ terms: ShopCouponTerms?) {
        let check = line.inStorePickedAt == nil ? nil : CouponCheckFields.check(count: count, size: size)
        Task {
            if await model.editShop(key: "pin-coupon-\(line.id)", shopID: shop.id, authorize: authorize, { ledger in
                guard model.workspace.selectedShopID == shop.id else { throw LedgerError.stalePreview }
                try ledger.pinCoupon(lineID: line.id, expectedRevision: revision, terms: terms, clipped: clipped, pickCheck: check)
            }) { dismiss() }
        }
    }
}
