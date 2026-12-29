import Foundation

/// A private guess for the amount still needed when the shopper entered it.
/// Keep the source and quantity so that an edit cannot silently price a different request.
struct ListPriceEstimate: Codable, Equatable, Sendable {
    let name: String
    let sources: [UUID]
    let requested: Quantity?
    let containers: GroceryPackageCount?
    let remaining: Rational?
    let total: Money
    // Remember the pricing basis even after the first pick advances the
    // shop revision and retires the reviewed pack selection.
    let wholePacks: Bool?

    func validate(currency: Currency) throws {
        try ledgerText(name, nonempty: true, maximum: 512)
        try requested?.validate()
        guard total.currency == currency, (0...1_000_000_000).contains(total.minorUnits),
              !sources.isEmpty, sources.count <= 10_000, Set(sources).count == sources.count,
              containers == nil || requested == nil else { throw LedgerError.invalid("listEstimate") }
        let full = try requested?.amount ?? containers.map { try Rational($0.count) }
        if let full {
            guard let remaining, remaining > .zero, remaining <= full,
                  containers == nil || remaining.denominator == 1 else { throw LedgerError.invalid("listEstimateAmount") }
        } else if remaining != nil { throw LedgerError.invalid("listEstimateAmount") }
    }

    func estimate(for row: ListCost.Row, currency: Currency) -> Money? {
        guard total.currency == currency, name == row.line.name, sources == row.sources,
              requested == row.requested, containers == row.containers else { return nil }
        if remaining == row.remaining { return total }
        // Only prorate a smaller amount of the same loose grocery or counted
        // containers. Mixed pack sizes and undoing beyond the original guess need review.
        guard let remaining, let rest = row.remaining, rest > .zero, rest < remaining,
              wholePacks != true, !row.hasPackSizes,
              let cents = try? rest.divided(by: remaining).multiplied(by: Rational(total.minorUnits)).roundedNearest()
        else { return nil }
        return Money(minorUnits: cents, currency: currency)
    }
}

public struct ListCost: Sendable {
    public struct Row: Identifiable, Sendable {
        public var id: UUID { line.id }
        public let line: ShoppingLine
        public let requested: Quantity?
        public let containers: GroceryPackageCount?
        public let remaining: Rational?
        public let picked: Money?
        public fileprivate(set) var estimate: Money?
        public fileprivate(set) var usesWholePacks = false
        public let pending: Bool
        public let canWait: Bool
        fileprivate let sources: [UUID]
        fileprivate let hasPackSizes: Bool

        public var stillNeeded: Bool { !line.isChecked && remaining != .zero }
        public var needsPrice: Bool {
            pending || (line.inStorePickedAt != nil && picked == nil) || (stillNeeded && estimate == nil)
        }
    }

    public let rows: [Row]
    public let picked: Money
    public let remaining: Money
    public let subtotal: Money
    public let missing: Int
    public let deferred: Int
    public let overage: Money?
    /// Includes known fees. A positive difference cannot establish that the final bill will fit.
    public let marginBeforeUnknowns: Money?
    public let fees: Money?

