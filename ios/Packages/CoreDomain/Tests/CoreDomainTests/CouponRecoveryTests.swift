import XCTest
@testable import CoreDomain

final class CouponRecoveryTests: XCTestCase {
    private func day(_ number: Int) throws -> MealDay {
        try MealDay(year: 2026, month: 12, day: number, timeZoneIdentifier: "America/New_York")
    }

    private func shop(clipped: Bool = true, size: CouponPackCheck.Size = .matches,
                      discount: CouponReceiptEvidence.Discount = .absent,
                      currency: Currency = .usd) throws -> ShoppingLedger {
        var shop = ShoppingLedger(title: "Private household", basis: ShopBasis(currency: currency))
        let id = try shop.addManualLine(name: "Family grocery", quantity: nil)
        _ = try shop.addManualLine(name: "Unrelated purchase", quantity: nil)
        try shop.setChecked(lineID: id, checked: true)
        try shop.recordPickedPrice(lineID: id, expectedRevision: shop.revisionID,
                                   total: Money(minorUnits: 699, currency: currency),
                                   membership: false, weighted: false, conditionsConfirmed: false)
        let terms = ShopCouponTerms(qualifyingSize: "15 oz", minimumPacks: 2, validThrough: try day(12),
                                    retailerURL: URL(string: "https://retailer.example/offers?id=private"))
        try shop.pinCoupon(lineID: id, expectedRevision: shop.revisionID, terms: terms, clipped: clipped)
        try shop.reviewCouponReceipt(lineID: id, expectedRevision: shop.revisionID, evidence: .init(
            receiptID: UUID(), itemLineID: UUID(), itemWording: "2 BEANS 15 OZ 6.99\nPrivate next item",
            day: day(10), check: .init(packCount: 2, size: size), discount: discount))
        return shop
    }

