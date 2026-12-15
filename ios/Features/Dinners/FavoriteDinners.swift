import SwiftUI
import CoreDomain

func favoriteText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "FavoriteDinners") }

/// Shop → Reuse opens the same review as the recipe library. Pin the original
/// session so switching the active list or account cannot retarget an open action.
struct ShopFavoriteDinners: View {
    @ObservedObject var ledger: LedgerModel
    let shopID: UUID
    @ObservedObject var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.guardianChildCoordinator) private var child
    @State private var opening: ListCheckoutSource?

    private var current: ListCheckoutSource? {
        ListCheckoutSource.current(ledger: ledger, access: access, household: household,
                                   childPresented: child?.presented == true)
    }

    var body: some View {
        JournalList {
            if let opening, current == opening, opening.shopID == shopID, let list = ledger.shop,
               pickup.canEditPrivateShoppingList(shopID), !ledger.workspace.dinnerFavorites.isEmpty {
                DinnerBanner(favoriteText("Check missing ingredients"), detail: recipeShopText("Shopping list · %@", list.title), pose: .basket)
                    .listRowInsets(EdgeInsets())
                FavoriteDinnerShoppingLinks(ledger: ledger, identity: opening.owner, shopID: shopID, showsHeading: false)
            } else {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
            }
        }
        .onAppear { if opening == nil { opening = current } }
        .navigationTitle(favoriteText("Favorite dinners"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

/// Direct entry from the library opened by the next-shop flow. Keep the original
/// list, private actor and exact recipe bound throughout the grocery review.
struct FavoriteDinnerShoppingLinks: View {
    @ObservedObject var ledger: LedgerModel
    let identity: CapturePrivateIdentity
    let shopID: UUID
    var showsHeading = true

    var body: some View {
        if !ledger.workspace.dinnerFavorites.isEmpty {
            Section {
                ForEach(ledger.workspace.dinnerFavorites) { dinner in
                    NavigationLink {
                        FavoriteDinnerShopping(ledger: ledger, dinner: dinner, identity: identity, shopID: shopID)
                    } label: {
                        WorkingRouteLabel(dinner.template.title, detail: showsHeading ? favoriteText("Check missing ingredients") : nil,
                                          systemImage: "basket")
                    }
                    .accessibilityIdentifier("dinner.favorite.shop." + dinner.id)
                    .listRowBackground(DinnerTint.sage)
                }
            } header: {
                if showsHeading { DinnerSectionTitle(favoriteText("Favorite dinners"), symbol: "heart.fill") }
            }
        }
    }
}

private struct FavoriteDinnerShopping: View {
    @ObservedObject var ledger: LedgerModel
    let dinner: DinnerFavorite
    let identity: CapturePrivateIdentity
    let shopID: UUID
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child

    var body: some View {
        WorkingForm {
            if child?.presented != true, household.projection?.grantId == nil,
               CapturePrivateIdentity.current(access: access, household: household) == identity,
               ledger.shop?.id == shopID, ledger.workspace.dinnerFavorites.contains(dinner) {
                RecipeShoppingReview(recipe: dinner.template, ledger: ledger, saved: true, requiredShopID: shopID,
                    authorize: { ledger.shop?.id == shopID && ledger.workspace.dinnerFavorites.contains(dinner) })
            } else {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
            }
        }
        .navigationTitle(favoriteText("Missing ingredients"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

/// Shared by accepted versions, private recipes and scenario results.
struct MakeDinnerFavorite: View {
    @ObservedObject var model: DinnerFeatureModel
    let dinner: DinnerFavorite
    @State private var replacing = false

    var body: some View {
        Button {
            if model.workspace.hasRoomForFavorite {
                Task { _ = await model.selectFavorite(dinner) }
            } else {
                replacing = true
            }
        } label: {
            Label(favoriteText("Add to favorites"), systemImage: "heart")
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("dinner.favorite.add." + dinner.id)
        .disabled(!model.editable)
        .confirmationDialog(favoriteText("Choose a favorite to replace. The previous recipe stays in your library."),
                            isPresented: $replacing, titleVisibility: .visible) {
            ForEach(model.workspace.dinnerFavorites) { old in
                Button(old.template.title) { Task { _ = await model.selectFavorite(dinner, replacing: old) } }
            }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }
}
