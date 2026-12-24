import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

final class ReceiptSplitTests: XCTestCase {
    private func receipt(_ total: Int64?) -> ReviewedReceiptHeader {
        ReviewedReceiptHeader(id: UUID(), owner: UUID(), merchant: "Private market", date: Date(), totalMinor: total,
                              reference: "Private ID", purchaseDay: "2026-11-28", currencyCode: "MXN")
    }

    private func row(_ name: String, _ amount: Int64?, adjustment: Bool = false) -> ReviewedReceiptDecision {
        ReviewedReceiptDecision(id: UUID(), ordinal: 0, original: "Private OCR", name: name,
                                kind: adjustment ? .chargeOrReturn : .receiptOnly, lotID: nil, paidMinor: amount)
    }

    private var requests: ReceiptRequests {
        var requests = ReceiptRequests()
        requests.add(" Ana ")
        requests.add("Luis")
        return requests
    }

    private func confirm(_ split: inout ReceiptSplit, _ index: Int, _ owners: Set<String>) {
        var line = split.lines[index]
        line.owners = owners
        split.review(line, as: .confirmed)
    }

    func testRequestFollowsOnlyMatchedPickThroughSubstitutionAndNeverConfirmsItself() throws {
        var shop = ShoppingLedger(title: "Roommates", basis: .init(branch: "Market", mode: .inStore))
        let first = try shop.addManualLine(name: "Whole milk", quantity: nil)
        let second = try shop.addManualLine(name: "Whole milk", quantity: nil)
        var book = requests
        book.toggle("Luis", line: first)
        book.toggle("Ana", line: second)
        try shop.setChecked(lineID: first, checked: true)
        try shop.setChecked(lineID: second, checked: true)
        let picked = WalkInReceiptBasis(shop: shop).picked
        let substitute = row("Almond milk", 500)
        var split = ReceiptSplit(requests: book, rows: [substitute], header: receipt(500))
        split.match(substitute.id, pick: try XCTUnwrap(picked.first { $0.id == first }))
        XCTAssertEqual(split.lines[0].owners, ["Luis"])
        XCTAssertEqual(split.lines[0].pick, "Whole milk")
        XCTAssertEqual(split.balance()?.unresolved, 1)
        confirm(&split, 0, ["Luis", "Ana"])
        XCTAssertEqual(split.balance()?.ready, true)
        split.match(substitute.id, pick: try XCTUnwrap(picked.first { $0.id == second }))
        XCTAssertEqual(split.lines[0].owners, ["Ana"])
        XCTAssertEqual(split.balance()?.ready, false)
        split.match(substitute.id, pick: nil)
        XCTAssertTrue(split.lines[0].owners.isEmpty)
    }

    func testTwoForOneTaxAndOddCentExportOnlyAgreedTotals() throws {
        let rows = [row("Private fruit", 101), row("Private fruit", 101), row("2 × 1", -101, adjustment: true)]
        var split = ReceiptSplit(requests: requests, rows: rows, header: receipt(111))
        confirm(&split, 0, ["Ana"])
        confirm(&split, 1, ["Luis"])
        confirm(&split, 2, ["Ana", "Luis"])
        let before = split
        XCTAssertEqual(split.balance()?.remainder, 10)
        XCTAssertNil(split.export(agreed: split))
        var tax = ReceiptSplit.Line(.tax)
        tax.entered = "0,10"
        tax.owners = ["Luis", "Ana"]
        split.review(tax, as: .confirmed)
        XCTAssertEqual(split.balance()?.totals.map(\.amount), [55, 56])
        XCTAssertNil(split.export(agreed: before))
        XCTAssertNil(split.export(agreed: nil))
        let exported = try XCTUnwrap(split.export(agreed: split))
        XCTAssertEqual(exported.split(separator: "\n").count, 2)
        for name in ["Ana", "Luis", "MXN"] { XCTAssertTrue(exported.contains(name)) }
        for privateValue in ["Private", "2 × 1", "2026-11-28", rows[0].id.uuidString] {
            XCTAssertFalse(exported.contains(privateValue))
        }
        let agreed = split
        split.review(split.lines[0], as: .disputed)
        XCTAssertEqual(split.balance()?.unresolved, 1)
        XCTAssertEqual(split.balance()?.remainder, 0)
        XCTAssertNil(split.export(agreed: agreed))
        XCTAssertNil(split.export(agreed: split))
        split.removeAdjustment(tax.id)
        XCTAssertEqual(split.balance()?.remainder, 10)
    }

