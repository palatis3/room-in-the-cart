import CoreDomain
import CryptoKit
import Foundation
import LocalStore

/// A target refers to one reviewed *purchase* basis. Neither usable portions nor
/// formatted package labels determine a match. Never persist the source wording.
struct PantryPriceBasis: Hashable, Codable, Sendable {
    let food: UUID?
    let name: String
    let variant: String?
    let count: Int64
    let amount: Rational
    let unit: UnitOfMeasure
    let currency: String
    let eligibility: String?
    let tax: PrivatePriceEvidence.TaxTreatment?
    let mode: FulfillmentMode?

    init?(_ row: PrivatePriceEvidence) {
        guard (try? row.validateForRecording()) != nil, row.amountMinor != nil,
              let pack = row.pack, row.foodID != nil || row.variant != nil else { return nil }
        if case .paidReceipt(let source) = row.source {
            guard source.purchaseDay != nil, source.documentLine?.stage != .order else { return nil }
        }
        if let image = row.shelfImage {
            guard image.basis == .bundle, !image.printed.uncertain || image.printed.reviewedReading != nil else { return nil }
        }
        food = row.foodID
        name = row.name
        variant = row.variant
        count = pack.count
        amount = pack.perPackage.amount
        unit = pack.perPackage.unit
        currency = row.currencyCode
        eligibility = row.eligibility
        tax = row.taxTreatment
        mode = row.mode
    }

    func identifier() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(self)))
    }
}

struct PantryPriceInsights: Sendable {
    typealias Price = PrivatePriceEvidence

    struct Observation: Identifiable, Sendable {
        let row: Price
        let basis: PantryPriceBasis
        let day: String
        let net: Int64
        let credits: [Price]
        var id: UUID { row.id }
    }

    struct Change: Identifiable, Sendable {
        let first: Observation
        let last: Observation
        var id: UUID { last.id }
        var difference: Int64 { last.net - first.net }
    }

    let start: Date
    let through: Date
    let today: String
    let changes: [Change]
    let discards: [PantryDiscardRow]
    let observations: [Observation]
    let byID: [UUID: Observation]

    init(prices: [Price], discards: [PantryDiscardRow], now: Date, calendar: Calendar = .current) throws {
        let zone = calendar.timeZone.identifier
        let today = try MealDay(date: now, timeZoneIdentifier: zone).iso8601
        guard let start = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) else {
            throw PantryDigestFailure.invalid
        }
        let firstDay = try MealDay(date: start, timeZoneIdentifier: zone).iso8601
        self.start = start
        self.through = now
        self.today = today
        self.discards = discards.filter { (start...now).contains($0.date) }

