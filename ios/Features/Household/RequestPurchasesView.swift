import HouseholdClient
import SwiftUI

func purchaseStatus(_ outcome: ConfirmedRequestPurchase?) -> String {
    switch outcome {
    case .bought: ht("Shopper confirmed bought")
    case .notBought: ht("Shopper confirmed not bought")
    case nil: ht("Purchase unconfirmed")
    }
}

struct RequestPurchasesView: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var inbox: HouseholdInboxModel
    let shopID: String
    @State private var reviewing: RequestPurchaseMatch?

    private var placed: SharedDeliveryPage? {
        inbox.placedPurchasePage(in: model, shopID: shopID)
    }

    var body: some View {
        JournalList {
            if let placed {
                ShopperDeliverySection(model: inbox)
                Section {
                    let matches = inbox.purchaseMatches(placed: placed)
                    ForEach(matches) { match in
                        Button {
                            reviewing = match
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: match.request.originalItem).font(Theme.editorialFont(.title3)).foregroundStyle(Theme.ink)
                                if let author = match.request.authorAlias { Text(verbatim: author).font(.subheadline) }
                                Text(purchaseStatus(match.request.purchaseOutcome)).font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.secondary)
                                if inbox.supportsPurchaseAttribution {
                                    PurchaseAttributionLabels(request: match.request)
                                }
                            }
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("purchase.request." + match.request.id)
                        .disabled(inbox.busy || model.busy || inbox.pending != nil || model.pending != nil)
                    }
                    if !inbox.busy && matches.isEmpty { Text(ht("No linked requests on this page.")) }
                    if inbox.nextCursor != nil {
                        Button(ht("Load more requests")) { Task { await inbox.load(more: true) } }.disabled(inbox.busy)
                    }
                }
                Button(ht("Refresh requests")) { Task {
                    await model.load()
                    await model.loadDelivery()
                    await inbox.load()
                } }.disabled(model.busy || inbox.busy)
                if let notice = inbox.notice { Text(notice) }
            } else { Text(ht("Shopper access has ended. Return to household settings.")) }
        }
        .navigationTitle(ht("Family request purchases"))
        .task { await inbox.load() }
        .sheet(item: $reviewing) { reviewed in
            NavigationStack {
                if let page = placed, let match = inbox.purchaseMatch(reviewed.id, placed: page), match == reviewed {
                    RequestPurchaseEditor(match: match, busy: inbox.busy || model.busy || inbox.pending != nil || model.pending != nil,
                                          supportsAttribution: inbox.supportsPurchaseAttribution, requests: inbox.requests) { outcome, buyer in
                        guard let current = placed, model.pending == nil else { return }
                        await inbox.confirmPurchase(match, outcome: outcome, placed: current, purchaser: buyer)
                        reviewing = nil
                    }
                } else {
                    ContentUnavailableView(ht("Request details changed"), systemImage: "arrow.clockwise",
                                           description: Text(ht("Refresh requests and review the current placed order.")))
                        .toolbar { Button(ht("Done")) { reviewing = nil } }
                }
            }
        }
        .onChange(of: placed == nil) { _, unavailable in if unavailable { reviewing = nil } }
    }
}

private extension HouseholdInboxModel {
    func canReadPurchasePage(in model: HouseholdShopModel, shopID: String) -> Bool {
        supportsPurchaseConfirmation && model.canReadDelivery &&
        model.scope.capabilities.contains("request_purchase_confirmation") &&
        model.scope.memberId == memberID && model.scope.household.id == householdID &&
        model.scope.shopId == shopID && self.shopID == shopID
    }

    func placedPurchasePage(in model: HouseholdShopModel, shopID: String) -> SharedDeliveryPage? {
        guard canReadPurchasePage(in: model, shopID: shopID), let page = model.deliveryRecord,
              UUID(uuidString: shopID) == page.shopId else { return nil }
        return page
    }
}

struct DuplicatePurchasedRequestSection: View {
    @ObservedObject var shop: HouseholdShopModel
    @ObservedObject var inbox: HouseholdInboxModel
    let request: OwnRequest
    let group: RequestDuplicateGroup

    var body: some View {
        if inbox.canSelectSameItem(for: request), inbox.canReadPurchasePage(in: shop, shopID: request.shopId),
           group.requests.contains(where: { $0.id != request.id && $0.purchaseOutcome == .bought && $0.linkedLineId != nil }) {
            Section(ht("Previously purchased for this pickup")) {
                if let page = inbox.placedPurchasePage(in: shop, shopID: request.shopId),
                   let current = inbox.shop, current.shopRevision == page.shopRevision,
                   current.authorityEpoch == page.authorityEpoch, current.placedRevision == page.placedRevision {
                    let groupIDs = Set(group.requests.map(\.id))
                    let matches = inbox.purchaseMatches(placed: page).filter {
                        groupIDs.contains($0.id) && $0.isConfirmedSource(for: request)
                    }
                    if matches.isEmpty {
                        Text(ht("The confirmed purchase is no longer available for this request."))
                    }
                    ForEach(matches) { match in
                        if let sourceID = UUID(uuidString: match.id) {
                            let source = match.request
                            VStack(alignment: .leading, spacing: 4) {
                                Text(match.line.name).font(.headline)
                                if let author = source.authorAlias { LabeledContent(ht("Requested by"), value: author) }
                                if let quantity = source.ownQuantity { Text(verbatim: quantity) }
                                if let packs = match.line.packs {
                                    LabeledContent(ht("Packs in the placed order"), value: packs.formatted())
                                }
                                Text(purchaseStatus(source.purchaseOutcome)).foregroundStyle(Theme.secondary)
                                Button(ht("Review as the same item")) {
                                    let target = ReviewedSameItemTarget.purchase(sourceRequestId: sourceID,
                                        sourceRequestRevision: source.revision, lineId: match.line.id,
                                        placedRevision: match.placedRevision)
                                    Task { await inbox.selectSameItem(target, for: request) }
                                }
                                .accessibilityIdentifier("household.duplicates.reviewPurchase." + source.id)
                            }
                        }
                    }
                } else {
                    Button(ht("Check the placed order")) {
                        Task {
                            await shop.load()
                            await shop.loadDelivery()
                            if let page = shop.deliveryRecord, page.shopRevision != inbox.shop?.shopRevision ||
                               page.authorityEpoch != inbox.shop?.authorityEpoch {
                                await inbox.load()
                            }
                        }
                    }
                    .accessibilityIdentifier("household.duplicates.checkPurchase")
                }
            }
            .disabled(shop.busy || inbox.busy || shop.pending != nil || inbox.pending != nil)
        }
    }
}

