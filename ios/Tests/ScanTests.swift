import XCTest
import UIKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreImage
import CoreDomain
@testable import RoomInTheCart

final class ScanParsingTests: XCTestCase {
    func testGTINCheckDigitDoesNotConferProductIdentity() {
        XCTAssertTrue(CapturedBarcode(symbology: "EAN13", value: "4006381333931").validGTIN)
        XCTAssertTrue(CapturedBarcode(symbology: "UPC", value: "036000291452").validGTIN)
        XCTAssertFalse(CapturedBarcode(symbology: "EAN13", value: "4006381333932").validGTIN)
        XCTAssertFalse(CapturedBarcode(symbology: "QR", value: "https://example.com").validGTIN)
        XCTAssertNil(CapturedBarcode(symbology: "QR", value: "3017620422003").catalogGTIN)
        XCTAssertFalse(CapturedBarcode(symbology: "EAN13", value: "４００６３８１３３３９３１").validGTIN)
    }
    func testReceiptLinesKeepPrintedTextAndUnknownAmounts() throws {
        let rows = try ScanLimits.receiptLines("2 x rice  $5.?0\nTOTAL 18.00\nTARJETA")
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0].originalText, "2 x rice  $5.?0")
        XCTAssertTrue(rows.allSatisfy { $0.quantityNote.isEmpty && $0.priceNote.isEmpty })
        XCTAssertEqual(rows[2].reviewedText, "TARJETA")
    }
    func testImageNormalizationStripsLocationAndRejectsUnsupportedBytes() throws {
        let data = try image()
        let normalized = try ScanImageNormalizer.normalize(data)
        try ScanImageNormalizer.validateReference(normalized)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(normalized as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertLessThanOrEqual(normalized.count, ScanLimits.maximumReferenceBytes)
        XCTAssertThrowsError(try ScanImageNormalizer.normalize(Data("<svg/>".utf8)))
        XCTAssertThrowsError(try ScanImageNormalizer.normalize(Data(repeating: 0, count: CaptureLimits.imageBytes + 1)))
    }
    func testSelectedFileReadRejectsOversizeAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("photo.jpg"), link = root.appendingPathComponent("link.jpg")
        let data = try image(); try data.write(to: file)
        XCTAssertEqual(try SelectedPhotoTransfer.boundedData(file), data)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try SelectedPhotoTransfer.boundedData(link))
        try Data(repeating: 0, count: CaptureLimits.imageBytes + 1).write(to: file)
        XCTAssertThrowsError(try SelectedPhotoTransfer.boundedData(file)) {
            XCTAssertEqual($0 as? ScanFailure, .tooLarge)
        }
    }
    func testSelectedPhotoReplacedByLinkRejectsUnselectedBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let selected = root.appendingPathComponent("selected.jpg")
        let other = root.appendingPathComponent("other.jpg")
        try Data("first".utf8).write(to: selected)
        try Data("other".utf8).write(to: other)
        let cached = try selected.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        XCTAssertEqual(cached.isRegularFile, true)
        try FileManager.default.removeItem(at: selected)
        try FileManager.default.createSymbolicLink(at: selected, withDestinationURL: other)
        XCTAssertThrowsError(try SelectedPhotoTransfer.boundedData(selected)) {
            XCTAssertEqual($0 as? ScanFailure, .invalidImage)
        }
    }
    func testRealVisionFindsCodeWithoutInventingAProduct() async throws {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("4006381333931".utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let input = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let cg = try XCTUnwrap(CIContext().createCGImage(input, from: input.extent))
        let data = NSMutableData(); let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, cg, nil); XCTAssertTrue(CGImageDestinationFinalize(output))
        let scanned = try await OnDeviceScanService().scan(data as Data)
        XCTAssertTrue(scanned.barcodes.contains { $0.value == "4006381333931" })
        XCTAssertEqual(scanned.originalImageData, data as Data)
        XCTAssertFalse(scanned.referenceJPEG.isEmpty)
    }
}

