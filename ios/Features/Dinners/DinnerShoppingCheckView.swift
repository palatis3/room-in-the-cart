import SwiftUI
import CoreDomain

struct DinnerShoppingCheckLink: View {
    let shopID: UUID
    let occurrenceID: UUID
    var linkedProducts = false

    var body: some View {
        NavigationLink {
            DinnerShoppingCheckView(shopID: shopID, occurrenceID: occurrenceID)
        } label: {
            Label(dinnerText(linkedProducts ? "Review pantry purchases" : "Check what to buy"), systemImage: "checklist")
        }.accessibilityIdentifier("dinner.checkShopping")
    }
}

struct DinnerShoppingCheckView: View {
    let shopID: UUID
    let occurrenceID: UUID
    var returnToPlan: (() -> Void)? = nil
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var admitted: Origin?
    @State private var refreshed: Origin?
    @State private var amountCorrection: LedgerContribution?
    @State private var needsAmounts = false

    private struct Origin: Equatable {
        let identity: CapturePrivateIdentity
        let ledger: UUID
        let accessGeneration: UUID
        let pantryGeneration: UUID
    }
    private var origin: Origin? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, !household.guardianChildOnly,
              child?.presented != true, household.projection?.grantId == nil,
              let identity = CapturePrivateIdentity.current(access: access, household: household),
              ledger.ready, !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection, ledger.shop?.id == shopID,
              let id = ledger.sourceWorkspaceID else { return nil }
        return Origin(identity: identity, ledger: id, accessGeneration: access.generation, pantryGeneration: pickup.privatePantryGeneration)
    }
    var body: some View {
        Group {
            if let returnToPlan {
                if let source = amountCorrection {
                    correctionEditor(source, onFinish: { amountCorrection = nil })
                } else {
                    allocationForm.toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(action: returnToPlan) {
                                Label(dinnerText("Back to planned dinner"), systemImage: "chevron.backward")
                                    .labelStyle(.iconOnly)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("dinner.allocation.backToPlan")
                        }
                    }
                }
            } else {
                allocationForm.sheet(item: $amountCorrection) { source in
                    NavigationStack { correctionEditor(source) }
                }
            }
        }
            .onChange(of: origin) { _, _ in
                amountCorrection = nil
                needsAmounts = false
            }
            .task(id: origin) {
                refreshed = nil
                guard let current = origin else { return }
                if admitted == nil { admitted = current }
                guard admitted == current, pickup.pantryIsActive, pickup.pantryRouteAvailable,
                      !pickup.saving, !pickup.hasPendingSave, !ledger.saving, !ledger.hasPendingSave else { return }
                if await pickup.refreshPantryStock(), !Task.isCancelled, origin == current { refreshed = current }
            }
    }

    @ViewBuilder private func correctionEditor(_ source: LedgerContribution, onFinish: (() -> Void)? = nil) -> some View {
        if let admitted, admitted == origin {
            LedgerContributionEditor(model: ledger, shopID: shopID, contribution: source,
                                     authorize: { permitsCorrection(source, in: admitted) }, onFinish: onFinish)
        } else {
            Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
        }
    }

    private var allocationForm: some View {
        WorkingForm {
            if let admitted, admitted == origin, let shop = ledger.shop,
               !ledger.saving, !ledger.hasPendingSave, pickup.ready, !pickup.saving, !pickup.hasPendingSave,
               let check = try? DinnerShoppingCheck(shop: shop, occurrenceID: occurrenceID,
                    savedTemplates: ledger.workspace.mealTemplates + ledger.workspace.dinnerPlanning.acceptedDinners.map(\.template)) {
                let linked = pickup.sourceWorkspaceID.map {
                    ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: admitted.ledger, originID: $0,
                        actorID: admitted.identity.actorID.uuidString, occurrenceID: occurrenceID)
                } ?? []
                Section {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let day = shop.mealOccurrences.first(where: { $0.id == occurrenceID })?.scheduledDay {
                                Text(verbatim: DinnerWeekDate.label(day, locale: .current))
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                            }
                            Text(verbatim: check.recipe.title).marketJournalTitle(.title2)
                            Text(dinnerFormat("Servings: %@", check.recipe.servings.description)).font(.subheadline).monospacedDigit()
                            JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: ledger.workspace))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize {
                            DinnerPear(.basket, size: 64)
                        }
                    }
                    .dinnerPaper()
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                let removed = check.ingredientsInTrash(in: shop)
                if !removed.isEmpty {
                    Section {
                        ForEach(removed) { ingredient in
                            Text(verbatim: ingredient.name)
                                .font(.headline)
                                .accessibilityIdentifier("dinner.shopping.removed." + ingredient.id.uuidString)
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Still in the dinner, removed from shopping"), symbol: "trash")
                    } footer: {
                        Text(dinnerText("If you still need to buy these, restore them from Trash in Shop."))
                    }
                }
                if !linked.isEmpty, pickup.journeys.first(where: { $0.id == shop.id })?.cookedMeals?.contains(where: { $0.isActive && $0.draft.meal.id == occurrenceID }) != true,
                   admitted.identity.subject == nil, admitted.identity.householdID == nil,
                   refreshed == admitted {
                    DinnerPurchaseChoices(ledger: ledger, pickup: pickup, shop: shop, occurrenceID: occurrenceID,
                        linked: linked, identity: admitted.identity, needsAmounts: $needsAmounts,
                        correctAmount: { amountCorrection = $0 }, authorize: { origin == admitted })
                    NavigationLink(ledgerText("Shopping list")) { LedgerHomeView(model: ledger) }
                } else if needsListReview(shop: shop, check: check) {
                    Text(dinnerText("Review the current shopping list for this dinner’s purchases and allocations."))
                    NavigationLink(ledgerText("Shopping list")) { LedgerHomeView(model: ledger) }
                } else {
                    let context = refreshed == admitted ? try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: admitted.ledger) : nil
                    DinnerShoppingEstimate(check: check, context: context, workspace: ledger.workspace, ledgerRevision: ledger.revision,
                                           journeys: pickup.journeys)
                        .id(shop.revisionID)
                }
            } else if origin != nil && (admitted == nil || pickup.saving || ledger.saving) {
                ProgressView()
            } else {
                Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
            }
        }.navigationTitle(dinnerText("Check what to buy")).navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
    }

    private func permitsCorrection(_ source: LedgerContribution, in scope: Origin) -> Bool {
        guard origin == scope, scope.identity.subject == nil, scope.identity.householdID == nil,
              pickup.currentDinnerActorID == scope.identity.actorID, pickup.pantryRouteAvailable,
              let pantryID = pickup.sourceWorkspaceID, !pickup.journeys.contains(where: { $0.id == shopID }),
              let shop = ledger.shop, !ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: scope.ledger,
                  originID: pantryID, actorID: scope.identity.actorID.uuidString, occurrenceID: occurrenceID).isEmpty,
              let line = shop.purchaseReviewLines.first(where: { $0.id == source.lineID }),
              shop.belongsInCurrentBasket(line), (try? shop.quantity(forLineID: line.id)) == nil else { return false }
        return shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: line.id),
                                           typedItemBatches: shop.typedItemBatchIDs) == source
    }

    // Free stock has already had existing allocations subtracted. A meal that
    // has reached checkout must use its real purchase and allocation review.
    private func needsListReview(shop: ShoppingLedger, check: DinnerShoppingCheck) -> Bool {
        let started = shop.lines.contains { line in
            check.lineIDs.contains(line.id) && (line.isTrashed || line.isChecked || (line.isHandled && line.dinnerAtHomeAt == nil) ||
                line.tripPick != nil || line.packagePick != nil || line.stopObservation != nil)
        }
        if started { return true }
        guard let journey = pickup.journeys.first(where: { $0.id == shop.id }) else { return false }
        return journey.closedAt != nil || journey.pickup != nil || (journey.basket?.phase ?? .draft) != .draft ||
            journey.cookedMeals?.contains(where: { $0.isActive && $0.draft.meal.id == occurrenceID }) == true ||
            journey.mealRecovery?.domain.events.contains(where: { $0.request.target.id == occurrenceID }) == true ||
            journey.plannedNeeds.contains { check.lineIDs.contains($0.orderLineID) } ||
            journey.needDetails.contains { $0.sourceOccurrenceID == occurrenceID }
    }
}

