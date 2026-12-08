import Foundation

/// A read-only shopping estimate for one original dinner, based on its current
/// contributions. A pantry match here is never a purchase or a reservation.
public struct DinnerShoppingCheck {
    public let recipe: MealTemplate
    public let lineIDs: Set<UUID>
    public let confirmedAtHomeIngredientIDs: Set<UUID>
    private let shopID: UUID

    public init(shop: ShoppingLedger, occurrenceID: UUID, savedTemplates: [MealTemplate]) throws {
        guard let meal = shop.mealOccurrences.first(where: { $0.id == occurrenceID && $0.removedAt == nil }),
              !meal.isHidden, meal.carryover == nil else { throw DinnerPlanningError.stalePreview }
        let sources = Dictionary(grouping: shop.contributions, by: \.id)
        let rows = try meal.ingredientContributionIDs.map { id -> LedgerContribution in
            guard let candidates = sources[id], candidates.count == 1, let row = candidates.first, row.source == .meal(occurrenceID: meal.id),
                  row.removedAt == nil else { throw DinnerPlanningError.stalePreview }
            return row
        }
        let ingredients = rows.map { row in
            MealIngredient(id: row.id, name: row.productName, quantity: row.quantity, notes: row.notes,
                exclusions: row.exclusions, checkedWithoutAmount: row.checkedWithoutAmount == true)
        }
        var current = MealTemplate(id: meal.id, title: meal.title, servings: meal.servings,
            ingredients: ingredients, exclusions: meal.exclusions, leadTimeMinutes: meal.leadTimeMinutes)
        let originals = savedTemplates.filter { $0.id == meal.templateID && $0.revision == meal.templateRevision }
        if let original = originals.first, originals.allSatisfy({ $0 == original }),
           original.ingredients.map(\.name) == ingredients.map(\.name) {
            current.eligibilityEvidence = original.eligibilityEvidence
        }
        try current.validate()
        shopID = shop.id
        recipe = current
        lineIDs = Set(rows.map(\.lineID))
        let atHome = Set(shop.lines.filter { $0.dinnerAtHomeAt != nil }.map(\.id))
        confirmedAtHomeIngredientIDs = Set(rows.filter { atHome.contains($0.lineID) }.map(\.id))
    }

    /// Ledger-only meal and lunch commitments may precede physical allocation.
    /// Until their checkout is current, that product's free balance is uncertain.
    public func foodsAwaitingAllocation(in shops: [ShoppingLedger], matched: Set<UUID>,
                                        currentCheckoutLines: [UUID: Set<UUID>]) -> Set<UUID> {
        guard !matched.isEmpty else { return [] }
        var uncertain = Set<UUID>()
        for shop in shops {
            let open = Set(shop.lines.lazy.filter { matched.contains($0.id) && !$0.isTrashed && !$0.isHandled }.map(\.id))
                .subtracting(currentCheckoutLines[shop.id] ?? [])
            guard !open.isEmpty else { continue }
            for source in shop.contributions where open.contains(source.lineID) && source.removedAt == nil {
                if source.source.isProtected || (source.source.isMeal && (shop.id != shopID || source.source != .meal(occurrenceID: recipe.id))) {
                    uncertain.insert(source.lineID)
                }
            }
        }
        return uncertain
    }

    public enum Remainder: Equatable {
        case covered, buy(Quantity), checkAmount
    }

    public static func remainder(_ row: PantryMealMatcher.IngredientReview) -> Remainder {
        guard let required = row.ingredient.quantity else { return .checkAmount }
        if required.amount == .zero { return .covered }
        guard !row.hasUnresolvedStock else { return .checkAmount }
        guard let coverage = row.coverage else { return .buy(required) }
        guard coverage.issues.isEmpty, coverage.allocated != nil, let shortfall = coverage.shortfall else { return .checkAmount }
        if shortfall == .zero { return .covered }
        let remaining = Quantity(amount: shortfall, unit: coverage.unit, originalLiteral: shortfall.description)
        if let originalAmount = try? remaining.converted(to: required.unit, using: required.confirmedConversion) {
            return .buy(Quantity(amount: originalAmount, unit: required.unit, originalLiteral: originalAmount.description))
        }
        return .buy(remaining)
    }
}

