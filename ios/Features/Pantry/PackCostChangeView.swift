import CoreDomain
import LocalStore
import SwiftUI

func packChangeText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PackCostChange")
}

func packChangeFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: packChangeText(key), locale: .current, arguments: arguments)
}

/// Pin the adult, loaded pantry and source to the sheet. A shelf scan in the
/// calculator has a read-only PantryModel and uses the pickup's live snapshot.
struct PackCostChangeLink: View {
    @ObservedObject var model: PantryModel
    let items: [PackCostChange.Pack]
    let expected: InventoryState
    var comparison: ComparisonDraft?
    var scannedPack: ComparisonPack = .a
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var digest
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @State private var presented: Scope?

    private struct Scope: Equatable, Identifiable {
        let id: UUID
        let adult: CapturePrivateIdentity
        let generation: UUID
        let inventory: InventoryState
        let items: [PackCostChange.Pack]
    }

    private var scope: Scope? {
        guard !items.isEmpty, expected.active, scene == .active, UIApplication.shared.isProtectedDataAvailable,
              child?.presented != true, household.canOpenMembership, household.projection?.grantId == nil,
              let adult = CapturePrivateIdentity.current(access: access, household: household),
              pickup.pantrySnapshot?.state == expected, pickup.pantryReadIsCurrent,
              digest?.authorized() == true, digest?.scope.origin == expected.workspaceID,
              model.phase == .idle || (model.permitsReceiptSource && model.snapshot?.state == expected)
        else { return nil }
        return .init(id: model.generation, adult: adult, generation: access.generation, inventory: expected, items: items)
    }

    private var paid: Bool { membership.model(for: household.membershipSession)?.hasPaidAccess == true }

    var body: some View {
        Group {
            if let active = scope {
                if paid {
                    Button { presented = active } label: {
                        HistoryRouteLabel(packChangeText("Check pack changes"),
                            detail: packChangeText("Compare the usable amount and this week’s cost."),
                            symbol: "scalemass", tint: DinnerTint.honey)
                    }
                    .accessibilityIdentifier("packChange.open")
                } else {
                    HouseholdDiscoveryLink(household: household, accessibilityID: "packChange.membership", origin: .packChange)
                }
            }
        }
        .sheet(item: $presented) { session in
            NavigationStack {
                Group {
                    if scope == session, paid {
                        PackCostChangeReview(model: model, items: session.items, expected: session.inventory,
                            comparison: comparison, scannedPack: scannedPack, authorized: { scope == session && paid })
                    } else {
                        Text(pantryText("Private price history is unavailable."))
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("Done")) { presented = nil } }
                }
            }
            .privacySensitive()
        }
        .onChange(of: scope) { _, next in if presented != next { presented = nil } }
        .onChange(of: paid) { _, allowed in if !allowed { presented = nil } }
    }
}

private struct PackCostChangeReview: View {
    @ObservedObject var model: PantryModel
    let items: [PackCostChange.Pack]
    let expected: InventoryState
    let comparison: ComparisonDraft?
    let scannedPack: ComparisonPack
    let authorized: @MainActor () -> Bool
    @State private var chosen: UUID?

