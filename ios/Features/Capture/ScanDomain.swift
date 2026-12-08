import CoreDomain
import Foundation

/// A local evidence address. It conveys no role, payment, arrival or meal authority.
struct CaptureTarget: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case packageReference, recipeSource, receiptEvidence }
    let workspaceID: UUID
    let containerID: UUID
    let objectID: UUID
    let revision: Int64
    let kind: Kind
    func sameObject(as other: Self) -> Bool {
        workspaceID == other.workspaceID && containerID == other.containerID && objectID == other.objectID && kind == other.kind
    }
}
enum ScanKind: String, Sendable { case packageReference, barcode, recipe, receipt }
enum ScanFailure: Error, Equatable { case unavailable, permissionDenied, invalidImage, tooLarge, invalidText, needsReview, stale, retired, replay, storage }
typealias CapturedBarcode = InventoryPackageCode
extension CapturedBarcode {
    var validGTIN: Bool { packageGTIN != nil }
    func validate() throws {
        guard !symbology.isEmpty, symbology.utf8.count <= 64, !value.isEmpty, value.utf8.count <= 256,
              (gs1 != nil || !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })) else { throw ScanFailure.invalidText }
    }
}
struct ScannedSource: Equatable, Sendable {
    let originalText: String
    let uncertainLines: [String]
    let originalImageData: Data
    let referenceJPEG: Data
    let barcodes: [CapturedBarcode]
    var lineBounds: [CGRect] = []
    var wordReadings: [[ReceiptWordReading]] = []
}
/// Receipt rows are literal evidence only. These strings never become Money, ReceiptFragment or usable stock.
struct ScanReceiptLine: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let originalText: String
    var uncertainOCR: Bool?
    /// Exact wording from an isolated name/count/amount layout in the source image.
    var printedItemColumn: String?
    var documentLine: ReceiptAcquisition.DocumentLine?
    var linkedAmountLineID: UUID?
    /// Literal size in the intervening OCR cell of a reviewed three-column price link.
    var interveningPrintedSize: String?
    var reviewedText: String
    var quantityNote: String
    var priceNote: String
    init(id: UUID = UUID(), originalText: String, reviewedText: String? = nil, quantityNote: String = "", priceNote: String = "") {
        self.id = id; self.originalText = originalText; self.reviewedText = reviewedText ?? originalText
        self.quantityNote = quantityNote; self.priceNote = priceNote
    }
}
struct SourceMediaReference: Codable, Equatable, Sendable {
    let workspaceID: UUID
    let mediaID: UUID
}
struct SourceMediaRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let target: CaptureTarget
    let originalText: String
    var reviewedText: String? = nil
    let reviewedLabel: String
    let imageJPEG: Data?
    let barcode: CapturedBarcode?
    let receiptLines: [ScanReceiptLine]
    let capturedAt: Date
    var documentLayoutID: UUID? = nil
    var documentDigest: Data? = nil
    var firstSectionDigest: Data? = nil
    var reviewedImageLines: [Int: ReviewedImageWording]? = nil
    var reference: SourceMediaReference { .init(workspaceID: target.workspaceID, mediaID: id) }
    func validate() throws {
        guard target.revision >= 0, capturedAt.timeIntervalSinceReferenceDate.isFinite,
              !reviewedLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reviewedLabel.utf8.count <= 512, !reviewedLabel.contains("\0"),
              receiptLines.count <= 200, Set(receiptLines.map(\.id)).count == receiptLines.count else { throw ScanFailure.invalidText }
        if let reviewedImageLines {
            let lines = (reviewedText ?? originalText).components(separatedBy: "\n")
            guard target.kind == .recipeSource, imageJPEG != nil, reviewedImageLines.count <= CaptureLimits.lines else { throw ScanFailure.invalidText }
            for (index, reading) in reviewedImageLines {
                try reading.validate()
                guard lines.indices.contains(index), lines[index] == reading.text else { throw ScanFailure.invalidText }
            }
        }
        if let firstSectionDigest {
            guard firstSectionDigest.count == 32, documentDigest != nil, target.kind == .receiptEvidence,
                  receiptLines.allSatisfy({ $0.documentLine?.method == .imageOCR }) else { throw ScanFailure.invalidText }
        }
        if let documentDigest {
            guard documentDigest.count == 32, imageJPEG == nil, !receiptLines.isEmpty,
                  receiptLines.allSatisfy({ $0.documentLine != nil }) else { throw ScanFailure.invalidText }
            let positions = receiptLines.compactMap(\.documentLine)
            guard positions.allSatisfy({ (1...20).contains($0.page) && (1...200).contains($0.line) }),
                  Set(positions.map(\.ordinal)).count == positions.count else { throw ScanFailure.invalidText }
        } else if receiptLines.contains(where: { $0.documentLine != nil }) { throw ScanFailure.invalidText }
        let linesByID = Dictionary(uniqueKeysWithValues: receiptLines.map { ($0.id, $0) })
        var linkedAmountIDs: Set<UUID> = []
        for row in receiptLines {
            guard let linkedID = row.linkedAmountLineID else {
                guard row.interveningPrintedSize == nil else { throw ScanFailure.invalidText }
                continue
            }
            guard let amount = linesByID[linkedID], linkedAmountIDs.insert(linkedID).inserted,
                  amount.linkedAmountLineID == nil, let itemPlace = row.documentLine, let pricePlace = amount.documentLine,
                  itemPlace.method == .imageOCR || itemPlace.method == .pdfOCR,
                  itemPlace.method == pricePlace.method, itemPlace.stage == pricePlace.stage, itemPlace.stage != .order,
                  itemPlace.page == pricePlace.page,
                  row.uncertainOCR != true, amount.uncertainOCR != true, row.reviewedText == row.originalText,
                  row.priceNote == amount.originalText else { throw ScanFailure.invalidText }
            if ReceiptPrintedEvidence.isStandaloneAmount(amount.originalText) {
                guard ReceiptPrintedEvidence.canSuggestAmount(for: row.originalText)
                    || (row.interveningPrintedSize == nil && ReceiptPrintedEvidence.isNutritionDetail(row.originalText))
                else { throw ScanFailure.invalidText }
            } else {
                guard row.interveningPrintedSize == nil,
                      ReceiptPrintedEvidence.unmarkedColumnAmount(amount.originalText) != nil,
                      ReceiptPrintedEvidence.canSuggestUnmarkedColumnAmount(for: row.originalText)
                else { throw ScanFailure.invalidText }
            }
            let distance = abs(pricePlace.line - itemPlace.line)
            if let size = row.interveningPrintedSize {
                guard distance == 2, size.utf8.count <= 512, ReceiptPrintedEvidence.isStandaloneSize(size) else { throw ScanFailure.invalidText }
                let middle = min(pricePlace.line, itemPlace.line) + 1
                if let recorded = receiptLines.first(where: { $0.documentLine?.page == itemPlace.page && $0.documentLine?.line == middle }) {
                    guard recorded.originalText == size, recorded.reviewedText == size else { throw ScanFailure.invalidText }
                }
            } else if distance != 1 { throw ScanFailure.invalidText }
        }
        try ScanLimits.text(originalText)
        if let reviewedText { try ScanLimits.text(reviewedText) }
        var total = 0
        for row in receiptLines {
            for text in [row.originalText, row.reviewedText, row.quantityNote, row.priceNote] {
                guard text.utf8.count <= 2048, !text.contains("\0") else { throw ScanFailure.invalidText }
                total += text.utf8.count
            }
        }
        guard total <= 80_000, target.kind == .receiptEvidence || receiptLines.isEmpty else { throw ScanFailure.tooLarge }
        try barcode?.validate()
        if let imageJPEG { try ScanImageNormalizer.validateReference(imageJPEG) }
    }
}
enum ScanLimits {
    static let maximumReferenceBytes = 1_500_000
    static let maximumRecordBytes = 2_100_000
    static let maximumWorkspaceRecords = 12
    static func text(_ value: String) throws {
        guard value.utf8.count <= 20_000, !value.contains("\0"), value.split(whereSeparator: \.isNewline).count <= 200 else { throw ScanFailure.tooLarge }
    }
    static func receiptLines(_ original: String, uncertain: Set<String> = []) throws -> [ScanReceiptLine] {
        try text(original)
        return original.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { wording in
            var row = ScanReceiptLine(originalText: wording)
            if uncertain.contains(wording) { row.uncertainOCR = true }
            return row
        }
    }
}
protocol LocalScanService: Sendable { func scan(_ data: Data) async throws -> ScannedSource }