private struct DinnerShoppingEstimate: View {
    let check: DinnerShoppingCheck
    let context: PantryPackStockReview.Context?
    let workspace: LedgerWorkspace
    let ledgerRevision: Int64
    let journeys: [PickupJourney]
    @State private var input: TonightMealModel.Input?
    @State private var matches: [UUID: UUID] = [:]
    private struct MatchKey: Equatable {
        let basis: LedgerCanonicalPackStockEvidence.Basis?
        let ledgerRevision: Int64
    }

    var body: some View {
        let key = MatchKey(basis: context?.dinnerBasis, ledgerRevision: ledgerRevision)
        let current = input.flatMap { $0.basis == key.basis && $0.ledgerRevision == ledgerRevision ? $0 : nil }
        let review = current.flatMap { input -> PantryMealMatcher.Review? in
            guard let match = try? check.review(matches: matches, input: input, workspace: workspace, journeys: journeys),
                  match.eligibility.eligible else { return nil }
            return match
        }
        remainingSection(review, hasInput: current != nil)
            .task(id: key) {
                if current != nil { return }
                matches = [:]
                guard let context else { input = nil; return }
                input = try? TonightMealModel.input(workspace: workspace, ledgerRevision: ledgerRevision, context: context, sources: [])
            }
        let available = review?.ingredients.filter {
            $0.hasConfirmedStock && !check.confirmedAtHomeIngredientIDs.contains($0.id)
        } ?? []
        if !check.confirmedAtHomeIngredientIDs.isEmpty {
            Section {
                ForEach(check.recipe.ingredients.filter { check.confirmedAtHomeIngredientIDs.contains($0.id) }) { ingredient in
                    DinnerAmountRow(ingredient.name, value: ingredient.reviewedAmountLabel, symbol: "checkmark.circle")
                }
            } header: {
                DinnerSectionTitle(dinnerText("Already at home for this dinner"), symbol: "house")
            }
        }
        if !available.isEmpty {
            Section {
                ForEach(available) { row in
                    if let quantity = dinnerMatchedQuantity(row) {
                        DinnerAmountRow(row.ingredient.name, value: ledgerQuantity(quantity))
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("Available for this dinner"), symbol: "refrigerator")
            }
        }
        Section {
            Text(dinnerText("Preview for this dinner only. Your matches last until you leave. The shopping list and pantry stay as they are."))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.ink)
                .listRowBackground(DinnerTint.sage)
        }
        let matchable = check.recipe.ingredients.filter {
            !check.confirmedAtHomeIngredientIDs.contains($0.id) && ($0.quantity?.amount ?? .zero) > .zero
        }
        if let current, !current.foods.isEmpty, !matchable.isEmpty {
            let names = Dictionary(grouping: current.foods, by: \.name)
            Section {
                Text(dinnerText("Choose the pantry product for each ingredient you have. Only its unreserved amount counts. Unmatched ingredients show their full planned amount."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(matchable) { ingredient in
                    VStack(alignment: .leading, spacing: 6) {
                        DinnerPantryMatchMenu(title: ingredient.name, identifier: "dinner.shoppingMatch." + ingredient.id.uuidString,
                            selection: Binding(get: { matches[ingredient.id] }, set: { matches[ingredient.id] = $0 }), foods: current.foods) { food in
                            (names[food.name]?.count ?? 0) > 1 ? food.name + " · " + food.detail + " · " + food.id.uuidString.suffix(6) : food.name
                        }
                        Text(dinnerFormat("Needed: %@", ingredient.reviewedAmountLabel))
                            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                        if let id = matches[ingredient.id] {
                            DinnerMatchFacts(input: current, foodID: id, row: review?.ingredients.first { $0.id == ingredient.id })
                        }
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("Match food at home"), symbol: "link")
            }
        }
    }

    @ViewBuilder private func remainingSection(_ review: PantryMealMatcher.Review?, hasInput: Bool) -> some View {
        if let review {
            let remaining = review.ingredients.filter { !check.confirmedAtHomeIngredientIDs.contains($0.id) && DinnerShoppingCheck.remainder($0) != .covered }
            Section {
                if review.ingredients.isEmpty {
                    Text(dinnerText("This dinner has no planned ingredients."))
                } else if remaining.isEmpty {
                    Text(dinnerText("No additional amount needed for this dinner."))
                        .font(.headline).listRowBackground(DinnerTint.sage)
                }
                ForEach(remaining) { row in
                    if case .buy(let quantity) = DinnerShoppingCheck.remainder(row) {
                        DinnerAmountRow(row.ingredient.name, value: ledgerQuantity(quantity))
                    } else if row.hasUnresolvedStock, row.foodID != nil, row.ingredient.quantity != nil {
                        DinnerAmountRow(row.ingredient.name, value: dinnerText("Available quantity needs review."),
                                        symbol: "questionmark.circle")
                    } else {
                        DinnerAmountRow(row.ingredient.name, value: row.ingredient.quantity == nil
                                        ? row.ingredient.reviewedAmountLabel : dinnerText("Check amount"),
                                        symbol: "questionmark.circle")
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("Still to buy or check"), symbol: "basket")
            }.accessibilityIdentifier("dinner.shoppingRemainder")
        } else {
            Section {
                ForEach(check.recipe.ingredients.filter { !check.confirmedAtHomeIngredientIDs.contains($0.id) }) { ingredient in
                    DinnerAmountRow(ingredient.name, value: ingredient.reviewedAmountLabel)
                }
                Text(dinnerText(!hasInput ? "Pantry availability could not be verified." :
                    "Check meal preferences and ingredient details before using these pantry matches."))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            } header: {
                DinnerSectionTitle(dinnerText("Planned ingredients"), symbol: "list.bullet")
            }
        }
    }
}

// The allocation is for this ingredient only. The product’s shelf count may
// also include reserved food, other batches or another ingredient’s share.
private func dinnerMatchedQuantity(_ row: PantryMealMatcher.IngredientReview) -> Quantity? {
    guard row.hasConfirmedStock, let coverage = row.coverage, let amount = coverage.allocated else { return nil }
    let allocated = Quantity(amount: amount, unit: coverage.unit, originalLiteral: amount.description)
    guard let required = row.ingredient.quantity,
          let value = try? allocated.converted(to: required.unit, using: required.confirmedConversion) else { return allocated }
    return Quantity(amount: value, unit: required.unit, originalLiteral: value.description)
}

private struct DinnerMatchFacts: View {
    let input: TonightMealModel.Input
    let foodID: UUID
    let row: PantryMealMatcher.IngredientReview?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if input.reservedFoods.contains(foodID) {
                Text(dinnerText("Some of this food is reserved.")).fontWeight(.semibold)
            }
            if input.confirmedZeroFoods.contains(foodID) {
                Text(dinnerText("None available for this dinner."))
            } else if let row, row.foodID == foodID, !row.hasUnresolvedStock,
                      input.freeLots.contains(where: { $0.foodID == foodID }) {
                if let quantity = dinnerMatchedQuantity(row) {
                    DinnerAmountRow(dinnerText("Available for this dinner"), value: ledgerQuantity(quantity))
                }
                switch DinnerShoppingCheck.remainder(row) {
                case .buy(let quantity): DinnerAmountRow(dinnerText("Still to obtain"), value: ledgerQuantity(quantity))
                case .checkAmount: Text(dinnerText("Available quantity needs review."))
                case .covered: EmptyView()
                }
            } else {
                Text(dinnerText("Available quantity needs review."))
            }
            if input.partiallyUncountedFoods.contains(foodID) {
                Text(dinnerText("Some batches still need a count."))
            }
        }.font(.subheadline).fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .accessibilityElement(children: .combine)
    }
}

extension DinnerShoppingCheck {
    /// A trashed list item keeps its dinner sources. Match the original
    /// contribution IDs so a same-named item in another meal cannot appear.
    func ingredientsInTrash(in shop: ShoppingLedger) -> [MealIngredient] {
        let trash = Set(shop.lines.lazy.filter { $0.isTrashed && lineIDs.contains($0.id) }.map(\.id))
        guard !trash.isEmpty else { return [] }
        let removed = Set(shop.contributions.lazy.filter {
            trash.contains($0.lineID) && $0.removedAt == nil && $0.source == .meal(occurrenceID: recipe.id)
        }.map(\.id))
        return recipe.ingredients.filter { removed.contains($0.id) }
    }

    @MainActor func review(matches: [UUID: UUID], input: TonightMealModel.Input, workspace: LedgerWorkspace,
                           journeys: [PickupJourney]) throws -> PantryMealMatcher.Review {
        let shopRevisions = Dictionary(uniqueKeysWithValues: workspace.shops.map { ($0.id, $0.revisionID) })
        let checkedOutLines = journeys.reduce(into: [UUID: Set<UUID>]()) { result, journey in
            if let revision = journey.ledgerSourceRevisionID, revision == shopRevisions[journey.id] {
                result[journey.id] = Set(journey.plannedNeeds.map(\.orderLineID))
            }
        }
        let awaiting = foodsAwaitingAllocation(in: workspace.shops, matched: Set(matches.values), currentCheckoutLines: checkedOutLines)
        return try Self.reviewProducts(recipe: recipe, matches: matches, input: input, awaiting: awaiting,
                                       profile: workspace.dinnerPlanning.privateMealPreferences)
    }

    /// A counted lot can cover the whole need. A shortfall cannot be priced or
    /// recommended for purchase while another lot of that product is uncounted.
    @MainActor static func reviewProducts(recipe: MealTemplate, matches: [UUID: UUID], input: TonightMealModel.Input,
                                          awaiting: Set<UUID> = [], profile: MealPreferenceProfile?) throws -> PantryMealMatcher.Review {
        let known = input.confirmedZeroFoods.union(input.freeLots.map(\.foodID))
        let unresolved = Set(input.foods.map(\.id)).subtracting(known).union(input.unresolvedFoods).union(awaiting)
        func evaluate(_ unknown: Set<UUID>) throws -> PantryMealMatcher.Review {
            try PantryMealMatcher.review(recipe: recipe, reviewedFoods: matches, globallyFreeLots: input.freeLots,
                                         unresolvedFoods: unknown, profile: profile)
        }
        let result = try evaluate(unresolved)
        guard !input.partiallyUncountedFoods.isEmpty else { return result }
        let uncertain = Set(result.ingredients.filter { !$0.covered }.compactMap(\.foodID))
            .intersection(input.partiallyUncountedFoods)
        return uncertain.isEmpty ? result : try evaluate(unresolved.union(uncertain))
    }
}

/// The saved checkout proof is the single authority for both purchase views.
/// Missing authority, replacement stock and reopened edits all show the gross row.
@MainActor enum DinnerPantryPurchases {
    struct Pending: Identifiable, Equatable {
        let id: UUID
        let mealTitle: String
        let lines: [ShoppingLine]
        let servingsChanged: Bool
    }

    static func pending(in workspace: LedgerWorkspace, shop: ShoppingLedger, workspaceID: UUID, originID: UUID,
                        actorID: UUID, journey: PickupJourney, covered: Set<UUID>) -> [Pending] {
        guard journey.id == shop.id, journey.closedAt == nil, journey.pickup == nil,
              journey.basket?.phase == .draft, journey.mealRecovery == nil else { return [] }
        let choices = workspace.packSelections.filter { $0.shopID == shop.id && $0.sourceWorkspaceID == workspaceID }
        let latest = Dictionary(choices.map { ($0.lineID, $0) }, uniquingKeysWith: { _, new in new })
        let needsReview = Set(latest.values.filter { $0.isNoPurchase && $0.request.offerA.id == DinnerPantryProducts.atHomeOfferID &&
            $0.canonicalStockEvidence?.basis.originID == originID }.map(\.lineID)).subtracting(covered)
        guard !needsReview.isEmpty else { return [] }
        let eligible = workspace.dinnerPantryLines(shop: shop, workspaceID: workspaceID, originID: originID,
            actorID: actorID.uuidString).intersection(needsReview)
        let cooked = Set((journey.cookedMeals ?? []).filter(\.isActive).map { $0.draft.meal.id })
        let owners = shop.contributions.reduce(into: [UUID: Set<UUID>]()) { result, source in
            if source.removedAt == nil, eligible.contains(source.lineID), case .meal(let mealID) = source.source {
                result[mealID, default: []].insert(source.lineID)
            }
        }
        return shop.mealOccurrences.compactMap { meal in
            guard !cooked.contains(meal.id), let ids = owners[meal.id] else { return nil }
            let prior = journey.mealSource?.shop.mealOccurrences.first { $0.id == meal.id }
            return .init(id: meal.id, mealTitle: meal.title, lines: shop.lines.filter { ids.contains($0.id) },
                servingsChanged: prior.map { $0.servings != meal.servings } ?? false)
        }
    }

    static func lines(ledger: LedgerModel, pickup: PickupModel, shop: ShoppingLedger,
                      identity: CapturePrivateIdentity?, occurrenceID: UUID? = nil) -> Set<UUID> {
        guard let identity, identity.subject == nil, identity.householdID == nil, pickup.currentDinnerActorID == identity.actorID, ledger.ready,
              !ledger.hasPendingSave, !ledger.saving, !ledger.hasPendingPantryProjection,
              let id = ledger.sourceWorkspaceID, let origin = pickup.sourceWorkspaceID,
              ledger.shop?.id == shop.id, !ledger.workspace.packSelections.isEmpty,
              let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              let journey = pickup.journeys.first(where: { $0.id == shop.id }),
              journey.closedAt == nil, journey.pickup == nil, journey.basket?.phase == .draft else { return [] }
        let eligible = ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: id, originID: origin,
            actorID: identity.actorID.uuidString, occurrenceID: occurrenceID)
        guard !eligible.isEmpty,
              let review = try? LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision,
                  previous: journey, packSelections: ledger.workspace.packSelections, workspaceID: id, pickupWorkspaceID: origin,
                  bindings: ledger.workspace.dinnerPlanning.portionBindings, pantryContext: context, pantryIsActive: true)
        else { return [] }
        return Set(review.packSelections.filter { $0.isNoPurchase && $0.request.offerA.id == DinnerPantryProducts.atHomeOfferID && $0.canonicalStockEvidence?.basis.originID == origin }
            .map(\.lineID)).intersection(eligible)
    }
}

