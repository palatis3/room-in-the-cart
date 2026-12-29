import CoreDomain
import Foundation
import LocalStore

struct ReceiptRescanDecision: Equatable {
    let basis: UUID
    /// A nil receipt records the shopper's decision to review this as another purchase.
    let receipt: UUID?
    let existingByOrdinal: [Int: UUID]
}

struct ReceiptRescanPrompt: Error {
    struct Candidate: Identifiable {
        let id: UUID
        let original: [ReceiptAcquisition]
        /// Only original lines matching actual wording on the new document may be selected.
        let matches: [Int: [UUID]]
    }
    let basis: UUID
    let candidates: [Candidate]
    let rows: [ReceiptImportDraft.Line]
    let truncated: Bool
    let linkedReceipt: UUID?
    let fixed: [Int: UUID]
}

struct ReceiptRecognition {
    let owner, merchantDay, document: UUID
    let wording: [Int: UUID]
    let lookupKeys: Set<UUID>
    let fileDigest: String?
    let basis: UUID

    init?(draft: ReceiptImportDraft, persona: UUID?, revision: Int64) {
        guard let persona, let date = draft.purchaseDay, draft.supportsRescan, draft.dateConfirmed, !draft.selectedLines.isEmpty else { return nil }
        owner = ReceiptAcquisition.identity(["receipt-owner", draft.workspaceID.uuidString, persona.uuidString])
        let merchant = Self.normalize(draft.merchant)
        merchantDay = ReceiptAcquisition.identity(["merchant-day", owner.uuidString, merchant,
            String(date.year), String(date.month), String(date.day)])
        let source = draft.imageDigest?.base64EncodedString() ?? draft.receiptID.uuidString
        fileDigest = draft.imageDigest?.map { String(format: "%02x", $0) }.joined()
        document = ReceiptAcquisition.identity(["receipt-document", owner.uuidString, source])
        var keys: [Int: UUID] = [:]
        var fields = [document.uuidString, merchantDay.uuidString, String(revision), draft.reference, draft.receiptTotal, draft.currency.rawValue]
        for row in draft.stockLines {
            let raw = Self.normalize(row.original)
            keys[row.ordinal] = Self.wordingKey(raw)
            fields += [String(row.ordinal), raw, row.name, row.received, row.usable, row.paid, row.unit.rawValue,
                       row.location.rawValue, String(describing: row.treatment), row.appliedAlias?.id.uuidString ?? ""]
            if let name = row.namedPlace, row.treatment == .add || row.treatment == .keptSome {
                fields += ["place", name.storage, name.drawer]
            }
        }
        wording = keys
        var lookup = Set(keys.values)
        for line in draft.lines where line.treatment == .skip && lookup.count < 50 {
            if let key = Self.wordingKey(Self.normalize(line.original)) { lookup.insert(key) }
        }
        lookupKeys = lookup
        basis = ReceiptAcquisition.identity(fields + lookup.map(\.uuidString).sorted())
    }

    private static func wordingKey(_ normalized: String) -> UUID? {
        let words = normalized.split(separator: " ").filter { $0.contains(where: \.isLetter) }.joined(separator: " ")
        guard words.filter(\.isLetter).count >= 3 else { return nil }
        return ReceiptAcquisition.identity(["printed-line", words])
    }
    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive,.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }
    func binding(_ row: ReceiptAcquisition, ordinal: Int, additionalDocument: Bool) -> InventoryReceiptBinding {
        .init(owner: owner, merchantDay: merchantDay,
              wording: wording[ordinal] ?? ReceiptAcquisition.identity(["unsearchable", document.uuidString, String(ordinal)]),
              document: document, ordinal: ordinal, sourceID: row.id, receiptID: row.receiptID, lotID: row.lotID, fileDigest: fileDigest, additionalDocument: additionalDocument)
    }
}

/// An advisory check after exact receipt, rescan and delivery matching. A
/// similar lot cannot authorize a link, a replacement or a stock correction.
/// Confirmations live only for this preview and never enter a protected draft.
struct ReceiptStockReview {
    struct Match {
        let draftLineID: UUID
        let recent: [InventoryLot]
        let total: Int
    }

    private let source: ReceiptImportDraft
    private let generation: UUID
    private let previewID: UUID
    private let basis: InventoryState
    let matches: [UUID: Match]
    private(set) var kept: Set<UUID> = []
    var pending: Set<UUID> { Set(matches.keys).subtracting(kept) }