private struct PurchaseAttributionLabels: View {
    let request: OwnRequest

    var body: some View {
        if request.purchaseOutcome == .bought {
            LabeledContent(ht("Bought by"), value: request.reportedPurchaser ?? ht("Unknown"))
        }
        if let recorder = request.purchaseRecordedBy {
            LabeledContent(ht("Confirmation recorded by"), value: recorder)
        }
    }
}

private struct RequestPurchaseEditor: View {
    let match: RequestPurchaseMatch
    let busy: Bool
    let supportsAttribution: Bool
    let requests: [OwnRequest]
    let save: (ConfirmedRequestPurchase?, ReportedPurchaser?) async -> Void
    @State private var purchaser: ReportedPurchaser?
    @Environment(\.dismiss) private var dismiss
    @State private var review: Choice?

    private enum Choice: CaseIterable {
        case bought, notBought, clear
        var outcome: ConfirmedRequestPurchase? {
            switch self { case .bought: .bought; case .notBought: .notBought; case .clear: nil }
        }
        var label: String {
            switch self { case .bought: ht("Bought"); case .notBought: ht("Not bought"); case .clear: ht("Clear purchase confirmation") }
        }
    }

    var body: some View {
        WorkingForm {
            Section(ht("Received request")) {
                Text(verbatim: match.request.originalItem).marketJournalTitle(.title3).accessibilityIdentifier("purchase.review.original")
                LabeledContent(ht("Requested by"), value: match.request.authorAlias ?? ht("Unknown"))
                LabeledContent(ht("Quantity"), value: match.request.ownQuantity ?? ht("Unknown amount"))
                LabeledContent(ht("Received"), value: householdTime(match.request.receivedAt))
            }
            Section(ht("Matched line in the placed order")) {
                Text(verbatim: match.line.name).marketJournalTitle(.title3)
                LabeledContent(ht("Whole packs"), value: match.line.packs?.formatted() ?? ht("Unknown"))
                LabeledContent(ht("Placed revision"), value: match.placedRevision.formatted())
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            Section(ht("Current purchase status")) {
                Text(purchaseStatus(match.request.purchaseOutcome)).font(.headline)
                if supportsAttribution { PurchaseAttributionLabels(request: match.request) }
            }
            if let review {
                Section(ht("Review purchase confirmation")) {
                    Text(review.label).font(.headline)
                    if supportsAttribution, review == .bought {
                        Picker(ht("Bought by"), selection: $purchaser) {
                            Text(ht("Choose a purchaser")).tag(nil as ReportedPurchaser?)
                            Text(ht("Unknown")).tag(ReportedPurchaser.unknown as ReportedPurchaser?)
                            Text(ht("I bought it")).tag(ReportedPurchaser.myself as ReportedPurchaser?)
                            ForEach(requests) { request in
                                if request.shopId == match.request.shopId, request.canReportAuthorAsPurchaser == true,
                                   let alias = request.authorAlias {
                                    Text(verbatim: alias + " · " + request.originalItem)
                                        .tag(ReportedPurchaser.requestAuthor(id: request.id, revision: request.revision,
                                                                            expectedAlias: alias) as ReportedPurchaser?)
                                }
                            }
                        }.accessibilityIdentifier("purchase.buyer")
                    }
                    Text(ht("The requester will see the updated purchase status."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button(ht("Save reviewed status")) {
                        Task { await save(review.outcome, supportsAttribution && review == .bought ? purchaser : nil) }
                    }.buttonStyle(PrimaryAction())
                        .disabled(supportsAttribution && review == .bought && purchaser == nil)
                        .accessibilityIdentifier("purchase.save")
                    Button(ht("Change choice")) { self.review = nil }
                }
            } else {
                Section(ht("What happened to this request?")) {
                    ForEach(Choice.allCases, id: \.self) { choice in
                        if match.request.purchaseOutcome != choice.outcome || supportsAttribution && choice == .bought {
                            let changingBuyer = match.request.purchaseOutcome == .bought && choice == .bought
                            Button(changingBuyer ? ht("Review who bought this") : choice.label) {
                                purchaser = changingBuyer ? nil : .unknown
                                review = choice
                            }
                                .accessibilityIdentifier("purchase.choice." + (choice.outcome?.rawValue ?? "unknown"))
                        }
                    }
                }
            }
        }
        .disabled(busy)
        .navigationTitle(ht("Review request"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel")) { dismiss() }.disabled(busy) } }
    }
}