extension PickupJourney {
    /// A spent ingredient can be absent from an applied basket without a pack
    /// choice. Recheck those omissions before reusing that basket, including after cook undo.
    var cookPurchaseOmissions: Set<UUID> {
        guard let cookedMeals, let source = mealSource, let basket else { return [] }
        let lines = cookedMeals.flatMap { $0.fulfilledPurchaseNeeds(in: source).values.map(\.orderLineID) }
        return Set(lines).subtracting(basket.current.lines.map(\.id)).subtracting(ledgerPackSelections.map(\.lineID))
    }

    func usedDinnerPantryLines(in shop: ShoppingLedger, workspace: LedgerWorkspace, workspaceID: UUID,
                             actorID: UUID, context: PantryPackStockReview.Context) -> Set<UUID> {
        guard id == shop.id, closedAt == nil, pickup == nil, let basket, basket.phase != .reportedPlaced, mealRecovery == nil,
              let source = mealSource, let cooks = cookedMeals, cooks.contains(where: \.isActive) else { return [] }
        let origin = context.snapshot.state.workspaceID
        let lots = Dictionary(uniqueKeysWithValues: context.snapshot.lots.map { ($0.id, $0.foodID) })
        return cooks.filter(\.isActive).reduce(into: Set<UUID>()) { result, record in
            let fulfilled = Set(record.fulfilledPurchaseNeeds(in: source).values.map(\.orderLineID))
            let measured = workspace.usedDinnerPantryLines(shop: shop, workspaceID: workspaceID,
                originID: origin, actorID: actorID.uuidString, cook: record.draft, lotProducts: lots)
            result.formUnion(measured.intersection(fulfilled))
        }
    }
}

struct ShoppingDinnerPantry: DynamicProperty {
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child

    struct Status {
        var atHome = Set<UUID>()
        var used = Set<UUID>()
        var pending: [DinnerPantryPurchases.Pending] = []
        var covered: Set<UUID> { atHome.union(used) }
        var pendingIDs: Set<UUID> { Set(pending.flatMap { $0.lines.map(\.id) }) }
        var excludedFromBuying: Set<UUID> { covered.union(pendingIDs) }
    }