    func testSharedRefundCancelsOddCentsAndFreeLineStillRequiresReview() {
        var split = ReceiptSplit(requests: requests, rows: [row("Limes", 103), row("Gift", 0)], header: receipt(0))
        confirm(&split, 0, ["Ana", "Luis"])
        var refund = ReceiptSplit.Line(.refund)
        refund.entered = "1.03"
        refund.owners = ["Luis", "Ana"]
        split.review(refund, as: .confirmed)
        XCTAssertEqual(split.balance()?.totals.map(\.amount), [0, 0])
        XCTAssertNil(split.export(agreed: split))
        confirm(&split, 1, ["Ana"])
        XCTAssertNotNil(split.export(agreed: split))
        split.removePerson("Luis")
        XCTAssertEqual(split.balance()?.unresolved, 2)
    }

    func testMissingPricesNeverActAsFreeItemsAndOverflowBlocksSharing() {
        var split = ReceiptSplit(requests: requests, rows: [row("Unknown", nil)], header: receipt(nil))
        split.enteredTotal = "0.00"
        confirm(&split, 0, ["Ana", "Luis"])
        XCTAssertNil(split.export(agreed: split))
        var missing = split.lines[0]
        missing.entered = "1.005"
        XCTAssertNil(missing.amount)
        missing.entered = "1.00"
        split.review(missing, as: .confirmed)
        XCTAssertEqual(split.balance()?.remainder, -100)
        split.enteredTotal = "1"
        XCTAssertNotNil(split.export(agreed: split))
        let overflow = ReceiptSplit(requests: requests, rows: [row("Large", .max), row("Small", 1)], header: receipt(0))
        XCTAssertNil(overflow.balance())
        XCTAssertNil(overflow.export(agreed: overflow))
        XCTAssertNil(requests.alias("ana"))
        XCTAssertNil(requests.alias("Alex\nExtra"))
    }
}

extension ReceiptSplitTests {
    @MainActor func testPrivateRequestsSurviveANewPantryReceiptButNeverCrossListsOrLocks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(root, test: self)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = WorkspaceAccess(defaults: defaults)
        let household = HouseholdModel(outboxURL: root.appendingPathComponent("outbox.json"))
        let ledger = LedgerModel(databaseURL: root.appendingPathComponent("list.sqlite"))
        cleanup.track(ledger)
        await ledger.open()
        _ = await ledger.startShop(title: "Groceries", currency: .usd)
        let shopID = try XCTUnwrap(ledger.shop?.id)
        await ledger.editShop(key: "add", shopID: shopID) { shop in
            _ = try shop.addManualLine(name: "Pinto beans", quantity: nil)
        }
        let lineID = try XCTUnwrap(ledger.shop?.lines.first?.id)
        let scope = try XCTUnwrap(ledger.requestScope(shopID: shopID, access: access, household: household))
        var book = requests
        book.toggle("Ana", line: lineID)
        book.toggle("Luis", line: lineID)
        let privateList = try ledger.exportPayload()
        ledger.setReceiptRequests(book, in: scope, access: access, household: household)
        XCTAssertEqual(try ledger.exportPayload(), privateList)
        await ledger.editShop(key: "pick", shopID: shopID) { try $0.setChecked(lineID: lineID, checked: true) }

