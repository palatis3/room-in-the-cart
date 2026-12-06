import CoreDomain
import Foundation
import CryptoKit

/// Only checked batches enter the count. Found food can inherit the selected
/// place, never the shopper's optional title for the count.
struct PantryShelfCountOptions {
    let filter: PantryShelfFilter
    let available: [InventoryLot]
    let candidates: [InventoryLot]

    init(filter: PantryShelfFilter, lots: [InventoryLot], origin: UUID) {
        self.filter = filter
        available = lots.filter { $0.source.originID == origin && $0.count.quantity?.amount != .zero }
        candidates = available.filter(filter.includes)
    }

    var placeUnavailable: Bool {
        if case .place = filter { return candidates.isEmpty }
        return filter == .all
    }

    func start(name: String, selected: Set<UUID>) throws -> PantryShelfCount {
        let location: InventoryLocation
        let exactPlace: PantryPlace?
        switch filter {
        case .all: throw PantryDigestFailure.invalid
        case .storage(let type):
            location = type
            exactPlace = nil
        case .place(let place):
            guard !candidates.isEmpty else { throw PantryDigestFailure.changed }
            location = place.location
            exactPlace = place
        }
        let batches = candidates.filter { selected.contains($0.id) }.map {
            PantryShelfCount.Batch(id: $0.id, revision: $0.revision)
        }
        guard selected.count == batches.count else { throw PantryDigestFailure.changed }
        let count = PantryShelfCount(id: UUID(), name: name, location: location, batches: batches, exactPlace: exactPlace)
        try count.validate()
        return count
    }
}

struct PantryShelfCount: Codable, Equatable {
    enum Answer: String, Codable { case present, skipped, recounted }
    struct Batch: Codable, Equatable, Identifiable {
        let id: UUID
        var revision: Int64
        var answer: Answer?
    }
    let id: UUID
    let name: String
    let location: InventoryLocation
    var batches: [Batch]
    // Missing in older private counts and when counting an entire storage type.
    // An exact cupboard without a label is narrower than all room-temperature food.
    var exactPlace: PantryPlace? = nil

    static let capacity = 128
    var isFull: Bool { batches.count >= Self.capacity }
    var defaultPlace: PantryPlace { exactPlace ?? PantryPlace(location: location) }

    func includes(_ lot: InventoryLot) -> Bool {
        location == lot.location && exactPlace?.matches(lot) != false
    }

    func validate() throws {
        guard name.utf8.count <= 128, batches.count <= Self.capacity,
              Set(batches.map(\.id)).count == batches.count,
              batches.allSatisfy({ $0.revision > 0 }),
              defaultPlace.location == location else { throw PantryDigestFailure.invalid }
        try exactPlace?.namedPlace?.validate()
    }

    @MainActor func isActive(in store: PantryDigestStore, access: PantryDigestAccess?, workspace: UUID?) -> Bool {
        guard let access, access.authorized(), access.scope.origin == workspace,
              let doc = try? store.document(access.scope) else { return false }
        return doc.shelf == self
    }

    /// A committed physical edit stays saved if another window finishes this count.
    /// Only the session and batch that opened the editor may receive its progress.
    mutating func markSaved(_ lot: InventoryLot, from original: Self, adding: Bool) -> Bool {
        guard id == original.id, location == original.location, exactPlace == original.exactPlace,
              includes(lot) else { return false }
        let row = Batch(id: lot.id, revision: lot.revision, answer: .recounted)
        if let index = batches.firstIndex(where: { $0.id == lot.id }) {
            guard original.batches.first(where: { $0.id == lot.id }) == batches[index] else { return false }
            batches[index] = row
        } else {
            guard adding, !isFull, !original.batches.contains(where: { $0.id == lot.id }) else { return false }
            batches.append(row)
        }
        return true
    }

    enum ScanProgress: Equatable {
        case noneNeeded, alreadyMarked, changed, update(PantryShelfCount)
    }

