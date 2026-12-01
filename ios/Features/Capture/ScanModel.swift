import Foundation
import Combine
import CoreDomain

@MainActor final class ScanModel: ObservableObject {
    @Published var text: String {
        didSet {
            if text != oldValue { cancelReceiptReplacement() }
            confirmed = false
            if !imageReadings.isEmpty {
                let lines = text.components(separatedBy: "\n")
                imageReadings = imageReadings.filter { lines.indices.contains($0.key) && lines[$0.key] == $0.value.text }
            }
        }
    }
    private var imageReadings: [Int: ReviewedImageWording] = [:]
    @Published var confirmed = false
    @Published private(set) var candidate: ScannedSource?
    @Published private(set) var accepted: ScannedSource?
    @Published private(set) var busy = false
    @Published private(set) var failure: ScanFailure?
    @Published private(set) var source: CaptureSource = .typed
    private var pastedOriginal: String?
    private var draftBeforePhoto: (text: String, source: CaptureSource, pastedOriginal: String?)?
    enum ReceiptPaste: Equatable {
        case applied, unchanged, blank, unavailable, replace(UUID)
    }
    private var pendingReceiptPaste: (id: UUID, target: CaptureTarget, text: String)?
    private var editingReceiptSource: (id: UUID, target: CaptureTarget)?
    var originalText: String { accepted?.originalText ?? pastedOriginal ?? text }
    let id: UUID
    let capturedAt: Date
    private let service: any LocalScanService
    private var generation = UUID()
    private var task: Task<Void, Never>?
    private(set) var closed = false
    private var delivered = false
    init(text: String = "", id: UUID = UUID(), capturedAt: Date = Date(), service: any LocalScanService = OnDeviceScanService()) {
        self.text = text; self.id = id; self.capturedAt = capturedAt; self.service = service
    }
    func stage(_ data: Data) {
        guard !closed, !busy else { return }
        cancelReceiptReplacement()
        guard data.count <= CaptureLimits.imageBytes else { failure = .tooLarge; return }
        busy = true; failure = nil; confirmed = false
        let current = generation
        task = Task { [weak self, service] in
            do {
                let result = try await service.scan(data)
                guard let self, !self.closed, self.generation == current else { return }
                self.candidate = result; self.busy = false
            } catch {
                guard let self, !self.closed, self.generation == current else { return }
                self.busy = false; self.failure = error as? ScanFailure ?? .unavailable
            }
        }
    }
    @discardableResult func paste(_ values: [String]) -> Bool {
        guard !closed, !busy, !delivered else { return false }
        let value = values.joined(separator: "\n")
        do { try ScanLimits.text(value) } catch { failure = .tooLarge; return false }
        applyTextSource(value, source: .paste)
        return true
    }
    private func applyTextSource(_ value: String, source: CaptureSource) {
        cancelReceiptReplacement()
        draftBeforePhoto = nil
        imageReadings = [:]
        pastedOriginal = source == .paste ? value : nil
        accepted = nil; candidate = nil
        self.source = source; text = value; failure = nil
    }
    func beginReceiptEdit(target: CaptureTarget) -> UUID? {
        cancelReceiptReplacement()
        guard target.kind == .receiptEvidence, !closed, !delivered, !busy, candidate == nil else { return nil }
        let id = UUID()
        editingReceiptSource = (id, target)
        return id
    }
    func finishReceiptEdit(_ id: UUID, target: CaptureTarget, text updated: String) -> ReceiptPaste {
        guard let editing = editingReceiptSource, id == editing.id, target == editing.target,
              !closed, !delivered, !busy, candidate == nil else { return .unavailable }
        do { try ScanLimits.text(updated) } catch { return .unavailable }
        guard !updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blank }
        if updated == text {
            cancelReceiptReplacement()
            return .unchanged
        }
        applyTextSource(updated, source: .typed)
        return .applied
    }
    func reviewReceiptPaste(_ values: [String], target: CaptureTarget, hasReviewedLines: Bool) -> ReceiptPaste {
        cancelReceiptReplacement()
        guard target.kind == .receiptEvidence, !closed, !delivered, !busy, candidate == nil else { return .unavailable }
        let copied = values.joined(separator: "\n")
        do { try ScanLimits.text(copied) } catch { failure = .tooLarge; return .unavailable }
        guard !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .blank }
        failure = nil
        // Re-pasting the original wording must also preserve a corrected editor
        // and the source image behind any already-reviewed printed lines.
        if copied == text || copied == originalText { return .unchanged }
        if !text.isEmpty || accepted != nil || pastedOriginal != nil || hasReviewedLines {
            let id = UUID()
            pendingReceiptPaste = (id, target, copied)
            return .replace(id)
        }
        return paste([copied]) ? .applied : .unavailable
    }
    func replaceReceiptText(_ id: UUID, target: CaptureTarget) -> Bool {
        guard let pending = pendingReceiptPaste, pending.id == id else { return false }
        cancelReceiptReplacement()
        guard pending.target == target, candidate == nil, !busy, !closed, !delivered else { return false }
        return paste([pending.text])
    }
    func cancelReceiptReplacement() {
        pendingReceiptPaste = nil
        editingReceiptSource = nil
    }
    func acceptCandidate() {
        guard !closed, !busy, let candidate else { return }
        cancelReceiptReplacement()
        if draftBeforePhoto == nil { draftBeforePhoto = (text, source, pastedOriginal) }
        imageReadings = [:]; accepted = candidate; source = .photoOCR; pastedOriginal = nil; text = candidate.originalText; self.candidate = nil; failure = nil
    }
    func applyRecipeImageReading(_ reading: ReviewedImageWording, line: Int, reviewedText: String, source: ScannedSource) throws {
        guard !closed, !delivered, !busy, accepted == source, text == reviewedText else { throw ScanFailure.stale }
        try reading.validate()
        var lines = reviewedText.components(separatedBy: "\n")
        guard lines.indices.contains(line), lines.count <= CaptureLimits.lines else { throw ScanFailure.stale }
        lines[line] = reading.text
        let updated = lines.joined(separator: "\n")
        try ScanLimits.text(updated)
        text = updated
        imageReadings[line] = reading
    }
    func discardCandidate() { guard !busy else { return }; candidate = nil }
    func inputFailed(_ value: ScanFailure) { guard !closed else { return }; failure = value }
    func reviewed(target: CaptureTarget, label: String, barcode: CapturedBarcode?, receiptLines: [ScanReceiptLine] = []) throws -> SourceMediaRecord {
        guard !closed, !delivered, !busy, candidate == nil, confirmed else { throw ScanFailure.needsReview }
        try ScanLimits.text(text)
        var record = SourceMediaRecord(id: id, target: target, originalText: originalText,
            reviewedText: text != originalText ? text : nil, reviewedLabel: label, imageJPEG: accepted?.referenceJPEG, barcode: barcode,
            receiptLines: receiptLines, capturedAt: capturedAt)
        if !imageReadings.isEmpty { record.reviewedImageLines = imageReadings }
        try record.validate()
        cancelReceiptReplacement()
        delivered = true
        return record
    }
    func revokePhotoConsent() {
        cancelReceiptReplacement()
        generation = UUID(); task?.cancel(); task = nil; busy = false
        candidate = nil; accepted = nil; imageReadings = [:]; failure = nil; confirmed = false
        if let before = draftBeforePhoto {
            text = before.text; source = before.source; pastedOriginal = before.pastedOriginal
            draftBeforePhoto = nil
        }
    }
    func close() {
        cancelReceiptReplacement()
        closed = true; generation = UUID(); task?.cancel(); task = nil; busy = false
        candidate = nil; accepted = nil; imageReadings = [:]; pastedOriginal = nil; draftBeforePhoto = nil; text = ""; confirmed = false
    }
}
