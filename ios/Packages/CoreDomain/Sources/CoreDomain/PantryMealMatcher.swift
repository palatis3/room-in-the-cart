import Foundation

/// Reviews one possible dinner against the balances left after existing pantry reservations.
public enum PantryMealMatcher {
    public struct IngredientReview: Identifiable, Equatable, Sendable {
        public let ingredient: MealIngredient
        public let foodID: UUID?
        public let coverage: StockDemandCoverage?
        public let hasUnresolvedStock: Bool
        public let needsShoppingCountReview: Bool
        public var id: UUID { ingredient.id }
        public var hasConfirmedStock: Bool {
            guard !hasUnresolvedStock, let coverage, coverage.issues.isEmpty, let amount = coverage.allocated else { return false }
            return amount > .zero
        }
        public var covered: Bool {
            guard !hasUnresolvedStock, let coverage else { return false }
            return coverage.issues.isEmpty && coverage.allocated != nil && coverage.shortfall == .zero
        }
    }

    public struct BatchUse: Equatable, Sendable {
        public let lotID: UUID
        public let used: Quantity
        public let remaining: Quantity
    }

    public struct Review: Identifiable, Equatable, Sendable {
        public let recipe: MealTemplate
        public var id: UUID { recipe.id }
        public let preferenceRevision: UUID?
        public let eligibility: MealEligibilityPolicy.Result
        public let ingredients: [IngredientReview]
        public let useFirstLotIDs: Set<UUID>
        public let batchUse: BatchUse?
        /// Original unreserved lots after this recipe's reviewed allocations. Available
        /// only for a focused batch with a remainder and reliable ingredient amounts.
        public fileprivate(set) var stockAfterMeal: [ConfirmedStockLot]?
        /// Only the exact selected batch can supply this preview. Its unreserved
        /// balance must still agree with the allocation the recipe was reviewed against.
        public func projectedUse(from lot: ConfirmedStockLot?) -> BatchUse? {
            guard let lot, let use = batchUse, use.lotID == lot.id, eligibility.eligible,
                  use.used.unit == lot.usable.unit, use.remaining.unit == lot.usable.unit,
                  use.used.amount > .zero, use.remaining.amount >= .zero,
                  (try? use.used.amount.adding(use.remaining.amount)) == lot.usable.amount else { return nil }
            let related = ingredients.filter { $0.foodID == lot.foodID }
            guard !related.isEmpty, related.allSatisfy({
                $0.ingredient.quantity != nil && !$0.hasUnresolvedStock && $0.coverage?.issues.isEmpty == true
            }) else { return nil }
            return use
        }

        public var canProjectRemainder: Bool {
            guard let use = batchUse, use.remaining.amount > .zero else { return false }
            return numericIngredients.allSatisfy { $0.ingredient.quantity != nil && !$0.hasUnresolvedStock && ($0.coverage?.issues.isEmpty ?? true) }
        }
        public var numericIngredients: [IngredientReview] { ingredients.filter { $0.ingredient.checkedWithoutAmount != true } }
        public var measuredIngredientsCovered: Bool {
            eligibility.eligible && !numericIngredients.isEmpty && numericIngredients.allSatisfy(\.covered)
        }
        public var hasHandCheckedIngredients: Bool { recipe.ingredients.contains { $0.checkedWithoutAmount == true } }
        public var canChooseUsingPantry: Bool {
            eligibility.eligible && hasConfirmedPantryFood && !recipe.ingredients.isEmpty &&
                recipe.ingredients.allSatisfy { ($0.quantity?.amount ?? .zero) > .zero || $0.checkedWithoutAmount == true } &&
                numericIngredients.allSatisfy { !$0.hasUnresolvedStock && ($0.coverage?.issues.isEmpty ?? true) }
        }
        public var hasConfirmedPantryFood: Bool { ingredients.contains(where: \.hasConfirmedStock) }
        public var allIngredientsCovered: Bool {
            eligibility.eligible && !ingredients.isEmpty && ingredients.allSatisfy(\.covered)
        }
    }