@MainActor final class ScanMediaStoreTests: XCTestCase {
    func testExactReplayAndCurrentNamespaceAndTargetBinding() async throws {
        let root = location(); defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root), record = try record()
        let reference = try await store.save(record, authorize: { true })
        let replay = try await store.save(record, authorize: { true }); XCTAssertEqual(replay, reference)
        let value = try await store.read(reference, target: record.target, authorize: { true })
        XCTAssertEqual(value, record)
        let foreign = CaptureTarget(workspaceID: UUID(), containerID: record.target.containerID, objectID: record.target.objectID, revision: 0, kind: .packageReference)
        await fails { _ = try await store.read(reference, target: foreign, authorize: { true }) }
        let other = CaptureTarget(workspaceID: record.target.workspaceID, containerID: record.target.containerID, objectID: UUID(), revision: 0, kind: .packageReference)
        await fails { _ = try await store.read(reference, target: other, authorize: { true }) }
        await fails { _ = try await store.read(reference, target: record.target, authorize: { false }) }
        let changed = SourceMediaRecord(id: record.id, target: record.target, originalText: record.originalText, reviewedLabel: "Changed", imageJPEG: record.imageJPEG, barcode: nil, receiptLines: [], capturedAt: record.capturedAt)
        await fails { _ = try await store.save(changed, authorize: { true }) }
    }
    func testErasureAndRemovalRejectLateCallbacksAfterRestart() async throws {
        let root = location(); defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root), record = try record()
        let ref = try await store.save(record, authorize: { true })
        try await store.remove(ref, target: record.target, authorize: { true })
        await fails { _ = try await CaptureMediaStore(directory: root).save(record, authorize: { true }) }
        let next = try self.record(target: record.target)
        _ = try await store.save(next, authorize: { true })
        try await store.eraseWorkspace(record.target.workspaceID)
        let reopened = CaptureMediaStore(directory: root)
        await fails { _ = try await reopened.save(next, authorize: { true }) }
        await fails { _ = try await reopened.read(next.reference, target: next.target, authorize: { true }) }
    }
    func testPickupRecordErasurePreservesOtherJourneys() async throws {
        let root = location(); defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root), workspace = UUID()
        let one = try record(target: .init(workspaceID: workspace, containerID: UUID(), objectID: UUID(), revision: 0, kind: .receiptEvidence))
        let two = try record(target: .init(workspaceID: workspace, containerID: UUID(), objectID: UUID(), revision: 0, kind: .receiptEvidence))
        _ = try await store.save(one, authorize: { true }); _ = try await store.save(two, authorize: { true })
        try await store.erasePickupRecord(workspaceID: workspace, recordID: one.target.containerID)
        await fails { _ = try await store.save(one, authorize: { true }) }
        let remaining = try await store.read(two.reference, target: two.target, authorize: { true }); XCTAssertEqual(remaining, two)
    }
    func testScopeInvalidationDuringSaveLeavesNoNewEvidence() async throws {
        let root = location(); defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root), record = try record()
        let probe = AuthorizationProbe()
        await fails { _ = try await store.save(record, authorize: { probe.next() }) }
        let values = try await store.list(target: record.target, authorize: { true })
        XCTAssertTrue(values.isEmpty)
    }
    func testPersistedImageCountBoundAndNoAutomaticEviction() async throws {
        let root = location(); defer { try? FileManager.default.removeItem(at: root) }
        let store = CaptureMediaStore(directory: root), first = try record()
        for _ in 0..<ScanLimits.maximumWorkspaceRecords { _ = try await store.save(try record(target: first.target), authorize: { true }) }
        await fails { _ = try await store.save(try self.record(target: first.target), authorize: { true }) }
        let values = try await store.list(target: first.target, authorize: { true })
        XCTAssertEqual(values.count, ScanLimits.maximumWorkspaceRecords)
    }
    func testSymlinkEvidenceFileCannotEscapeStore() async throws {
        let root = location(), outside = location(); defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
        let store = CaptureMediaStore(directory: root), record = try record()
        let reference = try await store.save(record, authorize: { true })
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]).first { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true })
        let file = folder.appendingPathComponent(record.id.uuidString.lowercased() + ".json")
        let bytes = try Data(contentsOf: file); try bytes.write(to: outside); try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        await fails { _ = try await store.read(reference, target: record.target, authorize: { true }) }
        XCTAssertEqual(try Data(contentsOf: outside), bytes)
    }
    func testDEBUGStoreIsolation() {
        let base = location()
        let normal = CaptureMediaStore.defaultDirectory(applicationSupport: base, arguments: [])
        let ui = CaptureMediaStore.defaultDirectory(applicationSupport: base, arguments: ["--ui-testing", "--reset-test-workspace"])
        #if DEBUG
        XCTAssertNotEqual(normal, ui); XCTAssertTrue(ui.path.contains("/UITestWorkspace/"))
        #else
        XCTAssertEqual(normal, ui)
        #endif
    }
    private func location() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func record(target: CaptureTarget? = nil) throws -> SourceMediaRecord {
        .init(id: UUID(), target: target ?? .init(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 1, kind: .packageReference), originalText: "2 tortillas", reviewedLabel: "Tortillas", imageJPEG: try ScanImageNormalizer.normalize(image()), barcode: nil, receiptLines: [], capturedAt: Date(timeIntervalSince1970: 123))
    }
    private func fails(_ work: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await work(); XCTFail("Expected rejection", file: file, line: line) } catch {}
    }
}
@MainActor private final class AuthorizationProbe { private var count = 0; func next() -> Bool { count += 1; return count == 1 } }
private func image() throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let data = NSMutableData(); let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), [kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12.3, kCGImagePropertyGPSLongitude: 45.6]] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(output)); return data as Data
}

