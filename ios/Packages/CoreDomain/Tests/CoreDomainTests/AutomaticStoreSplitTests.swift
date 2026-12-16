import XCTest
@testable import CoreDomain

final class AutomaticStoreSplitTests: XCTestCase {
    typealias Split = AutomaticStoreSplit
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func quote(_ prices: [Int64], other: [Int64], currency: Currency = .usd, firstCharges: Int64 = 0,
                       secondCharges: Int64 = 0, travel: [Int64] = [0, 0], minimum: [Int64] = [0, 0],
                       mismatch: Bool = false, reviewed: Bool = true, same: Bool = false) throws -> (Split, [UUID]) {
        let items = prices.indices.map { DinnerCommitment(name: "Item \($0)", kind: .staple, portions: .one) }
        let needs = DinnerCommitmentSet(commitments: items)
        func cash(_ cents: Int64) -> Money { .init(minorUnits: cents, currency: currency) }
        func option(_ index: Int, _ costs: [Int64], _ adjustment: Int64) -> StoreQuoteOption {
            let label = index == 0 ? "Town Market" : same ? " TOWN  Market " : "Farm Store"
            let context = CheckoutContext(storeID: label, branchID: "Main", mode: .pickup, slot: "Noon",
                                          commitmentsID: needs.id, observedAt: now, source: "Entered")
            let subtotal = cash(costs.reduce(0, +))
            let total = cash(subtotal.minorUnits + adjustment)
            let minimumRule: StoreOrderMinimum = minimum[index] > 0
                ? .init(.required, minimum: cash(minimum[index]), eligibleSubtotal: subtotal) : .init(.noneRequired)
            let rows = items.enumerated().map { offset, item in
                StoreCommitmentSupply(commitmentID: item.id, unit: .count, requiredUnits: mismatch && index == 0 ? 5 : 6,
                                      usableUnitsPerPackage: index == 0 && offset == 0 ? 4 : 6,
                                      packages: index == 0 && offset == 0 ? 2 : 1)
            }
            return StoreQuoteOption(label: label, commitments: needs,
                quote: .init(scope: .wholeCheckout, context: context, pricing: .inclusiveTotal(.exact(total))),
                available: true, quantitiesMatched: true,
                trip: .init(incrementalCash: .exact(cash(travel[index])), extraMinutes: nil, tripAlreadyPlanned: false),
                observedItemSubtotal: subtotal, orderMinimum: minimumRule, supplies: rows, eligibilityReviewed: reviewed)
        }
        let pair = TwoStoreQuotePair(shopID: UUID(), baseRevisionID: UUID(), basisRevision: 1,
            first: option(0, prices, firstCharges), second: option(1, other, secondCharges))
        return try (Split(pair: pair, currency: currency, at: now), items.map(\.id))
    }

    private func terms(_ ids: [UUID], _ prices: [Int64], currency: Currency = .usd, fixed: Int64 = 0,
                       coupon: Split.Offer? = nil, waiver: Split.Offer? = nil) -> Split.Terms {
        .init(packPrices: Dictionary(uniqueKeysWithValues: zip(ids, prices.map { Money(minorUnits: $0, currency: currency) })),
              fixedCharges: Money(minorUnits: fixed, currency: currency), coupon: coupon, feeWaiver: waiver)
    }

    func testCheaperCompleteTripSetsBaselineAndTravelCountsOnce() throws {
        for currency in Currency.allCases {
            func money(_ amount: Int64) -> Money { Money(minorUnits: amount, currency: currency) }
            let (split, ids) = try quote([400, 900], other: [900, 250], currency: currency,
                                         firstCharges: 100, secondCharges: 50, travel: [40, 60])
            func estimate(extra: Int64, goal: Int64) throws -> Split.Estimate {
                try split.estimate(first: terms(ids, [200, 900], currency: currency, fixed: 100),
                    second: terms(ids, [900, 250], currency: currency, fixed: 50), extraStop: money(extra),
                    goal: money(goal), conditionsReviewed: true)
            }
            XCTAssertEqual(split.baseline, .second)
            XCTAssertEqual(split.before, money(1260))
            let result = try estimate(extra: 100, goal: 300)
            XCTAssertEqual(result.moved, Set([ids[0]]))
            XCTAssertEqual(result.first.total, money(500))
            XCTAssertEqual(result.second.total, money(300))
            XCTAssertEqual(result.after, money(960))
            XCTAssertEqual(result.savings, money(300))
            XCTAssertTrue(result.worthwhile)
            XCTAssertFalse(try estimate(extra: 100, goal: 301).worthwhile)
            XCTAssertFalse(try estimate(extra: 400, goal: 0).worthwhile)
            XCTAssertEqual(try estimate(extra: 500, goal: 0).savings, money(-100))
        }
    }

