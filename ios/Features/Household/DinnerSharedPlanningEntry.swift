import SwiftUI
import CoreDomain

private struct DinnerHouseholdKey: EnvironmentKey {
    static let defaultValue: HouseholdModel? = nil
}
extension EnvironmentValues {
    var dinnerHousehold: HouseholdModel? {
        get { self[DinnerHouseholdKey.self] }
        set { self[DinnerHouseholdKey.self] = newValue }
    }
}

/// The household route receives no device-private ledger or stock store.
struct DinnerSharedPlanningEntry: View {
    @ObservedObject var household: HouseholdModel
    private enum Destination: Hashable { case dates, changes }
    private struct Presentation: Identifiable {
        let id = UUID()
        let destination: Destination
        let scope: SharedMealChangeScope
    }

    @State private var presentation: Presentation?
    @State private var pendingShopReview: SharedMealChangeScope?
    @State private var reviewingShop = false
    @State private var returnTarget: Destination?
    @AccessibilityFocusState private var focused: Destination?

    var body: some View {
        JournalList {
            if let scope = household.sharedMealChangeScope, let projection = household.projection {
                Section {
                    HistoryPanel(projection.household.label, detail: projection.role == "shopper"
                        ? ht("You’re the assigned shopper. You decide which grocery changes to approve.")
                        : ht("With a planning seat, you can suggest changes. The shopper reviews them before changing the list."),
                        pose: projection.role == "shopper" ? .basket : .book)
                        .privacySensitive()
                        .accessibilityIdentifier("dinner.sharedRole")
                }
                Section {
                    if projection.capabilities.contains("dinner_agreement"), projection.selectionRequired != true {
                        NavigationLink {
                            DinnerAgreementView(household: household, scope: scope)
                        } label: {
                            HistoryRouteLabel(agreementText("Agree on dinners"),
                                detail: agreementText("Pick meals together and see who can cook each night."),
                                symbol: "person.badge.checkmark", tint: DinnerTint.sage)
                        }
                        .accessibilityIdentifier("dinnerAgreement.open")
                    }
                    NavigationLink {
                        SharedMealIdeasView(household: household)
                    } label: {
                        HistoryRouteLabel(ht("Shared meal ideas"),
                            detail: ht("Draft a dinner and check ingredients before proposing it."), symbol: "lightbulb", tint: DinnerTint.honey)
                            .accessibilityLabel(ht("Shared meal ideas"))
                            .accessibilityHint(ht("Draft a dinner and check ingredients before proposing it."))
                    }
                    .accessibilityIdentifier("dinner.sharedIdeas")
                    route(.dates, scope: scope, title: ht("Shared meal dates"),
                          detail: projection.role == "shopper" ? ht("Review the week, date changes and who can plan.")
                            : ht("See the week and suggest a different night."), symbol: "calendar")
                    route(.changes, scope: scope, title: ht("Guest, ingredient, and serving-group proposals"),
                          detail: projection.role == "shopper" ? ht("Review suggestions before updating the shop.")
                            : ht("Suggest a change or check the shopper’s decision."), symbol: "person.2")
                } header: {
                    HistoryHeading(ht("Plan together"), symbol: "person.2")
                }
            } else {
                Text(ht("Refresh the household and check meal planning access."))
            }
            Section {
                if let scope = household.sharedMealChangeScope {
                    if let shopModel = household.sharedShop {
                        SharedWeekDeliveryLink(model: shopModel, household: household, scope: scope)
                    }
                    HouseholdPantryLink(household: household)
                }
                HouseholdTonightLink(household: household)
            }
        }
        .task(id: household.sharedMealChangeScope) {
            // Keep the lookup attached to the list. Publishing the shop replaces
            // the loading row before load() finishes restoring any saved retry.
            if let scope = household.sharedMealChangeScope { await household.loadSharedWeekDelivery(scope) }
        }
        .navigationTitle(ht("Shared meal plan"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $presentation, onDismiss: sheetClosed) { item in
            NavigationStack {
                if item.scope == household.sharedMealChangeScope {
                    Group {
                        switch item.destination {
                        case .changes:
                            SharedMealChangesView(household: household, onReviewOpened: { openShopReview(item) })
                        case .dates:
                            SharedMealMovesView(household: household, onReviewOpened: { openShopReview(item) })
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ht("Cancel")) { presentation = nil }
                        }
                    }
                }
            }
        }
        .navigationDestination(isPresented: $reviewingShop) { HouseholdShopView(model: household) }
        .onChange(of: household.sharedMealChangeScope) { _, _ in
            presentation = nil
            pendingShopReview = nil
            reviewingShop = false
            returnTarget = nil
        }
    }

