import Foundation

/// A private estimate from a pair the caller is authorized to read. The entered
/// single-store checkouts stay intact. Neither quote is an order for a partial list.
public struct AutomaticStoreSplit: Sendable {
    public enum Issue: Error, Equatable, Sendable {
        case sameStop, incompleteQuotes, packages, minimum, missingPrices, invalidAmount
        case unconfirmed, itemsMismatch(String), chargesMismatch(String), noSplit, searchLimit
    }
    public enum Stop: Hashable, Sendable { case first, second }
    public struct Item: Sendable, Identifiable {
        public let id: UUID
        public let name: String
        public let first, second: StoreCommitmentSupply
    }
    /// Merchandise before discounts is the sole basis for each threshold.
    public struct Offer: Sendable {
        public let amount, threshold: Money
        public init(amount: Money, threshold: Money) {
            self.amount = amount
            self.threshold = threshold
        }
    }
    public struct Terms: Sendable {
        public let packPrices: [UUID: Money]
        public let fixedCharges: Money
        public let coupon, feeWaiver: Offer?

        public init(packPrices: [UUID: Money], fixedCharges: Money, coupon: Offer? = nil, feeWaiver: Offer? = nil) {
            self.packPrices = packPrices
            self.fixedCharges = fixedCharges
            self.coupon = coupon
            self.feeWaiver = feeWaiver
        }

        fileprivate func checkout(_ items: Money) throws -> Checkout {
            let zero = Money(minorUnits: 0, currency: items.currency)
            var charges = fixedCharges
            if let feeWaiver, items < feeWaiver.threshold { charges = try charges.adding(feeWaiver.amount) }
            let discount: Money
            if let coupon, items >= coupon.threshold {
                discount = coupon.amount > items ? items : coupon.amount
            } else { discount = zero }
            return Checkout(items: items, charges: charges, discount: discount,
                            total: try items.subtracting(discount).adding(charges))
        }
    }
    public struct Checkout: Sendable {
        public let items, charges, discount, total: Money
    }
    public struct Estimate: Sendable {
        public let first, second: Checkout
        public let moved: Set<UUID>
        public let extraStop, after, savings: Money
        public let worthwhile: Bool
    }

    public let items: [Item]
    public let baseline: Stop
    public let before, baseTravel: Money
    private let pair: TwoStoreQuotePair
    private let firstTotal, secondTotal: Money

    public init(pair: TwoStoreQuotePair, currency: Currency, at date: Date) throws {
        let a = pair.first, b = pair.second
        func normalized(_ label: String) -> String {
            label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        }
        let left = a.quote.context, right = b.quote.context
        guard normalized(left.storeID) != normalized(right.storeID) ||
              normalized(left.branchID) != normalized(right.branchID) else { throw Issue.sameStop }
        let result = try TwoStoreQuoteEngine.evaluateEnteredQuotes(pair)
        guard [.met, .noneRequired].contains(result.first.minimumStatus),
              [.met, .noneRequired].contains(result.second.minimumStatus) else { throw Issue.minimum }
        guard let first = a.supplies, let second = b.supplies,
              a.commitments.commitments.count >= 2, a.commitments == b.commitments else { throw Issue.packages }
        // evaluateEnteredQuotes validated uniqueness, units, bounds and membership.
        let firstByID = Dictionary(uniqueKeysWithValues: first.map { ($0.id, $0) })
        let secondByID = Dictionary(uniqueKeysWithValues: second.map { ($0.id, $0) })
        items = try a.commitments.commitments.map { requirement in
            guard let x = firstByID[requirement.id], let y = secondByID[requirement.id],
                  x.unit == y.unit, x.requiredUnits == y.requiredUnits,
                  try x.surplus() >= 0, try y.surplus() >= 0 else { throw Issue.packages }
            return Item(id: requirement.id, name: requirement.name, first: x, second: y)
        }
        guard result.comparable, result.first.coverageConfirmed, result.second.coverageConfirmed,
              a.quote.scope == .wholeCheckout, left.observedAt <= date, right.observedAt <= date,
              let firstTotal = result.first.checkout.total.exact, let secondTotal = result.second.checkout.total.exact,
              let firstTrip = result.first.tripInclusive.total.exact, let secondTrip = result.second.tripInclusive.total.exact,
              firstTrip.currency == currency, secondTrip.currency == currency else { throw Issue.incompleteQuotes }
        self.pair = pair
        self.firstTotal = firstTotal
        self.secondTotal = secondTotal
        baseline = secondTrip < firstTrip ? .second : .first
        before = baseline == .first ? firstTrip : secondTrip
        baseTravel = try before.subtracting(baseline == .first ? firstTotal : secondTotal)
    }