    init(review: PantryReceiptReview, draft: ReceiptImportDraft, snapshot: PantryRepository.Snapshot,
         generation: UUID, now: Date) throws {
        guard review.sourceDraftID == draft.draftID, review.workspaceID == draft.workspaceID,
              snapshot.state.active, snapshot.state.workspaceID == review.workspaceID,
              snapshot.state.revision == review.revision else { throw PantryReceiptError.stale }
        source = draft
        self.generation = generation
        previewID = review.id
        basis = snapshot.state

        let additions = review.newStockFacts
        guard !additions.isEmpty else { matches = [:]; return }
        let horizon: TimeInterval = 7 * 24 * 60 * 60
        let names = Set(additions.map { ReceiptRecognition.normalize($0.name) }).subtracting([""])
        let identities = Set(additions.map(\.foodID))
        let recent = snapshot.lots.compactMap { lot -> (lot: InventoryLot, name: String)? in
            let age = now.timeIntervalSince(lot.confirmedAt)
            guard lot.source.originID == review.workspaceID, age >= 0, age <= horizon,
                  lot.count.quantity?.amount != .zero else { return nil }
            let name = ReceiptRecognition.normalize(lot.name)
            guard names.contains(name) || identities.contains(lot.foodID) else { return nil }
            return (lot, name)
        }.sorted { lhs, rhs in
            if lhs.lot.confirmedAt != rhs.lot.confirmedAt { return lhs.lot.confirmedAt > rhs.lot.confirmedAt }
            return lhs.lot.id.uuidString < rhs.lot.id.uuidString
        }

        var found: [UUID: Match] = [:]
        for row in additions {
            guard let line = draft.stockLines.first(where: { $0.ordinal == row.ordinal }),
                  line.original == row.originalLine, line.treatment == .add || line.treatment == .keptSome else {
                throw PantryReceiptError.stale
            }
            let name = ReceiptRecognition.normalize(row.name)
            let candidates = recent.filter { item in
                guard item.lot.id != row.lotID, abs(item.lot.confirmedAt.timeIntervalSince(row.purchaseDate)) <= horizon else {
                    return false
                }
                if let code = line.packageCode, let prior = item.lot.packageCode, code.value != prior.value { return false }
                return item.lot.foodID == row.foodID || (!name.isEmpty && item.name == name)
            }
            if !candidates.isEmpty {
                found[row.lineID] = Match(draftLineID: line.id, recent: candidates.prefix(3).map { $0.lot }, total: candidates.count)
            }
        }
        matches = found
    }

    func isCurrent(_ review: PantryReceiptReview, draft: ReceiptImportDraft?, state: InventoryState?, generation: UUID) -> Bool {
        previewID == review.id && self.generation == generation && state == basis && source == draft
    }

    mutating func keep(_ lineID: UUID, selected: Bool) {
        guard matches[lineID] != nil else { return }
        if selected { kept.insert(lineID) } else { kept.remove(lineID) }
    }

    /// Always rebuild the batch through the original draft. Never remove a
    /// write from the prepared batch or retain a now-stale rescan decision.
    func excluding(_ lineID: UUID, receiptOnly: Bool) throws -> ReceiptImportDraft {
        guard let match = matches[lineID], !receiptOnly || source.tracksPutaway,
              let index = source.lines.firstIndex(where: { $0.id == match.draftLineID }) else {
            throw PantryReceiptError.stale
        }
        var edited = source
        edited.lines[index].treatment = receiptOnly ? .receiptOnly : .skip
        edited.lines[index].selectedIntact = false
        edited.lines[index].clearAlias()
        edited.lines[index].comparedPickup = nil
        edited.lines[index].comparedOrderLine = nil
        edited.rescanDecision = nil
        edited.overlapChoices = [:]
        return edited
    }
}

extension PantryRepository {
    struct RescanPlan {
        var receipt: UUID
        var document: UUID?
        var originals: [Int: UUID] = [:]
        var bound = Set<Int>()
        var authorizedRows = Set<UUID>()
    }