    public init(shop: ShoppingLedger, layout: LedgerListLayout, covered: Set<UUID> = [], pending: Set<UUID> = []) {
        let inputs = shop.quantityInputsByLine()
        let saved = layout.layout(for: shop).priceEstimates
        let currency = shop.basis.currency
        let dinnerChanges = shop.revisions.compactMap(\.savedDinnerReceipt).flatMap(\.changes)
        let dinnerLines = Set(dinnerChanges.compactMap(\.lineID))
        let olderDinnerNames = Set(dinnerChanges.filter { $0.lineID == nil }.map { normalizedProduct($0.name) })
        var entries = [Row]()
        var later = 0
        for line in shop.purchaseReviewLines {
            let id = line.id
            if shop.isLeftForNextTrip(line) { later += 1; continue }
            if covered.contains(id), line.inStorePickedAt == nil { continue }
            let members = inputs.members[id] ?? []
            let request = try? inputs.quantity(for: line)
            let containers = GroceryPackageCount(reviewedSources: members)
            let rest: Rational?
            if let containers {
                rest = try? containers.remaining(after: line.packagePick).map { try Rational($0.count) }
            } else if let pick = line.tripPick, let request,
                      let picked = try? pick.amount.converted(to: request.unit) {
                rest = try? request.amount.subtractingClampedToZero(picked)
            } else {
                rest = request?.amount
            }
            let price = line.pickedPrice == nil ? nil : shop.priceForCurrentPick(lineID: id)?.includedTotal
            let flexible = line.inStorePickedAt == nil && line.pinnedCoupon == nil &&
                line.stapleApproval == nil && line.emptyJug == nil && id != shop.mainTripReasonID &&
                !dinnerLines.contains(id) && (olderDinnerNames.isEmpty || !olderDinnerNames.contains(normalizedProduct(line.name))) &&
                members.allSatisfy { $0.source.canSupplyExistingQuantity && $0.capture == nil }
            var row = Row(line: line, requested: request, containers: containers, remaining: rest,
                          picked: price, estimate: nil, pending: pending.contains(id), canWait: flexible,
                          sources: members.map(\.id),
                          hasPackSizes: members.contains { $0.originalPack != nil || $0.capture?.packCount != nil })
            if row.stillNeeded && !row.pending, let value = saved?[id.uuidString.lowercased()] {
                row.estimate = value.estimate(for: row, currency: currency)
                row.usesWholePacks = row.estimate != nil && value.wholePacks == true
            }
            if row.stillNeeded || line.inStorePickedAt != nil || row.pending { entries.append(row) }
        }
        rows = entries
        deferred = later
        missing = entries.filter(\.needsPrice).count
        // At most 10,000 ledger lines, each bounded at 1,000,000,000 minor units per part.
        let bought = entries.reduce(Int64(0)) { $0 + ($1.picked?.minorUnits ?? 0) }
        let expected = entries.reduce(Int64(0)) { $0 + ($1.estimate?.minorUnits ?? 0) }
        picked = Money(minorUnits: bought, currency: currency)
        remaining = Money(minorUnits: expected, currency: currency)
        subtotal = Money(minorUnits: bought + expected, currency: currency)
        fees = shop.currentStop.name == shop.basis.branch ? shop.basis.knownFees : nil
        if shop.basis.capScope == .wholeShop, let cap = shop.basis.cap,
           let difference = try? subtotal.subtracting(cap).adding(fees ?? Money(minorUnits: 0, currency: currency)),
           entries.contains(where: { $0.picked != nil || $0.estimate != nil }) || fees != nil {
            overage = difference.minorUnits > 0 ? difference : nil
            marginBeforeUnknowns = difference.minorUnits <= 0
                ? Money(minorUnits: -difference.minorUnits, currency: currency) : nil
        } else {
            overage = nil
            marginBeforeUnknowns = nil
        }
    }

    /// Only propose one of the shopper's nominated, wholly unpicked groceries.
    /// A protected need or meal source always overrides a flexible choice.
    public func suggestion(flexible: Set<UUID>) -> Row? {
        guard let overage else { return nil }
        let candidates = rows.filter { row in
            flexible.contains(row.id) && row.canWait && (row.estimate?.minorUnits ?? 0) > 0
        }
        return candidates.min { lhs, rhs in
            let a = lhs.estimate?.minorUnits ?? 0, b = rhs.estimate?.minorUnits ?? 0
            if a >= overage.minorUnits && b >= overage.minorUnits { return a < b }
            return a > b
        }
    }

    public struct PastPrice: Sendable {
        public let date: Date
        public let store: String
        public let quantity: Quantity
        public let total: Money
    }

