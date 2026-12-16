import SwiftUI
import CoreDomain
import RecordArchive

/// A pending shared link keeps its own review in Records. A saved copy must
/// still have the exact same source and copy identity when its groceries are added.
struct ImportedRecipeShoppingLink: View {
    let recipe: ImportedRecipe
    @ObservedObject var ledger: LedgerModel
    var copyID: String?
    var pending: (@MainActor () -> Bool)?
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @State private var source: TonightMealModel.Source?
    @State private var loading = false
    @State private var failed = false

    private var actor: CapturePrivateIdentity? {
        guard scene == .active, child?.presented != true, !household.guardianChildOnly,
              UIApplication.shared.isProtectedDataAvailable, household.projection?.grantId == nil,
              pending?() != false else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }

    var body: some View {
        Button { Task { await open() } } label: {
            WorkingRouteLabel(recipeShopText("Check the cost and shop"), systemImage: "basket")
        }
        .disabled(loading || actor == nil || !ledger.ready || ledger.hasPendingSave || ledger.saving)
        .accessibilityIdentifier("recipeShopping.import")
        .sheet(item: $source) { source in
            NavigationStack {
                TonightRecipeReview(ledger: ledger, source: source, currentIdentity: { actor },
                                    pendingImport: pending, opensShopping: true)
            }
        }
        if failed {
            Text(tonightText("The saved source or private workspace changed. Open the review again.")).foregroundStyle(Theme.warning)
        }
    }

    private func open() async {
        guard let original = actor, !loading else { return }
        loading = true
        failed = false
        defer { loading = false }
        if let copyID {
            let recipes = try? await TonightRecipeLibrary.read(authorize: { actor == original })
            guard actor == original,
                  let entry = recipes?.first(where: { $0.recipe == recipe && $0.id.hasSuffix(":" + copyID) }) else {
                failed = true
                return
            }
            source = entry
        } else if pending?() == true {
            source = .init(id: recipe.id, recipe: recipe)
        }
    }
}
