import CoreDomain
import HouseholdClient
import LocalStore
import SwiftUI

struct PrivatePricePublicationView: View {
    @ObservedObject var pantry: PantryModel
    @ObservedObject var household: HouseholdModel
    let price: PrivatePriceEvidence
    let state: InventoryState
    @State private var history: HistoryFeatureModel?
    @State private var checkedService = false

    var body: some View {
        Group {
            if let history, pantry.phase == .ready, pantry.snapshot?.state == state, !household.locked,
               let scope = household.projection, scope.enrolled, scope.grantId == nil, household.identity != nil {
                PrivatePricePublicationForm(history: history, household: household, pantry: pantry, price: price, state: state)
            } else if !checkedService {
                ProgressView(HistoryCopy.text("Checking current access and records…"))
            } else {
                WorkingForm { Text(HistoryCopy.text("Reopen the private price and the current shared shop.")) }
            }
        }
        .task { history = household.makeHistoryModel(); checkedService = true }
        .onChange(of: household.projection) { _, _ in history?.enforceRuntime() }
        .onChange(of: household.identity?.subject) { _, _ in history?.enforceRuntime() }
        .onChange(of: household.locked) { _, _ in history?.enforceRuntime() }
        .privacySensitive()
    }
}

private struct PrivatePricePublicationForm: View {
    @ObservedObject var history: HistoryFeatureModel
    @ObservedObject var household: HouseholdModel
    @ObservedObject var pantry: PantryModel
    let price: PrivatePriceEvidence
    let state: InventoryState
    @Environment(\.scenePhase) private var scene
    @State private var shopID = ""
    @State private var branch = ""
    @State private var mode: HistoryFulfillmentMode?
    @State private var notice: String?

    @State private var verifying = false
    @State private var loading = true
    @AccessibilityFocusState private var headingFocused: Bool

    private var shops: [HistoryOwnedShop] { history.ownedShops.filter { $0.currency == price.currencyCode } }
    private var selectedShop: HistoryOwnedShop? { shops.first { $0.shopId == shopID } }
    private var readyForReview: Bool {
        history.canBeginObservation && selectedShop != nil && mode != nil &&
            !branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ScrollViewReader { proxy in
            WorkingForm {
                if loading {
                    ProgressView(HistoryCopy.text("Checking current access and records…"))
                } else if history.authorized {
                    if let saved = history.selectedObservation {
                        Section {
                            HistoryPanel(HistoryCopy.text("Price shared"), detail: history.notice,
                                         pose: .checked, tint: DinnerTint.sage)
                                .accessibilityFocused($headingFocused)
                            HistoryObservationDetails(observation: saved)
                        }
                        .id("publication.saved")
                    } else if history.hasUnresolvedWrite {
                        Section {
                            if let notice = history.notice { Text(verbatim: notice) }
                            Text(HistoryCopy.text("Open household price history to reconcile the reviewed write."))
                            NavigationLink {
                                HistoryRecordsEntryView(household: household)
                            } label: {
                                HistoryRouteLabel(HistoryCopy.text("Prices and period budgets"), symbol: "tag")
                            }
                            .disabled(history.busy)
                        }
                        .id("publication.pending")
                    } else if case .observation(let review) = history.reviewed {
                        reviewSection(review)
                    } else {
                        selection
                    }
                } else {
                    Text(HistoryCopy.text("Reopen the private price and the current shared shop."))
                }
            }
            .onChange(of: history.reviewed) { _, review in
                if review != nil {
                    proxy.scrollTo("publication.review", anchor: .top)
                    headingFocused = true
                }
            }
            .onChange(of: history.busy) { _, busy in
                guard !busy else { return }
                if history.selectedObservation != nil {
                    proxy.scrollTo("publication.saved", anchor: .top)
                    headingFocused = true
                } else if history.hasUnresolvedWrite {
                    proxy.scrollTo("publication.pending", anchor: .top)
                }
            }
        }
        .navigationTitle(HistoryCopy.text("Review for a shared shop"))
        .task {
            loading = true
            await history.load()
            shopID = shops.first { $0.shopId == history.currentShopID }?.shopId ?? ""
            branch = price.branch ?? ""
            mode = price.mode.flatMap { HistoryFulfillmentMode(rawValue: $0.rawValue) }
            loading = false
        }
        .onDisappear { history.cancelReview() }
        .onChange(of: scene) { _, next in if next != .active { history.cancelReview() } }
    }

