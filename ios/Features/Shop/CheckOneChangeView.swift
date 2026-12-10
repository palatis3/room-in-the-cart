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
                    Section(changeText("Pickup draft saved")) {
                        WorkingRecordHeading(shop.title, detail: shop.basis.branch, systemImage: "basket")
                        Text(comparisonCurrencyText(shop.basis.currency))
                        LabeledContent(pTr("Retailer preview total"), value: shop.basis.retailerPreview?.total.map(pMoney) ?? pTr("Unresolved"))
                    }
                    Button(pTr("Done")) { dismiss() }.accessibilityIdentifier("oneChange.finish")
                }.navigationTitle(Self.title).navigationBarTitleDisplayMode(.inline)
            } else if ledger.shop != nil {
                LedgerCheckoutEntry(ledger: ledger, pickup: pickup)
            } else {
                WorkingForm {
                    contextFields
                    pricingFields
                    Section {
                        Button(changeText("Review this change")) {
                            field = nil
                            do { review = try draft.review(in: ledger); self.error = nil }
                            catch { self.error = changeText("Check the change, store, source and amounts, and confirm the previews cover the same pickup.") }
                        }.buttonStyle(PrimaryAction()).disabled(!ledger.ready || ledger.hasPendingSave)
                            .accessibilityIdentifier("oneChange.review")
                        if let error { Text(error).foregroundStyle(Theme.warning) }
                        Button(changeText("Leave without saving")) { dismiss() }
                    }
                    if ledger.error != nil || ledger.hasPendingSave { LedgerSaveStatus(model: ledger) }
                }
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .scrollDismissesKeyboard(.interactively)
                .keyboardDoneAction(visible: field != nil, title: pTr("Done"), identifier: "oneChange.done") { field = nil }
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
                        Text(changeText("Save both retailer previews in a private draft named for this change. You can add the shopping list later."))
                        if frozen.requiresOverageAgreement {
                            Toggle(changeText("I accept this overage for this draft."), isOn: Binding(
                                get: { acceptedOverageID == frozen.id }, set: { acceptedOverageID = $0 ? frozen.id : nil }))
                                .accessibilityIdentifier("oneChange.acceptOverage")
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
            WorkingRecordHeading(changeText("Compare two retailer previews"),
                                 detail: changeText("Use the totals before and after the change."),
                                 systemImage: "arrow.left.arrow.right")
            changeField(changeText("Proposed change"), $draft.change, id: "change")
            changeField(changeText("Store and branch"), $draft.branch, id: "branch")
            changeField(changeText("Source of these prices"), $draft.source, id: "source")
            DatePicker(pTr("Observed"), selection: $draft.observed)
            Toggle(changeText("Record the pickup date and time"), isOn: Binding(
                get: { draft.slot != nil }, set: { draft.slot = $0 ? Date() : nil }))
            if let slot = Binding($draft.slot) { DatePicker(pTr("Pickup or delivery slot"), selection: slot) }
        }
    }

    private var pricingFields: some View {
        Section(pTr("Whole checkout")) {
            GroceryCurrencyPicker(selection: $draft.currency)
                .disabled(draft.hasMoneyEntries)
                .accessibilityIdentifier("oneChange.currency")
            if draft.hasMoneyEntries {
                Text(changeText("Clear both checkout totals and the cap to change currency."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            changeField(groceryCurrencyLabel("Current checkout total (%@)", draft.currency), $draft.before, id: "before", money: true)
            Toggle(changeText("Current total includes every item and charge"), isOn: $draft.beforeIncludesCharges)
                .accessibilityIdentifier("oneChange.beforeIncludesCharges")
            changeField(groceryCurrencyLabel("Changed checkout total (%@)", draft.currency), $draft.after, id: "after", money: true)
            Toggle(changeText("Changed total includes every item and charge"), isOn: $draft.afterIncludesCharges)
                .accessibilityIdentifier("oneChange.afterIncludesCharges")
            Text(changeText("Check fees, promotions, discounts, tax and deposits on each preview. Leave an unknown amount blank."))
            changeField(groceryCurrencyLabel("Firm whole-pickup cap (%@, optional)", draft.currency), $draft.cap, id: "cap", money: true)
            Toggle(changeText("Both previews use the same pickup slot and keep the other quantities and protected portions."), isOn: $draft.samePickup)
                .accessibilityIdentifier("oneChange.samePickup")
        }
    }

    private func invalidateBasis() {
        draft.samePickup = false
        draft.beforeIncludesCharges = false
        draft.afterIncludesCharges = false
    }

    private func changeField(_ title: String, _ value: Binding<String>, id: String, money: Bool = false) -> some View {
        WorkingField(title, onTitleTap: { field = id }) {
            TextField("", text: value)
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(money ? .decimalPad : .default)
                .focused($field, equals: id)
                .accessibilityIdentifier("oneChange." + id)
        }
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
    var body: some View {
        Section {
            WorkingRecordHeading(proof.name, detail: proof.basis.branch, systemImage: "arrow.left.arrow.right")
            Text(comparisonCurrencyText(proof.basis.currency))
            Text(proof.basis.slot.map { ledgerDate($0, zone: proof.basis.timeZoneIdentifier) }
                 ?? changeText("Same pickup slot, time unrecorded"))
            if let evidence = proof.basis.retailerPreview {
                Text(evidence.source)
                Text(ledgerDate(evidence.capturedAt, zone: proof.basis.timeZoneIdentifier))
            }
            if let cap = proof.basis.cap { LabeledContent(pTr("Spending cap"), value: pMoney(cap)) }
        }
        if let delta = comparison.change {
            LabeledContent(changeText("Change in checkout total"), value: pMoney(delta))
                .font(.headline).monospacedDigit().accessibilityIdentifier("oneChange.difference")
        } else { Text(changeText("The difference is unresolved.")) }
        observation(changeText("Before this change"), proof.before, result: comparison.before)
        observation(changeText("After this change"), proof.after, result: comparison.after)
    }

    private func observation(_ title: String, _ observation: LedgerCheckoutChange.Observation, result: CheckoutResult) -> some View {
        Section(title) {
            if let amount = observation.amount, !observation.includesAllCharges {
                LabeledContent(changeText("Amount shown by retailer"), value: pMoney(amount))
            }
            Text(observation.includesAllCharges ? changeText("All items, fees, discounts, tax and deposits")
                 : changeText("Included charges have not been confirmed.")).font(.footnote)
            PickupResultView(result: result)
        }
    }
}