    func rescanPlan(_ draft: ReceiptImportDraft, recognition: ReceiptRecognition?, exact: UUID?) async throws -> RescanPlan {
        var result = RescanPlan(receipt: exact ?? draft.receiptID)
        guard let recognition else { return result }
        try await store.checkRescanLines(owner: recognition.owner, document: recognition.document, ordinals: draft.selectedLines.map(\.ordinal))
        try await store.checkReceiptOwner(recognition.owner, receipt: result.receipt, fileDigest: recognition.fileDigest)
        let known = try await store.rescanBindings(owner: recognition.owner, document: recognition.document)
        try requireAccess()
        let receipt = known.first?.receiptID ?? exact
        var continuedReceipt: UUID?
        if let receipt {
            try await store.checkReceiptOwner(recognition.owner, receipt: receipt)
            try requireAccess()
            guard exact == nil || exact == receipt, known.allSatisfy({ $0.receiptID == receipt && $0.merchantDay == recognition.merchantDay && $0.additionalDocument == known.first?.additionalDocument }) else { throw PantryReceiptError.changedEvidence }
            result.receipt = receipt
            result.originals = Dictionary(uniqueKeysWithValues: known.map { ($0.ordinal, $0.sourceID) })
            result.bound = Set(result.originals.keys)
            let owned = try await store.rescanBindings(owner: recognition.owner, receipt: receipt)
            try requireAccess()
            result.authorizedRows = Set(owned.map(\.sourceID))
            if known.isEmpty, !owned.isEmpty, !owned.contains(where: { $0.merchantDay == recognition.merchantDay }) {
                throw PantryReceiptError.changedEvidence
            }
            // A linked document has its own page coordinates. This also applies on the next partial selection.
            if known.first?.additionalDocument == true || (known.isEmpty && !owned.isEmpty && draft.imageDigest != nil) {
                result.document = recognition.document
                if draft.stockLines.contains(where: { result.originals[$0.ordinal] == nil }) { continuedReceipt = receipt }
            }
            if continuedReceipt == nil { return result }
        }
        guard !draft.stockLines.isEmpty, !recognition.lookupKeys.isEmpty else { return result }
        let ids: [UUID]
        if let continuedReceipt { ids = [continuedReceipt] }
        else {
            ids = try await store.rescanCandidates(owner: recognition.owner, merchantDay: recognition.merchantDay,
                wording: Array(recognition.lookupKeys))
        }
        try requireAccess()
        var candidates: [ReceiptRescanPrompt.Candidate] = []
        var payloadBudget = limits.payloadBytes
        for id in ids.prefix(8) {
            let registered = try await store.rescanBindings(owner: recognition.owner, receipt: id)
            try requireAccess()
            let verified = Array(Set(registered.map(\.sourceID)))
            var facts: [ReceiptAcquisition] = []
            let limit = InventoryPersistenceLimits.pageItems
            for index in stride(from: 0, to: verified.count, by: limit) {
                let chunk = Array(verified[index..<min(index + limit, verified.count)])
                let rows = try await store.acquisitionRows(receiptID: id, sourceIDs: chunk, firstRevisionOnly: true, limit: limit)
                try requireAccess()
                guard rows.count == chunk.count else { throw PantryReceiptError.stale }
                payloadBudget -= rows.reduce(0) { $0 + $1.payload.count }
                guard payloadBudget >= 0 else { throw ComparisonStoreError.payloadTooLarge }
                facts += try rows.map(PantryAcquisitionCodec.record)
            }
            guard !facts.isEmpty else { continue }
            let newReference = draft.reference.trimmingCharacters(in: .whitespacesAndNewlines)
            if !newReference.isEmpty, facts.compactMap(\.transactionReference).contains(where: { $0 != newReference }) { continue }
            let matches = recognition.wording.mapValues { key in
                Array(Set(registered.filter { $0.merchantDay == recognition.merchantDay && $0.wording == key }.map(\.sourceID))).sorted { $0.uuidString < $1.uuidString }
            }
            if continuedReceipt != nil, !matches.contains(where: { result.originals[$0.key] == nil && !$0.value.isEmpty }) {
                return result
            }
            candidates.append(.init(id: id, original: facts.sorted { $0.ordinal < $1.ordinal }, matches: matches))
        }
        guard !candidates.isEmpty || ids.count > 8 else {
            guard draft.rescanDecision == nil else { throw PantryReceiptError.stale }
            return result
        }
        let prompt = ReceiptRescanPrompt(basis: recognition.basis, candidates: candidates, rows: draft.stockLines, truncated: ids.count > 8, linkedReceipt: continuedReceipt, fixed: result.originals)
        guard let decision = draft.rescanDecision, decision.basis == recognition.basis else { throw prompt }
        guard let original = decision.receipt else { if continuedReceipt != nil { throw prompt }; return result }
        guard let choice = candidates.first(where: { $0.id == original }) else { throw prompt }
        let mapped = result.originals.merging(decision.existingByOrdinal) { saved, _ in saved }
        let selected = Set(mapped.values)
        guard selected.count == mapped.count,
              decision.existingByOrdinal.allSatisfy({ (result.originals[$0.key] == nil || result.originals[$0.key] == $0.value) && choice.matches[$0.key]?.contains($0.value) == true }),
              choice.matches.allSatisfy({ mapped[$0.key] != nil || Set($0.value).isSubset(of: selected) }) else { throw prompt }
        result.receipt = choice.id
        result.document = recognition.document
        result.originals = mapped
        result.authorizedRows = Set(choice.original.map(\.id))
        return result
    }
}
