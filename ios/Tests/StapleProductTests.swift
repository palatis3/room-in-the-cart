import CoreDomain
import HouseholdClient
import UIKit
import XCTest
@testable import RoomInTheCart

@MainActor
final class StapleProductTests: XCTestCase {
    private let actorID = UUID()
    private let workspace = UUID()

    private func scope(member: String = "shopper", workspace: UUID? = nil) -> StapleProduct.Scope {
        .init(workspace: workspace ?? self.workspace,
              adult: .init(actorID: actorID, subject: "account", householdID: "house", memberID: member, role: "shopper"))
    }

    private func sample(photo: Data? = nil, ask: Bool = true) -> StapleProduct {
        .init(scope: scope(), name: "Oat milk",
              preferred: .init(detail: "Blue carton", barcode: "036000291452", photo: photo),
              backup: .init(detail: "Green carton", barcode: "4006381333931"), ask: ask)
    }

    private func thumbnail() throws -> Data {
        let source = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 120))
            .jpegData(withCompressionQuality: 0.8) { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 180, height: 120))
            }
        return try PackageRowPhoto.makeThumbnail(ScanImageNormalizer.normalize(source))
    }

    func testSameNamedStapleOnNextTripKeepsBothChoicesWithoutChangingEitherList() throws {
        var first = ShoppingLedger(basis: .init(branch: "Market"))
        let next = ShoppingLedger()
        let line = try first.addManualLine(name: "Oat milk", quantity: nil, notes: "")
        try first.approveStaple(lineID: line, purpose: "Breakfast")
        var workspace = LedgerWorkspace(shops: [first, next], selectedShopID: next.id)
        let review = try XCTUnwrap(workspace.priorStaples(for: next.id).first)
        try workspace.applyStaple(review, choice: .needed, quantity: nil, at: Date())
        let pin = sample()
        let pins = StapleProducts(byName: [StapleProduct.key(pin.name): pin])
        XCTAssertEqual(pins["OAT  milk"], pin)
        for trip in workspace.shops {
            let row = try XCTUnwrap(trip.lines.first)
            XCTAssertEqual(pins[row.name], pin)
            XCTAssertNil(row.checkedAt)
            XCTAssertEqual(row.notes, trip.id == first.id ? "" : "Breakfast")
        }
        XCTAssertNil(pins["Milk"])
        XCTAssertNil(pins["Oat milk 2 L"])
        XCTAssertNil(pins["Oat milk without sugar"])
        XCTAssertNotEqual(StapleProduct.key("café"), StapleProduct.key("cafe"))
    }

    func testPhotoAndBarcodeRemainPrivateAcrossReopenAndAreErasedWithWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root)
        let pin = try sample(photo: thumbnail())
        try await store.changeStapleProduct(pin, replacing: nil) { true }
        let reopened = CaptureMediaStore(directory: root)
        let same = try await reopened.stapleProducts(in: scope()) { true }
        XCTAssertEqual(same, [pin])
        let other = try await reopened.stapleProducts(in: scope(member: "another")) { true }
        let elsewhere = try await reopened.stapleProducts(in: scope(workspace: UUID())) { true }
        XCTAssertTrue(other.isEmpty && elsewhere.isEmpty)
        let export = try await reopened.archiveListing(workspaceID: workspace) { true }
        XCTAssertTrue(export.records.isEmpty)
        try await reopened.eraseWorkspace(workspace)
        do {
            try await store.changeStapleProduct(pin, replacing: nil) { true }
            XCTFail("A retired workspace must stay empty")
        } catch { XCTAssertEqual(error as? ScanFailure, .retired) }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(files.contains { $0.hasPrefix("staple-products-") })
    }

    func testStaleEditLockAndUnpin() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root)
        let first = sample(), updated = sample(ask: false)
        try await store.changeStapleProduct(first, replacing: nil) { true }
        var checks = 0
        do {
            try await store.changeStapleProduct(updated, replacing: first) {
                checks += 1
                return checks == 1
            }
            XCTFail("A lock during save must restore the previous pin")
        } catch { XCTAssertEqual(error as? ScanFailure, .stale) }
        let restored = try await store.stapleProducts(in: scope()) { true }
        XCTAssertEqual(restored, [first])
        try await store.changeStapleProduct(updated, replacing: first) { true }
        do {
            try await store.changeStapleProduct(nil, replacing: first) { true }
            XCTFail("An older window must not remove an updated pin")
        } catch { XCTAssertEqual(error as? ScanFailure, .stale) }
        do {
            _ = try await store.stapleProducts(in: scope()) { false }
            XCTFail("Unauthorized read")
        } catch { XCTAssertEqual(error as? ScanFailure, .stale) }
        try await store.changeStapleProduct(nil, replacing: updated) { true }
        let cleared = try await store.stapleProducts(in: scope()) { true }
        XCTAssertTrue(cleared.isEmpty)
    }

    func testRejectsInvalidBarcodesDuplicatePackagesAndDamagedImages() throws {
        let product = sample()
        XCTAssertNoThrow(try product.validate())
        let sameGTIN = StapleProduct.Choice(detail: "Other", barcode: "0036000291452")
        XCTAssertTrue(product.preferred.sameProduct(as: sameGTIN))
        XCTAssertThrowsError(try StapleProduct(scope: scope(), name: "Milk", preferred: product.preferred,
                                              backup: sameGTIN, ask: true).validate())
        XCTAssertThrowsError(try StapleProduct.Choice(detail: "Blue carton", barcode: "036000291453").validate())
        XCTAssertThrowsError(try StapleProduct.Choice(detail: "Blue carton", photo: Data([1])).validate())
        XCTAssertThrowsError(try StapleProduct.Choice(detail: " ").validate())
        let imageOnly = StapleProduct(scope: scope(), name: "Milk", preferred: .init(detail: "Milk", photo: try thumbnail()),
                                       backup: nil, ask: false)
        XCTAssertNoThrow(try imageOnly.validate())
    }

    func testHelperCanReviewOnlyWordingAndFlagSpecificItemWithProposalPermission() throws {
        let product = try sample(photo: thumbnail())
        let instruction = product.instruction(language: "en")
        XCTAssertTrue(instruction.action.contains(product.preferred.label))
        XCTAssertTrue(instruction.action.contains(try XCTUnwrap(product.backup).label))
        XCTAssertTrue(instruction.action.contains("Ask before replacing"))
        XCTAssertFalse(sample(ask: false).instruction(language: "en").action.contains("Ask before replacing"))
        let json = try JSONEncoder().encode(instruction)
        let text = String(decoding: json, as: UTF8.self)
        XCTAssertFalse(text.contains(product.scope.owner))
        XCTAssertFalse(text.contains(try XCTUnwrap(product.preferred.photo).base64EncodedString()))
        func helper(_ canPropose: Bool) throws -> HelperView {
            let fields: [String: Any] = [
                "grantId": "scope", "shopId": "trip", "revision": 4, "asOf": "2026-12-15", "expiresAt": "2026-12-16",
                "canPropose": canPropose, "mode": canPropose ? "edit" : "read", "language": "en",
                "shopLabel": "Store", "items": [try JSONSerialization.jsonObject(with: json)]
            ]
            return try JSONDecoder().decode(HelperView.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let editor = try helper(true)
        let wording = try XCTUnwrap(StapleProductMismatch.wording(for: editor, index: 0, detail: "  Red cap  "))
        XCTAssertTrue(wording.contains("1. Oat milk"))
        XCTAssertTrue(wording.hasSuffix("Red cap"))
        XCTAssertNil(StapleProductMismatch.wording(for: editor, index: 1, detail: ""))
        XCTAssertNil(StapleProductMismatch.wording(for: try helper(false), index: 0, detail: ""))
    }
}
