import CoreDomain
import Foundation
import LocalStore

/// One reviewed pack and an earlier, separately paid purchase. A receipt line can
/// span several packs, so matching the product name alone never authorizes a rate.
struct PackCostChange {
    typealias Price = PrivatePriceEvidence
    struct Pack: Equatable, Identifiable {
        let record: Price
        let usable: Quantity
        let amount: Int64
        var id: UUID { record.id }

        init?(_ record: Price) {
            guard (try? record.validateForRecording()) != nil, let amount = record.amountMinor,
                  let pack = record.pack, pack.count == 1, record.eligibility == nil else { return nil }
            switch record.source {
            case .paidReceipt(let source):
                guard source.documentLine?.stage != .order, record.confirmedUsable != nil else { return nil }
            case .paidManual, .shelf, .currentQuote: break
            case .adjustment: return nil
            }
            if let image = record.shelfImage {
                guard image.basis == .bundle, !image.printed.uncertain || image.printed.reviewedReading != nil,
                      !Self.hasPromotion(image.printed.effectiveWording) else { return nil }
            }
            let usable = record.confirmedUsable ?? pack.perPackage
            guard usable.amount > .zero, !Self.hasPromotion(record.sourceText) else { return nil }
            self.record = record
            self.usable = usable
            self.amount = amount
        }

        private static func hasPromotion(_ wording: String) -> Bool {
            let proposal = ReviewedShelfImage.propose(wording)
            // Strip only familiar descriptors. A second “free” on the same
            // label can still describe a deal, such as “cage-free eggs, get one free”.
            let offerText = wording.replacingOccurrences(
                of: #"(?i)\b(?:(?:gluten|sugar|cage|grain|wheat|soy|dairy|lactose|egg|nut|peanut|allergen|fat|sodium|salt|cholesterol|caffeine|hormone|antibiotic|preservative|additive|gmo)[\s‐‑-]+free|free[\s‐‑-]+range)\b"#,
                with: " ", options: .regularExpression)
            return proposal.conditions != nil || (proposal.packages ?? 1) != 1 ||
                CouponReceiptEvidence.isDiscountLine(wording) ||
                offerText.range(of: #"(?i)\b(sale|savings?|save|bogo|free|discount|off|promo|special|ahorra|ahorro|oferta|gratis|descuento|promoci[oó]n|especial)\b|\d+\s*(for|por|x)\s*[$€£]?\d+"#, options: .regularExpression) != nil
        }

        /// A displayed unit rate cannot establish the usable size or sticker cost of a whole pack.
        static func shelf(_ line: PriceImageLine, offer: ShelfPriceOffer, comparePrinted: Bool,
                          store: String, date: Date) -> Self? {
            guard comparePrinted else { return nil }
            let proposal = ReviewedShelfImage.propose(line.effectiveWording)
            guard proposal.priceBasis == .bundle, proposal.amountMinor == offer.amountMinor,
                  proposal.packageSize == offer.pack?.perPackage,
                  proposal.currencyCode == offer.currency || proposal.currencyUnspecified,
                  !ShelfPriceOffer.normalized(store).isEmpty, !ShelfPriceOffer.normalized(offer.product).isEmpty,
                  ShelfPriceOffer.normalized(offer.eligibility).isEmpty else { return nil }
            return Self(.init(id: line.shelfID, source: .shelf, name: offer.product,
                variant: ShelfPriceOffer.normalized(offer.variant).isEmpty ? nil : offer.variant,
                store: store, date: date, currencyCode: offer.currency, amountMinor: offer.amountMinor,
                pack: offer.pack, sourceText: line.effectiveWording, shelfImage: .init(printed: line, basis: .bundle),
                taxTreatment: offer.tax))
        }

        private func matches(_ row: Price) -> Bool {
            guard row.id != id, row.currencyCode == record.currencyCode,
                  ShelfPriceOffer.normalized(row.name) == ShelfPriceOffer.normalized(record.name),
                  row.pack?.perPackage.unit.dimension == usable.unit.dimension else { return false }
            if let a = record.variant, let b = row.variant,
               ShelfPriceOffer.normalized(a) != ShelfPriceOffer.normalized(b) { return false }
            if let a = record.taxTreatment, let b = row.taxTreatment, a != b { return false }
            return true
        }

        func candidates(in history: [Price]) -> [Self] {
            history.compactMap { row -> Self? in
                guard row.isPaidPrice, row.date < record.date, matches(row) else { return nil }
                if case .paidReceipt(let current) = record.source, case .paidReceipt(let earlier) = row.source,
                   current.receiptID == earlier.receiptID { return nil }
                return Self(row)
            }.sorted { ($0.record.date, $0.id.uuidString) > ($1.record.date, $1.id.uuidString) }
        }

        /// The user still checks the suggested quote. Never turn an old purchase into a live offer.
        func alternative(in history: [Price], matching earlier: Self, now: Date, calendar: Calendar = .current) -> Self? {
            history.lazy.filter { row in
                (row.source == .shelf || row.source == .currentQuote) && row.date <= now &&
                calendar.isDate(row.date, inSameDayAs: now) && matches(row) && earlier.matches(row) &&
                ShelfPriceOffer.normalized(row.store) == ShelfPriceOffer.normalized(record.store) &&
                ShelfPriceOffer.normalized(row.branch) == ShelfPriceOffer.normalized(record.branch) &&
                row.mode == record.mode
            }.compactMap { row -> Self? in
                guard let pack = Self(row), let amount = try? pack.usable.converted(to: usable.unit),
                      amount != usable.amount else { return nil }
                return pack
            }.max { ($0.record.date, $0.id.uuidString) < ($1.record.date, $1.id.uuidString) }
        }

        @MainActor func history(in model: PantryModel, expected: InventoryState,
                                authorized: @MainActor () -> Bool) async throws -> (purchases: [Self], offers: [Price]) {
            let history = try await model.packPrices(named: record.name, includeOffers: true, authorized: authorized)
            try Task.checkCancellation()
            guard authorized(), history.state == expected else { throw PantryReceiptError.stale }
            return (candidates(in: history.prices), history.prices.filter { !$0.isPaidPrice })
        }
    }

