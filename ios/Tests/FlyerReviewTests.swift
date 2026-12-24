import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class FlyerReviewTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_800_000_000)
    private var shop: ShoppingLedger {
        ShoppingLedger(basis: ShopBasis(branch: "Centro", mode: .inStore, timeZoneIdentifier: "America/Mexico_City", currency: .mxn))
    }
    private var terms: FlyerTerms { FlyerTerms(branch: "Centro", start: day, end: day, confirmed: true) }

    private func amount(_ value: Int64, _ unit: UnitOfMeasure = .gram) throws -> Quantity {
        Quantity(amount: try Rational(value), unit: unit, originalLiteral: String(value))
    }

    private func evidence(_ source: String, uncertain: [String] = []) -> CaptureEvidence {
        CaptureEvidence(text: source, source: .photoOCR, uncertainLines: uncertain, sourceImageData: nil, previewImageData: nil)
    }

    func testOnlyOutstandingGroceriesMatchAndEachOfferNeedsReview() throws {
        var list = shop
        let oats = try list.addManualLine(name: "Avena", quantity: amount(500))
        let coffee = try list.addManualLine(name: "Café", quantity: nil)
        let absent = try list.addManualLine(name: "Arroz", quantity: nil)
        let covered = try list.addManualLine(name: "Cereal", quantity: nil)
        let checked = try list.addManualLine(name: "Leche", quantity: nil)
        let handled = try list.addManualLine(name: "Jugo", quantity: nil)
        let trash = try list.addManualLine(name: "Agua", quantity: nil)
        try list.setPreferredStores(["Norte"], lineID: absent, expectedRevision: list.revisionID)
        try list.setChecked(lineID: checked, checked: true)
        try list.handle(lineID: handled, by: "Ana")
        try list.trash(lineID: trash)
        let before = list
        let items = FlyerItem.list(list, excluding: [covered])
        XCTAssertEqual(items.map(\.id), [oats, coffee])
        let source = "Avena 500 g $19\nCAFE $90\nArroz $20\nCereal $30\nLeche $15\nJugo $19\nAgua $9\nAvena y café $30\nAvenas $20"
        let deals = FlyerDeal.detect(evidence(source, uncertain: ["CAFE $90"]), bounds: [], items: items)
        XCTAssertEqual(deals.count, 9)
        XCTAssertEqual(deals[0].fields.itemID, oats)
        XCTAssertEqual(deals[1].fields.itemID, coffee)
        XCTAssertTrue(deals[1].uncertain)
        XCTAssertTrue(deals.dropFirst(2).allSatisfy { $0.fields.itemID == nil })
        XCTAssertTrue(deals.allSatisfy { !$0.reviewed })
        XCTAssertEqual(list, before)
    }

    func testTwoColumnsKeepTheirOwnProductAndPrice() throws {
        var list = shop
        let first = try list.addManualLine(name: "Rice", quantity: nil)
        let second = try list.addManualLine(name: "Beans", quantity: nil)
        let boxes = [CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.05), CGRect(x: 0.6, y: 0.6, width: 0.2, height: 0.05),
                     CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.05), CGRect(x: 0.6, y: 0.5, width: 0.2, height: 0.05)]
        let text = evidence("Rice\nBeans\n$30\n$19")
        let items = FlyerItem.list(list, excluding: [])
        let deals = FlyerDeal.detect(text, bounds: boxes, items: items)
        XCTAssertEqual(deals.map(\.fields.itemID), [first, second])
        XCTAssertEqual(deals.map(\.fields.total), ["30", "19"])
        XCTAssertTrue(FlyerDeal.detect(text, bounds: [], items: items).allSatisfy { $0.fields.itemID == nil })
    }

    func testOnlyRemainingQuantityCountsAndMultiBuyCannotBeReducedToOne() throws {
        var list = shop
        let id = try list.addManualLine(name: "Avena", quantity: amount(1500))
        try list.pickPart(lineID: id, amount: Rational(1000), expectedRevision: list.revisionID)
        let items = FlyerItem.list(list, excluding: [])
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.remaining?.amount, try Rational(500))
        var deal = FlyerDeal("Avena 500 g 3 por $90 MXN", items: items)
        XCTAssertEqual(deal.fields.required, "3")
        deal.fields.access = .everyone
        deal.reviewed = true
        XCTAssertEqual(deal.result(item: item, shop: list, terms: terms, today: day),
                       .blocked(String(format: flyerText("Sale requires %lld packs · You need %lld"), Int64(3), Int64(1))))
        deal.fields.required = "1"
        deal.reviewed = true
        guard case .blocked = deal.result(item: item, shop: list, terms: terms, today: day) else {
            return XCTFail("The printed minimum must survive a count edit")
        }
    }

    func testBunchesNeverTurnIntoIndividualPiecesInAFlyer() throws {
        var list = shop
        let need = Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2 bunches")
        try list.addManualLine(name: "Cilantro", quantity: need)
        let items = FlyerItem.list(list, excluding: [])
        let item = try XCTUnwrap(items.first)
        XCTAssertNil(item.remaining)
        var offer = FlyerDeal("Cilantro $25 MXN", items: items)
        offer.fields.unit = .count
        offer.fields.size = "2"
        offer.fields.required = "1"
        offer.fields.access = .everyone
        offer.reviewed = true
        XCTAssertEqual(offer.result(item: item, shop: list, terms: terms, today: day),
                       .blocked(flyerText("Enter how many packs you actually need.")))
    }

    func testHeaderCurrencyMembershipPackSizesAndEditsRemainPartOfReview() throws {
        var list = shop
        let order = try list.stageImport(text: "2 × 15 oz beans")
        try list.commitImport(order)
        let items = FlyerItem.list(list, excluding: [])
        let item = try XCTUnwrap(items.first)
        let source = evidence("Sólo socios · USD\nBeans 15 oz 2x$60")
        var foreign = try XCTUnwrap(FlyerDeal.detect(source, bounds: [], items: items).first)
        XCTAssertTrue(foreign.memberOnly)
        XCTAssertEqual(foreign.fields.required, "2")
        foreign.fields.access = .eligible
        foreign.reviewed = true
        XCTAssertEqual(foreign.result(item: item, shop: list, terms: terms, today: day),
                       .blocked(flyerText("The printed currency doesn’t match this list.")))
        var local = FlyerDeal("Beans 12 oz 2 por $60 MXN", items: items)
        local.fields.access = .everyone
        local.reviewed = true
        XCTAssertEqual(local.result(item: item, shop: list, terms: terms, today: day),
                       .blocked(flyerText("This pack size differs from your list.")))
        local.fields.size = "15"
        XCTAssertFalse(local.reviewed)
    }

    func testTermsEligibilityUnknownQuantityAndCurrencyFailClosed() throws {
        var list = shop
        _ = try list.addManualLine(name: "Leche", quantity: nil)
        let items = FlyerItem.list(list, excluding: [])
        var deal = FlyerDeal("Leche 1 L 2 por $50 MXN socios", items: items)
        func blocked(_ candidate: FlyerDeal, _ review: FlyerTerms, file: StaticString = #filePath, line: UInt = #line) {
            if case .ready = candidate.result(item: items.first, shop: list, terms: review, today: day) {
                XCTFail("Ineligible flyer", file: file, line: line)
            }
        }
        deal.fields.access = .eligible
        deal.reviewed = true
        blocked(deal, terms)
        deal.fields.planned = "3"
        deal.reviewed = true
        blocked(deal, terms)
        deal.fields.planned = "2"
        for access: FlyerDeal.Access in [.everyone, .unknown, .ineligible] {
            deal.fields.access = access
            deal.reviewed = true
            blocked(deal, terms)
        }
        deal.fields.access = .eligible
        deal.reviewed = true
        var changed = terms
        changed.branch = "Norte"
        blocked(deal, changed)
        changed.branch = ""
        blocked(deal, changed)
        changed = terms
        changed.confirmed = false
        blocked(deal, changed)
        changed = terms
        changed.start = day.addingTimeInterval(-172_800)
        changed.end = day.addingTimeInterval(-86_400)
        blocked(deal, changed)
        changed.start = day.addingTimeInterval(86_400)
        changed.end = day.addingTimeInterval(172_800)
        blocked(deal, changed)
        var foreign = FlyerDeal("Leche 1 L 2 for $50 USD", items: items)
        foreign.fields = deal.fields
        foreign.reviewed = true
        blocked(foreign, terms)
        deal.reviewed = false
        blocked(deal, terms)
        deal.reviewed = true
        guard case .ready(let offer, let needed) = deal.result(item: items.first, shop: list, terms: terms, today: day)
        else { return XCTFail("Reviewed member offer should be comparable") }
        XCTAssertEqual(needed, 2)
        XCTAssertEqual(offer.amountMinor, 5000)
        XCTAssertEqual(offer.pack?.count, 2)
    }

    func testComparablePaidPriceUsesWholeBundleAndCreditsOnlyAfterConfirmation() throws {
        var list = shop
        _ = try list.addManualLine(name: "Avena", quantity: amount(1, .kilogram))
        let items = FlyerItem.list(list, excluding: [])
        var deal = FlyerDeal("Avena 500 g 2 por $90 MXN", items: items)
        deal.fields.access = .everyone
        deal.reviewed = true
        guard case .ready(let offer, _) = deal.result(item: items.first, shop: list, terms: terms, today: day) else {
            return XCTFail("The list needs exactly two packs")
        }
        func record(_ source: PrivatePriceEvidence.Source, _ unit: UnitOfMeasure = .gram,
                    currency: String = "MXN", offset: TimeInterval = -3600) throws -> PrivatePriceEvidence {
            .init(id: UUID(), source: source, name: "Avena", store: "Norte", date: day.addingTimeInterval(offset),
                  currencyCode: currency, amountMinor: 5000, pack: .init(perPackage: try amount(500, unit)), sourceText: "Avena")
        }
        let paid = try record(.paidManual)
        let history = try [record(.shelf), record(.currentQuote), record(.paidManual, .milliliter),
                           record(.paidManual, currency: "USD"), record(.paidManual, offset: 600), paid]
        XCTAssertEqual(offer.candidates(in: history, through: day), [paid])
        XCTAssertNil(try offer.unitRates(for: paid, adjustments: [], sameBasisConfirmed: false))
        let rates = try XCTUnwrap(offer.unitRates(for: paid, adjustments: [], sameBasisConfirmed: true))
        XCTAssertLessThan(rates.shelf, rates.paid)
        let refund = PrivatePriceEvidence(id: UUID(), source: .adjustment(target: paid.id, revision: 1, kind: .refund),
            name: "Avena", store: "Norte", date: day, currencyCode: "MXN", amountMinor: 1000, pack: nil, sourceText: "Devolución")
        let net = try XCTUnwrap(offer.unitRates(for: paid, adjustments: [refund], sameBasisConfirmed: true))
        XCTAssertGreaterThan(net.shelf, net.paid)
        deal.fields.unit = .liter
        deal.reviewed = true
        guard case .blocked = deal.result(item: items.first, shop: list, terms: terms, today: day) else {
            return XCTFail("A volume cannot replace a mass")
        }
    }
}
