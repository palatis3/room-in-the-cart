import SwiftUI
import Foundation
import CoreDomain
import LocalStore
import DeviceSurfaces
import RecordArchive
import HouseholdClient

/// The records boundary owns explicit domain projections. Databases, credentials,
/// consent, membership and grants are never archive payloads.
private struct RecordsLedgerDocument: Codable {
    let formatVersion: Int
    let workspace: LedgerWorkspace
}

/// Persisted planning evidence only. Runtime DinnerAccessContext is deliberately
/// absent; restoring these facts cannot restore membership, budget access or seats.
private struct RecordsPlanningProjection: Codable {
    let revisionID: UUID
    let acceptedDinners: [AcceptedDinner]
    let freeReusableDinnerID: UUID?
    let additionalFreeReusableDinnerIDs: [UUID]?
    let rotations: [DinnerRotation]
    let portionBindings: [DinnerPortionBinding]
    let protectedDays: [DinnerProtectedDay]
    let weekNotes: [DinnerWeekNote]
    let prepTasks: DinnerPrepRecords?
    let ideas: [DinnerIdeaDraft]
    let proposals: [DinnerProposal]
    let applyReceipts: [DinnerApplyReceipt]
    let quotePairs: [TwoStoreQuotePair]
    init(_ state: DinnerPlanningState, shop: ShoppingLedger?) {
        revisionID = state.revisionID
        if let shop {
            proposals = state.proposals.filter { $0.shopID == shop.id }
            applyReceipts = state.applyReceipts.filter { $0.proposal.shopID == shop.id }
            let referenced = Set((proposals + applyReceipts.map(\.proposal)).flatMap { proposal in
                proposal.changes.compactMap { change -> UUID? in
                    if case .choose(let chosen) = change { return chosen.acceptedDinnerID }; return nil
                }
            })
            let accepted = state.acceptedDinners.filter { dinner in
                referenced.contains(dinner.id) || shop.mealOccurrences.contains {
                    $0.templateID == dinner.template.id && $0.templateRevision == dinner.template.revision
                }
            }
            acceptedDinners = accepted
            let favorites = state.freeReusableDinnerIDs.filter { id in accepted.contains(where: { $0.id == id }) }
            freeReusableDinnerID = favorites.first
            additionalFreeReusableDinnerIDs = favorites.count > 1 ? Array(favorites.dropFirst()) : nil
            rotations = []
            let occurrenceIDs = Set(shop.mealOccurrences.map(\.id))
            portionBindings = state.portionBindings.filter { occurrenceIDs.contains($0.occurrenceID) }
            protectedDays = state.protectedDays.filter { $0.shopID == shop.id }
            weekNotes = state.weekNotes.filter { $0.shopID == shop.id }
            let prep = state.prepTasks.filter { $0.shopID == shop.id }
            prepTasks = DinnerPrepRecords(tasks: prep, schedules: state.serveSchedules.filter { $0.shopID == shop.id })
            let ideaIDs = Set(acceptedDinners.compactMap(\.sourceIdeaID))
            ideas = state.ideas.filter { ideaIDs.contains($0.id) }
            quotePairs = state.quotePairs.filter { $0.shopID == shop.id }
        } else {
            acceptedDinners = state.acceptedDinners; freeReusableDinnerID = state.freeReusableDinnerID
            additionalFreeReusableDinnerIDs = state.additionalFreeReusableDinnerIDs
            rotations = state.rotations; ideas = state.ideas
            prepTasks = nil; portionBindings = []; protectedDays = []; weekNotes = []; proposals = []; applyReceipts = []; quotePairs = []
        }
    }
    func decoded() throws -> DinnerPlanningState {
        try JSONDecoder().decode(DinnerPlanningState.self, from: ArchiveCodec.canonical(self))
    }
}