    /// A food is matched only after review. Similar words alone cannot claim a lot.
    /// Passing all matched needs to one allocation keeps repeated ingredients from
    /// each receiving the same remaining stock.
    public static func review(recipe: MealTemplate, reviewedFoods: [UUID: UUID],
                              globallyFreeLots: [ConfirmedStockLot], unresolvedFoods: Set<UUID>,
                              profile: MealPreferenceProfile?, foodEvidence: [UUID: MealEligibilityEvidence] = [:],
                              firstLotID: UUID? = nil, projectRemainder: Bool = false) throws -> Review {
        try recipe.validate()
        try profile?.settings.validate()
        var eligibility = MealEligibilityPolicy.evaluate(profile: profile, template: recipe)
        guard eligibility.eligible else {
            return Review(recipe: recipe, preferenceRevision: profile?.revision, eligibility: eligibility, ingredients: [], useFirstLotIDs: [], batchUse: nil, stockAfterMeal: nil)
        }
        let ingredientIDs = Set(recipe.ingredients.map(\.id))
        guard Set(reviewedFoods.keys).isSubset(of: ingredientIDs) else { throw DinnerPlanningError.stalePreview }
        let needs = recipe.ingredients.compactMap { ingredient -> StockNeed? in
            guard let foodID = reviewedFoods[ingredient.id], let amount = ingredient.quantity else { return nil }
            return StockNeed(id: ingredient.id, foodID: foodID, name: ingredient.name, amount: amount, priority: .required)
        }
        let matchedFoods = Set(recipe.ingredients.filter { $0.checkedWithoutAmount != true }.compactMap { reviewedFoods[$0.id] })
        let lots = globallyFreeLots.filter { matchedFoods.contains($0.foodID) }
        // A reviewed identity still has to respect exclusions on the recipe and
        // ingredient. Use the same product-label check as the shopping ledger.
        let labelsByFood = Dictionary(grouping: lots, by: \.foodID)
        for ingredient in recipe.ingredients where ingredient.checkedWithoutAmount != true {
            guard let foodID = reviewedFoods[ingredient.id] else { continue }
            let lotsForFood = labelsByFood[foodID] ?? []
            for lot in lotsForFood {
                do {
                    try permittedProduct(lot.name, exclusions: recipe.exclusions + ingredient.exclusions)
                } catch LedgerError.excludedIngredient(let term) {
                    eligibility.blocked.append(.excluded(term))
                }
            }
        }
        for (foodID, foodLots) in labelsByFood {
            let evidence = foodEvidence[foodID]
            try evidence?.validate()
            let food = MealEligibilityPolicy.evaluateFood(profile: profile, labels: foodLots.map(\.name), evidence: evidence)
            for issue in food.blocked where !eligibility.blocked.contains(issue) { eligibility.blocked.append(issue) }
            for issue in food.unresolved where !eligibility.unresolved.contains(issue) { eligibility.unresolved.append(issue) }
            for issue in food.softDifferences where !eligibility.softDifferences.contains(issue) { eligibility.softDifferences.append(issue) }
        }
        guard eligibility.eligible else {
            return Review(recipe: recipe, preferenceRevision: profile?.revision, eligibility: eligibility, ingredients: [], useFirstLotIDs: [], batchUse: nil, stockAfterMeal: nil)
        }
        let allocation = try ConfirmedStockAllocator.allocate(lots: lots, needs: needs, firstLotID: firstLotID)
        let demandByID = Dictionary(uniqueKeysWithValues: allocation.demands.map { ($0.id, $0) })
        let lotsByID = Dictionary(uniqueKeysWithValues: lots.map { ($0.id, $0) })
        let byIngredient = Dictionary(uniqueKeysWithValues: recipe.ingredients.map { ($0.id, $0) })
        // A mismatched allocation may have displaced a second need for the same
        // food. Hold every affected need for review before reporting any deficit.
        let countChecks = Set(allocation.allocations.compactMap { edge -> UUID? in
            guard edge.amount > .zero, let need = byIngredient[edge.needID], let lot = lotsByID[edge.lotID],
                  need.quantity?.unit == .count || lot.usable.unit == .count else { return nil }
            let supply = GroceryCountMeasure(quantity: lot.usable, literal: lot.usable.originalLiteral, name: lot.name)
            return need.groceryCountMeasure.agrees(with: supply) ? nil : edge.foodID
        })
        let reviews = recipe.ingredients.map { ingredient in
            let food = ingredient.checkedWithoutAmount == true ? nil : reviewedFoods[ingredient.id]
            let countCheck = food.map(countChecks.contains) ?? false
            return IngredientReview(ingredient: ingredient, foodID: food, coverage: demandByID[ingredient.id],
                                    hasUnresolvedStock: countCheck || (food.map(unresolvedFoods.contains) ?? false),
                                    needsShoppingCountReview: countCheck)
        }
        let useFirst = Set(lots.filter { $0.useFirst == true }.map(\.id))
        let supported = Set(reviews.filter { !$0.hasUnresolvedStock && $0.coverage?.issues.isEmpty == true }.map(\.id))
        let used = Set(allocation.allocations.filter { $0.amount > .zero && supported.contains($0.needID) }.map(\.lotID))
        guard let firstLotID, used.contains(firstLotID), let lot = lots.first(where: { $0.id == firstLotID }) else {
            return Review(recipe: recipe, preferenceRevision: profile?.revision, eligibility: eligibility, ingredients: reviews,
                          useFirstLotIDs: useFirst.intersection(used), batchUse: nil, stockAfterMeal: nil)
        }
        let balances = Dictionary(uniqueKeysWithValues: allocation.remainingLots.map { ($0.lotID, $0) })
        func residual(_ lot: ConfirmedStockLot) throws -> Quantity? {
            guard let balance = balances[lot.id], balance.issues.isEmpty else { return nil }
            let normalized = Quantity(amount: balance.remainingUnallocated, unit: balance.unit,
                                      originalLiteral: balance.remainingUnallocated.description)
            guard let amount = try normalized.converted(to: lot.usable.unit, using: lot.usable.confirmedConversion) else { return nil }
            return lot.usable.projectedBalance(amount, named: lot.name)
        }
        let batchUse = try residual(lot).map { remaining in
            let amount = try lot.usable.amount.subtracting(remaining.amount)
            return BatchUse(lotID: firstLotID,
                used: lot.usable.projectedBalance(amount, named: lot.name),
                remaining: remaining)
        }
        var result = Review(recipe: recipe, preferenceRevision: profile?.revision, eligibility: eligibility, ingredients: reviews,
                            useFirstLotIDs: useFirst.intersection(used), batchUse: batchUse, stockAfterMeal: nil)
        if projectRemainder && result.canProjectRemainder {
            result.stockAfterMeal = try globallyFreeLots.compactMap { original in
                guard used.contains(original.id) else { return original }
                guard let quantity = try residual(original) else { throw DinnerPlanningError.stalePreview }
                guard quantity.amount > .zero else { return nil }
                return ConfirmedStockLot(id: original.id, foodID: original.foodID, name: original.name,
                    usable: quantity, confirmedAt: original.confirmedAt, source: original.source, useFirst: original.useFirst == true)
            }
        }
        return result
    }

