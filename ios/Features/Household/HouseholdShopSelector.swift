import SwiftUI
import HouseholdClient

func shopPhaseSymbol(_ phase: String) -> String {
    switch phase {
    case "draft": "square.and.pencil"
    case "frozen": "lock"
    case "placed": "shippingbox"
    case "closed": "checkmark.seal"
    default: "questionmark.circle"
    }
}

struct HouseholdShopSelector: View {
    @ObservedObject var household: HouseholdModel
    @Environment(\.dismiss) private var dismiss
    @State private var owned = false
    @State private var shops: [HouseholdShopChoice] = []
    @State private var cursor: UUID?
    @State private var busy = false
    @State private var selectionFailed = false
    @State private var failed = false
    @State private var loadID = UUID()
    @State private var loadedQuery: ShopQuery?
    private struct ShopQuery: Equatable {
        let scope: HouseholdBootstrap?
        let owned: Bool
    }
    private var query: ShopQuery { .init(scope: household.locked ? nil : household.projection, owned: owned) }

    init(household: HouseholdModel, includingClosed: Bool = false) {
        self.household = household
        _owned = State(initialValue: includingClosed)
    }
    var body: some View {
        WorkingForm {
            if household.canChooseSharedShop, let scope = household.projection {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HouseholdScopeHeading(scope: scope).privacySensitive()
                        Text(ht("Choosing a pickup changes the selected shop throughout the app. Go back to keep your current selection."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("household.shopChoiceScope")
                    }
                    .dinnerPaper(DinnerTint.sage)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    Picker(ht("Show shops"), selection: $owned) {
                        Text(ht("Active shops")).tag(false)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ht("Shops assigned to me"))
                            Text(ht("Includes closed pickups")).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .tag(true)
                    }
                    .labelsHidden().pickerStyle(.inline)
                } header: {
                    HistoryHeading(ht("Show shops"), symbol: "line.3.horizontal.decrease.circle")
                }
                Section {
                    ForEach(loadedQuery == query ? shops : []) { shop in
                        shopChoice(shop, selected: scope.shopId.flatMap(UUID.init(uuidString:)) == shop.id)
                    }
                    if failed {
                        Button { Task { await load(more: false) } } label: {
                            ShopActionLabel(ht("Retry loading shops"), systemImage: "arrow.clockwise")
                        }
                    } else if !busy, loadedQuery == query, shops.isEmpty, cursor == nil {
                        HistoryPanel(ht("No shops in this view."),
                                     detail: ht(owned ? "Try active shops to find other pickups you can open."
                                                      : "Switch to your assigned shops to see closed pickups."))
                    }
                    if loadedQuery == query, cursor != nil {
                        Button { Task { await load(more: true) } } label: {
                            ShopActionLabel(ht("Load more shops"), systemImage: "arrow.down")
                        }
                    }
                    if busy { ProgressView(ht("Checking service…")) }
                }
                Section {
                    Button { Task { await choose(nil) } } label: {
                        ShopActionLabel(ht("Use household overview"), systemImage: "house")
                    }
                    .accessibilityValue(ht("Clears the shared shop selection throughout the app."))
                } footer: {
                    Text(ht("Clears the shared shop selection throughout the app."))
                }
            } else if household.busy {
                ProgressView(ht("Checking service…"))
            } else if !household.locked, let scope = household.projection, scope.enrolled, scope.grantId == nil {
                Section {
                    HouseholdScopeHeading(scope: scope)
                    Text(ht("Your current access doesn’t allow you to change the shared pickup."))
                        .fixedSize(horizontal: false, vertical: true)
                    Button(ht("Back")) { dismiss() }.frame(minHeight: 44)
                }
            } else {
                ContentUnavailableView(ht("Shared shop unavailable"), systemImage: "cart",
                    description: Text(ht("Return to Household to check your access and choose a shop.")))
                Button(ht("Back")) { dismiss() }
            }
        }.navigationTitle(ht("Choose shared shop"))
        .disabled(busy || household.busy)
        .alert(ht("Shared shop unavailable"), isPresented: $selectionFailed) {
            Button(ht("Back")) { dismiss() }
        } message: {
            Text(ht("Return to Household to check your access and choose a shop."))
        }
        .task(id: query) { await load(more: false) }
        .onDisappear { loadID = UUID() }
    }
    private func shopChoice(_ shop: HouseholdShopChoice, selected: Bool) -> some View {
        Button {
            Task {
                guard loadedQuery == query else { return }
                await choose(shop.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Label(phaseName(shop.phase), systemImage: shopPhaseSymbol(shop.phase))
                    .font(Theme.editorialFont(.headline)).foregroundStyle(Theme.ink)
                if let date = serviceDate(shop.createdAt) {
                    Text(String(format: ht("Created %@"), date.formatted(date: .abbreviated, time: .shortened)))
                        .monospacedDigit()
                }
                ShopValuePair {
                    Text(shop.role == "shopper" ? ht("Assigned shopper") : ht("Contributor"))
                    Text(verbatim: reference(for: shop.id)).font(.caption.monospaced())
                }
                if selected { BrandScopeLabel(ht("Selected pickup"), systemImage: "checkmark", showsSelection: true) }
            }
            .font(.subheadline).foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .privacySensitive()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("household.shopChoice." + shop.id.uuidString.lowercased())
    }

    @MainActor private func choose(_ id: UUID?) async {
        if await household.selectShop(id) { dismiss() }
        else { selectionFailed = household.projection != nil && !household.locked }
    }
    private func reference(for id: UUID) -> String {
        let full = id.uuidString.lowercased()
        let prefix = String(full.prefix(8))
        return shops.contains { $0.id != id && $0.id.uuidString.lowercased().hasPrefix(prefix) } ? full : prefix
    }
    private func phaseName(_ phase: String) -> String {
        switch phase { case "draft": return ht("Draft shared shop"); case "frozen": return ht("Frozen shared shop")
        case "placed": return ht("Order reported placed"); default: return ht("Closed shop") }
    }
    @MainActor private func load(more: Bool) async {
        guard household.canChooseSharedShop, let service = household.service else {
            loadID = UUID()
            busy = false
            loadedQuery = nil
            shops = []
            cursor = nil
            return
        }
        let id = UUID()
        let requested = query
        loadID = id
        if !more { shops = []; cursor = nil; loadedQuery = nil }
        busy = true; failed = false
        defer { if loadID == id { busy = false } }
        do {
            let page = try await service.selectableShops(closedAndOwned: owned, cursor: cursor)
            guard loadID == id, !Task.isCancelled, query == requested else { return }
            loadedQuery = requested
            let prior = Set(shops.map(\.id))
            shops.append(contentsOf: page.shops.filter { !prior.contains($0.id) }); cursor = page.nextCursor
        } catch { if loadID == id { shops = []; cursor = nil; failed = true } }
    }
}

struct SharedShopAssignmentView: View {
    @ObservedObject var household: HouseholdModel
    @ObservedObject var model: HouseholdShopModel
    var allowsTransfer = true
    @Environment(\.dismiss) private var dismiss
    @State private var assignment: ShopperAssignment?
    @State private var failed = false
    private var shopID: UUID? {
        guard !household.locked, model.authorized, model.scope.grantId == nil, model.scope.capabilities.contains("household_admin"),
              model.scope == household.projection else { return nil }
        return model.scope.shopId.flatMap(UUID.init(uuidString:))
    }
    var body: some View {
        WorkingForm {
            if let assignment, shopID == assignment.shopId {
                Section { HouseholdScopeHeading(scope: model.scope) }
                if let current = assignment.adults.first(where: { $0.id == assignment.shopperId }) {
                    LabeledContent(ht("Current shopper"), value: current.label)
                        .font(.headline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("household.currentShopper")
                }
                if allowsTransfer, assignment.phase != "closed" {
                    Section(ht("Choose the next shopper")) {
                        ForEach(assignment.adults.filter { $0.id != assignment.shopperId }) { adult in
                            Button(adult.label) { model.reviewTransfer(assignment, to: adult.id); if model.review?.transfer != nil { dismiss() } }
                        }
                        if assignment.adults.count < 2 { Text(ht("Invite another adult to the household before transferring this shop.")) }
                    }
                }
            }
            if failed { Text(ht("The shopper assignment could not be loaded.")) }
            Button(ht("Refresh shopper assignment")) { Task { await load() } }
        }.task(id: shopID) { await load() }.navigationTitle(allowsTransfer ? ht("Change assigned shopper") : ht("Current shopper"))
    }
    @MainActor private func load() async {
        assignment = nil; failed = false
        guard let shopID, let service = household.service else { return }
        do {
            let value = try await service.shopperAssignment(shopID: shopID)
            guard self.shopID == shopID, !Task.isCancelled else { return }
            assignment = value
        } catch { if self.shopID == shopID { failed = true } }
    }
}
