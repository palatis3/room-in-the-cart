import PDFKit
import RecordArchive
import UIKit
import XCTest
@testable import RoomInTheCart

final class FamilyCookbookTests: XCTestCase {
    @MainActor func testTitleOnlyCardMakesRoomForHandwritingWithoutInventingInstructions() throws {
        var card = CookbookCard(id: "handwritten", recipe: ImportedRecipe(title: "Pozole de la abuela"))
        card.chapter = "Domingos"
        let document = try XCTUnwrap(PDFDocument(data: FamilyCookbookPDF.render([card])))
        XCTAssertEqual(document.pageCount, 1)
        let text = try XCTUnwrap(document.page(at: 0)?.string)
        for label in ["Pozole de la abuela", "Domingos", "Ingredients", "Ingredientes", "Method", "Preparación"] {
            XCTAssertTrue(text.contains(label), text)
        }
        XCTAssertFalse(text.contains("1. "))
        card.translation = "A full recipe supplied by the cook"
        XCTAssertFalse(card.needsWritingSpace)
    }

    @MainActor func testOneBilingualCardReopensWithChosenWordsAndPhotoWithoutPrivateFields() async throws {
        var recipe = ImportedRecipe(title: "Pozole", yieldText: "4 porciones", ingredients: ["2 limones"],
            steps: ["Servir caliente."], sourceURL: "https://example.org/private-link", notes: "private-note")
        recipe.filing = [.init(source: "family-folder", category: "private-category")]
        let original = recipe
        var card = CookbookCard(id: "private-id", recipe: recipe)
        card.chapter = "Domingos"
        card.note = "Gracias, abuela"
        card.translation = "Serve hot."
        let plain = try FamilyCookbookPDF.render([card])
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image { renderer in
            UIColor.red.setFill()
            renderer.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
        }
        card.photo = try ScanImageNormalizer.normalize(XCTUnwrap(photo.pngData()))
        try ScanImageNormalizer.validateReference(XCTUnwrap(card.photo))
        let bytes = try FamilyCookbookPDF.render([card])
        var preview = try CookbookReview(bytes: bytes, authorize: { true })
        XCTAssertEqual(preview.document.pageCount, 1)
        XCTAssertNil(preview.share)
        preview.approve(0)
        XCTAssertNil(preview.share)
        preview.hasPermission = true
        let share = try XCTUnwrap(preview.share)
        let exported = try await share.export()
        XCTAssertEqual(bytes, exported)
        let document = try XCTUnwrap(PDFDocument(data: exported))
        let text = try XCTUnwrap(document.string)
        for included in ["Pozole", "4 porciones", "2 limones", "Ingredients", "Ingredientes", "Servir caliente.",
                         "Domingos", "Gracias, abuela", "Serve hot."] {
            XCTAssertTrue(text.contains(included), text)
        }
        for excluded in ["private-id", "private-link", "private-note", "private-category", "family-folder"] {
            XCTAssertFalse(text.contains(excluded))
        }
        let size = CGSize(width: 306, height: 396)
        let withPhoto = try XCTUnwrap(document.page(at: 0)?.thumbnail(of: size, for: .mediaBox).pngData())
        let without = try XCTUnwrap(PDFDocument(data: plain)?.page(at: 0)?.thumbnail(of: size, for: .mediaBox).pngData())
        XCTAssertNotEqual(withPhoto, without)
        XCTAssertEqual(recipe, original)
    }

    @MainActor func testEveryContinuationPageNeedsApprovalAndChangingTheBookRestartsReview() throws {
        var first = CookbookCard(id: "a", recipe: ImportedRecipe(title: "Arroz",
            steps: (1...100).map { "Stir the rice until the broth is absorbed. Step \($0)" } + ["Last spoonful"]))
        first.chapter = "Sunday"
        var second = CookbookCard(id: "b", recipe: ImportedRecipe(title: "Lemonade"))
        second.chapter = "Drinks"
        var third = CookbookCard(id: "c", recipe: ImportedRecipe(title: "Frijoles"))
        third.chapter = "Sunday"
        let cards = [first, second, third]
        XCTAssertEqual(FamilyCookbookPDF.ordered(cards).map(\.id), ["a", "c", "b"])
        var preview = try CookbookReview(bytes: FamilyCookbookPDF.render(cards), authorize: { true })
        let count = preview.document.pageCount
        XCTAssertGreaterThan(count, 3)
        XCTAssertTrue(preview.document.page(at: count - 3)?.string?.contains("Last spoonful") == true)
        XCTAssertTrue(preview.document.page(at: count - 2)?.string?.contains("Frijoles") == true)
        XCTAssertTrue(preview.document.page(at: count - 1)?.string?.contains("Lemonade") == true)
        preview.hasPermission = true
        for index in 1..<count { preview.approve(index) }
        preview.approve(1)
        preview.approve(-1)
        preview.approve(count)
        XCTAssertNil(preview.share)
        preview.approve(0)
        XCTAssertNotNil(preview.share)
        preview.hasPermission = false
        XCTAssertNil(preview.share)
        let changed = try CookbookReview(bytes: FamilyCookbookPDF.render([third]), authorize: { true })
        XCTAssertFalse(changed.hasPermission)
        XCTAssertTrue(changed.approved.isEmpty)
        XCTAssertNil(changed.share)
        XCTAssertFalse(try XCTUnwrap(changed.document.string).contains("Lemonade"))
        XCTAssertThrowsError(try FamilyCookbookPDF.render([]))
        XCTAssertThrowsError(try FamilyCookbookPDF.render([third, third]))
    }

    @MainActor func testLosingLibraryAccessRevokesAnAlreadyApprovedShare() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = try RecoveryRegistry(url: root.appendingPathComponent("registry.json"))
        let recipe = ImportedRecipe(title: "Mole")
        let record = try recipe.archiveRecord(origin: "recipe-library-v1")
        let envelope = try ArchiveCodec.make(records: [record], kind: .personalRecovery, origin: record.origin, revision: record.revision)
        let commit = try await registry.apply(registry.review(envelope))
        let model = RecordsToolsModel(registry: registry, snapshot: { .init() },
                                      validateNativePayload: { _ in }, openRecovered: { _ in })
        await model.refresh()
        let access = try await model.cookbookAccess(for: commit.records)
        let data = try FamilyCookbookPDF.render([CookbookCard(id: "local", recipe: recipe)])
        var preview = try CookbookReview(bytes: data, authorize: access)
        preview.hasPermission = true
        preview.approve(0)
        let approved = try XCTUnwrap(preview.share)
        model.invalidateForSourceErasure()
        XCTAssertNil(preview.share)
        do {
            _ = try await approved.export()
            XCTFail("Stale cookbook was still transferable")
        } catch ArchiveError.staleReview {}
    }
}