    let incoming, earlier: Pack
    let currentNet, earlierNet: Int64
    /// Minor units per one usable unit of the incoming pack.
    let currentRate, earlierRate: Rational
    var higher: Bool { currentRate > earlierRate }
    var flatPriceIncrease: Bool {
        higher && currentNet == incoming.amount && earlierNet == earlier.amount && currentNet == earlierNet
    }

    init?(incoming: Pack, earlier: Pack, confirmed: Bool, credits: [Price]) throws {
        guard confirmed, incoming.candidates(in: [earlier.record]) == [earlier] else { return nil }
        // Discounts and unallocated adjustments make a regular-price comparison
        // uncertain. Only a refund allocated to this exact revision can be netted.
        for credit in credits {
            guard case .adjustment(let target, let revision, let kind) = credit.source else { return nil }
            guard let record = [incoming.record, earlier.record].first(where: { $0.id == target && $0.revision == revision }) else { continue }
            guard kind == .refund else { return nil }
            try credit.validateAdjustmentTarget(record)
        }
        guard let currentNet = try incoming.record.netAmount(adjustments: credits),
              let earlierNet = try earlier.record.netAmount(adjustments: credits),
              let previous = try earlier.usable.converted(to: incoming.usable.unit), previous > .zero else { return nil }
        self.incoming = incoming
        self.earlier = earlier
        self.currentNet = currentNet
        self.earlierNet = earlierNet
        currentRate = try Rational(currentNet).divided(by: incoming.usable.amount)
        earlierRate = try Rational(earlierNet).divided(by: previous)
    }

    @MainActor static func review(incoming: Pack, earlier: Pack, in model: PantryModel, expected: InventoryState,
                                  authorized: @MainActor () -> Bool) async throws -> Self? {
        guard authorized() else { throw PantryReceiptError.stale }
        var credits = try await model.paidPurchaseCredits(for: earlier.record, expected: expected)
        try Task.checkCancellation()
        guard authorized() else { throw PantryReceiptError.stale }
        if incoming.record.isPaidPrice {
            credits += try await model.paidPurchaseCredits(for: incoming.record, expected: expected)
            try Task.checkCancellation()
            guard authorized() else { throw PantryReceiptError.stale }
        }
        return try Self(incoming: incoming, earlier: earlier, confirmed: true, credits: credits)
    }

