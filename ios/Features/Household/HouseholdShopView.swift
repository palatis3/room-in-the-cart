import SwiftUI
import UIKit
import HouseholdClient
import CoreDomain

struct HouseholdShopView: View {
    @ObservedObject var model: HouseholdModel
    var reviewPreparedPacks = false
    var body: some View {
        Group {
            if let shop = model.sharedShop, !model.locked { SharedShopContent(model: shop, household: model, reviewPreparedPacks: reviewPreparedPacks) }
            else { ContentUnavailableView(ht("Shared shop access required"), systemImage: "lock", description: Text(ht("The organizer can start the first shared shop. Only its assigned shopper can change it."))) }
        }.navigationTitle(ht("Shared household shop"))
    }
}
private extension HouseholdShopModel {
    var showsNoticeInEditor: Bool { editing && pending == nil && review == nil }
}

private struct SharedShopNotice: View {
    let message: String

    var body: some View {
        Text(message).font(.callout.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("household.shop.notice")
    }
}

private struct SharedShopContent: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let reviewPreparedPacks: Bool
    @State private var openedPreparedReview = false
    @State private var preparedGrocery = false
    @State private var selectedGrocery: SharedGroceryTarget?
    @State private var clearingRetry = false
    @FocusState private var quoteFocus: String?
    @State private var mealDaySelection: SharedMealDaySelection?
    var body: some View {
        WorkingForm {
            if model.authorized {
                shopIdentity
                delivery
                if !model.showsNoticeInEditor, let notice = model.notice {
                    SharedShopNotice(message: notice)
                }
                Section(ht("Shop together")) {
                    SharedPickingLink(household: household)
                    HomeCheckEntry(household: household)
                    HouseholdCheckLink(household: household)
                    CookingStepHandoffLink(household: household)
                    if model.scope.shopId == nil { HouseholdPantryLink(household: household) }
                    Button { Task { await model.load() } } label: {
                        Label(ht("Refresh shared shop"), systemImage: "arrow.clockwise")
                    }
                }
                Section(ht("Basket and checkout")) {
                    if model.canManage, model.pending == nil, model.shop?.phase == "draft" {
                        NavigationLink { SharedTrackingShopView(owner: model) } label: {
                            ShopActionLabel(SharedDemandCopy.text("Food quantities and sources"), systemImage: "basket")
                        }.accessibilityIdentifier("sharedShop.foodQuantities")
                    }
                    if household.storeQuoteScope != nil {
                        NavigationLink { SharedStoreQuotesView(household: household) } label: {
                            ShopActionLabel(StoreQuoteCopy.text("Two entered store quotes"), systemImage: "storefront")
                        }.accessibilityIdentifier("sharedShop.storeQuotes")
                    }
                    NavigationLink { PlacementRecordsEntryView(household: household) } label: {
                        ShopActionLabel(PlacementCopy.text("Store order outcomes"), systemImage: "doc.text")
                    }.accessibilityIdentifier("sharedShop.placementReports")
                }
                if model.canManage, model.pending == nil, !model.busy, let shop = model.shop {
                    changedPacks(shop)
                }
                if model.canReadConfirmedOrder, let shop = model.shop, shop.placedRevision != nil {
                    NavigationLink {
                        SharedOrderAmendmentView(model: model, shopID: shop.shopId)
                    } label: {
                        ShopActionLabel(OrderAmendmentCopy.text("Confirmed order and amendments"), systemImage: "doc.text.magnifyingglass")
                    }.accessibilityIdentifier("sharedShop.confirmedOrder")
                }
                if model.canReadDelivery, let shop = model.shop, shop.placedRevision != nil, ["placed", "closed"].contains(shop.phase) {
                    NavigationLink { SharedDeliveryView(model: model, household: household, shopID: shop.shopId) } label: {
                        ShopActionLabel(ht("What came home"), systemImage: "shippingbox")
                    }.accessibilityIdentifier("sharedShop.deliveryEvidence")
                }
                if model.pending == nil {
                    if let shop = model.shop {
                        if model.canManage, shop.phase == "draft", let shopID = UUID(uuidString: shop.shopId),
                           household.adultRequestScope(shop: shopID, capability: "adult_last_call") != nil {
                            AdultShopLastCall(household: household, shopID: shopID, authorityEpoch: shop.authorityEpoch)
                        }
                        Section(["placed", "closed"].contains(shop.phase) ? OrderAmendmentCopy.text("Original checkout") : ht("Current shared shop")) {
                            LabeledContent(ht("Revision"), value: shop.shopRevision.formatted())
                            if shop.storeReviewRequired == true {
                                Text(StoreQuoteCopy.text("Prices from the former store are invalid. Review a fresh checkout quote before freezing."))
                                    .font(.body.weight(.medium)).foregroundStyle(Theme.warning)
                            }
                            SharedShopFields(quote: shop.quote, lines: shop.lines)
                            if shop.meals != nil, shop.phase == "draft", model.canManage {
                                NavigationLink(ht("Meal planning access and proposals")) { SharedMealMovesView(household: household) }
                            }
                            if let meals = shop.meals, !meals.isEmpty {
                                Text(ht("Shared meal plan")).font(.headline)
                                ForEach(meals) { occurrence in
                                    SharedMealFacts(meal: occurrence.meal)
                                    if model.canCompleteCook, let id = UUID(uuidString: shop.shopId) {
                                        NavigationLink(cookingText("Record cooking")) {
                                            SharedCookCompletionView(model: model, household: household, shopID: id, occurrence: occurrence.id)
                                        }.accessibilityIdentifier("sharedShop.cook." + occurrence.id.uuidString)
                                    }
                                    if occurrence.meal.kind == "dinner", !occurrence.meal.protected, model.canManage, !model.editing, model.review == nil {
                                        if shop.phase == "draft", household.sharedMealChangeScope != nil {
                                            NavigationLink(sharedRecoveryText("Swap this dinner")) {
                                                SharedMealChangesView(household: household, selectedDinner: .swap(occurrence.id))
                                            }.accessibilityIdentifier("sharedShop.swap." + occurrence.id.uuidString)
                                        } else if shop.phase == "placed", model.canReadMealRecovery, let shopID = UUID(uuidString: shop.shopId) {
                                            NavigationLink(sharedRecoveryText("Swap this dinner")) {
                                                SharedRecoveryDeskView(model: model, household: household, shopID: shopID, dinnerID: occurrence.id)
                                            }.accessibilityIdentifier("sharedShop.swap." + occurrence.id.uuidString)
                                        }
                                    }
                                }
                            }
                            if model.canManage {
                                NavigationLink { SharedFinancialEvidenceView(model: model, shopID: shop.shopId) } label: {
                                    ShopActionLabel(ht("Shared financial evidence"), systemImage: "receipt")
                                }.accessibilityIdentifier("sharedShop.financial")
                            }
                            if model.canManage, shop.phase == "closed", shop.placedRevision != nil, let id = UUID(uuidString: shop.shopId) {
                                NavigationLink(pTr("Optional pickup feedback")) { SharedMeasurementFeedbackView(household: household, shopID: id) }
                            }
                            if household.canReviewHouseholdRequests {
                                NavigationLink { HouseholdInboxView(model: household) } label: {
                                    ShopActionLabel(ht("Review family requests"), systemImage: "tray")
                                }
                            }
                            if shop.phase == "draft", model.canManage {
                                NavigationLink { SharedOperationUndoView(shopModel: model) } label: {
                                    ShopActionLabel(SharedOperationUndoCopy.text("Saved changes"), systemImage: "clock.arrow.circlepath")
                                }.accessibilityIdentifier("sharedShop.savedChanges")
                                Button { model.beginEditing() } label: {
                                    ShopActionLabel(ht("Edit shared items and quote"), systemImage: "square.and.pencil")
                                }.accessibilityIdentifier("sharedShop.edit")
                                NavigationLink { SharedTrackingShopView(owner: model, freezing: true) } label: {
                                    ShopActionLabel(ht("Review freezing this shop"), systemImage: "lock")
                                }.accessibilityIdentifier("sharedShop.reviewTrackingFreeze")
                            } else if shop.phase == "frozen", model.canManage {
                                Text(ht("Requests received after freezing are saved for next shop. Reopening does not move them into this shop automatically."))
                                Button(ht("Review reopening this shop")) { model.reviewPhaseChange("shop.reopen") }
                            } else if shop.phase == "placed" { Text(ht("A reported order cannot be reopened as a draft.")) }
                        }
                    } else if model.canCreate {
                        Section(ht("Start the first shared shop")) {
                            Text(ht("Enter the items and quote you intend to share. You will review all fields before the service creates the shop and assigns you as shopper."))
                                .fixedSize(horizontal: false, vertical: true)
                            if !model.editing {
                                Button(ht("Enter shared shop details")) { model.beginEditing() }.buttonStyle(PrimaryAction())
                            }
                        }
                    } else if model.scope.role == "shopper" && model.scope.shopId != nil {
                        if !model.busy { Text(ht("Current basket details are unavailable. Refresh the shared shop to check again.")) }
                    } else {
                        Section { Text(ht("The current shop belongs to another assigned shopper. Contributor requests and household management keep their separate permissions.")) }
                    }
                    if model.scope.capabilities.contains("household_admin"), model.scope.shopId != nil, !model.editing {
                        NavigationLink(ht("Change assigned shopper")) { SharedShopAssignmentView(household: household, model: model) }
                    }
                    if model.canStartAnother && !model.editing {
                        Button(ht("Start a separate shared shop")) { model.beginAnotherShop() }
                    }
                    if model.creatingAnother && model.editing { Text(ht("Enter a new shared shop. Your existing shop stays separate.")) }
                    if model.editing {
                        if !model.creatingAnother, model.canManage, let meals = model.shop?.meals {
                            SharedMealEditor(model: model, meals: meals) { mealDaySelection = $0 }
                        }
                        SharedShopEditor(model: model, focus: $quoteFocus)
                    }
                    if let review = model.review {
                        Section(ht("Review shared shop change")) {
                            Text(actionName(review.kind)).marketJournalTitle(.title2)
                            if let transfer = review.transfer {
                                HouseholdScopeHeading(scope: model.scope)
                                LabeledContent(ht("Current shopper"), value: transfer.fromLabel)
                                LabeledContent(ht("New shopper"), value: transfer.toLabel)
                                Text(ht("This adult will control shared basket changes. A frozen basket stays frozen. Existing planning access must be granted again."))
                            }
                            if let edit = review.mealEdit {
                                if let previous = model.shop?.meals?.first(where: { $0.id == edit.occurrenceID }) {
                                    Text(ht("Previously planned")); SharedMealFacts(meal: previous.meal, deadlineIdentifier: "sharedMeal.review.previousDeadline")
                                }
                                if let meal = edit.meal { Text(ht("Proposed meal")); SharedMealFacts(meal: meal, deadlineIdentifier: "sharedMeal.review.proposedDeadline") }
                                else { Text(ht("Remove this occurrence from the shared plan.")) }
                            }
                            if let candidate = review.candidate {
                                SharedShopFields(quote: candidate.quote, lines: candidate.lines, previous: baseline(for: review))
                            }
                            if review.kind == "shop.create" { Text(ht("Only these entered fields will be sent. The service will assign this household's organizer as shopper for the new shop.")) }
                            if review.kind == "shop.freeze" { Text(ht("Freeze the displayed revision. This records a shared snapshot; it does not place an order with a retailer. Later requests go to next shop.")) }
                            if review.kind == "shop.reopen" { Text(ht("Reopen the frozen shop for review. Existing next-shop requests stay there until you explicitly review bringing them into this shop.")) }
                            Toggle(ht("I reviewed these exact shared fields and this action"), isOn: $model.acknowledged)
                            Button(actionName(review.kind)) { Task { await model.applyReviewed() } }
                                .buttonStyle(PrimaryAction()).disabled(!model.acknowledged)
                        }
                    }
                }
                if model.busy { ProgressView(ht("Checking service…")) }
            } else { Text(ht("Shared shop access has ended. Return to household settings.")) }
        }
        .keyboardDoneAction(visible: model.editing && quoteFocus != nil, title: ht("Done"), identifier: "sharedShop.quote.done") {
            quoteFocus = nil
        }
        .sheet(item: $selectedGrocery, onDismiss: {
            if preparedGrocery {
                preparedGrocery = false
                Task { await model.reviewEditor() }
            }
        }) { target in
            NavigationStack {
                SharedGroceryLineView(household: household, target: target, onKeep: {
                    guard let current = model.packObservation, current.revision == target.revision,
                          current.scope.shop == target.shopID, current.scope.authorityEpoch == target.authorityEpoch else { return }
                    Task { await model.dismissPackChange(target.rowID, observed: current) }
                }) {
                    preparedGrocery = true
                    selectedGrocery = nil
                }
            }
        }.sheet(item: $mealDaySelection) { selected in
            SharedMealDaySheet(model: model, selection: selected)
        }.sheet(item: Binding(get: { model.foodEditor }, set: { if $0 == nil { model.cancelFoodEditor() } })) { context in
            NavigationStack { SharedDemandFlowView(shopModel: model, editor: context) }
        }.sheet(item: Binding(get: { model.trackingEditor }, set: { if $0 == nil { model.cancelFoodEditor() } })) { context in
            NavigationStack { SharedTrackingShopView(owner: model, editor: context) }
        }.disabled(model.busy).task {
            await model.load()
            if reviewPreparedPacks, !openedPreparedReview, model.editing {
                openedPreparedReview = true
                await model.reviewEditor()
            }
        }
        .confirmationDialog(ht("Clear this local shared-shop retry?"), isPresented: $clearingRetry, titleVisibility: .visible) {
            Button(ht("I reviewed the current shop; clear retry"), role: .destructive) { Task { await model.clearPendingAfterReview() } }
        } message: { Text(ht("Clearing a retry does not undo a shop change already received by the service.")) }
    }

