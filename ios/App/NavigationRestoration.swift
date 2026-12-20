import Foundation
import Combine

/// These locators contain identities only. No grant, role, consent, financial
/// projection, form draft or verified session is recovered from this file.
enum AdultTab: String, Codable, CaseIterable { case pantry, shop, dinners, records }
struct HouseholdNavigationIdentity: Codable, Hashable {
    let subject: String
    let householdID: String
    let memberID: String
    let shopID: String?

    init(_ scope: ContextualHouseholdScope) {
        subject = scope.subject; householdID = scope.householdID
        memberID = scope.memberID; shopID = scope.shopID
    }
    func matches(_ scope: ContextualHouseholdScope) -> Bool {
        self == Self(scope)
    }
}
enum RestorableDestination: Codable, Hashable {
    case shoppingList(actorID: UUID, workspaceID: UUID, shopID: UUID?)
    case savedComparisons(actorID: UUID, workspaceID: UUID)
    case comparison(actorID: UUID, workspaceID: UUID, recordID: UUID)
    case household(ContextualHouseholdDestination, HouseholdNavigationIdentity)
}
struct NavigationSnapshot: Codable, Equatable {
    let version: Int
    var selection: AdultTab
    var shop: [RestorableDestination]
    var pantry: [RestorableDestination] = []
    var dinners: [RestorableDestination]
    var records: [RestorableDestination]
    static let empty = Self(version: 1, selection: .pantry, shop: [], dinners: [], records: [])
    subscript(_ tab: AdultTab) -> [RestorableDestination] {
        get { switch tab { case .shop: shop; case .pantry: pantry; case .dinners: dinners; case .records: records } }
        set { switch tab { case .shop: shop = newValue; case .pantry: pantry = newValue; case .dinners: dinners = newValue; case .records: records = newValue } }
    }
}
extension NavigationSnapshot {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        selection = try values.decode(AdultTab.self, forKey: .selection)
        shop = try values.decode([RestorableDestination].self, forKey: .shop)
        // A version-one snapshot written before the Pantry tab has no Pantry path.
        pantry = try values.decodeIfPresent([RestorableDestination].self, forKey: .pantry) ?? []
        dinners = try values.decode([RestorableDestination].self, forKey: .dinners)
        records = try values.decode([RestorableDestination].self, forKey: .records)
    }
}

final class NavigationSnapshotStore {
    // Stores can be recreated for the same file. Keep ordinary taps off the
    // main thread, but order reads, suspension and access invalidation after
    // any queued navigation so an older write can never reinstate a route.
    private static let checkpoints = DispatchQueue(label: "dev.roominthecart.navigation.checkpoints")
    private let url: URL
    init(url: URL) { self.url = url }
    static func applicationStore() -> NavigationSnapshotStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var directory = base.appendingPathComponent("RoomInTheCart", isDirectory: true)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            directory = base.appendingPathComponent("UITestWorkspace", isDirectory: true)
            if ProcessInfo.processInfo.arguments.contains("--reset-test-workspace") {
                checkpoints.sync {
                    _ = try? FileManager.default.removeItem(at: directory.appendingPathComponent("navigation.json"))
                }
            }
        }
        #endif
        return .init(url: directory.appendingPathComponent("navigation.json"))
    }
    func load() -> NavigationSnapshot {
        Self.checkpoints.sync { Self.read(from: url) }
    }
    private static func read(from url: URL) -> NavigationSnapshot {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 16_384, let data = try? Data(contentsOf: url),
              let value = try? JSONDecoder().decode(NavigationSnapshot.self, from: data),
              value.version == 1, AdultTab.allCases.allSatisfy({ value[$0].count <= 4 }) else { return .empty }
        return value
    }
    func save(_ value: NavigationSnapshot) {
        Self.checkpoints.sync { Self.write(value, to: url) }
    }
    func enqueue(_ value: NavigationSnapshot) {
        Self.checkpoints.async { [url] in Self.write(value, to: url) }
    }
    private static func write(_ value: NavigationSnapshot, to url: URL) {
        guard let bytes = try? JSONEncoder().encode(value), bytes.count <= 16_384 else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Navigation is optional. A failed checkpoint never prevents opening
            // the durable source through its ordinary root.
        }
    }
}

