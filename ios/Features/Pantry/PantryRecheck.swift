import CoreDomain
import Foundation

/// Each answer refers to one physical batch. A name can suggest list overlap,
/// but can neither combine batches nor select one for a stock correction.
struct PantryRecheck {
    static let maximumItems = 5

    enum Answer { case stillHere, gone, later }
    enum Reason { case conflict, checkDate, unknown, older }
    enum Shopping: Equatable { case add, onList, request, otherBatch, chooseShop, unchanged }

    struct Item: Identifiable {
        let lot: InventoryLot
        let reason: Reason
        let relevant: Bool
        let canEmpty: Bool
        let lastSeen: Date
        var id: UUID { lot.id }
    }

    struct Result: Identifiable {
        let item: Item
        let answer: Answer
        let shopping: Shopping
        var id: UUID { item.id }
        var name: String { PantryRestockReview.foodName(item.lot.name) }
    }

    struct Lists: Equatable {
        let closed: Set<UUID>
        let requests: Set<String>
        let lines: Set<String>
        let foodIDs: Set<UUID>

        init(workspace: LedgerWorkspace, closed: Set<UUID>, requests: [String] = [], shared: [String] = []) {
            self.closed = closed
            let open = workspace.shops.filter { !closed.contains($0.id) }.flatMap(\.lines)
                .filter { !$0.isTrashed && !$0.isChecked && !$0.isHandled }
            self.requests = Set(requests.map(PantryRestockReview.normalized))
            lines = Set((shared + open.map(\.name)).map(PantryRestockReview.normalized))
            foodIDs = Set(open.map(\.id))
        }
    }

    let items: [Item]
    private(set) var answers: [Answer] = []
    var current: Item? { answers.count < items.count ? items[answers.count] : nil }

    init(lots: [InventoryLot], projection: InventoryProjection, reservations: [InventoryReservation],
         lists: Lists, planned: Set<UUID>, conflicts: Set<UUID>, due: Set<UUID>,
         sightings: [PantryPresence], now: Date, calendar: Calendar = .current) {
        // A week is a housekeeping interval, never a shelf-life or food safety claim.
        let cutoff = calendar.date(byAdding: .day, value: -7, to: now) ?? .distantPast
        let seen = Dictionary(sightings.filter { $0.date <= now }.map { ($0.lotID, $0.date) }, uniquingKeysWith: max)
        let stock = Dictionary(uniqueKeysWithValues: projection.lots.map { ($0.id, $0) })
        let active = reservations.filter { $0.state != .released }
        let pins = Set(active.compactMap(\.lotID))
        let needs = planned.union(active.map(\.foodID)).union(lists.foodIDs)
        var ranked: [Item] = []
        for lot in lots {
            guard let balance = stock[lot.id], balance.revision == lot.revision,
                  lot.count.quantity?.amount != .zero, lot.confirmedAt <= now else { continue }
            let lastSeen = max(lot.confirmedAt, seen[lot.id] ?? .distantPast)
            if let sighting = seen[lot.id], sighting >= lot.confirmedAt, sighting > cutoff { continue }
            let key = PantryRestockReview.normalized(lot.name)
            let relevant = needs.contains(lot.foodID) || lot.useFirst || due.contains(lot.id)
                || lists.lines.contains(key) || lists.requests.contains(key)
            let reason: Reason
            if conflicts.contains(lot.id) && lot.count == .unknown { reason = .conflict }
            else if due.contains(lot.id) { reason = .checkDate }
            else if lot.count == .unknown || (lot.count == .someLeft && relevant) { reason = .unknown }
            else if lastSeen <= cutoff { reason = .older }
            else { continue }
            ranked.append(Item(lot: lot, reason: reason, relevant: relevant,
                               canEmpty: balance.held?.amount == .zero && !pins.contains(lot.id), lastSeen: lastSeen))
        }
        items = Array(ranked.sorted { lhs, rhs in
            if (lhs.reason == .conflict) != (rhs.reason == .conflict) { return lhs.reason == .conflict }
            if lhs.relevant != rhs.relevant { return lhs.relevant }
            if lhs.lastSeen != rhs.lastSeen { return lhs.lastSeen < rhs.lastSeen }
            return lhs.id.uuidString < rhs.id.uuidString
        }.prefix(Self.maximumItems))
    }

    mutating func answer(_ value: Answer) {
        guard let current, value != .gone || current.canEmpty else { return }
        answers.append(value)
    }

    mutating func back() { _ = answers.popLast() }

    /// Only an explicitly empty batch enters the existing all-shop, reservation-checked journal.
    var corrections: [PantryConsumptionSelection] {
        zip(items, answers).compactMap { item, answer in
            answer == .gone ? PantryConsumptionSelection(lotID: item.id, use: .empty) : nil
        }
    }

    var sightings: [UUID] {
        zip(items, answers).compactMap { item, answer in answer == .stillHere ? item.id : nil }
    }

    func review(lots: [InventoryLot], lists: Lists, hasDestination: Bool) -> [Result] {
        guard current == nil else { return [] }
        let gone = Set(corrections.map(\.lotID))
        let remaining = lots.filter { !gone.contains($0.id) && $0.count.quantity?.amount != .zero }
        let remainingIDs = Set(remaining.map(\.foodID))
        let remainingNames = Set(remaining.map { PantryRestockReview.normalized($0.name) })
        var proposed = Set<String>()
        return zip(items, answers).map { item, answer in
            let key = PantryRestockReview.normalized(item.lot.name)
            let shopping: Shopping
            if answer == .later { shopping = .unchanged }
            else if lists.foodIDs.contains(item.lot.foodID) || lists.lines.contains(key) { shopping = .onList }
            else if lists.requests.contains(key) { shopping = .request }
            else if answer != .gone { shopping = .unchanged }
            else if remainingIDs.contains(item.lot.foodID) || remainingNames.contains(key) { shopping = .otherBatch }
            else if !hasDestination { shopping = .chooseShop }
            else { shopping = proposed.insert(key).inserted ? .add : .unchanged }
            return Result(item: item, answer: answer, shopping: shopping)
        }
    }
}

extension PantryRecheck {
    /// A list edit is optional. Retain the reviewed shop identity and never overwrite
    /// a newer selection, merge with an existing product, or check off someone else's need.
    struct Addition {
        let preview: ReceiptRestockPreview
        let shop: ShoppingLedger
        let creating: Bool

        init(names: [String], shop: ShoppingLedger, creating: Bool) throws {
            let preview = try ReceiptRestockPreview.make(names: names, shop: shop)
            guard preview.draft != nil, names == preview.additions else { throw LedgerError.stalePreview }
            self.preview = preview
            self.shop = shop
            self.creating = creating
        }

        func apply(to workspace: inout LedgerWorkspace) throws {
            guard let draft = preview.draft else { throw LedgerError.stalePreview }
            if creating {
                guard workspace.shops.isEmpty else { throw LedgerError.stalePreview }
                var first = shop
                try first.commitImport(draft, decisions: preview.decisions)
                workspace.shops.append(first)
                workspace.selectedShopID = first.id
            } else {
                guard workspace.selectedShopID == shop.id,
                      let index = workspace.shops.firstIndex(where: { $0.id == shop.id && $0.revisionID == shop.revisionID })
                else { throw LedgerError.stalePreview }
                try workspace.shops[index].commitImport(draft, decisions: preview.decisions)
            }
        }
    }
}