    @MainActor private func localIdentity(in shop: ShoppingLedger, ledger: LedgerModel) -> CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              !household.guardianChildOnly, household.projection?.grantId == nil,
              let identity = CapturePrivateIdentity.current(access: access, household: household),
              identity.subject == nil, identity.householdID == nil, identity.actorID == pickup.currentDinnerActorID,
              ledger.ready, !ledger.saving, !ledger.hasPendingSave, !ledger.hasPendingPantryProjection,
              ledger.shop == shop else { return nil }
        return identity
    }

    @MainActor func reservedMeals(in shop: ShoppingLedger, ledger: LedgerModel, excluding: Set<UUID>) -> [MealOccurrence] {
        guard let identity = localIdentity(in: shop, ledger: ledger),
              let journey = pickup.journeys.first(where: { $0.id == shop.id }),
              journey.ledgerSourceRevisionID == shop.revisionID, journey.basket?.phase == .draft,
              let workspaceID = ledger.sourceWorkspaceID, let originID = pickup.sourceWorkspaceID else { return [] }
        let eligible = ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: workspaceID, originID: originID,
            actorID: identity.actorID.uuidString)
        let owners = shop.contributions.reduce(into: [UUID: Set<UUID>]()) { result, source in
            if source.removedAt == nil, eligible.contains(source.lineID), case .meal(let id) = source.source {
                result[id, default: []].insert(source.lineID)
            }
        }
        return shop.mealOccurrences.filter { meal in
            let linked = owners[meal.id] ?? []
            guard !linked.subtracting(excluding).isEmpty else { return false }
            return (try? DinnerPurchaseDecision(ledger: ledger, pickup: pickup, shop: shop,
                occurrenceID: meal.id, identity: identity, linked: linked)) != nil
        }
    }

    @MainActor func status(in shop: ShoppingLedger, ledger: LedgerModel) -> Status {
        guard let identity = localIdentity(in: shop, ledger: ledger) else { return .init() }
        return Self.status(in: shop, ledger: ledger, pickup: pickup, identity: identity)
    }

    @MainActor static func status(in shop: ShoppingLedger, ledger: LedgerModel, pickup: PickupModel,
                                  identity: CapturePrivateIdentity) -> Status {
        guard identity.subject == nil, identity.householdID == nil, identity.actorID == pickup.currentDinnerActorID,
              let id = ledger.sourceWorkspaceID else { return .init() }
        let atHome = DinnerPantryPurchases.lines(ledger: ledger, pickup: pickup, shop: shop, identity: identity)
        guard let journey = pickup.journeys.first(where: { $0.id == shop.id }),
              journey.cookedMeals != nil || ledger.workspace.packSelections.contains(where: { $0.shopID == shop.id && $0.isNoPurchase }),
              let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              context.mapping.sourceHeads.contains(where: { $0.id == journey.id && $0.revision == journey.revision })
        else { return .init(atHome: atHome) }
        let used = journey.usedDinnerPantryLines(in: shop, workspace: ledger.workspace, workspaceID: id, actorID: identity.actorID, context: context)
        let pending = DinnerPantryPurchases.pending(in: ledger.workspace, shop: shop, workspaceID: id,
            originID: context.snapshot.state.workspaceID, actorID: identity.actorID, journey: journey, covered: atHome.union(used))
        return .init(atHome: atHome.subtracting(used), used: used, pending: pending)
    }

    @MainActor func covered(in shop: ShoppingLedger, ledger: LedgerModel) -> Set<UUID> { status(in: shop, ledger: ledger).covered }
}

struct DinnerPantryReviewSection: View {
    let shopID: UUID
    let reviews: [DinnerPantryPurchases.Pending]
    var matching: Set<UUID>? = nil
    var body: some View {
        ForEach(reviews.filter { review in matching.map { ids in review.lines.contains { ids.contains($0.id) } } ?? true }) { review in
            Section(dinnerText("Review before buying")) {
                Text(verbatim: review.mealTitle).font(.headline)
                Text(dinnerText(review.servingsChanged
                    ? "Servings changed. Check the pantry allocation before buying these ingredients."
                    : "Check the earlier pantry allocation before buying these ingredients."))
                ForEach(review.lines.filter { matching?.contains($0.id) ?? true }) { line in
                    Text(verbatim: line.name).id(line.id)
                }
                DinnerShoppingCheckLink(shopID: shopID, occurrenceID: review.id, linkedProducts: true)
            }
        }
    }
}

private struct DinnerPantryMatchMenu: View {
    let title: String
    let identifier: String
    @Binding var selection: UUID?
    let foods: [TonightMealModel.Food]
    let name: (TonightMealModel.Food) -> String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let unmatched = tonightText("Not matched")
        let picker = Picker(title, selection: $selection) {
            Text(verbatim: unmatched).tag(UUID?.none)
            ForEach(foods) { food in
                Text(verbatim: name(food)).tag(Optional(food.id))
            }
        }
        if typeSize.isAccessibilitySize {
            let value = foods.first { $0.id == selection }.map(name) ?? unmatched
            journalStackedMenu(title, value: value, id: identifier) { picker.pickerStyle(.inline) }
        } else {
            picker.pickerStyle(.menu).accessibilityIdentifier(identifier)
        }
    }
}

struct SavedDinnerProductChoice {
    let reservedFoods: Set<UUID>
    let match: PantryMealMatcher.Review
    let basis: LedgerCanonicalPackStockEvidence.Basis
    let generation: UUID
}

struct SavedDinnerProductPicker: View {
    let recipe: MealTemplate
    let omitted: Set<UUID>
    let destinationShopID: UUID?
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    let authorize: @MainActor () -> Bool
    let choose: (SavedDinnerProductChoice) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input: TonightMealModel.Input?
    @State private var matches: [UUID: UUID] = [:]
    @State private var failed = false
    @State private var generation: UUID?

    private func isCurrent(_ input: TonightMealModel.Input) -> Bool {
        guard authorize(), ledger.revision == input.ledgerRevision, generation == pickup.privatePantryGeneration,
              let id = ledger.sourceWorkspaceID, let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: id)
        else { return false }
        return context.dinnerBasis == input.basis
    }

    private func matchedReview(_ input: TonightMealModel.Input) throws -> PantryMealMatcher.Review {
        try DinnerShoppingCheck.reviewProducts(recipe: recipe, matches: matches, input: input,
                                               profile: input.workspace.dinnerPlanning.privateMealPreferences)
    }

    var body: some View {
        WorkingForm {
            if let input, isCurrent(input) {
                let review = try? matchedReview(input)
                let blocked = input.workspace.shoppingListsBlockingDinnerMatches(for: Set(matches.values),
                    destinationShopID: destinationShopID, reservedFoods: input.reservedFoods)
                DinnerBanner(recipe.title,
                    detail: dinnerText("Choose each pantry product you want to use. Only a separately confirmed allocation can remove a purchase."),
                    pose: .search, acknowledgement: matches.count)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                ForEach(recipe.ingredients.filter { !omitted.contains($0.id) && ($0.quantity?.amount ?? .zero) > .zero }) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        DinnerPantryMatchMenu(title: row.name, identifier: "dinner.handoff.pantryProduct." + row.id.uuidString,
                            selection: Binding(get: { matches[row.id] }, set: { matches[row.id] = $0 }), foods: input.foods) { food in
                            food.name + " · " + food.detail + " · " + food.id.uuidString.suffix(6)
                        }
                        Text(dinnerFormat("Needed: %@", row.reviewedAmountLabel)).font(.subheadline)
                            .foregroundStyle(Theme.secondary).monospacedDigit()
                        if let id = matches[row.id] {
                            if let list = blocked[id] {
                                Text(dinnerFormat("This product is already linked to %@. Choose another pantry product or leave this ingredient unmatched.", list))
                                    .font(.subheadline).foregroundStyle(Theme.warning)
                                    .accessibilityIdentifier("dinner.handoff.pantryConflict." + row.id.uuidString)
                            } else {
                                DinnerMatchFacts(input: input, foodID: id, row: review?.ingredients.first { $0.id == row.id })
                            }
                        }
                    }.padding(.vertical, 4)
                }
                Button(dinnerText("Use these product matches")) {
                    do {
                        guard isCurrent(input) else { throw DinnerPlanningError.stalePreview }
                        let match = try matchedReview(input)
                        _ = try DinnerPantryProducts(review: match, workspace: ledger.workspace, originID: input.basis.originID,
                            destinationShopID: destinationShopID, reservedFoods: input.reservedFoods)
                        choose(.init(reservedFoods: input.reservedFoods, match: match, basis: input.basis, generation: pickup.privatePantryGeneration))
                        dismiss()
                    } catch { failed = true }
                }.buttonStyle(PrimaryAction(journal: true)).disabled(matches.isEmpty || !blocked.isEmpty)
            } else if input != nil || !authorize() {
                Text(dinnerText("Pantry details changed. Reopen to match your food again."))
            } else if !failed { ProgressView() }
            if failed { Text(dinnerText("Check the product, available amount and other list commitments before trying again.")).foregroundStyle(Theme.warning) }
        }.navigationTitle(dinnerText("Match food at home")).navigationBarTitleDisplayMode(.inline).privacySensitive()
            .toolbar { Button(ledgerText("Cancel")) { dismiss() } }
            .task {
                guard authorize(), let id = ledger.sourceWorkspaceID, pickup.pantryIsActive, pickup.pantryRouteAvailable,
                      await pickup.refreshPantryStock(), authorize(),
                      let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
                      let value = try? TonightMealModel.input(workspace: ledger.workspace, ledgerRevision: ledger.revision,
                          context: context, sources: []) else { failed = true; return }
                generation = pickup.privatePantryGeneration
                input = value
            }
    }
}

