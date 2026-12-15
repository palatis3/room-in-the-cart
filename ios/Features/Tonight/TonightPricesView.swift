import SwiftUI
import CoreDomain

struct TonightPricesView: View {
    let estimate: TonightPurchaseEstimate?
    var followsFirstMeal = false
    var hasHandCheckedIngredients = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let estimate, let subtotal = estimate.subtotal {
                LabeledContent(tonightText(estimate.complete ? "Estimated additional groceries" : "Priced groceries so far"),
                               value: dinnerMoney(subtotal))
                    .font(.headline).monospacedDigit()
                ForEach(estimate.packages) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "\(line.package) × \(line.count.formatted()) · \(dinnerMoney(line.cost))")
                            .monospacedDigit()
                        Text(verbatim: "\(line.source) · \(line.observedAt.formatted(date: .abbreviated, time: .omitted))")
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                Group {
                    if hasHandCheckedIngredients {
                        Text(tonightText("This estimate includes measured ingredients only."))
                    } else if estimate.complete && estimate.packages.isEmpty {
                        Text(tonightText(followsFirstMeal ? "No extra packages are needed for the second meal." : "Confirmed pantry food covers these recipe amounts."))
                    } else {
                        Text(tonightText("Based on observed package prices. Check current prices, fees and taxes at checkout."))
                    }
                }
                .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if estimate?.subtotal == nil {
                Text(tonightText("No cost estimate yet")).font(.headline)
            }
            if let omissions = estimate?.omissions, !omissions.isEmpty {
                ForEach(omissions) { omission in
                    Text(verbatim: String(format: tonightText(omission.reason.displayKey), omission.ingredient))
                        .foregroundStyle(Theme.warning)
                }
            } else if estimate?.complete != true {
                Text(tonightText("Some amounts or package prices still need review."))
                    .foregroundStyle(Theme.warning)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("tonight.purchaseEstimate")
    }
}

private extension TonightPurchaseEstimate.OmissionReason {
    var displayKey: String {
        switch self {
        case .productMatch: "%@ needs a reviewed product match."
        case .price: "%@ needs a reviewed pack price."
        case .packageSize: "Check the usable pack size for %@."
        case .usableStock: "Check the amount available for %@."
        case .unitConversion: "Check the package units for %@."
        case .conflictingOffers: "The reviewed pack offers for %@ differ."
        case .eligibility: "Check whether the reviewed pack fits the recipe for %@."
        case .currency: "Check the price currency for %@."
        case .unmeasured: "%@ has no measured recipe amount."
        case .firstMeal: "Check the first meal’s pack estimate for %@."
        }
    }
}

struct SecondMealPricesView: View {
    let first: PantryMealMatcher.Review
    let second: PantryMealMatcher.Review
    let input: TonightMealModel.Input
    let workspaceID: UUID
    let ledgerRevision: Int64
    let pairingRevision: UUID

    var estimate: TonightPurchaseEstimate? {
        guard input.ledgerRevision == ledgerRevision else { return nil }
        return try? TonightPurchaseEstimate.estimate(second, after: first, workspace: input.workspace,
            workspaceID: workspaceID, shopID: input.workspace.selectedShopID, at: Date())
    }

    var body: some View {
        let estimate = estimate
        TonightPricesView(estimate: estimate, followsFirstMeal: true, hasHandCheckedIngredients: first.hasHandCheckedIngredients || second.hasHandCheckedIngredients)
        if let estimate { SecondMealCashReview(estimate: estimate, recipeTitle: second.recipe.title).id(pairingRevision) }
    }
}

private struct SecondMealCashReview: View {
    let estimate: TonightPurchaseEstimate
    let recipeTitle: String
    @FocusState private var editingFee: Bool
    @State private var entered = ""
    @State private var allReviewed = false
    @State private var draft = ""
    @State private var draftReviewed = false
    @State private var editing = false

    private var hasPurchase: Bool { !estimate.complete || !estimate.packages.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let charge = try? DinnerEntry.money(entered, currency: estimate.currency)
            if let charge {
                LabeledContent(tonightText("Added fees, tax and deposits"), value: dinnerMoney(charge))
            }
            if let total = try? estimate.additionalCash(addedCharges: charge, chargesComplete: allReviewed), let known = total.known {
                LabeledContent(tonightText(total.complete ? "Estimated additional cash" : "Known additional cash so far"),
                               value: dinnerMoney(known))
                    .font(.headline).monospacedDigit()
                    .accessibilityIdentifier("tonight.second.cash")
            }
            if hasPurchase {
                if !allReviewed {
                    Text(tonightText("Additional charges still need review."))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
                Button {
                    draft = entered
                    draftReviewed = allReviewed
                    editing = true
                } label: {
                    JournalActionLabel(tonightText("Review additional charges"), systemImage: "plusminus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("tonight.second.fees")
            }
        }
        .onChange(of: estimate) { _, _ in
            entered = ""
            allReviewed = false
            editing = false
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                let preview = draftEstimate
                WorkingForm {
                    WorkingRecordHeading(recipeTitle,
                                         detail: tonightText("Enter only fees, tax and deposits added by buying groceries for this second meal. Exclude charges already due for your shop."),
                                         systemImage: "basket")
                    Section {
                        let label = String(format: tonightText("Known added charges in %@"), estimate.currency.rawValue)
                        WorkingField(label, onTitleTap: { editingFee = true }) {
                            TextField("", text: $draft)
                                .textFieldStyle(WorkingInputStyle())
                                .keyboardType(.decimalPad)
                                .focused($editingFee)
                                .accessibilityIdentifier("tonight.second.feeAmount")
                        }
                        if preview == nil {
                            Text(tonightText("Check the added charges. Enter zero or a positive amount with up to two decimal places."))
                                .font(.subheadline).foregroundStyle(Theme.warning)
                        }
                        Toggle(tonightText("All additional charges reviewed"), isOn: $draftReviewed)
                            .disabled(draft.isEmpty)
                    } footer: {
                        Text(tonightText("Enter 0 for no added charges. Leave blank if unknown."))
                    }
                    if let preview, let known = preview.known {
                        LabeledContent(tonightText(preview.complete ? "Estimated additional cash" : "Known additional cash so far"),
                                       value: dinnerMoney(known))
                            .font(.headline).monospacedDigit()
                            .accessibilityIdentifier("tonight.second.draftCash")
                    }
                }
                .keyboardDoneAction(visible: editingFee, title: dinnerText("Done"), identifier: "tonight.second.done") { editingFee = false }
                .navigationTitle(tonightText("Review additional charges"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(tonightText("Cancel")) { editing = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(tonightText("Use in estimate")) {
                            entered = draft
                            allReviewed = !draft.isEmpty && draftReviewed
                            editing = false
                        }
                        .disabled(preview == nil)
                    }
                }
            }
        }
    }

    // An empty draft is valid and can leave cash unknown. Only a failed calculation blocks confirmation.
    private var draftEstimate: (known: Money?, complete: Bool)? {
        do {
            let charge = try DinnerEntry.money(draft, currency: estimate.currency)
            guard charge != nil || draft.isEmpty else { return nil }
            return try estimate.additionalCash(addedCharges: charge, chargesComplete: draftReviewed)
        } catch { return nil }
    }
}