    private func route(_ destination: Destination, scope: SharedMealChangeScope,
                       title: String, detail: String, symbol: String) -> some View {
        Button {
            guard scope == household.sharedMealChangeScope else { return }
            returnTarget = destination
            presentation = Presentation(destination: destination, scope: scope)
        } label: {
            HistoryRouteLabel(title, detail: detail, symbol: symbol,
                              tint: destination == .dates ? DinnerTint.lavender : DinnerTint.sage)
                .accessibilityLabel(title).accessibilityHint(detail)
        }
        .accessibilityFocused($focused, equals: destination)
    }

    private func openShopReview(_ item: Presentation) {
        guard item.scope == household.sharedMealChangeScope else { return }
        pendingShopReview = item.scope
        presentation = nil
    }

    private func sheetClosed() {
        if let pendingShopReview, pendingShopReview == household.sharedMealChangeScope {
            reviewingShop = true
        } else {
            focused = returnTarget
        }
        pendingShopReview = nil
        returnTarget = nil
    }
}

enum SharedWeekDeliveryRoute: Equatable {
    case unavailable, lookup, ready(String)
}

private struct SharedWeekDeliveryLink: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    let scope: SharedMealChangeScope

    var body: some View {
        switch household.sharedWeekDeliveryRoute(scope) {
        case .ready(let shopID):
            NavigationLink {
                if household.sharedShop === model, household.sharedWeekDeliveryRoute(scope) == .ready(shopID) {
                    SharedDeliveryView(model: model, household: household, shopID: shopID)
                }
            } label: {
                HistoryRouteLabel(ht("What came home"), symbol: "bag", tint: DinnerTint.sage)
            }
            .disabled(model.busy)
            .accessibilityIdentifier("week.sharedDelivery")
        case .lookup:
            if model.busy || household.busy {
                ProgressView(ht("Checking pickup details…"))
            } else {
                Button(ht("Retry loading pickup details")) {
                    Task { await household.loadSharedWeekDelivery(scope) }
                }.accessibilityIdentifier("week.retryDelivery")
            }
        case .unavailable:
            EmptyView()
        }
    }
}

extension HouseholdModel {
    var canOpenSharedDinnerPlanning: Bool {
        sharedMealChangeScope != nil
    }

    // A meal grant alone cannot read the shopper's basket. Verify both the
    // planning session and the shop model, which refresh independently.
    private func selectedPlanningShop(_ scope: SharedMealChangeScope) -> HouseholdShopModel? {
        guard sharedMealChangeScope == scope, let projection, projection.role == "shopper",
              projection.capabilities.contains("shopper_commands"), projection.selectionRequired != true,
              let model = sharedShop, model.canManage, model.scope.enrolled, model.scope.selectionRequired != true,
              model.householdID == scope.householdID, model.memberID == scope.memberID,
              model.scope.shopId == projection.shopId else { return nil }
        return model
    }

    private func canLoadPlanningShop(_ model: HouseholdShopModel) -> Bool {
        !Task.isCancelled && !busy && !model.busy && !model.editing && model.pending == nil &&
            model.foodEditor == nil && model.trackingEditor == nil && model.review == nil
    }

    func sharedWeekDeliveryRoute(_ scope: SharedMealChangeScope) -> SharedWeekDeliveryRoute {
        guard let model = selectedPlanningShop(scope), model.canReadDelivery,
              projection?.capabilities.contains("delivery_evidence") == true else { return .unavailable }
        guard let shop = model.shop else {
            return model.editing || model.pending != nil ? .unavailable : .lookup
        }
        guard shop.shopId == model.scope.shopId, shop.placedRevision != nil,
              ["placed", "closed"].contains(shop.phase) else { return .unavailable }
        return .ready(shop.shopId)
    }

    func loadSharedWeekDelivery(_ scope: SharedMealChangeScope) async {
        guard sharedWeekDeliveryRoute(scope) == .lookup, let model = selectedPlanningShop(scope),
              canLoadPlanningShop(model) else { return }
        await model.load()
    }

    func reviewableMealShop(_ scope: SharedMealChangeScope, shopID: UUID,
                            revision: Int, authority: Int) async -> HouseholdShopModel? {
        guard shopID == scope.shopID, let model = selectedPlanningShop(scope), canLoadPlanningShop(model) else { return nil }
        if model.shop?.shopRevision != revision || model.shop?.authorityEpoch != authority {
            await model.load()
        }
        guard selectedPlanningShop(scope) === model, canLoadPlanningShop(model),
              let shop = model.shop, shop.shopId == model.scope.shopId, shop.phase == "draft",
              shop.shopRevision == revision, shop.authorityEpoch == authority else { return nil }
        return model
    }
}