@MainActor enum RecordsNativeCodec {
    /// These domain fields encode sets or UUID-keyed dictionaries as JSON arrays.
    /// Sort only those schema-defined unordered collections; preserve recipe/list order.
    static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let object = try JSONSerialization.jsonObject(with: ArchiveCodec.canonical(value))
        func normalize(_ value: Any, key: String? = nil) throws -> Any {
            if let object = value as? [String: Any] {
                return try object.reduce(into: [String: Any]()) { result, pair in
                    result[pair.key] = try normalize(pair.value, key: pair.key)
                }
            }
            if let array = value as? [Any] {
                if let key, ["flexible", "undoneProposals"].contains(key), let strings = array as? [String] { return strings.sorted() }
                if let key, ["frozenQuotes", "decisions"].contains(key) {
                    guard array.count.isMultiple(of: 2) else { throw ArchiveError.unsupportedRecord }
                    var pairs: [(String, Any)] = []
                    for index in stride(from: 0, to: array.count, by: 2) {
                        guard let id = array[index] as? String else { throw ArchiveError.unsupportedRecord }
                        pairs.append((id, try normalize(array[index + 1])))
                    }
                    return pairs.sorted { $0.0 < $1.0 }.flatMap { [$0.0 as Any, $0.1] }
                }
                return try array.map { try normalize($0) }
            }
            return value
        }
        return try JSONSerialization.data(withJSONObject: normalize(object), options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func comparison(_ data: Data) throws -> SavedPayload {
        try ArchiveCodec.preflight(data)
        let payload = try JSONDecoder().decode(SavedPayload.self, from: data)
        guard payload.formatVersion == 1 else { throw ArchiveError.unsupportedVersion }
        let request = try ComparisonModel(draft: payload.draft).request()
        let computed = try PackComparison.evaluate(request)
        if let version = payload.calculationVersion {
            guard version == SavedPayload.currentCalculationVersion,
                  payload.roundingPolicy == SavedPayload.roundingPolicy(for: payload.draft.currency),
                  payload.normalizedRequest == request, payload.answer == computed else { throw ArchiveError.unsupportedRecord }
        } else {
            guard payload.normalizedRequest == nil, payload.answer == nil, payload.roundingPolicy == nil else { throw ArchiveError.unsupportedRecord }
        }
        return payload
    }
    static func ledger(_ data: Data) throws -> LedgerWorkspace {
        try ArchiveCodec.preflight(data)
        return try LedgerModel.validatePayload(data)
    }
    static func ledgerScope(_ workspace: LedgerWorkspace, shop: ShoppingLedger, feedbackOwner: String? = nil) throws -> LedgerWorkspace {
        let planning = try RecordsPlanningProjection(workspace.dinnerPlanning, shop: shop).decoded()
        var value = LedgerWorkspace(shops: [shop], mealTemplates: [], selectedShopID: shop.id, dinnerPlanning: planning,
            packSelections: workspace.packSelections.filter { $0.shopID == shop.id })
        value.listLayout = workspace.listLayout.scoped(to: shop)
        value.copyPrivateMealFeedback(from: workspace, owner: feedbackOwner, includeRecipes: false)
        try value.validate()
        return value
    }
    static func shoppingLibrary(_ workspace: LedgerWorkspace) -> LedgerWorkspace? {
        let lists = workspace.shoppingLists.librarySelection
        guard lists != PrivateShoppingLists() else { return nil }
        var selection = LedgerWorkspace()
        selection.shoppingLists = lists
        return selection
    }

    static func shoppingLibraryRecord(_ workspace: LedgerWorkspace, origin: String, date: Date) throws -> ArchiveRecord? {
        guard let selection = shoppingLibrary(workspace) else { return nil }
        let bytes = try canonical(RecordsLedgerDocument(formatVersion: selection.ledgerDocumentVersion, workspace: selection))
        return ArchiveRecord(id: "shopping-library", origin: origin, revision: ArchiveCodec.digest(bytes),
            kind: .ledger, title: "Shopping kits and standing list", savedAtMilliseconds: ArchiveCodec.milliseconds(date), nativePayload: bytes)
    }

    static func ledgerLibrary(_ workspace: LedgerWorkspace, feedbackOwner: String? = nil) throws -> LedgerWorkspace? {
        let planning = try RecordsPlanningProjection(workspace.dinnerPlanning, shop: nil).decoded()
        guard !workspace.mealTemplates.isEmpty || !planning.acceptedDinners.isEmpty || !planning.rotations.isEmpty || !planning.ideas.isEmpty else { return nil }
        var value = LedgerWorkspace(mealTemplates: workspace.mealTemplates, dinnerPlanning: planning)
        value.copyPrivateMealFeedback(from: workspace, owner: feedbackOwner)
        try value.validate()
        return value
    }
    private static func canonicalLedgerForImport(_ workspace: LedgerWorkspace, original: Data) throws -> Data {
        let normalized = try canonical(RecordsLedgerDocument(formatVersion: workspace.ledgerDocumentVersion, workspace: workspace))
        // These public v1 fields have documented empty defaults. Only absent known
        // additions are normalized; unknown fields still fail equality.
        guard let source = try JSONSerialization.jsonObject(with: original) as? [String: Any],
              let oldWorkspace = source["workspace"] as? [String: Any] else { return normalized }
        var object = try JSONSerialization.jsonObject(with: normalized) as! [String: Any]
        var body = object["workspace"] as! [String: Any]
        for key in ["dinnerPlanning", "packSelections"] where oldWorkspace[key] == nil { body.removeValue(forKey: key) }
        object["workspace"] = body
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func pickup(_ data: Data) throws -> PickupJourney {
        try ArchiveCodec.preflight(data)
        let value = try JSONDecoder().decode(PickupJourney.self, from: data)
        try PickupModel.validate(value)
        return value
    }
    private static func canonicalPickupForImport(_ value: PickupJourney, original: Data) throws -> Data {
        let normalized = try canonical(value)
        guard let source = try JSONSerialization.jsonObject(with: original) as? [String: Any], source["ledgerPackSelections"] == nil else { return normalized }
        var object = try JSONSerialization.jsonObject(with: normalized) as! [String: Any]
        object.removeValue(forKey: "ledgerPackSelections")
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    /// Re-export an edited independent workspace with only the historical source
    /// references still owned by this emitted shop/library. The original registry
    /// snapshot keeps its own historical evidence unchanged.
    static func revised(_ original: ArchiveRecord, nativePayload bytes: Data, id: String, title: String,
                        date: Date, lines: [HelperLine]) throws -> ArchiveRecord {
        var record = original
        record.id = id; record.title = title; record.helperLines = lines; record.nativePayload = bytes
        let unchanged = bytes == original.nativePayload && id == original.id
        record.revision = unchanged ? original.revision : ArchiveCodec.digest(bytes)
        record.parentRevision = unchanged ? original.parentRevision : original.revision
        record.savedAtMilliseconds = unchanged ? original.savedAtMilliseconds : ArchiveCodec.milliseconds(date)
        let ownedMedia = try (original.media ?? []).filter {
            try RecordsMediaCodec.belongs(RecordsMediaCodec.decode($0), to: record, captureNamespace: $0.captureNamespace)
        }
        record.media = ownedMedia.isEmpty ? nil : ownedMedia
        return record
    }
    static func recoveredLedger(_ saved: RecoveredRecord, current: LedgerRecord, scope: RecordsRecoveryCapture.Scope,
                                sources: [SourceMediaRecord], feedbackOwner: String? = nil) throws -> [ArchiveRecord] {
        let workspace = try ledger(current.payload)
        var result = try workspace.shops.map { shop in
            let scoped = try ledgerScope(workspace, shop: shop, feedbackOwner: feedbackOwner)
            let bytes = try canonical(RecordsLedgerDocument(formatVersion: scoped.ledgerDocumentVersion, workspace: scoped))
            let lines = shop.contributions.filter { $0.removedAt == nil }.map {
                HelperLine(label: $0.productName, originalAmount: $0.quantity?.originalLiteral ?? "", originalUnit: $0.quantity?.unit.rawValue ?? "")
            }
            return try revised(saved.record, nativePayload: bytes, id: shop.id.uuidString, title: shop.title, date: current.savedAt, lines: lines)
        }
        if let library = try ledgerLibrary(workspace, feedbackOwner: feedbackOwner) {
            let bytes = try canonical(RecordsLedgerDocument(formatVersion: library.ledgerDocumentVersion, workspace: library))
            result.append(try revised(saved.record, nativePayload: bytes, id: "meal-library", title: "Reusable dinners", date: current.savedAt, lines: []))
        }
        if let library = try shoppingLibraryRecord(workspace, origin: saved.record.origin, date: current.savedAt),
           let bytes = library.nativePayload {
            result.append(try revised(saved.record, nativePayload: bytes, id: library.id, title: library.title, date: current.savedAt, lines: []))
        }
        return try result.map { try RecordsMediaCodec.attaching(sources, to: $0, liveScope: scope) }
    }
    static func validate(_ record: ArchiveRecord) throws {
        try RecordsMediaCodec.validate(record)
        guard let bytes = record.nativePayload else { return }
        let normalized: Data
        switch record.kind {
        case .comparison:
            let value = try comparison(bytes)
            guard value.draft.id.uuidString == record.id, value.draft.item == record.title else { throw ArchiveError.invalidIdentity }
            normalized = try canonical(value)
        case .ledger:
            let workspace = try ledger(bytes)
            guard workspace.cookSoonPins.isEmpty, workspace.catalogRecipeBookmarks.isEmpty else { throw ArchiveError.unsupportedRecord }
            if record.id == "shopping-library" {
                guard shoppingLibrary(workspace) == workspace, record.title == "Shopping kits and standing list",
                      record.helperLines.isEmpty, record.media?.isEmpty != false else { throw ArchiveError.invalidIdentity }
            } else {
                guard workspace.shoppingLists == PrivateShoppingLists(),
                      (workspace.shops.count == 1 && workspace.shops[0].id.uuidString == record.id) ||
                        (workspace.shops.isEmpty && record.id == "meal-library") else { throw ArchiveError.invalidIdentity }
            }
            normalized = try canonicalLedgerForImport(workspace, original: bytes)
        case .pickup:
            let value = try pickup(bytes)
            guard value.id.uuidString == record.id else { throw ArchiveError.invalidIdentity }
            normalized = try canonicalPickupForImport(value, original: bytes)
        case .sharedShop:
            normalized = try SharedRecordArchiveAdapter.validate(record).independentData()
        case .sharedHistory:
            normalized = try SharedHistoryArchiveAdapter.validate(record).independentData()
        case .recipe:
            let recipe = try JSONDecoder().decode(ImportedRecipe.self, from: bytes).validated()
            normalized = try ArchiveCodec.canonical(recipe)
        }
        // Re-encoding the typed domain allowlist rejects extra keys at every depth.
        guard bytes == normalized else { throw ArchiveError.unsupportedRecord }
    }
}

/// Root must supply the actual cleanup for every app-private projection store.
/// A failed cleanup remains retryable through the durable source tombstones.
struct RecordsErasureCleanup {
    let eraseLedgerWorkspace: @MainActor (UUID) async throws -> Void
    let erasePickupRecord: @MainActor (UUID, UUID) async throws -> Void
}

@MainActor enum RecordsLedgerErasure {
    static func reconcile(ledger: LedgerModel, registry: RecoveryRegistry, cleanup: RecordsErasureCleanup,
                          purgeRecovered: () async throws -> Void) async throws {
        let retiredIDs = try await ledger.retiredLedgerWorkspaceIDs()
        try await registry.registerErasedOrigins(retiredIDs.map { "ledger/" + $0.uuidString })
        for id in retiredIDs { try await cleanup.eraseLedgerWorkspace(id) }
        try await purgeRecovered()
    }

    static func complete(_ review: WholeLedgerDeletionReview, ledger: LedgerModel, registry: RecoveryRegistry,
                         cleanup: RecordsErasureCleanup, purgeRecovered: () async throws -> Void) async throws {
        _ = try await ledger.eraseWholeLedger(review)
        try await reconcile(ledger: ledger, registry: registry, cleanup: cleanup, purgeRecovered: purgeRecovered)
        try await ledger.finishWholeLedgerDeletion()
    }
}

struct RecordsToolsEntryView: View {
    @StateObject private var composition: RecordsComposition
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    private let dinnerModel: DinnerFeatureModel?
    init(app: AppModel, ledger: LedgerModel, pickup: PickupModel, erasureCleanup: RecordsErasureCleanup, dinnerModel: DinnerFeatureModel? = nil) {
        self.dinnerModel = dinnerModel
        _composition = StateObject(wrappedValue: RecordsComposition(app: app, ledger: ledger, pickup: pickup, erasureCleanup: erasureCleanup, recipeLibraryOnly: dinnerModel != nil))
    }
    var body: some View {
        Group {
            if let tools = composition.tools { RecordsToolsView(model: tools, recipeLibraryOnly: dinnerModel != nil, pantry: composition.pantryTools, pantryErasure: composition.pantryErasure, didDismissPantryErasure: composition.didDismissPantryErasure) }
            else if composition.cleanupOnly, let erasure = composition.pantryErasure { WorkingForm { RecordsPantryErasureSection(model: erasure, didDismiss: composition.didDismissPantryErasure) } }
            else if composition.error != nil {
                ContentUnavailableView {
                    Label(recordsText("Records could not open"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(recordsText("Your saved work is unchanged. Try opening records again."))
                } actions: {
                    Button(recordsText("Try again")) { Task { await composition.load() } }
                }
                .workingSurface()
            } else {
                ProgressView(recordsText("Opening records…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .workingSurface()
            }
        }
        .task {
            composition.bind(access: access, household: household, active: scenePhase == .active)
            await composition.load()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                composition.checkAccess()
            }
        }
        .onChange(of: scenePhase) { _, phase in composition.bind(access: access, household: household, active: phase == .active) }
        .onDisappear { composition.clearPrivatePreviews() }
        .sheet(item: $composition.destination, onDismiss: { Task { await composition.recoveredDestinationDismissed() } }) { destination in
            NavigationStack {
                Group {
                    switch destination.content {
                    case let .comparison(app, draft, record):
                        ComparisonView(draft: draft, saved: record, allowsPersonalPrices: false).environmentObject(app)
                    case let .ledger(model):
                        JournalList {
                            Text(recordsText("This is a separate recovered workspace. Your current pickup is unchanged."))
                            NavigationLink(recordsText("Open recovered shopping list")) { LedgerHomeView(model: model) }
                            NavigationLink(recordsText("Open recovered dinners")) { RecordsRecoveredDinnersView(ledger: model) }
                        }.navigationTitle(recordsText("Recovered workspace")).environmentObject(model)
                    case let .pickup(model): PickupHomeView(model: model).environment(\.pickupLedger, nil)
                    case let .pantry(session): RecordsRecoveredPantryView(session: session)
                    case let .recipe(recipe):
                        RecordsRecipeAdoptionView(recipe: recipe, copyID: destination.id, ledger: composition.ledger, dinnerModel: dinnerModel,
                            cooking: composition.cookingContext(copy: destination.id, recipe: recipe))
                    case let .sharedRecord(record, text):
                        ScrollView {
                            Text(verbatim: text)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("records.sharedRecoveredText")
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                                .padding()
                        }
                        .workingSurface()
                        .navigationTitle(recordsTitle(record))
                    case let .ledgerDeletion(review):
                        RecordsLedgerDeletionView(ledger: composition.ledger, review: review) {
                            try await composition.deleteWholeLedger(review)
                        }
                    }
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(recordsText("Done")) { composition.destination = nil }.disabled(composition.deletingLedger) } }
            }
        }
    }
}

private struct RecordsRecoveredDinnersView: View {
    @ObservedObject var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    var body: some View {
        Group {
            if ledger.shop == nil {
                JournalList {
                    HistoryPanel(recordsText("Recovered workspace"),
                                 detail: recordsText("Start a shopping list in this separate recovered workspace to review and choose from its dinner library."),
                                 pose: .book, tint: DinnerTint.sage)
                    NavigationLink { LedgerHomeView(model: ledger) } label: {
                        HistoryRouteLabel(recordsText("Open recovered shopping list"), symbol: "cart", tint: DinnerTint.sage)
                    }
                }
            } else {
                DinnerPlanningHome(ledger: ledger, access: { shopID in
                    guard access.unlocked, ledger.ready, let workspaceID = ledger.sourceWorkspaceID,
                          ledger.workspace.shops.contains(where: { $0.id == shopID }) else { return nil }
                    let now = Date(), actor = access.localActorID.uuidString
                    return DinnerAccessContext(scope: .local(workspaceID: workspaceID), actorID: actor,
                        shopID: shopID, assignedShopperID: actor, canPlan: true, canReadBudget: true,
                        hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30),
                        sharedCommitAuthorized: false)
                }, phase: { _ in .draft }, basketPrepAccess: {
                    child?.presented != true && household.projection?.grantId == nil &&
                        CapturePrivateIdentity.current(access: access, household: household) != nil
                })
            }
        }.navigationTitle(recordsText("Recovered workspace"))
    }
}

private struct RecordsRecoveredPantryView: View {
    @ObservedObject var session: RecordsPantrySession
    var body: some View {
        Group {
            if let model = session.model, session.phase == .ready, session.hasAccess {
                PantryHomeView(model: model, accessAllowed: session.hasAccess, recoveredHistoryAccess: {
                    session.phase == .ready && session.hasAccess && session.model === model
                })
            } else {
                ContentUnavailableView(recordsText("Records could not open"), systemImage: "lock")
                    .workingSurface()
            }
        }
    }
}

@MainActor private final class RecordsComposition: ObservableObject, PantryErasureObserver {
    struct Destination: Identifiable {
        enum Content { case comparison(AppModel, ComparisonDraft, SavedComparison), ledger(LedgerModel), pickup(PickupModel), pantry(RecordsPantrySession), recipe(ImportedRecipe), sharedRecord(ArchiveRecord, String), ledgerDeletion(WholeLedgerDeletionReview) }
        let id: String
        let content: Content
    }
    @Published var tools: RecordsToolsModel?
    @Published private(set) var cleanupOnly = false
    @Published private(set) var pantryErasure: RecordsPantryErasureModel?
    @Published private(set) var pantryTools: RecordsPantryToolsModel?
    @Published var destination: Destination? {
        didSet {
            if oldValue?.id != destination?.id, case .pantry(let session) = oldValue?.content {
                session.invalidate()
            }
        }
    }
    @Published var error: ArchiveError?
    @Published private(set) var deletingLedger = false
    let app: AppModel
    let ledger: LedgerModel
    let pickup: PickupModel
    private let erasureCleanup: RecordsErasureCleanup
    private var registry: RecoveryRegistry?
    private var pantryWorker: PantryArchiveWorker?
    private var pantrySessions: [UUID: RecordsPantrySession] = [:]
    private var directory: URL?
    private var loading = false
    private var pickupOrigin: String?
    private weak var access: WorkspaceAccess?
    private weak var household: HouseholdModel?
    private var active = false
    private struct RecordsScope: Equatable {
        let identity: CapturePrivateIdentity
        let shopID: String?
        let grantID: String?
        let capabilities: Set<String>
    }
    private var visibleIdentity: RecordsScope?
    private var authorizationGeneration = UUID()
    private var dataGeneration = UUID()
    private let recoveryLifetime = RecordsRecoveryLifetime.shared
    func bind(access: WorkspaceAccess, household: HouseholdModel, active: Bool) {
        self.access = access; self.household = household; self.active = active
        checkAccess()
    }
    func checkAccess() {
        let identity = active ? privateIdentity() : nil
        if identity != visibleIdentity { clearPrivatePreviews(); visibleIdentity = identity }
    }
    func clearPrivatePreviews() {
        authorizationGeneration = UUID(); recoveryLifetime.invalidate(); tools?.invalidateForSourceErasure(); pantryTools?.invalidate(); pantryErasure?.invalidate(); destination = nil
        let closing = Array(pantrySessions.values)
        closing.forEach { $0.invalidate() }
        guard !closing.isEmpty else { return }
        Task { [self] in
            do { try await closePantrySessions(closing) }
            catch { self.error = .unavailable }
        }
    }
    func recoveredDestinationDismissed() async {
        do { try await closePantrySessions(except: destination?.id) }
        catch { self.error = .unavailable }
        await tools?.refresh()
    }
    private func closePantrySessions(except retainedID: String? = nil) async throws {
        try await closePantrySessions(pantrySessions.values.filter { $0.id.uuidString != retainedID })
    }
    private func closePantrySessions(_ closing: [RecordsPantrySession]) async throws {
        closing.forEach { $0.invalidate() }
        var failed = false
        for session in closing {
            if await session.close() {
                if pantrySessions[session.id] === session { pantrySessions.removeValue(forKey: session.id) }
            } else { failed = true }
        }
        guard !failed else { throw ArchiveError.unavailable }
    }
    private func pantrySession(for copy: RecoveredPantryCopy,
                               authorize: @escaping RecordsToolsModel.Authorization) async throws -> RecordsPantrySession {
        guard authorize(), let registry, let directory, let pantryWorker else { throw ArchiveError.unavailable }
        let current = try await registry.currentPantryCopy(copy)
        guard authorize() else { throw ArchiveError.unavailable }
        if let existing = pantrySessions[copy.id] {
            if existing.copy.lifetime == current.lifetime, existing.hasAccess, existing.phase == .ready {
                return existing
            }
            guard await existing.close(), authorize() else { throw ArchiveError.unavailable }
            if pantrySessions[copy.id] === existing { pantrySessions.removeValue(forKey: copy.id) }
        }
        guard pantrySessions[copy.id] == nil, authorize() else { throw ArchiveError.unavailable }
        let session = RecordsPantrySession(copy: current,
            root: directory.appendingPathComponent("Recoveries", isDirectory: true), worker: pantryWorker,
            registry: registry, lifetime: recoveryLifetime, gate: PantryMutationGate(),
            protectedWorkspaceIDs: { [weak self] in
                guard let self else { return [] }
                return Set([self.ledger.sourceWorkspaceID, self.pickup.sourceWorkspaceID, self.app.store?.workspaceID].compactMap { $0 })
            }, authorize: authorize)
        // Publish ownership before the first suspension so revocation/cleanup can
        // cancel and await even an opening that has not returned its store yet.
        pantrySessions[copy.id] = session
        guard await session.open(), authorize() else {
            if await session.close(), pantrySessions[copy.id] === session { pantrySessions.removeValue(forKey: copy.id) }
            throw ArchiveError.unavailable
        }
        return session
    }
    private func openPantry(_ copy: RecoveredPantryCopy,
                            authorize: @escaping RecordsToolsModel.Authorization) async throws {
        try await closePantrySessions(except: copy.id.uuidString)
        guard authorize() else { throw ArchiveError.unavailable }
        let session = try await pantrySession(for: copy, authorize: authorize)
        guard authorize(), session.hasAccess else { throw ArchiveError.unavailable }
        destination = Destination(id: copy.id.uuidString, content: .pantry(session))
    }
    private func captureRecoveredPantry(_ copy: RecoveredPantryCopy, output: PantryArchiveWorker,
                                        authorize: @escaping RecordsToolsModel.Authorization) async throws -> PantryArchiveHandle {
        let wasDisplayed = destination?.id == copy.id.uuidString
        let session = try await pantrySession(for: copy, authorize: authorize)
        do {
            let handle = try await session.captureArchive(to: output)
            guard authorize() else { throw ArchiveError.unavailable }
            if !wasDisplayed {
                guard await session.close() else { throw ArchiveError.unavailable }
                if pantrySessions[copy.id] === session { pantrySessions.removeValue(forKey: copy.id) }
            }
            return handle
        } catch {
            if !wasDisplayed, await session.close(), pantrySessions[copy.id] === session {
                pantrySessions.removeValue(forKey: copy.id)
            }
            throw error
        }
    }
    /// Each capture has its own temporary parent. An import arriving while Files
    /// is open can therefore own an independent package with the same bundle ID.
    private func temporaryCapture(_ write: (PantryArchiveWorker) async throws -> PantryArchiveHandle) async throws -> PantryArchiveHandle {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("PantryExports", isDirectory: true)
        try protectDirectory(parent)
        let job = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let writer = try PantryArchiveWorker(root: job)
        do { return try await write(writer) }
        catch { try? FileManager.default.removeItem(at: job); throw error }
    }
    private static func discardTemporaryCapture(_ handle: PantryArchiveHandle) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("PantryExports", isDirectory: true).standardizedFileURL
        let job = handle.directory.deletingLastPathComponent().standardizedFileURL
        guard UUID(uuidString: job.lastPathComponent) != nil, job.deletingLastPathComponent().path == base.path,
              handle.directory.lastPathComponent == handle.reference.bundleID.uuidString else { throw ArchiveError.invalidIdentity }
        if FileManager.default.fileExists(atPath: job.path) { try FileManager.default.removeItem(at: job) }
    }
    private var feedbackOwner: String? {
        guard let scope = privateIdentity(), scope.grantID == nil else { return nil }
        return scope.identity.mealFeedbackOwner
    }

    private func privateIdentity() -> RecordsScope? {
        guard let access, let household,
              let identity = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        let projection = household.projection
        return RecordsScope(identity: identity, shopID: projection?.shopId, grantID: projection?.grantId,
                           capabilities: Set(projection?.capabilities ?? []))
    }
    private func captureAuthorization(forErasure: Bool = false) -> RecordsToolsModel.Authorization? {
        guard active, let identity = privateIdentity() else { return nil }
        let ledgerID = ledger.sourceWorkspaceID, comparisonID = app.store?.workspaceID
        let pickupID = pickup.sourceWorkspaceID
        let generation = authorizationGeneration, data = dataGeneration
        return { [weak self] in
            guard let self else { return false }
            return self.active && self.authorizationGeneration == generation && (forErasure || self.dataGeneration == data) && self.privateIdentity() == identity &&
                self.ledger.sourceWorkspaceID == ledgerID && self.app.store?.workspaceID == comparisonID &&
                self.pickup.sourceWorkspaceID == pickupID
        }
    }
    func cookingContext(copy: String, recipe: ImportedRecipe) -> CookingSessionContext? {
        guard let source = UUID(uuidString: copy), let workspace = ledger.sourceWorkspaceID,
              let scope = privateIdentity(), let authorized = captureAuthorization(), authorized(),
              let key = try? CookingSessionKey(workspace: workspace, actor: scope.identity.actorID,
                audience: [scope.identity.subject, scope.identity.householdID, scope.identity.memberID, scope.identity.role, scope.shopID, scope.grantID],
                kind: .recipe, source: source, revision: recipe.id) else { return nil }
        let privateNotes = try? CookingSessionKey(workspace: workspace, actor: scope.identity.actorID,
            audience: [scope.identity.subject, scope.identity.householdID, scope.identity.memberID, scope.identity.role],
            kind: .recipe, source: source, revision: recipe.id)
        return CookingSessionContext(key: key, authorize: { [weak self] in
            authorized() && self?.destination?.id == copy
        }, allowStepNotes: scope.grantID == nil && privateNotes != nil, sourceNoteKey: privateNotes)
    }
    private let recipeLibraryOnly: Bool
    init(app: AppModel, ledger: LedgerModel, pickup: PickupModel, erasureCleanup: RecordsErasureCleanup, recipeLibraryOnly: Bool) {
        self.recipeLibraryOnly = recipeLibraryOnly
        self.app = app; self.ledger = ledger; self.pickup = pickup; self.erasureCleanup = erasureCleanup
        pickup.observePrivatePantryErasure(self)
    }

    func invalidatePantryPresentation(origin: UUID, initiatedHere: Bool) {
        // Any Records import or recovered copy can contain lineage from this origin.
        // Only the initiating erasure keeps its separate consent to finish cleanup.
        dataGeneration = UUID()
        pantryErasureChangedRecords = true
        if initiatedHere { pantryErasure?.redactReviewedContent() }
        else { pantryErasure?.invalidate() }
        tools?.invalidateForSourceErasure()
        pantryTools?.invalidate()
        recoveryLifetime.invalidate()
        destination = nil
        for session in pantrySessions.values { session.invalidate() }
    }

    func drainPantryPresentation(origin: UUID) async throws {
        await registry?.discardUndo()
        try await closePantrySessions()
        try await pantryTools?.invalidateAndDrain()
    }

    func pantryCleanupFinished(origin: UUID, initiatedHere: Bool) async {
        if !initiatedHere && active { await didDismissPantryErasure() }
    }
    private var pantryErasureChangedRecords = false
    func didDismissPantryErasure() async {
        guard cleanupOnly || pantryErasureChangedRecords else { return }
        pantryErasureChangedRecords = false
        tools?.invalidateForSourceErasure()
        pantryTools?.invalidate()
        tools = nil
        pantryTools = nil
        pantryErasure = nil
        pickupOrigin = nil
        cleanupOnly = false
        await load()
    }
    func load() async {
        guard tools == nil, !loading else { return }
        loading = true; defer { loading = false }
        do {
            await app.open(); await ledger.open(); await pickup.load()
            guard (app.ready && ledger.ready) || ledger.hasPendingLedgerDeletion else { throw ArchiveError.unavailable }
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            var folder = base.appendingPathComponent("RoomInTheCart", isDirectory: true)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") { folder = base.appendingPathComponent("UITestWorkspace", isDirectory: true) }
            #endif
            let directory = folder.appendingPathComponent("Records", isDirectory: true)
            try protectDirectory(directory)
            self.directory = directory
            let registry = try RecoveryRegistry(url: directory.appendingPathComponent("recovery-v1.json"))
            self.registry = registry
            let stores = pickup.pantryErasureStores
            let pendingCleanup = stores.map {
                PantryErasureCoordinator.hasPendingCleanup(in: $0.configuration.erasureJournalDirectory, originID: $0.inventory.workspaceID)
            } ?? false
            if (pickup.pantryRecoveryAvailable || pendingCleanup) && !recipeLibraryOnly {
                let worker = try PantryArchiveWorker(root: directory.appendingPathComponent("PantryArchives", isDirectory: true))
                try await worker.reconcilePreparedImports(registry: registry)
                pantryWorker = worker
                pantryErasure = RecordsPantryErasureModel(beginAuthorization: { [weak self] in self?.captureAuthorization(forErasure: true) },
                    coordinator: { [weak self] authorize in
                        guard let self, let stores = self.pickup.pantryErasureStores, authorize() else { throw ArchiveError.unavailable }
                        let config = stores.configuration
                        return PantryErasureCoordinator(inventory: stores.inventory, ledger: config.ledger,
                            gate: config.gate, pendingDirectory: config.pendingStore.fileURL.deletingLastPathComponent(),
                            registry: registry, worker: worker, journalDirectory: config.erasureJournalDirectory,
                            receiptFilesForErasure: { origin, date in
                                try await PrivateReceiptInbox.open().receiptErasureCandidates(origin: origin, now: date)
                            }, recoveredDirectory: directory.appendingPathComponent("Recoveries", isDirectory: true),
                            initiatingPresentation: self, cleanup: { [weak self] cleanup, receipt in
                                guard let self, authorize(), cleanup.originID == receipt.workspaceID else { throw ArchiveError.unavailable }
                                try await PantryDigestStore.shared.erase(origin: cleanup.originID, whole: cleanup.wholeOrigin, inventory: stores.inventory)
                                self.pantryErasureChangedRecords = true
                                if let clips = cleanup.sharedReceipts {
                                    try await PrivateReceiptInbox.open().retireReceipts(clips, origin: cleanup.originID, now: Date())
                                }
                                try await worker.reconcilePreparedImports(registry: registry, requireIdle: true)
                                for id in cleanup.pickupIDs {
                                    try await self.erasureCleanup.erasePickupRecord(cleanup.originID, id)
                                }
                                if cleanup.wholeOrigin {
                                    try await CaptureMediaStore.shared.eraseWorkspace(cleanup.originID)
                                    try await CaptureCorrectionStore.shared.eraseProfile(CaptureCorrectionScope(
                                        profileID: "local:" + cleanup.originID.uuidString, localeIdentifier: "en-US"))
                                }
                                try await self.purgeOrphanWorkspaces()
                            }, authorize: { authorize() && config.erasureAuthorization() })
                    })
                cleanupOnly = pendingCleanup
                if pendingCleanup { return }
                pantryTools = RecordsPantryToolsModel(worker: worker, registry: registry, captureLive: { [weak self] authorize in
                    guard let self else { throw ArchiveError.unavailable }
                    return try await self.temporaryCapture { try await self.pickup.capturePantryArchive(worker: $0, authorize: authorize) }
                }, validateLocalDependencies: { [weak self] handle, authorize in
                    guard let self else { throw ArchiveError.unavailable }
                    try await self.pickup.validatePantryArchive(handle, worker: worker, authorize: authorize)
                }, openRecovered: { [weak self] copy, authorize in
                    guard let self else { throw ArchiveError.unavailable }
                    try await self.openPantry(copy, authorize: authorize)
                }, captureIndependent: { [weak self] copy, authorize in
                    guard let self else { throw ArchiveError.unavailable }
                    return try await self.temporaryCapture { try await self.captureRecoveredPantry(copy, output: $0, authorize: authorize) }
                }, beginAuthorization: { [weak self] in self?.captureAuthorization() }, willRemove: { [weak self] copyIDs in
                    guard let self else { throw ArchiveError.unavailable }
                    for id in copyIDs {
                        if let session = self.pantrySessions[id] {
                            session.invalidate()
                            if self.destination?.id == id.uuidString { self.destination = nil }
                            guard await session.close() else { throw ArchiveError.unavailable }
                            if self.pantrySessions[id] === session { self.pantrySessions.removeValue(forKey: id) }
                        }
                    }
                }, discardCapture: { handle in try Self.discardTemporaryCapture(handle) }, cleanup: { [weak self] in
                    guard let self else { throw ArchiveError.unavailable }
                    try await self.purgeOrphanWorkspaces()
                })
            }
            if ledger.hasPendingLedgerDeletion { try await synchronizeLedgerErasure() }
            else { try await synchronizeErasure() }
            if !ledger.hasPendingLedgerDeletion && !pickup.pantryRestartAvailable {
                guard let origin = pickup.sourceWorkspaceID else { throw ArchiveError.unavailable }
                pickupOrigin = "pickups/" + origin.uuidString
            }
            tools = RecordsToolsModel(registry: registry, snapshot: { [weak self] in
                guard let self else { throw ArchiveError.unavailable }; return try await self.snapshot()
            }, validateNativePayload: { [weak self] record in
                guard let self else { throw ArchiveError.unavailable }; try await self.validate(record)
            }, openRecovered: { [weak self] record in
                guard let self else { throw ArchiveError.unavailable }; try await self.open(record)
            }, deleteSource: { [weak self] record, authorize in
                guard let self else { throw ArchiveError.unavailable }; try await self.delete(record, authorize: authorize)
            }, canDeleteSource: { [weak self] record in
                guard let self else { return false }
                return (record.kind == .comparison && record.origin == self.app.store.map { "comparisons/" + $0.workspaceID.uuidString }) || (record.kind == .pickup && !self.pickup.pantryIsActive && record.origin == self.pickupOrigin)
            }, cleanupRecoveredWorkspaces: { [weak self] in
                guard let self else { throw ArchiveError.unavailable }; try await self.purgeOrphanWorkspaces()
            }, willRemoveRecovered: { [weak self] in
                self?.recoveryLifetime.invalidate(); self?.destination = nil
            }, reviewWholeLedgerDeletion: { [weak self] in
                guard let self else { throw ArchiveError.unavailable }
                let review = try await self.ledger.reviewWholeLedgerDeletion()
                self.destination = Destination(id: "whole-ledger-deletion", content: .ledgerDeletion(review))
            }, captureInbox: {
                #if DEBUG
                if SurfaceRuntimeIsolation.usesUITestWorkspace(launchArguments: ProcessInfo.processInfo.arguments) {
                    return try SharedCaptureInbox(url: directory.appendingPathComponent("test-shared-captures.sqlite"))
                }
                #endif
                let bundle = Bundle.main
                _ = try SurfaceConfiguration(inboxGroup: bundle.object(forInfoDictionaryKey: SurfaceInfo.inboxGroupKey) as? String,
                    widgetGroup: bundle.object(forInfoDictionaryKey: SurfaceInfo.widgetGroupKey) as? String,
                    urlScheme: bundle.object(forInfoDictionaryKey: SurfaceInfo.schemeKey) as? String)
                return try IOSSurfaceContainers.sharedCaptures(bundle: bundle)
            }, beginAuthorization: { [weak self] in self?.captureAuthorization() })
            error = nil
        } catch { self.error = error as? ArchiveError ?? .unavailable }
    }
    private func protectDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        var directory = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }
    private func synchronizeErasure() async throws {
        guard let registry, let store = app.store else { throw ArchiveError.unavailable }
        let tombstones = try await store.tombstones()
        let pickupTombstones = pickup.pantryRestartAvailable ? [] : try await pickup.archiveTombstones()
        let erased = tombstones.map { ArchiveSourceIdentity(origin: "comparisons/" + $0.workspaceID.uuidString, recordID: $0.id.uuidString) }
            + pickupTombstones.map { ArchiveSourceIdentity(origin: "pickups/" + $0.workspaceID.uuidString, recordID: $0.id.uuidString) }
        try await registry.registerErasedSources(erased)
        for tombstone in pickupTombstones { try await erasureCleanup.erasePickupRecord(tombstone.workspaceID, tombstone.id) }
        try await synchronizeLedgerErasure()
        var erasedMedia: [ArchiveMediaSourceIdentity] = []
        for saved in try await registry.refreshList() {
            for attachment in saved.record.media ?? [] {
                let source = try RecordsMediaCodec.decode(attachment)
                if try await CaptureMediaStore.shared.isRetired(source) {
                    erasedMedia.append(ArchiveMediaSourceIdentity(origin: saved.record.origin, mediaID: attachment.id))
                }
            }
        }
        try await registry.registerErasedMedia(erasedMedia)
    }
    private func synchronizeLedgerErasure() async throws {
        guard let registry else { throw ArchiveError.unavailable }
        try await RecordsLedgerErasure.reconcile(ledger: ledger, registry: registry, cleanup: erasureCleanup) {
            try await self.purgeOrphanWorkspaces()
        }
    }
    private func purgeOrphanWorkspaces() async throws {
        guard let registry, let directory else { throw ArchiveError.unavailable }
        if let pantryWorker {
            let retired = try await registry.permanentlyRetiredPantryBundleIDs()
            try await pantryWorker.removePermanentlyRetiredBundles(retired)
        }
        let root = directory.appendingPathComponent("Recoveries", isDirectory: true)
        let retained = try await registry.retainedRecoveryCopyIDs()
        try CookingSessionResources.eraseUnretainedRecipes(retaining: Set(retained.compactMap(UUID.init(uuidString:))))
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { UUID(uuidString: $0.lastPathComponent) != nil && !retained.contains($0.lastPathComponent) }
        guard !folders.isEmpty else { return }
        recoveryLifetime.invalidate(); destination = nil
        try await closePantrySessions()
        await recoveryLifetime.drain()
        // A concurrent reviewed import may have retained a copy while we drained.
        let current = try await registry.retainedRecoveryCopyIDs()
        let protectedWorkspaceIDs = Set([ledger.sourceWorkspaceID, pickup.sourceWorkspaceID, app.store?.workspaceID].compactMap { $0 })
        for url in folders {
            guard !current.contains(url.lastPathComponent) else { continue }
            try await RecordsRecoveryCapture.erase(directory: url, protectedWorkspaceIDs: protectedWorkspaceIDs)
            try FileManager.default.removeItem(at: url)
        }
    }
    private func snapshot() async throws -> RecordsSnapshotBatch {
        guard let authorize = captureAuthorization(), authorize() else { throw ArchiveError.unavailable }
        try await synchronizeErasure()
        guard authorize() else { throw ArchiveError.unavailable }
        // Imported recipes live in the recovered-copy registry. This destination
        // needs no projections of unrelated pickups, budgets or shared history.
        if recipeLibraryOnly { return RecordsSnapshotBatch() }
        guard let store = app.store else { throw ArchiveError.unavailable }
        var result: [ArchiveRecord] = []
        var unavailableRecords: [RecordsUnavailableRecord] = []
        var shared = RecordsSnapshotBatch()
        var recoveredCopyIDsByRecord: [RecordsSelectionID: Set<String>] = [:]
        // Refresh current permissions and privacy before every listing/export.
        // No previous shared snapshot is used as an offline authorization fallback.
        if let household, let scope = household.projection, scope.capabilities.contains("shopper_commands"),
           let shop = scope.shopId, let shopID = UUID(uuidString: shop), let service = household.service {
            shared = try await RecordsSnapshotProjection.liveSharedRecords(householdID: scope.household.id, shopID: shopID,
                authorized: authorize, accessDenied: { self.tools?.liveSharedAccessEnded() },
                historyRetired: { self.tools?.liveHistoryRetired($0) }, current: {
                    try await SharedRecordArchiveAdapter.make(service.sharedRecordSnapshot(shopID: shopID))
                }, history: {
                    try await SharedHistoryArchiveAdapter.make(service.sharedRecordHistory(shopID: shopID))
                })
            result += shared.records
            unavailableRecords += shared.unavailable
        }
        let comparisonOrigin = "comparisons/" + store.workspaceID.uuidString
        let comparisonBatch = RecordsSnapshotProjection.project(try await store.listing(), origin: comparisonOrigin) { saved in
            let payload = try RecordsNativeCodec.comparison(saved.payload)
            guard payload.draft.id == saved.id else { throw ArchiveError.invalidIdentity }
            let bytes = try RecordsNativeCodec.canonical(payload)
            let draft = payload.draft
            return ArchiveRecord(id: saved.id.uuidString, origin: "comparisons/" + store.workspaceID.uuidString,
                revision: ArchiveCodec.digest(bytes), kind: .comparison, title: draft.item,
                savedAtMilliseconds: ArchiveCodec.milliseconds(saved.savedAt),
                helperLines: [HelperLine(label: draft.item, originalAmount: draft.needed, originalUnit: draft.unit.rawValue)], nativePayload: bytes)
        }
        result += comparisonBatch.records; unavailableRecords += comparisonBatch.unavailable
        if ledger.ready, let originID = ledger.sourceWorkspaceID {
            let workspace = try RecordsNativeCodec.ledger(ledger.exportPayload())
            for shop in workspace.shops {
                let scoped = try RecordsNativeCodec.ledgerScope(workspace, shop: shop, feedbackOwner: feedbackOwner)
                let bytes = try RecordsNativeCodec.canonical(RecordsLedgerDocument(formatVersion: scoped.ledgerDocumentVersion, workspace: scoped))
                let lines = shop.contributions.filter { $0.removedAt == nil }.map { contribution in
                    HelperLine(label: contribution.productName, originalAmount: contribution.quantity?.originalLiteral ?? "",
                               originalUnit: contribution.quantity?.unit.rawValue ?? "")
                }
                result.append(ArchiveRecord(id: shop.id.uuidString, origin: "ledger/" + originID.uuidString,
                    revision: ArchiveCodec.digest(bytes), kind: .ledger, title: shop.title,
                    savedAtMilliseconds: ArchiveCodec.milliseconds(ledger.savedAt ?? Date(timeIntervalSince1970: 0)), helperLines: lines, nativePayload: bytes))
            }
            if let lists = try RecordsNativeCodec.shoppingLibraryRecord(workspace, origin: "ledger/" + originID.uuidString,
                date: ledger.savedAt ?? Date(timeIntervalSince1970: 0)) { result.append(lists) }
            if let library = try RecordsNativeCodec.ledgerLibrary(workspace, feedbackOwner: feedbackOwner) {
                let bytes = try RecordsNativeCodec.canonical(RecordsLedgerDocument(formatVersion: library.ledgerDocumentVersion, workspace: library))
                result.append(ArchiveRecord(id: "meal-library", origin: "ledger/" + originID.uuidString,
                    revision: ArchiveCodec.digest(bytes), kind: .ledger, title: "Reusable dinners",
                    savedAtMilliseconds: ArchiveCodec.milliseconds(ledger.savedAt ?? Date(timeIntervalSince1970: 0)), nativePayload: bytes))
            }
        }
        var pickupMediaOrigin: UUID?
        if !pickup.pantryRestartAvailable {
            let pickupSnapshot = try await pickup.archiveListing()
            let pickupBatch = RecordsSnapshotProjection.project(pickupSnapshot.listing, origin: "pickups/" + pickupSnapshot.workspaceID.uuidString) { saved in
                let value = try RecordsNativeCodec.pickup(saved.payload)
                guard value.id == saved.id else { throw ArchiveError.invalidIdentity }
                let bytes = try RecordsNativeCodec.canonical(value)
                let lines = (value.basket?.current.lines ?? []).map { line in
                    HelperLine(label: line.name, originalAmount: line.quantity.originalLiteral, originalUnit: line.quantity.unit.rawValue)
                }
                return ArchiveRecord(id: saved.id.uuidString, origin: "pickups/" + pickupSnapshot.workspaceID.uuidString,
                    revision: ArchiveCodec.digest(bytes), kind: .pickup,
                    title: value.basket?.current.lines.first?.name ?? value.urgent.first?.meal ?? "Pickup",
                    savedAtMilliseconds: ArchiveCodec.milliseconds(saved.savedAt), helperLines: lines, nativePayload: bytes)
            }
            result += pickupBatch.records; unavailableRecords += pickupBatch.unavailable
            pickupMediaOrigin = pickupSnapshot.workspaceID
        }
        // A separately recovered workspace may have been edited since import. Export
        // its committed domain state, retaining the original source identity and parent.
        if let registry {
            let pendingOrigin = ledger.pendingLedgerDeletionReview.map { "ledger/" + $0.workspaceID.uuidString }
            var copies: [(id: String, records: [ArchiveRecord])] = []
            for saved in try await registry.refreshList() where saved.record.origin != pendingOrigin {
                do {
                    let records = try await recoveredSnapshot(saved, authorize: authorize, unavailableRecords: &unavailableRecords)
                    copies.append((saved.id, records))
                }
                catch {
                    guard authorize() else { throw ArchiveError.unavailable }
                    _ = omitRecovered(saved, reason: .unreadableStorage, unavailableRecords: &unavailableRecords)
                }
            }
            recoveredCopyIDsByRecord = RecordsSnapshotProjection.appendRecovered(copies, to: &result)
        }
        guard authorize() else { throw ArchiveError.unavailable }
        // Never scan a namespace supplied by a recovered file. Only live app stores
        // provide namespace authority; typed owner binding filters each attachment.
        var sourceMedia: [SourceMediaRecord] = []
        if ledger.ready, !ledger.hasPendingLedgerDeletion, let id = ledger.sourceWorkspaceID {
            let listing = try await mediaListing(workspaceID: id, authorize: authorize, unavailableRecords: &unavailableRecords)
            sourceMedia += listing.records
        }
        guard authorize() else { throw ArchiveError.unavailable }
        if let pickupMediaOrigin {
            sourceMedia += try await mediaListing(workspaceID: pickupMediaOrigin, authorize: authorize, unavailableRecords: &unavailableRecords).records
        }
        guard authorize() else { throw ArchiveError.unavailable }
        for index in result.indices {
            result[index] = try RecordsMediaCodec.attaching(sourceMedia, to: result[index])
        }
        return RecordsSnapshotBatch(records: try RecordsSnapshotProjection.mergeForExport(result), unavailable: unavailableRecords,
                                    liveSharedRecordIDs: shared.liveSharedRecordIDs,
                                    householdFetchedAtMilliseconds: shared.householdFetchedAtMilliseconds,
                                    recoveredCopyIDsByRecord: recoveredCopyIDsByRecord)
    }
    private func mediaListing(workspaceID: UUID, authorize: @escaping RecordsToolsModel.Authorization, liveScope: RecordsRecoveryCapture.Scope? = nil,
                              unavailableRecords: inout [RecordsUnavailableRecord]) async throws -> CaptureMediaArchiveListing {
        if let liveScope, liveScope.workspaceID != workspaceID { throw ArchiveError.invalidIdentity }
        let listing: CaptureMediaArchiveListing
        do {
            let readable = try await CaptureMediaStore.shared.archiveListing(workspaceID: workspaceID, authorize: authorize)
            listing = liveScope?.filtering(readable) ?? readable
        }
        catch {
            guard authorize() else { throw ArchiveError.unavailable }
            // Optional source-store failure does not hide healthy domain records.
            listing = CaptureMediaArchiveListing(unavailableCount: 1)
        }
        guard authorize() else { throw ArchiveError.unavailable }
        for index in 0..<listing.unavailableCount {
            unavailableRecords.append(RecordsUnavailableRecord(origin: "media/" + workspaceID.uuidString, recordID: "unavailable-\(index)",
                title: recordsText("Source reference"), reason: .unreadableStorage))
        }
        return listing
    }
    private func recoveredSnapshot(_ saved: RecoveredRecord, authorize: @escaping RecordsToolsModel.Authorization,
                                   unavailableRecords: inout [RecordsUnavailableRecord]) async throws -> [ArchiveRecord] {
        guard let registry, let directory, UUID(uuidString: saved.id) != nil else { throw ArchiveError.invalidIdentity }
        let lease = try await recoveryLifetime.begin(copy: saved, registry: registry, authorize: authorize)
        defer { recoveryLifetime.finish(lease) }
        let authorize = lease.authorize
        let folder = directory.appendingPathComponent("Recoveries", isDirectory: true).appendingPathComponent(saved.id, isDirectory: true)
        let filename: String
        switch saved.record.kind {
        case .comparison: filename = "comparison.sqlite"
        case .ledger: filename = "ledger.sqlite"
        case .pickup: filename = "pickup.sqlite"
        case .recipe, .sharedShop, .sharedHistory:
            do { try RecordsNativeCodec.validate(saved.record); return saved.record.nativePayload == nil ? [] : [saved.record] }
            catch { return omitRecovered(saved, reason: .invalidNative, unavailableRecords: &unavailableRecords) }
        }
        let url = folder.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else {
            do {
                try RecordsNativeCodec.validate(saved.record)
                if saved.record.kind == .ledger, let bytes = saved.record.nativePayload {
                    let workspace = try RecordsNativeCodec.ledger(bytes)
                    if workspace.privateMealFeedback.contains(where: { $0.owner != feedbackOwner }) {
                        var visible = workspace
                        visible.copyPrivateMealFeedback(from: workspace, owner: feedbackOwner)
                        let payload = try RecordsNativeCodec.canonical(RecordsLedgerDocument(formatVersion: visible.ledgerDocumentVersion, workspace: visible))
                        return [try RecordsNativeCodec.revised(saved.record, nativePayload: payload, id: saved.record.id,
                            title: saved.record.title, date: Date(timeIntervalSince1970: Double(saved.record.savedAtMilliseconds) / 1000),
                            lines: saved.record.helperLines)]
                    }
                }
                return [saved.record]
            }
            catch { return omitRecovered(saved, reason: .invalidNative, unavailableRecords: &unavailableRecords) }
        }
        if saved.record.kind == .ledger {
            let opened = try await RecordsRecoveryCapture.openLedger(copy: saved, directory: folder, authorize: authorize)
            let store = opened.store
            let current = try await store.load()
            try await store.close()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize() else { throw ArchiveError.unavailable }
            guard let current else { return omitRecovered(saved, reason: .unreadableStorage, unavailableRecords: &unavailableRecords) }
            do {
            let sources = try await mediaListing(workspaceID: opened.scope.workspaceID, authorize: authorize, liveScope: opened.scope, unavailableRecords: &unavailableRecords).records
            return try RecordsNativeCodec.recoveredLedger(saved, current: current, scope: opened.scope, sources: sources, feedbackOwner: feedbackOwner)
            } catch { return omitRecovered(saved, reason: .invalidNative, unavailableRecords: &unavailableRecords) }
        }
        let store: ComparisonStore
        let liveScope: RecordsRecoveryCapture.Scope?
        if saved.record.kind == .pickup {
            let opened = try await RecordsRecoveryCapture.openPickup(copy: saved, directory: folder, authorize: authorize)
            store = opened.store; liveScope = opened.scope
        } else { store = try ComparisonStore(url: url); liveScope = nil }
        let listing = try await store.listing()
        try await store.close()
        try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
        guard authorize() else { throw ArchiveError.unavailable }
        if listing.records.isEmpty && listing.unavailable.isEmpty { return omitRecovered(saved, reason: .unreadableStorage, unavailableRecords: &unavailableRecords) }
        let batch = RecordsSnapshotProjection.project(listing, origin: saved.record.origin, localCopyID: saved.id) { current in
            if saved.record.kind == .comparison {
                let value = try RecordsNativeCodec.comparison(current.payload), bytes = try RecordsNativeCodec.canonical(value)
                guard value.draft.id == current.id else { throw ArchiveError.invalidIdentity }
                return try RecordsNativeCodec.revised(saved.record, nativePayload: bytes, id: current.id.uuidString, title: value.draft.item, date: current.savedAt,
                    lines: [HelperLine(label: value.draft.item, originalAmount: value.draft.needed, originalUnit: value.draft.unit.rawValue)])
            }
            let value = try RecordsNativeCodec.pickup(current.payload), bytes = try RecordsNativeCodec.canonical(value)
            guard value.id == current.id else { throw ArchiveError.invalidIdentity }
            let lines = (value.basket?.current.lines ?? []).map { HelperLine(label: $0.name, originalAmount: $0.quantity.originalLiteral, originalUnit: $0.quantity.unit.rawValue) }
            return try RecordsNativeCodec.revised(saved.record, nativePayload: bytes, id: current.id.uuidString, title: current.title, date: current.savedAt, lines: lines)
        }
        unavailableRecords += batch.unavailable
        if let liveScope {
            let sources = try await mediaListing(workspaceID: liveScope.workspaceID, authorize: authorize, liveScope: liveScope, unavailableRecords: &unavailableRecords).records
            return try batch.records.map { try RecordsMediaCodec.attaching(sources, to: $0, liveScope: liveScope) }
        }
        return batch.records
    }
    private func omitRecovered(_ saved: RecoveredRecord, reason: RecordsUnavailableRecord.Reason,
                               unavailableRecords: inout [RecordsUnavailableRecord]) -> [ArchiveRecord] {
        unavailableRecords.append(RecordsUnavailableRecord(origin: saved.record.origin, recordID: saved.record.id, title: saved.record.title, reason: reason, localCopyID: saved.id))
        return []
    }
    private func validate(_ record: ArchiveRecord) async throws {
        guard let authorize = captureAuthorization(), authorize() else { throw ArchiveError.unavailable }
        try await synchronizeErasure()
        guard authorize() else { throw ArchiveError.unavailable }
        for attachment in record.media ?? [] {
            let source = try RecordsMediaCodec.decode(attachment)
            let retired = try await CaptureMediaStore.shared.isRetired(source)
            guard !retired else { throw ArchiveError.conflict }
            guard authorize() else { throw ArchiveError.unavailable }
        }
        if let pending = ledger.pendingLedgerDeletionReview, record.origin == "ledger/" + pending.workspaceID.uuidString {
            throw ArchiveError.unavailable
        }
        if let store = app.store, record.origin == "comparisons/" + store.workspaceID.uuidString,
           let id = UUID(uuidString: record.id), try await store.isErased(id: id) { throw ArchiveError.conflict }
        if record.origin == pickupOrigin, let id = UUID(uuidString: record.id),
           try await pickup.archiveTombstones().contains(where: { $0.id == id }) { throw ArchiveError.conflict }
        if record.kind == .pickup || record.kind == .ledger {
            if let stores = pickup.pantryErasureStores {
                try await PantryArchivePrivacyValidator.validate(record, inventory: stores.inventory,
                    ledger: stores.configuration.ledger, gate: stores.configuration.gate,
                    retiredOrigins: pickup.retiredPantryOrigins, authorize: authorize)
            } else if pickup.usesLivePantry {
                throw ArchiveError.unavailable
            }
        }
        guard authorize() else { throw ArchiveError.unavailable }
        try RecordsNativeCodec.validate(record)
    }
    func deleteWholeLedger(_ review: WholeLedgerDeletionReview) async throws {
        guard !deletingLedger, let registry else { throw ArchiveError.unavailable }
        deletingLedger = true; defer { deletingLedger = false }
        tools?.invalidateForSourceErasure()
        // Keep the same deletion intent until both durable erasure and all local
        // recovery projections/workspaces have been reconciled successfully.
        try await RecordsLedgerErasure.complete(review, ledger: ledger, registry: registry, cleanup: erasureCleanup) {
            try await self.purgeOrphanWorkspaces()
        }
        await tools?.refresh()
    }
    private func delete(_ record: ArchiveRecord, authorize: @escaping RecordsToolsModel.Authorization) async throws {
        if record.kind == .pickup {
            let snapshot = try await pickup.archiveSnapshot()
            guard record.origin == "pickups/" + snapshot.workspaceID.uuidString,
                  let saved = snapshot.records.first(where: { $0.id.uuidString == record.id }) else { throw ArchiveError.unavailable }
            let bytes = try RecordsNativeCodec.canonical(RecordsNativeCodec.pickup(saved.payload))
            guard ArchiveCodec.digest(bytes) == record.revision else { throw ArchiveError.deletionSelectionChanged }
            guard authorize() else { throw ArchiveError.unavailable }
            try await pickup.deleteArchived(id: saved.id, expectedRevision: saved.revision, operationID: UUID())
            try await synchronizeErasure()
            return
        }
        guard record.kind == .comparison, let store = app.store,
              record.origin == "comparisons/" + store.workspaceID.uuidString,
              let id = UUID(uuidString: record.id), let saved = try await store.load(id: id) else { throw ArchiveError.unavailable }
        let bytes = try RecordsNativeCodec.canonical(RecordsNativeCodec.comparison(saved.payload))
        guard ArchiveCodec.digest(bytes) == record.revision else { throw ArchiveError.deletionSelectionChanged }
        guard authorize() else { throw ArchiveError.unavailable }
        _ = try await store.erase(id: id, expectedRevision: saved.revision, operationID: UUID(), at: Date())
        try await synchronizeErasure()
        await app.refresh()
    }
    private func open(_ saved: RecoveredRecord) async throws {
        guard let baseAuthorize = captureAuthorization(), baseAuthorize() else { throw ArchiveError.unavailable }
        try await validate(saved.record)
        guard baseAuthorize() else { throw ArchiveError.unavailable }
        guard let registry, let directory, let current = try await registry.refreshList().first(where: { $0.id == saved.id }), current == saved,
              let localID = UUID(uuidString: saved.id), let bytes = saved.record.nativePayload else { throw ArchiveError.unavailable }
        guard baseAuthorize() else { throw ArchiveError.unavailable }
        let lease = try await recoveryLifetime.begin(copy: saved, registry: registry, authorize: baseAuthorize)
        defer { recoveryLifetime.finish(lease) }
        let authorize = lease.authorize
        if saved.record.kind == .recipe {
            let recipe = try JSONDecoder().decode(ImportedRecipe.self, from: bytes).validated()
            destination = Destination(id: saved.id, content: .recipe(recipe)); return
        }
        let folder = directory.appendingPathComponent("Recoveries", isDirectory: true).appendingPathComponent(localID.uuidString, isDirectory: true)
        try protectDirectory(folder)
        switch saved.record.kind {
        case .comparison:
            let payload = try RecordsNativeCodec.comparison(bytes)
            let url = folder.appendingPathComponent("comparison.sqlite")
            let store = try ComparisonStore(url: url)
            if try await store.load(id: payload.draft.id) == nil {
                try await store.save(id: payload.draft.id, title: payload.draft.item, payload: bytes, savedAt: Date(timeIntervalSince1970: Double(saved.record.savedAtMilliseconds) / 1000))
            }
            try await store.close()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            let isolated = AppModel(databaseURL: url); await isolated.open()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize(), isolated.ready, let record = isolated.records.first else { throw ArchiveError.unavailable }
            destination = Destination(id: saved.id, content: .comparison(isolated, try isolated.decode(record), record))
        case .ledger:
            _ = try RecordsNativeCodec.ledger(bytes)
            let url = folder.appendingPathComponent("ledger.sqlite")
            let store = try await RecordsRecoveryCapture.openLedger(copy: saved, directory: folder, authorize: authorize).store
            if try await store.load() == nil { try await store.save(payload: bytes, expectedRevision: 0, operationID: UUID(), savedAt: Date(timeIntervalSince1970: Double(saved.record.savedAtMilliseconds) / 1000)) }
            try await store.close()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            let isolated = LedgerModel(databaseURL: url, isRecoveredCopy: true); await isolated.open()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize(), isolated.ready else { throw ArchiveError.unavailable }
            destination = Destination(id: saved.id, content: .ledger(isolated))
        case .pickup:
            let value = try RecordsNativeCodec.pickup(bytes)
            let url = folder.appendingPathComponent("pickup.sqlite")
            let store = try await RecordsRecoveryCapture.openPickup(copy: saved, directory: folder, authorize: authorize).store
            if try await store.load(id: value.id) == nil { try await store.save(id: value.id, title: saved.record.title, payload: bytes, savedAt: value.savedAt) }
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            let isolated = PickupModel(store: store, databaseURL: url); await isolated.load()
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize(), isolated.ready else { throw ArchiveError.unavailable }
            isolated.selectedID = value.id
            destination = Destination(id: saved.id, content: .pickup(isolated))
        case .sharedHistory:
            _ = try SharedHistoryArchiveAdapter.validate(saved.record)
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize() else { throw ArchiveError.unavailable }
            destination = Destination(id: saved.id, content: .sharedRecord(saved.record, try SharedHistoryArchiveAdapter.readable(saved.record)))
        case .sharedShop:
            _ = try SharedRecordArchiveAdapter.validate(saved.record)
            try await recoveryLifetime.revalidate(lease, copy: saved, registry: registry)
            guard authorize() else { throw ArchiveError.unavailable }
            destination = Destination(id: saved.id, content: .sharedRecord(saved.record, try SharedRecordArchiveAdapter.readable(saved.record)))
        case .recipe: break
        }
    }
}

private struct RecordsLedgerDeletionView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var ledger: LedgerModel
    let review: WholeLedgerDeletionReview
    let erase: () async throws -> Void
    @State private var attempting = false
    @State private var completed = false
    @State private var needsReview = false
    @State private var failure: String?
    private var effectiveReview: WholeLedgerDeletionReview { ledger.pendingLedgerDeletionReview ?? review }
    var body: some View {
        WorkingForm {
            Section {
                Label(recordsText("Delete the entire local ledger"), systemImage: "exclamationmark.triangle")
                    .marketJournalTitle(.title2)
                    .foregroundStyle(Theme.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(recordsText("This permanently deletes every shopping list, dinner plan, reusable dinner and saved revision in this ledger."))
                Text(String(format: recordsText("%lld shopping lists · %lld reusable dinners"), Int64(effectiveReview.shopCount), Int64(effectiveReview.reusableDinnerCount)))
                    .font(.headline).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                if let tokens = effectiveReview.draftTokens {
                    Text(String(format: recordsText("Shopping drafts to delete: %lld"), Int64(tokens.count)))
                    if !tokens.isEmpty {
                        Text(recordsText("Exports include saved lists. To keep a shopping draft, add its groceries to a list before exporting."))
                    }
                }
                Text(recordsText("Pack comparisons, pickup histories, imported recipe source files and files already shared are kept."))
                    .font(.footnote)
                Text(recordsText("Recovered copies from this ledger are also removed. An old backup cannot restore this retired ledger on this iPhone."))
                    .font(.footnote)
                Text(recordsText("This cannot be undone. Export anything you want to keep before continuing."))
                    .font(.headline)
            }
            if completed {
                Section { Text(recordsText("The reviewed ledger and its history were deleted. You can start a new ledger in Shop.")) }
            } else {
                if let failure { Section { Text(failure).foregroundStyle(Theme.error) } }
                if ledger.hasPendingLedgerDeletion {
                    Section { Text(recordsText("This deletion was already confirmed. Retry finishes the same operation; it does not delete a newer ledger.")) }
                }
                if attempting { ProgressView(recordsText("Deleting the reviewed ledger…")) }
                else if needsReview {
                    Button(recordsText("Close and review again")) { dismiss() }
                } else {
                    Button(recordsText(ledger.hasPendingLedgerDeletion ? "Retry confirmed ledger deletion" : "Permanently delete entire ledger"), role: .destructive) {
                        Task {
                            attempting = true; failure = nil
                            defer { attempting = false }
                            do { try await erase(); completed = true }
                            catch LedgerDeletionError.staleReview {
                                needsReview = true
                                failure = recordsText("The ledger changed after review. Nothing was deleted. Review the entire ledger again.")
                            } catch {
                                failure = recordsText("Deletion or recovery cleanup is pending. Retry the same confirmed operation.")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(recordsText("Entire ledger deletion"))
        .interactiveDismissDisabled(attempting)
    }
}

private struct RecordsRecipeAdoptionView: View {
    let recipe: ImportedRecipe
    let copyID: String
    @ObservedObject var ledger: LedgerModel
    let dinnerModel: DinnerFeatureModel?
    let cooking: CookingSessionContext?
    @State private var editing = false
    private var template: MealTemplate {
        // An ambiguous yield opens a blank servings field. The editor confirms any explicit serving count.
        MealTemplate(title: recipe.title, servings: recipe.suggestedServings ?? .one,
            ingredients: recipe.ingredients.map(ImportedRecipe.ingredientDraft),
            notes: [recipe.yieldText, recipe.notes].filter { !$0.isEmpty }.joined(separator: "\n"), sourceURL: recipe.sourceURL,
            recipeSteps: recipe.steps.isEmpty ? nil : recipe.cookingSteps)
    }
    var body: some View {
        WorkingForm {
            VStack(alignment: .leading, spacing: 6) {
                Text(recipe.title).marketJournalTitle()
                if !recipe.yieldText.isEmpty {
                    Text(verbatim: recipe.yieldText).foregroundStyle(Theme.secondary)
                }
            }
            .padding(.vertical, 4)
            if dinnerModel != nil {
                ImportedRecipeShoppingLink(recipe: recipe, ledger: ledger, copyID: copyID)
            }
            if let cooking {
                NavigationLink(recordsText("Cook this recipe")) {
                    CookingSessionView(title: recipe.title, steps: recipe.cookingSteps, ingredients: recipe.ingredients,
                        legacyNotes: recipe.notes, yieldText: recipe.yieldText, context: cooking,
                        finishTitle: ledger.shop == nil ? nil : recordsText("Choose a dinner for this pickup")) {
                            dinnerEditor
                        }.id(cooking.key)
                }.accessibilityIdentifier("cooking.openRecipe")
            }
            if !recipe.ingredients.isEmpty {
                Section(dinnerText("Ingredients")) {
                    ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { _, value in Text(verbatim: value) }
                }
            }
            if !recipe.steps.isEmpty {
                NavigationLink(recordsText("Cooking steps")) { RecipeStepReviewView(steps: recipe.cookingSteps, ingredients: recipe.ingredients) }
            }
            ForEach(Array(recipe.steps.enumerated()), id: \.offset) { _, value in Text(value) }
            if !recipe.notes.isEmpty {
                Section(dinnerText("Notes")) { Text(verbatim: recipe.notes) }
            }
            if let source = recipe.sourceURL {
                Section(recordsText("Recipe source")) { Text(verbatim: source).textSelection(.enabled) }
            }
            Text(recordsText("Original ingredient and yield text stays saved. Review servings and ingredient quantities before choosing this dinner."))
            if let shop = ledger.shop {
                Text(shop.title)
                Button(recordsText("Review for this pickup")) { editing = true }
                    .buttonStyle(PrimaryAction())
                    .disabled(!ledger.ready || ledger.saving || ledger.hasPendingSave)
            } else {
                Text(recordsText("Start a pickup in Shop to choose this saved recipe. The original recipe remains here."))
            }
        }
        .navigationTitle(recordsText("Saved recipe"))
        .sheet(isPresented: $editing) {
            NavigationStack { dinnerEditor }
        }
    }
    @ViewBuilder private var dinnerEditor: some View {
        if let dinnerModel {
            DinnerTemplateEditor(model: dinnerModel, purpose: .manual, initial: template, servingsUnknown: recipe.suggestedServings == nil)
        } else {
            LedgerMealEditor(model: ledger, template: template, chooseNow: true, servingsUnknown: recipe.suggestedServings == nil)
        }
    }
}