    /// History and reopened comparisons can supply sizes. Both of today's
    /// prices start blank, including when the incoming purchase was made today.
    func weeklyDraft(currency: Currency, comparison: ComparisonDraft?, scannedPack: ComparisonPack) -> ComparisonDraft {
        var values = ComparisonDraft(currency: currency)
        values.item = incoming.record.name
        values.unit = incoming.usable.unit
        values.setUsableAmount(incoming.usable.amount.description, unit: incoming.usable.unit, for: .a)
        values.aLabel = pantryBatchQuantity(incoming.usable)
        let previous = earlier.usable
        if (try? previous.converted(to: incoming.usable.unit)) != incoming.usable.amount {
            values.setUsableAmount(previous.amount.description, unit: previous.unit, for: .b)
        }
        if let comparison, comparison.currency == currency, comparison.unit.dimension == incoming.usable.unit.dimension {
            values.unit = comparison.unit
            values.needed = comparison.needed
            values.stock = comparison.stock
            values.protected = comparison.protected
            values.cap = comparison.cap
            let unit = scannedPack == .a ? comparison.bUnit : comparison.aUnit
            let amount = scannedPack == .a ? comparison.bQuantity : comparison.aQuantity
            if unit.dimension == incoming.usable.unit.dimension && !amount.isEmpty {
                values.setUsableAmount(amount, unit: unit, for: .b)
            }
        }
        return values
    }

    func offers(currentPrice: Money?, alternate: Quantity, price: Money?, confirmed: Bool) throws
        -> (current: PackOffer, other: PackOffer) {
        guard confirmed, let currentPrice, let price, currentPrice.currency == price.currency,
              incoming.record.currencyCode == price.currency.rawValue, price.minorUnits >= 0, currentPrice.minorUnits >= 0,
              alternate.unit.dimension == incoming.usable.unit.dimension,
              let converted = try alternate.converted(to: incoming.usable.unit), converted > .zero,
              converted != incoming.usable.amount else { throw LedgerPackError.invalidEvidence }
        let current = PackOffer(id: "a", label: pantryBatchQuantity(incoming.usable), usableQuantity: incoming.usable,
                                price: currentPrice)
        return (current, PackOffer(id: "b", label: pantryBatchQuantity(alternate), usableQuantity: alternate, price: price))
    }

    /// Re-evaluate fee thresholds against each whole-pack choice, keeping the
    /// shopper's other confirmed charges fixed. Inclusive totals cannot be split.
    static func checkout(quote: CheckoutQuote, lineID: UUID, result: CoreDomain.ComparisonResult) throws -> CheckoutComparison? {
        guard quote.scope == .wholeCheckout, let first = result.offerA.totalCost, let second = result.offerB?.totalCost,
              result.offerA.isResolved, result.offerB?.isResolved == true, result.offerA.packsToBuy != 0,
              case .components(let lines, true, let fees, let discounts, let tax, let deposits) = quote.pricing,
              lines.contains(where: { $0.id == lineID }), discounts.allSatisfy({
                  $0.amount == .exact(Money(minorUnits: 0, currency: first.currency))
              }) else { return nil }
        func replacing(_ price: Money) -> CheckoutQuote {
            let changed = lines.map { line in
                line.id == lineID ? CheckoutLine(id: line.id, name: line.name, cost: .exact(price),
                                                thresholdEligible: line.thresholdEligible) : line
            }
            return .init(scope: quote.scope, context: quote.context, pricing: .components(lines: changed,
                lineSetComplete: true, fees: fees, discounts: discounts, tax: tax, deposits: deposits))
        }
        let comparison = try CheckoutEngine.compare(before: replacing(first), after: replacing(second))
        return comparison.change == nil ? nil : comparison
    }
}
