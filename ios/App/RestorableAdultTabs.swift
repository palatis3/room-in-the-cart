import SwiftUI
import LocalStore

/// Each native tab keeps its own explicit path. View-based links and contextual
/// sheets may add transient UI, but only these reviewed source locators persist.
struct RestorableAdultTabs: View {
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @State private var checkout: ListCheckoutSession?
    var body: some View {
        TabView(selection: Binding(get: { navigation.selection }, set: navigation.select)) {
            NavigationStack(path: path(.pantry)) {
                AdultPantryTab().settingsButton()
                    .navigationDestination(for: RestorableDestination.self) { RestoredDestinationView(destination: $0) }
            }.tabItem { Label(quickGroceryText("Pantry"), systemImage: "cabinet") }.tag(AdultTab.pantry)
            NavigationStack(path: path(.shop)) {
                ShopView().navigationDestination(for: RestorableDestination.self) { route in
                    RestoredDestinationView(destination: route, openCheckout: { source in
                        guard navigation.selection == .shop, navigation.shopPath.last == source.route,
                              route == source.route, checkout == nil else { return }
                        checkout = ListCheckoutSession(source)
                    })
                }
            }
            // Keep the checkout stack alive when an explicit next-shop commit
            // replaces the list underneath it. Only the list is restorable.
            .sheet(item: $checkout) { session in
                ListCheckoutDestination(session: session, presented: $checkout)
            }
            .tabItem { Label(tr("Shop"), systemImage: "cart") }.tag(AdultTab.shop)
            NavigationStack(path: path(.dinners)) {
                DinnerPlanningEntry().settingsButton()
                    .navigationDestination(for: RestorableDestination.self) { RestoredDestinationView(destination: $0) }
            }.tabItem { Label(tr("Dinners"), systemImage: "fork.knife") }.tag(AdultTab.dinners)
            NavigationStack(path: path(.records)) {
                RecordsView().navigationDestination(for: RestorableDestination.self) { RestoredDestinationView(destination: $0) }
            }.tabItem { Label(tr("History"), systemImage: "clock.arrow.circlepath") }.tag(AdultTab.records)
        }
    }
    private func path(_ tab: AdultTab) -> Binding<[RestorableDestination]> {
        Binding(get: { navigation.path(for: tab) }, set: { navigation.setPath($0, for: tab) })
    }
}

extension ListCheckoutSource {
    var route: RestorableDestination {
        .shoppingList(actorID: owner.actorID, workspaceID: workspace, shopID: shopID)
    }
}

/// The live selection may advance only on a bridge's committed list change.
/// An unrelated change in the same workspace still invalidates the sheet.
@MainActor final class ListCheckoutSession: ObservableObject, Identifiable {
    let originatingShopID: UUID
    @Published private(set) var source: ListCheckoutSource

    init(_ source: ListCheckoutSource) {
        self.source = source
        originatingShopID = source.shopID
    }

    func follow(_ id: UUID, from previous: ListCheckoutSource, current: ListCheckoutSource?,
                navigation: NavigationRestorationModel) {
        guard previous == source, let current, current.shopID == id,
              current.workspace == source.workspace, current.owner == source.owner,
              current.generation == source.generation, navigation.selection == .shop,
              navigation.shopPath.last == source.route else { return }
        navigation.replaceShoppingList(source.route, with: id)
        if navigation.shopPath.last == current.route { source = current }
    }
}

private struct ListCheckoutDestination: View {
    @ObservedObject var session: ListCheckoutSession
    @Binding var presented: ListCheckoutSession?
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.dismiss) private var dismiss

    private var matchesCurrentList: Bool {
        navigation.selection == .shop && navigation.shopPath.last == session.source.route &&
            ListCheckoutSource.current(ledger: ledger, access: access, household: household,
                                       childPresented: child?.presented == true) == session.source
    }

    private var followSelection: (UUID) -> Void {
        { [weak session, weak navigation, weak ledger, weak access, weak household, weak child,
           previous = session.source, presentation = $presented] id in
            guard let session, presentation.wrappedValue === session,
                  let navigation, let ledger, let access, let household else { return }
            let current = ListCheckoutSource.current(ledger: ledger, access: access, household: household,
                                                     childPresented: child?.presented == true)
            session.follow(id, from: previous, current: current, navigation: navigation)
        }
    }

    var body: some View {
        Group {
            // Dismissal clears the presentation binding before the sheet has left
            // the screen. Keep its last valid route visible but inert during that transition.
            if matchesCurrentList && (presented == nil || presented === session) {
                NavigationStack {
                    LedgerCheckoutEntry(ledger: ledger, pickup: pickup, originatingShopID: session.originatingShopID)
                        .navigationDestination(for: RestorableDestination.self) { RestoredDestinationView(destination: $0) }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ledgerText("Close")) { dismiss() }
                                    .accessibilityIdentifier("ledger.closeCheckout")
                                    .disabled(ledger.saving || pickup.saving)
                            }
                        }
                }
                .environment(\.checkoutListSelection, followSelection)
                .allowsHitTesting(presented === session)
                .accessibilityHidden(presented !== session)
            } else {
                VStack {
                    ContentUnavailableView(tr("Shopping list unavailable"), systemImage: "cart",
                                           description: Text(tr("Return to Shop and choose a list on this iPhone.")))
                    Button(ledgerText("Close")) { dismiss() }.frame(minHeight: 44)
                }
            }
        }
        .onChange(of: matchesCurrentList) { _, allowed in if !allowed, presented === session { dismiss() } }
        .interactiveDismissDisabled(ledger.saving || pickup.saving)
        .privacySensitive()
    }
}

