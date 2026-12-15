import CoreDomain
import SwiftUI

struct CouponRecoveryReview: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    let authorize: @MainActor () -> Bool

    var body: some View {
        Group {
            if authorize(), !model.isRecoveredCopy,
               let shop = model.workspace.shops.first(where: { $0.id == shopID }),
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed }),
               let pin = line.pinnedCoupon, pin.missingQualifyingDiscount, let receipt = pin.receipt {
                CouponRecoveryForm(model: model, shop: shop, lineID: lineID, coupon: pin,
                                   receipt: receipt, authorize: authorize)
                    .id(shop.revisionID)
            } else {
                Text(shelfText("The saved receipt changed. Reopen the purchase to review its lines."))
            }
        }
        .navigationTitle(couponText("Missing discount"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

private struct CouponRecoveryForm: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let lineID: UUID
    let coupon: PinnedShopCoupon
    let receipt: CouponReceiptEvidence
    let authorize: @MainActor () -> Bool
    @State private var expected: String
    @State private var wantsDate: Bool
    @State private var followUp: Date
    @State private var posted = ""
    @State private var postedDate = Date()
    @State private var presentingNote = false
    @State private var confirmingCredit = false
    @State private var confirmingClose = false
    @State private var confirmingReopen = false
    @FocusState private var focusedField: String?
    @Environment(\.scenePhase) private var scene
    private var dates = ReceiptDateDisplay()

    init(model: LedgerModel, shop: ShoppingLedger, lineID: UUID, coupon: PinnedShopCoupon,
         receipt: CouponReceiptEvidence, authorize: @escaping @MainActor () -> Bool) {
        self.model = model
        self.shop = shop
        self.lineID = lineID
        self.coupon = coupon
        self.receipt = receipt
        self.authorize = authorize
        let request = coupon.recovery
        _expected = State(initialValue: request.map { (Decimal($0.expected.minorUnits) / 100).description } ?? "")
        _wantsDate = State(initialValue: request?.followUp != nil)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: receipt.day.timeZoneIdentifier) ?? .current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date()
        _followUp = State(initialValue: request?.followUp?.date ?? tomorrow)
    }

    private var timeZone: TimeZone { TimeZone(identifier: receipt.day.timeZoneIdentifier) ?? .current }
    private var unavailable: Bool { model.saving || model.hasPendingSave || !authorize() }

    var body: some View {
        WorkingForm {
            if authorize() {
                if let request = coupon.recovery {
                    HistoryPanel(request.summary(dates),
                                 detail: couponFormat("Expected difference · %@", moneyText(request.expected)),
                                 pose: request.isOpen ? .date : .checked,
                                 tint: request.isOpen ? DinnerTint.honey : DinnerTint.sage)
                    if request.isOpen {
                        openRequest
                    } else {
                        resolvedRequest
                    }
                } else {
                    HistoryPanel(couponText("Prepare a store note"),
                                 detail: couponText("Enter the total discount you expected for this item. Nothing is sent to the store."),
                                 pose: .math, tint: DinnerTint.honey)
                    Section {
                        purchase
                        requestFields
                    }
                }
                if model.needsListSaveRecovery { LedgerSaveStatus(model: model, showsLastSave: false) }
            }
        }
        .keyboardDoneAction(visible: focusedField != nil, title: ledgerText("Done"), identifier: "coupon.keyboardDone") {
            focusedField = nil
        }
        .onChange(of: scene) { _, phase in if phase != .active { presentingNote = false } }
    }

    private var purchase: some View {
        VStack(alignment: .leading, spacing: 8) {
            ReceiptPaperLine(wording: receipt.itemWording,
                             provenance: dates.civilDay(receipt.day.iso8601))
            Text(couponTermsLabel(coupon.terms))
            Text(shelfFormat("Valid through %@", dates.civilDay(coupon.terms.validThrough.iso8601)))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var openRequest: some View {
        if let note = CouponStoreNote(coupon) {
            Section {
                CouponNoteSlip(note: note)
                Button(couponText("Show store note")) {
                    focusedField = nil
                    presentingNote = true
                }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("coupon.showNote")
                .fullScreenCover(isPresented: $presentingNote) {
                    NavigationStack {
                        if scene == .active, authorize(), UIApplication.shared.isProtectedDataAvailable {
                            ScrollView {
                                CouponNoteSlip(note: note)
                                    .frame(maxWidth: 600).padding()
                            }
                            .frame(maxWidth: .infinity)
                            .background(Theme.surface)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button(ledgerText("Done")) { presentingNote = false }
                                }
                            }
                        }
                    }
                    .privacySensitive()
                }
            } footer: {
                Text(couponText("Only the note above will appear. Other receipt lines and the purchase total stay hidden."))
            }
        }
        Section {
            DisclosureGroup(couponText("Edit amount or follow-up")) {
                requestFields
            }
            DisclosureGroup(couponText("Record a posted credit")) {
                creditFields
            }
            Button(couponText("Close without credit")) { confirmingClose = true }
                .disabled(unavailable)
                .accessibilityIdentifier("coupon.close")
                .confirmationDialog(couponText("Close this request without a credit?"),
                                    isPresented: $confirmingClose, titleVisibility: .visible) {
                    Button(couponText("Close without credit")) { save(.closeWithoutCredit) }
                    Button(ledgerText("Cancel"), role: .cancel) {}
                }
        } footer: {
            Text(couponText("Requests and posted credits leave the original receipt and cart totals unchanged."))
        }
    }

    private var resolvedRequest: some View {
        Section {
            purchase
            Button(couponText("Reopen request")) { confirmingReopen = true }
                .disabled(unavailable)
                .accessibilityIdentifier("coupon.reopen")
                .confirmationDialog(couponText("Reopen this request and remove any recorded credit?"),
                                    isPresented: $confirmingReopen, titleVisibility: .visible) {
                    Button(couponText("Reopen request"), role: .destructive) { save(.reopen) }
                    Button(ledgerText("Cancel"), role: .cancel) {}
                }
        }
    }

    private func day(_ date: Date) -> MealDay? {
        try? MealDay(date: date, timeZoneIdentifier: receipt.day.timeZoneIdentifier)
    }

    private func amount(_ text: String) -> Money? {
        let literal = text.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let amount = try? ComparisonModel.money(literal, currency: shop.basis.currency),
              (1...1_000_000_000).contains(amount.minorUnits) else { return nil }
        return amount
    }

    @ViewBuilder private var requestFields: some View {
        moneyField(couponFormat("Expected difference (%@)", shop.basis.currency.rawValue),
                   value: $expected, identifier: "coupon.expected")
        Toggle(couponText("Set a follow-up"), isOn: $wantsDate)
            .toggleStyle(LabeledRowToggleStyle())
            .accessibilityIdentifier("coupon.setFollowUp")
        if wantsDate {
            DatePicker(couponText("Follow-up date"), selection: $followUp, displayedComponents: .date)
                .environment(\.timeZone, timeZone)
                .accessibilityIdentifier("coupon.followUpDate")
            Text(couponText("This date appears in your private shopping list. No notification will be sent."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            if !validFollowUp {
                Text(couponText("Choose today or a later date.")).foregroundStyle(Theme.warning)
            }
        }
        let title = coupon.recovery == nil ? couponText("Prepare store note") : couponText("Save changes")
        Button(title) {
            guard let money = amount(expected), validFollowUp else { return }
            save(.save(expected: money, followUp: wantsDate ? day(followUp) : nil))
        }
        .buttonStyle(PrimaryAction(journal: true))
        .disabled(unavailable || amount(expected) == nil || !validFollowUp)
        .accessibilityIdentifier("coupon.save")
    }

    private var validFollowUp: Bool {
        guard wantsDate else { return true }
        guard let date = day(followUp), let today = day(Date()) else { return false }
        return date == coupon.recovery?.followUp || date.iso8601 >= max(today.iso8601, receipt.day.iso8601)
    }

    @ViewBuilder private var creditFields: some View {
        Text(couponText("Check that the credit has posted. A promise or a pending refund is still an open request."))
            .font(.subheadline).foregroundStyle(Theme.secondary)
        moneyField(couponFormat("Amount posted (%@)", shop.basis.currency.rawValue),
                   value: $posted, identifier: "coupon.postedAmount")
        DatePicker(couponText("Date posted"), selection: $postedDate, in: ...Date(), displayedComponents: .date)
            .environment(\.timeZone, timeZone)
            .accessibilityIdentifier("coupon.postedDate")
        if let date = day(postedDate), date.iso8601 < receipt.day.iso8601 {
            Text(couponText("The credit cannot predate the purchase.")).foregroundStyle(Theme.warning)
        }
        Button(couponText("Review posted credit")) {
            focusedField = nil
            confirmingCredit = true
        }
            .disabled(unavailable || amount(posted) == nil || (day(postedDate)?.iso8601 ?? "") < receipt.day.iso8601)
            .accessibilityIdentifier("coupon.reviewCredit")
            .confirmationDialog(couponText("Has the credit posted?"),
                                isPresented: $confirmingCredit, titleVisibility: .visible) {
                if let credit = amount(posted), let date = day(postedDate) {
                    Button(couponText("I verified this credit posted")) {
                        save(.confirmPostedCredit(amount: credit, postedOn: date))
                    }
                    .accessibilityIdentifier("coupon.confirmCredit")
                }
                Button(ledgerText("Cancel"), role: .cancel) {}
            } message: {
                if let credit = amount(posted), let date = day(postedDate) {
                    Text(couponFormat("Credit posted · %@ · %@", moneyText(credit), dates.civilDay(date.iso8601)))
                }
            }
    }

    private func moneyField(_ title: String, value: Binding<String>, identifier: String) -> some View {
        WorkingField(title) {
            workingTextField(title, text: value)
                .keyboardType(.decimalPad).focused($focusedField, equals: identifier)
                .accessibilityIdentifier(identifier)
            if !value.wrappedValue.isEmpty && amount(value.wrappedValue) == nil {
                Text(couponText("Enter a positive amount with up to two decimal places."))
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
        }
    }

    private func save(_ action: CouponRecovery.Action) {
        guard !unavailable else { return }
        focusedField = nil
        Task {
            await model.editShop(key: "coupon-recovery-\(lineID)", shopID: shop.id, authorize: authorize) { ledger in
                try ledger.updateCouponRecovery(lineID: lineID, expectedRevision: shop.revisionID, action: action)
            }
        }
    }
}

/// The preview and full-screen presentation render exactly the same restricted fields.
struct CouponNoteSlip: View {
    let note: CouponStoreNote
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(couponText("Coupon review")).marketJournalTitle(.title)
            Text(couponText("I clipped this coupon, but the discount is missing from my receipt. Could you check it?"))
            ReceiptPerforation()
            Text(shelfFormat("Receipt dated %@", dates.civilDay(note.purchasedOn)))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Text(verbatim: note.item).font(.system(.body, design: .monospaced, weight: .medium))
            Text(couponFormat("Packs purchased · %lld", Int64(note.packs)))
            ReceiptPerforation()
            Text(couponText("Coupon terms")).font(.headline)
            if !note.qualifyingSize.isEmpty { Text(verbatim: note.qualifyingSize) }
            Text(shelfFormat("Minimum packs · %lld", Int64(note.minimumPacks)))
            Text(shelfFormat("Valid through %@", dates.civilDay(note.validThrough)))
            ReceiptPerforation()
            Text(couponFormat("Expected difference · %@", moneyText(note.expected))).marketJournalTitle(.title2)
        }
        .foregroundStyle(Theme.ink)
        .monospacedDigit()
        .receiptSlip()
        .accessibilityIdentifier("coupon.note")
    }
}