        // Leave store mode. A separate Pantry editor captures and commits a new dated receipt.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let store = try ComparisonStore(url: root.appendingPathComponent("pantry.sqlite"), inventoryEnabled: true)
        cleanup.track(store)
        let token = try await store.inventorySourceToken()
        _ = try await store.commitInventory(.init(workspaceID: store.workspaceID, operationID: UUID(), expectedRevision: 0,
            request: Data([1]), mode: .activate, sourceToken: token), at: now)
        let repo = PantryRepository(store: store, aliasPersonaID: access.localActorID, authorize: { true })
        cleanup.track(repo)
        let pantry = PantryModel(repository: repo, clock: { now })
        await pantry.load()
        let printed = "Black beans USD 2.41"
        let source = SourceMediaRecord(id: UUID(), target: .init(workspaceID: store.workspaceID,
            containerID: UUID(), objectID: UUID(), revision: 1, kind: .receiptEvidence),
            originalText: printed, reviewedLabel: "Mercado", imageJPEG: nil, barcode: nil,
            receiptLines: [.init(originalText: printed)], capturedAt: now)
        var draft = try ReceiptImportDraft(source: source, now: now)
        draft.tracksPutaway = true
        draft.purchaseDate = now
        draft.dateConfirmed = true
        draft.reference = "SHOP-241"
        draft.lines[0].treatment = .eaten
        draft.lines[0].paid = "2.41"
        draft.receiptTotal = "2.41"
        let review = try await pantry.reviewReceipt(draft)
        try await pantry.saveReceipt(review)

        let reopened = PantryModel(repository: repo, clock: { now })
        await reopened.loadForReceiptComparison()
        let headers = try await reopened.reviewedReceiptHeaders(after: nil)
        let header = try XCTUnwrap(headers.first)
        XCTAssertTrue(reopened.permitsReceiptCopy(header))
        let rows = try await reopened.currentPurchaseDecisions(header, after: nil, expected: XCTUnwrap(reopened.snapshot?.state))
        let picked = try XCTUnwrap(WalkInReceiptBasis(shop: XCTUnwrap(ledger.shop)).picked.first)
        let resumed = try XCTUnwrap(ledger.requestScope(shopID: shopID, access: access, household: household))
        let restored = ledger.receiptRequests(in: resumed, access: access, household: household)
        XCTAssertEqual(restored, book)
        var split = ReceiptSplit(requests: restored, rows: rows, header: header)
        split.match(try XCTUnwrap(rows.first?.id), pick: picked)
        XCTAssertEqual(split.lines.first?.owners, ["Ana", "Luis"])
        XCTAssertNil(split.export(agreed: split))
        split.review(try XCTUnwrap(split.lines.first), as: .confirmed)
        XCTAssertEqual(split.balance()?.totals.map(\.amount), [121, 120])
        XCTAssertNotNil(split.export(agreed: split))

        _ = await ledger.startShop(title: "Another list")
        XCTAssertFalse(ledger.hasReceiptRequests)
        ledger.setReceiptRequests(book, in: scope, access: access, household: household)
        XCTAssertFalse(ledger.hasReceiptRequests)
        await ledger.selectShop(shopID)
        ledger.setReceiptRequests(book, in: scope, access: access, household: household)
        XCTAssertFalse(ledger.hasReceiptRequests)
        let latest = try XCTUnwrap(ledger.requestScope(shopID: shopID, access: access, household: household))
        ledger.setReceiptRequests(book, in: latest, access: access, household: household)
        XCTAssertTrue(ledger.hasReceiptRequests)
        access.protect()
        XCTAssertNil(ledger.requestScope(shopID: shopID, access: access, household: household))
        XCTAssertEqual(ledger.receiptRequests(in: latest, access: access, household: household), ReceiptRequests())
        ledger.clearReceiptRequests()
        ledger.setReceiptRequests(book, in: latest, access: access, household: household)
        XCTAssertFalse(ledger.hasReceiptRequests)
    }
}