struct RestoredDestinationView: View {
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    let destination: RestorableDestination
    var openCheckout: ((ListCheckoutSource) -> Void)? = nil
    var body: some View {
        Group {
            if access.unlocked, !household.usesScopedHouseholdRoot {
                switch destination {
                case .shoppingList(let actor, let workspace, let shop):
                    if actor == access.localActorID, ledger.ready, !ledger.hasPendingLedgerDeletion,
                       ledger.sourceWorkspaceID == workspace, ledger.shop?.id == shop {
                        LedgerHomeView(model: ledger, offersHouseholdSettings: true, openCheckout: openCheckout, onShopSelected: { [weak navigation] id in
                            navigation?.replaceShoppingList(destination, with: id)
                        })
                        .navigationTitle(ledgerText("Shopping list"))
                        .navigationBarTitleDisplayMode(.inline)
                    } else { unavailable }
                case .savedComparisons(let actor, let workspace):
                    if actor == access.localActorID, app.ready, app.hasLoadedRecords, app.error == nil,
                       app.store?.workspaceID == workspace {
                        SavedComparisonsFinder(model: app)
                    } else { unavailable }
                case .comparison(let actor, let workspace, let id):
                    if actor == access.localActorID, app.ready, app.hasLoadedRecords, app.error == nil, app.store?.workspaceID == workspace,
                       let record = app.records.first(where: { $0.id == id }), let draft = try? app.decode(record) {
                        ComparisonView(draft: draft, saved: record)
                    } else { unavailable }
                case .household(let destination, let identity):
                    if let scope = contextualScope(household), identity.matches(scope), scope.permits(destination) {
                        ContextualHouseholdEntry(destination: destination, scope: scope)
                    } else { unavailable }
                }
            } else { unavailable }
        }
    }
    @ViewBuilder private var unavailable: some View {
        switch destination {
        case .shoppingList:
            ContentUnavailableView(tr("Shopping list unavailable"), systemImage: "cart",
                description: Text(tr("Return to Shop and choose a list on this iPhone.")))
        case .comparison, .savedComparisons:
            ContentUnavailableView(tr("Comparison unavailable"), systemImage: "scalemass",
                description: Text(tr("Return to History to see the comparisons available on this iPhone.")))
        case .household:
            ContentUnavailableView(ht("Household access changed"), systemImage: "lock",
                description: Text(ht("Return to the previous screen and choose the current household or shop again.")))
        }
    }
}

struct RestorableShoppingListLink<Label: View>: View {
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    private let label: Label
    init(@ViewBuilder label: () -> Label) { self.label = label() }
    var body: some View {
        link.accessibilityIdentifier("openPickupList")
    }

    @ViewBuilder private var link: some View {
        if let workspace = ledger.sourceWorkspaceID {
            let actor = access.localActorID
            let route = RestorableDestination.shoppingList(actorID: actor,
                workspaceID: workspace, shopID: ledger.shop?.id)
            NavigationLink(value: route) { label }
                .disabled(!ledger.ready || ledger.hasPendingLedgerDeletion)
        } else { label }
    }
}
struct RestorableSavedComparisonLink<Label: View>: View {
    @EnvironmentObject private var app: AppModel
    @EnvironmentObject private var access: WorkspaceAccess
    let record: SavedComparison
    private let label: Label
    init(record: SavedComparison, @ViewBuilder label: () -> Label) { self.record = record; self.label = label() }
    var body: some View {
        if let workspace = app.store?.workspaceID, (try? app.decode(record)) != nil {
            NavigationLink(value: RestorableDestination.comparison(actorID: access.localActorID,
                workspaceID: workspace, recordID: record.id)) { label }
        } else {
            NavigationLink {
                ContentUnavailableView(tr("This comparison could not be opened"), systemImage: "doc.badge.ellipsis",
                    description: Text(tr("The saved record is still on this iPhone. A newer app version may be needed.")))
            } label: { label }
        }
    }
}
