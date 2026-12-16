import Combine
import CoreDomain
import Foundation
import LocalStore

struct ConfirmedPantryPack: Codable, Equatable, Identifiable {
    let id: UUID
    let barcode: CapturedBarcode
    let retailer: String
    let name: String
    let size: Quantity
    let attribution: String?
    let confirmedAt: Date
    var evidenceLotID: UUID? = nil
    var evidenceLineID: UUID? = nil
    var key: String? { barcode.associationKey(retailer: retailer) }
    var label: String { name + " · " + pantryQuantity(size) }

    func validate() throws {
        try barcode.validate()
        try size.validate()
        guard size.amount > .zero, key != nil, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.utf8.count <= 512, !name.contains("\0"), (attribution?.utf8.count ?? 0) <= 2048 else {
            throw ProductBatchError.invalid
        }
    }
}

struct RecordedPackReceiptLink: Codable, Equatable, Identifiable {
    let id: UUID
    let receiptID: UUID
    let lineID: UUID
    let lotID: UUID
    let code: CapturedBarcode
}

@MainActor final class PantryPackMemory: ObservableObject {
    private struct Document: Codable {
        let origin: UUID
        let owner: String
        var packs: [ConfirmedPantryPack]
        var links: [RecordedPackReceiptLink]? = nil
        // Food ID → supporting lot. Do not copy a discard reason into preferences.
        var hiddenDiscardFoods: [UUID: UUID]? = nil
    }
    private let root: URL
    @Published private(set) var generation = UUID()
    init(folder: URL) { root = folder }

    private func url(_ scope: PantryDigestScope) -> URL {
        root.appendingPathComponent(scope.origin.uuidString, isDirectory: true).appendingPathComponent(scope.owner + ".json")
    }
    func recent(_ scope: PantryDigestScope) throws -> [ConfirmedPantryPack] { try document(scope).packs }

    func discardPreferences(_ scope: PantryDigestScope) throws -> (packs: [ConfirmedPantryPack], hidden: Set<UUID>) {
        let saved = try document(scope)
        return (saved.packs, Set((saved.hiddenDiscardFoods ?? [:]).keys))
    }

    func hideDiscardReminder(foodID: UUID, lotID: UUID, access: PantryDigestAccess) throws {
        guard access.authorized() else { throw PantryDigestFailure.changed }
        var saved = try document(access.scope)
        var hidden = saved.hiddenDiscardFoods ?? [:]
        guard hidden[foodID] == nil else { return }
        hidden[foodID] = lotID
        saved.hiddenDiscardFoods = hidden
        try write(saved, to: url(access.scope))
    }

