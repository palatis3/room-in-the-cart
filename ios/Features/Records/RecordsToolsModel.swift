import Foundation
import SwiftUI
import RecordArchive
import CoreDomain
import DeviceSurfaces

struct RecordsSelectionID: Hashable {
    let origin: String
    let recordID: String
    let revision: String
    var source: ArchiveSourceIdentity { .init(origin: origin, recordID: recordID) }
    private static let personalProjection = ArchiveCodec.projection(for: .personalRecovery)
    var personalArchiveIdentity: ArchiveIdentity {
        .init(origin: origin, recordID: recordID, revision: revision, projection: Self.personalProjection)
    }
}

struct RecordsMediaSelectionID: Hashable {
    let record: RecordsSelectionID
    let attachmentID: String
}

struct RecordsImportSourceVersion: Identifiable, Equatable {
    let revision: String
    let savedAtMilliseconds: Int64
    var id: String { revision }
}

/// Native export/validation/open/delete are provided by the composition root. Validation
/// must decode and re-encode an allowlisted domain payload, never raw database/account data.
@MainActor final class RecordsToolsModel: ObservableObject {
    typealias Snapshot = @MainActor () async throws -> RecordsSnapshotBatch
    typealias Validate = (ArchiveRecord) async throws -> Void
    typealias Open = (RecoveredRecord) async throws -> Void
    typealias Delete = (ArchiveRecord, @escaping Authorization) async throws -> Void
    typealias Authorization = @MainActor @Sendable () -> Bool

    @Published private(set) var sourceListing = RecordsSnapshotBatch()
    var currentRecords: [ArchiveRecord] { sourceListing.records }
    @Published private(set) var recoveredRecords: [RecoveredRecord] = []
    var unavailableRecords: [RecordsUnavailableRecord] { sourceListing.unavailable }
    @Published private(set) var review: RecoveryReview?
    // An unreadable fresh listing cannot authorize a prior household comparison.
    private var verifiedLiveImportListing = false
    var currentImportVersions: [ArchiveIdentity: [RecordsImportSourceVersion]] {
        guard let review, review.envelope.documentKind == .personalRecovery, reviewAuthorization?() == true else { return [:] }
        var bySource: [ArchiveSourceIdentity: [RecordsImportSourceVersion]] = [:]
        for record in currentRecords where record.nativePayload != nil {
            let id = Self.selectionID(record)
            guard sourceListing.recoveredCopyIDsByRecord[id] == nil,
                  !sourceListing.liveSharedRecordIDs.contains(id) || verifiedLiveImportListing else { continue }
            bySource[id.source, default: []].append(.init(revision: record.revision, savedAtMilliseconds: record.savedAtMilliseconds))
        }
        var matches: [ArchiveIdentity: [RecordsImportSourceVersion]] = [:]
        for row in review.rows where row.disposition != .erased && row.record.nativePayload != nil {
            matches[row.id] = bySource[Self.selectionID(row.record).source]
        }
        return matches
    }
    @Published private(set) var recipeReport: RecipeImportReport?
    @Published private(set) var recipeVersionChoices = Set<ArchiveIdentity>()
    @Published private(set) var acceptedRecipeVersions = Set<ArchiveIdentity>()
    var recipeVersionsReviewed: Bool { recipeVersionChoices.isSubset(of: acceptedRecipeVersions) }

    func confirmRecipeVersion(_ row: RecoveryReviewRow, selected: Bool) {
        guard !busy, reviewAuthorization?() == true, review?.rows.contains(row) == true,
              recipeVersionChoices.contains(row.id) else { return }
        if selected { acceptedRecipeVersions.insert(row.id) } else { acceptedRecipeVersions.remove(row.id) }
    }
    @Published private(set) var busy = false
    private struct ActionStatus {
        let text: String
        var reopenedCopyIDs: Set<String> = []
        var requiresPreparedFile = false
    }
    @Published private var actionStatus: ActionStatus?
    var status: String? { actionStatus?.text }
    var reopenedCopyIDs: Set<String> { actionStatus?.reopenedCopyIDs ?? [] }
    /// A completed model action supplies a new focus target; view state cannot
    /// announce success before the underlying operation has finished.
    @Published private(set) var actionOutcomeID: UUID?
    @Published private(set) var error: ArchiveError?
    @Published var selectedIDs: Set<RecordsSelectionID> = [] {
        didSet {
            if selectedIDs != oldValue, let document = preparedDocument, document.kind != .recipeDraft {
                dismissPreparedFile()
            }
            if !oldValue.isSubset(of: selectedIDs), !selectedMediaIDs.isEmpty {
                selectedMediaIDs = selectedMediaIDs.filter { selectedIDs.contains($0.record) }
            }
        }
    }
    /// Attachment disclosure is separate from record selection and defaults off.
    @Published var selectedMediaIDs: Set<RecordsMediaSelectionID> = []
    @Published var recoveryKey = "" {
        didSet {
            if recoveryKey != oldValue, preparedDocument?.kind == .recovery {
                dismissPreparedFile()
                actionStatus = nil
            }
        }
    }
    @Published private(set) var preparedDocument: RecordsFileDocument?
    @Published private var backupStatuses: [ArchiveIdentity: EncryptedBackupStatus] = [:]
    @Published private(set) var preparedName = "Room-in-the-Cart"
    @Published private(set) var preparedIsPrivate = false
    @Published private(set) var lastImportIDs: [String] = []
    @Published private(set) var deleteUndo: RecoveryUndoToken?
    let registry: RecoveryRegistry
    private let snapshot: Snapshot
    private let validate: Validate
    private let open: Open
    private let deleteSource: Delete?
    private let wholeLedgerDeletionAction: (() async throws -> Void)?
    private let cleanupRecovered: (() async throws -> Void)?
    private let willRemoveRecovered: () -> Void
    private var recoveredOpenGeneration = UUID()
    private var liveSharedGeneration = UUID()
    private var preparedLiveIDs: Set<RecordsSelectionID> = []
    private struct ExportContext {
        let authorize: Authorization
        let backup: EncryptedBackupIntent?
        let selectedRecords: Set<RecordsSelectionID>
        let disclosedMedia: [RecordsMediaSelectionID: ArchiveMediaAttachment]
        let recoveredCopyIDs: Set<String>

