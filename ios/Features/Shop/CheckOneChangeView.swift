import SwiftUI
import CoreDomain

struct OneChangeDraft {
    private var selectedCurrency: Currency
    var currency: Currency {
        get { selectedCurrency }
        set { if !hasMoneyEntries { selectedCurrency = newValue } }
    }
    var hasMoneyEntries: Bool { !before.isEmpty || !after.isEmpty || !cap.isEmpty }

    init(currency: Currency = .groceryDefault()) { selectedCurrency = currency }

    var change = ""
    var branch = ""
    var source = ""
    var observed = Date()
    var slot: Date?
    var before = ""
    var after = ""
    var cap = ""
    var beforeIncludesCharges = false
    var afterIncludesCharges = false
    var samePickup = false

    @MainActor func review(in ledger: LedgerModel) throws -> OneChangeReview {
        let name = change.trimmingCharacters(in: .whitespacesAndNewlines)
        let location = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidence = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !location.isEmpty, !evidence.isEmpty, samePickup,
              ledger.ready, ledger.shop == nil, let workspaceID = ledger.sourceWorkspaceID else {
            throw CheckoutError.incomparableBasis
        }
        let id = UUID()
        let beforeObservation = LedgerCheckoutChange.Observation(amount: try ComparisonModel.money(before, currency: currency), includesAllCharges: beforeIncludesCharges)
        let afterObservation = LedgerCheckoutChange.Observation(amount: try ComparisonModel.money(after, currency: currency), includesAllCharges: afterIncludesCharges)
        let preview = LedgerRetailerPreview(total: afterObservation.confirmedTotal, source: evidence, capturedAt: observed,
            includedCharges: afterIncludesCharges ? [changeText("All items, fees, discounts, tax and deposits")] : [])
        let basis = ShopBasis(branch: location, slot: slot, cap: try ComparisonModel.money(cap, currency: currency), currency: currency, retailerPreview: preview)
        let proof = LedgerCheckoutChange(name: name, basis: basis, before: beforeObservation, after: afterObservation)
        let comparison = try proof.comparison(for: id)
        let shop = ShoppingLedger(id: id, title: name, basis: basis, initialCheckoutChange: proof)
        return OneChangeReview(shop: shop, proof: proof, comparison: comparison, workspaceID: workspaceID, revision: ledger.revision)
    }
}

struct OneChangeReview: Identifiable {
    let shop: ShoppingLedger
    let proof: LedgerCheckoutChange
    let comparison: CheckoutComparison
    let workspaceID: UUID
    let revision: Int64
    var id: UUID { shop.id }

    var requiresOverageAgreement: Bool {
        if case .over = comparison.after.cap { return true }
        return false
    }

    @MainActor func save(in ledger: LedgerModel, acceptedOverageFor reviewID: UUID? = nil) async -> Bool {
        guard !requiresOverageAgreement || reviewID == id else { return false }
        guard ledger.sourceWorkspaceID == workspaceID else { return false }
        return await ledger.change(key: "one-change-\(id)") { workspace in
            guard workspace.selectedShopID == nil, ledger.revision == revision else { throw LedgerError.stalePreview }
            workspace.shops.append(shop)
            workspace.selectedShopID = id
        }
    }
}

struct CheckOneChangeView: View {
    static var title: String { changeText("Check one change") }
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = OneChangeDraft()
    @State private var review: OneChangeReview?
    @State private var savedChoiceID: UUID?
    @State private var acceptedOverageID: UUID?
    @State private var error: String?
    @FocusState private var field: String?