        // A corrected revision displaces the original, even if the correction
        // has no amount or is outside the period. Reject ambiguous duplicates.
        var latest = [UUID: Price]()
        for row in prices {
            if let other = latest[row.id] {
                if other.revision == row.revision, other != row { throw PantryDigestFailure.invalid }
                if other.revision >= row.revision { continue }
            }
            latest[row.id] = row
        }
        var credits = [UUID: [Price]]()
        for row in latest.values where row.date <= now {
            if case let .adjustment(id, revision, kind) = row.source,
               let target = latest[id], target.revision == revision, kind != .unallocatedCredit {
                try row.validateAdjustmentTarget(target)
                credits[id, default: []].append(row)
            }
        }
        var observed = [Observation]()
        for row in latest.values where row.date <= now {
            try Task.checkCancellation()
            guard let basis = PantryPriceBasis(row) else { continue }
            let day: String
            if case .paidReceipt(let source) = row.source, let purchase = source.purchaseDay {
                day = purchase.iso8601
            } else {
                day = try MealDay(date: row.date, timeZoneIdentifier: zone).iso8601
            }
            guard day <= today else { continue }
            let applied = (credits[row.id] ?? []).sorted { $0.id.uuidString < $1.id.uuidString }
            guard let net = try row.netAmount(adjustments: applied),
                  try row.unitPrice(in: basis.unit, adjustments: applied) != nil else { continue }
            observed.append(.init(row: row, basis: basis, day: day, net: net, credits: applied))
        }
        observed.sort { ($0.day, $0.row.date, $0.id.uuidString) > ($1.day, $1.row.date, $1.id.uuidString) }
        observations = observed
        byID = Dictionary(uniqueKeysWithValues: observed.map { ($0.id, $0) })
        let paid = observed.filter { $0.row.isPaidPrice && $0.day >= firstDay }
        let groups = Dictionary(grouping: paid, by: \.basis)
        changes = try groups.values.compactMap { group -> Change? in
            guard let last = group.first, let first = group.last, last.day > first.day,
                  !group.contains(where: { ($0.day == first.day && $0.net != first.net) ||
                                            ($0.day == last.day && $0.net != last.net) }),
                  try first.row.comparablePaidPrice(to: last.row, in: last.basis.unit) else { return nil }
            if case .paidReceipt(let a) = first.row.source, case .paidReceipt(let b) = last.row.source,
               a.receiptID == b.receiptID { return nil }
            return Change(first: first, last: last)
        }.sorted { ($0.last.day, $0.id.uuidString) > ($1.last.day, $1.id.uuidString) }
    }

    func source(for target: PantryPriceTarget) -> Observation? {
        guard let source = byID[target.sourceID], source.row.revision == target.sourceRevision,
              target.currencyCode.map({ $0 == source.basis.currency }) ?? true,
              (try? source.basis.identifier()) == target.id else { return nil }
        return source
    }

    /// An exact current record can identify a paused target for review only.
    /// It cannot silently replace the version the shopper originally chose.
    @concurrent func pausedIdentities(for targets: [PantryPriceTarget]) async throws -> [Data: Observation] {
        var unresolved = Set(targets.filter { source(for: $0) == nil }.map(\.id))
        var identities = [Data: Observation]()
        for observation in observations {
            if unresolved.isEmpty { break }
            try Task.checkCancellation()
            let key = try observation.basis.identifier()
            if unresolved.remove(key) != nil { identities[key] = observation }
        }
        return identities
    }

    /// Present a single dated hit per target, using today's last record for
    /// each store, branch and kind. A later higher quote replaces an old low.
    func matches(for targets: [PantryPriceTarget]) -> [Data: Observation] {
        var byBasis = [PantryPriceBasis: PantryPriceTarget]()
        for target in targets {
            if let source = source(for: target) { byBasis[source.basis] = target }
        }
        struct Seller: Hashable {
            let target: Data
            let store: String
            let branch: String?
            let paid: Bool
            let shelf: Bool
        }
        var latest = [Seller: Observation]()
        for item in observations where item.day == today {
            guard let target = byBasis[item.basis] else { continue }
            let row = item.row
            let key = Seller(target: target.id, store: row.store, branch: row.branch, paid: row.isPaidPrice, shelf: row.source == .shelf)
            if let current = latest[key] {
                // Identical timestamps cannot establish order. Require both
                // amounts to qualify instead of choosing the lower by UUID.
                guard current.row.date == row.date, item.net > current.net else { continue }
            }
            latest[key] = item
        }
        var hits = [Data: Observation]()
        for (key, item) in latest {
            guard let target = byBasis[item.basis], item.net <= target.minor else { continue }
            if let existing = hits[key.target], (existing.row.date, existing.id.uuidString) > (item.row.date, item.id.uuidString) {
                continue
            }
            hits[key.target] = item
        }
        return hits
    }
}

extension PantryModel {
    /// Walk both independent cursors. An interrupted read never becomes a partial report.
    func priceInsights(expected: InventoryState, includeDiscards: Bool, authorized: @MainActor () -> Bool) async throws -> PantryPriceInsights {
        guard authorized(), canEdit, let snapshot, snapshot.state == expected else { throw PantryReceiptError.stale }
        let limits = PantryRepository.ReadLimits.standard
        var rows = [PrivatePriceEvidence]()
        var bytes = 0
        var page: PantryPricePage?
        repeat {
            try Task.checkCancellation()
            guard authorized() else { throw PantryReceiptError.stale }
            let next = try await priceHistory(after: page)
            guard authorized(), next.state == expected else { throw PantryReceiptError.stale }
            for row in next.standalone + next.receipts {
                bytes += try PantryAcquisitionCodec.data(row).count
                guard bytes <= limits.payloadBytes, rows.count < limits.observations else { throw InventoryError.capacity }
                rows.append(row)
            }
            page = next
        } while page?.hasMore == true
        let discards = includeDiscards
            ? try await shoppingDiscards(foodIDs: Set(snapshot.lots.map(\.foodID)), in: snapshot) : []
        guard authorized(), canEdit else { throw PantryReceiptError.stale }
        let result = try await Self.summarizePrices(rows, discards: discards)
        try Task.checkCancellation()
        guard authorized(), canEdit, self.snapshot?.state == expected else { throw PantryReceiptError.stale }
        return result
    }

    @concurrent private static func summarizePrices(_ rows: [PrivatePriceEvidence],
                                                   discards: [PantryDiscardRow]) async throws -> PantryPriceInsights {
        try PantryPriceInsights(prices: rows, discards: discards, now: Date())
    }
}
