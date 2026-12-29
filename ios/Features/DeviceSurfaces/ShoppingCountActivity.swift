import ActivityKit
import DeviceSurfaces
import SwiftUI

/// Lives in memory only. The system receives one integer and a fixed stale date.
struct ShoppingCountScope: Equatable {
    let identity: CapturePrivateIdentity
    let workspace, inventory, shop: UUID
}

enum ShoppingCountSource: Equatable {
    case unavailable
    case saving(ShoppingCountScope)
    case current(ShoppingCountScope, remaining: Int)
}

@MainActor struct ShoppingCountDriver {
    typealias Live = Activity<ShoppingCountAttributes>
    struct Handle {
        let active: @MainActor () -> Bool
        let update: @MainActor (Int, Date) async -> Bool
        let end: @MainActor () async -> Void
        let watch: @MainActor () async -> Void
    }

    let enabled: () -> Bool
    let clearOrphans: () -> Void
    let request: (Int, Date) throws -> Handle

    static var system: Self {
        let authorization = ActivityAuthorizationInfo()
        func end(_ live: Live) async {
            await live.end(.init(state: .init(remaining: 0), staleDate: .distantPast), dismissalPolicy: .immediate)
        }
        return Self(enabled: { authorization.areActivitiesEnabled }, clearOrphans: {
            // Capture only preexisting activities. A new opt-in must survive this cleanup.
            for old in Live.activities { Task { await end(old) } }
        }, request: { remaining, expiry in
            let live = try Live.request(attributes: .init(),
                content: .init(state: .init(remaining: remaining), staleDate: expiry), pushType: nil)
            return Handle(active: { live.activityState == .active }, update: { count, deadline in
                guard live.activityState == .active else { return false }
                await live.update(.init(state: .init(remaining: count), staleDate: deadline))
                return live.activityState == .active && live.content.state.remaining == count
            }, end: { await end(live) }, watch: {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        for await state in live.activityStateUpdates where state != .active { return }
                    }
                    group.addTask {
                        for await enabled in authorization.activityEnablementUpdates where !enabled { return }
                    }
                    _ = await group.next()
                    group.cancelAll()
                }
            })
        })
    }
}

@MainActor final class ShoppingCountActivity: ObservableObject {
    nonisolated static let lifetime: TimeInterval = 3600
    private let driver: ShoppingCountDriver?
    private let now: () -> Date
    private struct Session {
        let id = UUID()
        let scope: ShoppingCountScope
        let start: Date
        var expiry: Date { start.addingTimeInterval(ShoppingCountActivity.lifetime) }
        let handle: ShoppingCountDriver.Handle
        var count: Int
    }
    @Published private var session: Session?
    @Published private(set) var failed = false
    private var expiryTask, watchTask, updateTask: Task<Void, Never>?
    var source: () -> ShoppingCountSource = { .unavailable }

    init(driver: ShoppingCountDriver?, now: @escaping () -> Date) {
        self.driver = driver
        self.now = now
    }

    var showing: Bool { session != nil }
    var activeScope: ShoppingCountScope? { session?.scope }
    var enabled: Bool { driver?.enabled() == true }
    func reconcileLaunch() { driver?.clearOrphans() }

    /// Only a deliberate foreground tap ever reaches request().
    func start(shop: UUID) {
        guard !showing else { return }
        failed = false
        guard let driver, driver.enabled(), case let .current(scope, count) = source(),
              scope.shop == shop, count > 0 else { failed = true; return }
        let start = now()
        do {
            let handle = try driver.request(count, start.addingTimeInterval(Self.lifetime))
            let current = Session(scope: scope, start: start, handle: handle, count: count)
            session = current
            let id = current.id
            expiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.lifetime))
                guard !Task.isCancelled, self?.session?.id == id else { return }
                self?.stop()
            }
            watchTask = Task { [weak self] in
                await handle.watch()
                guard !Task.isCancelled, self?.session?.id == id else { return }
                self?.stop()
            }
        } catch { failed = true }
    }

    /// The final displayed value stays at the last commit during a save. Any
    /// failure, loss of authority or change of list requires a new opt-in.
    func refresh() {
        guard let current = session else { return }
        let instant = now()
        guard enabled, current.handle.active(), instant >= current.start, instant < current.expiry else {
            stop(); return
        }
        switch source() {
        case .saving(current.scope): return
        case .current(current.scope, let count) where count > 0:
            guard updateTask == nil, count != current.count else { return }
            updateTask = Task { [weak self] in
                guard let self, self.session?.id == current.id else { return }
                // Read again after suspension and serialize updates. A slow
                // write must never overwrite a newer committed count.
                guard self.source() == .current(current.scope, remaining: count),
                      self.now() < current.expiry, self.enabled else {
                    self.updateTask = nil
                    self.refresh()
                    return
                }
                let updated = await current.handle.update(count, current.expiry)
                guard self.session?.id == current.id else { return }
                self.updateTask = nil
                guard updated else { self.stop(); self.failed = true; return }
                self.session?.count = count
                self.refresh()
            }
        default: stop()
        }
    }

    func stop() {
        guard let current = session else { return }
        session = nil
        expiryTask?.cancel(); watchTask?.cancel(); updateTask?.cancel()
        expiryTask = nil; watchTask = nil; updateTask = nil
        Task { await current.handle.end() }
    }
}

struct ShoppingCountControl: View {
    @ObservedObject var activity: ShoppingCountActivity
    let shop: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Section {
            if activity.showing {
                Button(SurfaceCopy.text("Stop showing")) { activity.stop() }
                    .frame(minHeight: 44).accessibilityIdentifier("shoppingCount.stop")
            } else if activity.enabled {
                Text(SurfaceCopy.text("Anyone who sees your Lock Screen can see how many items are left across the whole list for up to one hour. No names or amounts appear."))
                    .fixedSize(horizontal: false, vertical: true)
                if access.isProtected {
                    Text(SurfaceCopy.text("This workspace locks when you leave the app. Locking stops the count."))
                }
                Button(SurfaceCopy.text("Show remaining count")) {
                    guard scene == .active, authorize() else { return }
                    activity.start(shop: shop)
                }.frame(minHeight: 44).accessibilityIdentifier("shoppingCount.start")
            } else {
                Text(SurfaceCopy.text("Live Activities are unavailable. You can still shop here."))
            }
            if activity.failed {
                Text(SurfaceCopy.text("Couldn’t show a current count. Check the list and try again."))
                    .foregroundStyle(Theme.error)
            }
        } header: {
            Text(SurfaceCopy.text("Lock Screen"))
        } footer: {
            if activity.enabled || activity.showing {
                Text(SurfaceCopy.text("Updates when you shop in the app. iOS may briefly keep an older count. Stopping the count leaves the trip open."))
            }
        }
    }
}