private struct DinnerPurchaseChoices: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    let shop: ShoppingLedger
    let occurrenceID: UUID
    let linked: Set<UUID>
    let identity: CapturePrivateIdentity
    @Binding var needsAmounts: Bool
    let correctAmount: (LedgerContribution) -> Void
    let authorize: @MainActor () -> Bool
    private var shoppingPantry = ShoppingDinnerPantry()
    @State private var servingReview: DinnerServingAllocationReview?
    @State private var allocation: DinnerAllocationChoice?
    @State private var review: DinnerPurchaseDecision?
    @State private var failed = false
    @State private var busy = false

    init(ledger: LedgerModel, pickup: PickupModel, shop: ShoppingLedger, occurrenceID: UUID,
         linked: Set<UUID>, identity: CapturePrivateIdentity, needsAmounts: Binding<Bool>,
         correctAmount: @escaping (LedgerContribution) -> Void, authorize: @escaping @MainActor () -> Bool) {
        self.ledger = ledger
        self.pickup = pickup
        self.shop = shop
        self.occurrenceID = occurrenceID
        self.linked = linked
        self.identity = identity
        _needsAmounts = needsAmounts
        self.correctAmount = correctAmount
        self.authorize = authorize
    }

    var body: some View {
        Section {
            let status = shoppingPantry.status(in: shop, ledger: ledger)
            let covered = status.atHome.intersection(linked)
            if !pickup.journeys.contains(where: { $0.id == shop.id }) {
                if let allocation {
                    Text(dinnerPlanFormat("Save a checkout draft for %@ with all %lld buying entries. It sets aside available pantry food for the list’s needs. Every purchase stays on the shopping list.", shop.title, Int64(allocation.checkout.lines.count)))
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(DinnerTint.lavender)
                        .accessibilityIdentifier("dinner.allocation.checkoutScope")
                    Text(dinnerPlanText("Pantry matches for this dinner")).marketJournalTitle(.headline)
                    ForEach(allocation.checkout.lines.filter { linked.contains($0.id) }) { line in
                        DinnerAmountRow(line.name, value: groceryReceiptAmount(line.quantity, named: line.name))
                    }
                    let others = allocation.checkout.lines.filter { !linked.contains($0.id) }
                    if !others.isEmpty {
                        DisclosureGroup(dinnerPlanFormat("Other entries in this draft (%lld)", Int64(others.count))) {
                            ForEach(others) { entry in
                                VStack(alignment: .leading, spacing: 3) {
                                    DinnerAmountRow(entry.name, value: groceryReceiptAmount(entry.quantity, named: entry.name))
                                    if let line = shop.lines.first(where: { $0.id == entry.id }) {
                                        DinnerGrocerySourceCaption(shop: shop, line: line)
                                    }
                                }.accessibilityElement(children: .combine)
                            }
                        }
                        .accessibilityIdentifier("dinner.allocation.otherDraftEntries")
                    }
                    Button(dinnerPlanText("Save draft and set aside food")) {
                        Task {
                            guard !busy else { return }
                            busy = true
                            let saved = try? await LedgerCheckoutAdapter.apply(allocation.checkout, ledger: ledger, pickup: pickup,
                                freshDinnerBasis: allocation.basis, authorize: authorize)
                            busy = false; self.allocation = nil; failed = saved != true
                        }
                    }.buttonStyle(PrimaryAction()).disabled(busy)
                        .accessibilityIdentifier("dinner.allocation.reserve")
                    Button(ledgerText("Cancel")) { self.allocation = nil }.disabled(busy)
                } else {
                    Button(dinnerText("Review shopping allocations")) {
                        do {
                            guard authorize() else { throw DinnerPlanningError.forbidden }
                            allocation = try DinnerAllocationChoice(ledger: ledger, pickup: pickup, shop: shop,
                                occurrenceID: occurrenceID, identity: identity, linked: linked)
                            failed = false
                            needsAmounts = false
                        } catch LedgerCheckoutError.missingQuantity {
                            needsAmounts = true
                            failed = true
                        } catch {
                            needsAmounts = false
                            failed = true
                        }
                    }.buttonStyle(PrimaryAction(journal: true))
                }
            } else if pickup.journeys.first(where: { $0.id == shop.id })?.ledgerSourceRevisionID != shop.revisionID {
                let liveBasis = ledger.sourceWorkspaceID.flatMap { try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: $0)?.dinnerBasis }
                if let servingReview, servingReview.source.shop == shop, servingReview.basis == liveBasis {
                    Text(dinnerText("Servings changed. Keep using these pantry amounts to leave these ingredients off your shopping list."))
                    ForEach(servingReview.choices) { choice in
                        DinnerAmountRow(choice.request.itemName, value: ledgerQuantity(choice.request.needed))
                    }
                    Button(dinnerText("Keep these amounts for dinner")) {
                        Task {
                            guard !busy else { return }
                            busy = true
                            let saved = try? await servingReview.save(ledger: ledger, pickup: pickup, authorize: authorize)
                            self.servingReview = nil
                            failed = saved != true
                            busy = false
                        }
                    }.buttonStyle(PrimaryAction()).disabled(busy)
                } else {
                    Text(dinnerPlanFormat("%@ changed. Review the current grocery amounts before using food from home for this dinner.", shop.title))
                }
                NavigationLink(dinnerText("Review shopping allocations")) {
                    LedgerCheckoutEntry(ledger: ledger, pickup: pickup)
                }.id(shop.revisionID).task(id: liveBasis) {
                    guard authorize() else { return }
                    servingReview = try? DinnerServingAllocationReview(ledger: ledger, pickup: pickup, shop: shop,
                        occurrenceID: occurrenceID, identity: identity, linked: linked)
                }
            } else if !covered.isEmpty && covered == linked {
                let buying = buyingLines(excluding: status.excludedFromBuying)
                Text(dinnerPlanFormat("%@ now has %lld to buy.", shop.title, Int64(buying.count)))
                    .marketJournalTitle(.title3)
                    .listRowBackground(DinnerTint.sage)
                    .accessibilityIdentifier("dinner.allocation.result")
                Button(dinnerPlanText("Put this dinner’s ingredients back on the list")) {
                    Task { await undo(covered) }
                }.disabled(busy)
                    .accessibilityIdentifier("dinner.allocation.restore")
                Text(dinnerPlanText("Putting them back restores only these purchases. The pantry amounts stay set aside."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                lineGroup(dinnerPlanText("From home for this dinner"), lines: shop.lines.filter { covered.contains($0.id) })
                remainingGroceries(buying)
                pendingNotice(status.pendingIDs.count)
                NavigationLink(tr("Review checkout")) { LedgerCheckoutEntry(ledger: ledger, pickup: pickup) }
            } else if let review, review.isCurrent(ledger: ledger, pickup: pickup) {
                let buying = buyingLines(excluding: status.excludedFromBuying)
                let moving = Set(review.selections.map(\.lineID))
                let remaining = buying.filter { !moving.contains($0.id) }
                countComparison(before: buying.count, after: remaining.count)
                lineGroup(dinnerPlanText("Use from home"), lines: shop.lines.filter { moving.contains($0.id) })
                remainingGroceries(remaining)
                pendingNotice(status.pendingIDs.subtracting(moving).count)
                DisclosureGroup(dinnerPlanText("Pantry batches")) {
                    ForEach(review.selections) { selection in
                        if let proof = selection.canonicalStockEvidence {
                            ForEach(proof.lots, id: \.lot.id) { batch in
                                Text(verbatim: batch.lot.name + " · " + batch.lot.confirmedAt.formatted(date: .abbreviated, time: .shortened) + " · " + batch.lot.id.uuidString.suffix(6))
                            }
                        }
                    }
                }
                Button(dinnerPlanFormat("Use %lld from home", Int64(moving.count))) {
                    Task {
                        guard !busy else { return }
                        busy = true
                        let saved = await review.save(ledger: ledger, authorize: authorize)
                        busy = false
                        self.review = nil
                        failed = !saved
                    }
                }.buttonStyle(PrimaryAction()).disabled(busy)
                    .accessibilityIdentifier("dinner.allocation.confirmHome")
                Button(dinnerPlanText("Keep list as is")) { self.review = nil }.disabled(busy)
                    .accessibilityIdentifier("dinner.allocation.keepList")
            } else if let decision = try? DinnerPurchaseDecision(ledger: ledger, pickup: pickup, shop: shop,
                occurrenceID: occurrenceID, identity: identity, linked: linked) {
                Text(dinnerPlanText("Reserved for this dinner"))
                    .marketJournalTitle(.title3)
                    .listRowBackground(DinnerTint.lavender)
                let moving = Set(decision.selections.map(\.lineID))
                Text(dinnerPlanFormat(moving.isDisjoint(with: status.pendingIDs)
                    ? "These ingredients are still on %@. Review what you’ll buy before you shop."
                    : "Review the earlier buying decisions on %@ before using these ingredients from home.", shop.title))
                    .accessibilityIdentifier("dinner.allocation.reserved")
                ForEach(shop.lines.filter { moving.contains($0.id) }) { line in DinnerPurchaseLine(shop: shop, line: line) }
                Button(dinnerPlanText("Review shopping list")) {
                    guard authorize() else { return }
                    review = decision
                    failed = false
                }.buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("dinner.allocation.reviewList")
            } else {
                Text(dinnerText("Check the product, available amount and other list commitments before trying again."))
                NavigationLink(tr("Review checkout")) { LedgerCheckoutEntry(ledger: ledger, pickup: pickup) }
            }
            if failed || needsAmounts {
                let unresolved = needsAmounts ? shop.purchaseReviewLines.filter {
                    shop.belongsInCurrentBasket($0) && (try? shop.quantity(forLineID: $0.id)) == nil
                } : []
                if !unresolved.isEmpty {
                    Text(dinnerText("This review includes your whole shopping list. Check these grocery amounts, then review the allocations again."))
                        .listRowBackground(DinnerTint.honey)
                    ForEach(unresolved) { line in
                        if let source = shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: line.id),
                                                                   typedItemBatches: shop.typedItemBatchIDs) {
                            Button(dinnerFormat("Set amount for %@", line.name)) {
                                guard authorize(), ledger.shop?.id == shop.id else { return }
                                correctAmount(source)
                            }
                            .accessibilityIdentifier("dinner.allocation.amount." + line.id.uuidString)
                        } else {
                            Text(verbatim: line.name)
                        }
                    }
                } else if needsAmounts {
                    Text(dinnerText("The missing grocery amounts have been entered. Review shopping allocations again."))
                        .listRowBackground(DinnerTint.sage)
                } else {
                    Text(dinnerText("Check the product, available amount and other list commitments before trying again."))
                }
            }
        } header: {
            DinnerSectionTitle(dinnerText("Use food at home"), symbol: "house")
        }
    }

    private func buyingLines(excluding ids: Set<UUID>) -> [ShoppingLine] {
        ledger.workspace.listLayout.groups(shop: shop, excluding: ids).flatMap(\.lines)
    }

    @ViewBuilder private func pendingNotice(_ count: Int) -> some View {
        if count > 0 {
            Label(dinnerPlanFormat("Still waiting for a buying decision: %lld", Int64(count)),
                  systemImage: "exclamationmark.circle")
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }

    private func countComparison(before: Int, after: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                countLabel(dinnerPlanText("To buy now"), before)
                countLabel(dinnerPlanText("After confirming"), after)
            }.fixedSize(horizontal: true, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                countLabel(dinnerPlanText("To buy now"), before)
                countLabel(dinnerPlanText("After confirming"), after)
            }
        }
        .dinnerPaper(DinnerTint.sage)
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dinnerPlanFormat("%lld to buy now, %lld after confirming.", Int64(before), Int64(after)))
        .accessibilityIdentifier("dinner.allocation.counts")
    }

    private func countLabel(_ label: String, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: String(count)).font(Theme.editorialFont(.title)).monospacedDigit()
            Text(verbatim: label).font(.subheadline)
        }
    }

    @ViewBuilder private func remainingGroceries(_ lines: [ShoppingLine]) -> some View {
        lineGroup(dinnerPlanText("Still to buy"), lines: Array(lines.prefix(3)))
        if lines.count > 3 {
            DisclosureGroup(dinnerPlanFormat("Show %lld more", Int64(lines.count - 3))) {
                ForEach(lines.dropFirst(3)) { line in DinnerPurchaseLine(shop: shop, line: line) }
            }
        }
    }

    @ViewBuilder private func lineGroup(_ title: String, lines: [ShoppingLine]) -> some View {
        Text(verbatim: title).marketJournalTitle(.headline)
            .listRowBackground(DinnerTint.lavender)
        if lines.isEmpty {
            Text(dinnerPlanText("No items to buy")).foregroundStyle(Theme.secondary)
        } else {
            ForEach(lines) { line in DinnerPurchaseLine(shop: shop, line: line) }
        }
    }

    private func undo(_ covered: Set<UUID>) async {
        guard !busy else { return }
        busy = true
        let saved = await DinnerPurchaseDecision.restore(covered, shop: shop, occurrenceID: occurrenceID, ledger: ledger,
            pickup: pickup, identity: identity, authorize: authorize)
        busy = false
        failed = !saved
    }
}