/// Sharing is a separate explicit review. Building a local preview never submits it.
struct DinnerSharedProposalEntry: View {
    @ObservedObject var model: DinnerFeatureModel
    let preview: DinnerPreview
    @Environment(\.dinnerHousehold) private var household
    var body: some View {
        if let household, !preview.proposal.isIsolatedPreview {
            DinnerSharedProposalContent(model: model, household: household, preview: preview)
        }
    }
}
private struct DinnerSharedProposalContent: View {
    @ObservedObject var model: DinnerFeatureModel
    @ObservedObject var household: HouseholdModel
    let preview: DinnerPreview
    private struct OpenReview: Identifiable {
        let id = UUID()
        let proposalID: UUID
        let scope: SharedMealChangeScope
        let seed: SharedMealChangeSeed
    }

    @State private var review: OpenReview?
    @State private var showing = false
    @State private var failure: String?
    @State private var pendingShopReview = false
    @State private var reviewingShop = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @AccessibilityFocusState private var focusedMeal: UUID?

    private var canReview: Bool {
        household.canOpenSharedDinnerPlanning && model.canReviewPreview && model.preview == preview &&
        model.shop?.revisionID == preview.proposal.baseRevisionID &&
        model.state.revisionID == preview.proposal.planningRevisionID
    }

    // Both the old and replacement previews can be valid in the same render.
    // Check the captured identity before displaying the seed or resuming a shop review.
    private var currentReview: OpenReview? {
        guard scenePhase == .active, let review, review.proposalID == preview.proposal.id,
              review.scope == household.sharedMealChangeScope, canReview else { return nil }
        return review
    }

    private var meals: [MealOccurrence] {
        preview.projectedMeals.filter { meal in
            meal.removedAt == nil && !meal.isHidden && meal.carryover == nil &&
                (preview.changedOccurrenceIDs.contains(meal.id) ||
                 meal.ingredientContributionIDs.contains { preview.changedContributionIDs.contains($0) })
        }
    }

    var body: some View {
        Group {
            if canReview, !meals.isEmpty {
                Section {
                    Text(ht("Review one dinner before sharing. Nothing is sent when you open it. Your prices and stock stay private."))
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(meals) { meal in
                        Button { openReview(meal.id) } label: {
                            HistoryRouteLabel(meal.title,
                                detail: meal.scheduledDay.map { DinnerWeekDate.label($0, locale: locale) } ?? dinnerText("Unscheduled"),
                                symbol: "person.2")
                        }
                        .accessibilityIdentifier("dinner.shareProposal.\(meal.id)")
                        .accessibilityFocused($focusedMeal, equals: meal.id)
                    }
                    if let failure { Text(failure).foregroundStyle(Theme.error) }
                } header: {
                    HistoryHeading(ht("Shared meal proposal"), symbol: "paperplane")
                }
            }
        }
        .sheet(isPresented: $showing, onDismiss: sheetClosed) {
            NavigationStack {
                if let opened = currentReview {
                    SharedMealChangesView(household: household, seed: opened.seed, onReviewOpened: {
                        guard currentReview?.id == opened.id else { return }
                        pendingShopReview = true
                        showing = false
                    })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ht("Cancel")) { showing = false }
                        }
                    }
                }
            }
        }
        .navigationDestination(isPresented: $reviewingShop) { HouseholdShopView(model: household) }
        .onChange(of: preview.proposal.id) { _, _ in invalidateReview() }
        .onChange(of: canReview) { _, allowed in if !allowed { invalidateReview() } }
        .onChange(of: household.sharedMealChangeScope) { _, _ in invalidateReview() }
        .onChange(of: scenePhase) { _, phase in if phase != .active { invalidateReview() } }
    }

    private func openReview(_ id: UUID) {
        guard scenePhase == .active, review == nil, canReview, let scope = household.sharedMealChangeScope,
              meals.contains(where: { $0.id == id }) else { return }
        do {
            let seed = try SharedMealChangeSeed(preview: preview, occurrenceID: id, state: model.state)
            review = OpenReview(proposalID: preview.proposal.id, scope: scope, seed: seed)
            failure = nil
            showing = true
        } catch {
            failure = ht("This dinner needs complete shared portion evidence. Review the groups and quantities before sharing.")
        }
    }

    private func sheetClosed() {
        if let opened = currentReview {
            if pendingShopReview { reviewingShop = true }
            else { focusedMeal = opened.seed.localOccurrenceID }
        }
        pendingShopReview = false
        review = nil
    }

    private func invalidateReview() {
        showing = false
        review = nil
        failure = nil
        focusedMeal = nil
        pendingShopReview = false
        reviewingShop = false
    }
}
