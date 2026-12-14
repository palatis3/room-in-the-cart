import SwiftUI
import UIKit
import CoreDomain

extension PickupJourney {
    var pickupHistoryTitle: String {
        if let context, !context.storeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [context.storeID, context.branchID].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return basket?.current.lines.first?.name ?? urgent.first?.meal ?? stockLots.first?.name ?? pTr("Pickup")
    }

    var pickupSavedLabel: String {
        String(format: pTr("Saved %@"), savedAt.formatted(date: .abbreviated, time: .shortened))
    }

    var pickupPhaseLabel: String? {
        guard let phase = basket?.phase else { return nil }
        switch phase {
        case .reportedPlaced: return pTr("Placement reported · original order locked")
        case .frozen: return pTr("Frozen · placement unconfirmed")
        case .draft: return pTr("Draft · no order placed")
        }
    }
}

struct PickupHomeView: View {
    @ObservedObject var model: PickupModel
    @Environment(\.pickupLedger) private var ledger
    @State private var choosingPickup = false
    @State private var nextShopRequested = false
    @AccessibilityFocusState private var nextShopFocused: Bool
    var body: some View {
        JournalList {
            PickupSaveStatus(model: model)
            if let value = model.journey {
                Section {
                    let shop = ledger?.shop
                    let title = shop?.id == value.id ? shop?.title : nil
                    ShopHeading(title ?? value.pickupHistoryTitle, detail: value.pickupSavedLabel,
                                pose: value.basket?.phase == .reportedPlaced ? .checked :
                                    value.basket?.phase == .frozen ? .share : .basket)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("pickup.workingSource")
                        .privacySensitive()
                    if model.journeys.count > 1 { pickupSwitcher }
                    if value.isFreshNextShopDraft, let ledger {
                        NavigationLink(pTr("Open next shopping list")) { PickupListBridgeView(model: model, ledger: ledger, journeyID: value.id) }
                    }
                    if let closed = value.closedAt {
                        LabeledContent(pTr("Closed"), value: closed.formatted())
                    }
                    if let basket = value.basket, let phaseLabel = value.pickupPhaseLabel {
                        Label(phaseLabel,
                              systemImage: basket.phase == .reportedPlaced ? "lock" : basket.phase == .frozen ? "clock" : "pencil")
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                }
                PickupStockBasisNotice(model: model)
                if let basket = value.basket {
                    Section(pTr("Order review")) {
                        if value.isAtHomeOnlyPlan {
                            NavigationLink(ledgerText("Use-at-home plan")) { LedgerAtHomePlanView(model: model) }
                        } else if basket.phase != .reportedPlaced {
                            let estimate = basket.phase == .draft ? model.result : nil
                            if basket.phase == .draft {
                                let detail = estimate.map { shopFormat("Estimate · %@ · %@", pickupScopeLabel($0.scope), pickupResultText($0)) }
                                    ?? shopText("Check item prices, fees and tax.")
                                NavigationLink { PickupCheckoutView(model: model) } label: {
                                    ShopActionLabel(pTr("Review whole checkout"), detail: detail, systemImage: "list.clipboard")
                                }
                                .accessibilityLabel(pTr("Review whole checkout"))
                                .accessibilityValue(detail)
                            }
                            let handoff = basket.phase == .frozen
                                ? shopText("Open the dated copy or report an order you placed.")
                                : estimate != nil ? shopText("Freeze a dated copy to take to the store.") : nil
                            NavigationLink { PickupHandoffView(model: model, shopID: value.id) } label: {
                                ShopActionLabel(pTr("Prepare retailer handoff"), detail: handoff, systemImage: "square.and.arrow.up")
                            }
                            .accessibilityLabel(pTr("Prepare retailer handoff"))
                            .accessibilityHint(handoff ?? "")
                        } else {
                            NavigationLink { PickupHandoffView(model: model, shopID: value.id) } label: {
                                ShopActionLabel(pTr("View placed order"), systemImage: "doc.text")
                            }.accessibilityLabel(pTr("View placed order"))
                        }
                    }
                }
                if value.pickup != nil {
                    Section(pTr("Offers and arrival")) {
                        if value.retailerOrderLines.isEmpty && value.offers.isEmpty {
                            Text(pTr("All ordered items were cancelled.")).foregroundStyle(Theme.secondary)
                        } else {
                            NavigationLink { PickupOfferView(model: model) } label: {
                                WorkingRouteLabel(pTr("Review a store offer"), systemImage: "tag")
                            }.accessibilityLabel(pTr("Review a store offer"))
                        }
                        NavigationLink { PickupArrivalView(model: model) } label: {
                            WorkingRouteLabel(pTr("Record what came home"), systemImage: "shippingbox")
                        }.accessibilityLabel(pTr("Record what came home"))
                        NavigationLink { PickupSettlementView(model: model) } label: {
                            WorkingRouteLabel(pTr("Close the pickup"), systemImage: "doc.text")
                        }.accessibilityLabel(pTr("Close the pickup"))
                    }
                }
                Section(pTr("Meals")) {
                    NavigationLink { PickupRepairView(model: model) } label: {
                        WorkingRouteLabel(pTr("Repair a meal"), systemImage: "fork.knife")
                    }.accessibilityLabel(pTr("Repair a meal"))
                    NavigationLink { PickupCookView(model: model) } label: {
                        WorkingRouteLabel(pTr("Tell the cook"), systemImage: "text.bubble")
                    }.accessibilityLabel(pTr("Tell the cook"))
                    if value.basket == nil, !value.urgent.isEmpty, value.closedAt == nil {
                        Button(pTr("Close this meal plan")) {
                            Task { await model.change { current in
                                guard current.id == value.id, current.revision == value.revision,
                                      current.closedAt == nil else { throw CocoaError(.validationMissingMandatoryProperty) }
                                current.closedAt = model.stockReviewDate
                            } }
                        }.disabled(model.hasPendingSave)
                    }
                }
                Section {
                    Button(pTr("Start the next shop")) { nextShopRequested = true }.accessibilityFocused($nextShopFocused)
                }
            } else {
                if !model.journeys.isEmpty { pickupSwitcher }
                Text(pTr("Review your shopping list to begin checkout. You can also repair a meal without an order."))
            }
            Section(pTr("Food at home")) {
                NavigationLink {
                    PickupStockEntryView(model: model, title: pTr("Confirm pantry or freezer food"))
                } label: {
                    WorkingRouteLabel(pTr("Confirm pantry or freezer food"), systemImage: "shippingbox")
                }.accessibilityLabel(pTr("Confirm pantry or freezer food"))
                NavigationLink { UrgentRepairView(model: model) } label: {
                    WorkingRouteLabel(UrgentRepairView.entryTitle, systemImage: "clock")
                }.accessibilityLabel(UrgentRepairView.entryTitle)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(pTr("Pickup"))
        .modifier(PickupNextShopRoute(model: model, requested: $nextShopRequested) { nextShopFocused = true })
        .task { await model.load() }
        .disabled(model.saving)
    }

    private var pickupSwitcher: some View {
        DisclosureGroup(pTr("Switch pickup or meal plan"), isExpanded: $choosingPickup) {
            ForEach(model.journeys) { pickup in
                let selected = model.selectedID == pickup.id
                Button {
                    guard !model.saving, !model.hasPendingSave,
                          model.journeys.contains(where: { $0.id == pickup.id }) else { return }
                    model.selectedID = pickup.id
                    choosingPickup = false
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: pickup.pickupHistoryTitle).font(.headline)
                            if let first = pickup.basket?.current.lines.first?.name, first != pickup.pickupHistoryTitle {
                                Text(verbatim: first).font(.subheadline)
                            }
                            Text(verbatim: pickup.pickupSavedLabel).font(.subheadline).foregroundStyle(Theme.secondary)
                            if pickup.closedAt != nil { Text(pTr("Closed")) }
                            else if let phase = pickup.pickupPhaseLabel { Text(phase) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("pickup.choose." + pickup.id.uuidString)
                .privacySensitive()
            }
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pickup.switch"))
        .disabled(model.hasPendingSave)
    }
}

struct PickupStockBasisNotice: View {
    @ObservedObject var model: PickupModel
    @Environment(\.pickupLedger) private var ledger
    var body: some View {
        if !model.hasCurrentBasketStockBasis {
            Section {
                Text(ledgerText("Confirmed stock changed. Review ingredient needs and whole packs before continuing checkout."))
                    .foregroundStyle(Theme.warning).accessibilityIdentifier("pickupStockBasisStale")
                if let ledger, let journeyID = model.journey?.id {
                    PickupIngredientListLink(ledger: ledger, journeyID: journeyID)
                }
            }
        }
    }
}

struct PickupSaveStatus: View {
    static let errorAnchor = "pickup-save-error"
    @ObservedObject var model: PickupModel
    var onRetried: (() -> Void)? = nil
    var body: some View {
        if let error = model.error {
            Section {
                Text(error).foregroundStyle(Theme.error)
                    .accessibilityIdentifier(Self.errorAnchor).id(Self.errorAnchor)
                if model.hasPendingSave {
                    Button(pTr("Retry save")) { Task { if await model.retrySave() { onRetried?() } } }
                    Button(pTr("Discard unsaved change"), role: .destructive) { Task { await model.discardPendingSafely() } }
                } else if !model.ready { Button(pTr("Retry opening")) { Task { await model.load() } } }
            }
        }
        if model.saving { ProgressView(pTr("Saving on this device")) }
    }
}

struct PickupEvidenceField<Field: Hashable>: View {
    let title: String
    @Binding var amount: String
    let focus: FocusState<Field?>.Binding
    let field: Field
    var identifier: String? = nil
    var quantity: String? = nil

    var body: some View {
        // The accessibility frame includes the caption and the gap above the
        // editor. Make the whole row focusable without taking over text selection.
        labeledAmount
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = field })
    }

    @ViewBuilder private var labeledAmount: some View {
        if let quantity {
            VStack(alignment: .leading, spacing: 5) {
                LabeledContent(title, value: quantity)
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                input.accessibilityIdentifier(identifier ?? title)
                    .accessibilityLabel(Text(verbatim: title + ", " + quantity))
            }.padding(.vertical, 3)
        } else {
            WorkingField(title) { namedInput }
        }
    }

    @ViewBuilder private var namedInput: some View {
        if let identifier { input.accessibilityIdentifier(identifier) }
        else { input }
    }

    private var input: some View {
        TextField("", text: $amount)
            .textFieldStyle(WorkingInputStyle())
            .controlSize(.large)
            .keyboardType(.decimalPad).monospacedDigit()
            .focused(focus, equals: field)
            .accessibilityHint(pTr("Leave blank when unknown; enter zero only if confirmed."))
    }
}
@MainActor func pickupEvidence(_ text: String) throws -> CostEvidence {
    if let money = try ComparisonModel.money(text) { return .exact(money) }
    return .unknown(reason: pTr("Not confirmed"))
}
func pickupResultText(_ result: CheckoutResult) -> String {
    if let exact = result.total.exact { return pMoney(exact) }
    if let upper = result.total.upperBound { return "\(pMoney(result.total.lowerBound)) – \(pMoney(upper))" }
    if result.total.lowerBound.minorUnits == 0 { return shopText("Total unresolved") }
    return "\(pTr("At least")) \(pMoney(result.total.lowerBound)) · \(pTr("total unresolved"))"
}
private func pickupLinePriceTitle(_ name: String) -> String {
    String(format: pTr("Price for %@"), name)
}

private func pickupComponentName(_ component: String) -> String {
    if component.hasPrefix("line:") { return pTr("Item price") }
    if component.hasPrefix("fee:") { return pTr("Retailer fee") }
    if component.hasPrefix("discount:") { return pTr("Discount") }
    switch component {
    case "inclusiveTotal": return pTr("Inclusive total")
    case "lineSet": return pTr("Remaining original items")
    case "tax": return pTr("Tax")
    case "deposits": return pTr("Deposits and other charges")
    default: return pTr("Unresolved")
    }
}
struct PickupResultView: View {
    let result: CheckoutResult
    var pricing: CheckoutPricing? = nil
    var showsPriceCoverage = true

    private var uncertaintyDescriptions: [String] {
        guard !result.uncertainties.isEmpty else { return [] }
        var lineNames: [String: String] = [:]
        if case let .components(lines, _, _, _, _, _)? = pricing {
            for line in lines { lineNames["line:\(line.id.uuidString)"] = line.name }
        }
        return result.uncertainties.map { issue in
            let label = lineNames[issue.component].map(pickupLinePriceTitle) ?? pickupComponentName(issue.component)
            return "\(label): \(pTr(issue.reason))"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(shopFormat("Estimate · %@", pickupScopeLabel(result.scope)))
                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
            Text(pickupResultText(result)).marketJournalTitle(.title).monospacedDigit()
            if showsPriceCoverage, case let .components(lines, _, _, _, _, _)? = pricing, !lines.isEmpty {
                let priced = lines.filter { line in
                    if case .exact = line.cost { return true }
                    return false
                }.count
                Text(shopFormat("Exact item prices · %lld of %lld", Int64(priced), Int64(lines.count)))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            switch result.cap {
            case .notProvided: Text(pTr("No spending cap supplied"))
            case .scopeMismatch: Text(pTr("Cap and checkout cover different commitments")).foregroundStyle(Theme.warning)
            case .unresolved: Text(pTr("Whether this fits the cap is unresolved")).foregroundStyle(Theme.warning)
            case let .within(_, headroom): Text("\(pTr("Within this scope’s cap · room remaining")) \(pMoney(headroom))")
            case let .over(_, overage): Text("\(pTr("Over this scope’s cap by")) \(pMoney(overage))").foregroundStyle(Theme.warning)
            }
            if !result.uncertainties.isEmpty {
                Divider()
                Text(shopText("Still to check")).font(.headline).foregroundStyle(Theme.warning)
            }
            ForEach(Array(uncertaintyDescriptions.enumerated()), id: \.offset) { _, description in
                Text(verbatim: description).font(.body).foregroundStyle(Theme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PickupCheckoutView: View {
    @ObservedObject var model: PickupModel
    var fromHandoff = false
    @Environment(\.dismiss) private var dismiss
    @State private var handoffID: UUID?
    private enum Field: Hashable {
        case store, branch, slot, source, cap, total, line(UUID), fee, threshold, discount, tax, deposits, hold, funds
    }
    @FocusState private var field: Field?
    @State private var draft = PickupCheckoutDraft()
    private struct QuoteReview: Identifiable {
        let id = UUID()
        let draft: PickupCheckoutDraft
        let quote: CheckoutQuote
        let cap: CheckoutCap?
    }
    @State private var quoteReview: QuoteReview?
    @State private var reviewingReplacement = false
    @State private var reopeningCurrent = false
    @State private var selected: Set<UUID> = []
    @State private var preview: PickupDeferralReview?
    @State private var formError: String?
    @State private var comparingHold = false
    @State private var hold = ""
    @State private var availableFunds = ""
    private var hasLocalReview: Bool {
        !selected.isEmpty || preview != nil || comparingHold || !hold.isEmpty || !availableFunds.isEmpty
    }
    private var draftIsStale: Bool {
        guard draft.journeyID != nil else { return false }
        return model.journey.map { !draft.matchesSource($0, workspaceID: model.sourceWorkspaceID) } ?? true
    }
    var body: some View {
        if let handoffID {
            PickupHandoffView(model: model, shopID: handoffID, editCheckout: { self.handoffID = nil })
        } else if let journey = model.journey, journey.basket?.phase == .frozen, let snapshot = model.frozenSnapshot {
            WorkingForm {
                PickupSaveStatus(model: model)
                Section(pTr("Frozen · placement unconfirmed")) {
                    if let quote = journey.frozenQuotes[snapshot.id] {
                        let cap = journey.frozenCaps?[snapshot.id.uuidString]
                        PickupQuoteTermsView(quote: quote, cap: cap)
                        PickupSavedCheckoutPricingView(pricing: quote.pricing)
                        if let result = try? CheckoutEngine.evaluate(quote, cap: cap) {
                            PickupResultView(result: result, pricing: quote.pricing)
                        }
                    }
                    Button(pTr("Reopen draft and recheck prices")) {
                        Task { _ = await model.reopenDraft(reviewing: snapshot) }
                    }
                    .disabled(model.saving || model.hasPendingSave)
                }
            }
            .navigationTitle(pTr("Whole checkout"))
        } else {
            ScrollViewReader { proxy in checkoutEditor(proxy) }
        }
    }

    private func checkoutEditor(_ proxy: ScrollViewProxy) -> some View {
        WorkingForm {
            if !draftIsStale { PickupSaveStatus(model: model) }
            if draftIsStale {
                Section {
                    Text(pTr("Your unsaved checkout edits are kept, but this pickup or its saved evidence changed. Reopen current details before saving."))
                        .foregroundStyle(Theme.warning)
                    Button(pTr("Reopen current checkout")) { reopeningCurrent = true }
                        .disabled(model.journey == nil)
                }
            } else {
                CheckoutQuotesContextLink(pickup: model)
                PickupStockBasisNotice(model: model)
            }
            checkoutTerms
            expectedCharges
            if !draftIsStale, !draft.hasUnsavedChanges, let result = model.result, let journey = model.journey {
                savedEstimate(result, journey: journey, proxy: proxy)
            }
            if !draftIsStale {
                if let history = model.journey?.earlierQuotes, !history.isEmpty {
                    DisclosureGroup(pTr("Earlier checkout quotes")) {
                        ForEach(history.reversed()) { record in
                            PickupQuoteTermsView(quote: record.quote, cap: record.cap)
                            PickupSavedCheckoutPricingView(pricing: record.quote.pricing)
                            if let result = try? CheckoutEngine.evaluate(record.quote, cap: record.cap) {
                                PickupResultView(result: result, pricing: record.quote.pricing)
                            }
                            Divider()
                        }
                    }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pTr("Earlier checkout quotes"),
                                                                     identifier: "checkout.earlierQuotes"))
                }
                Section(pTr("Payment hold · separate from spending")) {
                    Toggle(pTr("Compare an authorization hold"), isOn: $comparingHold)
                    if comparingHold {
                        PickupEvidenceField(title: pTr("Retailer-displayed hold") + " (" + draft.currency.rawValue + ")", amount: $hold, focus: $field, field: .hold)
                            .privacySensitive()
                        PickupEvidenceField(title: pTr("Available funds (private, this screen only)"), amount: $availableFunds, focus: $field, field: .funds)
                            .privacySensitive()
                        if let held = try? ComparisonModel.money(hold, currency: draft.currency), let funds = try? ComparisonModel.money(availableFunds, currency: draft.currency), let gap = try? held.subtracting(funds) {
                            Text("\(pTr("Hold less available funds")): \(pMoney(gap))")
                                .font(.headline).monospacedDigit().privacySensitive()
                        } else { Text(pTr("Hold comparison unresolved")) }
                    }
                }
            }
            if !draftIsStale, !draft.hasUnsavedChanges, !draft.inclusive, !draft.pricingNeedsReplacement, model.result != nil {
                Section(pTr("Protect or defer · preview before applying")) {
                    Text(pTr("Only lines you explicitly mark flexible can be deferred. Protected meal needs stay recorded."))
                    ForEach(model.journey?.basket?.current.lines ?? []) { line in
                        Toggle(line.name, isOn: Binding(get: { model.journey?.flexible.contains(line.id) == true }, set: { enabled in
                            Task { await model.change { value in if enabled { value.flexible.insert(line.id) } else { value.flexible.remove(line.id) } } }
                        }))
                        .disabled(model.journey?.plannedNeeds.contains(where: { $0.orderLineID == line.id && $0.priority == .protected }) == true)
                        ForEach(model.journey?.plannedNeeds.filter { $0.orderLineID == line.id } ?? []) { need in
                            Text("\(need.name): \(pQuantity(need.amount)) · \(pTr(need.priority == .protected ? "Protected" : "Required"))").font(.caption)
                        }
                        if model.journey?.flexible.contains(line.id) == true {
                            Toggle(pTr("Include in deferral preview"), isOn: Binding(get: { selected.contains(line.id) }, set: { included in
                                preview = nil
                                if included { selected.insert(line.id) } else { selected.remove(line.id) }
                            }))
                        }
                    }
                    Button(pTr("Preview deferrals together")) {
                        do { preview = try model.deferralPreview(selected); formError = nil }
                        catch { formError = pTr("Select flexible lines and save a complete component quote first.") }
                    }
                    .disabled(selected.isEmpty)
                    if let preview {
                        Text(pTr("Current checkout")).font(.headline)
                        PickupResultView(result: preview.comparison.before, pricing: draft.reviewedQuote?.pricing)
                        Text(pTr("After all selected deferrals")).font(.headline)
                        PickupResultView(result: preview.comparison.after, pricing: draft.reviewedQuote?.pricing, showsPriceCoverage: false)
                        Button(pTr("Apply reviewed deferral")) { Task { if await model.applyDeferral(preview) { self.preview = nil; selected = []; populate() } } }
                        Button(pTr("Cancel preview")) { self.preview = nil }
                    }
                }
            }
            if !draftIsStale, !draft.hasUnsavedChanges, let journey = model.journey {
                ForEach(journey.proposals.filter { !journey.undoneProposals.contains($0.id) }) { proposal in
                    Section {
                        ForEach(journey.deferred.filter { proposal.changes.contains(.remove($0.line.id)) }) { need in
                            Text(need.line.name)
                        }
                        Button(pTr("Undo deferral and review prices")) { Task { await model.undoDeferral(proposal) } }
                    }
                }
            }
        }.navigationTitle(pTr("Whole checkout"))
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: field != nil, title: pTr("Done"), identifier: "pickup.checkout.keyboardDone") { field = nil }
        .disabled(model.saving)
        .onAppear { populate() }
        .onChange(of: model.journey?.revision) { _, _ in
            preview = nil
            selected.formIntersection(model.journey?.flexible ?? [])
        }
        .onChange(of: model.journey?.basket?.current.id) { _, _ in populate() }
        .onChange(of: model.selectedID) { _, _ in populate() }
        .onChange(of: model.journey?.quote) { _, _ in populate() }
        .onChange(of: model.journey?.context) { _, _ in populate() }
        .onChange(of: model.journey?.cap) { _, _ in populate() }
        .sheet(item: $quoteReview) { review in
            NavigationStack {
                WorkingForm {
                    if let earlier = review.draft.reviewedQuote {
                        Section(pTr("Earlier checkout quote")) {
                            PickupQuoteTermsView(quote: earlier, cap: review.draft.originalCap)
                            PickupSavedCheckoutPricingView(pricing: earlier.pricing)
                        }
                    }
                    Section(pTr("Proposed checkout quote")) {
                        PickupQuoteTermsView(quote: review.quote, cap: review.cap)
                        PickupSavedCheckoutPricingView(pricing: review.quote.pricing)
                        if let result = try? CheckoutEngine.evaluate(review.quote, cap: review.cap) {
                            PickupResultView(result: result, pricing: review.quote.pricing).shopPaper()
                        }
                    }
                    if model.journey.map({ review.draft.matchesSource($0, workspaceID: model.sourceWorkspaceID) }) == true {
                        Button(pTr("Save reviewed checkout")) { Task { await commit(review) } }
                            .buttonStyle(PrimaryAction()).disabled(model.saving || model.hasPendingSave)
                    } else {
                        Text(pTr("This checkout changed. Go back and reopen its current details before saving."))
                    }
                    PickupSaveStatus(model: model) {
                        if let saved = model.journey, saved.id == review.draft.journeyID,
                           saved.quote == review.quote, saved.cap == review.cap {
                            draft = PickupCheckoutDraft(journey: saved, workspaceID: model.sourceWorkspaceID)
                            quoteReview = nil
                        }
                    }
                }
                .navigationTitle(pTr("Review checkout changes"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pTr("Cancel")) { quoteReview = nil } } }
            }
        }
        .confirmationDialog(pTr("Discard unsaved checkout edits?"), isPresented: $reopeningCurrent, titleVisibility: .visible) {
            Button(pTr("Discard edits and reopen"), role: .destructive) {
                guard let value = model.journey else { return }
                draft = PickupCheckoutDraft(journey: value, workspaceID: model.sourceWorkspaceID)
                preview = nil; selected = []; formError = nil
                field = nil; comparingHold = false; hold = ""; availableFunds = ""
            }
            Button(pTr("Cancel"), role: .cancel) {}
        } message: {
            Text(pTr("This only discards the edits shown here. The saved checkout stays unchanged."))
        }
        .confirmationDialog(pTr("Replace saved pricing?"), isPresented: $reviewingReplacement, titleVisibility: .visible) {
            Button(pTr("Start replacement pricing")) {
                draft.beginPricingReplacement(); preview = nil; formError = nil
            }.disabled(draftIsStale)
            Button(pTr("Cancel"), role: .cancel) {}
        } message: {
            Text(pTr("Review the saved details above first. New pricing starts blank and replaces them only when you save. Cancel or go back to keep the saved checkout."))
        }
        .onChange(of: comparingHold) { _, enabled in
            guard !enabled else { return }
            if field == .hold || field == .funds { field = nil }
            hold = ""
            availableFunds = ""
        }
    }

    @ViewBuilder private var checkoutTerms: some View {
        Section(pTr("Retailer preview · source and time")) {
            WorkingField(pTr("Store"), onTitleTap: { field = .store }) {
                TextField("", text: $draft.store)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .store)
                    .submitLabel(.next).onSubmit { field = .branch }
            }
            WorkingField(pTr("Branch"), onTitleTap: { field = .branch }) {
                TextField("", text: $draft.branch)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .branch)
                    .submitLabel(.next).onSubmit { field = .slot }
            }
            WorkingField(pTr("Pickup or delivery slot"), onTitleTap: { field = .slot }) {
                TextField("", text: $draft.slot)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .slot)
                    .submitLabel(draft.termsNeedFreshPricing ? .done : .next)
                    .onSubmit { field = draft.termsNeedFreshPricing ? nil : .source }
            }
            if !draft.termsNeedFreshPricing {
                WorkingField(pTr("Source of these prices"), onTitleTap: { field = .source }) {
                    TextField("", text: $draft.source)
                        .textFieldStyle(WorkingInputStyle())
                        .focused($field, equals: .source)
                        .submitLabel(.done).onSubmit { field = nil }
                }
                DatePicker(pTr("Observed"), selection: $draft.observed)
            }
            Picker(pTr("Shopping mode"), selection: $draft.mode) {
                Text(pTr("Pickup")).tag(ShoppingMode.pickup)
                Text(pTr("Delivery")).tag(ShoppingMode.delivery)
                Text(pTr("In store")).tag(ShoppingMode.inStore)
            }
        }.disabled(draftIsStale)
        Section(shopText("What the estimate covers")) {
            Picker(pTr("Scope"), selection: $draft.scope) {
                Text(pTr("Whole checkout")).tag(CheckoutScope.wholeCheckout)
                Text(pTr("Dinners only")).tag(CheckoutScope.dinner)
                Text(pTr("Selected items only")).tag(CheckoutScope.item)
            }
            PickupEvidenceField(title: pTr("Spending cap") + " (" + draft.currency.rawValue + ")", amount: $draft.cap, focus: $field, field: .cap)
            Picker(pTr("Spending cap scope"), selection: $draft.capScope) {
                Text(pTr("Whole checkout")).tag(CheckoutScope.wholeCheckout)
                Text(pTr("Dinners only")).tag(CheckoutScope.dinner)
                Text(pTr("Selected items only")).tag(CheckoutScope.item)
            }
        }.disabled(draftIsStale)
    }

    private var expectedCharges: some View {
        Section(String(format: pTr("Expected charges · %@"), draft.currency.rawValue)) {
            if draft.pricingNeedsReplacement || draft.replacingPricing, let pricing = draft.originalPricing {
                Text(pTr("Pricing details to preserve")).font(.headline).accessibilityAddTraits(.isHeader)
                if let original = draft.reviewedQuote {
                    PickupQuoteTermsView(quote: original, cap: draft.originalCap)
                }
                PickupSavedCheckoutPricingView(pricing: pricing)
            }
            if draft.pricingNeedsReplacement {
                if draft.termsNeedFreshPricing {
                    Text(pTr("These prices belong to different checkout terms. Review them and enter fresh evidence."))
                        .foregroundStyle(Theme.warning)
                } else {
                    Text(pTr("These pricing details stay intact when you save. Review them before starting replacement pricing."))
                }
                Button(pTr("Replace pricing after review")) { reviewingReplacement = true }.frame(minHeight: 44)
            } else {
                Toggle(pTr("Retailer total already includes all charges"), isOn: $draft.inclusive)
                Text(pTr("Blank means unknown. Enter 0 only for a confirmed zero charge."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if draft.inclusive { PickupEvidenceField(title: pTr("Inclusive total"), amount: $draft.total, focus: $field, field: .total) }
                else {
                    Text(shopText("Enter the full price for each quantity shown."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    ForEach(draft.displayLines) { line in
                        PickupEvidenceField(title: pickupLinePriceTitle(line.name),
                            amount: Binding(get: { draft.prices[line.id] ?? "" }, set: { draft.prices[line.id] = $0 }),
                            focus: $field, field: .line(line.id), quantity: pQuantity(line.quantity))
                            .id(Field.line(line.id))
                    }
                    Toggle(pTr("All original items are represented"), isOn: $draft.complete)
                    Text(shopText("Fees, discounts and tax")).font(.headline).accessibilityAddTraits(.isHeader)
                    PickupEvidenceField(title: pTr("Fee below threshold or fixed fee"), amount: $draft.fee, focus: $field, field: .fee)
                    PickupEvidenceField(title: pTr("Fee waived at subtotal (optional)"), amount: $draft.threshold, focus: $field, field: .threshold)
                    PickupEvidenceField(title: pTr("Eligible discount"), amount: $draft.discount, focus: $field, field: .discount)
                    PickupEvidenceField(title: pTr("Tax"), amount: $draft.tax, focus: $field, field: .tax)
                    PickupEvidenceField(title: pTr("Deposits and other charges"), amount: $draft.deposits, focus: $field, field: .deposits)
                }
            }
            Button(pTr("Save and evaluate checkout")) { saveQuote() }.buttonStyle(PrimaryAction())
                .disabled(draftIsStale || draft.termsNeedFreshPricing || !model.hasCurrentBasketStockBasis)
            if let formError { Text(formError).foregroundStyle(Theme.error) }
        }.disabled(draftIsStale)
    }

    private func savedEstimate(_ result: CheckoutResult, journey: PickupJourney, proxy: ScrollViewProxy) -> some View {
        Section {
            PickupResultView(result: result, pricing: draft.reviewedQuote?.pricing).shopPaper()
            if !draft.inclusive, !draft.pricingNeedsReplacement,
               let line = draft.displayLines.first(where: { (draft.prices[$0.id] ?? "").isEmpty }) {
                Button {
                    proxy.scrollTo(Field.line(line.id), anchor: .center)
                    field = .line(line.id)
                } label: {
                    ShopActionLabel(shopFormat("Enter price for %@", line.name), systemImage: "pencil")
                }.accessibilityIdentifier("checkout.editMissingPrice")
            }
            NavigationLink { PickupWeightReview(model: model, shopID: journey.id) } label: {
                ShopActionLabel(pTr("Check price by weight"), systemImage: "scalemass")
            }
            .accessibilityIdentifier("checkout.weightReview")
            Text(pTr("Estimate from the reviewed prices. Record the actual charge when you close the pickup."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if model.ready, !model.hasPendingSave, journey.closedAt == nil,
               journey.basket?.phase == .draft, journey.basket?.current.lines.isEmpty == false, !journey.isAtHomeOnlyPlan {
                Button {
                    guard !draftIsStale, !draft.hasUnsavedChanges, model.journey?.id == journey.id,
                          model.result != nil, !model.hasPendingSave else { return }
                    field = nil
                    if fromHandoff { dismiss() }
                    else { handoffID = journey.id }
                } label: {
                    ShopActionLabel(shopText("Continue to retailer handoff"), systemImage: "arrow.right.circle")
                }
                .accessibilityIdentifier("checkout.continueHandoff")
            }
        } header: {
            Text(pTr("Saved checkout result")).textCase(nil)
        }
    }

    private func populate() {
        guard let value = model.journey, draft.refreshIfPristine(from: value, workspaceID: model.sourceWorkspaceID, hasLocalReview: hasLocalReview) else { return }
        preview = nil; selected = []; formError = nil
    }
    private func saveQuote() {
        let reviewed = draft
        formError = nil; preview = nil
        do {
            guard let value = model.journey else { throw PickupCheckoutDraftError.staleSource }
            let submission = try reviewed.submission(for: value, workspaceID: model.sourceWorkspaceID)
            let review = QuoteReview(draft: reviewed, quote: submission.quote, cap: submission.cap)
            field = nil
            if reviewed.changedRetailerTerms && reviewed.replacingPricing {
                quoteReview = review
            } else {
                Task { await commit(review) }
            }
        } catch PickupCheckoutDraftError.staleSource {
            formError = pTr("This checkout changed. Go back and reopen its current details before saving.")
        } catch PickupCheckoutDraftError.reviewReplacement {
            formError = pTr("Review the saved pricing before starting a replacement.")
        } catch {
            formError = pTr("Enter source, store, branch and slot, and valid amounts with at most two decimal places.")
        }
    }
    @MainActor private func commit(_ review: QuoteReview) async {
        if await model.setQuote(review.quote, cap: review.cap, reviewed: review.draft), let saved = model.journey,
           saved.id == review.draft.journeyID {
            draft = PickupCheckoutDraft(journey: saved, workspaceID: model.sourceWorkspaceID)
            quoteReview = nil
        }
    }
}

func pickupReporterLabel(_ actorID: UUID?, localActorID: UUID) -> String {
    guard let actorID else { return pTr("Shopper not recorded") }
    return actorID == localActorID ? pTr("Local shopper on this iPhone") : pTr("Original local shopper")
}

private func pickupScopeLabel(_ scope: CheckoutScope) -> String {
    switch scope {
    case .wholeCheckout: pTr("Whole checkout")
    case .dinner: pTr("Dinners only")
    case .item: pTr("Selected items only")
    }
}

private struct PickupQuoteTermsView: View {
    let quote: CheckoutQuote
    let cap: CheckoutCap?
    private var mode: String {
        switch quote.context.mode {
        case .pickup: pTr("Pickup")
        case .delivery: pTr("Delivery")
        case .inStore: pTr("In store")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(quote.context.storeID + " · " + quote.context.branchID).font(.headline)
            Text(mode + " · " + quote.context.slot)
            Text(pickupScopeLabel(quote.scope))
            if let cap { LabeledContent(pTr("Spending cap"), value: pMoney(cap.amount) + " · " + pickupScopeLabel(cap.scope)) }
            else { Text(pTr("No spending cap supplied")) }
            Text(quote.context.source).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(quote.context.observedAt.formatted(date: .complete, time: .standard))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

private struct PickupSavedCheckoutPricingView: View {
    let pricing: CheckoutPricing
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch pricing {
            case .inclusiveTotal(let value):
                Text(pTr("Inclusive total")).font(.headline)
                evidence(value)
            case let .components(lines, complete, fees, discounts, tax, deposits):
                Text(pTr(complete ? "All original items are represented" : "Original items are not fully represented"))
                ForEach(lines) { line in
                    Text(line.name).font(.headline)
                    evidence(line.cost)
                    Text(pTr(line.thresholdEligible ? "Included in fee threshold" : "Excluded from fee threshold")).font(.caption)
                }
                ForEach(Array(fees.enumerated()), id: \.offset) { index, fee in
                    Text(pTr("Retailer fee") + " " + String(index + 1)).font(.headline)
                    switch fee.rule {
                    case .fixed(let value): evidence(value)
                    case let .waivedAt(threshold, below, basis):
                        evidence(below)
                        LabeledContent(pTr("Fee waiver threshold"), value: pMoney(threshold))
                        Text(pTr(basis == .eligibleItemsBeforeDiscounts ? "Fee threshold uses eligible items before discounts" : "Fee threshold uses eligible items after eligible discounts")).font(.caption)
                    }
                }
                ForEach(Array(discounts.enumerated()), id: \.offset) { index, discount in
                    Text(pTr("Discount") + " " + String(index + 1)).font(.headline)
                    evidence(discount.amount)
                    Text(pTr(discount.reducesEligibleSubtotal ? "Discount reduces fee threshold subtotal" : "Discount does not reduce fee threshold subtotal")).font(.caption)
                }
                Text(pTr("Tax")).font(.headline); evidence(tax)
                Text(pTr("Deposits and other charges")).font(.headline); evidence(deposits)
            }
        }
    }
    @ViewBuilder private func evidence(_ value: CostEvidence) -> some View {
        switch value {
        case .exact(let amount): Text(pMoney(amount))
        case let .bounded(lower, upper, reason):
            Text(pMoney(lower) + " – " + pMoney(upper)); Text(pTr(reason)).font(.caption)
        case .unknown(let reason): Text(pTr(reason))
        }
    }
}

struct PickupActivitySheet: UIViewControllerRepresentable {
    let text: String
    let completion: (Bool, String?) -> Void
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, completed, _, _ in completion(completed, activity?.rawValue) }
        return controller
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
/// Search only the dated report and its confirmations. A newer draft or the
/// currently selected pickup must not supply a store or item for this report.
private struct PickupOrderListing: Identifiable {
    let id: UUID
    let shopID: UUID
    let reportedAt: Date
    let context: CheckoutContext?
    let item: String?
    let amended: Bool

    init?(_ journey: PickupJourney, matching term: String = "") {
        guard let basket = journey.basket, let report = basket.placements.first else { return nil }
        id = report.id
        shopID = journey.id
        reportedAt = report.reportedAt
        context = journey.frozenQuotes[report.snapshotID]?.context
        amended = !basket.amendments.isEmpty
        let original = basket.reportedOrderLines ?? []
        if term.isEmpty || context?.storeID.localizedStandardContains(term) == true ||
            context?.branchID.localizedStandardContains(term) == true {
            item = original.first?.name
        } else if let line = original.first(where: { $0.name.localizedStandardContains(term) }) {
            item = line.name
        } else if let line = basket.amendments.reversed().lazy.flatMap(\.lines)
            .first(where: { $0.name.localizedStandardContains(term) }) {
            item = String(format: pTr("Later change · %@"), line.name)
        } else { return nil }
    }

    func reported(time: Date.FormatStyle.TimeStyle) -> String {
        String(format: pTr("Reported %@"), reportedAt.formatted(date: .abbreviated, time: time))
    }
}

struct PickupPlacedOrdersLink: View {
    @ObservedObject var model: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess

    var body: some View {
        if access.unlocked, let latest = model.journeys.lazy.compactMap({ PickupOrderListing($0) })
            .max(by: { $0.reportedAt < $1.reportedAt }) {
            let title = latest.context?.storeID ?? latest.item ?? pTr("Pickup")
            NavigationLink {
                PickupPlacedOrdersView(model: model)
            } label: {
                HistoryRouteLabel(pTr("Placed orders"), detail: title + " · " + latest.reported(time: .omitted),
                                  symbol: "shippingbox", tint: DinnerTint.sage)
            }
            .privacySensitive()
            .accessibilityHint(pTr("Original reports and later order changes"))
            .accessibilityIdentifier("records.placedOrders")
        }
    }
}

private struct PickupPlacedOrdersView: View {
    @ObservedObject var model: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""

    var body: some View {
        Group {
            if access.unlocked, model.journeys.contains(where: { $0.basket?.phase == .reportedPlaced }) {
                let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let orders = model.journeys.compactMap { PickupOrderListing($0, matching: term) }
                    .sorted { $0.reportedAt > $1.reportedAt }
                JournalList {
                    if orders.isEmpty {
                        HistoryPanel(pTr("No placed orders match this search."), detail: pTr("Try a store, branch or item name."))
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("records.orderSearchEmpty")
                        Button { query = "" } label: {
                            ShopActionLabel(pTr("Clear search"), systemImage: "xmark.circle")
                        }
                    } else {
                        Section {
                            ForEach(orders) { order in
                                let featured = order.id == orders.first?.id
                                NavigationLink {
                                    PickupPlacedOrderRecordView(model: model, shopID: order.shopID, placementID: order.id,
                                                                workspaceID: model.sourceWorkspaceID)
                                } label: {
                                    orderRow(order, featured: featured)
                                }
                                .listRowBackground(featured ? DinnerTint.sage : Theme.surface)
                                .accessibilityIdentifier("records.placedOrder.\(order.id)")
                            }
                        } footer: {
                            Text(pTr("Opening a report keeps your current pickup selected."))
                        }
                    }
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                            prompt: Text(pTr("Store, branch or item")))
                .privacySensitive()
            } else {
                JournalList { PickupReportUnavailable() }
            }
        }
        .navigationTitle(pTr("Placed orders"))
        .navigationBarTitleDisplayMode(typeSize.isAccessibilitySize ? .inline : .automatic)
        .onChange(of: access.unlocked) { _, _ in query = "" }
        .onChange(of: model.sourceWorkspaceID) { _, _ in query = "" }
    }

    private func orderRow(_ order: PickupOrderListing, featured: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: order.context?.storeID ?? pTr("Pickup"))
                    .font(Theme.editorialFont(featured ? .title2 : .headline)).foregroundStyle(Theme.ink)
                Text(order.reported(time: .shortened)).fontWeight(.medium).monospacedDigit()
                if let context = order.context { Text(verbatim: context.branchID + " · " + context.slot) }
                if let item = order.item { Text(verbatim: item).foregroundStyle(Theme.ink) }
                if order.amended {
                    Label(pTr("Includes later changes"), systemImage: "clock.arrow.circlepath")
                        .fontWeight(.semibold).foregroundStyle(Theme.action)
                }
            }
            .font(.subheadline).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            if featured, !typeSize.isAccessibilitySize { DinnerPear(.date, size: 64) }
        }
        .padding(.vertical, featured ? 6 : 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct PickupPlacedOrderRecordView: View {
    @ObservedObject var model: PickupModel
    let shopID: UUID
    let placementID: UUID
    @State private var workspaceID: UUID?
    @EnvironmentObject private var access: WorkspaceAccess

    init(model: PickupModel, shopID: UUID, placementID: UUID, workspaceID: UUID?) {
        self.model = model
        self.shopID = shopID
        self.placementID = placementID
        _workspaceID = State(initialValue: workspaceID)
    }

    var body: some View {
        ScrollViewReader { proxy in
            WorkingForm {
                if access.unlocked, let workspaceID, model.sourceWorkspaceID == workspaceID,
                   let journey = model.journeys.first(where: { $0.id == shopID }),
                   journey.basket?.placements.first?.id == placementID {
                    PickupPlacedOrderSections(journey: journey, scroll: proxy).privacySensitive()
                } else { PickupReportUnavailable() }
            }
        }.navigationTitle(pTr("Placement report"))
    }
}

private struct PickupReportUnavailable: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Section {
            Text(pTr("This pickup report is unavailable. Go back to check your saved orders."))
                .fixedSize(horizontal: false, vertical: true)
            Button { dismiss() } label: {
                ShopActionLabel(pTr("Back"), systemImage: "chevron.backward")
            }
        }
    }
}

private struct PickupPlacedOrderSections: View {
    let journey: PickupJourney
    var scroll: ScrollViewProxy? = nil
    @Environment(\.locale) private var locale
    @EnvironmentObject private var access: WorkspaceAccess
    @AccessibilityFocusState private var changesFocused: Bool

    var body: some View {
        if let basket = journey.basket, let placement = basket.placements.first,
           let snapshot = basket.snapshots.first(where: { $0.id == placement.snapshotID }) {
            let quote = journey.frozenQuotes[snapshot.id]
            Section {
                Text(pTr("The shopper reported placing this order. Check the store receipt for payment and delivery details."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pickup.reportSource")
                VStack(alignment: .leading, spacing: 8) {
                    fact(pTr("Reported by"), pickupReporterLabel(placement.reportedByLocalActorID, localActorID: access.localActorID))
                        .accessibilityIdentifier("pickup.placementReporter")
                    fact(pTr("Reported at"), placement.reportedAt.formatted(date: .long, time: .shortened))
                }
                if let quote {
                    VStack(alignment: .leading, spacing: 8) {
                        fact(pTr("Store"), quote.context.storeID)
                        fact(pTr("Branch"), quote.context.branchID)
                        fact(pTr("Pickup or delivery slot"), quote.context.slot)
                    }
                    if let result = try? CheckoutEngine.evaluate(quote, cap: nil) {
                        fact(shopFormat("Estimate · %@", pickupScopeLabel(quote.scope)), pickupResultText(result))
                            .font(.headline).monospacedDigit()
                            .listRowBackground(DinnerTint.sage)
                            .accessibilityIdentifier("pickup.placementReviewedTotal")
                    }
                } else {
                    Text(pTr("No checkout quote was saved with this report.")).foregroundStyle(Theme.secondary)
                }
                if let scroll, !basket.amendments.isEmpty {
                    Button {
                        scroll.scrollTo(basket.id, anchor: .top)
                        changesFocused = true
                    } label: {
                        ShopActionLabel(pTr("See later changes"), systemImage: "arrow.down")
                    }
                    .accessibilityIdentifier("records.orderChanges")
                }
            } header: {
                HistoryHeading(pTr(basket.amendments.isEmpty ? "Placement report" : "Original placed order"), symbol: "shippingbox")
            }
            Section {
                Text(verbatim: HandoffCopy.retailer(snapshot, language: locale.language.languageCode?.identifier == "es" ? "es-US" : "en-US").fullText)
                    .accessibilityIdentifier("pickup.placedSnapshot").textSelection(.enabled)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shopPaper().privacySensitive()
                    .listRowInsets(EdgeInsets())
            } header: {
                HistoryHeading(pTr("Dated snapshot"), symbol: "doc.text")
            }
            PickupHandoffHistory(actions: basket.handoffActions.filter { $0.snapshotID == snapshot.id })
            PickupAmendmentHistory(basket: basket, changesFocused: $changesFocused)
        } else { PickupReportUnavailable() }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        ShopValuePair {
            Text(verbatim: title).font(.subheadline).foregroundStyle(Theme.secondary)
            Text(verbatim: value).fontWeight(.medium)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct PickupHandoffHistory: View {
    let actions: [HandoffAction]
    var body: some View {
        if !actions.isEmpty {
            Section {
                ForEach(actions) { event in
                    ShopValuePair {
                        Text(pTr(event.kind.rawValue)).fontWeight(.medium)
                        Text(event.occurredAt.formatted()).monospacedDigit()
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                HistoryHeading(pTr("Handoff history"), symbol: "clock.arrow.circlepath")
            }
        }
    }
}

struct PickupHandoffView: View {
    @ObservedObject var model: PickupModel
    let shopID: UUID
    var editCheckout: (() -> Void)? = nil
    @FocusState private var websiteFocused: Bool
    @AccessibilityFocusState private var frozenFocused: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.locale) private var locale
    @State private var selectedLanguage: String?
    @State private var copiedLanguage: String?
    @State private var sharing: RetailerShare?
    @State private var retailerURL = ""
    @State private var retailerOpenError: String?

    private struct RetailerShare: Identifiable {
        let snapshot: HandoffSnapshot
        let text: String
        var id: UUID { snapshot.id }
    }
    private var recipientLanguage: String {
        selectedLanguage ?? (locale.language.languageCode?.identifier == "es" ? "es-US" : "en-US")
    }

    static func retailerWebsite(_ input: String) -> URL? {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    var body: some View {
        ScrollViewReader { proxy in
            handoffForm
                .onChange(of: model.frozenSnapshot?.id) { _, snapshotID in
                    guard snapshotID != nil, access.unlocked, model.journey?.id == shopID,
                          model.journey?.basket?.phase == .frozen else { return }
                    proxy.scrollTo("pickup.handoff.frozen", anchor: .top)
                    frozenFocused = true
                }
        }
    }

    private var handoffForm: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if access.unlocked, let journey = model.journey, journey.id == shopID {
                if journey.basket?.phase == .reportedPlaced {
                    PickupPlacedOrderSections(journey: journey)
                    if let placement = journey.basket?.placements.first {
                        PickupAmendmentSection(model: model, shopID: shopID, placement: placement)
                    }
                } else {
                    pendingHandoff(reviewing: journey)
                }
            }
        }.navigationTitle(pTr("Retailer handoff"))
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: websiteFocused, title: pTr("Done")) { websiteFocused = false }
        .disabled(model.saving)
        .sheet(item: $sharing) { share in
            PickupActivitySheet(text: share.text) { completed, destination in
                Task { await model.recordHandoff(completed ? .shareCompleted : .shareCancelled, snapshot: share.snapshot, destination: destination) }
            }
        }
        .alert(pTr("Retailer handoff"), isPresented: Binding(
            get: { retailerOpenError != nil }, set: { if !$0 { retailerOpenError = nil } }
        )) {
            Button(pTr("Done"), role: .cancel) {}
        } message: {
            Text(retailerOpenError ?? "")
        }
    }

    @ViewBuilder private func pendingHandoff(reviewing journey: PickupJourney) -> some View {
        PickupStockBasisNotice(model: model)
        if model.frozenSnapshot == nil {
            let estimate = model.result
            Section {
                if let estimate, let quote = journey.quote {
                    VStack(alignment: .leading, spacing: 10) {
                        PickupQuoteTermsView(quote: quote, cap: journey.cap)
                        Divider()
                        PickupResultView(result: estimate, pricing: quote.pricing)
                    }
                    .shopPaper().privacySensitive()
                }
                Text(pTr("Freeze the reviewed revision before leaving the app. Copying or sharing does not place an order."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if model.ready, !model.hasPendingSave, estimate == nil,
                   journey.closedAt == nil, journey.basket?.phase == .draft, !journey.isAtHomeOnlyPlan {
                    NavigationLink(pTr("Review whole checkout")) { PickupCheckoutView(model: model, fromHandoff: true) }
                }
            }
            if estimate != nil {
                let lines = journey.basket?.current.lines ?? []
                Section(shopFormat("Basket items · %lld", Int64(lines.count))) {
                    if lines.isEmpty { Text(ledgerText("Your list has no items to buy.")) }
                    ForEach(lines) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent(line.name, value: pQuantity(line.quantity)).monospacedDigit()
                            if let exclusions = line.itemExclusions, !exclusions.isEmpty {
                                Text(ledgerFormat("Exclusions: %@", exclusions.joined(separator: ", ")))
                                    .font(.subheadline)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true).privacySensitive()
                    }
                    Button(pTr("Freeze reviewed basket")) {
                        Task {
                            guard access.unlocked else { return }
                            await model.freeze(reviewing: journey)
                        }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(lines.isEmpty || model.hasPendingSave)
                    if let editCheckout {
                        Button(shopText("Edit checkout prices"), action: editCheckout).frame(minHeight: 44)
                    }
                }
            }
        } else {
            HStack(spacing: 10) {
                Label(pTr("Ready for the retailer. Placement is still unconfirmed."), systemImage: "clock")
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pickup.handoff.unconfirmed")
                    .accessibilityFocused($frozenFocused)
                if !typeSize.isAccessibilitySize { ShopPear(pose: .share, size: 56) }
            }
            .id("pickup.handoff.frozen")
        }
        if let snapshot = model.frozenSnapshot {
            let copy = HandoffCopy.retailer(snapshot, language: recipientLanguage)
            Section(pTr("Dated snapshot")) {
                Picker(pTr("Recipient language"), selection: Binding(get: { recipientLanguage }, set: { selectedLanguage = $0 })) {
                    Text(pTr("English (US)")).tag("en-US")
                    Text(pTr("Español (EE. UU.)")).tag("es-US")
                }.pickerStyle(.menu).accessibilityIdentifier("pickup.retailerRecipientLanguage")
                Text(verbatim: copy.fullText).textSelection(.enabled).accessibilityIdentifier("pickup.datedRetailerPreview")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shopPaper().privacySensitive()
            }
            Section(pTr("List copies")) {
                Button { Task {
                    guard await model.recordHandoff(.copyAttempted, snapshot: snapshot), access.unlocked,
                          model.hasCurrentBasketStockBasis, model.frozenSnapshot?.id == snapshot.id else { return }
                    UIPasteboard.general.string = copy.fullText
                    if await model.recordHandoff(.copied, snapshot: snapshot) { copiedLanguage = copy.language }
                } } label: {
                    ShopActionLabel(pTr("Copy dated list"), systemImage: "doc.on.doc")
                }
                .accessibilityLabel(pTr("Copy dated list"))
                .disabled(!model.hasCurrentBasketStockBasis)
                Button { Task {
                    guard await model.recordHandoff(.shareOpened, snapshot: snapshot), access.unlocked,
                          model.hasCurrentBasketStockBasis, model.frozenSnapshot?.id == snapshot.id else { return }
                    sharing = RetailerShare(snapshot: snapshot, text: copy.fullText)
                } } label: {
                    ShopActionLabel(pTr("Share dated list"), systemImage: "square.and.arrow.up")
                }
                .accessibilityLabel(pTr("Share dated list"))
                .disabled(!model.hasCurrentBasketStockBasis)
                HandoffPrintButton(copy: copy, allowed: access.unlocked && model.isCurrent(copy))
                if copiedLanguage == copy.language, let last = journey.basket?.handoffActions.last,
                   last.snapshotID == snapshot.id, last.kind == .copied {
                    Text("\(pTr(last.kind.rawValue)) · \(last.occurredAt.formatted())")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                }
            }
            Section(pTr("At the retailer")) {
                Text(shopText("Place your order with the store. Opening its website leaves this copy unchanged."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                retailerWebsiteButton(snapshot: snapshot)
            }
            Section(pTr("Order status")) {
                reportPlacement(snapshot: snapshot)
            }
            Button(pTr("Reopen draft and recheck prices")) {
                Task {
                    guard access.unlocked else { return }
                    await model.reopenDraft(reviewing: snapshot)
                }
            }
            PickupRecipientSection(model: model, channel: .retailer, versionID: snapshot.id,
                                   language: recipientLanguage)
                .id(snapshot.id)
            PickupHandoffHistory(actions: journey.basket?.handoffActions ?? [])
        }
    }

    @ViewBuilder private func retailerWebsiteButton(snapshot: HandoffSnapshot) -> some View {
        WorkingField(pTr("Retailer website (https://…)"), onTitleTap: { websiteFocused = true }) {
            TextField("", text: $retailerURL)
                .textFieldStyle(WorkingInputStyle()).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($websiteFocused).submitLabel(.done).onSubmit { websiteFocused = false }
                .privacySensitive()
        }
        Button(pTr("Open retailer website")) { Task {
            websiteFocused = false
            guard access.unlocked, model.hasCurrentBasketStockBasis, model.frozenSnapshot?.id == snapshot.id else { return }
            guard let url = Self.retailerWebsite(retailerURL) else {
                retailerOpenError = pTr("Enter a valid https retailer address.")
                return
            }
            if await UIApplication.shared.open(url) { await model.recordHandoff(.retailerOpened, snapshot: snapshot, destination: url.host) }
            else { retailerOpenError = pTr("Could not open the retailer. Placement remains unconfirmed.") }
        } }
        .frame(minHeight: 44)
        .disabled(!model.hasCurrentBasketStockBasis)
    }

    @ViewBuilder private func reportPlacement(snapshot: HandoffSnapshot) -> some View {
        Text(shopText("Reporting locks the original order here. Record payments separately."))
            .font(.subheadline).foregroundStyle(Theme.secondary)
        Button(pTr("Still checking out")) { dismiss() }.frame(minHeight: 44)
        Button(pTr("I placed this order")) { Task {
            guard access.unlocked else { return }
            await model.reportPlaced(reviewing: snapshot, by: access.localActorID)
        } }.buttonStyle(PrimaryAction())
            .disabled(!model.hasCurrentBasketStockBasis)
        if !model.hasCurrentBasketStockBasis {
            Text(ledgerText("The frozen order keeps its original quantities. Reporting an order you already placed does not confirm that the changed food supply covers every meal."))
            Button(ledgerText("I already placed this original order with the retailer")) {
                Task {
                    guard access.unlocked else { return }
                    await model.reportPlaced(reviewing: snapshot, by: access.localActorID, acknowledgingChangedStock: true)
                }
            }.accessibilityIdentifier("pickupReportOriginalOrderAfterStockChange")
        }
    }
}

private struct PickupWeightReview: View {
    @ObservedObject var model: PickupModel
    let shopID: UUID
    @State private var lineID: UUID?
    @State private var rate = ""
    @State private var increment = ""
    @State private var unit: UnitOfMeasure = .pound
    @State private var rounding: WeightChargeRounding = .unknown
    private enum Field { case rate, increment }
    @FocusState private var field: Field?

    private var journey: PickupJourney? { model.journey.flatMap { $0.id == shopID ? $0 : nil } }
    private var currentQuote: CheckoutQuote? {
        guard let journey, let basket = journey.basket, journey.quotedRevisionID == basket.current.id,
              let quote = journey.quote, quote.context == journey.context, quote.context.commitmentsID == shopID,
              case .components(let lines, _, _, _, _, _) = quote.pricing,
              Set(lines.map(\.id)) == Set(basket.current.lines.map(\.id)) else { return nil }
        return quote
    }
    private var limit: CheckoutWeightLimit {
        guard let lineID, let journey, let quote = currentQuote, let price = try? ComparisonModel.money(rate, currency: journey.currency),
              let step = try? ListQuantityParser.numericAmount(increment) else { return .unresolved }
        return (try? CheckoutEngine.maximumWeight(quote: quote, cap: journey.cap, lineID: lineID,
            rate: price, increment: step, rounding: rounding)) ?? .unresolved
    }

    private func billedWeight(_ amount: Rational) -> String {
        // Display the exact cap when a billing increment does not terminate within 18 decimal places.
        let decimalScale: Int64 = 1_000_000_000_000_000_000
        guard decimalScale.isMultiple(of: amount.denominator) else { return pQuantity(amount, unit: unit) }
        let value = Decimal(amount.numerator) / Decimal(amount.denominator)
        let unitName = pTr(amount == .one ? unit.rawValue : "Quantity plural " + unit.rawValue)
        return "\(value.formatted(.number.precision(.fractionLength(0...18)))) \(unitName)"
    }
    private func clearRate() { rate = ""; increment = ""; rounding = .unknown }

    var body: some View {
        WorkingForm {
            Section {
                Text(pTr("Use the latest saved checkout terms. Choose one item sold by weight. The other items and their charges stay in the calculation."))
                if let quote = currentQuote {
                    Text("\(quote.context.branchID) · \(quote.context.slot)")
                    Text("\(quote.context.source) · \(quote.context.observedAt.formatted())")
                }
                if let cap = journey?.cap, cap.scope == .wholeCheckout {
                    LabeledContent(pTr("Spending cap"), value: pMoney(cap.amount))
                }
            }
            Section(pTr("Weighed item")) {
                Picker(pTr("Weighed item"), selection: $lineID) {
                    Text(pTr("Choose an item")).tag(UUID?.none)
                    ForEach(journey?.basket?.current.lines ?? []) { line in Text(line.name).tag(Optional(line.id)) }
                }.accessibilityIdentifier("checkout.weightLine")
                Picker(pTr("Price and increment unit"), selection: $unit) {
                    ForEach([UnitOfMeasure.pound, .ounce, .kilogram, .gram], id: \.self) { Text(pTr($0.rawValue)).tag($0) }
                }
                PickupEvidenceField(title: pTr("Price per selected weight unit") + " (" + (journey?.currency.rawValue ?? "") + ")", amount: $rate, focus: $field, field: .rate, identifier: "checkout.weightRate")
                VStack(alignment: .leading, spacing: 4) {
                    Text(pTr("Retailer billing increment")).font(.caption).accessibilityHidden(true)
                    TextField(pTr("Retailer billing increment"), text: $increment)
                        .keyboardType(.numbersAndPunctuation).focused($field, equals: .increment).accessibilityIdentifier("checkout.weightIncrement")
                }
                Text(pTr("Enter the smallest weight the retailer bills in that unit, such as 0.01 lb."))
                Picker(pTr("Fractional-cent rounding"), selection: $rounding) {
                    Text(pTr("Not confirmed")).tag(WeightChargeRounding.unknown)
                    Text(pTr("Round up to a cent")).tag(WeightChargeRounding.up)
                    Text(pTr("Nearest cent, half up")).tag(WeightChargeRounding.nearestCent)
                }
            }
            Section(pTr("Maximum weight that fits")) {
                switch limit {
                case let .maximum(weight, lineCost, checkout):
                    LabeledContent(pTr("Maximum billed weight"), value: billedWeight(weight))
                        .accessibilityIdentifier("checkout.maximumWeight")
                    LabeledContent(pTr("Item charge at that weight"), value: pMoney(lineCost))
                        .accessibilityIdentifier("checkout.maximumLineCharge")
                    LabeledContent(pTr("Whole pickup at that weight"), value: pMoney(checkout))
                        .accessibilityIdentifier("checkout.maximumTotal")
                    Text(pTr("Confirm the retailer’s actual weight and total before placing the order."))
                case .noPositiveIncrement: Text(pTr("No positive billing increment fits this cap with the entered charges."))
                case .unresolved:
                    Text(pTr("Weight limit unresolved. Review the whole-pickup cap, the other items, fees, discounts, tax and deposits. Enter the rate, billing increment and any required rounding."))
                        .accessibilityIdentifier("checkout.weightUnresolved")
                }
            }
        }
        .onChange(of: lineID) { _, _ in clearRate() }
        .onChange(of: unit) { _, _ in clearRate() }
        .navigationTitle(pTr("Check price by weight"))
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: field != nil, title: pTr("Done")) { field = nil }
    }
}