struct DinnerPurchaseLine: View {
    let shop: ShoppingLedger
    let line: ShoppingLine
    var showsSource = true

    var body: some View {
        let quantity = groceryReceiptAmount(try? shop.quantity(forLineID: line.id), named: line.name)
        VStack(alignment: .leading, spacing: 3) {
            DinnerAmountRow(line.name, value: quantity)
            if showsSource {
                DinnerGrocerySourceCaption(shop: shop, line: line).foregroundStyle(Theme.secondary)
            }
        }.fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityRepresentation {
                VStack(alignment: .leading) {
                    Text(verbatim: line.name)
                    Text(verbatim: quantity)
                    DinnerGrocerySourceCaption(shop: shop, line: line)
                }.accessibilityElement(children: .combine)
            }
            .accessibilityIdentifier("dinner.allocation.line." + line.id.uuidString)
    }
}

struct DinnerReservedPurchaseSection: View {
    let shop: ShoppingLedger
    let excluding: Set<UUID>
    @EnvironmentObject private var ledger: LedgerModel
    private var pantry = ShoppingDinnerPantry()

    init(shop: ShoppingLedger, excluding: Set<UUID>) {
        self.shop = shop
        self.excluding = excluding
    }

    var body: some View {
        let meals = pantry.reservedMeals(in: shop, ledger: ledger, excluding: excluding)
        if !meals.isEmpty {
            Section {
                Text(dinnerPlanText("These groceries are still on your buying list until you confirm using food from home."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(meals) { meal in reviewPurchaseLink(meal, in: shop) }
            } header: {
                DinnerSectionTitle(dinnerPlanText("Reserved at home"), symbol: "house")
            }
        }
    }
}

@MainActor @ViewBuilder private func reviewPurchaseLink(_ meal: MealOccurrence, in shop: ShoppingLedger) -> some View {
    NavigationLink {
        DinnerShoppingCheckView(shopID: shop.id, occurrenceID: meal.id)
    } label: {
        VStack(alignment: .leading, spacing: 3) {
            Text(dinnerPlanFormat("Review purchases for %@", meal.title))
            if let day = meal.scheduledDay {
                Text(verbatim: DinnerWeekDate.label(day, locale: .current)).font(.footnote)
            }
        }.frame(minHeight: 44).accessibilityElement(children: .combine)
    }.accessibilityIdentifier("dinner.homeReview." + meal.id.uuidString)
}

/// Only group groceries whose active contributions belong exclusively to one visible meal.
struct DinnerCoveredGroceryGroups: View {
    let shop: ShoppingLedger
    let lines: [ShoppingLine]
    let showReviewLinks: Bool

    var body: some View {
        let ids = Set(lines.map(\.id))
        let sources = Dictionary(grouping: shop.contributions.filter { $0.removedAt == nil && ids.contains($0.lineID) },
                                 by: \.lineID)
        let meals = shop.mealOccurrences.filter { !$0.isHidden && $0.removedAt == nil }
        let visibleIDs = Set(meals.map(\.id))
        let owned = Dictionary(grouping: lines) { line -> UUID? in
            guard let members = sources[line.id], let first = members.first,
                  case .meal(let owner) = first.source, visibleIDs.contains(owner),
                  members.allSatisfy({ $0.source == first.source }) else { return nil }
            return owner
        }
        ForEach(meals.filter { owned[$0.id] != nil }) { meal in
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: meal.title).font(.headline)
                if let day = meal.scheduledDay {
                    Text(verbatim: DinnerWeekDate.label(day, locale: .current)).font(.subheadline)
                }
            }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            ForEach(owned[meal.id] ?? []) { line in
                DinnerPurchaseLine(shop: shop, line: line, showsSource: false)
            }
            if showReviewLinks { reviewPurchaseLink(meal, in: shop) }
        }
        ForEach(owned[nil] ?? []) { line in DinnerPurchaseLine(shop: shop, line: line) }
    }
}