    private func document(_ scope: PantryDigestScope) throws -> Document {
        let path = url(scope)
        guard FileManager.default.fileExists(atPath: path.path) else { return .init(origin: scope.origin, owner: scope.owner, packs: []) }
        let document = try read(path)
        guard document.origin == scope.origin, document.owner == scope.owner else { throw ProductBatchError.invalid }
        return document
    }
    private func read(_ path: URL) throws -> Document {
        let doc = try JSONDecoder().decode(Document.self, from: PantryArchiveFiles.read(path, maximum: 2_097_152))
        guard doc.packs.count <= 1000, Set(doc.packs.compactMap(\.key)).count == doc.packs.count else { throw ProductBatchError.invalid }
        let links = doc.links ?? []
        guard links.count <= 2000, Set(links.map(\.id)).count == links.count else { throw ProductBatchError.invalid }
        try links.forEach { try $0.code.validate() }
        try doc.packs.forEach { try $0.validate() }
        return doc
    }
    func match(_ code: CapturedBarcode, retailer: String, scope: PantryDigestScope) throws -> ConfirmedPantryPack? {
        guard let key = code.associationKey(retailer: retailer) else { return nil }
        return try recent(scope).first { $0.key == key }
    }
    /// Opening Find's review only reads the current match and recovery record. The intake stays in memory.
    func reviewUnmatched(_ code: CapturedBarcode, retailer: String, productName: String, typed: Bool,
                         access: PantryDigestAccess, canEdit: Bool) throws -> PantryProductBatch {
        guard canEdit, access.authorized(), try match(code, retailer: retailer, scope: access.scope) == nil,
              let draft = PantryProductBatch(workspaceID: access.scope.origin, lookupCode: code,
                  retailer: retailer, productName: productName, typed: typed) else { throw PantryDigestFailure.changed }
        guard try pending(access.scope) == nil else { throw ProductBatchError.pendingPackSave }
        return draft
    }
    func replace(_ previous: ConfirmedPantryPack?, with next: ConfirmedPantryPack?, scope: PantryDigestScope, authorized: () -> Bool) throws {
        guard authorized(), let key = (previous ?? next)?.key, next == nil || next?.key == key else { throw ProductBatchError.invalid }
        var data = try document(scope)
        var rows = data.packs
        guard rows.first(where: { $0.key == key }) == previous else { throw PantryDigestFailure.changed }
        rows.removeAll { $0.key == key }
        if let next { try next.validate(); rows.insert(next, at: 0) }
        data.packs = rows
        try write(data, to: url(scope))
    }
    func receiptLinks(lotID: UUID, scope: PantryDigestScope) throws -> [RecordedPackReceiptLink] {
        try (document(scope).links ?? []).filter { $0.lotID == lotID }
    }
    func link(_ link: RecordedPackReceiptLink, scope: PantryDigestScope, authorized: () -> Bool) throws {
        guard authorized() else { throw PantryDigestFailure.changed }
        try link.code.validate()
        var data = try document(scope)
        var links = data.links ?? []
        if let prior = links.first(where: { $0.id == link.id }) {
            guard prior == link else { throw PantryDigestFailure.changed }
            return
        }
        guard links.count < 2000 else { throw PantryDigestFailure.capacity }
        links.append(link); data.links = links
        try write(data, to: url(scope))
    }
    private func write(_ doc: Document, to url: URL) throws {
        guard doc.packs.count <= 1000 else { throw PantryDigestFailure.capacity }
        if doc.packs.isEmpty && (doc.links?.isEmpty ?? true) && (doc.hiddenDiscardFoods?.isEmpty ?? true) {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            let data = try JSONEncoder().encode(doc)
            guard data.count <= 2_097_152 else { throw PantryDigestFailure.capacity }
            try PantryArchiveFiles.directory(url.deletingLastPathComponent(), create: true)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            try PantryArchiveFiles.protect(url, permissions: 0o600)
        }
        generation = UUID()
    }
    func erase(origin: UUID, whole: Bool, stillHasLot: (UUID) async throws -> Bool) async throws {
        let folder = root.appendingPathComponent(origin.uuidString, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        if whole {
            try FileManager.default.removeItem(at: folder)
            generation = UUID()
        } else {
            for path in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                if path.lastPathComponent.hasPrefix("pending-") || path.lastPathComponent.hasPrefix("draft-") {
                    try FileManager.default.removeItem(at: path)
                    continue
                }
                let prior = try read(path)
                var removed = Set<UUID>()
                for pack in prior.packs {
                    if let lot = pack.evidenceLotID, try await !stillHasLot(lot) { removed.insert(lot) }
                }
                let linked = Set((prior.links ?? []).map(\.lotID))
                for lot in linked.union((prior.hiddenDiscardFoods ?? [:]).values) {
                    if try await !stillHasLot(lot) { removed.insert(lot) }
                }
                guard !removed.isEmpty else { continue }
                var current = try read(path)
                current.packs.removeAll { $0.evidenceLotID.map(removed.contains) == true }
                current.links?.removeAll { removed.contains($0.lotID) }
                current.hiddenDiscardFoods = current.hiddenDiscardFoods?.filter { !removed.contains($0.value) }
                try write(current, to: path)
            }
        }
    }
}