    var body: some View {
        WorkingForm {
            if items.count > 1 {
                Picker(pantryText("Receipt line"), selection: $chosen) {
                    ForEach(items) { item in
                        Text(verbatim: item.record.name + " · " + pantryBatchQuantity(item.usable)).tag(Optional(item.id))
                    }
                }
                .accessibilityIdentifier("packChange.item")
                .onAppear { if chosen == nil { chosen = items.first?.id } }
            }
            if let item = items.first(where: { $0.id == chosen }) ?? items.first {
                PackCostMatch(model: model, item: item, expected: expected, comparison: comparison,
                              scannedPack: scannedPack, authorized: authorized)
                    .id(item.id)
            }
        }
        .navigationTitle(packChangeText("Pack changes"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
    }
}

private struct PackCostMatch: View {
    @ObservedObject var model: PantryModel
    let item: PackCostChange.Pack
    let expected: InventoryState
    let comparison: ComparisonDraft?
    let scannedPack: ComparisonPack
    let authorized: @MainActor () -> Bool
    @Environment(\.locale) private var locale
    private(set) var dates = ReceiptDateDisplay()
    @State private var rows: [PackCostChange.Pack]?
    @State private var offers: [PrivatePriceEvidence] = []
    @State private var choice: UUID?
    @State private var verified: PackCostChange?
    @State private var notice: String?
    @State private var checking = false
    @AccessibilityFocusState private var resultFocus: Bool

    var body: some View {
        Section {
            if let rows {
                if rows.count > 1 {
                    Picker(packChangeText("Earlier purchase"), selection: $choice) {
                        ForEach(rows) { row in
                            Text(verbatim: [dates.purchaseDay(row.record), row.record.variant ?? row.record.store,
                                            pantryBatchQuantity(row.usable)].joined(separator: " · ")).tag(Optional(row.id))
                        }
                    }
                    .disabled(checking)
                    .accessibilityIdentifier("packChange.previous")
                    .onChange(of: choice) { _, _ in verified = nil; notice = nil }
                }
                if let prior = rows.first(where: { $0.id == choice }) {
                    VStack(alignment: .leading, spacing: 10) {
                        evidence(prior, title: packChangeText("Earlier purchase"))
                        ReceiptPerforation()
                        evidence(item, title: packChangeText("This pack"))
                    }
                    .receiptSlip()
                    if verified == nil {
                        Text(packChangeText("Check the same brand and variety, usable amounts and tax. Each price must cover one pack without a promotion."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        Button(packChangeText("I checked both packs")) { confirm(prior) }
                            .buttonStyle(PrimaryAction()).disabled(checking)
                            .accessibilityIdentifier("packChange.verify")
                    }
                } else if rows.isEmpty {
                    evidence(item, title: packChangeText("This pack"))
                    Text(packChangeText("No earlier purchase matches this product, currency and unit. We leave out promotions and unclear pack sizes."))
                        .foregroundStyle(Theme.secondary).accessibilityIdentifier("packChange.unmatched")
                }
            } else if notice == nil {
                ProgressView(pantryText("Looking up paid prices"))
            }
            if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
        } header: {
            Text(verbatim: item.record.name).marketJournalTitle(.title2).textCase(nil)
        }
        .task {
            guard rows == nil else { return }
            do {
                let history = try await item.history(in: model, expected: expected, authorized: authorized)
                choice = history.purchases.first?.id
                offers = history.offers
                rows = history.purchases
            } catch {
                if !Task.isCancelled { notice = pantryText("Private price history is unavailable.") }
            }
        }
        if let change = verified, authorized() {
            Section {
                result(change)
                    .accessibilityFocused($resultFocus)
                Button(packChangeText("Review the match again")) { verified = nil }
                    .frame(minHeight: 44)
            }
            if let currency = Currency(rawValue: item.record.currencyCode) {
                PackCostWeek(change: change, currency: currency, comparison: comparison, scannedPack: scannedPack,
                             alternative: item.alternative(in: offers, matching: change.earlier, now: Date()), authorized: authorized)
            } else {
                Text(packChangeText("Weekly pack totals are available for USD and MXN."))
                    .foregroundStyle(Theme.secondary)
            }
        }
    }

    private func confirm(_ prior: PackCostChange.Pack) {
        guard !checking, authorized() else { return }
        checking = true
        notice = nil
        Task {
            defer { checking = false }
            do {
                let change = try await PackCostChange.review(incoming: item, earlier: prior, in: model,
                                                            expected: expected, authorized: authorized)
                guard authorized(), prior.id == choice else { return }
                guard let change else {
                    notice = packChangeText("A discount or unassigned credit makes this comparison uncertain.")
                    return
                }
                verified = change
                resultFocus = true
            } catch {
                if authorized() { notice = pantryText("Prices changed. Reopen the price history to review the current records.") }
            }
        }
    }

    private func evidence(_ pack: PackCostChange.Pack, title: String) -> some View {
        let row = pack.record
        return VStack(alignment: .leading, spacing: 4) {
            ShopValuePair {
                Text(verbatim: title).font(.headline)
                Text(verbatim: priceAmount(row)).font(.headline).monospacedDigit()
            }
            Text(verbatim: [row.store, row.branch, dates.purchaseDay(row)].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Text(verbatim: row.variant ?? row.sourceText).font(.subheadline)
            if let pack = row.pack, let usable = row.confirmedUsable, pack.perPackage.amount != usable.amount {
                Text(pantryFormat("Received %@", pantryBatchQuantity(pack.perPackage)))
            }
            Text(pantryFormat("Usable %@", pantryBatchQuantity(pack.usable)))
                .font(.body.weight(.medium)).monospacedDigit()
            Text(shelfTaxLabel(row.taxTreatment)).font(.footnote).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func result(_ change: PackCostChange) -> some View {
        let equal = change.currentRate == change.earlierRate
        let headline = change.higher ? packChangeText("More per usable unit")
                     : equal ? packChangeText("Same cost per usable unit") : packChangeText("Less per usable unit")
        let unit = item.usable.unit
        return VStack(alignment: .leading, spacing: 10) {
            Label(headline, systemImage: change.higher ? "arrow.up.right" : equal ? "equal" : "arrow.down.right")
                .font(.headline).foregroundStyle(change.higher ? Theme.warning : Theme.ink)
            if change.flatPriceIncrease {
                Text(packChangeText("The price stayed the same. You get less usable food."))
                    .marketJournalTitle(.title3)
            }
            ShopValuePair {
                rate(change.earlierRate, label: packChangeText("Earlier purchase"))
                rate(change.currentRate, label: packChangeText("This pack"))
            }
            Text(packChangeFormat("Per usable %@", pantryUnit(unit, singular: true)))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if change.currentNet != item.amount || change.earlierNet != change.earlier.amount {
                Text(packChangeText("Unit costs include recorded refunds for these purchases."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("packChange.result")
    }

    private func rate(_ value: Rational, label: String) -> some View {
        let amount = (Decimal(value.numerator) / Decimal(value.denominator) / 100).formatted(
            .currency(code: item.record.currencyCode).presentation(.isoCode).precision(.fractionLength(2...6)).locale(locale))
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: label).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(verbatim: amount).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }
}

/// The comparison is a draft. Only the explicit choice below can record a pack
/// on the active list through the existing inventory-aware selection port.
private struct PackCostWeek: View {
    let change: PackCostChange
    let alternative: PackCostChange.Pack?
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.locale) private var locale
    let authorized: @MainActor () -> Bool
    @State private var draft: ComparisonDraft
    @State private var useList: Bool
    @State private var checkedDraft: ComparisonDraft?
    @State private var outcome: Outcome?
    @State private var saving = false
    @State private var saved = false
    @State private var notice: String?
    @FocusState private var focused: String?
    @AccessibilityFocusState private var resultFocus: Bool
    private struct Outcome {
        let request: ComparisonRequest
        let result: CoreDomain.ComparisonResult
        let review: LedgerPackReview?
        let checkout: CheckoutComparison?
        let journeyRevision: Int64?
    }

    init(change: PackCostChange, currency: Currency, comparison: ComparisonDraft?,
         scannedPack: ComparisonPack, alternative: PackCostChange.Pack?, authorized: @escaping @MainActor () -> Bool) {
        self.change = change
        self.alternative = alternative
        self.authorized = authorized
        let values = change.weeklyDraft(currency: currency, comparison: comparison, scannedPack: scannedPack)
        _draft = State(initialValue: values)
        _useList = State(initialValue: values.needed.isEmpty)
    }

    private var match: (shop: ShoppingLedger, line: ShoppingLine, quantity: Quantity)? {
        guard authorized(), canReviewPrivateCheckout(ledger: ledger, pickup: pickup), !ledger.saving, !ledger.hasPendingSave,
              let shop = ledger.shop, pickup.canEditPrivateShoppingList(shop.id), shop.basis.currency == draft.currency,
              change.incoming.record.mode.map({ $0 == shop.basis.mode }) != false else { return nil }
        let store = ShelfPriceOffer.normalized(shop.basis.branch)
        let row = change.incoming.record
        guard store.isEmpty || [row.store, row.branch].contains(where: { ShelfPriceOffer.normalized($0) == store }) else { return nil }
        let matches = shop.lines.filter {
            !$0.isTrashed && !$0.isHandled && ShelfPriceOffer.normalized($0.name) == ShelfPriceOffer.normalized(row.name)
        }
        guard matches.count == 1, let line = matches.first, !line.isChecked, line.tripPick == nil, line.pinnedCoupon == nil,
              let quantity = try? shop.quantity(forLineID: line.id), quantity.amount > .zero,
              quantity.unit.dimension == change.incoming.usable.unit.dimension else { return nil }
        return (shop, line, quantity)
    }

    var body: some View {
        Section {
            if let outcome {
                totals(outcome)
                if !saved {
                    Button(ledgerText("Keep editing")) { self.outcome = nil; checkedDraft = nil; notice = nil }.disabled(saving)
                }
            } else {
                controls
            }
            if let notice { Text(verbatim: notice).foregroundStyle(Theme.warning) }
        } header: {
            HistoryHeading(packChangeText("What would I pay this week?"), symbol: "cart")
        }
        .keyboardDoneAction(visible: focused != nil, title: tr("Done")) { focused = nil }
        .interactiveDismissDisabled(saving)
    }

    @ViewBuilder private var controls: some View {
        let target = match
        if let target {
            Toggle(packChangeFormat("Use %@ · %@", target.shop.title, pantryBatchQuantity(target.quantity)), isOn: $useList)
                .accessibilityIdentifier("packChange.list")
        }
        if target == nil || !useList {
            field(packChangeFormat("Amount needed (%@)", pantryUnit(draft.unit)), $draft.needed, "need")
            if !draft.stock.isEmpty { field(tr("Confirmed usable amount at home"), $draft.stock, "stock") }
            if !draft.protected.isEmpty { field(tr("Protected portions within the total"), $draft.protected, "protected") }
        }
        field(packChangeFormat("Price today for %@ (%@)", pantryBatchQuantity(change.incoming.usable), draft.currency.rawValue),
              $draft.aPrice, "currentPrice")
        if let alternative {
            let row = alternative.record
            Button {
                guard authorized(), Calendar.current.isDateInToday(row.date) else { return }
                draft.setUsableAmount(alternative.usable.amount.description, unit: alternative.usable.unit, for: .b)
                draft.bPrice = NSDecimalNumber(decimal: Decimal(alternative.amount) / 100).stringValue
            } label: {
                HistoryRouteLabel(packChangeText("Use a price checked today"),
                    detail: [row.variant ?? row.name, pantryBatchQuantity(alternative.usable), priceAmount(row), row.store]
                        .joined(separator: " · "), symbol: "tag", tint: DinnerTint.sage)
            }
            .accessibilityIdentifier("packChange.quote")
        }
        field(packChangeText("Usable amount in the other pack"), $draft.bQuantity, "amount")
        Picker(pantryText("Unit"), selection: $draft.bUnit) {
            ForEach(UnitOfMeasure.allCases.filter { $0.dimension == change.incoming.usable.unit.dimension }, id: \.self) {
                Text(pantryUnit($0)).tag($0)
            }
        }
        field(packChangeFormat("Other pack’s price today (%@)", draft.currency.rawValue), $draft.bPrice, "price")
        Toggle(packChangeFormat("I checked both regular prices at %@ today for the same variety and tax terms.", change.incoming.record.store),
               isOn: Binding(get: { checkedDraft == draft }, set: { checkedDraft = $0 ? draft : nil }))
            .toggleStyle(LabeledRowToggleStyle())
            .disabled(draft.aPrice.isEmpty || draft.bPrice.isEmpty || draft.bQuantity.isEmpty)
            .accessibilityIdentifier("packChange.confirmPrices")
        Button(packChangeText("Compare these current prices"), action: prepare)
            .disabled(checkedDraft != draft)
            .buttonStyle(PrimaryAction()).accessibilityIdentifier("packChange.compare")
    }

    private func field(_ title: String, _ value: Binding<String>, _ id: String) -> some View {
        WorkingField(title, onTitleTap: { focused = id }) {
            TextField(title, text: value, prompt: Text(""))
                .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                .keyboardType(id == "price" || id == "currentPrice" ? .decimalPad : .numbersAndPunctuation)
                .focused($focused, equals: id).accessibilityIdentifier("packChange." + id)
        }
    }

    private func prepare() {
        guard authorized() else { return }
        focused = nil
        notice = nil
        let separator = locale.decimalSeparator ?? "."
        do {
            let confirmed = checkedDraft == draft
            draft.aPrice = draft.aPrice.replacingOccurrences(of: separator, with: ".")
            draft.bQuantity = draft.bQuantity.replacingOccurrences(of: separator, with: ".")
            draft.bPrice = draft.bPrice.replacingOccurrences(of: separator, with: ".")
            guard let quantity = try ComparisonModel.quantity(draft.bQuantity, draft.bUnit) else { throw EntryError.invalidNumber }
            let packs = try change.offers(currentPrice: ComparisonModel.money(draft.aPrice, currency: draft.currency),
                alternate: quantity, price: ComparisonModel.money(draft.bPrice, currency: draft.currency), confirmed: confirmed)
            draft.bLabel = packs.other.label
            if useList, let target = match {
                let review = try LedgerPackReview.prepare(ledger: ledger, shopID: target.shop.id, lineID: target.line.id,
                    offerA: packs.current, offerB: packs.other, itemCap: nil, at: Date(),
                    source: packChangeText("Pack change · both current prices checked"), pickup: pickup)
                let journey = pickup.journeys.first { $0.id == target.shop.id }
                outcome = Outcome(request: review.request, result: review.result, review: review,
                                  checkout: checkout(review, journey: journey), journeyRevision: journey?.revision)
            } else {
                draft.needed = draft.needed.replacingOccurrences(of: separator, with: ".")
                draft.stock = draft.stock.replacingOccurrences(of: separator, with: ".")
                draft.protected = draft.protected.replacingOccurrences(of: separator, with: ".")
                let request = try ComparisonModel(draft: draft).request()
                guard let needed = request.needed, needed.amount > .zero else { throw EntryError.invalidNumber }
                let result = try PackComparison.evaluate(request)
                outcome = Outcome(request: request, result: result, review: nil, checkout: nil, journeyRevision: nil)
            }
            resultFocus = true
        } catch LedgerPackError.staleSource {
            notice = ledgerText("The list or reviewed source changed. Make a new pack review before choosing.")
        } catch {
            notice = packChangeText("Check the amount needed, two different pack sizes and both current prices.")
        }
    }

    private func checkout(_ review: LedgerPackReview, journey: PickupJourney?) -> CheckoutComparison? {
        let shop = review.sourceShop
        guard let journey, pickup.journey?.id == shop.id, pickup.hasCurrentBasketStockBasis,
              journey.ledgerSourceRevisionID == shop.revisionID, journey.ledgerBasis == shop.basis,
              let basket = journey.basket, basket.phase == .draft, journey.quotedRevisionID == basket.current.id,
              basket.current.lines.contains(where: { $0.id == review.lineID }),
              let quote = journey.quote, quote.context == journey.context, quote.context.commitmentsID == shop.id,
              quote.context.observedAt <= Date(), Calendar.current.isDateInToday(quote.context.observedAt),
              quote.context.mode.rawValue == shop.basis.mode.rawValue,
              ShelfPriceOffer.normalized(quote.context.branchID) == ShelfPriceOffer.normalized(shop.basis.branch),
              case .components(let lines, _, _, _, _, _) = quote.pricing,
              Set(lines.map(\.id)) == Set(basket.current.lines.map(\.id)) else { return nil }
        return try? PackCostChange.checkout(quote: quote, lineID: review.lineID, result: review.result)
    }

    @ViewBuilder private func totals(_ value: Outcome) -> some View {
        if let second = value.result.offerB, let other = value.request.offerB, let firstCost = value.result.offerA.totalCost,
           let secondCost = second.totalCost {
            VStack(alignment: .leading, spacing: 10) {
                if let need = value.request.needed {
                    LabeledContent(tr("Total amount needed"), value: pantryBatchQuantity(need))
                }
                if let stock = value.request.confirmedAtHome {
                    LabeledContent(ledgerText("Confirmed food allocated to this need"), value: pantryBatchQuantity(stock))
                }
                if let amount = value.request.protectedAmount, amount.amount > .zero {
                    LabeledContent(ledgerText("Protected inside that amount"), value: pantryBatchQuantity(amount))
                }
                if value.result.offerA.packsToBuy == 0 {
                    Text(tr("No packs needed for this item.")).font(.headline)
                } else {
                    cost(value.request.offerA, value.result.offerA)
                    ReceiptPerforation()
                    cost(other, second)
                    if let comparison = value.checkout, let before = comparison.before.total.exact,
                       let after = comparison.after.total.exact {
                        Divider()
                        LabeledContent(packChangeText("Checkout with this pack"), value: moneyText(before, locale: locale))
                        LabeledContent(packChangeText("Checkout with the other pack"), value: moneyText(after, locale: locale))
                        Text(packChangeText("Estimate with saved taxes and deposits held fixed. Fee thresholds are recalculated."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                        difference(before, after, checkout: true)
                    } else {
                        difference(firstCost, secondCost, checkout: false)
                        Text(packChangeText("Item only. We need a complete itemized quote from today to compare checkout totals."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("packChange.week")
            .accessibilityFocused($resultFocus)
            if saved {
                Label(ledgerText("Pack choice saved for checkout review."), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.action)
            } else if value.result.offerA.packsToBuy != 0 {
                if let review = value.review {
                    Button(packChangeFormat("Choose the other pack for %@", review.sourceShop.title)) { save(value, review: review) }
                        .buttonStyle(PrimaryAction()).disabled(saving)
                        .accessibilityIdentifier("packChange.choose")
                } else {
                    NavigationLink {
                        ComparisonView(draft: draft, allowsPersonalPrices: false)
                    } label: {
                        HistoryRouteLabel(packChangeText("Review both sizes in Compare packs"), symbol: "scalemass")
                    }
                }
            }
        }
    }

    @ViewBuilder private func cost(_ pack: PackOffer, _ result: OfferResult) -> some View {
        if let count = result.packsToBuy, let price = pack.price {
            Text(verbatim: pack.label).font(.headline)
            WholePackCalculation(count: count, price: price, total: result.totalCost)
        }
    }

    private func difference(_ first: Money, _ second: Money, checkout: Bool) -> some View {
        let delta = Money(minorUnits: abs(first.minorUnits - second.minorUnits), currency: first.currency)
        let amount = moneyText(delta, locale: locale)
        let message: String
        if first == second {
            message = packChangeText("Both choices cost the same.")
        } else if checkout {
            message = second < first ? packChangeFormat("Checkout is %@ lower with the other pack.", amount)
                : packChangeFormat("Checkout is %@ higher with the other pack.", amount)
        } else {
            message = second < first ? packChangeFormat("The other pack costs %@ less.", amount)
                : packChangeFormat("The other pack costs %@ more.", amount)
        }
        return Text(verbatim: message).font(.headline).foregroundStyle(second < first ? Theme.action : Theme.ink)
    }

    private func save(_ value: Outcome, review: LedgerPackReview) {
        guard !saving, !saved else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                guard authorized(), Calendar.current.isDateInToday(review.reviewedAt),
                      let target = match, target.shop == review.sourceShop, target.line.id == review.lineID,
                      ledger.revision == review.workspaceRevision, ledger.sourceWorkspaceID == review.sourceWorkspaceID,
                      pickup.journeys.first(where: { $0.id == target.shop.id })?.revision == value.journeyRevision,
                      let id = review.request.offerB?.id else { throw LedgerPackError.staleSource }
                let committed = try await review.save(offerID: id, ledger: ledger, pickup: pickup)
                guard committed else { throw LedgerPackError.staleSource }
                if authorized() { saved = true; notice = nil }
            } catch {
                if authorized() { notice = ledgerText("The list or reviewed source changed. Make a new pack review before choosing.") }
            }
        }
    }
}