    var body: some View {
        Group {
            if let shop = ledger.shop, shop.id == savedChoiceID {
                WorkingForm {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(changeText("Pickup draft saved"), systemImage: "checkmark.circle.fill")
                                .font(.headline).foregroundStyle(Theme.action)
                            Text(verbatim: shop.title).marketJournalTitle(.title2)
                            Text(verbatim: shop.basis.branch)
                            Divider()
                            LabeledContent(pTr("Retailer preview total"),
                                           value: shop.basis.retailerPreview?.total.map(pMoney) ?? pTr("Unresolved"))
                                .font(.headline).monospacedDigit()
                            Text(comparisonCurrencyText(shop.basis.currency)).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        .shopPaper().listRowInsets(EdgeInsets())
                        Text(shopText("This private draft is ready for your shopping list. No order was placed."))
                        Button(pTr("Done")) { dismiss() }
                            .buttonStyle(PrimaryAction()).accessibilityIdentifier("oneChange.finish")
                    }
                }.navigationTitle(Self.title).navigationBarTitleDisplayMode(.inline)
            } else if ledger.shop != nil {
                LedgerCheckoutEntry(ledger: ledger, pickup: pickup)
            } else {
                VStack(spacing: 0) {
                    WorkingForm {
                        contextFields
                        pricingFields
                        Section {
                            if let error {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(Theme.warning)
                            }
                            Button(changeText("Review this change")) {
                                field = nil
                                do { review = try draft.review(in: ledger); self.error = nil }
                                catch { self.error = reviewError }
                            }.buttonStyle(PrimaryAction()).disabled(!ledger.ready || ledger.hasPendingSave)
                                .accessibilityIdentifier("oneChange.review")
                            Button(changeText("Leave without saving")) { dismiss() }
                        }
                        if ledger.error != nil || ledger.hasPendingSave { LedgerSaveStatus(model: ledger) }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    // Keep Done outside the scrolling form. Changing its safe-area
                    // inset while the first field takes focus can move that field.
                    if field != nil {
                        FocusedDoneBar(title: pTr("Done"), identifier: "oneChange.done",
                                       containerIdentifier: "oneChange.keyboardBar") { field = nil }
                    }
                }
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .onChange(of: field) { if field != nil { error = nil } }
                .onChange(of: draft.samePickup) { error = nil }
                .onChange(of: draft.before) { draft.beforeIncludesCharges = false }
                .onChange(of: draft.after) { draft.afterIncludesCharges = false }
                .onChange(of: draft.change) { invalidateBasis() }
                .onChange(of: draft.branch) { invalidateBasis() }
                .onChange(of: draft.slot) { invalidateBasis() }
                .onChange(of: draft.source) { invalidateBasis() }
                .onChange(of: draft.observed) { invalidateBasis() }
            }
        }
        .task { await ledger.open() }
        .sheet(item: $review) { frozen in
            NavigationStack {
                WorkingForm {
                    OneChangeEvidence(proof: frozen.proof, comparison: frozen.comparison)
                    Section {
                        Label(changeText("Save both retailer previews in a private draft named for this change. You can add the shopping list later."),
                              systemImage: "lock").font(.subheadline)
                        if case let .over(_, overage) = frozen.comparison.after.cap {
                            Text(shopFormat("The changed total is %@ over your cap.", pMoney(overage)))
                                .font(.headline).monospacedDigit().foregroundStyle(Theme.warning)
                            Toggle(changeText("I accept this overage for this draft."), isOn: Binding(
                                get: { acceptedOverageID == frozen.id }, set: { acceptedOverageID = $0 ? frozen.id : nil }))
                                .accessibilityIdentifier("oneChange.acceptOverage")
                        }
                        if !ledger.saving, ledger.revision != frozen.revision || ledger.sourceWorkspaceID != frozen.workspaceID {
                            Text(shopText("This preview is out of date. Cancel it and review the current pickup."))
                                .foregroundStyle(Theme.warning)
                        }
                        Button(changeText("Save changed preview as a new pickup")) {
                            savedChoiceID = frozen.id
                            Task { if await frozen.save(in: ledger, acceptedOverageFor: acceptedOverageID) { review = nil } }
                        }.buttonStyle(PrimaryAction()).disabled(ledger.saving || ledger.hasPendingSave
                                   || (frozen.requiresOverageAgreement && acceptedOverageID != frozen.id)
                                   || ledger.revision != frozen.revision || ledger.sourceWorkspaceID != frozen.workspaceID)
                        .accessibilityIdentifier("oneChange.save")
                        if ledger.hasPendingSave || ledger.error != nil { LedgerSaveStatus(model: ledger) { review = nil } }
                    }
                }.navigationTitle(changeText("Review this change")).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button(pTr("Cancel preview")) { review = nil }
                    } }
            }
        }
    }

    private var contextFields: some View {
        Section {
            ShopHeading(changeText("Compare two retailer previews"),
                        detail: changeText("Use the totals before and after the change."), pose: .basket)
                .listRowInsets(EdgeInsets())
            changeField(changeText("Proposed change"), $draft.change, id: "change")
            changeField(changeText("Store and branch"), $draft.branch, id: "branch")
            changeField(changeText("Source of these prices"), $draft.source, id: "source")
            DatePicker(pTr("Observed"), selection: $draft.observed)
            Toggle(changeText("Record the pickup date and time"), isOn: Binding(
                get: { draft.slot != nil }, set: { draft.slot = $0 ? Date() : nil }))
            if let slot = Binding($draft.slot) { DatePicker(pTr("Pickup or delivery slot"), selection: slot) }
        }
    }

    @ViewBuilder private var pricingFields: some View {
        Section(pTr("Whole checkout")) {
            GroceryCurrencyPicker(selection: $draft.currency)
                .disabled(draft.hasMoneyEntries)
                .accessibilityIdentifier("oneChange.currency")
            if draft.hasMoneyEntries {
                Text(changeText("Clear both checkout totals and the cap to change currency."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        }
        Section {
            Text(changeText("Check fees, promotions, discounts, tax and deposits on each preview. Leave an unknown amount blank."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            changeField(groceryCurrencyLabel("Current checkout total (%@)", draft.currency), $draft.before, id: "before", money: true)
            Toggle(changeText("Current total includes every item and charge"), isOn: $draft.beforeIncludesCharges)
                .accessibilityIdentifier("oneChange.beforeIncludesCharges")
        }
        Section {
            changeField(groceryCurrencyLabel("Changed checkout total (%@)", draft.currency), $draft.after, id: "after", money: true)
            Toggle(changeText("Changed total includes every item and charge"), isOn: $draft.afterIncludesCharges)
                .accessibilityIdentifier("oneChange.afterIncludesCharges")
        }
        Section {
            changeField(groceryCurrencyLabel("Firm whole-pickup cap (%@, optional)", draft.currency), $draft.cap, id: "cap", money: true)
            Toggle(changeText("Both previews use the same pickup slot and keep the other quantities and protected portions."), isOn: $draft.samePickup)
                .accessibilityIdentifier("oneChange.samePickup")
        }
    }

    private var reviewError: String {
        if [draft.change, draft.branch, draft.source].contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return shopText("Enter the proposed change, store and price source.")
        }
        if [draft.before, draft.after].allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return shopText("Enter at least one checkout total.")
        }
        for value in [draft.before, draft.after, draft.cap] where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if (try? ComparisonModel.money(value, currency: draft.currency)) == nil {
                return groceryCurrencyLabel("Enter a price in %@ with up to two decimal places.", draft.currency)
            }
        }
        if !draft.samePickup {
            return shopText("Confirm that the pickup slot, quantities and protected portions match.")
        }
        return changeText("Check the change, store, source and amounts, and confirm the previews cover the same pickup.")
    }

    private func invalidateBasis() {
        draft.samePickup = false
        draft.beforeIncludesCharges = false
        draft.afterIncludesCharges = false
    }

    private func changeField(_ title: String, _ value: Binding<String>, id: String, money: Bool = false) -> some View {
        WorkingField(title) {
            TextField("", text: value)
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(money ? .decimalPad : .default)
                .focused($field, equals: id)
                .accessibilityIdentifier("oneChange." + id)
        }
        // The caption, text and padded edges all focus the same native field.
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { field = id })
    }
}