        func stillAvailable(in listing: RecordsSnapshotBatch) -> Bool {
            guard selectedRecords.isSubset(of: Set(listing.records.map(RecordsToolsModel.selectionID))),
                  recoveredCopyIDs == listing.copyIDsSupplying(selectedRecords) else { return false }
            guard !disclosedMedia.isEmpty else { return true }
            return RecordsToolsModel.attachments(in: listing.records, selectedRecords: selectedRecords,
                                                 selectedMedia: Set(disclosedMedia.keys)) == disclosedMedia
        }
    }
    private var exportContext: ExportContext?
    private var activeFileSave: (id: UUID, completing: Bool)?
    private var retiredHistories: Set<ArchiveSourceIdentity> = []
    private let deletable: (ArchiveRecord) -> Bool
    private let sourceUndo: (() async throws -> Void)?
    private let captureInbox: () throws -> SharedCaptureInbox
    private let beginAuthorization: () -> Authorization?
    @Published private(set) var canUndoSourceDeletion = false
    private var selectedSnapshot: [ArchiveRecord] { currentRecords.filter { selectedIDs.contains(Self.selectionID($0)) } }
    var selectedCount: Int { selectedSnapshot.count }
    var selectedMediaCount: Int { selectedSnapshot.reduce(0) { count, record in count + (record.media ?? []).filter { selectedMediaIDs.contains(Self.mediaSelectionID($0, record: record)) }.count } }
    var selectedMediaBytes: Int { selectedSnapshot.reduce(0) { count, record in count + (record.media ?? []).filter { selectedMediaIDs.contains(Self.mediaSelectionID($0, record: record)) }.reduce(0) { $0 + $1.data.count } } }
    func canDeleteSource(_ record: ArchiveRecord) -> Bool { deleteSource != nil && deletable(record) }
    var canReviewWholeLedgerDeletion: Bool { wholeLedgerDeletionAction != nil }
    var supportText: String { ReadableArchive.supportReport(error: error, recordCount: currentRecords.count + recoveredRecords.count, locale: recordsInterfaceLocale) }
    nonisolated static func selectionID(_ record: ArchiveRecord) -> RecordsSelectionID {
        RecordsSelectionID(origin: record.origin, recordID: record.id, revision: record.revision)
    }
    nonisolated static func mediaSelectionID(_ media: ArchiveMediaAttachment, record: ArchiveRecord) -> RecordsMediaSelectionID {
        RecordsMediaSelectionID(record: selectionID(record), attachmentID: media.id)
    }

