import CoreDomain
import LocalStore
import SwiftUI

struct WalkInReceiptBasis: Equatable {
    let shopID: UUID
    let revision: UUID
    let stop: ShoppingStop
    let picked: [ShoppingLine]
    let unresolvedHere: [ShoppingLine]

    init(shop: ShoppingLedger) {
        shopID = shop.id
        revision = shop.revisionID
        stop = shop.currentStop
        picked = shop.lines.filter { !$0.isTrashed && !$0.isHandled && $0.inStorePickedAt != nil }
        unresolvedHere = shop.lines.filter { !$0.isTrashed && !$0.isHandled && $0.stopObservation?.stopID == shop.currentStop.id }
    }
}

/// A comparison here reads a dated private purchase. Its pairings last only in this sheet.
struct WalkInReceiptComparisonLink: View {
    @ObservedObject var ledger: LedgerModel
    let shop: ShoppingLedger
    @Binding var requests: ReceiptRequests
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.scenePhase) private var scene
    @State private var session: Session?
    @State private var editingRequests = false
    @State private var failed = false

    private struct Session: Identifiable {
        let id = UUID()
        let adult: CapturePrivateIdentity
        let accessGeneration, householdGeneration, ledgerID, pantryID: UUID
        let basis: WalkInReceiptBasis
        let pantry: PantryModel
    }
    private var adult: CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, authorize() else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }
    private func valid(_ value: Session) -> Bool {
        adult == value.adult && access.generation == value.accessGeneration && household.generation == value.householdGeneration &&
        ledger.sourceWorkspaceID == value.ledgerID && pickup.sourceWorkspaceID == value.pantryID &&
        ledger.shop?.id == value.basis.shopID && ledger.shop?.revisionID == value.basis.revision &&
        ledger.shop?.currentStop == value.basis.stop && pickup.pantryReadIsCurrent && !pickup.hasPendingSave &&
        !ledger.hasPendingLedgerDeletion
    }
    var body: some View {
        Group {
            if adult != nil, shop.lines.contains(where: { !$0.isTrashed && !$0.isHandled }) {
                Button { editingRequests = true } label: {
                    ShopActionLabel(receiptSplitText("Who asked for what?"),
                                    detail: receiptSplitText("Plan a receipt split"), systemImage: "person.2")
                }
                .accessibilityIdentifier("trip.receipt.requests")
                .sheet(isPresented: $editingRequests) {
                    if adult != nil, ledger.shop?.id == shop.id {
                        NavigationStack { ReceiptRequestEditor(requests: $requests, shop: shop) }
                    }
                }
            }
            if adult != nil, pickup.pantryReadIsCurrent, shop.lines.contains(where: { !$0.isTrashed && !$0.isHandled && $0.inStorePickedAt != nil }) {
                Button {
                    guard let adult, let ledgerID = ledger.sourceWorkspaceID, let pantryID = pickup.sourceWorkspaceID,
                          let pantry = pickup.makePantryModel() else { failed = true; return }
                    failed = false
                    session = Session(adult: adult, accessGeneration: access.generation, householdGeneration: household.generation,
                        ledgerID: ledgerID, pantryID: pantryID, basis: .init(shop: shop), pantry: pantry)
                } label: {
                    ShopActionLabel(receiptJourneyText("Compare a saved receipt with this list"), systemImage: "receipt")
                }
                .accessibilityIdentifier("trip.receipt.compare")
                .sheet(item: $session) { value in
                    NavigationStack {
                        if valid(value) {
                            WalkInReceiptReview(model: value.pantry, basis: value.basis, shop: shop,
                                                layout: ledger.workspace.listLayout.layout(for: shop),
                                                requests: requests, authorize: { valid(value) })
                        } else { Text(receiptJourneyText("The stop or access changed. Return to the list to start again.")) }
                    }
                }
                if failed { Text(putawayText("This receipt is unavailable.")) }
            }
        }
        .onChange(of: scene) { _, phase in if phase != .active { session = nil } }
        .onChange(of: adult) { _, _ in session = nil; editingRequests = false; failed = false }
    }
}

private struct WalkInReceiptReview: View {
    @ObservedObject var model: PantryModel
    let basis: WalkInReceiptBasis
    let shop: ShoppingLedger
    let layout: ShopListLayout
    let requests: ReceiptRequests
    let authorize: @MainActor () -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var headers: [ReviewedReceiptHeader] = []
    @State private var cursor: UUID?
    @State private var hasMore = true
    @State private var busy = false
    @State private var failed = false
    @State private var selection: ReviewedReceiptHeader?
    @State private var lines: [ReviewedReceiptDecision] = []
    @State private var loadedState: InventoryState?
    @State private var comparisons: [UUID: UUID] = [:]
    @State private var split = ReceiptSplit(requests: .init(), rows: [], header: nil)