final class RecipeCaptureAdapterTests: XCTestCase {
    @MainActor func testSpanishRecipeScreenshotYieldsOrderedEditableInstructionsOnDevice() async throws {
        let words = ["Sopa de tomate", "Rinde: 2", "Ingredientes", "2 tomates", "Instrucciones",
                     "Corta los tomates.", "Hierve el agua."]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 850, height: 620), format: format)
        let png = renderer.pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 850, height: 620))
            for (index, line) in words.enumerated() {
                (line as NSString).draw(at: CGPoint(x: 42, y: 35 + index * 80),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 42), .foregroundColor: UIColor.black])
            }
        }
        let source = try await OnDeviceScanService().scan(png)
        let draft = try RecipeOCRParser.draft(source.originalText)
        XCTAssertEqual(draft.title.lowercased(), "sopa de tomate")
        XCTAssertEqual(draft.servings, "2")
        XCTAssertTrue(draft.ingredientText.contains("tomates"))
        XCTAssertEqual(draft.instructionLines.count, 2)
        XCTAssertTrue(draft.instructionLines.first?.lowercased().contains("corta") == true)
        XCTAssertTrue(draft.instructionLines.last?.lowercased().contains("hierve") == true)
        XCTAssertFalse(draft.confirmed)
    }

    func testBilingualHeadingsSeparateIngredientsAndInstructions() throws {
        let draft = try RecipeOCRParser.draft("Tacos\nRinde: 4\nIngredientes\n2 paquetes de 6 tortillas\nPreparación\nCaliente las tortillas\n")
        XCTAssertEqual(draft.title, "Tacos"); XCTAssertEqual(draft.servings, "4")
        XCTAssertEqual(draft.ingredientText, "2 paquetes de 6 tortillas")
        XCTAssertEqual(draft.notes, "Caliente las tortillas"); XCTAssertTrue(draft.useInstructionLines); XCTAssertFalse(draft.confirmed)
        let unstructured = try RecipeOCRParser.draft("Dinner\n2 apples\nBake for 20 minutes")
        XCTAssertTrue(unstructured.servings.isEmpty); XCTAssertTrue(unstructured.ingredientText.isEmpty)
        XCTAssertTrue(unstructured.unclassifiedText.contains("Bake"))
    }
    func testYieldSuggestionsPreserveMixedServingsAndInstructionText() throws {
        let draft = try RecipeOCRParser.draft("Guiso\nRinde: 2 1/2 porciones\nIngredientes\n2 papas\nPreparación\nServings: 1")
        XCTAssertEqual(draft.servings, "2 1/2")
        XCTAssertEqual(draft.notes, "Servings: 1")
        XCTAssertEqual(draft.ingredientText, "2 papas")
        XCTAssertFalse(draft.confirmed)

        let ambiguous = try RecipeOCRParser.draft("Soup\nServes 2 to 4\nIngredients\n1 carrot")
        XCTAssertTrue(ambiguous.servings.isEmpty)
        XCTAssertEqual(ambiguous.unclassifiedText, "Serves 2 to 4")

        let named = try RecipeOCRParser.draft("Servings of Sunshine\nServes 4\nIngredients\n2 oranges")
        XCTAssertEqual(named.title, "Servings of Sunshine")
        XCTAssertEqual(named.servings, "4")

        let alternatives = try RecipeOCRParser.draft("Soup\nServes 2\nYield: 4 servings\nIngredients\n1 carrot")
        XCTAssertTrue(alternatives.servings.isEmpty)
        XCTAssertEqual(alternatives.unclassifiedText, "Serves 2\nYield: 4 servings")
    }

    func testReviewedRecipeKeepsOriginalSeparateAndDoesNotChooseAMeal() throws {
        let original = "Tacos\nServes 4\nIngredients\n2 packs of 6 wraps\nInstructions\nWarm wraps"
        var draft = try RecipeOCRParser.draft(original)
        draft.title = "Family tacos"; draft.notes = "Our own method"; draft.sourceURL = "https://example.com/old-recipe"
        draft.stepEdits.apply(RecipeStep("Our own method", ingredientIndices: [0], suggestedTimerMinutes: 3),
                              at: 0, instructions: draft.instructionLines, ingredients: draft.ingredientLines)
        draft.confirmed = true
        var row = try XCTUnwrap(StructuredCaptureParser.lines(draft.ingredientText, destination: "Recipe").first)
        row.confirmed = true
        let line = try XCTUnwrap(row.reviewed(expectedDestination: "Recipe"))
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 0, kind: .recipeSource)
        let captured = UUID()
        let template = try draft.template(captureID: captured, target: target, originalText: original, kind: .photoOCR, hasImage: true, reviewedIngredients: [line])
        XCTAssertEqual(template.id, target.objectID); XCTAssertEqual(template.title, "Family tacos")
        XCTAssertEqual(template.notes, "Our own method"); XCTAssertEqual(template.sourceEvidence?.originalText, original)
        XCTAssertEqual(template.recipeSteps?.map(\.instruction), ["Our own method"])
        XCTAssertEqual(template.recipeSteps?.first?.ingredientIndices, [0])
        XCTAssertEqual(template.recipeSteps?.first?.suggestedTimerMinutes, 3)
        draft.useInstructionLines = false
        XCTAssertFalse(draft.confirmed)
        draft.confirmed = true
        let notesOnly = try draft.template(captureID: captured, target: target, originalText: original,
            kind: .photoOCR, hasImage: true, reviewedIngredients: [line])
        XCTAssertNil(notesOnly.recipeSteps)
        XCTAssertEqual(notesOnly.notes, "Our own method")
        XCTAssertEqual(template.sourceEvidence?.localMediaID(in: .activeNativeWorkspace(target.workspaceID)), captured)
        XCTAssertNil(template.sourceEvidence?.localMediaID(in: .importedOrRecovered))
        XCTAssertEqual(template.ingredients.first?.quantity?.amount.description, "12")
        let workspace = LedgerWorkspace()
        XCTAssertTrue(workspace.shops.isEmpty); XCTAssertTrue(workspace.mealTemplates.isEmpty)
    }
    func testUnknownServingsAndUnreviewedRowsRequireCorrection() throws {
        var draft = RecipeCaptureDraft(); draft.title = "Rice"; draft.confirmed = true
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 0, kind: .recipeSource)
        let row = CaptureImportLine(originalText: "rice", name: "rice", unresolvedFields: [.negation])
        XCTAssertThrowsError(try draft.template(captureID: UUID(), target: target, originalText: "Rice", kind: .typed, hasImage: false, reviewedIngredients: [row]))
        draft.servings = "4"; draft.sourceURL = "file:///private/recipe"; draft.confirmed = true
        XCTAssertThrowsError(try draft.template(captureID: UUID(), target: target, originalText: "Rice", kind: .typed, hasImage: false, reviewedIngredients: [row]))
        draft.sourceURL = ""; draft.confirmed = true
        XCTAssertThrowsError(try draft.template(captureID: UUID(), target: target, originalText: "Rice", kind: .typed, hasImage: false, reviewedIngredients: [row]))
    }
}