    private nonisolated static func attachments(in records: [ArchiveRecord], selectedRecords: Set<RecordsSelectionID>,
                                                selectedMedia: Set<RecordsMediaSelectionID>) -> [RecordsMediaSelectionID: ArchiveMediaAttachment] {
        guard !selectedMedia.isEmpty else { return [:] }
        var attachments: [RecordsMediaSelectionID: ArchiveMediaAttachment] = [:]
        for record in records where selectedRecords.contains(selectionID(record)) {
            for media in record.media ?? [] {
                let id = mediaSelectionID(media, record: record)
                if selectedMedia.contains(id) { attachments[id] = media }
            }
        }
        return attachments
    }
    init(registry: RecoveryRegistry, snapshot: @escaping Snapshot, validateNativePayload: @escaping Validate,
         openRecovered: @escaping Open, deleteSource: Delete? = nil, undoSourceDeletion: (() async throws -> Void)? = nil, canDeleteSource: @escaping (ArchiveRecord) -> Bool = { _ in true }, cleanupRecoveredWorkspaces: (() async throws -> Void)? = nil, willRemoveRecovered: @escaping () -> Void = {}, reviewWholeLedgerDeletion: (() async throws -> Void)? = nil, captureInbox: @escaping () throws -> SharedCaptureInbox = { throw SurfaceError.unconfigured }, beginAuthorization: @escaping () -> Authorization? = { { true } }) {
        self.registry = registry; self.snapshot = snapshot; self.validate = validateNativePayload
        self.open = openRecovered; self.deleteSource = deleteSource; self.sourceUndo = undoSourceDeletion; self.deletable = canDeleteSource; self.cleanupRecovered = cleanupRecoveredWorkspaces; self.wholeLedgerDeletionAction = reviewWholeLedgerDeletion
        self.captureInbox = captureInbox
        self.beginAuthorization = beginAuthorization
        self.willRemoveRecovered = willRemoveRecovered
    }
    func liveSharedAccessEnded() {
        liveSharedGeneration = UUID()
        if !preparedLiveIDs.isEmpty { dismissPreparedFile(); actionStatus = nil }
        var listing = sourceListing
        let retired = listing.liveSharedRecordIDs
        guard !retired.isEmpty else { return }
        listing.records.removeAll { retired.contains(Self.selectionID($0)) }
        listing.householdFetchedAtMilliseconds.removeAll()
        for id in retired { backupStatuses.removeValue(forKey: id.personalArchiveIdentity) }
        listing.liveSharedRecordIDs = []
        sourceListing = listing
        selectedIDs.subtract(retired)
    }
    func liveHistoryRetired(_ source: ArchiveSourceIdentity) {
        retiredHistories.insert(source)
        if preparedLiveIDs.contains(where: { $0.source == source }) { dismissPreparedFile(); actionStatus = nil }
        var listing = sourceListing
        let removed = listing.liveSharedRecordIDs.filter { $0.source == source }
        guard !removed.isEmpty else { return }
        listing.records.removeAll { removed.contains(Self.selectionID($0)) }
        for id in removed {
            listing.householdFetchedAtMilliseconds.removeValue(forKey: id)
            backupStatuses.removeValue(forKey: id.personalArchiveIdentity)
        }
        listing.liveSharedRecordIDs.subtract(removed)
        sourceListing = listing
        selectedIDs.subtract(removed)
    }
    private func containsRetiredHistory(_ liveIDs: Set<RecordsSelectionID>) -> Bool {
        liveIDs.contains { retiredHistories.contains($0.source) }
    }
    private func publishListing(_ batch: RecordsSnapshotBatch, startedIn generation: UUID,
                                backups: [ArchiveIdentity: EncryptedBackupStatus]? = nil) {
        // Independent recovered records can share an identity with a denied live record.
        // Only a batch carrying an older live read is invalidated by that denial.
        guard !containsRetiredHistory(batch.liveSharedRecordIDs) else { return }
        if generation == liveSharedGeneration || batch.liveSharedRecordIDs.isEmpty {
            if let context = exportContext, !context.stillAvailable(in: batch) {
                dismissPreparedFile()
                actionStatus = nil
            }
            if let backups {
                backupStatuses = backups
            } else if sourceListing.recoveredCopyIDsByRecord != batch.recoveredCopyIDsByRecord {
                backupStatuses = [:]
            }
            if !selectedMediaIDs.isEmpty {
                // A capture can change without changing the ledger revision or attachment ID.
                let reviewed = Self.attachments(in: currentRecords, selectedRecords: selectedIDs, selectedMedia: selectedMediaIDs)
                let refreshed = Self.attachments(in: batch.records, selectedRecords: selectedIDs, selectedMedia: selectedMediaIDs)
                selectedMediaIDs = selectedMediaIDs.filter { reviewed[$0] != nil && reviewed[$0] == refreshed[$0] }
            }
            verifiedLiveImportListing = true
            sourceListing = batch
        }
    }
    private func reloadListing(authorize: Authorization) async throws {
        let generation = liveSharedGeneration
        let batch = try await snapshot()
        try requireAuthorization(authorize)
        let listing = try await registry.refreshList(includingBackupsFor: batch.records, recoveredCopyIDs: batch.backupCopyIDs)
        try requireAuthorization(authorize)
        publishListing(batch, startedIn: generation, backups: listing.backups)
        recoveredRecords = listing.recovered
        selectedIDs.formIntersection(Set(currentRecords.map(Self.selectionID)))
    }
    func refresh() async {
        do {
            let authorize = try authorization()
            try await reloadListing(authorize: authorize)
        } catch { fail(error) }
    }
    func selectAll() { selectedIDs = Set(currentRecords.map(Self.selectionID)) }
    func prepareCookCopy(of record: ArchiveRecord) async {
        guard !busy, record.kind.supportsCookCopy, currentRecords.contains(record) else { return }
        selectedIDs = [Self.selectionID(record)]
        await prepareExport(.helperText)
    }
    func generateRecoveryKey() { recoveryKey = EncryptedArchive.generateKey() }
    enum ExportChoice { case encryptedRecovery, helperJSON, helperText, ownerText }
    func prepareExport(_ choice: ExportChoice) async {
        guard !busy else { return }
        busy = true; error = nil; dismissPreparedFile()
        defer { busy = false }
        do {
            let authorize = try authorization()
            let generation = liveSharedGeneration
            let requested = selectedIDs
            let mediaSelection = selectedMediaIDs
            let selectedKey = recoveryKey
            // Photo references can change independently of the ledger revision.
            // Retain the disclosed attachment bytes until the fresh listing is checked.
            let includedMedia = choice == .encryptedRecovery ? mediaSelection : []
            let disclosed = Self.attachments(in: currentRecords, selectedRecords: requested, selectedMedia: includedMedia)
            let previouslyLive = requested.intersection(sourceListing.liveSharedRecordIDs)
            let batch = try await snapshot()
            try requireAuthorization(authorize)
            let requestedLive = !requested.isDisjoint(with: batch.liveSharedRecordIDs)
            guard !containsRetiredHistory(previouslyLive), !containsRetiredHistory(batch.liveSharedRecordIDs),
                  generation == liveSharedGeneration || (previouslyLive.isEmpty && !requestedLive) else { throw ArchiveError.staleReview }
            publishListing(batch, startedIn: generation)
            let available = Set(batch.records.map(Self.selectionID))
            let refreshedMedia = Self.attachments(in: batch.records, selectedRecords: requested, selectedMedia: includedMedia)
            guard requested == selectedIDs, requested.isSubset(of: available), disclosed == refreshedMedia else {
                selectedIDs.formIntersection(available)
                let changedMedia = Set(disclosed.keys).union(refreshedMedia.keys).filter { disclosed[$0] != refreshedMedia[$0] }
                selectedMediaIDs.subtract(changedMedia)
                throw ArchiveError.exportSelectionChanged
            }
            let liveIDs = requested.intersection(batch.liveSharedRecordIDs)
            let records = batch.records.filter { requested.contains(Self.selectionID($0)) }.map { source -> ArchiveRecord in
                var record = source
                record.media = choice == .encryptedRecovery ? source.media?.filter { disclosed[Self.mediaSelectionID($0, record: source)] != nil } : nil
                if record.media?.isEmpty == true { record.media = nil }
                return record
            }
            guard !records.isEmpty else { throw ArchiveError.unavailable }
            if choice == .helperJSON || choice == .helperText { guard records.count == 1 else { throw ArchiveError.unsupportedProjection } }
            for record in records { try await validateRecord(record); try requireAuthorization(authorize) }
            let document: RecordsFileDocument
            let name: String
            var backup: EncryptedBackupIntent?
            switch choice {
            case .encryptedRecovery, .helperJSON:
                let kind: ArchiveKind = choice == .encryptedRecovery ? .personalRecovery : .helperShop
                // Export identity depends on source revisions, not file creation time.
                let revision = ArchiveCodec.digest(try ArchiveCodec.canonical(records.map { [$0.origin, $0.id, $0.revision] }.sorted { $0.lexicographicallyPrecedes($1) }))
                let envelope = try ArchiveCodec.make(records: records, kind: kind, origin: "selected-local-records", revision: revision, shopID: kind == .helperShop ? records.first?.id : nil)
                let data = choice == .encryptedRecovery ? try EncryptedArchive.seal(envelope, key: selectedKey) : try ArchiveCodec.encode(envelope)
                document = RecordsFileDocument(data: data, kind: choice == .encryptedRecovery ? .recovery : .helper)
                name = choice == .encryptedRecovery ? "Personal-recovery" : "Helper-copy"
                if choice == .encryptedRecovery {
                    backup = try await registry.prepareEncryptedBackup(records, recoveredCopyIDs: batch.backupCopyIDs)
                }
            case .helperText, .ownerText:
                let bounded = try ArchiveCodec.make(records: records, kind: choice == .ownerText ? .personalRecovery : .helperShop,
                    origin: "selected-local-records", revision: "readable-preview")
                _ = try ArchiveCodec.encode(bounded)
                let readableRecords = choice == .helperText ? bounded.payload.records : records
                let text = try readableRecords.map { record in
                    try exportText(record, owner: choice == .ownerText)
                }.joined(separator: "\n\n")
                document = RecordsFileDocument(data: Data(text.utf8), kind: .text)
                name = choice == .ownerText ? "Private-readable-records" : "Cook-copy"
            }
            try requireAuthorization(authorize)
            guard !containsRetiredHistory(liveIDs), liveIDs.isEmpty || generation == liveSharedGeneration else { throw ArchiveError.staleReview }
            guard selectedIDs == requested else { throw ArchiveError.exportSelectionChanged }
            if choice == .encryptedRecovery {
                let stillDisclosed = Self.attachments(in: currentRecords, selectedRecords: requested, selectedMedia: selectedMediaIDs)
                guard stillDisclosed == disclosed, recoveryKey == selectedKey else { throw ArchiveError.exportSelectionChanged }
            }
            preparedLiveIDs = liveIDs
            preparedIsPrivate = choice == .encryptedRecovery || choice == .ownerText
            preparedName = name
            let recoveredIDs = batch.copyIDsSupplying(requested)
            exportContext = ExportContext(authorize: authorize, backup: backup, selectedRecords: requested,
                                          disclosedMedia: disclosed, recoveredCopyIDs: recoveredIDs)
            preparedDocument = document
            publishOutcome(recordsText("Your file is ready to review and save."), requiresPreparedFile: true)
        } catch { fail(error, reveal: true) }
    }

