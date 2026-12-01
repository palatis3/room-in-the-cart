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
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.scenePhase) private var scene
    @State private var session: Session?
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
            if adult != nil, pickup.pantryReadIsCurrent, shop.lines.contains(where: { !$0.isTrashed && !$0.isHandled && $0.inStorePickedAt != nil }) {
                Button {
                    guard let adult, let ledgerID = ledger.sourceWorkspaceID, let pantryID = pickup.sourceWorkspaceID,
                          let pantry = pickup.makePantryModel() else { failed = true; return }
                    failed = false
                    session = Session(adult: adult, accessGeneration: access.generation, householdGeneration: household.generation,
                        ledgerID: ledgerID, pantryID: pantryID, basis: .init(shop: shop), pantry: pantry)
                } label: { Label(receiptJourneyText("Compare a saved receipt with this list"), systemImage: "receipt") }
                .accessibilityIdentifier("trip.receipt.compare")
                if failed { Text(putawayText("This receipt is unavailable.")) }
            }
        }
        .sheet(item: $session) { value in
            NavigationStack {
                if valid(value) {
                    WalkInReceiptReview(model: value.pantry, basis: value.basis, title: shop.title, authorize: { valid(value) })
                } else { Text(receiptJourneyText("The stop or access changed. Return to the list to start again.")) }
            }
        }
        .onChange(of: scene) { _, phase in if phase != .active { session = nil } }
        .onChange(of: adult) { _, _ in session = nil; failed = false }
    }
}

private struct WalkInReceiptReview: View {
    @ObservedObject var model: PantryModel
    let basis: WalkInReceiptBasis
    let title: String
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

    var body: some View {
        List {
            if authorize() {
                Section {
                    Text(verbatim: basis.stop.name.isEmpty ? title : title + " · " + basis.stop.name).font(.headline)
                    Text(receiptJourneyText("This is a private comparison. Your list can include items picked at earlier stops. Closing clears the comparison."))
                }
                if let header = selection, model.permitsReceiptCopy(header), let loadedState, model.snapshot?.state == loadedState {
                    Section {
                        ReviewedReceiptHeading(header: header)
                        Button(receiptJourneyText("Choose a different receipt")) { selection = nil; comparisons = [:]; lines = []; failed = false }
                    }
                    Section(receiptJourneyText("Picked on your list")) {
                        ForEach(basis.picked) { picked in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: picked.name).font(.headline)
                                if let quantity = picked.tripPick?.amount { Text(verbatim: pantryQuantity(quantity)) }
                                if let shelf = picked.pickedPrice?.shelf {
                                    let label = shelf.unit == .count ? shelfText("Price per pack")
                                        : shelfFormat("Shelf price per %@", shelf.unit.comparisonLabel(for: .one))
                                    LabeledContent(label, value: receiptMoney(shelf.rate))
                                }
                                if let amount = picked.pickedPrice?.includedTotal {
                                    LabeledContent(receiptJourneyText("Picked price on your list"), value: receiptMoney(amount))
                                }
                                Picker(receiptJourneyText("Receipt line to compare"), selection: Binding<UUID?>(
                                    get: { comparisons[picked.id] }, set: { comparisons[picked.id] = $0 })) {
                                    Text(receiptJourneyText("No confirmed match")).tag(UUID?.none)
                                    ForEach(lines.filter { line in
                                        line.selectableItemName != nil && (comparisons[picked.id] == line.id || !comparisons.values.contains(line.id))
                                    }) { line in
                                        Text(verbatim: "#\(line.ordinal + 1) · " + line.name).tag(Optional(line.id))
                                    }
                                }
                                if let id = comparisons[picked.id], let row = lines.first(where: { $0.id == id }) {
                                    if let cents = row.paidMinor {
                                        LabeledContent(receiptJourneyText("Paid line total"), value: receiptMoney(cents, currencyCode: header.currencyCode))
                                    } else { Text(pantryText("Paid price unknown")) }
                                }
                            }
                        }
                    }
                    if !basis.unresolvedHere.isEmpty {
                        Section(receiptJourneyText("Left for another decision at this stop")) {
                            ForEach(basis.unresolvedHere) { line in Text(verbatim: line.name) }
                        }
                    }
                    let unmatched = lines.filter { !comparisons.values.contains($0.id) }
                    if !unmatched.isEmpty {
                        Section(receiptJourneyText("Other receipt lines")) {
                            ForEach(unmatched) { line in Text(verbatim: line.name) }
                        }
                    }
                } else if selection != nil {
                    Text(receiptJourneyText("The receipt changed. Open it again from your list."))
                } else {
                    Section(receiptJourneyText("Choose a dated receipt")) {
                        ForEach(headers.filter { model.permitsReceiptCopy($0) }) { header in
                            Button { Task { await select(header) } } label: { ReviewedReceiptHeading(header: header) }.disabled(busy)
                        }
                        if !hasMore && headers.isEmpty { Text(receiptJourneyText("No dated receipts yet. Save a receipt in Pantry, then return here.")) }
                        if hasMore { Button(receiptJourneyText("Load more receipts")) { Task { await loadHeaders() } }.disabled(busy) }
                    }
                }
                if busy { ProgressView(pantryText("Working…")) }
                if failed { Text(putawayText("Could not load receipt decisions.")) }
            }
        }
        .workingSurface().privacySensitive().navigationTitle(receiptJourneyText("Compare this shop"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Done")) { dismiss() } } }
        .task {
            await model.loadForReceiptComparison()
            if model.permitsReceiptSource { await loadHeaders() } else if authorize() { failed = true }
        }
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

    private func select(_ header: ReviewedReceiptHeader) async {
        guard !busy, authorize(), model.permitsReceiptCopy(header), let state = model.snapshot?.state else { return }
        busy = true; defer { busy = false }
        do {
            guard try await model.savedReceipt(id: header.id) == header else { throw LedgerError.stalePreview }
            var all: [ReviewedReceiptDecision] = []
            var page: [ReviewedReceiptDecision]
            repeat {
                try Task.checkCancellation()
                guard authorize(), model.permitsReceiptCopy(header) else { return }
                page = try await model.currentPurchaseDecisions(header, after: all.last?.id, expected: state)
                all += page
            } while page.count == 50
            guard authorize(), model.snapshot?.state == state else { return }
            lines = all.sorted { $0.ordinal < $1.ordinal }; comparisons = [:]
            loadedState = state; selection = header; failed = false
        } catch { failed = true }
    }
}