/// Allocate a fresh shopping identity only for an explicitly matched, fully
/// covered ingredient. The canonical checkout allocator identifies food by
/// shopping line ID. A second shop can use the same pantry product after its
/// earlier shopping row and named commitments have been retired.
public struct DinnerPantryProducts: Codable, Equatable, Sendable {
    /// The existing pack format retains offer IDs on export and undo. This
    /// allows an orphaned choice to fail closed if its dinner receipt is absent.
    public static let atHomeOfferID = "dinner-at-home-v1"
    public static let alternateOfferID = "dinner-at-home-review-v1"
    public let originID: UUID
    public let matches: [UUID: UUID]

    public init(review: PantryMealMatcher.Review, workspace: LedgerWorkspace, originID: UUID) throws {
        try self.init(review: review, workspace: workspace, originID: originID, destinationShopID: workspace.selectedShopID)
    }

    public init(review: PantryMealMatcher.Review, workspace: LedgerWorkspace, originID: UUID,
                destinationShopID: UUID?, reservedFoods: Set<UUID> = []) throws {
        guard review.eligibility.eligible,
              review.preferenceRevision == workspace.dinnerPlanning.privateMealPreferences?.revision
        else { throw DinnerPlanningError.stalePreview }
        var matches = [UUID: UUID]()
        for row in review.ingredients where row.foodID != nil {
            guard let food = row.foodID, row.covered, let required = row.ingredient.quantity,
                  required.amount > .zero else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
            matches[row.id] = food
        }
        guard !matches.isEmpty, Set(matches.values).count == matches.count
        else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
        self.originID = originID
        self.matches = matches
        try verifyNewLines(in: workspace, destinationShopID: destinationShopID, reservedFoods: reservedFoods)
    }

    private struct Binding: Codable {
        let ingredientID: UUID
        let foodID: UUID
    }
    private enum CodingKeys: String, CodingKey { case originID, matches }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        originID = try values.decode(UUID.self, forKey: .originID)
        let entries = try values.decode([Binding].self, forKey: .matches)
        guard !entries.isEmpty, Set(entries.map(\.ingredientID)).count == entries.count,
              Set(entries.map(\.foodID)).count == entries.count else { throw DinnerPlanningError.invalid("pantryProduct") }
        matches = Dictionary(uniqueKeysWithValues: entries.map { ($0.ingredientID, $0.foodID) })
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(originID, forKey: .originID)
        let ordered = matches.sorted { $0.key.uuidString < $1.key.uuidString }
        try values.encode(ordered.map { Binding(ingredientID: $0.key, foodID: $0.value) }, forKey: .matches)
    }

    public func verifyNewLines(in workspace: LedgerWorkspace) throws {
        try verifyNewLines(in: workspace, destinationShopID: workspace.selectedShopID)
    }

    /// A nil destination represents a new list. A row's UUID can appear only
    /// once within its list, including rows in that list's history.
    public func verifyNewLines(in workspace: LedgerWorkspace, destinationShopID: UUID?,
                               reservedFoods: Set<UUID> = []) throws {
        let conflicts = workspace.shoppingListsBlockingDinnerMatches(for: Set(matches.values),
            destinationShopID: destinationShopID, reservedFoods: reservedFoods)
        guard conflicts.isEmpty else { throw DinnerPlanningError.reviewRequired("pantryProduct") }
    }

    func lineIDs(for recipe: MealTemplate) -> [UUID] {
        recipe.ingredients.map { matches[$0.id] ?? UUID() }
    }
}

private extension ShoppingLedger {
    func hasOutstandingPantryNeed(for line: ShoppingLine) -> Bool {
        if !line.isHandled && !line.isTrashed { return true }
        // Trash and Handled preserve named needs for cooking and restoration.
        return contributions.contains { $0.lineID == line.id && $0.removedAt == nil &&
            ($0.source.isMeal || $0.source.isProtected) }
    }
}

