import Foundation

/// A grocery-only preview. The source recipe keeps its original yield and wording.
/// A pantry credit must come from a reviewed product in the current stock projection.
public struct RecipeShoppingPlan: Sendable {
    public let original: MealTemplate
    public let saved: Bool
    public let match: PantryMealMatcher.Review
    public let basis: LedgerCanonicalPackStockEvidence.Basis?
    public let missing: [MealIngredient]
    public let unresolved: Set<UUID>

    /// A repeat review should not propose the same grocery twice. A line's name
    /// alone cannot prove that it was meant for this meal. Require the receipt,
    /// its owner and the unchanged, still open contribution for the exact ingredient.
    public static func alreadyListed(_ recipe: MealTemplate, in shop: ShoppingLedger,
                                     access: DinnerAccessContext) -> Set<UUID> {
        guard case let .local(origin) = access.scope, access.shopID == shop.id else { return [] }
        let items = Dictionary(recipe.ingredients.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let open = Dictionary(uniqueKeysWithValues: shop.lines.filter {
            !$0.isChecked && !$0.isTrashed && !$0.isHandled && $0.tripPick == nil && $0.packagePick == nil
        }.map { ($0.id, $0.name) })
        let allocated = Set(shop.allocations.flatMap { [$0.supplyContributionID, $0.demandContributionID] })
        let active = Dictionary(uniqueKeysWithValues: shop.contributions.filter {
            $0.removedAt == nil && !allocated.contains($0.id) && $0.source == .manual
        }.map { ($0.id, $0) })
        var result = Set<UUID>()
        for receipt in shop.revisions.lazy.compactMap(\.savedDinnerReceipt)
            where receipt.occurrenceID == nil && receipt.recipeID == recipe.id &&
                receipt.recipeRevision == recipe.revision &&
                receipt.belongs(to: access.actorID, owner: access.receiptOwner, workspaceID: origin) {
            for change in receipt.changes {
                guard let item = items[change.id], let id = change.contributionID, let source = active[id],
                      change.lineID == source.lineID, open[source.lineID] == item.name,
                      item.name == source.productName, item.notes == source.notes,
                      let quantity = item.quantity, source.quantity == quantity,
                      change.added?.amount == quantity.amount, change.added?.unit == quantity.unit else { continue }
                result.insert(item.id)
            }
        }
        return result
    }

    public static func portions(_ recipe: MealTemplate, servings: Rational, skipping: Set<UUID> = []) throws -> MealTemplate {
        try recipe.validate()
        guard servings > .zero, skipping.isSubset(of: Set(recipe.ingredients.map(\.id))) else {
            throw DinnerPlanningError.invalid("servings")
        }
        var result = recipe
        if !skipping.isEmpty {
            result.ingredients.removeAll { skipping.contains($0.id) }
            result.recipeSteps = nil // Step references are indexed into the original ingredient list.
        }
        guard servings != recipe.servings else { return result }
        guard recipe.servingGroups.isEmpty else { throw DinnerPlanningError.reviewRequired("servingGroups") }
        let factor = try servings.divided(by: recipe.servings)
        result.servings = servings
        for i in result.ingredients.indices {
            let item = result.ingredients[i]
            guard let quantity = item.quantity else { continue }
            let amount = try quantity.amount.multiplied(by: factor)
            let measure = item.groceryCountMeasure
            guard measure != .unresolved else { throw DinnerPlanningError.reviewRequired("countMeasure") }
            result.ingredients[i].originalWording = nil
            result.ingredients[i].quantity = Quantity(amount: amount, unit: quantity.unit,
                originalLiteral: measure.label(for: amount) ?? amount.description,
                confirmedConversion: quantity.confirmedConversion)
        }
        try result.validate()
        return result
    }

    public init(original: MealTemplate, saved: Bool, match: PantryMealMatcher.Review,
                skipping: Set<UUID> = [], basis: LedgerCanonicalPackStockEvidence.Basis?) throws {
        guard match.recipe == (try Self.portions(original, servings: match.recipe.servings, skipping: skipping)),
              match.eligibility.eligible, match.ingredients.map(\.ingredient) == match.recipe.ingredients,
              basis != nil || match.ingredients.allSatisfy({ $0.foodID == nil }) else {
            throw DinnerPlanningError.stalePreview
        }
        self.original = original
        self.saved = saved
        self.match = match
        self.basis = basis
        let rows = match.ingredients.filter { !$0.covered }
        let shortfall = basis.map {
            DinnerShoppingShortfall(match: match, basis: $0, reviewedIngredientIDs: Set(rows.map(\.id)),
                                    confirmedAbsent: Set(rows.filter { $0.foodID == nil }.map(\.id)))
        }
        var needed: [MealIngredient] = []
        var unknown: Set<UUID> = []
        for row in rows {
            if let remainder = shortfall?.ingredient(for: row.id) {
                needed.append(remainder)
            } else if row.foodID == nil, !row.hasUnresolvedStock,
                      row.ingredient.checkedWithoutAmount == true || (row.ingredient.quantity?.amount ?? .zero) > .zero {
                // Without a stock match the shopper chooses the full reviewed amount.
                // A hand-checked ingredient can be listed, but cannot be priced.
                needed.append(row.ingredient)
            } else {
                unknown.insert(row.id)
            }
        }
        missing = needed
        unresolved = unknown
    }
}