    /// Compare the protected original shelf with its current record before
    /// applying progress. A replay after a successful write needs no mutation.
    func scanProgress(for created: [InventoryLot], current: Self?) -> ScanProgress {
        let eligible = created.filter(includes)
        guard !eligible.isEmpty else { return .noneNeeded }
        guard let current, current.id == id, current.location == location, current.exactPlace == exactPlace,
              eligible.allSatisfy({ lot in !batches.contains { $0.id == lot.id } }) else { return .changed }
        if eligible.allSatisfy({ current.answer(for: $0) == .recounted }) { return .alreadyMarked }
        guard current == self else { return .changed }
        var next = self
        for lot in eligible {
            guard next.markSaved(lot, from: self, adding: true) else { return .changed }
        }
        return .update(next)
    }

    func answer(for lot: InventoryLot) -> Answer? {
        guard includes(lot) else { return nil }
        return batches.first { $0.id == lot.id && $0.revision == lot.revision }?.answer
    }
}

struct PantryPresence: Codable, Equatable {
    let lotID: UUID
    let date: Date
}

struct PantryStapleMinimum: Codable, Equatable, Identifiable {
    var id: UUID { foodID }
    let foodID: UUID
    let anchorLotID: UUID
    let target: Quantity
    let afterHolds: Bool