extension LedgerWorkspace {
    /// The picker and commit must agree on which product IDs can become new shopping lines.
    public func shoppingListsBlockingDinnerMatches(for products: Set<UUID>, destinationShopID: UUID?,
                                                   reservedFoods: Set<UUID>) -> [UUID: String] {
        guard !products.isEmpty else { return [:] }
        var conflicts: [UUID: String] = [:]
        for shop in shops {
            for line in shop.lines where products.contains(line.id) {
                if shop.id == destinationShopID || reservedFoods.contains(line.id) || shop.hasOutstandingPantryNeed(for: line) {
                    conflicts[line.id] = shop.title
                }
            }
        }
        return conflicts
    }

    public func previouslyListedPantryProducts(in shopID: UUID, among products: Set<UUID>) -> Set<UUID> {
        guard !products.isEmpty else { return [] }
        return Set(shops.lazy.filter { $0.id != shopID }.flatMap { $0.lines.map(\.id) }).intersection(products)
    }
}

extension LedgerWorkspace {
    /// Only the local planner can act on the exact, untouched contributions
    /// recorded by their reviewed dinner. Later merges and edits require review.
    public func dinnerPantryLines(shop: ShoppingLedger, workspaceID: UUID, originID: UUID, actorID: String,
                                 occurrenceID: UUID? = nil) -> Set<UUID> {
        confirmedDinnerLines(shop: shop, workspaceID: workspaceID, originID: originID,
            actorID: actorID, occurrenceID: occurrenceID, alreadyCooked: false)
    }

    /// A completed cook records the actual batch independently of the earlier
    /// reservation. It can settle only the original, still-independent grocery.
    public func usedDinnerPantryLines(shop: ShoppingLedger, workspaceID: UUID, originID: UUID, actorID: String,
                                     cook: CookCompletionDraft, lotProducts: [UUID: UUID]) -> Set<UUID> {
        guard cook.ledgerID == workspaceID, cook.inventoryID == originID, cook.shopID == shop.id,
              cook.recoveredMeal == nil, cook.hasValidIngredientSnapshot,
              let meal = shop.mealOccurrences.first(where: { $0.id == cook.meal.id }),
              meal.servings == cook.meal.servings, meal.servingGroups == cook.meal.servingGroups,
              meal.ingredientContributionIDs == cook.meal.ingredientContributionIDs else { return [] }
        let eligible = confirmedDinnerLines(shop: shop, workspaceID: workspaceID, originID: originID,
            actorID: actorID, occurrenceID: cook.meal.id, alreadyCooked: true)
        let parts = Dictionary(grouping: cook.parts, by: \.contributionID)
        return Set(shop.contributions.compactMap { source in
            guard eligible.contains(source.lineID), source.removedAt == nil, source.source == .meal(occurrenceID: meal.id),
                  let quantity = source.quantity, quantity.amount > .zero,
                  let uses = parts[source.id] else { return nil }
            var used = Rational.zero
            for part in uses {
                guard part.substitution == nil, case .lot(let lotID, _, let amount?) = part.use,
                      lotProducts[lotID] == source.lineID, amount.amount > .zero,
                      let converted = try? amount.converted(to: quantity.unit, using: amount.confirmedConversion ?? quantity.confirmedConversion),
                      let total = try? used.adding(converted) else { return nil }
                used = total
            }
            return used >= quantity.amount ? source.lineID : nil
        })
    }