    /// Use the library order for ties. Unknown effort sorts after reviewed effort.
    public static func ranked(_ reviews: [Review], feedback: [MealFeedbackSource: MealFeedbackSignal] = [:]) -> [Review] {
        ranked(reviews, preferenceScores: feedback.mapValues(\.score))
    }

    /// Private preferences only break feasible ties. The caller supplies reviewed
    /// recipe editions, never a preference for an ingredient or stock allocation.
    public static func ranked(_ reviews: [Review], preferenceScores: [MealFeedbackSource: Double]) -> [Review] {
        // Compute ingredient counts once for both sorting and feedback ties.
        struct Score {
            let review: Review
            let index: Int
            let covered: Int
            let measuredCount: Int
            let measuredCovered: Bool
            let feasible: Bool
        }
        let scored = reviews.enumerated().compactMap { entry -> Score? in
            let review = entry.element
            guard review.eligibility.eligible, review.hasConfirmedPantryFood else { return nil }
            var covered = 0, measured = 0
            var allMeasuredCovered = true, feasible = true
            for row in review.ingredients {
                let hasEnough = row.covered
                if hasEnough { covered += 1 }
                guard row.ingredient.checkedWithoutAmount != true else { continue }
                measured += 1
                if !hasEnough { allMeasuredCovered = false }
                if row.hasUnresolvedStock || row.ingredient.quantity == nil || row.coverage?.issues.isEmpty == false {
                    feasible = false
                }
            }
            return Score(review: review, index: entry.offset, covered: covered, measuredCount: max(1, measured),
                         measuredCovered: measured > 0 && allMeasuredCovered, feasible: feasible)
        }
        let ordered = scored.sorted { lhs, rhs in
            let left = lhs.review, right = rhs.review
            if left.useFirstLotIDs.isEmpty != right.useFirstLotIDs.isEmpty { return !left.useFirstLotIDs.isEmpty }
            if lhs.measuredCovered != rhs.measuredCovered { return lhs.measuredCovered }
            // Compare proportions without rounding or favoring recipes with more rows.
            let leftCoverage = lhs.covered * rhs.measuredCount
            let rightCoverage = rhs.covered * lhs.measuredCount
            if leftCoverage != rightCoverage { return leftCoverage > rightCoverage }
            if left.eligibility.softDifferences.count != right.eligibility.softDifferences.count {
                return left.eligibility.softDifferences.count < right.eligibility.softDifferences.count
            }
            let leftEffort = left.recipe.eligibilityEvidence?.effort?.rank ?? Int.max
            let rightEffort = right.recipe.eligibilityEvidence?.effort?.rank ?? Int.max
            if leftEffort != rightEffort { return leftEffort < rightEffort }
            return lhs.index < rhs.index
        }
        guard !preferenceScores.isEmpty else { return ordered.map(\.review) }

        // Only recipes with the same supply, preference and effort evidence can change order.
        func canTie(_ a: Score, _ b: Score) -> Bool {
            a.review.useFirstLotIDs.isEmpty == b.review.useFirstLotIDs.isEmpty &&
                a.measuredCovered == b.measuredCovered &&
                a.covered * b.measuredCount == b.covered * a.measuredCount &&
                a.review.eligibility.softDifferences.count == b.review.eligibility.softDifferences.count &&
                a.review.recipe.eligibilityEvidence?.effort == b.review.recipe.eligibilityEvidence?.effort
        }
        var result: [Review] = []
        var start = 0
        while start < ordered.count {
            let first = ordered[start]
            var end = start + 1
            if first.feasible {
                while end < ordered.count && ordered[end].feasible && canTie(first, ordered[end]) { end += 1 }
            }
            var group = ordered[start..<end].map { row in
                (review: row.review, index: row.index,
                 signal: preferenceScores[.recipe(id: row.review.id, revision: row.review.recipe.revision)])
            }.sorted { a, b in
                let left = a.signal ?? 0, right = b.signal ?? 0
                return left == right ? a.index < b.index : left > right
            }
            // Keep an untried meal in the first two of an otherwise equivalent group.
            if let unseen = group.firstIndex(where: { $0.signal == nil }), unseen > 1 {
                let discovery = group.remove(at: unseen)
                group.insert(discovery, at: 1)
            }
            result.append(contentsOf: group.map(\.review))
            start = end
        }
        return result
    }
}