    private func exportText(_ record: ArchiveRecord, owner: Bool) throws -> String {
        guard owner, let bytes = record.nativePayload else { return recordsReadableText(record, owner: owner) }
        let body: String
        switch record.kind {
        case .comparison:
            body = try RecordsNativeCodec.comparison(bytes).readableText()
        case .pickup:
            body = try PickupReadableRecord.text(RecordsNativeCodec.pickup(bytes), locale: recordsInterfaceLocale)
        case .ledger:
            body = try LedgerReadableRecord.text(bytes)
        case .recipe:
            return recordsReadableText(record, owner: true)
        case .sharedShop:
            return try SharedRecordArchiveAdapter.readable(record)
        case .sharedHistory:
            return try SharedHistoryArchiveAdapter.readable(record)
        }
        return ReadableArchive.heading(record, locale: recordsInterfaceLocale) + "\n" + body
    }

    enum ImportEntry {
        case recordsFile, recipeFile, manualRecipe, recipePage
        var usesFiles: Bool { self == .recordsFile || self == .recipeFile }
    }
    struct ImportPresentation: Identifiable {
        let id = UUID()
        let entry: ImportEntry
        fileprivate let authorize: Authorization
        fileprivate var correction: RecipeCorrection?
        fileprivate var savedRecipe: RecoveredRecord?
        fileprivate var savedRecipeContents: ImportedRecipe?
        var initialRecipe: ImportedRecipe? { correction?.recipe ?? savedRecipeContents }
    }
    fileprivate struct RecipeCorrection {
        let recipe: ImportedRecipe
        let row: ArchiveIdentity
        let reviewDigest: String
    }
    @Published private(set) var importPresentation: ImportPresentation?

    @discardableResult func beginImport(_ entry: ImportEntry) -> ImportPresentation? {
        guard !busy else { return nil }
        do {
            let presentation = ImportPresentation(entry: entry, authorize: try authorization())
            importPresentation = presentation
            return presentation
        } catch { fail(error); return nil }
    }
    /// Bind both the preview and the eventual share to these exact, still-readable copies.
    func cookbookAccess(for copies: [RecoveredRecord]) async throws -> Authorization {
        guard !busy, !copies.isEmpty, copies.allSatisfy({ $0.record.kind == .recipe && recoveredRecords.contains($0) })
        else { throw ArchiveError.staleReview }
        let authorize = try authorization()
        let current = try await registry.refreshList()
        try requireAuthorization(authorize)
        for copy in copies {
            guard current.contains(copy) else { throw ArchiveError.staleReview }
            try await validateRecord(copy.record)
            try requireAuthorization(authorize)
        }
        return { [weak self] in
            guard let self, authorize() else { return false }
            return copies.allSatisfy { self.recoveredRecords.contains($0) }
        }
    }
    func beginSavedRecipeEdit(_ saved: RecoveredRecord) async {
        guard !busy, saved.record.kind == .recipe, let bytes = saved.record.nativePayload else { return }
        busy = true
        defer { busy = false }
        do {
            let authorize = try authorization()
            guard try await registry.refreshList().contains(saved) else { throw ArchiveError.staleReview }
            try await validateRecord(saved.record)
            try requireAuthorization(authorize)
            let recipe = try JSONDecoder().decode(ImportedRecipe.self, from: bytes).validated()
            importPresentation = ImportPresentation(entry: .manualRecipe, authorize: authorize,
                savedRecipe: saved, savedRecipeContents: recipe)
        } catch { fail(error, reveal: true) }
    }
    @discardableResult func beginRecipeCorrection(_ row: RecoveryReviewRow) -> ImportPresentation? {
        guard !busy, let review, review.canApply, [.absent, .sibling].contains(row.disposition),
              review.rows.contains(row), let authorize = reviewAuthorization,
              let recipe = recipeReport?.recipes.first(where: { $0.id == row.record.revision }) else { return nil }
        guard authorize() else { invalidateForSourceErasure(); return nil }
        let correction = RecipeCorrection(recipe: recipe, row: row.id, reviewDigest: review.envelope.canonicalPayloadDigest)
        let presentation = ImportPresentation(entry: .manualRecipe, authorize: authorize, correction: correction)
        importPresentation = presentation
        return presentation
    }

    func dismissImport(_ presentation: ImportPresentation) {
        if importPresentation?.id == presentation.id { importPresentation = nil }
    }
    private func accepts(_ presentation: ImportPresentation) -> Bool {
        guard importPresentation?.id == presentation.id else { return false }
        guard presentation.authorize() else { invalidateForSourceErasure(); return false }
        return true
    }
    func finishFileImport(_ result: Result<URL, Error>, from presentation: ImportPresentation) async {
        guard presentation.entry.usesFiles, accepts(presentation) else { return }
        dismissImport(presentation)
        switch result {
        case .success(let url):
            await importFile(url, recipes: presentation.entry == .recipeFile, authorize: presentation.authorize)
        case .failure(let error):
            if !Self.fileSelectionCancelled(error) { fail(error, reveal: true) }
        }
    }