    /// An optional prompt, never an offer or an automatic addition to the subtotal.
    public static func previousPrice(for row: Row, in workspace: LedgerWorkspace, asOf date: Date) -> PastPrice? {
        guard let shopID = workspace.selectedShopID, let current = workspace.shops.first(where: { $0.id == shopID }),
              row.stillNeeded, !row.pending, !row.hasPackSizes, let quantity = row.requested, let rest = row.remaining,
              GroceryCountMeasure(quantity: quantity, literal: quantity.originalLiteral, name: row.line.name) == .plain
        else { return nil }
        var latest: PastPrice?
        for shop in workspace.shops where shop.id != shopID && shop.basis.currency == current.basis.currency &&
            shop.shoppingStop == nil && !shop.basis.branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            for old in shop.lines where old.isChecked && !old.isHandled && !old.isTrashed &&
                old.name.caseInsensitiveCompare(row.line.name) == .orderedSame && old.pinnedCoupon == nil {
                guard let when = old.inStorePickedAt, when <= date, when > (latest?.date ?? .distantPast),
                      let price = shop.priceForCurrentPick(lineID: old.id), price.discount == nil, !price.membership,
                      let total = price.includedTotal, total.minorUnits > 0,
                      let amount = try? shop.pickedQuantity(forLineID: old.id),
                      amount.unit.dimension == quantity.unit.dimension, (try? amount.converted(to: quantity.unit)) == rest,
                      let need = try? shop.quantity(forLineID: old.id),
                      GroceryCountMeasure(quantity: need, literal: need.originalLiteral, name: old.name) == .plain,
                      shop.contributions(forLineID: old.id).allSatisfy({ $0.originalPack == nil && $0.capture?.packCount == nil })
                else { continue }
                if let shelf = price.shelf {
                    guard let measured = shelf.measured, measured.unit.dimension == amount.unit.dimension,
                          (try? measured.converted(to: amount.unit)) == amount.amount else { continue }
                }
                latest = PastPrice(date: when, store: shop.basis.branch, quantity: amount, total: total)
            }
        }
        return latest
    }
}

extension LedgerWorkspace {
    public mutating func setListEstimate(_ total: Money?, lineID: UUID, shopID: UUID, expectedRevision: UUID,
                                         wholePacks: Bool = false) throws {
        guard selectedShopID == shopID, let shop = shops.first(where: { $0.id == shopID }),
              shop.revisionID == expectedRevision,
              let row = ListCost(shop: shop, layout: listLayout).rows.first(where: { $0.id == lineID }),
              row.stillNeeded else { throw LedgerError.stalePreview }
        var layout = listLayout.layout(for: shop)
        var estimates = layout.priceEstimates ?? [:]
        let key = lineID.uuidString.lowercased()
        if let total {
            let estimate = ListPriceEstimate(name: row.line.name, sources: row.sources, requested: row.requested,
                containers: row.containers, remaining: row.remaining, total: total, wholePacks: wholePacks ? true : nil)
            try estimate.validate(currency: shop.basis.currency)
            estimates[key] = estimate
        } else { estimates[key] = nil }
        layout.priceEstimates = estimates.isEmpty ? nil : estimates
        listLayout.shopLayouts[shopID.uuidString.lowercased()] = layout == ShopListLayout() ? nil : layout
    }
}

extension ShopListLayout {
    public func hasListEstimate(for lineID: UUID) -> Bool {
        priceEstimates?[lineID.uuidString.lowercased()] != nil
    }

    /// Compare only the original whole-line guess. A price typed after a
    /// partial pick describes just the remainder and cannot be compared here.
    public func wholeLineEstimate(for line: ShoppingLine, in shop: ShoppingLedger) -> Money? {
        guard line.isChecked, !line.isHandled, !line.isTrashed,
              let value = priceEstimates?[line.id.uuidString.lowercased()],
              value.total.currency == shop.basis.currency, value.name == line.name,
              shop.lines.contains(line) else { return nil }
        let members = shop.contributions(forLineID: line.id)
        guard value.sources == members.map(\.id), value.requested == (try? shop.quantity(forLineID: line.id)),
              value.containers == GroceryPackageCount(reviewedSources: members) else { return nil }
        if let need = value.requested {
            guard value.remaining == need.amount, let picked = try? shop.pickedQuantity(forLineID: line.id),
                  (try? picked.converted(to: need.unit)) == need.amount else { return nil }
        } else if let containers = value.containers {
            guard value.remaining == (try? Rational(containers.count)),
                  line.packagePick == nil || line.packagePick?.packages == containers else { return nil }
        } else if line.tripPick != nil || line.packagePick != nil { return nil }
        return value.total
    }
}
