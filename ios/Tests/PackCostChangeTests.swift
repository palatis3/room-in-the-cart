import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor final class PackCostChangeTests: XCTestCase {
    private typealias Pack = PackCostChange.Pack
    private typealias Price = PrivatePriceEvidence
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private func size(_ number: Int64, _ unit: UnitOfMeasure = .gram) throws -> Quantity {
        .init(amount: try Rational(number), unit: unit, originalLiteral: String(number))
    }

    private func price(_ source: Price.Source = .paidManual, id: UUID = UUID(), offset: TimeInterval = -86_400,
                       name: String = "Oats", variant: String? = "Plain", currency: String = "USD",
                       quantity: Int64 = 500, unit: UnitOfMeasure = .gram, count: Int64 = 1, amount: Int64? = 400,
                       terms: String? = nil, wording: String = "Oats", tax: Price.TaxTreatment? = .excluded) throws -> Price {
        .init(id: id, source: source, name: name, variant: variant, store: "Market",
              date: day.addingTimeInterval(offset), currencyCode: currency, amountMinor: amount,
              pack: .init(count: count, perPackage: try size(quantity, unit)), eligibility: terms,
              sourceText: wording, taxTreatment: tax)
    }

    private func receipt(_ usable: Int64, date: Date, id: UUID = UUID(), ordinal: Int = 0) throws -> Price {
        try Price(receipt: .init(receiptID: id, ordinal: ordinal, lotID: UUID(), foodID: UUID(),
            merchant: "Market", purchaseDate: date, transactionReference: nil, imageDigest: nil,
            originalLine: "Plain oats 500 g", name: "Oats", received: size(500), usable: size(usable),
            paidLineTotal: Money(minorUnits: 400), stock: .added(location: .cupboard)))
    }

    func testConfirmedReceiptUsesUsableQuantityAndRejectsAnotherLineFromSameReceipt() throws {
        let id = UUID()
        let incoming = try XCTUnwrap(Pack(receipt(400, date: day, id: id, ordinal: 1)))
        let earlier = try XCTUnwrap(Pack(receipt(500, date: day.addingTimeInterval(-86_400))))
        let other = try receipt(500, date: day.addingTimeInterval(-1), id: id)
        XCTAssertEqual(incoming.candidates(in: [other, earlier.record]), [earlier])
        XCTAssertNil(try PackCostChange(incoming: incoming, earlier: earlier, confirmed: false, credits: []))
        let change = try XCTUnwrap(PackCostChange(incoming: incoming, earlier: earlier, confirmed: true, credits: []))
        XCTAssertTrue(change.higher)
        XCTAssertTrue(change.flatPriceIncrease)
        XCTAssertEqual(change.currentRate, .one)
        XCTAssertEqual(change.earlierRate, try Rational(4, 5))
        XCTAssertNil(Pack(try receipt(0, date: day)))
    }

    func testShelfScanExcludesAmbiguousUnitsPromotionsAndVariantConflictsAcrossAllDates() throws {
        func scan(_ text: String, uncertain: Bool = false, comparePrinted: Bool = true) throws -> Pack? {
            let line = try PriceImageLine(digest: Data(repeating: 3, count: 32), ordinal: 0, wording: text, uncertain: uncertain)
            let proposal = ReviewedShelfImage.propose(text)
            let offer = ShelfPriceOffer(product: "oats", variant: "plain",
                pack: proposal.packageSize.map { .init(perPackage: $0) }, amountMinor: proposal.amountMinor,
                currency: "USD", eligibility: "", tax: .excluded)
            return Pack.shelf(line, offer: offer, comparePrinted: comparePrinted, store: "Market", date: day)
        }
        let incoming = try XCTUnwrap(scan("Oats 400g $4.00"))
        XCTAssertNil(try scan("Oats 400g $4.00", comparePrinted: false))
        XCTAssertNil(try scan("Oats 400g $4.00 USD", comparePrinted: false))
        XCTAssertNil(try scan("Oats 400g $4.00 MXN"))
        XCTAssertNil(try scan("Oats 400g $4.00", uncertain: true))
        XCTAssertNil(try scan("Oats 400g 2 for $4.00"))
        XCTAssertNil(try scan("Oats 400g $4.00 members"))
        XCTAssertNil(try scan("Oats $4.00 / lb"))
        let older = try price(offset: -172_800)
        let latest = try price(quantity: 1, unit: .kilogram, amount: 800)
        let records = try [price(.shelf), price(.currentQuote), price(offset: 1), price(offset: 0),
                           price(name: "Rice"), price(variant: "Honey"), price(currency: "MXN"),
                           price(unit: .fluidOunce), price(unit: .count), price(count: 2), price(amount: nil),
                           price(terms: "Club"), price(wording: "Oferta 50%"), price(tax: .included),
                           older, latest]
        let matches = incoming.candidates(in: records)
        XCTAssertEqual(matches.map(\.record), [latest, older])
        let change = try XCTUnwrap(PackCostChange(incoming: incoming, earlier: XCTUnwrap(matches.first),
                                                 confirmed: true, credits: []))
        XCTAssertEqual(change.earlierRate, try Rational(4, 5))
        XCTAssertTrue(change.higher)
        XCTAssertFalse(change.flatPriceIncrease)
    }

    func testFreeInFoodDescriptionsStillAllowsMatchingWhileOffersStayExcluded() throws {
        for name in ["Gluten-free oats", "Sugar free yogurt", "Cage-free eggs", "Lactose‑free milk", "FREE RANGE eggs"] {
            let current = try XCTUnwrap(Pack(price(.shelf, offset: 0, name: name, wording: name)))
            let previous = try price(name: name, wording: name)
            XCTAssertEqual(current.candidates(in: [previous]).map(\.record), [previous])
            for offer in ["Buy one get one free", "FREE with purchase", "2 for $5", "Coupon required", "BOGO"] {
                XCTAssertNil(try Pack(price(.shelf, name: name, wording: name + " · " + offer)), offer)
            }
        }
    }

    func testSameDayAlternativeRequiresSameStoreAndDistinctSizeAndNeverRecyclesPurchasePrice() throws {
        let current = try XCTUnwrap(Pack(price(.shelf, offset: -1, quantity: 400)))
        let earlier = try XCTUnwrap(Pack(price()))
        let quote = try price(.currentQuote, offset: 0)
        let otherStore = Price(id: UUID(), source: .shelf, name: "Oats", variant: "Plain", store: "Elsewhere",
            date: day, currencyCode: "USD", amountMinor: 100, pack: quote.pack, sourceText: "Oats")
        let rejected = try [price(.shelf), price(.shelf, offset: 0, quantity: 400), price(.shelf, offset: 1),
                            price(.shelf, offset: 0, variant: "Honey"), price(offset: 0), otherStore]
        XCTAssertNil(current.alternative(in: rejected, matching: earlier, now: day))
        XCTAssertEqual(current.alternative(in: rejected + [quote], matching: earlier, now: day)?.record, quote)
        XCTAssertTrue(current.candidates(in: [quote]).isEmpty)
    }

    func testRevisionScopedRefundsAndPromotionsDoNotProduceFalseFlatPriceWarnings() throws {
        let incoming = try XCTUnwrap(Pack(price(.shelf, offset: 0)))
        let earlier = try XCTUnwrap(Pack(price()))
        func credit(_ kind: Price.AdjustmentKind, revision: Int64 = 1, amount: Int64 = 100) -> Price {
            .init(id: UUID(), source: .adjustment(target: earlier.id, revision: revision, kind: kind),
                  name: "Oats", store: "Market", date: day, currencyCode: "USD",
                  amountMinor: amount, pack: nil, sourceText: "Recorded adjustment")
        }
        func review(_ credits: [Price]) throws -> PackCostChange? {
            try .init(incoming: incoming, earlier: earlier, confirmed: true, credits: credits)
        }
        let change = try XCTUnwrap(review([credit(.refund), credit(.discount, revision: 2)]))
        XCTAssertEqual(change.earlierNet, 300)
        XCTAssertTrue(change.higher)
        XCTAssertFalse(change.flatPriceIncrease)
        XCTAssertNil(try review([credit(.discount)]))
        XCTAssertNil(try review([credit(.unallocatedCredit)]))
        XCTAssertThrowsError(try review([credit(.refund, amount: 401)]))
    }

    func testHistoryAndReopenedComparisonsRequireTwoFreshlyConfirmedPrices() throws {
        let incoming = try XCTUnwrap(Pack(price(offset: -86_400, quantity: 400)))
        let earlier = try XCTUnwrap(Pack(price(offset: -172_800)))
        let change = try XCTUnwrap(PackCostChange(incoming: incoming, earlier: earlier, confirmed: true, credits: []))
        var reopened = ComparisonDraft(currency: .usd)
        reopened.unit = .gram
        reopened.needed = "900"
        reopened.aPrice = "1.99"
        reopened.bPrice = "2.99"
        reopened.setUsableAmount("500", unit: .gram, for: .b)
        let draft = change.weeklyDraft(currency: .usd, comparison: reopened, scannedPack: .a)
        XCTAssertEqual(draft.needed, "900")
        XCTAssertEqual(draft.aQuantity, "400")
        XCTAssertEqual(draft.bQuantity, "500")
        XCTAssertTrue(draft.aPrice.isEmpty && draft.bPrice.isEmpty)
        let today = Money(minorUnits: 550), other = Money(minorUnits: 625)
        XCTAssertThrowsError(try change.offers(currentPrice: nil, alternate: size(500), price: other, confirmed: true))
        XCTAssertThrowsError(try change.offers(currentPrice: today, alternate: size(500), price: nil, confirmed: true))
        XCTAssertThrowsError(try change.offers(currentPrice: today, alternate: size(500), price: other, confirmed: false))
        let offers = try change.offers(currentPrice: today, alternate: size(500), price: other, confirmed: true)
        XCTAssertEqual(offers.current.price, today)
        XCTAssertEqual(offers.other.price, other)
        XCTAssertNotEqual(offers.current.price?.minorUnits, incoming.amount)
    }

    func testWholePacksPreserveStockAndProtectedNeedAndFeeThresholdCanReverseTheItemVerdict() throws {
        let incoming = try XCTUnwrap(Pack(price(.shelf, offset: 0, quantity: 400)))
        let earlier = try XCTUnwrap(Pack(price()))
        let change = try XCTUnwrap(PackCostChange(incoming: incoming, earlier: earlier, confirmed: true, credits: []))
        let priceNow = Money(minorUnits: 400)
        XCTAssertThrowsError(try change.offers(currentPrice: priceNow, alternate: size(400), price: .zero, confirmed: true))
        XCTAssertThrowsError(try change.offers(currentPrice: priceNow, alternate: size(500), price: Money(minorUnits: 300, currency: .mxn), confirmed: true))
        XCTAssertThrowsError(try change.offers(currentPrice: priceNow, alternate: size(500, .milliliter), price: .zero, confirmed: true))
        let offers = try change.offers(currentPrice: priceNow, alternate: size(500), price: Money(minorUnits: 500), confirmed: true)
        let request = try ComparisonRequest(itemName: "Oats", needed: size(600), confirmedAtHome: size(100),
                                            protectedAmount: size(150), offerA: offers.current, offerB: offers.other)
        let result = try PackComparison.evaluate(request)
        XCTAssertEqual(result.offerA.protectedAmount, try Rational(150))
        XCTAssertEqual(result.offerA.packsToBuy, 2)
        XCTAssertEqual(result.offerB?.packsToBuy, 1)
        XCTAssertEqual(result.preferredOfferID, offers.other.id)
        let item = UUID()
        let context = CheckoutContext(storeID: "Market", branchID: "Main", mode: .pickup, slot: "Thursday",
                                      commitmentsID: UUID(), observedAt: day, source: "Receipt", currency: .usd)
        func checkout(_ other: CostEvidence, discount: Int64 = 0) throws -> CheckoutComparison? {
            let lines = [CheckoutLine(id: item, name: "Oats", cost: .exact(.init(minorUnits: 800))),
                         CheckoutLine(id: UUID(), name: "Bread", cost: other)]
            let fee = CheckoutFee(id: "Pickup", rule: .waivedAt(threshold: .init(minorUnits: 1000),
                belowThreshold: .exact(.init(minorUnits: 400)), basis: .eligibleItemsBeforeDiscounts))
            let discountLine = CheckoutDiscount(id: "coupon", amount: .exact(.init(minorUnits: discount)), reducesEligibleSubtotal: true)
            let quote = CheckoutQuote(scope: .wholeCheckout, context: context,
                pricing: .components(lines: lines, lineSetComplete: true, fees: [fee], discounts: [discountLine],
                                     tax: .exact(.zero), deposits: .exact(.zero)))
            return try PackCostChange.checkout(quote: quote, lineID: item, result: result)
        }
        let estimate = try XCTUnwrap(checkout(.exact(.init(minorUnits: 200))))
        XCTAssertEqual(estimate.before.total.exact?.minorUnits, 1000)
        XCTAssertEqual(estimate.after.total.exact?.minorUnits, 1100)
        XCTAssertEqual(estimate.change?.minorUnits, 100)
        XCTAssertNil(try checkout(.unknown(reason: "No price yet")))
        XCTAssertNil(try checkout(.exact(.init(minorUnits: 200)), discount: 50))
    }

    func testHistoryReadsPastFirstPageAndRejectsRevocationAndRevisedInventory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(root, test: self)
        let store = try ComparisonStore(url: root.appendingPathComponent("packs.sqlite"), inventoryEnabled: true)
        cleanup.track(store)
        let token = try await store.inventorySourceToken()
        let initial = try await store.inventoryState()
        _ = try await store.commitInventory(InventoryBatch(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: initial.revision, request: Data("Private pantry".utf8), mode: .activate, sourceToken: token), at: day)
        let repository = PantryRepository(store: store, authorize: { true })
        cleanup.track(repository)
        let model = PantryModel(repository: repository)
        for index in 1...26 {
            let id = try XCTUnwrap(UUID(uuidString: String(format: "20000000-0000-4000-8000-%012d", index)))
            let row = try price(id: id, name: index == 26 ? "Oats" : "Other")
            try await repository.savePrice(row, expected: store.inventoryState(), at: day)
        }
        let incoming = try XCTUnwrap(Pack(price(.shelf, offset: 0, quantity: 400)))
        let state = try await store.inventoryState()
        let history = try await incoming.history(in: model, expected: state, authorized: { true })
        let previous = try XCTUnwrap(history.purchases.first)
        XCTAssertEqual(history.purchases.count, 1)
        var checks = 0
        do {
            _ = try await incoming.history(in: model, expected: state, authorized: { checks += 1; return checks == 1 })
            XCTFail("A membership lost while reading cannot publish the prices.")
        } catch PantryReceiptError.stale {}
        try await repository.savePrice(price(), expected: state, at: day)
        do {
            _ = try await PackCostChange.review(incoming: incoming, earlier: previous, in: model, expected: state, authorized: { true })
            XCTFail("The earlier match needs revalidation after a price is added.")
        } catch PantryReceiptError.stale {}
    }
}