    var body: some View {
        JournalList {
            if authorize() {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: shop.title).marketJournalTitle(.title2)
                        if !basis.stop.name.isEmpty {
                            Text(tripFormat("Store · %@", basis.stop.name)).font(.subheadline.weight(.medium))
                        }
                        Text(receiptJourneyText("This is a private comparison. Your list can include items picked at earlier stops. Closing clears the comparison."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                if let header = selection, model.permitsReceiptCopy(header), let loadedState, model.snapshot?.state == loadedState {
                    comparisonSections(header)
                } else if selection != nil {
                    Text(receiptJourneyText("The receipt changed. Open it again from your list."))
                } else {
                    Section(receiptJourneyText("Choose a dated receipt")) {
                        ForEach(headers.filter { model.permitsReceiptCopy($0) }) { header in
                            Button { Task { await select(header) } } label: { ReviewedReceiptHeading(header: header) }.disabled(busy)
                        }
                        if !hasMore && headers.isEmpty { Text(receiptJourneyText("No dated receipts yet. Save a receipt in Pantry, then return here.")) }
                        if hasMore && model.permitsReceiptSource && !busy {
                            Button(receiptJourneyText("Load more receipts")) { Task { await loadHeaders() } }
                        }
                    }
                }
                if busy { ProgressView(pantryText("Working…")) }
                if failed { Text(putawayText("Could not load receipt decisions.")) }
            }
        }
        .privacySensitive().navigationTitle(receiptJourneyText("Compare this shop")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Done")) { dismiss() } } }
        .task {
            await model.loadForReceiptComparison()
            if model.permitsReceiptSource { await loadHeaders() } else if authorize() { failed = true }
        }
    }

    @ViewBuilder private func comparisonSections(_ header: ReviewedReceiptHeader) -> some View {
        let matchedIDs = Set(comparisons.values)
        let remaining = lines.filter { !matchedIDs.contains($0.id) }
        let options = lines.filter { $0.selectableItemName != nil }
        Section {
            ReviewedReceiptHeading(header: header)
            if !lines.isEmpty {
                NavigationLink {
                    ReceiptSplitReview(split: $split, model: model, header: header, authorize: {
                        authorize() && selection == header && model.permitsReceiptCopy(header) &&
                        loadedState != nil && model.snapshot?.state == loadedState
                    }, verify: {
                        guard let state = loadedState, try await model.savedReceipt(id: header.id) == header else { return false }
                        return try await readLines(header, state: state) == lines
                    })
                } label: {
                    ShopActionLabel(receiptSplitText("Split this receipt"),
                                    detail: receiptSplitText("Match picks below to bring over requests."),
                                    systemImage: "person.2")
                }
                .accessibilityIdentifier("trip.receipt.split")
            }
            Button {
                selection = nil
                split = ReceiptSplit(requests: .init(), rows: [], header: nil)
                loadedState = nil
                comparisons = [:]
                lines = []
                failed = false
            } label: {
                ShopActionLabel(receiptJourneyText("Choose a different receipt"), systemImage: "arrow.triangle.2.circlepath")
            }
        }
        Section(receiptJourneyText("Picked on your list")) {
            VStack(alignment: .leading, spacing: 5) {
                Text(shopFormat("Matched picks · %lld of %lld", Int64(comparisons.count), Int64(basis.picked.count)))
                    .font(.headline).monospacedDigit()
                Text(options.isEmpty ? shopText("This receipt has no item lines to match.")
                     : shopText("Match each pick to one receipt line. This won’t change your list or receipt."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if shop.basis.currency.rawValue != header.currencyCode {
                    Text(shopFormat("List prices in %@ · Receipt in %@", shop.basis.currency.rawValue, header.currencyCode))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
                }
            }
            ForEach(basis.picked) { picked in
                let currentID = comparisons[picked.id]
                let matched = options.first { $0.id == currentID }
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: requests.people.isEmpty ? picked.name : "#\(picked.originalOrder + 1) · " + picked.name)
                        .marketJournalTitle(.title3)
                    let names = requests.names(for: picked.id)
                    if !names.isEmpty {
                        Text(receiptSplitFormat("Requested by %@", names.formatted(.list(type: .and))))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
                    }
                    if let quantity = shop.pricedPickQuantity(picked) {
                        Text(verbatim: quantity).font(.subheadline).monospacedDigit()
                    }
                    estimate(for: picked)
                    if !options.isEmpty {
                        let choices = options.filter { $0.id == currentID || !matchedIDs.contains($0.id) }
                        if choices.isEmpty {
                            Text(shopText("All receipt items are matched. Clear a match to reuse a line."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        } else {
                            matchMenu(picked, matched: matched, options: choices, header: header)
                        }
                    }
                    if let matched {
                        if let paid = matched.paidMinor {
                            if header.currencyCode == shop.basis.currency.rawValue,
                               let original = layout.wholeLineEstimate(for: picked, in: shop) {
                                priceRow(listCostText("Before shopping"), receiptMoney(original))
                            }
                            priceRow(receiptJourneyText("Paid line total"), receiptMoney(paid, currencyCode: header.currencyCode))
                        } else {
                            Text(pantryText("Paid price unknown")).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        if !basis.unresolvedHere.isEmpty {
            Section(receiptJourneyText("Left for another decision at this stop")) {
                ForEach(basis.unresolvedHere) { line in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: line.name)
                        if let status = shop.stopOutcomeLabel(for: line) {
                            Text(verbatim: status).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
        }
        if !remaining.isEmpty {
            Section(receiptJourneyText("Other receipt lines")) {
                ForEach(remaining) { row in
                    Text(verbatim: receiptLabel(row, currency: header.currencyCode)).monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder private func estimate(for picked: ShoppingLine) -> some View {
        // Use the same evidence as the basket. A previous price can survive a change to the list.
        let price = shop.priceForCurrentPick(lineID: picked.id)
        if let shelf = price?.shelf {
            let label = shelf.unit == .count ? shelfText("Price per pack")
                : shelfFormat("Shelf price per %@", shelf.unit.comparisonLabel(for: .one))
            priceRow(label, receiptMoney(shelf.rate))
        }
        if let amount = price?.includedTotal {
            if let discount = price?.discount {
                Text(shelfFormat("Line discount · %@", receiptMoney(discount)))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            }
            priceRow(shopText("Estimated line total"), receiptMoney(amount))
        } else {
            Text(price?.total == nil ? shopText("List price unknown") : shoppingText("Excluded from subtotal"))
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
        }
    }

    private func priceRow(_ label: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: label).foregroundStyle(Theme.secondary).fixedSize()
                Spacer(minLength: 8)
                Text(verbatim: value).font(.headline).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: label).foregroundStyle(Theme.secondary)
                Text(verbatim: value).font(.headline)
            }
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func receiptLabel(_ row: ReviewedReceiptDecision, currency: String) -> String {
        let price = row.paidMinor.map { receiptMoney($0, currencyCode: currency) }
        return ["#\(row.ordinal + 1)", row.name, price].compactMap { $0 }.joined(separator: " · ")
    }

    private func matchMenu(_ picked: ShoppingLine, matched: ReviewedReceiptDecision?,
                           options: [ReviewedReceiptDecision], header: ReviewedReceiptHeader) -> some View {
        let title = receiptJourneyText("Receipt line to compare")
        let none = receiptJourneyText("No confirmed match")
        let value = matched.map { "#\($0.ordinal + 1) · " + $0.name } ?? none
        let binding = Binding<UUID?>(get: { comparisons[picked.id] }, set: { selected in
            guard authorize(), selection == header, model.permitsReceiptCopy(header),
                  let loadedState, model.snapshot?.state == loadedState else { return }
            if let selected {
                guard options.contains(where: { $0.id == selected }),
                      !comparisons.contains(where: { $0.key != picked.id && $0.value == selected }) else { return }
            }
            guard comparisons[picked.id] != selected else { return }
            if let previous = comparisons[picked.id] { split.match(previous, pick: nil) }
            if let selected { split.match(selected, pick: picked) }
            comparisons[picked.id] = selected
        })
        return journalStackedMenu(title, value: value, id: "trip.receipt.match-\(picked.id)") {
            Picker(title, selection: binding) {
                Text(none).tag(UUID?.none)
                ForEach(options) { row in
                    Text(verbatim: receiptLabel(row, currency: header.currencyCode)).tag(Optional(row.id))
                }
            }.pickerStyle(.inline)
        }.accessibilityLabel(Text(verbatim: title + ", " + picked.name))
    }

    private func loadHeaders() async {
        guard !busy, hasMore, authorize(), model.permitsReceiptSource else { return }
        busy = true; defer { busy = false }
        do {
            let page = try await model.reviewedReceiptHeaders(after: cursor)
            guard authorize(), model.permitsReceiptSource else { return }
            headers += page.filter { $0.purchaseDay != nil && model.permitsReceiptCopy($0) }
            cursor = page.last?.id; hasMore = page.count == 30; failed = false
        } catch { failed = true }
    }

    private func readLines(_ header: ReviewedReceiptHeader, state: InventoryState) async throws -> [ReviewedReceiptDecision] {
        var all: [ReviewedReceiptDecision] = []
        var page: [ReviewedReceiptDecision]
        repeat {
            try Task.checkCancellation()
            guard authorize(), model.permitsReceiptCopy(header) else { throw LedgerError.stalePreview }
            page = try await model.currentPurchaseDecisions(header, after: all.last?.id, expected: state)
            all += page
        } while page.count == 50
        return all.sorted { $0.ordinal < $1.ordinal }
    }

    private func select(_ header: ReviewedReceiptHeader) async {
        guard !busy, authorize(), model.permitsReceiptCopy(header), let state = model.snapshot?.state else { return }
        busy = true; defer { busy = false }
        do {
            guard try await model.savedReceipt(id: header.id) == header else { throw LedgerError.stalePreview }
            let all = try await readLines(header, state: state)
            guard authorize(), model.snapshot?.state == state else { return }
            lines = all; comparisons = [:]
            split = ReceiptSplit(requests: requests, rows: lines, header: header)
            loadedState = state; selection = header; failed = false
        } catch { failed = true }
    }
}
