import Foundation

extension PantryMealMatcher.IngredientReview {
    /// A matched identity can have a known zero balance. A missing identity, an
    /// unresolved reservation or a failed conversion cannot establish a shortage.
    public var confirmedShoppingShortfall: Quantity? {
        guard foodID != nil, !hasUnresolvedStock, ingredient.checkedWithoutAmount != true,
              let coverage, coverage.issues.isEmpty, coverage.allocated != nil,
              let shortage = coverage.shortfall, shortage > .zero else { return nil }
        if let original = ingredient.quantity, coverage.unit == .count {
            let measure = ingredient.groceryCountMeasure
            if let wording = measure.label(for: shortage) {
                return Quantity(amount: shortage, unit: .count, originalLiteral: wording)
            }
            // With no positive stock applied, the entire reviewed need is still due.
            if coverage.allocated == .zero, shortage == original.amount { return original }
            if measure == .unresolved { return nil }
        }
        return Quantity(amount: shortage, unit: coverage.unit, originalLiteral: shortage.description)
    }
}

/// Captured from an authorized, live review. The stock basis is compared again
/// by the persistence transaction before a reviewed quantity reaches a list.
public struct DinnerShoppingShortfall: Sendable {
    public let match: PantryMealMatcher.Review
    public let basis: LedgerCanonicalPackStockEvidence.Basis
    public let reviewedIngredientIDs: Set<UUID>
    public let confirmedAbsent: Set<UUID>

    public init(match: PantryMealMatcher.Review, basis: LedgerCanonicalPackStockEvidence.Basis,
                reviewedIngredientIDs: Set<UUID>, confirmedAbsent: Set<UUID> = []) {
        self.reviewedIngredientIDs = reviewedIngredientIDs
        self.match = match
        self.basis = basis
        self.confirmedAbsent = confirmedAbsent
    }

    public func ingredient(for id: UUID) -> MealIngredient? {
        guard reviewedIngredientIDs.contains(id), match.eligibility.eligible, let row = match.ingredients.first(where: { $0.id == id }) else { return nil }
        var ingredient = row.ingredient
        if let shortage = row.confirmedShoppingShortfall {
            ingredient.quantity = shortage
            // Imported wording can contain the full recipe amount. The original
            // recipe retains that wording; the new shopping line has its own amount.
            if shortage.unit != .count || row.coverage?.allocated != .zero { ingredient.originalWording = nil }
        } else {
            guard confirmedAbsent.contains(id), row.foodID == nil, !row.hasUnresolvedStock,
                  row.ingredient.checkedWithoutAmount != true, let quantity = ingredient.quantity,
                  quantity.amount > .zero else { return nil }
            if let wording = ingredient.groceryCountMeasure.label(for: quantity.amount) {
                ingredient.quantity = Quantity(amount: quantity.amount, unit: .count, originalLiteral: wording)
            }
        }
        return ingredient
    }
}