    func importFile(_ url: URL, recipes: Bool) async {
        guard !busy else { return }
        do {
            let authorize = try authorization()
            await importFile(url, recipes: recipes, authorize: authorize)
        } catch { fail(error, reveal: true) }
    }
    private func importFile(_ url: URL, recipes: Bool, authorize: @escaping Authorization) async {
        guard !busy else { return }
        busy = true; review = nil; reviewAuthorization = nil; recipeReport = nil; error = nil
        defer { busy = false }
        do {
            let paprika = recipes && url.pathExtension.lowercased() == "paprikarecipes"
            let maximum = paprika ? PaprikaCollection.maximumCollectionBytes : ArchiveCodec.maximumFileBytes
            let data = try await RecordsFileDocument.readPickedBytes(at: url, maximum: maximum)
            try Task.checkCancellation()
            try requireAuthorization(authorize)
            if paprika {
                try await stageRecipeDocument(data, paprika: true, authorize: authorize)
            } else if recipes {
                if let (report, records) = try RecipeDraftFile.readIfPresent(data) {
                    try await stageRecipeReview(report, records: records, authorize: authorize)
                } else {
                    try await stageRecipeDocument(data, authorize: authorize)
                }
            } else {
                try ArchiveCodec.preflight(data)
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ArchiveError.malformed
                }
                let envelope = object["algorithm"] != nil ? try EncryptedArchive.open(data, key: recoveryKey) : try ArchiveCodec.decode(data)
                try await stage(envelope, authorize: authorize)
            }
        } catch { fail(error, reveal: true) }
    }
    func sharedRecipeLinks(from presentation: ImportPresentation) async throws -> [SharedCaptureEntry] {
        guard presentation.entry == .recipePage, accepts(presentation) else { throw ArchiveError.unavailable }
        let links = try await captureInbox().pendingRecipes(now: Date())
        guard accepts(presentation) else { throw ArchiveError.unavailable }
        return links
    }
    func removeSharedRecipeLink(_ link: SharedCaptureEntry, from presentation: ImportPresentation) async throws {
        guard presentation.entry == .recipePage, accepts(presentation) else { throw ArchiveError.unavailable }
        try await captureInbox().discard(link, now: Date())
    }

    func importRecipePage(_ address: String, from presentation: ImportPresentation,
                          read: (String) async throws -> Data = RecipePageReader.document(at:)) async throws {
        guard !busy, presentation.entry == .recipePage, accepts(presentation) else { throw ArchiveError.unavailable }
        let data = try await read(address)
        try Task.checkCancellation()
        guard !busy, accepts(presentation) else { throw ArchiveError.unavailable }
        busy = true
        error = nil
        defer { busy = false }
        try await stageRecipeDocument(data, authorize: presentation.authorize)
    }

    func stagePartialRecipeLink(_ address: String, from presentation: ImportPresentation) async throws {
        guard !busy, presentation.entry == .recipePage, accepts(presentation) else { throw ArchiveError.unavailable }
        let recipe = try RecipePageReader.partialRecipe(at: address)
        busy = true
        defer { busy = false }
        let json = try JSONSerialization.data(withJSONObject: ["@type": "Recipe", "name": recipe.title, "url": address.trimmingCharacters(in: .whitespacesAndNewlines)])
        try await stageRecipeDocument(json, authorize: presentation.authorize)
    }

    /// Local caption and OCR drafts use the same duplicate, erasure and version review as recipe files.
    func stageMealPrepPost(_ batch: MealPrepBatch) async throws {
        guard !busy, review == nil, importPresentation == nil else { throw ArchiveError.unavailable }
        let authorize = try authorization()
        busy = true
        defer { busy = false }
        error = nil
        try await stageRecipeDocument(batch.libraryDocument(), authorize: authorize)
    }

    private func stageRecipeDocument(_ data: Data, paprika: Bool = false, authorize: @escaping Authorization) async throws {
        let saved = try await registry.refreshList()
        try Task.checkCancellation()
        try requireAuthorization(authorize)
        let (report, records) = try await Self.readRecipeCollection(data, paprika: paprika, saved: saved.map(\.record))
        try Task.checkCancellation()
        try requireAuthorization(authorize)
        if records.isEmpty {
            discardImportReview()
            recipeReport = report
            let message = recordsText(report.skippedRows == 0 ? "These recipes are already saved." : "No new recipes were saved.")
            publishOutcome([message, report.localizedSummary, report.localizedUnsupportedFields].compactMap { $0 }.joined(separator: "\n"))
            return
        }
        try await stageRecipeReview(report, records: records, authorize: authorize)
    }

    private nonisolated static func readRecipeCollection(_ data: Data, paprika: Bool, saved: [ArchiveRecord]) async throws
        -> (RecipeImportReport, [ArchiveRecord]) {
        if paprika { return try PaprikaCollection.stageRecords(data, saved: saved) }
        var correctedSources = Set<String>()
        let existing = saved.compactMap { record -> ImportedRecipe? in
            guard record.kind == .recipe, let bytes = record.nativePayload else { return nil }
            let recipe = try? JSONDecoder().decode(ImportedRecipe.self, from: bytes)
            if record.origin == "recipe-library-v1", record.parentRevision == record.id,
               recipe?.id == record.revision { correctedSources.insert(record.id) }
            if PaprikaCollection.isTracked(record), recipe?.id == record.revision, let original = record.parentRevision {
                correctedSources.insert(original)
            }
            return recipe
        }
        let report = try RecipeImporter.stage(data, existing: existing, existingSourceIDs: correctedSources)
        let records = try report.recipes.map { try $0.archiveRecord(origin: "recipe-library-v1", savedAt: Date(timeIntervalSince1970: 0)) }
        return (report, records)
    }

    func stageManualRecipe(_ recipe: ImportedRecipe, from presentation: ImportPresentation) async throws {
        guard !busy, presentation.entry == .manualRecipe, accepts(presentation) else { throw ArchiveError.unavailable }
        busy = true; error = nil
        defer { busy = false }
        if let correction = presentation.correction {
            try await restageCorrectedRecipe(recipe, correction: correction, authorize: presentation.authorize)
            return
        }
        var record = try recipe.archiveRecord(origin: "recipe-library-v1", savedAt: Date(timeIntervalSince1970: 0))
        if let saved = presentation.savedRecipe {
            guard try await registry.refreshList().contains(saved), accepts(presentation) else { throw ArchiveError.staleReview }
            // Bind the new revision to the original source and its erasure history.
            record = try PaprikaCollection.correctedRecord(recipe, previous: saved.record)
        }
        guard let data = record.nativePayload else { throw ArchiveError.invalidRecipe }
        let corrected = try JSONDecoder().decode(ImportedRecipe.self, from: data)
        try await stageRecipeReview(.manual(corrected), records: [record], authorize: presentation.authorize)
    }
    private func restageCorrectedRecipe(_ recipe: ImportedRecipe, correction: RecipeCorrection,
                                        authorize: @escaping Authorization) async throws {
        guard let review, review.canApply, var report = recipeReport,
              review.envelope.canonicalPayloadDigest == correction.reviewDigest,
              let row = review.rows.first(where: { $0.id == correction.row && [.absent, .sibling].contains($0.disposition) }),
              let index = report.recipes.firstIndex(of: correction.recipe) else { throw ArchiveError.staleReview }

        let updated = try PaprikaCollection.correctedRecord(recipe, previous: row.record)
        guard !review.rows.contains(where: { other in
            guard other.id != row.id, other.record.revision == updated.revision else { return false }
            return other.record.id == updated.id || (!PaprikaCollection.isTracked(other.record) && !PaprikaCollection.isTracked(updated))
        }) else { throw ArchiveError.conflict }
        guard let data = updated.nativePayload else { throw ArchiveError.invalidRecipe }
        report.recipes[index] = try JSONDecoder().decode(ImportedRecipe.self, from: data)
        let records = review.rows.map { $0.id == row.id ? updated : $0.record }
        try await restageRecipeBatch(report, records: records, previous: review, authorize: authorize)
    }

    func renameCookbookCategory(_ source: String, to destination: String, reviewed: [RecoveredRecord]) async -> Bool {
        guard !busy, review == nil else { return false }
        busy = true
        defer { busy = false }
        do {
            let authorize = try authorization()
            let name = destination.trimmingCharacters(in: .whitespacesAndNewlines)
            try await registry.renameCookbookCategory(source, to: name.isEmpty ? nil : name, reviewed: reviewed, authorize: authorize)
            try requireAuthorization(authorize)
            if !Set(lastImportIDs).isDisjoint(with: reviewed.map(\.id)) { lastImportIDs = [] }
            dismissPreparedFile()
            try await reloadListing(authorize: authorize)
            return true
        } catch { fail(error); return false }
    }

    func mapCookbookCategory(_ source: String, to destination: String, reviewed: RecoveryReview) async -> Bool {
        guard !busy, let current = review, current.envelope.canonicalPayloadDigest == reviewed.envelope.canonicalPayloadDigest,
              current.canApply, var report = recipeReport, let authorize = reviewAuthorization else { return false }
        busy = true
        defer { busy = false }
        do {
            try requireAuthorization(authorize)
            let name = destination.trimmingCharacters(in: .whitespacesAndNewlines)
            let records = try current.rows.map { row -> ArchiveRecord in
                guard [.absent, .sibling].contains(row.disposition) else { return row.record }
                return try PaprikaCollection.mapCategory(source, to: name.isEmpty ? nil : name, in: row.record)
            }
            report.recipes = try records.map { record in
                guard let bytes = record.nativePayload else { throw ArchiveError.invalidRecipe }
                return try JSONDecoder().decode(ImportedRecipe.self, from: bytes)
            }
            try await restageRecipeBatch(report, records: records, previous: current, authorize: authorize)
            return true
        } catch { fail(error); return false }
    }

    func skipRecipe(_ row: RecoveryReviewRow) async {
        guard !busy, let review, review.canApply, review.rows.contains(row),
              var report = recipeReport, let authorize = reviewAuthorization,
              let index = report.recipes.firstIndex(where: { $0.id == row.record.revision }) else { return }
        busy = true
        defer { busy = false }
        do {
            try requireAuthorization(authorize)
            if review.rows.count == 1 {
                guard recipeVersionChoices.contains(row.id) else { return }
                cancelReview()
                return
            }
            report.recipes.remove(at: index)
            report.skippedRows += 1
            try await restageRecipeBatch(report, records: review.rows.filter { $0.id != row.id }.map(\.record), previous: review, authorize: authorize)
        } catch { fail(error) }
    }

    private func restageRecipeBatch(_ report: RecipeImportReport, records: [ArchiveRecord], previous: RecoveryReview,
                                   authorize: @escaping Authorization) async throws {
        let selected = previous.rows.filter { acceptedRecipeVersions.contains($0.id) }
        try await stageRecipeReview(report, records: records, authorize: authorize)
        guard let review, review.registryGeneration == previous.registryGeneration else { return }
        acceptedRecipeVersions = Set(selected.filter { review.rows.contains($0) }.map(\.id)).intersection(recipeVersionChoices)
    }

    private func stageRecipeReview(_ report: RecipeImportReport, records: [ArchiveRecord],
                                   authorize: @escaping Authorization) async throws {
        let envelope = try ArchiveCodec.make(records: records, kind: .personalRecovery, origin: "recipe-library-v1",
                                             revision: ArchiveCodec.digest(try ArchiveCodec.canonical(report.recipes)))
        try await stage(envelope, authorize: authorize, reviewRecipes: true)
        try requireAuthorization(authorize)
        recipeReport = report
    }

    func prepareRecipeDraft() async -> Bool {
        guard !busy, recipeReport != nil, let review, review.canApply, let authorize = reviewAuthorization else { return false }
        busy = true
        defer { busy = false }
        do {
            try requireAuthorization(authorize)
            let current = try await registry.review(review.envelope)
            try requireAuthorization(authorize)
            guard self.review?.envelope.canonicalPayloadDigest == review.envelope.canonicalPayloadDigest,
                  current.canApply, current.registryGeneration == review.registryGeneration else { throw ArchiveError.staleReview }
            let bytes = try RecipeDraftFile.encode(review.rows.map(\.record))
            let digest = review.envelope.canonicalPayloadDigest
            let stillReviewing: Authorization = { [weak self] in
                authorize() && self?.review?.envelope.canonicalPayloadDigest == digest
            }
            dismissPreparedFile()
            preparedName = "Recipe-review"
            preparedIsPrivate = true
            exportContext = ExportContext(authorize: stillReviewing, backup: nil, selectedRecords: [], disclosedMedia: [:], recoveredCopyIDs: [])
            preparedDocument = RecordsFileDocument(data: bytes, kind: .recipeDraft)
            return true
        } catch { fail(error, reveal: true); return false }
    }

    private var reviewAuthorization: Authorization?
    private func stage(_ envelope: ArchiveEnvelope, authorize: @escaping Authorization, reviewRecipes: Bool = false) async throws {
        for record in envelope.payload.records { try await validateRecord(record); try requireAuthorization(authorize) }
        let liveSources = Set(sourceListing.liveSharedRecordIDs.map(\.source))
        if envelope.documentKind == .personalRecovery,
           envelope.payload.records.contains(where: { $0.nativePayload != nil && liveSources.contains(Self.selectionID($0).source) }) {
            verifiedLiveImportListing = false
            do { try await reloadListing(authorize: authorize) }
            catch {
                try Task.checkCancellation()
                try requireAuthorization(authorize)
                // The file can still be reviewed without a fresh household comparison.
            }
        }
        let staged: RecoveryReview
        let choices: Set<ArchiveIdentity>
        if reviewRecipes {
            (staged, choices) = try await registry.reviewRecipeVersions(envelope)
        } else {
            staged = try await registry.review(envelope)
            choices = []
        }
        try Task.checkCancellation()
        try requireAuthorization(authorize)
        reviewAuthorization = authorize
        recipeVersionChoices = choices
        acceptedRecipeVersions = []
        review = staged
        actionStatus = nil
    }
    private func validateRecord(_ record: ArchiveRecord) async throws {
        try RecordsMediaCodec.validate(record)
        if record.kind == .recipe, let data = record.nativePayload {
            do {
                let recipe = try JSONDecoder().decode(ImportedRecipe.self, from: data)
                _ = try recipe.validated()
                guard try ArchiveCodec.canonical(recipe) == data else { throw ArchiveError.unsupportedRecord }
            } catch { throw ArchiveError.invalidRecipe }
        }
        // Every projection must reconcile erasure, including helper-only records.
        try await validate(record)
    }
    private func discardImportReview() { review = nil; reviewAuthorization = nil; recipeReport = nil }
    func cancelReview() { discardImportReview(); publishOutcome(recordsText("Import cancelled. Your records are unchanged.")) }
    func applyReviewedImport() async {
        guard !busy, let review, recipeVersionsReviewed else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let authorize = try authorization()
            guard reviewAuthorization?() == true else { invalidateForSourceErasure(); throw ArchiveError.unavailable }
            for record in review.envelope.payload.records {
                try await validateRecord(record); try requireAuthorization(authorize)
                guard reviewAuthorization?() == true else { invalidateForSourceErasure(); throw ArchiveError.unavailable }
            }
            let result = try await registry.apply(review)
            guard authorize(), reviewAuthorization?() == true else {
                if !result.insertedCopyIDs.isEmpty { try await registry.undoImport(insertedCopyIDs: result.insertedCopyIDs) }
                invalidateForSourceErasure(); throw ArchiveError.unavailable
            }
            lastImportIDs = result.insertedCopyIDs
            self.review = nil; reviewAuthorization = nil; recipeReport = nil
            try await reloadListing(authorize: authorize)
            if result.records.isEmpty {
                publishOutcome(recordsText("This file contains no records to recover."))
            } else if result.insertedCount == 0 {
                let copyIDs = Set(result.records.map(\.id))
                guard copyIDs.isSubset(of: recoveredRecords.map(\.id)) else { throw ArchiveError.staleReview }
                publishOutcome(recordsText("Opened the existing recovered copies. Nothing was duplicated."), reopenedCopyIDs: copyIDs)
            } else {
                publishOutcome(recordsText("Saved separate recovered copies. Your current work is unchanged."))
            }
        } catch { fail(error) }
    }
    func undoImport() async {
        guard !lastImportIDs.isEmpty else { return }
        do {
            let authorize = try authorization()
            cancelRecoveredOpen()
            let removed = lastImportIDs
            try await registry.undoImport(insertedCopyIDs: removed)
            if let context = exportContext, !context.recoveredCopyIDs.isDisjoint(with: removed) {
                dismissPreparedFile()
            }
            discardImportReview()
            lastImportIDs = []
            try await cleanupRecovered?()
            try requireAuthorization(authorize)
            try await reloadListing(authorize: authorize)
            publishOutcome(recordsText("The imported batch was undone."))
        }
        catch { fail(error) }
    }
    func openRecovered(_ record: RecoveredRecord) async {
        let generation = recoveredOpenGeneration
        do {
            let authorize = try authorization()
            try await validateRecord(record.record); try requireAuthorization(authorize)
            guard recoveredOpenGeneration == generation else { return }
            try await open(record); try requireAuthorization(authorize)
            guard recoveredOpenGeneration == generation else { return }
            if record.record.kind != .recipe { lastImportIDs = [] }
        } catch { if recoveredOpenGeneration == generation { fail(error) } }
    }
    private func cancelRecoveredOpen() { recoveredOpenGeneration = UUID(); willRemoveRecovered() }
    struct DeletionReview: Identifiable {
        fileprivate enum Target {
            case source(ArchiveRecord), recovered(RecoveryDeletionReview)
        }
        let id = UUID()
        let title: String
        fileprivate let target: Target
        fileprivate let authorize: Authorization
    }
    func deletionMessage(for review: DeletionReview) -> String {
        let scope: String
        let canUndo: Bool
        switch review.target {
        case .source:
            scope = recordsText("Deleting this record also deletes its recovered copies on this iPhone. Files you already exported are unaffected.")
            canUndo = sourceUndo != nil
        case let .recovered(copies):
            let count = String(format: recordsText("Recovered copies selected for deletion: %lld."), Int64(copies.count))
            let effect = cleanupRecovered == nil
                ? recordsText("The original records and exported files are unaffected.")
                : recordsText("Their separate workspaces will also be deleted. The original records and exported files are unaffected.")
            scope = count + "\n\n" + effect
            canUndo = cleanupRecovered == nil
        }
        let undo = canUndo ? recordsText("You can undo this deletion during this app session.") : recordsText("This cannot be undone.")
        return scope + " " + undo
    }
    func reviewRecoveredDeletion(_ scope: RecoveryDeleteScope, title: String) -> DeletionReview? {
        do {
            let authorize = try authorization()
            let copies = RecoveryDeletionReview(scope: scope, displayedCopies: recoveredRecords)
            guard copies.count > 0 else { throw ArchiveError.unavailable }
            return DeletionReview(title: title, target: .recovered(copies), authorize: authorize)
        } catch { fail(error, reveal: true); return nil }
    }
    func reviewSourceDeletion(_ record: ArchiveRecord) -> DeletionReview? {
        do {
            let authorize = try authorization()
            guard canDeleteSource(record), currentRecords.contains(where: { Self.selectionID($0) == Self.selectionID(record) }) else {
                throw ArchiveError.deletionSelectionChanged
            }
            return DeletionReview(title: recordsTitle(record), target: .source(record), authorize: authorize)
        } catch { fail(error, reveal: true); return nil }
    }
    func confirmDeletion(_ review: DeletionReview) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let authorize = review.authorize
            try requireAuthorization(authorize)
            let outcome: String
            switch review.target {
            case let .source(record):
                guard let deleteSource, deletable(record) else { throw ArchiveError.unavailable }
                if exportContext?.selectedRecords.contains(where: { $0.source == Self.selectionID(record).source }) == true {
                    dismissPreparedFile()
                }
                try await deleteSource(record, authorize)
                canUndoSourceDeletion = sourceUndo != nil
                outcome = recordsText("The selected source was deleted from this iPhone.")
            case let .recovered(copies):
                cancelRecoveredOpen()
                let token = try await registry.delete(copies)
                if let context = exportContext, !context.recoveredCopyIDs.isDisjoint(with: copies.copyIDs) {
                    dismissPreparedFile()
                }
                if let cleanupRecovered {
                    deleteUndo = nil
                    await registry.discardUndo()
                    try await cleanupRecovered()
                    outcome = recordsText("The recovered copies and their separate workspaces were permanently deleted from this iPhone.")
                } else {
                    deleteUndo = token
                    outcome = recordsText("Deleted from this iPhone. Undo is available until you leave the app.")
                }
            }
            discardImportReview()
            try requireAuthorization(authorize)
            try await reloadListing(authorize: authorize)
            publishOutcome(outcome)
        }
        catch ArchiveError.deletionSelectionChanged {
            do {
                try requireAuthorization(review.authorize)
                try await reloadListing(authorize: review.authorize)
                fail(ArchiveError.deletionSelectionChanged, reveal: true)
            } catch { fail(error, reveal: true) }
        } catch { fail(error) }
    }
    func undoRecoveredDeletion() async {
        guard let token = deleteUndo else { return }
        do {
            let authorize = try authorization()
            try await registry.undoDelete(token)
            discardImportReview()
            deleteUndo = nil
            let recovered = try await registry.refreshList()
            try requireAuthorization(authorize)
            recoveredRecords = recovered
            publishOutcome(recordsText("Deletion undone."))
        } catch { fail(error) }
    }
    func undoCurrentDeletion() async {
        guard let sourceUndo, canUndoSourceDeletion else { return }
        do { error = nil; try await sourceUndo(); discardImportReview(); canUndoSourceDeletion = false; await refresh(); if error == nil { publishOutcome(recordsText("Deletion undone.")) } } catch { fail(error) }
    }
    func reviewWholeLedgerDeletion() async {
        guard !busy, let wholeLedgerDeletionAction else { return }
        busy = true; defer { busy = false }
        do { try await wholeLedgerDeletionAction() }
        catch LedgerDeletionError.pendingSave {
            error = nil; actionStatus = ActionStatus(text: recordsText("Retry or discard the pending shopping-list save before reviewing ledger deletion."))
        } catch { fail(error) }
    }
    /// Clear cached disclosures and pending imports before retiring a source. A new
    /// snapshot can only repopulate them after composition rechecks tombstones.
    func invalidateForSourceErasure() {
        importPresentation = nil
        recoveredOpenGeneration = UUID()
        dismissPreparedFile(); recoveryKey = ""; selectedIDs = []; selectedMediaIDs = []
        review = nil; reviewAuthorization = nil; recipeReport = nil; lastImportIDs = []; deleteUndo = nil; canUndoSourceDeletion = false
        sourceListing = RecordsSnapshotBatch(); recoveredRecords = []; backupStatuses = [:]; actionStatus = nil; actionOutcomeID = nil; error = nil
    }
    func dismissPreparedFile() {
        activeFileSave = nil
        exportContext = nil
        preparedDocument = nil
        preparedLiveIDs.removeAll()
        if actionStatus?.requiresPreparedFile == true {
            actionStatus = nil
            actionOutcomeID = nil
        }
    }

    func backupDateText(for record: ArchiveRecord) -> String? {
        guard record.nativePayload != nil, let status = backupStatuses[Self.selectionID(record).personalArchiveIdentity] else { return nil }
        return RecordsDatePresentation.encryptedBackupSavedAt(status.savedAtMilliseconds, currentRevision: status.revisions.contains(record.revision))
    }

    func beginFileSave() -> UUID? {
        guard preparedDocument != nil, let context = exportContext else { return nil }
        guard context.authorize() else { invalidateForSourceErasure(); return nil }
        let id = UUID()
        activeFileSave = (id, false)
        return id
    }

    func finishFileSave(_ id: UUID, result: Result<Void, Error>, at date: Date = .now) async {
        guard activeFileSave?.id == id, activeFileSave?.completing == false, let context = exportContext else { return }
        activeFileSave?.completing = true
        let savingDraft = preparedDocument?.kind == .recipeDraft
        defer {
            if activeFileSave?.id == id {
                activeFileSave = nil
                if savingDraft { dismissPreparedFile() }
            }
        }
        guard context.authorize() else { invalidateForSourceErasure(); return }
        if case let .failure(error) = result {
            if Self.fileSelectionCancelled(error) {
                publishOutcome(recordsText("Save cancelled. Your file is still ready."), requiresPreparedFile: !savingDraft)
            } else { fail(error, reveal: true) }
            return
        }
        guard let backup = context.backup else { publishOutcome(recordsText("File saved.")); return }
        do {
            try await registry.recordSuccessfulBackup(backup, savedAtMilliseconds: ArchiveCodec.milliseconds(date))
            let generation = liveSharedGeneration
            let updated = try await registry.lastEncryptedBackups(for: currentRecords, recoveredCopyIDs: sourceListing.backupCopyIDs)
            guard context.authorize(), activeFileSave?.id == id, generation == liveSharedGeneration else { return }
            backupStatuses = updated
            publishOutcome(recordsText("Encrypted recovery file saved."))
        } catch {
            guard context.authorize(), activeFileSave?.id == id else { return }
            publishOutcome(recordsText("File saved. Its backup date is unavailable on this iPhone."))
        }
    }

    private static func fileSelectionCancelled(_ error: Error) -> Bool {
        let underlying = error as NSError
        return error is CancellationError || (underlying.domain == NSCocoaErrorDomain && underlying.code == NSUserCancelledError)
    }
    private func authorization() throws -> Authorization {
        guard let authorize = beginAuthorization(), authorize() else { invalidateForSourceErasure(); throw ArchiveError.unavailable }
        return authorize
    }
    private func requireAuthorization(_ authorize: Authorization) throws {
        guard authorize() else { invalidateForSourceErasure(); throw ArchiveError.unavailable }
    }
    private func publishOutcome(_ text: String, reopenedCopyIDs: Set<String> = [], requiresPreparedFile: Bool = false) {
        error = nil
        actionStatus = ActionStatus(text: text, reopenedCopyIDs: reopenedCopyIDs, requiresPreparedFile: requiresPreparedFile)
        actionOutcomeID = UUID()
    }
    private func fail(_ error: Error, reveal: Bool = false) {
        self.error = error as? ArchiveError ?? .unavailable
        actionStatus = nil; actionOutcomeID = reveal ? UUID() : nil
    }
}