/// The first irreversible write follows this protected, fully reviewed operation. A reopened
/// editor can resend the same SQLite operation after termination, including a lost acknowledgment.
struct ReviewedPackSave: Codable, Equatable {
    struct Row: Codable, Equatable, Identifiable {
        let id: UUID
        let lotID: UUID
        let name: String
        let description: String
        var reviewedDateWording: String? = nil
        var barcode: CapturedBarcode?
        var ordinal: Int?
    }
    let owner: String
    let sourceShelf: PantryShelfCount?
    let intakeID: UUID?
    let batch: InventoryBatch
    let rows: [Row]
    var review: PantryReceiptReview {
        .init(id: batch.operationID, workspaceID: batch.workspaceID, revision: batch.expectedRevision, facts: [], existing: [], batch: batch)
    }
    init?(review: PantryReceiptReview, intake: PantryProductBatch, scope: PantryDigestScope, atHome: Bool) throws {
        guard let batch = review.batch else { return nil }
        guard scope.origin == intake.workspaceID, scope.origin == review.workspaceID, review.id == batch.operationID else { throw ProductBatchError.invalid }
        self.batch = batch; owner = scope.owner; intakeID = intake.id
        sourceShelf = atHome ? intake.sourceShelf : nil
        rows = try intake.candidates.filter(\.included).map { candidate in
            let lot = atHome ? candidate.id : review.facts.first { $0.ordinal == candidate.ordinal }?.lotID
            guard let lot else { throw ProductBatchError.invalid }
            return Row(id: candidate.id, lotID: lot, name: candidate.name, description: candidate.reviewEvidenceLine,
                       reviewedDateWording: candidate.reviewedDateWording, barcode: candidate.barcode, ordinal: candidate.ordinal)
        }
        try validate(scope)
    }
    var newLotIDs: Set<UUID> {
        Set(batch.writes.filter { $0.record.key.kind == .lot && $0.expectedRevision == 0 }.map { $0.record.key.id })
    }

    /// The caller keeps this exact journal until both the physical operation and
    /// shelf reconciliation finish. I/O failure leaves the same IDs available on retry.
    @MainActor func reconcileShelf(in store: PantryDigestStore, lots: [InventoryLot], access: PantryDigestAccess) throws -> PantryShelfCount.ScanProgress {
        guard access.authorized() else { throw PantryDigestFailure.changed }
        try validate(access.scope)
        guard let sourceShelf else { return .noneNeeded }
        let writes = batch.writes.filter { $0.record.key.kind == .lot && $0.expectedRevision == 0 }
        let results = Set(rows.map(\.lotID))
        let created = writes.compactMap { write in
            lots.first { $0.id == write.record.key.id && $0.revision == write.record.revision &&
                $0.source.originID == access.scope.origin && results.contains($0.id) }
        }
        guard created.count == writes.count else { return .changed }
        let current = try store.document(access.scope).shelf
        let progress = sourceShelf.scanProgress(for: created, current: current)
        if case .update(let next) = progress { try store.updateShelf(current, next: next, access: access) }
        return progress
    }

    func validate(_ scope: PantryDigestScope) throws {
        try sourceShelf?.validate()
        guard batch.workspaceID == scope.origin, owner == scope.owner, batch.mode == .mutate, batch.expectedRevision >= 0,
              batch.erasures.isEmpty, batch.comparisons.isEmpty, batch.aliasEdit == nil, batch.price == nil,
              (1...12).contains(rows.count), Set(rows.map(\.id)).count == rows.count else { throw ProductBatchError.invalid }
    }
}