    private func confirmedDinnerLines(shop: ShoppingLedger, workspaceID: UUID, originID: UUID, actorID: String,
                                      occurrenceID: UUID?, alreadyCooked: Bool) -> Set<UUID> {
        let plans = dinnerPlanning.applyReceipts.compactMap { receipt -> PlannedDinner? in
            let proposal = receipt.proposal
            guard proposal.shopID == shop.id, proposal.namespace == "local:\(workspaceID.uuidString)",
                  proposal.authorID == actorID, alreadyCooked || proposal.preferenceRevision == dinnerPlanning.privateMealPreferences?.revision,
                  proposal.changes.count == 1, case .choose(let planned) = proposal.changes[0],
                  planned.pantryProducts?.originID == originID, occurrenceID == nil || planned.occurrenceID == occurrenceID
            else { return nil }
            return planned
        }
        guard !plans.isEmpty else { return [] }
        let products = Set(plans.compactMap(\.pantryProducts).flatMap { $0.matches.values })
        let otherLines = Set(shops.filter { $0.id != shop.id }.flatMap { other in
            other.lines.filter { products.contains($0.id) && other.hasOutstandingPantryNeed(for: $0) }.map(\.id)
        })
        let lines = Dictionary(uniqueKeysWithValues: shop.lines.map { ($0.id, $0) })
        let sources = Dictionary(grouping: shop.contributions.filter { $0.removedAt == nil }, by: \.lineID)
        let meals = Dictionary(uniqueKeysWithValues: shop.mealOccurrences.map { ($0.id, $0) })
        var result = Set<UUID>()
        for planned in plans {
            guard let products = planned.pantryProducts, let meal = meals[planned.occurrenceID],
                  !meal.isHidden, meal.removedAt == nil, meal.carryover == nil,
                  planned.template.ingredients.count == planned.contributionIDs.count,
                  planned.lineIDs.count == planned.contributionIDs.count,
                  meal.ingredientContributionIDs == planned.includedIngredientIndices.map({ planned.contributionIDs[$0] }) else { continue }
            for (index, ingredient) in planned.template.ingredients.enumerated() {
                guard let product = products.matches[ingredient.id], planned.lineIDs[index] == product,
                      (alreadyCooked || !otherLines.contains(product)), let line = lines[product], !line.isChecked, !line.isHandled, !line.isTrashed,
                      line.tripPick == nil, line.packagePick == nil, line.stopObservation == nil,
                      line.name == ingredient.name, line.notes == ingredient.notes,
                      let active = sources[product], active.count == 1, let source = active.first,
                      source.id == planned.contributionIDs[index], source.source == .meal(occurrenceID: meal.id),
                      source.quantity == ingredient.quantity, source.productName == ingredient.name,
                      source.exclusions == planned.template.exclusions + ingredient.exclusions, source.notes == ingredient.notes
                else { continue }
                result.insert(product)
            }
        }
        return result
    }
}

extension LedgerWorkspace {
    /// Ordinary pack choices keep their existing semantics. A dinner's linked
    /// products can credit pantry stock only in its original local adult scope.
    public func dinnerAuthorizedPacks(in selections: [LedgerPackSelection], shop: ShoppingLedger,
                                      workspaceID: UUID, originID: UUID?, actorID: String?) -> [LedgerPackSelection] {
        guard !selections.isEmpty else { return [] }
        var linked = Set<UUID>()
        for receipt in dinnerPlanning.applyReceipts where receipt.proposal.shopID == shop.id {
            for change in receipt.proposal.changes {
                if case .choose(let dinner) = change, let products = dinner.pantryProducts {
                    linked.formUnion(products.matches.values)
                }
            }
        }
        guard !linked.isEmpty else {
            return selections.filter { $0.shopID != shop.id || $0.request.offerA.id != DinnerPantryProducts.atHomeOfferID }
        }
        let allowed = originID.flatMap { origin in actorID.map {
            dinnerPantryLines(shop: shop, workspaceID: workspaceID, originID: origin, actorID: $0)
        }} ?? []
        return selections.filter {
            !$0.isNoPurchase || $0.shopID != shop.id ||
                (!linked.contains($0.lineID) && $0.request.offerA.id != DinnerPantryProducts.atHomeOfferID) ||
                (allowed.contains($0.lineID) && $0.canonicalStockEvidence?.basis.originID == originID)
        }
    }
}
