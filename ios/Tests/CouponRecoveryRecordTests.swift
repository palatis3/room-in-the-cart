import CoreDomain
import RecordArchive
import XCTest
import SwiftUI
@testable import RoomInTheCart

final class CouponRecoveryRecordTests: XCTestCase {
    private struct Document: Encodable {
        let formatVersion: Int
        let workspace: LedgerWorkspace
    }

    @MainActor func testOwnerRecordSeparatesExpectedAndPostedAndHelperReceivesOnlyGroceries() throws {
        let day = try MealDay(year: 2026, month: 11, day: 17, timeZoneIdentifier: "America/New_York")
        let followUp = try MealDay(year: 2026, month: 11, day: 20, timeZoneIdentifier: day.timeZoneIdentifier)
        let now = try XCTUnwrap(day.date)
        var shop = ShoppingLedger(title: "Market", basis: ShopBasis(currency: .usd))
        let line = try shop.addManualLine(name: "Peaches", quantity: nil)
        try shop.pinCoupon(lineID: line, expectedRevision: shop.revisionID,
                           terms: .init(qualifyingSize: "", minimumPacks: 1, validThrough: day), clipped: true)
        let printed = "PEACH 12OZ 3.49"
        try shop.reviewCouponReceipt(lineID: line, expectedRevision: shop.revisionID,
            evidence: .init(receiptID: UUID(), itemLineID: UUID(), itemWording: printed, day: day,
                            check: .init(packCount: 1, size: .unknown), discount: .absent))
        let expected = Money(minorUnits: 145), posted = Money(minorUnits: 115)
        try shop.updateCouponRecovery(lineID: line, expectedRevision: shop.revisionID,
                                      action: .save(expected: expected, followUp: followUp), at: now)
        func payload(_ shop: ShoppingLedger) throws -> Data {
            let source = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
            let copy = try RecordsNativeCodec.ledgerScope(source, shop: shop)
            return try RecordsNativeCodec.canonical(Document(formatVersion: copy.ledgerDocumentVersion, workspace: copy))
        }
        let pin = try XCTUnwrap(shop.lines.first?.pinnedCoupon)
        let note = try XCTUnwrap(CouponStoreNote(pin))
        XCTAssertEqual(note.item, printed)
        XCTAssertEqual(note.expected, expected)
        let slip = CouponNoteSlip(note: note).frame(width: 350).fixedSize(horizontal: false, vertical: true)
        let renderer = ImageRenderer(content: slip.environment(\.colorScheme, .light))
        renderer.scale = 3
        let attachment = XCTAttachment(image: try XCTUnwrap(renderer.uiImage), quality: .original)
        attachment.name = "Store note with only the selected line"
        attachment.lifetime = .keepAlways
        add(attachment)

        let pending = try LedgerReadableRecord.text(payload(shop))
        XCTAssertTrue(pending.contains(moneyText(expected)))
        XCTAssertTrue(pending.contains(ledgerMealDay(followUp)))
        XCTAssertFalse(pending.contains(moneyText(posted)))

        try shop.updateCouponRecovery(lineID: line, expectedRevision: shop.revisionID,
                                      action: .confirmPostedCredit(amount: posted, postedOn: day), at: now)
        let bytes = try payload(shop)
        let readable = try LedgerReadableRecord.text(bytes)
        XCTAssertTrue(readable.contains(moneyText(expected)))
        XCTAssertTrue(readable.contains(couponFormat("Credit posted · %@ · %@", moneyText(posted), ledgerMealDay(day))))
        XCTAssertFalse(readable.contains(ledgerMealDay(followUp)))
        XCTAssertFalse(readable.contains(printed))
        let record = ArchiveRecord(id: shop.id.uuidString, origin: "ledger/" + UUID().uuidString,
                                   revision: ArchiveCodec.digest(bytes), kind: .ledger, title: shop.title,
                                   savedAtMilliseconds: 1, helperLines: [HelperLine(label: "Peaches")], nativePayload: bytes)
        try RecordsNativeCodec.validate(record)
        let helper = try ArchiveCodec.make(records: [record], kind: .helperShop, origin: record.origin, revision: record.revision)
        let copy = try XCTUnwrap(helper.payload.records.first)
        XCTAssertNil(copy.nativePayload)
        XCTAssertEqual(copy.helperLines, [HelperLine(label: "Peaches")])
    }
}