    func testCouponAndFeeWaiverChangeAllocationAndPinCanUndoIt() throws {
        // Greedy line prices move only the third row. Moving the second as well
        // earns a coupon and waives a charge, both at exactly 600.
        let (split, ids) = try quote([200, 300, 1000], other: [1900, 400, 200], secondCharges: -100)
        let first = terms(ids, [100, 300, 1000])
        let second = terms(ids, [1900, 400, 200],
                           coupon: .init(amount: .init(minorUnits: 100), threshold: .init(minorUnits: 600)),
                           waiver: .init(amount: .init(minorUnits: 250), threshold: .init(minorUnits: 600)))
        let result = try split.estimate(first: first, second: second, extraStop: .zero, goal: .zero, conditionsReviewed: true)
        XCTAssertEqual(result.moved, Set(ids.dropFirst()))
        XCTAssertEqual(result.second.discount.minorUnits, 100)
        XCTAssertEqual(result.second.charges.minorUnits, 0)
        XCTAssertEqual(result.after.minorUnits, 700)
        let pinned = try split.estimate(first: first, second: second, extraStop: .zero, goal: .zero,
                                        pinned: [ids[1]: .first], conditionsReviewed: true)
        XCTAssertEqual(pinned.moved, Set([ids[2]]))
        XCTAssertEqual(pinned.second.discount.minorUnits, 0)
        XCTAssertEqual(pinned.second.charges.minorUnits, 250)
        XCTAssertEqual(pinned.after.minorUnits, 950)
    }

    func testMinimumUsesMerchandiseAloneAndChangesWhichPacksMove() throws {
        let (split, ids) = try quote([200, 300, 1000], other: [1900, 400, 200], minimum: [200, 600])
        let result = try split.estimate(first: terms(ids, [100, 300, 1000]), second: terms(ids, [1900, 400, 200]),
                                        extraStop: .zero, goal: .zero, conditionsReviewed: true)
        XCTAssertEqual(result.moved, Set(ids.dropFirst()))
        XCTAssertEqual(result.after.minorUnits, 800)
        let (blocked, pair) = try quote([200, 300], other: [200, 300], firstCharges: 500, minimum: [400, 0])
        XCTAssertThrowsError(try blocked.estimate(first: terms(pair, [100, 300], fixed: 500), second: terms(pair, [200, 300]),
            extraStop: Money(minorUnits: 500), goal: .zero, conditionsReviewed: true)) {
            XCTAssertEqual($0 as? Split.Issue, .noSplit)
        }
    }

    func testEvidenceAndArithmeticFailuresNeverProduceSavings() throws {
        XCTAssertThrowsError(try quote([200, 400], other: [400, 200], mismatch: true))
        XCTAssertThrowsError(try quote([200, 400], other: [400, 200], reviewed: false))
        XCTAssertThrowsError(try quote([200, 400], other: [400, 200], same: true))
        let (split, ids) = try quote([200, 400], other: [400, 200])
        func evaluate(_ first: Split.Terms, reviewed: Bool = true) throws -> Split.Estimate {
            try split.estimate(first: first, second: terms(ids, [400, 200]), extraStop: .zero, goal: .zero,
                               conditionsReviewed: reviewed)
        }
        XCTAssertThrowsError(try evaluate(terms(ids, [100, 400]), reviewed: false))
        XCTAssertThrowsError(try evaluate(terms(ids, [100])))
        XCTAssertThrowsError(try evaluate(terms(ids, [100, 400], currency: .mxn)))
        XCTAssertThrowsError(try evaluate(terms(ids, [100, 400], fixed: 1)))
        XCTAssertThrowsError(try evaluate(terms(ids, [200, 400])))
        XCTAssertThrowsError(try evaluate(terms(ids, [-1, 602])))
        XCTAssertThrowsError(try evaluate(terms(ids, [.max, 400])))
    }

    func testLargeTiedListUsesEarliestSingleMoveAndComplexSearchFailsClosed() throws {
        let prices = Array(repeating: Int64(100), count: 500)
        let (split, ids) = try quote(prices, other: prices)
        let result = try split.estimate(first: terms(ids, [50] + prices.dropFirst()), second: terms(ids, prices),
                                        extraStop: .zero, goal: .zero, conditionsReviewed: true)
        XCTAssertEqual(result.moved, Set([ids[0]]))
        XCTAssertFalse(result.worthwhile)
        let values = (1...18).map { Int64(1) << $0 }
        let (complex, keys) = try quote(values, other: values)
        let waiver = Split.Offer(amount: .init(minorUnits: 10), threshold: .init(minorUnits: values.reduce(0, +)))
        XCTAssertThrowsError(try complex.estimate(first: terms(keys, [1] + values.dropFirst(), waiver: waiver),
            second: terms(keys, values), extraStop: .zero, goal: .zero, conditionsReviewed: true)) {
            XCTAssertEqual($0 as? Split.Issue, .searchLimit)
        }
    }
}
