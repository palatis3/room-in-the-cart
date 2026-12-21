import Foundation
import LocalStore
import CoreDomain

@MainActor final class AppModel: ObservableObject {
    @Published var records: [SavedComparison] = [] { didSet { listingVersion = nil } }
    @Published var unavailableRecords: [UnavailableComparison] = [] { didSet { listingVersion = nil } }
    @Published var error: String? { didSet { if error != nil { listingVersion = nil } } }
    @Published var ready = false
    @Published private(set) var hasLoadedRecords = false
    private(set) var store: ComparisonStore?
    private let databaseURL: URL
    private var listingVersion: ComparisonListingVersion?
    private var refreshInFlight: Task<Void, Never>?
    private var refreshPending = false

    init(databaseURL: URL? = nil) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var folder = base.appendingPathComponent("RoomInTheCart", isDirectory: true)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            folder = base.appendingPathComponent("UITestWorkspace", isDirectory: true)
        }
        #endif
        self.databaseURL = databaseURL ?? folder.appendingPathComponent("local.sqlite")
    }

    func open() async {
        guard !ready else { return }
        do {
            let directory = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--reset-test-workspace"), directory.lastPathComponent == "UITestWorkspace" {
                UserDefaults.standard.removeObject(forKey: PickupFeedbackSection.consentKey)
                LocalPickupFeedbackConsent.shared.resetForUITest()
                for suffix in ["", "-wal", "-shm"] {
                    let file = URL(fileURLWithPath: databaseURL.path + suffix)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                }
            }
            #endif
            #if DEBUG && targetEnvironment(simulator)
            if directory.lastPathComponent == "UITestWorkspace" { try await TonightRecipeLibrary.seedShopperTestLibrary() }
            #endif
            store = try ComparisonStore(url: databaseURL)
            ready = true
            await refresh()
        } catch { Diagnostics.record(.localStoreUnavailable); self.error = tr("Could not open saved comparisons. Your records have not been removed. Try again.") }
    }

    func refresh() async {
        guard store != nil else { return }
        // A save or erase may request another refresh while a tab is reading.
        // Wait for the last requested read before returning to either caller.
        refreshPending = true
        if let refreshInFlight {
            await refreshInFlight.value
            return
        }
        let task = Task { await refreshListings() }
        refreshInFlight = task
        await task.value
    }

    private func refreshListings() async {
        defer { refreshInFlight = nil }
        while refreshPending, let store {
            refreshPending = false
            let previous = listingVersion
            do {
                let update = try await store.listing(ifChangedSince: previous)
                guard !refreshPending, self.store === store else { continue }
                guard let update else {
                    // A caller replaced the visible rows while SQLite checked the version.
                    if previous != listingVersion { refreshPending = true }
                    continue
                }
                let listing = update.listing
                if records != listing.records { records = listing.records }
                if unavailableRecords != listing.unavailable { unavailableRecords = listing.unavailable }
                if error != nil { error = nil }
                if !hasLoadedRecords { hasLoadedRecords = true }
                listingVersion = update.version
            } catch {
                guard !refreshPending, self.store === store else { continue }
                Diagnostics.record(.localReadFailed)
                self.error = tr("Could not open saved comparisons. Your records have not been removed. Try again.")
            }
        }
    }

    func decode(_ record: SavedComparison) throws -> ComparisonDraft {
        try Self.validated(record).draft
    }

    /// A readable comparison can have no single pack to recommend.
    struct SavedComparisonPreview {
        let packSummary: String?
    }

    static func savedComparisonPreview(_ record: SavedComparison) -> SavedComparisonPreview? {
        guard let saved = try? validated(record) else { return nil }
        // A lowest price among two alternatives isn't evidence that the shopper picked it.
        guard case let .one(offer, result) = TripPackOptions(inputs: saved.request, result: saved.result,
                                                             exclusion: saved.draft.setAsidePack),
              result.isResolved, let size = offer.usableQuantity, let count = result.packsToBuy, count > 0,
              let total = result.totalCost else { return SavedComparisonPreview(packSummary: nil) }
        let pack = tr(offer.id == saved.request.offerA.id ? "Pack A" : "Pack B")
        let amount = size.originalLiteral + " " + size.unit.comparisonLabel(for: size.amount)
        let text = [pack, count.formatted() + " × " + amount, moneyText(total)].joined(separator: " · ")
        return SavedComparisonPreview(packSummary: text)
    }

    private static func validated(_ record: SavedComparison) throws ->
        (draft: ComparisonDraft, request: ComparisonRequest, result: CoreDomain.ComparisonResult) {
        let payload = try JSONDecoder().decode(SavedPayload.self, from: record.payload)
        guard payload.formatVersion == 1, payload.draft.id == record.id else { throw EntryError.unsupportedVersion }
        let request = try ComparisonModel(draft: payload.draft).request()
        let computed = try PackComparison.evaluate(request)
        if let version = payload.calculationVersion {
            guard version == SavedPayload.currentCalculationVersion,
                  payload.roundingPolicy == SavedPayload.roundingPolicy(for: payload.draft.currency),
                  payload.normalizedRequest == request, payload.answer == computed else {
                throw EntryError.unsupportedVersion
            }
        } else if payload.normalizedRequest != nil || payload.answer != nil || payload.roundingPolicy != nil {
            throw EntryError.unsupportedVersion
        }
        return (payload.draft, request, computed)
    }
}