@MainActor final class ScanModelTests: XCTestCase {
    func testSupplementalRecipeImageLineRemainsBoundToItsSourceAndReopensOnlyAfterReview() async throws {
        let jpeg = try ScanImageNormalizer.normalize(image())
        let original = "Tacos\nServes 4\nIngredients\n2 torti11as\nInstructions\nWarm gently"
        let source = ScannedSource(originalText: original, uncertainLines: ["2 torti11as"], originalImageData: jpeg, referenceJPEG: jpeg, barcodes: [])
        let model = ScanModel(service: FixedScan(source: source))
        model.stage(jpeg)
        let deadline = Date().addingTimeInterval(2)
        while model.busy, Date() < deadline { await Task.yield() }
        XCTAssertFalse(model.busy)
        model.acceptCandidate()
        let reading = try ReviewedImageWording(text: "2 tortillas", method: .assistedImage, cropDigest: Data(repeating: 8, count: 32))
        try model.applyRecipeImageReading(reading, line: 3, reviewedText: original, source: source)
        XCTAssertEqual(model.originalText, original)
        XCTAssertFalse(model.confirmed)
        XCTAssertEqual(try RecipeOCRParser.draft(model.text).ingredientText, "2 tortillas")
        XCTAssertThrowsError(try model.applyRecipeImageReading(reading, line: 3, reviewedText: original, source: source))
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 1, kind: .recipeSource)
        XCTAssertThrowsError(try model.reviewed(target: target, label: "Tacos", barcode: nil))
        model.confirmed = true
        let record = try model.reviewed(target: target, label: "Tacos", barcode: nil)
        let reopened = try RecordsMediaCodec.decode(RecordsMediaCodec.attachment(record))
        XCTAssertEqual(reopened.reviewedImageLines?[3], reading)
        XCTAssertEqual(reopened.originalText, original)
        XCTAssertEqual(reopened.reviewedText, model.text)
    }

    func testTypedFallbackAndExactlyOneReviewedCallback() throws {
        let model = ScanModel(text: "Package notes")
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 0, kind: .packageReference)
        model.confirmed = true
        let record = try model.reviewed(target: target, label: "Rice", barcode: nil)
        XCTAssertEqual(record.originalText, "Package notes"); XCTAssertNil(record.imageJPEG)
        XCTAssertThrowsError(try model.reviewed(target: target, label: "Rice", barcode: nil))
    }
    func testPasteKeepsOriginalAfterUserCorrection() throws {
        let model = ScanModel(); model.paste(["rize"]); model.text = "rice"; model.confirmed = true
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 0, kind: .packageReference)
        let record = try model.reviewed(target: target, label: "Rice", barcode: nil)
        XCTAssertEqual(record.originalText, "rize"); XCTAssertEqual(model.source, .paste)
        let attachment = try RecordsMediaCodec.attachment(record)
        let reopened = try RecordsMediaCodec.decode(attachment)
        XCTAssertEqual(reopened.reviewedText, "rice")
        XCTAssertEqual(reopened.originalText, "rize")
    }
    func testRejectedPastePreservesCurrentReviewAndValidPasteClearsTheFailure() {
        let model = ScanModel(text: "Receipt from Tuesday")
        model.confirmed = true
        XCTAssertFalse(model.paste([String(repeating: "x", count: 20_001)]))
        XCTAssertEqual(model.failure, .tooLarge)
        XCTAssertEqual(model.text, "Receipt from Tuesday")
        XCTAssertTrue(model.confirmed)
        XCTAssertEqual(model.source, .typed)

        XCTAssertTrue(model.paste(["Rice", "Beans"]))
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.originalText, "Rice\nBeans")
        XCTAssertFalse(model.confirmed)
        XCTAssertEqual(model.source, .paste)
    }
    func testRepeatAndBlankReceiptPastesPreservePhotoSourceAndReviewedEdits() async throws {
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 1, kind: .receiptEvidence)
        let data = try image()
        let scanned = ScannedSource(originalText: "Frijoles 20", uncertainLines: [], originalImageData: data, referenceJPEG: data, barcodes: [])
        let model = ScanModel(service: FixedScan(source: scanned))
        model.stage(data)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.candidate == nil, ContinuousClock.now < deadline { await Task.yield() }
        _ = try XCTUnwrap(model.candidate)
        model.acceptCandidate()
        model.text = "Frijoles MXN 20"
        model.confirmed = true
        for copied in [scanned.originalText, model.text] {
            XCTAssertEqual(model.reviewReceiptPaste([copied], target: target, hasReviewedLines: true), .unchanged)
        }
        XCTAssertEqual(model.reviewReceiptPaste([" ", "\n"], target: target, hasReviewedLines: true), .blank)
        XCTAssertEqual(model.reviewReceiptPaste([String(repeating: "é", count: 10_001)], target: target, hasReviewedLines: true), .unavailable)
        XCTAssertEqual(model.text, "Frijoles MXN 20")
        XCTAssertEqual(model.accepted, scanned)
        XCTAssertEqual(model.source, .photoOCR)
        XCTAssertTrue(model.confirmed)
        guard case .replace(let id) = model.reviewReceiptPaste(["Arroz"], target: target, hasReviewedLines: true) else {
            return XCTFail("Replacing the photo must require a decision")
        }
        model.cancelReceiptReplacement()
        XCTAssertFalse(model.replaceReceiptText(id, target: target))
        XCTAssertEqual(model.accepted, scanned)
        XCTAssertTrue(model.confirmed)
        let edit = try XCTUnwrap(model.beginReceiptEdit(target: target))
        XCTAssertEqual(model.finishReceiptEdit(edit, target: target, text: " "), .blank)
        XCTAssertEqual(model.accepted, scanned)
        model.cancelReceiptReplacement()
        XCTAssertEqual(model.finishReceiptEdit(edit, target: target, text: "New oranges"), .unavailable)
        XCTAssertTrue(model.confirmed)
        let approved = try XCTUnwrap(model.beginReceiptEdit(target: target))
        XCTAssertEqual(model.finishReceiptEdit(approved, target: target, text: "New oranges"), .applied)
        XCTAssertNil(model.accepted)
        XCTAssertEqual(model.originalText, "New oranges")
        XCTAssertEqual(model.source, .typed)
        XCTAssertFalse(model.confirmed)
        XCTAssertEqual(model.finishReceiptEdit(approved, target: target, text: "Duplicate"), .unavailable)
    }
    func testReceiptPasteReplacementIsBoundToTheReviewedDraftAndCanApplyOnlyOnce() {
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 1, kind: .receiptEvidence)
        let changed = CaptureTarget(workspaceID: target.workspaceID, containerID: target.containerID, objectID: target.objectID, revision: 2, kind: .receiptEvidence)
        let model = ScanModel()
        XCTAssertEqual(model.reviewReceiptPaste(["Kale", "Wine"], target: target, hasReviewedLines: false), .applied)
        func proposal() -> UUID {
            guard case .replace(let id) = model.reviewReceiptPaste(["Rice"], target: target, hasReviewedLines: true) else {
                XCTFail("Existing lines should be preserved pending confirmation")
                return UUID()
            }
            return id
        }
        let obsolete = proposal()
        XCTAssertFalse(model.replaceReceiptText(obsolete, target: changed))
        XCTAssertFalse(model.replaceReceiptText(obsolete, target: target))
        XCTAssertEqual(model.text, "Kale\nWine")
        let beforeEdit = proposal()
        model.text = "Kale\nWine 3.20"
        XCTAssertFalse(model.replaceReceiptText(beforeEdit, target: target))
        let id = proposal()
        XCTAssertTrue(model.replaceReceiptText(id, target: target))
        XCTAssertFalse(model.replaceReceiptText(id, target: target))
        XCTAssertEqual(model.originalText, "Rice")
        XCTAssertEqual(model.source, .paste)
        guard case .replace(let beforeClosing) = model.reviewReceiptPaste(["Beans"], target: target, hasReviewedLines: false) else {
            return XCTFail("The current receipt must be preserved")
        }
        model.close()
        XCTAssertFalse(model.replaceReceiptText(beforeClosing, target: target))
        XCTAssertTrue(model.text.isEmpty)
    }
    func testRevokingPhotoConsentRejectsLateResultAndKeepsTyping() async throws {
        let service = HeldScan(), model = ScanModel(text: "Keep typed", service: service)
        model.stage(try image())
        let deadline = Date().addingTimeInterval(2)
        while !(await service.waiting), Date() < deadline { await Task.yield() }
        let waiting = await service.waiting; XCTAssertTrue(waiting)
        model.revokePhotoConsent()
        await service.complete(ScannedSource(originalText: "Late photo", uncertainLines: [], originalImageData: Data(), referenceJPEG: Data(), barcodes: []))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertFalse(model.closed); XCTAssertFalse(model.busy)
        XCTAssertNil(model.candidate); XCTAssertNil(model.accepted); XCTAssertEqual(model.text, "Keep typed")
        model.confirmed = true
        let target = CaptureTarget(workspaceID: UUID(), containerID: UUID(), objectID: UUID(), revision: 0, kind: .packageReference)
        XCTAssertNil(try model.reviewed(target: target, label: "Rice", barcode: nil).imageJPEG)
    }
    func testRevokingAcceptedPhotosRestoresTheEarlierTypedOrPastedDraft() async throws {
        let data = try image()
        let scanned = ScannedSource(originalText: "Recognized package wording", uncertainLines: [],
            originalImageData: data, referenceJPEG: data, barcodes: [])
        for source in [CaptureSource.typed, .paste] {
            let model = ScanModel(service: FixedScan(source: scanned))
            if source == .paste { model.paste(["Original pasted wording"]) }
            model.text = "Reviewed manual draft"
            for _ in 0..<2 {
                model.stage(data)
                let deadline = ContinuousClock.now + .seconds(2)
                while model.candidate == nil, ContinuousClock.now < deadline { await Task.yield() }
                _ = try XCTUnwrap(model.candidate)
                model.acceptCandidate()
                model.text = "Edited photo wording"
            }

            model.revokePhotoConsent()

            XCTAssertNil(model.accepted)
            XCTAssertNil(model.candidate)
            XCTAssertEqual(model.source, source)
            XCTAssertEqual(model.text, "Reviewed manual draft")
            XCTAssertEqual(model.originalText, source == .paste ? "Original pasted wording" : "Reviewed manual draft")
        }
    }
    func testLatePhotoCompletionCannotRestoreClosedSource() async throws {
        let service = HeldScan(), model = ScanModel(text: "Keep typed", service: service)
        model.stage(try image())
        let deadline = Date().addingTimeInterval(2)
        while !(await service.waiting), Date() < deadline { await Task.yield() }
        let waiting = await service.waiting; XCTAssertTrue(waiting)
        model.close()
        await service.complete(ScannedSource(originalText: "Late photo", uncertainLines: [], originalImageData: Data(), referenceJPEG: Data(), barcodes: []))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertTrue(model.closed); XCTAssertNil(model.candidate); XCTAssertNil(model.accepted); XCTAssertTrue(model.text.isEmpty)
    }
}
private struct FixedScan: LocalScanService {
    let source: ScannedSource
    func scan(_ data: Data) async throws -> ScannedSource { source }
}
private actor HeldScan: LocalScanService {
    private var continuation: CheckedContinuation<ScannedSource, Error>?
    var waiting: Bool { continuation != nil }
    func scan(_ data: Data) async throws -> ScannedSource { try await withCheckedThrowingContinuation { continuation = $0 } }
    func complete(_ source: ScannedSource) { continuation?.resume(returning: source); continuation = nil }
}