    private var shopIdentity: some View {
        Section {
            HouseholdScopeHeading(scope: model.scope)
            if model.pending == nil, let shop = model.shop, let checked = model.lastShopSync {
                VStack(alignment: .leading, spacing: 6) {
                    BrandScopeLabel(phaseName(shop.phase), systemImage: shopPhaseSymbol(shop.phase))
                    if shop.phase == "draft", shop.nextCursor == nil, !shop.lines.isEmpty {
                        let priced = shop.lines.filter { $0.unitPriceMinor != nil }.count
                        LabeledContent(shopText("Items with a price"), value: String(format: householdTripText("%lld of %lld"),
                            locale: .current, Int64(priced), Int64(shop.lines.count)))
                            .font(.headline)
                    }
                    LabeledContent(ht("Last checked"), value: checked.formatted(date: .abbreviated, time: .shortened))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func baseline(for review: SharedShopReview) -> ShopperShop? {
        guard review.kind == "shop.patch", let shop = model.shop, shop.shopId == review.shopID,
              shop.shopRevision == review.base.shopRevision, shop.authorityEpoch == review.base.authorityEpoch,
              shop.nextCursor == nil else { return nil }
        return shop
    }
    @ViewBuilder private func changedPacks(_ shop: ShopperShop) -> some View {
        if let seen = model.packObservation, !seen.previous.isEmpty {
            Section(checkText("Changed pack counts")) {
                Text(checkText("Compared with the last complete shop loaded on this device.")).font(.footnote)
                ForEach(shop.lines) { line in
                    if let id = UUID(uuidString: line.id), let old = seen.previous[id] {
                        Button {
                            selectedGrocery = SharedGroceryTarget(shopID: seen.scope.shop, rowID: id, revision: seen.revision,
                                                                  authorityEpoch: seen.scope.authorityEpoch, reply: nil)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: line.originalItem)
                                Text(String(format: checkText("Previously %1$ld packs · now %2$ld"), old, line.packs))
                            }
                        }.accessibilityIdentifier("sharedGrocery.change." + line.id)
                        Button(checkText("Dismiss change on this device")) {
                            Task { await model.dismissPackChange(id, observed: seen) }
                        }
                    }
                }
            }
        } else if model.packComparisonUnavailable {
            Text(checkText("Earlier pack counts are unknown for this visit.")).font(.footnote)
        }
    }

    @ViewBuilder private var delivery: some View {
        switch model.delivery {
        case .none: EmptyView()
        case .waiting:
            Section(ht("Shared shop action waiting")) {
                Text(ht("The result is not confirmed. Retry the same saved action to avoid creating another shop or repeating a change."))
                    .font(.body.weight(.medium)).foregroundStyle(Theme.warning)
                Button(ht("Retry the same shared shop action")) { Task { await model.retry() } }.accessibilityIdentifier("sharedShop.retry")
                if model.reviewedCurrentFacts { Button(ht("Clear after reviewing current shop")) { clearingRetry = true } }
            }
        case .needsReview:
            if model.canCompleteCook, let occurrence = model.pendingCookOccurrence, let id = model.scope.shopId.flatMap(UUID.init(uuidString:)) {
                NavigationLink(cookingText("Review cooking and current stock")) {
                    SharedCookCompletionView(model: model, household: household, shopID: id, occurrence: occurrence)
                }
            }
            Section {
                if model.pending?.sharedTrackingBinding != nil || model.pending?.sharedRequestUndoBinding != nil {
                    Text(st("The saved action is unresolved. Refresh current access, then retry the same saved action. A refresh does not undo or discard it."))
                    Button(st("Refresh access for exact retry")) { Task { await model.load() } }
                        .accessibilityIdentifier("sharedTracking.refreshRetry")
                } else if model.pending == nil {
                    Text(st("This review can no longer be applied. Refresh current facts and review a new action explicitly."))
                    Button(st("Refresh current facts")) { Task { await model.load() } }
                } else {
                    Text(ht("Refresh the current shared shop before clearing this retry and reviewing a fresh action."))
                    if model.reviewedCurrentFacts { Button(ht("Clear after reviewing current shop")) { clearingRetry = true } }
                }
            }
        case .confirmed(let receipt):
            Section {
                Label(ht("Shared shop change confirmed"), systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(Theme.action)
                LabeledContent(ht("Revision"), value: receipt.shopRevision.formatted())
            }
        }
    }
    private func phaseName(_ phase: String) -> String {
        switch phase {
        case "draft": ht("Draft shared shop")
        case "frozen": ht("Frozen shared shop")
        case "placed": ht("Order reported placed")
        case "closed": ht("Closed shared shop")
        default: ht("Check current shop status")
        }
    }
    private func actionName(_ kind: String) -> String {
        switch kind { case "shop.create": return ht("Create reviewed shared shop"); case "shop.patch": return ht("Publish reviewed items and quote"); case "shop.transferAuthority": return ht("Transfer shopper authority"); case "shop.freeze": return ht("Freeze reviewed shared shop"); default: return ht("Reopen reviewed shared shop") }
    }
}
private struct SharedShopEditor: View {
    @ObservedObject var model: HouseholdShopModel
    @State private var expandedLine: UUID?

    let focus: FocusState<String?>.Binding

    init(model: HouseholdShopModel, focus: FocusState<String?>.Binding) {
        self.model = model
        self.focus = focus
        _expandedLine = State(initialValue: model.draft.lines.count == 1 ? model.draft.lines.first?.id : nil)
    }

    var body: some View {
        Section(ht("Entered shared items")) {
            if model.draft.canChooseCurrency {
                GroceryCurrencyPicker(selection: Binding(get: { model.draft.currency }, set: { model.draft.changeCurrency($0) }))
                Text(ht("Changing currency clears the entered prices and amounts."))
            } else {
                LabeledContent(tr("Currency"), value: model.draft.currency.rawValue)
            }
            Text(ht("Enter each actual pack separately from its price. A blank price remains unknown."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(model.draft.lines) { snapshot in
                lineEditor(snapshot)
            }
            Button(ht("Add shared line")) {
                let line = SharedShopLineDraft()
                model.draft.lines.append(line)
                expandedLine = line.id
            }.disabled(model.draft.lines.count >= 200)
            Toggle(ht("This includes all remaining items for the stated quote scope"), isOn: $model.draft.complete)
        }
        Section(ht("Entered quote and cap")) {
            Picker(ht("Quote scope"), selection: $model.draft.scope) { scopeOptions }
            Picker(ht("Cap scope"), selection: $model.draft.capScope) { scopeOptions; Text(ht("Unknown")).tag("unknown") }
            costField("Cap in %@, blank if unknown", $model.draft.cap)
            Picker(ht("Retailer fee rule"), selection: $model.draft.feeKind) {
                Text(ht("Fixed fee")).tag("fixed"); Text(ht("Fee depends on eligible subtotal")).tag("threshold")
            }
            if model.draft.feeKind == "fixed" { costField("Retailer fee in %@, blank if unknown", $model.draft.fee) }
            else {
                costField("Fee threshold in %@", $model.draft.threshold)
                costField("Fee below threshold in %@, blank if unknown", $model.draft.belowFee)
                costField("Fee at or above threshold in %@, blank if unknown", $model.draft.aboveFee)
            }
            costField("Tax in %@, blank if unknown", $model.draft.tax)
            costField("Deposits in %@, blank if unknown", $model.draft.deposits)
            costField("Discounts in %@, blank if unknown", $model.draft.discounts)
            DatePicker(ht("Quote recorded"), selection: $model.draft.observedAt)
            DatePicker(ht("Quote expires"), selection: $model.draft.expiresAt).accessibilityIdentifier("sharedShop.quote.expires")
            Text(ht("Only enter zero when confirmed. Unknown or incomplete costs remain unresolved in request previews."))
            if model.showsNoticeInEditor, let notice = model.notice {
                // Keep validation beside the quote and the action that requested it.
                SharedShopNotice(message: notice)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warningSurface, in: RoundedRectangle(cornerRadius: 12))
            }
            Button(ht("Review entered shared shop")) {
                // Finish editing before the busy state disables the form. On
                // iOS 17, disabling a focused field otherwise sends its editing
                // callbacks during SwiftUI's view update.
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                Task { await model.reviewEditor() }
            }.buttonStyle(PrimaryAction()).accessibilityIdentifier("sharedShop.reviewEditor")
            Button(ht("Cancel shared shop edit")) { model.cancelEditing() }
        }
    }
    private func lineEditor(_ snapshot: SharedShopLineDraft) -> some View {
        let line = dinnerDraftBinding(snapshot, in: $model.draft.lines)
        let id = snapshot.id
        let key = "sharedShop.line." + id.uuidString.lowercased()
        let name = snapshot.item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ht("Unnamed pack") : snapshot.item
        let price: String
        if snapshot.price.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            price = ht("Price unknown")
        } else if let minor = try? HouseholdInboxModel.priceMinor(snapshot.price) {
            price = moneyText(Money(minorUnits: Int64(minor), currency: model.draft.currency))
        } else {
            price = ht("Check entered price")
        }
        let summary = String(format: ht("Packs: %lld · Price per pack: %@"), locale: .current, Int64(snapshot.packs), price)
        let expanded = Binding(get: { expandedLine == id }, set: { expandedLine = $0 ? id : nil })
        return DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 8) {
                WorkingField(ht("Pack or item name")) {
                    TextField(ht("Pack or item name"), text: line.item, prompt: Text(verbatim: ""))
                        .textFieldStyle(WorkingInputStyle()).accessibilityIdentifier(key + ".item")
                }
                Stepper(value: line.packs, in: 1...10_000) { LabeledContent(ht("Whole packs"), value: line.wrappedValue.packs.formatted()) }
                let priceLabel = householdCurrencyLabel("Price per pack in %@, blank if unknown", currency: model.draft.currency.rawValue)
                WorkingField(priceLabel) {
                    TextField(priceLabel, text: line.price, prompt: Text(verbatim: "")).keyboardType(.decimalPad)
                        .textFieldStyle(WorkingInputStyle()).focused(focus, equals: key + ".price")
                        .accessibilityIdentifier(key + ".price")
                }
                Toggle(ht("Counts toward the retailer fee threshold"), isOn: line.feeEligible)
                Button(ht("Remove this shared line"), role: .destructive) { expandedLine = nil; model.draft.lines.removeAll { $0.id == id } }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).font(.headline)
                Text(verbatim: summary).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(label: name + ", " + summary, identifier: key + ".edit"))
    }

    @ViewBuilder private var scopeOptions: some View {
        Text(ht("Whole checkout")).tag("wholeCheckout"); Text(ht("Item only")).tag("item"); Text(ht("Dinner only")).tag("dinner")
    }
    private func costField(_ key: String, _ binding: Binding<String>) -> some View {
        let label = householdCurrencyLabel(key, currency: model.draft.currency.rawValue)
        return WorkingField(label) {
            TextField(label, text: binding, prompt: Text(verbatim: "")).keyboardType(.decimalPad)
                .textFieldStyle(WorkingInputStyle()).focused(focus, equals: key)
                .accessibilityIdentifier("sharedShop.cost." + key.replacingOccurrences(of: "%@", with: "USD"))
        }
    }
}
struct SharedShopFields: View {
    let quote: ShopperQuote
    let lines: [ShopperBasketLine]
    var previous: ShopperShop? = nil