struct DinnerGrocerySourceCaption: View {
    let shop: ShoppingLedger
    let line: ShoppingLine

    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    private var identity: CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              !household.guardianChildOnly, household.projection?.grantId == nil, ledger.ready,
              !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection, ledger.shop?.id == shop.id
        else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }

    var body: some View {
        ForEach(shop.contributions(forLineID: line.id)) { source in
            let label = dinnerGroceryOrigin(source, in: shop, identity: identity, workspaceID: ledger.sourceWorkspaceID)
            if case .meal(let id) = source.source,
               let day = shop.mealOccurrences.first(where: { $0.id == id && !$0.isHidden && $0.removedAt == nil })?.scheduledDay {
                Text(verbatim: label + " · " + DinnerWeekDate.label(day, locale: .current)).font(.footnote)
            } else {
                Text(verbatim: label).font(.footnote)
            }
        }
    }
}

extension PantryPackStockReview.Context {
    var reservedFoods: Set<UUID> { Set(snapshot.reservations.lazy.filter { $0.state != .released }.map(\.foodID)) }

    var dinnerBasis: LedgerCanonicalPackStockEvidence.Basis {
        .init(originID: snapshot.state.workspaceID, inventoryRevision: snapshot.state.revision,
            sourceHeads: mapping.sourceHeads.map { .init(journeyID: $0.id, revision: $0.revision) }
                .sorted { $0.journeyID.uuidString < $1.journeyID.uuidString })
    }
}

@MainActor struct DinnerAllocationChoice {
    let checkout: LedgerCheckoutReview
    let basis: LedgerCanonicalPackStockEvidence.Basis

    init(ledger: LedgerModel, pickup: PickupModel, shop: ShoppingLedger, occurrenceID: UUID,
         identity: CapturePrivateIdentity, linked: Set<UUID>) throws {
        guard !linked.isEmpty, identity.subject == nil, identity.householdID == nil,
              pickup.currentDinnerActorID == identity.actorID, ledger.shop == shop, let id = ledger.sourceWorkspaceID,
              !pickup.journeys.contains(where: { $0.id == shop.id }),
              let context = try pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: id, originID: context.snapshot.state.workspaceID,
                  actorID: identity.actorID.uuidString, occurrenceID: occurrenceID) == linked
        else { throw DinnerPlanningError.stalePreview }
        basis = context.dinnerBasis
        let saved = ledger.workspace.mealTemplates + ledger.workspace.dinnerPlanning.acceptedDinners.map(\.template)
        let check = try DinnerShoppingCheck(shop: shop, occurrenceID: occurrenceID, savedTemplates: saved)
        let input = try TonightMealModel.input(workspace: ledger.workspace, ledgerRevision: ledger.revision, context: context, sources: [])
        let sources = shop.contributions.filter { linked.contains($0.lineID) && $0.source == .meal(occurrenceID: occurrenceID) && $0.removedAt == nil }
        let matches = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.lineID) })
        let review = try check.review(matches: matches, input: input, workspace: ledger.workspace, journeys: pickup.journeys)
        guard review.eligibility.eligible, Set(review.ingredients.filter(\.covered).compactMap(\.foodID)) == linked
        else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
        checkout = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        let foods = Set(checkout.needs.map(\.orderLineID))
        let peers = context.snapshot.reservations.filter { foods.contains($0.foodID) && $0.state != .released }
        let reused = ledger.workspace.previouslyListedPantryProducts(in: shop.id, among: linked)
        guard reused.isDisjoint(with: peers.map(\.foodID)) else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
        let coverage = Dictionary(uniqueKeysWithValues: context.snapshot.availability.reservations.map { ($0.id,$0) })
        // A new checkout may project every list line. Admit only older fully
        // backed, lot-specific protected claims, which allocate before our needs.
        guard ledger.workspace.packSelections.allSatisfy({ $0.shopID != shop.id }), peers.allSatisfy({ hold in
            hold.lotID != nil && hold.priority == .protected && coverage[hold.id]?.issues.isEmpty == true &&
                coverage[hold.id]?.shortfall?.amount == .zero
        }) else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
    }
}

/// A serving-only edit can reuse the unmodified draft originally saved by this dinner.
@MainActor struct DinnerServingAllocationReview {
    let source: PickupCheckoutMealSource
    let choices: [LedgerPackSelection]
    let basis: LedgerCanonicalPackStockEvidence.Basis
    let ledgerRevision: Int64
    let journeyRevision: Int64
    private let occurrenceID: UUID
    private let identity: CapturePrivateIdentity

    init(ledger: LedgerModel, pickup: PickupModel, shop: ShoppingLedger, occurrenceID: UUID,
         identity: CapturePrivateIdentity, linked: Set<UUID>) throws {
        guard identity.subject == nil, identity.householdID == nil, pickup.currentDinnerActorID == identity.actorID,
              !linked.isEmpty, ledger.shop == shop, let id = ledger.sourceWorkspaceID,
              let context = try pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              let journey = pickup.journeys.first(where: { $0.id == shop.id }), let previous = journey.mealSource,
              previous.ledgerWorkspaceID == id, journey.ledgerSourceRevisionID == previous.shop.revisionID,
              shop.changesOnlyServings(of: occurrenceID, from: previous.shop),
              let receipt = ledger.workspace.dinnerPlanning.applyReceipts.first(where: { $0.revisionID == shop.revisionID }),
              receipt.proposal.namespace == "local:\(id.uuidString)", receipt.proposal.shopID == shop.id,
              receipt.proposal.baseRevisionID == previous.shop.revisionID, receipt.proposal.authorID == identity.actorID.uuidString,
              receipt.appliedBy == identity.actorID.uuidString, receipt.proposal.tool == .manual, receipt.proposal.changes.count == 1,
              case .adjust(let edit) = receipt.proposal.changes[0], edit.occurrenceID == occurrenceID,
              let basket = journey.basket, basket.phase == .draft, basket.revisions.count == 1,
              journey.pickup == nil, journey.closedAt == nil, journey.quote == nil, journey.mealRecovery == nil,
              journey.cookedMeals?.isEmpty != false, journey.ledgerPackSelections.isEmpty,
              ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: id, originID: context.snapshot.state.workspaceID,
                  actorID: identity.actorID.uuidString, occurrenceID: occurrenceID) == linked
        else { throw DinnerPlanningError.stalePreview }
        let bindings = ledger.workspace.dinnerPlanning.portionBindings.filter { row in shop.mealOccurrences.contains { $0.id == row.occurrenceID } }
        let priorGross = try LedgerCheckoutAdapter.review(shop: previous.shop, workspaceRevision: ledger.revision,
            previous: nil, bindings: previous.bindings)
        let gross = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision,
            previous: nil, bindings: bindings)
        guard bindings == previous.bindings, journey.ledgerBasis == shop.basis, basket.current.lines == priorGross.lines,
              journey.context == priorGross.context, journey.cap == priorGross.cap,
              journey.plannedNeeds == priorGross.needs, previous.needs == priorGross.sourceNeeds,
              journey.needDetails == priorGross.details, previous.details == priorGross.details,
              gross.lines == priorGross.lines, gross.needs == priorGross.needs, gross.sourceNeeds == priorGross.sourceNeeds
        else { throw DinnerPlanningError.stalePreview }
        let savedChoices = ledger.workspace.packSelections.filter { $0.shopID == shop.id }
        let old = try LedgerCheckoutAdapter.review(shop: previous.shop, workspaceRevision: ledger.revision,
            previous: journey, packSelections: savedChoices, workspaceID: id, pickupWorkspaceID: context.snapshot.state.workspaceID,
            bindings: bindings, pantryContext: context, pantryIsActive: true)
        guard Set(savedChoices.map(\.lineID)) == linked, Set(old.packSelections.map(\.lineID)) == linked,
              old.packSelections.allSatisfy({ $0.isNoPurchase && $0.request.offerA.id == DinnerPantryProducts.atHomeOfferID })
        else { throw DinnerPlanningError.stalePreview }
        self.occurrenceID = occurrenceID
        self.identity = identity
        choices = old.packSelections
        basis = context.dinnerBasis
        ledgerRevision = ledger.revision
        journeyRevision = journey.revision
        source = .init(ledgerWorkspaceID: id, shop: shop, needs: gross.sourceNeeds, details: gross.details, bindings: bindings)
        try source.validate()
    }

    func save(ledger: LedgerModel, pickup: PickupModel,
              authorize: @escaping @MainActor () -> Bool) async throws -> Bool {
        guard authorize(), pickup.currentDinnerActorID == identity.actorID,
              try await pickup.saveDinnerServingSource(self, ledger: ledger, authorize: authorize),
              authorize(), await pickup.refreshPantryStock(), authorize() else { return false }
        let fresh = try DinnerPurchaseDecision(ledger: ledger, pickup: pickup, shop: source.shop, occurrenceID: occurrenceID,
            identity: identity, linked: Set(choices.map(\.lineID)))
        let earlier = Dictionary(uniqueKeysWithValues: choices.map { ($0.lineID, $0) })
        guard fresh.selections.count == choices.count, fresh.selections.allSatisfy({ selection in
            guard let choice = earlier[selection.lineID], choice.request == selection.request,
                  let old = choice.canonicalStockEvidence, let new = selection.canonicalStockEvidence else { return false }
            return old.basis.originID == new.basis.originID && old.materialDigest == new.materialDigest &&
                old.partition == new.partition && old.allocations == new.allocations && old.lots == new.lots
        }) else { return false }
        return await fresh.save(ledger: ledger, authorize: authorize)
    }
}