    func testPrivateStoreNoteAndDueDaySurviveWorkspaceReopenWithoutChangingAnyPrices() throws {
        var shop = try shop(currency: .mxn)
        let id = shop.lines[0].id
        let expected = Money(minorUnits: 2350, currency: .mxn)
        let original = shop.pickedCartSubtotal
        let receipt = shop.lines[0].pinnedCoupon?.receipt
        let legacy = try JSONEncoder().encode(shop)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("\"recovery\""))
        shop = try JSONDecoder().decode(ShoppingLedger.self, from: legacy)
        try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
            action: .save(expected: expected, followUp: day(14)), at: XCTUnwrap(day(12).date))
        let workspace = LedgerWorkspace(shops: [shop])
        XCTAssertEqual(workspace.ledgerDocumentVersion, 2)
        let copy = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(workspace, copy)
        let coupon = try XCTUnwrap(copy.shops[0].lines[0].pinnedCoupon)
        XCTAssertEqual(coupon.receipt, receipt)
        XCTAssertNil(coupon.receipt?.savings)
        XCTAssertEqual(copy.shops[0].pickedCartSubtotal, original)
        let note = try XCTUnwrap(CouponStoreNote(coupon))
        XCTAssertEqual(note.item, "2 BEANS 15 OZ 6.99")
        XCTAssertEqual(note.purchasedOn, "2026-12-10")
        XCTAssertEqual(note.validThrough, "2026-12-12")
        XCTAssertEqual(note.minimumPacks, 2)
        XCTAssertEqual(note.packs, 2)
        XCTAssertEqual(note.qualifyingSize, "15 oz")
        XCTAssertEqual(note.expected, expected)
        for secret in ["private", "Family grocery", "Unrelated purchase", "retailer.example", "2026-12-14",
                       id.uuidString, try XCTUnwrap(receipt?.receiptID).uuidString] {
            XCTAssertFalse(String(reflecting: note).localizedCaseInsensitiveContains(secret))
        }
        let request = try XCTUnwrap(coupon.recovery)
        let midnight = try XCTUnwrap(day(14).date).addingTimeInterval(-12 * 3600)
        XCTAssertFalse(request.isDue(at: midnight.addingTimeInterval(-1)))
        XCTAssertTrue(request.isDue(at: midnight))
        XCTAssertTrue(try request.isDue(at: XCTUnwrap(day(16).date)))
    }

    func testOnlyClippedQualifyingAbsenceAndExactCurrencyCanOpenRequest() throws {
        let now = try XCTUnwrap(day(11).date)
        let save = CouponRecovery.Action.save(expected: Money(minorUnits: 50), followUp: nil)
        for var invalid in try [shop(clipped: false), shop(size: .unknown), shop(size: .different),
                                shop(discount: .unverified), shop(currency: .mxn),
                                shop(discount: .printed(lineID: UUID(), wording: "Coupon -0.50",
                                                        amount: Money(minorUnits: 50)))] {
            let before = invalid
            XCTAssertThrowsError(try invalid.updateCouponRecovery(lineID: invalid.lines[0].id,
                expectedRevision: invalid.revisionID, action: save, at: now))
            XCTAssertEqual(invalid, before)
        }
        var shop = try shop()
        let id = shop.lines[0].id
        for amount in [Int64(0), -1, 1_000_000_001] {
            XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
                action: .save(expected: Money(minorUnits: amount), followUp: nil), at: now))
        }
        XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
            action: .save(expected: Money(minorUnits: 50), followUp: day(10)), at: now))
    }

    func testPostingIsExplicitDatedAndSeparateFromReceiptSavingsEvenAfterHandling() throws {
        var shop = try shop()
        let id = shop.lines[0].id, initial = shop.revisionID
        let now = try XCTUnwrap(day(15).date)
        let amount = Money(minorUnits: 75)
        let expected = Money(minorUnits: 100)
        let credit = CouponRecovery.Action.confirmPostedCredit(amount: amount, postedOn: try day(14))
        XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: initial, action: credit, at: now))
        try shop.updateCouponRecovery(lineID: id, expectedRevision: initial,
                                      action: .save(expected: expected, followUp: day(17)), at: now)
        XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: initial, action: credit, at: now))
        let pending = shop
        for date in [9, 16] {
            XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
                action: .confirmPostedCredit(amount: amount, postedOn: day(date)), at: now))
        }
        for invalid in [Money.zero, Money(minorUnits: -1), Money(minorUnits: 100, currency: .mxn)] {
            XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
                action: .confirmPostedCredit(amount: invalid, postedOn: day(14)), at: now))
        }
        XCTAssertEqual(shop, pending)
        try shop.handle(lineID: id, by: "Shopper")
        let before = shop.pickedCartSubtotal
        try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID, action: credit, at: now)
        let saved = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(shop))
        try saved.validate()
        let coupon = try XCTUnwrap(saved.lines[0].pinnedCoupon)
        XCTAssertEqual(coupon.recovery?.status, .credited(amount: amount, postedOn: try day(14), confirmedOn: try day(15)))
        XCTAssertEqual(coupon.recovery?.expected, expected)
        XCTAssertNil(coupon.recovery?.followUp)
        XCTAssertNil(coupon.receipt?.savings)
        XCTAssertNil(CouponStoreNote(coupon))
        XCTAssertEqual(before, saved.pickedCartSubtotal)
        XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID, action: credit, at: now))
        XCTAssertThrowsError(try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
                                                           action: .closeWithoutCredit, at: now))
    }

    func testPrivateSummaryExcludesTrashAndKeepsResolutionCountsSeparate() throws {
        let now = try XCTUnwrap(day(11).date)
        var shops = try (0..<6).map { _ in try shop() }
        for index in shops.indices {
            var shopping = shops[index]
            let id = shopping.lines[0].id
            let date = index == 0 ? nil : try day(20 - index)
            try shopping.updateCouponRecovery(lineID: id, expectedRevision: shopping.revisionID,
                action: .save(expected: Money(minorUnits: 80), followUp: date), at: now)
            if index == 3 {
                try shopping.updateCouponRecovery(lineID: id, expectedRevision: shopping.revisionID,
                    action: .closeWithoutCredit, at: now)
            } else if index == 4 {
                try shopping.updateCouponRecovery(lineID: id, expectedRevision: shopping.revisionID,
                    action: .confirmPostedCredit(amount: Money(minorUnits: 55), postedOn: day(11)), at: now)
            } else if index == 5 {
                try shopping.trash(lineID: id)
            }
            shops[index] = shopping
        }
        let summary = CouponRecoverySummary(LedgerWorkspace(shops: shops))
        XCTAssertEqual(summary.open, 3)
        XCTAssertEqual(summary.closedWithoutCredit, 1)
        XCTAssertEqual(summary.credited, 1)
        XCTAssertEqual(summary.nextFollowUp?.followUp, try day(18))
    }

    func testChangingReceiptCannotTransferCaseAndClosingWithoutCreditIsDistinct() throws {
        var shop = try shop()
        let id = shop.lines[0].id
        let now = try XCTUnwrap(day(11).date)
        try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID,
            action: .save(expected: Money(minorUnits: 75), followUp: day(15)), at: now)
        let receipt = try XCTUnwrap(shop.lines[0].pinnedCoupon?.receipt)
        let changed = CouponReceiptEvidence(receiptID: receipt.receiptID, itemLineID: UUID(), itemWording: "Other",
                                            day: receipt.day, check: receipt.check, discount: .absent)
        XCTAssertThrowsError(try shop.reviewCouponReceipt(lineID: id, expectedRevision: shop.revisionID, evidence: changed))
        try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID, action: .closeWithoutCredit, at: now)
        let closed = try XCTUnwrap(shop.lines[0].pinnedCoupon)
        XCTAssertEqual(closed.recovery?.status, .closedWithoutCredit)
        XCTAssertNil(closed.recovery?.followUp)
        XCTAssertNil(closed.receipt?.savings)
        try shop.updateCouponRecovery(lineID: id, expectedRevision: shop.revisionID, action: .reopen, at: now)
        XCTAssertEqual(shop.lines[0].pinnedCoupon?.recovery?.status, .open(followUp: nil))
        try shop.clearCouponReceipt(lineID: id, expectedRevision: shop.revisionID)
        try shop.reviewCouponReceipt(lineID: id, expectedRevision: shop.revisionID, evidence: changed)
        XCTAssertNil(shop.lines[0].pinnedCoupon?.recovery)
    }
}
