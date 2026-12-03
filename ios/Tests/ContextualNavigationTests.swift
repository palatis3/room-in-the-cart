import XCTest
import CoreDomain
@testable import RoomInTheCart

final class ContextualNavigationTests: XCTestCase {
    @MainActor func testPantryIdeasCannotReuseSameStockReadAfterPrivateScopeChanges() {
        let inventory = UUID(), ledger = UUID(), generation = UUID(), actor = UUID()
        func scope(actorID: UUID, ledgerID: UUID, accessGeneration: UUID) -> TonightEntry.Scope {
            .init(adult: .init(actorID: actorID, subject: nil, householdID: nil, memberID: nil, role: nil),
                  inventory: inventory, ledger: ledgerID, generation: accessGeneration)
        }
        let original = scope(actorID: actor, ledgerID: ledger, accessGeneration: generation)
        let stock = LedgerCanonicalPackStockEvidence.Basis(originID: inventory, inventoryRevision: 3, sourceHeads: [])
        let read = TonightEntry.DiscoveryRead(scope: original, basis: stock)
        XCTAssertTrue(read.isCurrent(scope: original, basis: stock))
        XCTAssertFalse(read.isCurrent(scope: scope(actorID: UUID(), ledgerID: ledger, accessGeneration: generation), basis: stock))
        XCTAssertFalse(read.isCurrent(scope: scope(actorID: actor, ledgerID: UUID(), accessGeneration: generation), basis: stock))
        XCTAssertFalse(read.isCurrent(scope: scope(actorID: actor, ledgerID: ledger, accessGeneration: UUID()), basis: stock))
        XCTAssertFalse(read.isCurrent(scope: nil, basis: stock))
        XCTAssertFalse(read.isCurrent(scope: original, basis: nil))
    }

    @MainActor func testPantryDiscoveryCoalescesStockChangesDuringSuspendedRead() async {
        let inventory = UUID()
        let scope = TonightEntry.Scope(adult: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil),
                                       inventory: inventory, ledger: UUID(), generation: UUID())
        func stock(_ revision: Int64) -> LedgerCanonicalPackStockEvidence.Basis {
            .init(originID: inventory, inventoryRevision: revision, sourceHeads: [])
        }
        var latest = stock(1)
        var reads: [Int64] = []
        let result = await TonightEntry.DiscoveryRead.readLatest(scope: scope, authorize: { true }, currentBasis: { latest }) {
            let captured = latest
            reads.append(captured.inventoryRevision)
            await Task.yield()
            if reads.count == 1 {
                latest = stock(2)
                latest = stock(3)
            }
            return captured
        }
        XCTAssertEqual(reads, [1, 3])
        XCTAssertEqual(result?.basis, stock(3))
    }

    private func scope(subject: String = "adult", household: String = "home", member: String = "member",
                       shop: String? = "shop", role: String = "shopper", capabilities: Set<String> = ["shopper_inbox", "request_preview", "shopper_commands"]) -> ContextualHouseholdScope {
        .init(subject: subject, householdID: household, memberID: member, shopID: shop, role: role, capabilities: capabilities)
    }
    func testInboxRequiresAssignedShopperAndAllPreviewCapabilities() {
        let current = scope()
        XCTAssertTrue(current.allows(.inbox, current: current))
        XCTAssertFalse(scope(shop: nil).permits(.inbox))
        XCTAssertFalse(scope(role: "organizer", capabilities: ["household_admin"]).permits(.inbox))
        XCTAssertFalse(scope(role: "contributor").permits(.inbox))
        XCTAssertFalse(scope(role: "editor").permits(.inbox))
        XCTAssertFalse(scope(capabilities: ["shopper_inbox", "shopper_commands"]).permits(.inbox))
    }
    func testOpenDestinationCannotFollowAnotherAccountHouseholdMemberShopOrRole() {
        let original = scope()
        for current in [scope(subject: "other"), scope(household: "other"), scope(member: "other"),
                        scope(shop: "other"), scope(role: "organizer"), scope(capabilities: [])] {
            XCTAssertFalse(original.allows(.inbox, current: current))
            XCTAssertFalse(original.allows(.composer, current: current))
        }
        XCTAssertFalse(original.allows(.composer, current: nil))
        XCTAssertTrue(original.allows(.composer, current: original))
    }
    func testManagingViewsDoesNotGrantAComposerOrHouseholdAuthorityToHelpers() {
        let organizer = scope(shop: nil, role: "organizer", capabilities: ["household_admin"])
        XCTAssertTrue(organizer.permits(.managedViews))
        XCTAssertFalse(organizer.permits(.composer))
        XCTAssertFalse(scope(role: "helper", capabilities: ["household_admin"]).permits(.managedViews))
        XCTAssertFalse(scope(role: "child", capabilities: ["household_admin"]).permits(.managedViews))
        XCTAssertFalse(scope(subject: "").permits(.composer))
    }
}