@MainActor final class NavigationRestorationModel: ObservableObject {
    @Published private(set) var selection: AdultTab
    @Published private(set) var shopPath: [RestorableDestination] = []
    @Published private(set) var pantryPath: [RestorableDestination] = []
    @Published private(set) var dinnersPath: [RestorableDestination] = []
    @Published private(set) var recordsPath: [RestorableDestination] = []
    private var snapshot: NavigationSnapshot
    private let store: NavigationSnapshotStore
    private weak var app: AppModel?
    private weak var ledger: LedgerModel?
    private weak var household: HouseholdModel?
    private weak var access: WorkspaceAccess?
    private var subscriptions: Set<AnyCancellable> = []
    private var pendingReconciliation = false
    private var suspended = false
    private var sawLiveHousehold = false
    private var resumingHousehold = false

    init(store: NavigationSnapshotStore = .applicationStore()) {
        self.store = store; snapshot = store.load(); selection = snapshot.selection
    }
    func bind(app: AppModel, ledger: LedgerModel, household: HouseholdModel, access: WorkspaceAccess) {
        guard subscriptions.isEmpty else { return }
        self.app = app; self.ledger = ledger; self.household = household; self.access = access
        let previous = household.onScopeChange
        household.onScopeChange = { [weak self] in
            self?.householdScopeWillChange(); previous?()
        }
        for publisher in [app.objectWillChange.eraseToAnyPublisher(), ledger.objectWillChange.eraseToAnyPublisher(),
                          household.objectWillChange.eraseToAnyPublisher(), access.objectWillChange.eraseToAnyPublisher()] {
            publisher.sink { [weak self] _ in
                // A single save can publish several properties. Validate the
                // final state once, after those synchronous changes settle.
                // Scope revocation above still invalidates routes immediately.
                guard let self, !self.pendingReconciliation else { return }
                self.pendingReconciliation = true
                Task { @MainActor [weak self] in
                    await Task.yield()
                    self?.pendingReconciliation = false
                    self?.reconcile()
                }
            }.store(in: &subscriptions)
        }
        reconcile()
    }
    func path(for tab: AdultTab) -> [RestorableDestination] {
        switch tab { case .shop: shopPath; case .pantry: pantryPath; case .dinners: dinnersPath; case .records: recordsPath }
    }
    func select(_ tab: AdultTab) {
        guard selection != tab || snapshot.selection != tab else { return }
        selection = tab; snapshot.selection = tab; store.enqueue(snapshot)
    }
    func setPath(_ path: [RestorableDestination], for tab: AdultTab) {
        snapshot[tab] = Array(path.prefix(4))
        let requested = snapshot
        reconcile()
        // Reconciliation already saved any correction synchronously.
        if requested == snapshot { store.enqueue(snapshot) }
    }
    /// Follow a committed picker action only while its originating list is still open.
    func replaceShoppingList(_ source: RestorableDestination, with shopID: UUID) {
        guard !suspended, selection == .shop, access?.unlocked == true,
              shopPath.last == source, snapshot.shop == shopPath,
              case let .shoppingList(actor, workspace, _) = source else { return }
        let replacement = RestorableDestination.shoppingList(actorID: actor, workspaceID: workspace, shopID: shopID)
        guard validation(replacement, lostLiveScope: false) == .allowed else { return }
        setPath(Array(shopPath.dropLast()) + [replacement], for: .shop)
    }
    /// Called before the privacy curtain and household lock clear live models.
    func suspend() { suspended = true; resumingHousehold = true; store.save(snapshot) }
    func resume() { suspended = false; reconcile() }
    /// An explicit incoming shortcut wins even if it arrives before stores open.
    func preferIncomingLink() {
        snapshot = .empty
        snapshot.selection = .shop
        selection = snapshot.selection
        publishPaths(shop: [], pantry: [], dinners: [], records: [])
        store.save(snapshot)
    }
    func reconcile() {
        guard !suspended, let household, let access else { return }
        if household.usesScopedHouseholdRoot {
            let needsReset = !sawLiveHousehold || snapshot != .empty
            snapshot = .empty
            if selection != snapshot.selection { selection = snapshot.selection }
            publishPaths(shop: [], pantry: [], dinners: [], records: [])
            if needsReset { store.save(snapshot) }
            sawLiveHousehold = true; return
        }
        let live = contextualScope(household)
        let lostLiveScope = sawLiveHousehold && (household.identity == nil || (live == nil && !resumingHousehold))
        if live != nil { sawLiveHousehold = true; resumingHousehold = false }
        var visible: [AdultTab: [RestorableDestination]] = [:]
        var changed = false
        for tab in AdultTab.allCases {
            var allowed: [RestorableDestination] = []
            for (index, savedRoute) in snapshot[tab].enumerated() {
                var route = savedRoute
                // Opening Start pickup before a shop exists becomes a concrete
                // shop locator as soon as the first durable draft is committed.
                if case .shoppingList(let actor, let workspace, nil) = route,
                   actor == access.localActorID, ledger?.sourceWorkspaceID == workspace,
                   let id = ledger?.shop?.id {
                    route = .shoppingList(actorID: actor, workspaceID: workspace, shopID: id)
                    snapshot[tab][index] = route; changed = true
                }
                let result = validation(route, lostLiveScope: lostLiveScope)
                if result == .invalid {
                    snapshot[tab] = Array(snapshot[tab].prefix(index)); changed = true; break
                }
                guard result == .allowed, access.unlocked else { break }
                allowed.append(route)
            }
            visible[tab] = allowed
        }
        publishPaths(shop: visible[.shop] ?? [], pantry: visible[.pantry] ?? [], dinners: visible[.dinners] ?? [], records: visible[.records] ?? [])
        if changed { store.save(snapshot) }
    }
    private func householdScopeWillChange() {
        guard sawLiveHousehold, !suspended, !resumingHousehold else { return }
        // This hook runs before sign-out, revocation or a new enrollment clears
        // the live projection. Persist invalidation before any network await.
        func localPrefix(_ path: [RestorableDestination]) -> [RestorableDestination] {
            Array(path.prefix { route in if case .household = route { return false }; return true })
        }
        for tab in AdultTab.allCases { snapshot[tab] = localPrefix(snapshot[tab]) }
        publishPaths(shop: localPrefix(shopPath), pantry: localPrefix(pantryPath), dinners: localPrefix(dinnersPath), records: localPrefix(recordsPath))
        store.save(snapshot)
    }
    private enum Validation: Equatable { case allowed, waiting, invalid }
    private func validation(_ route: RestorableDestination, lostLiveScope: Bool) -> Validation {
        guard let access, let household else { return .waiting }
        switch route {
        case .shoppingList(let actor, let workspace, let shop):
            guard actor == access.localActorID else { return .invalid }
            guard let ledger, !ledger.hasPendingLedgerDeletion else { return .invalid }
            guard ledger.ready else { return .waiting }
            guard ledger.sourceWorkspaceID == workspace, ledger.shop?.id == shop,
                  shop == nil || ledger.workspace.shops.contains(where: { $0.id == shop }) else { return .invalid }
            return .allowed
        case .savedComparisons(let actor, let workspace):
            guard actor == access.localActorID else { return .invalid }
            guard let app, app.ready, app.hasLoadedRecords, app.error == nil else { return .waiting }
            return app.store?.workspaceID == workspace ? .allowed : .invalid
        case .comparison(let actor, let workspace, let id):
            guard actor == access.localActorID else { return .invalid }
            guard let app, app.ready, app.hasLoadedRecords, app.error == nil else { return .waiting }
            guard app.store?.workspaceID == workspace,
                  let record = app.records.first(where: { $0.id == id }), (try? app.decode(record)) != nil else { return .invalid }
            return .allowed
        case .household(let destination, let identity):
            guard destination != .composer, !lostLiveScope else { return .invalid }
            if let subject = household.identity?.subject, subject != identity.subject { return .invalid }
            guard let scope = contextualScope(household) else { return .waiting }
            guard identity.matches(scope), scope.permits(destination) else { return .invalid }
            return .allowed
        }
    }
    private func publishPaths(shop: [RestorableDestination], pantry: [RestorableDestination], dinners: [RestorableDestination], records: [RestorableDestination]) {
        if shopPath != shop { shopPath = shop }
        if pantryPath != pantry { pantryPath = pantry }
        if dinnersPath != dinners { dinnersPath = dinners }
        if recordsPath != records { recordsPath = records }
    }
}