struct SavedCheckoutChangeView: View {
    static var title: String { changeText("Saved checkout change") }
    let proof: LedgerCheckoutChange
    let shopID: UUID
    var body: some View {
        WorkingForm {
            if let comparison = try? proof.comparison(for: shopID) {
                OneChangeEvidence(proof: proof, comparison: comparison)
            } else { Text(changeText("The saved comparison could not be verified.")) }
        }.navigationTitle(Self.title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct OneChangeEvidence: View {
    let proof: LedgerCheckoutChange
    let comparison: CheckoutComparison
    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: proof.name).marketJournalTitle(.title2)
                let branch = Text(verbatim: proof.basis.branch).font(.headline)
                if let evidence = proof.basis.retailerPreview {
                    let source = Text(verbatim: evidence.source).font(.subheadline).foregroundStyle(Theme.secondary)
                    ShopValuePair {
                        branch
                        source
                    }
                } else {
                    branch
                }
                Divider()
                if let delta = comparison.change {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(changeText("Change in checkout total")).font(.subheadline).foregroundStyle(Theme.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: delta.minorUnits == 0 ? "equal" : delta.minorUnits < 0 ? "arrow.down.right" : "arrow.up.right")
                                .font(.headline).accessibilityHidden(true)
                            Text(pMoney(delta)).font(.title.bold()).monospacedDigit()
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("oneChange.difference")
                } else {
                    Label(changeText("The difference is unresolved."), systemImage: "questionmark.circle")
                        .font(.headline).foregroundStyle(Theme.warning)
                }
                if let cap = proof.basis.cap {
                    LabeledContent(pTr("Spending cap"), value: pMoney(cap)).monospacedDigit()
                }
                Text(comparisonCurrencyText(proof.basis.currency)).font(.footnote).foregroundStyle(Theme.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .shopPaper().listRowInsets(EdgeInsets())
        }
        Section {
            // Show both totals and their relationship to the same cap together.
            observation(changeText("Before this change"), proof.before, result: comparison.before)
            observation(changeText("After this change"), proof.after, result: comparison.after)
        }
        Section {
            VStack(alignment: .leading, spacing: 5) {
                if let evidence = proof.basis.retailerPreview {
                    LabeledContent(pTr("Observed"), value: previewDate(evidence.capturedAt))
                }
                if let slot = proof.basis.slot {
                    LabeledContent(pTr("Pickup or delivery slot"), value: previewDate(slot))
                } else {
                    Text(changeText("Same pickup slot, time unrecorded"))
                }
            }
            .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    private func previewDate(_ date: Date) -> String {
        let identifier = proof.basis.timeZoneIdentifier
        guard let zone = TimeZone(identifier: identifier) else { return ledgerDate(date, zone: identifier) }
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: zone)
        let name = zone.localizedName(for: zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard, locale: locale)
        return style.format(date) + " · " + (name ?? identifier)
    }

    private func observation(_ title: String, _ observation: LedgerCheckoutChange.Observation, result: CheckoutResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).marketJournalTitle(.title3).accessibilityAddTraits(.isHeader)
            if observation.confirmedTotal != nil {
                PickupResultView(result: result)
            } else {
                // This screen captures a single preview total. An unknown total has no priced components.
                LabeledContent(pTr("Retailer preview total"), value: pTr("Unresolved"))
                    .font(.headline).foregroundStyle(Theme.warning)
                if let amount = observation.amount {
                    LabeledContent(changeText("Amount shown by retailer"), value: pMoney(amount)).monospacedDigit()
                }
                if proof.basis.cap != nil {
                    Text(pTr("Whether this fits the cap is unresolved")).foregroundStyle(Theme.warning)
                }
            }
            Text(observation.includesAllCharges ? changeText("All items, fees, discounts, tax and deposits")
                 : changeText("Included charges have not been confirmed."))
                .font(.footnote).foregroundStyle(observation.includesAllCharges ? Theme.secondary : Theme.warning)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
