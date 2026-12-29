import DeviceSurfaces
import XCTest
@testable import RoomInTheCart

@MainActor final class ShoppingCountActivityTests: XCTestCase {
    private let scope = ShoppingCountScope(
        identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil),
        workspace: UUID(), inventory: UUID(), shop: UUID())

    @MainActor private final class System {
        var enabled = true
        var active = true
        var failRequest = false
        var failUpdate = false
        var now = Date(timeIntervalSince1970: 1_790_000_000)
        var source = ShoppingCountSource.unavailable
        var launches = 0
        var starts: [Int] = []
        var counts: [Int] = []
        var deadlines: [Date] = []
        var ends = 0

        func controller() -> ShoppingCountActivity {
            let driver = ShoppingCountDriver(enabled: { self.enabled }, clearOrphans: { self.launches += 1 },
                request: { count, deadline in
                    if self.failRequest { throw SurfaceError.unavailable }
                    self.starts.append(count)
                    self.deadlines.append(deadline)
                    return .init(active: { self.active }, update: { next, date in
                        self.counts.append(next)
                        self.deadlines.append(date)
                        return !self.failUpdate
                    }, end: {
                        self.ends += 1
                    }, watch: {
                        try? await Task.sleep(for: .seconds(7200))
                    })
                })
            let result = ShoppingCountActivity(driver: driver, now: { self.now })
            result.source = { self.source }
            return result
        }

        func wait(until condition: () -> Bool) async {
            for _ in 0..<100 where !condition() { await Task.yield() }
            XCTAssertTrue(condition())
        }
    }

    func testPayloadAndPublicHandoffHaveNoPrivateFields() throws {
        let attributes = try JSONEncoder().encode(ShoppingCountAttributes())
        let content = try JSONEncoder().encode(ShoppingCountAttributes.ContentState(remaining: 5))
        XCTAssertEqual(String(decoding: attributes, as: UTF8.self), "{}")
        XCTAssertEqual(String(decoding: content, as: UTF8.self), #"{"remaining":5}"#)
        let codec = try SurfaceURLCodec(scheme: "roominthecart-fixture")
        XCTAssertEqual(codec.inStoreURL.absoluteString, "roominthecart-fixture://surface/in-store")
        XCTAssertThrowsError(try codec.parse(codec.inStoreURL))
    }

    func testLaunchOnlyClearsOrphansAndDisabledOrUncommittedSourceDoesNotStart() async {
        let system = System()
        let activity = system.controller()
        system.source = .current(scope, remaining: 4)
        activity.reconcileLaunch()
        activity.refresh()
        XCTAssertEqual(system.launches, 1)
        system.enabled = false
        activity.start(shop: scope.shop)
        system.enabled = true
        activity.start(shop: UUID())
        system.source = .saving(scope)
        activity.start(shop: scope.shop)
        system.source = .current(scope, remaining: 0)
        activity.start(shop: scope.shop)
        system.source = .unavailable
        activity.start(shop: scope.shop)
        system.failRequest = true
        system.source = .current(scope, remaining: 4)
        activity.start(shop: scope.shop)
        XCTAssertTrue(activity.failed)
        XCTAssertFalse(activity.showing)
        XCTAssertTrue(system.starts.isEmpty)
    }

    func testCommittedChangesKeepOriginalDeadlineAndCompletionDoesNotRestart() async {
        let system = System()
        let activity = system.controller()
        let expiry = system.now.addingTimeInterval(3600)
        system.source = .current(scope, remaining: 4)
        activity.start(shop: scope.shop)
        activity.start(shop: scope.shop)
        system.now.addTimeInterval(100)
        system.source = .saving(scope)
        activity.refresh()
        XCTAssertTrue(activity.showing)
        XCTAssertTrue(system.counts.isEmpty)
        system.source = .current(scope, remaining: 3)
        activity.refresh()
        await system.wait { system.counts == [3] }
        XCTAssertEqual(system.deadlines, [expiry, expiry])
        system.source = .current(scope, remaining: 0)
        activity.refresh()
        await system.wait { system.ends == 1 }
        system.source = .current(scope, remaining: 5)
        activity.refresh()
        XCTAssertFalse(activity.showing)
        XCTAssertEqual(system.starts, [4])
    }

    func testRevocationListChangeOwnerChangeAndAccessLossEndEvenDuringSave() async {
        let other = ShoppingCountScope(identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil),
            workspace: scope.workspace, inventory: scope.inventory, shop: scope.shop)
        for value in [ShoppingCountSource.unavailable, .saving(other),
                      .current(.init(identity: scope.identity, workspace: UUID(), inventory: scope.inventory, shop: scope.shop), remaining: 4),
                      .current(.init(identity: scope.identity, workspace: scope.workspace, inventory: UUID(), shop: scope.shop), remaining: 4),
                      .current(.init(identity: scope.identity, workspace: scope.workspace, inventory: scope.inventory, shop: UUID()), remaining: 4)] {
            let system = System()
            let activity = system.controller()
            system.source = .current(scope, remaining: 4)
            activity.start(shop: scope.shop)
            system.source = value
            activity.refresh()
            XCTAssertFalse(activity.showing)
            await system.wait { system.ends == 1 }
        }
    }

    func testStopSystemDismissalRevokedSupportExpiryAndUpdateFailure() async {
        for reason in 0...5 {
            let system = System()
            let activity = system.controller()
            system.source = .current(scope, remaining: 4)
            activity.start(shop: scope.shop)
            switch reason {
            case 0: activity.stop()
            case 1: system.active = false
            case 2: system.enabled = false
            case 3: system.now.addTimeInterval(3600)
            case 4: system.now.addTimeInterval(-1)
            default:
                system.failUpdate = true
                system.source = .current(scope, remaining: 3)
            }
            activity.refresh()
            await system.wait { system.ends == 1 }
            XCTAssertFalse(activity.showing)
            XCTAssertEqual(activity.failed, reason == 5)
        }
    }
}