    func productLink(in scope: PantryDigestScope) -> UUID {
        let identity = "pantry-minimum/v1/" + scope.origin.uuidString + "/" + scope.owner + "/" + foodID.uuidString
        var bytes = Array(SHA256.hash(data: Data(identity.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func shortfall(lots: [InventoryLot], projection: InventoryProjection, linkedLineIDs: Set<UUID> = []) throws -> Quantity? {
        var total = Rational.zero
        let product = lots.filter { $0.foodID == foodID || linkedLineIDs.contains($0.foodID) }
        guard !product.isEmpty else { return nil }
        let availability = Dictionary(uniqueKeysWithValues: projection.lots.map { ($0.id, $0) })
        for lot in product {
            let evidence = afterHolds ? availability[lot.id]?.free : lot.count.quantity
            guard let evidence, let amount = try evidence.converted(to: target.unit) else { return nil }
            total = try total.adding(amount)
        }
        let missing = total < target.amount ? try target.amount.subtracting(total) : .zero
        return Quantity(amount: missing, unit: target.unit, originalLiteral: missing.description)
    }

    func proposal(shortfall: Quantity?, incoming: Quantity?) -> Quantity? {
        guard let shortfall, let incoming, shortfall.unit == target.unit, incoming.unit == target.unit else { return nil }
        guard let amount = try? shortfall.amount.subtractingClampedToZero(incoming.amount) else { return nil }
        return Quantity(amount: amount, unit: target.unit, originalLiteral: amount.description)
    }

    /// Only identified order lines with no recorded delivery are confirmed incoming here.
    /// A partial or substituted delivery needs a human review before another purchase.
    func incoming(_ journeys: [PickupJourney], linkedLineIDs: Set<UUID> = []) throws -> Quantity? {
        var total = Rational.zero
        let identities = linkedLineIDs.union([foodID])
        for journey in journeys where journey.closedAt == nil {
            guard let pickup = journey.pickup else { continue }
            for line in pickup.orderLines where identities.contains(line.id) {
                let receipts = pickup.receipts.filter { $0.key.orderLineID == line.id }
                guard let ordered = try line.ordered.converted(to: target.unit) else { return nil }
                if receipts.isEmpty { total = try total.adding(ordered); continue }
                var delivered = Rational.zero
                for receipt in receipts {
                    guard receipt.disposition != .wrongItem,
                          let amount = try receipt.received.converted(to: target.unit) else { return nil }
                    delivered = try delivered.adding(amount)
                }
                if delivered < ordered { return nil }
            }
        }
        return Quantity(amount: total, unit: target.unit, originalLiteral: total.description)
    }
}

/// Each placed checkout retains the exact private shopping ledger that produced its order.
/// Resolve reviewed contributions to their committed line, including merged rows.
struct PantryPlacedProductLinks {
    private(set) var byProduct: [UUID: Set<UUID>] = [:]
    private(set) var uncertain = Set<UUID>()

    init(journeys: [PickupJourney]) {
        var links: [UUID: Set<UUID>] = [:]
        for journey in journeys {
            guard let pickup = journey.pickup, let shop = journey.mealSource?.shop, shop.id == journey.id else { continue }
            let lines = Dictionary(uniqueKeysWithValues: pickup.orderLines.map { ($0.id, $0) })
            let contributions = Dictionary(uniqueKeysWithValues: shop.contributions.map { ($0.id, $0) })
            for batch in shop.importBatches where batch.undoneAt == nil {
                for row in batch.preview.lines {
                    guard let link = row.pantryProductLink, let contribution = contributions[row.id],
                          contribution.removedAt == nil, contribution.source == .imported(batchID: batch.id),
                          let line = lines[contribution.lineID] else { continue }
                    // A renamed or substituted order line needs new identity confirmation.
                    guard row.originalText == row.name, row.name == contribution.productName, line.name == row.name else {
                        uncertain.insert(link); continue
                    }
                    links[line.id, default: []].insert(link)
                }
            }
        }
        for (line, candidates) in links {
            guard candidates.count == 1, let link = candidates.first else { uncertain.formUnion(candidates); continue }
            byProduct[link, default: []].insert(line)
        }
    }
}

/// Calendar dates stay in the zone where the shopper scheduled the check.
struct PantryStandingCheck: Codable, Equatable, Identifiable {
    enum Answer: String, Codable { case have, skipped, shopping }
    struct Destination: Codable, Equatable {
        let workspace: UUID
        let shop: UUID
        let createFirst: Bool
    }

    let id: UUID
    let name: String
    let weeks: Int
    var next: MealDay
    var lastAnswer: Answer?
    var adding: Destination?

    init(name: String, weeks: Int, first: MealDay) throws {
        id = UUID()
        self.name = PantryRestockReview.foodName(name)
        self.weeks = weeks
        next = first
        try validate()
    }

    func validate() throws {
        guard !name.isEmpty, name.utf8.count <= 160, !name.contains("\0"), (1...12).contains(weeks)
        else { throw PantryDigestFailure.invalid }
        try next.validate()
    }

    var occurrence: UUID { ReceiptAcquisition.identity(["standing-check", id.uuidString, next.iso8601]) }

    func due(at now: Date) -> Bool {
        guard let today = try? MealDay(date: now, timeZoneIdentifier: next.timeZoneIdentifier) else { return false }
        return today.iso8601 >= next.iso8601
    }

    func answering(_ answer: Answer, at now: Date) throws -> Self {
        guard due(at: now), let start = next.date, let zone = TimeZone(identifier: next.timeZoneIdentifier),
              let today = try MealDay(date: now, timeZoneIdentifier: next.timeZoneIdentifier).date else {
            throw PantryDigestFailure.changed
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let elapsed = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        let interval = 7 * weeks
        guard let future = calendar.date(byAdding: .day, value: (elapsed / interval + 1) * interval, to: start) else {
            throw PantryDigestFailure.invalid
        }
        var resolved = self
        resolved.next = try MealDay(date: future, timeZoneIdentifier: zone.identifier)
        resolved.lastAnswer = answer
        resolved.adding = nil
        return resolved
    }
    func shoppingPreview(for shop: ShoppingLedger) throws -> StagedListImport {
        try PantryRestockReview.stage(food: name, text: name, source: .typed, id: occurrence, shop: shop)
    }

    func addToTrip(_ shop: inout ShoppingLedger) throws {
        guard !shop.importBatches.contains(where: { $0.id == occurrence }) else { return }
        let existing = PantryRestockReview.destination(food: name, workspace: .init(shops: [shop], selectedShopID: shop.id),
                                                       closed: [], requestNames: [])
        let decision: ImportResolution = existing == .onList ? .skip : .addNew
        let preview = try shoppingPreview(for: shop)
        try shop.commitImport(preview, decisions: Dictionary(uniqueKeysWithValues: preview.lines.map { ($0.id, decision) }))
    }

}