extension PantryPackMemory {
    private func pendingURL(_ scope: PantryDigestScope) -> URL {
        url(scope).deletingLastPathComponent().appendingPathComponent("pending-" + scope.owner + ".json")
    }
    func pending(_ scope: PantryDigestScope) throws -> ReviewedPackSave? {
        let url = pendingURL(scope)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let record = try JSONDecoder().decode(ReviewedPackSave.self, from: PantryArchiveFiles.read(url, maximum: 2_097_152))
        try record.validate(scope)
        return record
    }
    func stage(_ record: ReviewedPackSave, scope: PantryDigestScope, authorized: () -> Bool) throws {
        guard authorized() else { throw PantryDigestFailure.changed }
        if let old = try pending(scope) {
            guard old == record else { throw PantryDigestFailure.changed }
            return
        }
        try record.validate(scope)
        let url = pendingURL(scope)
        let data = try JSONEncoder().encode(record)
        guard data.count <= 2_097_152 else { throw PantryDigestFailure.capacity }
        try PantryArchiveFiles.directory(url.deletingLastPathComponent(), create: true)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        try PantryArchiveFiles.protect(url, permissions: 0o600)
    }
    func clear(_ record: ReviewedPackSave, scope: PantryDigestScope, authorized: () -> Bool) throws {
        guard authorized() else { throw PantryDigestFailure.changed }
        guard let old = try pending(scope) else { return }
        guard old == record else { throw PantryDigestFailure.changed }
        try FileManager.default.removeItem(at: pendingURL(scope))
    }
}

/// A draft carries label wording and a photo digest, never camera frames or a confirmed save.
struct PantryScanDraft: Codable, Equatable {
    let batch: PantryProductBatch
    let atHome: Bool
    let merchant: String
    let retailer: String
    let purchaseDate: Date
    let purchaseZone: TimeZone
}

struct StoredPantryScanDraft: Codable, Equatable {
    let version: UUID
    let owner: String
    let modified: Date
    let value: PantryScanDraft
}

extension PantryPackMemory {
    private func scanURL(_ scope: PantryDigestScope) -> URL {
        url(scope).deletingLastPathComponent().appendingPathComponent("draft-" + scope.owner + ".json")
    }

    /// Only the newest draft per owner/workspace is retained. Expiry is checked on access.
    func scanDraft(_ scope: PantryDigestScope, now: Date = Date()) throws -> StoredPantryScanDraft? {
        let file = scanURL(scope)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let stored = try JSONDecoder().decode(StoredPantryScanDraft.self, from: PantryArchiveFiles.read(file, maximum: 262_144))
        let batch = stored.value.batch
        try batch.sourceShelf?.validate()
        guard stored.owner == scope.owner, batch.workspaceID == scope.origin, (1...12).contains(batch.candidates.count),
              Set(batch.candidates.map(\.id)).count == batch.candidates.count else { throw ProductBatchError.invalid }
        for row in batch.candidates {
            try row.namedPlace?.validate()
            guard row.needsPlaceChoice != true || row.namedPlace == nil else { throw ProductBatchError.invalid }
        }
        if now.timeIntervalSince(stored.modified) >= 7 * 86_400 {
            try FileManager.default.removeItem(at: file)
            return nil
        }
        return stored
    }

    @discardableResult
    func updateDraft(_ value: PantryScanDraft?, replacing expected: UUID?, access: PantryDigestAccess,
                     now: Date = Date()) throws -> StoredPantryScanDraft? {
        let scope = access.scope
        guard access.authorized(), try pending(scope) == nil, try scanDraft(scope, now: now)?.version == expected else { throw PantryDigestFailure.changed }
        let file = scanURL(scope)
        guard let value else {
            if expected != nil { try FileManager.default.removeItem(at: file) }
            return nil
        }
        guard value.batch.workspaceID == scope.origin, (1...12).contains(value.batch.candidates.count) else { throw PantryDigestFailure.changed }
        try value.batch.sourceShelf?.validate()
        let record = StoredPantryScanDraft(version: UUID(), owner: scope.owner, modified: now, value: value)
        let bytes = try JSONEncoder().encode(record)
        guard bytes.count <= 262_144 else { throw PantryDigestFailure.capacity }
        try PantryArchiveFiles.directory(file.deletingLastPathComponent(), create: true)
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
        try PantryArchiveFiles.protect(file, permissions: 0o600)
        return record
    }

    func clearDraft(for entry: ReviewedPackSave, access: PantryDigestAccess) throws {
        guard access.authorized(), try pending(access.scope) == entry else { throw PantryDigestFailure.changed }
        if let current = try scanDraft(access.scope), current.value.batch.id == entry.intakeID {
            try FileManager.default.removeItem(at: scanURL(access.scope))
        }
    }
}
