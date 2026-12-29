import CoreDomain
import SwiftUI

func pantryTodayText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryToday")
}

/// Count the same actionable lines as Shop, independently of its current search.
/// A pending dinner purchase is a separate decision, never an instruction to buy.
struct PantryTodayGroceries: Equatable {
    let shopID: UUID
    let revision: UUID
    let outstanding: Int
    let pending: Int

    init?(shop: ShoppingLedger, layout: LedgerListLayout, covered: Set<UUID>, pending: Set<UUID>) {
        let outstanding = layout.outstandingCount(in: shop, excluding: covered.union(pending))
        let total = layout.outstandingCount(in: shop, excluding: covered)
        guard total > 0 else { return nil }
        shopID = shop.id
        revision = shop.revisionID
        self.outstanding = outstanding
        self.pending = total - outstanding
    }
}

struct PantryTodayShopLink: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    let owner: CapturePrivateIdentity
    let origin: UUID
    let shelfRevision: Int64
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @Environment(\.pantryDigestAccess) private var digest
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Target: Equatable {
        let workspace: UUID
        let accessGeneration: UUID
        let pantryGeneration: UUID
        let list: PantryTodayGroceries
    }

    private var current: Target? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              !household.guardianChildOnly, household.projection?.grantId == nil,
              CapturePrivateIdentity.current(access: access, household: household) == owner,
              let digest, digest.authorized(), digest.scope == PantryDigestScope(origin: origin, identity: owner),
              pickup.sourceWorkspaceID == origin, pickup.pantryReadIsCurrent, pickup.pantryRouteAvailable,
              pickup.pantrySnapshot?.state.revision == shelfRevision,
              ledger.ready, !ledger.saving, !ledger.hasPendingSave, !ledger.hasPendingLedgerDeletion,
              !ledger.hasPendingPantryProjection, !ledger.isRecoveredCopy, let workspace = ledger.sourceWorkspaceID,
              let shop = ledger.shop, pickup.canEditPrivateShoppingList(shop.id) else { return nil }
        let status = ShoppingDinnerPantry.status(in: shop, ledger: ledger, pickup: pickup, identity: owner)
        guard let list = PantryTodayGroceries(shop: shop, layout: ledger.workspace.listLayout,
                                              covered: status.covered, pending: status.pendingIDs) else { return nil }
        return Target(workspace: workspace, accessGeneration: access.generation,
                      pantryGeneration: pickup.privatePantryGeneration, list: list)
    }

    var body: some View {
        if let target = current {
            Button {
                guard target == current else { return }
                navigation.setPath([.shoppingList(actorID: owner.actorID, workspaceID: target.workspace,
                                                  shopID: target.list.shopID)], for: .shop)
                navigation.select(.shop)
            } label: {
                let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                   : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    if !typeSize.isAccessibilitySize { Image(systemName: "cart").accessibilityHidden(true) }
                    Text(ledgerText("Shopping list")).font(.headline)
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    groceryBuyingCount(target.list.outstanding, pending: target.list.pending)
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                .foregroundStyle(Theme.action).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pantry.today.shop")
            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
            .privacySensitive()
        }
    }
}