    @ViewBuilder private var selection: some View {
        Section {
            HistoryPanel(price.name, detail: price.store + " · " + price.date.formatted(date: .abbreviated, time: .shortened), pose: .book)
            if let amount = price.amountMinor, let minor = Int(exactly: amount) {
                LabeledContent(HistoryCopy.text("Entered price"), value: HistoryCopy.money(minor, currency: price.currencyCode)).monospacedDigit()
            }
            Text(HistoryCopy.text("You’ll review the original wording and price before sharing a separate record."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        Section {
            if !shops.isEmpty {
                Picker(HistoryCopy.text("Assigned shop"), selection: $shopID) {
                    Text(HistoryCopy.text("Choose shared shop")).tag("")
                    ForEach(shops) { shop in Text(HistoryCopy.shop(shop)).tag(shop.shopId) }
                }
            } else if !history.busy {
                Text(HistoryCopy.text("Choose a shop assigned to you that uses the same currency as this price."))
            }
            if history.ownedShopCursor != nil {
                Button(HistoryCopy.text("Load more assigned shops")) { Task { await history.loadOwnedShops(more: true) } }
                    .disabled(history.busy)
            }
            if !shops.isEmpty {
                HistoryInput(HistoryCopy.text("Branch or location"), text: $branch)
                Picker(HistoryCopy.text("Fulfillment mode"), selection: $mode) {
                    Text(HistoryCopy.text("Choose a fulfillment mode")).tag(nil as HistoryFulfillmentMode?)
                    ForEach(HistoryFulfillmentMode.allCases, id: \.self) { value in Text(HistoryCopy.mode(value.rawValue)).tag(Optional(value)) }
                }
            }
            if let notice = notice ?? history.notice { Text(verbatim: notice) }
            if !shops.isEmpty {
                Button(HistoryCopy.text("Review selected fields")) {
                    do {
                        guard let selectedShop, let mode else { throw HistoryDraftError.invalid }
                        try history.reviewPublication(try PrivatePricePublication.observation(price, workspace: state.workspaceID,
                            shop: selectedShop, branch: branch, mode: mode))
                        notice = nil
                    } catch { notice = HistoryCopy.text("Review the selected shop, branch and fulfillment mode.") }
                }
                .buttonStyle(PrimaryAction())
                .disabled(!readyForReview)
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Shared shop for this record"), symbol: "person.2")
        }
    }

    private func reviewSection(_ review: HistoryPriceObservation) -> some View {
        Section {
            Text(HistoryCopy.text("The household receives these selected fields as a separate price record."))
            if review.usablePack == nil {
                Text(HistoryCopy.text("This price is for reference only. Basket comparisons will skip it."))
            }
            if let assigned = history.ownedShops.first(where: { $0.shopId == review.shopId }) { Text(HistoryCopy.shop(assigned)) }
            HistoryObservationDetails(observation: review)
            Button(HistoryCopy.text("Publish this price to the selected shop")) {
                Task {
                    guard !verifying else { return }
                    verifying = true
                    defer { verifying = false }
                    do {
                        try await pantry.verifyPriceSource(price, expected: state)
                        guard scene == .active, history.authorized, history.reviewed == .observation(review) else { return }
                        history.approved = true
                        await history.applyReviewed()
                    } catch {
                        history.cancelReview()
                        notice = HistoryCopy.text("Reopen the private price and the current shared shop.")
                    }
                }
            }
            .buttonStyle(PrimaryAction())
            .disabled(verifying || history.busy)
            if verifying { ProgressView(HistoryCopy.text("Checking current access and records…")) }
            Button(pantryText("Cancel"), role: .cancel) { history.cancelReview() }
                .disabled(history.busy).frame(minHeight: 44)
        } header: {
            HistoryHeading(HistoryCopy.text("Publish selected price evidence"), symbol: "doc.text.magnifyingglass")
                .accessibilityFocused($headingFocused)
        }
        .id("publication.review")
    }
}

enum PrivatePricePublication {
    static func observation(_ price: PrivatePriceEvidence, workspace: UUID, shop: HistoryOwnedShop,
                            branch: String, mode: HistoryFulfillmentMode) throws -> HistoryPriceObservation {
        try price.validateForRecording()
        guard price.currencyCode == shop.currency, Currency(rawValue: price.currencyCode) != nil, let minor = price.amountMinor, let amount = Int(exactly: minor),
              let revision = Int(exactly: price.revision) else { throw HistoryDraftError.invalid }
        let kind: HistoryPriceKind
        switch price.source {
        case .paidReceipt: kind = .paidReceipt
        case .paidManual: kind = .paidManual
        case .shelf: kind = .shelf
        case .currentQuote: kind = .quote
        case .adjustment: throw HistoryDraftError.invalid
        }
        let sourceID = ReceiptAcquisition.identity(["share-price", shop.shopId, workspace.uuidString, price.id.uuidString]).uuidString.lowercased()
        let sharedID = ReceiptAcquisition.identity(["shared-price-version", sourceID, String(price.revision)]).uuidString.lowercased()
        let pack = try sharedPack(price)
        return try .init(id: sharedID, shopId: shop.shopId, itemName: price.name, packLabel: pack.label,
            usablePack: pack.usable, price: .exact(minor: amount), store: price.store, branch: branch, channel: kind == .shelf ? .storeShelf : .unspecified,
            mode: mode, eligibility: price.eligibility ?? "", observedAt: HistoryDate.string(price.date), sourceText: price.sourceText,
            sourceLocale: Locale.current.identifier, evidenceKind: kind, sourceRevision: .init(sourceId: sourceID, revision: revision,
                shopRevision: shop.revision, authorityEpoch: shop.authorityEpoch), variant: price.variant, currency: price.currencyCode)
    }

    /// Publishing a price does not establish a whole pack for basket comparisons.
    private static func sharedPack(_ price: PrivatePriceEvidence) throws -> (label: String, usable: HistoryUsablePack?) {
        if let image = price.shelfImage, image.basis != .bundle {
            guard image.basis == .unit else { return (pantryText("Price basis unclear"), nil) }
            let basis = price.pack.map { " · " + pantryQuantity($0.perPackage) } ?? ""
            return (pantryText("Displayed unit price") + basis, nil)
        }
        guard let pack = price.pack, let unit = HistoryUnit(rawValue: pack.perPackage.unit.rawValue) else {
            return (HistoryCopy.text("Package quantity unknown"), nil)
        }
        let amount: Rational
        let label: String
        let literal: String
        if case .paidReceipt(let source) = price.source {
            guard source.documentLine?.stage != .order, let usable = price.confirmedUsable else {
                return (HistoryCopy.text("Package quantity unknown"), nil)
            }
            // Receipt quantities may carry private notes. Share just the reviewed amount and unit.
            amount = usable.amount
            literal = pantryQuantity(usable)
            label = pantryFormat("Usable %@", literal)
            guard amount > .zero else { return (label, nil) }
        } else {
            amount = try pack.perPackage.amount.multiplied(by: Rational(pack.count))
            literal = String(pack.count) + " × " + pack.perPackage.originalLiteral
            label = literal
        }
        let quantity = try HistoryUsablePack.Amount(numerator: Int(amount.numerator), denominator: Int(amount.denominator))
        return (label, try HistoryUsablePack(amount: quantity, unit: unit, originalLiteral: literal))
    }
}