@MainActor struct DinnerPurchaseDecision {
    let selections: [LedgerPackSelection]
    let basis: LedgerCanonicalPackStockEvidence.Basis
    private let workspace: LedgerWorkspace
    private let workspaceID: UUID
    private let operationID = UUID()

    init(ledger: LedgerModel, pickup: PickupModel, shop: ShoppingLedger, occurrenceID: UUID,
         identity: CapturePrivateIdentity, linked: Set<UUID>) throws {
        guard identity.subject == nil, identity.householdID == nil, pickup.currentDinnerActorID == identity.actorID, let id = ledger.sourceWorkspaceID,
              !linked.isEmpty, ledger.shop == shop,
              let context = try pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              let journey = pickup.journeys.first(where: { $0.id == shop.id }), journey.closedAt == nil,
              journey.pickup == nil, journey.basket?.phase == .draft, journey.ledgerSourceRevisionID == shop.revisionID,
              journey.cookedMeals?.contains(where: { $0.isActive }) != true, journey.mealRecovery == nil,
              ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: id, originID: context.snapshot.state.workspaceID,
                  actorID: identity.actorID.uuidString, occurrenceID: occurrenceID) == linked
        else { throw DinnerPlanningError.stalePreview }
        workspaceID = id
        workspace = ledger.workspace
        basis = context.dinnerBasis
        let bindings = workspace.dinnerPlanning.portionBindings
        let coverage = Dictionary(uniqueKeysWithValues: context.snapshot.availability.reservations.map { ($0.id, $0) })
        let claims = context.snapshot.reservations.filter { linked.contains($0.foodID) && $0.state != .released }
        guard claims.allSatisfy({ coverage[$0.id]?.issues.isEmpty == true && coverage[$0.id]?.shortfall?.amount == .zero })
        else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
        let offers = (PackOffer(id: DinnerPantryProducts.atHomeOfferID, label: ledgerText("Confirmed food at home"), usableQuantity: nil, price: nil),
                      PackOffer(id: DinnerPantryProducts.alternateOfferID, label: ledgerText("Confirmed food at home"), usableQuantity: nil, price: nil))
        let current = DinnerPantryPurchases.lines(ledger: ledger, pickup: pickup, shop: shop, identity: identity, occurrenceID: occurrenceID)
        let reused = workspace.previouslyListedPantryProducts(in: shop.id, among: linked)
        let remaining = linked.subtracting(current)
        guard !remaining.isEmpty else { throw DinnerPlanningError.stalePreview }
        selections = try shop.lines.filter { remaining.contains($0.id) }.map { line in
            let requirement = try LedgerPackRequirement.review(shop: shop, lineID: line.id, bindings: bindings)
            let evidence = try PantryPackStockReview.evidence(shop: shop, lineID: line.id, requirement: requirement,
                bindings: bindings, context: context)
            if reused.contains(line.id) {
                let owned = Set(evidence.partition.compactMap { $0.binding.reservationID })
                let physical = Set(claims.lazy.filter { $0.foodID == line.id }.map(\.id))
                guard !owned.isEmpty, physical == owned else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
            }
            let request = ComparisonRequest(itemName: requirement.name, needed: requirement.quantity,
                confirmedAtHome: try evidence.confirmedQuantity(for: requirement), protectedAmount: requirement.protectedQuantity,
                offerA: offers.0, offerB: offers.1, itemCap: nil, currency: shop.basis.currency)
            let selection = try LedgerPackSelection(workspaceID: id, shop: shop, lineID: line.id, request: request,
                selectedOfferID: offers.0.id, at: context.asOf, source: ledgerText("Reviewed pantry or freezer allocation"),
                bindings: bindings, canonicalStockEvidence: evidence)
            guard selection.isNoPurchase else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
            return selection
        }
    }

    func isCurrent(ledger: LedgerModel, pickup: PickupModel) -> Bool {
        guard ledger.workspace == workspace, ledger.sourceWorkspaceID == workspaceID,
              let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: workspaceID) else { return false }
        return context.dinnerBasis == basis
    }

    static func restore(_ covered: Set<UUID>, shop: ShoppingLedger, occurrenceID: UUID, ledger: LedgerModel, pickup: PickupModel,
                        identity: CapturePrivateIdentity, authorize: @escaping @MainActor () -> Bool) async -> Bool {
        guard !covered.isEmpty, authorize(), let id = ledger.sourceWorkspaceID,
              let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: id),
              DinnerPantryPurchases.lines(ledger: ledger, pickup: pickup, shop: shop,
                  identity: identity, occurrenceID: occurrenceID) == covered else { return false }
        let workspace = ledger.workspace
        let rows = workspace.packSelections.filter { $0.shopID == shop.id && covered.contains($0.lineID) }
        guard rows.allSatisfy({ $0.isNoPurchase && $0.request.offerA.id == DinnerPantryProducts.atHomeOfferID && $0.canonicalStockEvidence?.basis.originID == context.snapshot.state.workspaceID }),
              Set(rows.map(\.lineID)) == covered else { return false }
        let ids = Set(rows.map(\.id))
        return await ledger.change(key: "restore-dinner-purchases-\(UUID())", reviewedPantryBasis: context.dinnerBasis,
            authorize: authorize) { current in
            guard current == workspace else { throw DinnerPlanningError.stalePreview }
            current.packSelections.removeAll { ids.contains($0.id) }
        }
    }

    func save(ledger: LedgerModel, authorize: @escaping @MainActor () -> Bool) async -> Bool {
        guard authorize(), ledger.sourceWorkspaceID == workspaceID else { return false }
        return await ledger.change(key: "dinner-purchases-\(operationID)", reviewedPantryBasis: basis, authorize: authorize) { current in
            if selections.allSatisfy({ current.packSelections.contains($0) }) { return }
            guard current == workspace else { throw DinnerPlanningError.stalePreview }
            for choice in selections {
                _ = try current.recordPackSelection(choice, workspaceID: workspaceID, currentCanonicalEvidence: choice.canonicalStockEvidence)
            }
        }
    }
}