    /// The extra stop is incremental to the cheaper *complete trip*, including
    /// that trip's travel once. Pins affect the split only, never the baseline.
    public func estimate(first: Terms, second: Terms, extraStop: Money, goal: Money,
                         pinned: [UUID: Stop] = [:], conditionsReviewed: Bool) throws -> Estimate {
        guard conditionsReviewed else { throw Issue.unconfirmed }
        let ids = Set(items.map(\.id))
        guard Set(first.packPrices.keys) == ids, Set(second.packPrices.keys) == ids,
              Set(pinned.keys).isSubset(of: ids) else { throw Issue.missingPrices }
        let currency = before.currency
        func valid(_ amount: Money) -> Bool { amount.currency == currency && amount.minorUnits >= 0 }
        guard valid(extraStop), valid(goal) else { throw Issue.invalidAmount }

        func store(_ terms: Terms, _ option: StoreQuoteOption, _ total: Money,
                   _ packs: KeyPath<Item, StoreCommitmentSupply>) throws -> Basket {
            guard valid(terms.fixedCharges) else { throw Issue.invalidAmount }
            let minimum = option.orderMinimum?.minimum?.minorUnits ?? 0
            var ceiling = minimum
            for offer in [terms.coupon, terms.feeWaiver].compactMap({ $0 }) {
                guard valid(offer.threshold), valid(offer.amount), offer.amount.minorUnits > 0 else { throw Issue.invalidAmount }
                ceiling = max(ceiling, offer.threshold.minorUnits)
            }
            // A basket coupon can never discount more than the merchandise.
            ceiling = max(ceiling, terms.coupon?.amount.minorUnits ?? 0)
            var subtotal = Money(minorUnits: 0, currency: currency)
            let lines = try items.map { item -> Int64 in
                guard let price = terms.packPrices[item.id], valid(price) else { throw Issue.invalidAmount }
                let cost = try price.multiplied(by: item[keyPath: packs].packages)
                subtotal = try subtotal.adding(cost)
                return cost.minorUnits
            }
            if let quoted = try TwoStoreQuoteEngine.itemSubtotal(option), quoted != subtotal {
                throw Issue.itemsMismatch(option.label)
            }
            if let eligible = option.orderMinimum?.eligibleSubtotal, eligible != subtotal { throw Issue.minimum }
            guard try terms.checkout(subtotal).total == total else { throw Issue.chargesMismatch(option.label) }
            return Basket(lines: lines, total: subtotal.minorUnits, minimum: minimum, ceiling: ceiling)
        }
        let a = try store(first, pair.first, firstTotal, \.first)
        let b = try store(second, pair.second, secondTotal, \.second)
        let candidates = try allocations(a, b, pinned: pinned)
        var best: (pick: Pick, estimate: Estimate)?
        for pick in candidates {
            let x = try first.checkout(Money(minorUnits: pick.first, currency: currency))
            let y = try second.checkout(Money(minorUnits: pick.second, currency: currency))
            let after = try x.total.adding(y.total).adding(baseTravel).adding(extraStop)
            if let best, best.estimate.after < after || (best.estimate.after == after && !pick.fewerMoves(than: best.pick)) {
                continue
            }
            let savings = try before.subtracting(after)
            best = (pick, Estimate(first: x, second: y, moved: Set(pick.moved.map { items[$0].id }),
                                   extraStop: extraStop, after: after, savings: savings,
                                   worthwhile: savings.minorUnits > 0 && savings >= goal))
        }
        guard let best else { throw Issue.noSplit }
        return best.estimate
    }

    private struct Basket {
        let lines: [Int64]
        let total, minimum, ceiling: Int64
    }
    private struct Key: Hashable {
        let first, second: Int64
        let usedFirst, usedSecond: Bool
    }
    private struct Pick {
        var first: Int64 = 0, second: Int64 = 0
        var moved: [Int] = []
        var cost: UInt64 { UInt64(first) + UInt64(second) }
        func fewerMoves(than other: Pick) -> Bool {
            if moved.count != other.moved.count { return moved.count < other.moved.count }
            return moved.lexicographicallyPrecedes(other.moved)
        }
    }

    /// Beyond the largest threshold all fees and discounts at that store are fixed.
    /// Identical capped subtotals and stop usage therefore have identical future
    /// adjustments. Keep the cheapest path, breaking ties by moves and input order.
    /// If the state space is too large, never label a partial search a recommendation.
    private func allocations(_ a: Basket, _ b: Basket, pinned: [UUID: Stop]) throws -> [Pick] {
        var states = [Key(first: 0, second: 0, usedFirst: false, usedSecond: false): Pick()]
        var remainingA = a.total, remainingB = b.total, work = 0
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            remainingA -= a.lines[index]
            remainingB -= b.lines[index]
            var next = [Key: Pick]()
            for (prior, pick) in states {
                for stop in [Stop.first, .second] {
                    if let pin = pinned[item.id], pin != stop { continue }
                    work += 1
                    guard work <= 300_000, next.count <= 16_384 else { throw Issue.searchLimit }
                    var candidate = pick
                    // Each store's sum is bounded by its checked complete subtotal.
                    if stop == .first { candidate.first += a.lines[index] }
                    else { candidate.second += b.lines[index] }
                    guard candidate.first + remainingA >= a.minimum,
                          candidate.second + remainingB >= b.minimum else { continue }
                    if stop != baseline { candidate.moved.append(index) }
                    let key = Key(first: min(candidate.first, a.ceiling), second: min(candidate.second, b.ceiling),
                                  usedFirst: prior.usedFirst || stop == .first, usedSecond: prior.usedSecond || stop == .second)
                    if let old = next[key], old.cost < candidate.cost ||
                        (old.cost == candidate.cost && !candidate.fewerMoves(than: old)) { continue }
                    next[key] = candidate
                }
            }
            states = next
        }
        return states.compactMap { $0.key.usedFirst && $0.key.usedSecond ? $0.value : nil }
    }
}