var recordsInterfaceLocale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }
func recordsReadableText(_ record: ArchiveRecord, owner: Bool, locale: Locale = recordsInterfaceLocale) -> String {
    let language = locale.language.languageCode?.identifier ?? "en"
    return ReadableArchive.text([record], owner: owner, locale: locale) { line in
        let literal = line.originalAmount
        guard let unit = UnitOfMeasure(rawValue: line.originalUnit) else {
            return [literal, line.originalUnit].filter { !$0.isEmpty }.joined(separator: " ")
        }
        if let amount = try? ListQuantityParser.numericAmount(literal) {
            return pQuantity(literal, unit: unit, singular: amount == .one, language: language)
        }
        // List imports can retain the entire original ingredient, including its unit.
        var tokens = ListQuantityParser.itemTokens(literal)
        if let amount = try? ListQuantityParser.takeAmount(from: &tokens, allowingWords: true) {
            if tokens.isEmpty { return pQuantity(literal, unit: unit, singular: amount == .one, language: language) }
            let writtenUnit = ListQuantityParser.takeUnit(from: &tokens)
            if writtenUnit == unit || (writtenUnit == nil && unit == .count) { return literal }
        }
        let label = pUnitLabel(unit, singular: false, language: language)
        return [literal, label].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

func recordsText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Records") }

extension RecipeImportReport {
    var localizedSummary: String {
        let ready = recordsText(recipes.count == 1 ? "recipe ready" : "recipes ready")
        let duplicates = recordsText(duplicateCount == 1 ? "duplicate" : "duplicates")
        let skipped = recordsText(skippedRows == 1 ? "row skipped" : "rows skipped")
        return "\(recipes.count) \(ready) · \(duplicateCount) \(duplicates) · \(skippedRows) \(skipped)"
    }
    var localizedUnsupportedFields: String? {
        guard !unsupportedFields.isEmpty else { return nil }
        return recordsText("Unsupported fields: ") + unsupportedFields.joined(separator: ", ")
    }
}

/// Localize app-generated headings without changing archive identity or user wording.
func recordsTitle(_ record: ArchiveRecord) -> String {
    if record.kind == .ledger && record.id == "meal-library" { return recordsText("Reusable dinners") }
    if record.kind == .ledger && record.id == "shopping-library" { return shoppingText("Shopping kits and standing list") }
    if record.kind == .sharedShop && record.title == "Shared pickup" { return recordsText("Shared pickup record") }
    if record.kind == .sharedHistory && record.title == "Shared pickup history" { return recordsText("Shared pickup history") }
    return record.title.isEmpty ? recordsText("Untitled record") : record.title
}
