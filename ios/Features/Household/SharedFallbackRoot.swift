import HouseholdClient
import SwiftUI

struct SharedFallbackRoot: View {
    @ObservedObject var shop: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let page: SharedRecoveryPage
    @Environment(\.scenePhase) private var scene
    @State private var model: SharedFallbackModel?
    let completed: (Bool) -> Void

    private var access: FamilyDecisionAccess? {
        guard scene == .active, showsReviewedRecovery(page, model: shop, household: household),
              shop.scope.capabilities.contains("accepted_fallbacks"), shop.scope.role == "shopper",
              shop.scope.grantId == nil, let value = household.decisionAccess, value.shopID == page.shopId else { return nil }
        return value
    }

    var body: some View {
        Group {
            if let model, let access, model.live {
                SharedFallbackMenu(model: model, shop: shop, household: household, page: page,
                                   completed: completed)
                    .id(access)
            } else if access != nil { ProgressView() }
            else { Text(sharedRecoveryText("Refresh the current meal record.")) }
        }
        .navigationTitle(fallbackText("Household fallback recipes"))
        .task(id: access) { [shop, household] in
            model?.invalidate()
            model = nil
            guard let selected = access, let service = household.service else { return }
            let record = page
            let next = SharedFallbackModel(shopID: record.shopId, service: service, store: household.fallbackPendingStore) { [weak shop, weak household] in
                guard let shop, let household, household.decisionAccess == selected,
                      shop.scope.capabilities.contains("accepted_fallbacks"), shop.scope.role == "shopper", shop.scope.grantId == nil else { return false }
                return showsReviewedRecovery(record, model: shop, household: household)
            }
            model = next
            await next.load()
        }
        .onChange(of: access) { _, value in if value == nil { model?.invalidate(); model = nil } }
    }
}

private struct SharedFallbackMenu: View {
    @ObservedObject var model: SharedFallbackModel
    @ObservedObject var shop: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let page: SharedRecoveryPage
    let completed: (Bool) -> Void

    var body: some View {
        JournalList {
            if let library = model.library, model.live {
                NavigationLink {
                    SharedFallbackLibraryView(model: model, household: household, recovery: page)
                } label: {
                    HistoryRouteLabel(fallbackText("Manage accepted recipes"),
                        detail: fallbackText("Read the saved instructions or withdraw a recipe."), symbol: "books.vertical")
                }.accessibilityIdentifier("fallback.library")
                if model.pending != nil {
                    Text(fallbackText("Open the library to check the saved change before comparing recipes."))
                } else if !model.busy && !model.canSuggest {
                    Text(fallbackText("Approving and comparing recipes needs an assigned Household seat. Close to enter a replacement yourself."))
                        .accessibilityIdentifier("fallback.manualAlternative")
                } else if model.canSuggest && library.candidates.isEmpty {
                    Text(fallbackText("Accept a recipe in the library before comparing dinners."))
                }
                if model.canSuggest, !library.candidates.isEmpty, model.pending == nil {
                    Section {
                        let targets = page.meals.filter { $0.needs.contains { $0.priority == "required" } }
                        if targets.isEmpty { Text(fallbackText("No scheduled meal has required ingredients to replace.")) }
                        ForEach(targets) { target in
                            NavigationLink {
                                if model.live, model.canSuggest, model.library == library {
                                    SharedFallbackOptionsView(model: model, shop: shop, household: household, page: page,
                                                              library: library, target: target, completed: completed)
                                } else {
                                    Text(sharedRecoveryText("Refresh the current meal record."))
                                }
                            } label: {
                                HistoryRouteLabel(target.title, detail: sharedMealScheduleText(target.day, locale: .current),
                                                  symbol: "calendar", tint: DinnerTint.sage)
                            }.accessibilityIdentifier("fallback.target." + target.id.uuidString)
                        }
                    } header: {
                        HistoryHeading(fallbackText("Meal to repair"), symbol: "arrow.triangle.2.circlepath")
                    }
                }
            }
            if model.busy { ProgressView() }
            if let notice = model.notice { Text(verbatim: notice) }
            Button(ht("Refresh")) { Task { await model.load() } }.disabled(!model.live || model.busy)
        }

    }
}