    var body: some View {
        if let previous {
            let retained = Set(lines.map { $0.id.lowercased() })
            ForEach(previous.lines.filter { !retained.contains($0.id.lowercased()) }) { removed in
                VStack(alignment: .leading, spacing: 6) {
                    Label(shopText("Proposed removal"), systemImage: "minus.circle")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
                    pack(removed, currency: previous.quote.currency)
                }
            }
        }
        ForEach(lines) { line in
            VStack(alignment: .leading, spacing: 6) {
                if let previous {
                    if let original = previous.lines.first(where: { $0.id.lowercased() == line.id.lowercased() }) {
                        if original != line {
                            BrandScopeLabel(ht("Current shared shop"), systemImage: "basket")
                            pack(original, currency: previous.quote.currency)
                            Divider()
                            BrandScopeLabel(shopText("Proposed change"), systemImage: "pencil")
                        }
                    } else {
                        BrandScopeLabel(shopText("Proposed addition"), systemImage: "plus.circle")
                    }
                }
                pack(line, currency: quote.currency)
            }
        }
        LabeledContent(tr("Currency"), value: quote.currency)
        LabeledContent(ht("Quote scope"), value: householdScope(quote.scope))
        Text(quote.complete ? ht("All remaining items included") : ht("Remaining items are not confirmed complete"))
        LabeledContent(ht("Cap"), value: householdMoney(quote.capMinor, currency: quote.currency))
        LabeledContent(ht("Cap scope"), value: householdScope(quote.capScope))
        if quote.fee.kind == "fixed" { LabeledContent(ht("Retailer fee"), value: householdMoney(quote.fee.amountMinor, currency: quote.currency)) }
        else {
            LabeledContent(ht("Fee threshold"), value: householdMoney(quote.fee.thresholdMinor, currency: quote.currency))
            LabeledContent(ht("Fee below threshold"), value: householdMoney(quote.fee.belowMinor, currency: quote.currency))
            LabeledContent(ht("Fee at or above threshold"), value: householdMoney(quote.fee.aboveMinor, currency: quote.currency))
        }
        LabeledContent(ht("Tax"), value: householdMoney(quote.taxesMinor, currency: quote.currency))
        LabeledContent(ht("Deposits"), value: householdMoney(quote.depositsMinor, currency: quote.currency))
        LabeledContent(ht("Discounts"), value: householdMoney(quote.discountsMinor, currency: quote.currency))
        LabeledContent(ht("Quote recorded"), value: householdTime(quote.observedAt))
        LabeledContent(ht("Quote expires"), value: householdTime(quote.expiresAt))
    }

    private func pack(_ line: ShopperBasketLine, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: line.originalItem).font(.headline)
            LabeledContent(ht("Whole packs"), value: line.packs.formatted())
            LabeledContent(ht("Price per pack"), value: householdMoney(line.unitPriceMinor, currency: currency))
            Text(line.feeEligible ? ht("Counts toward the retailer fee threshold") : ht("Does not count toward the retailer fee threshold"))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}
