import Foundation
import CoreDomain

extension TonightMealModel {
    enum PantryIdeaReadiness: Int {
        case ready, missingOne, needsReview, missingSeveral
    }

    struct PantryIdea: Identifiable, Equatable {
        let review: PantryMealMatcher.Review
        let readiness: PantryIdeaReadiness
        let missingIngredients: [PantryMealMatcher.IngredientReview]
        let uncertainIngredients: [PantryMealMatcher.IngredientReview]
        let suggestedMatchCount: Int
        let hasKitchenLead: Bool
        let needsThawCheck: Bool
        let needsEquipmentCheck: Bool
        let needsMethod: Bool
        var id: UUID { review.id }
    }

    /// Keep browse-only results available for a deliberately opened recipe or a bookmark.
    var recommendedPantryIdeas: [PantryIdea] {
        pantryIdeas.filter(\.hasKitchenLead)
    }

    func rankPantryIdeas(_ reviews: [PantryMealMatcher.Review], input: Input) -> [PantryIdea] {
        if batch != nil && selectedLot == nil { return [] }
        let frozenFoods = Set(input.freeLots.filter { $0.source == .freezer }.map(\.foodID))
        var ideas: [PantryIdea] = []
        for review in reviews where review.eligibility.blocked.isEmpty {
            var missing: [PantryMealMatcher.IngredientReview] = []
            var uncertain: [PantryMealMatcher.IngredientReview] = []
            var suggestedCount = 0
            var suggestedBatch = false
            for row in review.numericIngredients where !row.covered {
                if isConfirmedAbsent(recipeID: review.id, ingredientID: row.id) {
                    missing.append(row)
                } else if let foodID = row.foodID {
                    if !input.partiallyUncountedFoods.contains(foodID),
                       let shortage = Self.missingQuantity(row), shortage.amount > .zero {
                        missing.append(row)
                    } else {
                        uncertain.append(row)
                    }
                } else {
                    uncertain.append(row)
                    let possible = suggestedFoods(for: row.ingredient, in: review.recipe)
                    if !possible.isEmpty { suggestedCount += 1 }
                    if let selectedLot, possible.contains(where: { $0.id == selectedLot.foodID }) { suggestedBatch = true }
                }
            }

            // A focused batch is a filter, including plausible links the cook can
            // review. An unrelated dish must never pose as a use for that lot.
            if let selectedLot, review.batchUse?.lotID != selectedLot.id && !suggestedBatch &&
                !review.ingredients.contains(where: { $0.foodID == selectedLot.foodID }) { continue }

            // A frozen ingredient needs a preparation check until the method records its usable form.
            let frozenRows = review.ingredients.filter { $0.hasConfirmedStock && $0.foodID.map(frozenFoods.contains) == true }
            var needsThawCheck = false
            if !frozenRows.isEmpty {
                let otherLots = input.freeLots.filter { $0.source != .freezer }
                let unfrozen = try? evaluate([review.recipe], lots: otherLots, input: input).first
                needsThawCheck = frozenRows.contains { row in
                    let other = unfrozen?.ingredients.first { $0.id == row.id }
                    return other?.coverage?.allocated != row.coverage?.allocated || other?.hasUnresolvedStock != false
                }
            }
            let steps = review.recipe.recipeSteps ?? []
            let hasMethod = !steps.isEmpty && steps.allSatisfy {
                !$0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let knownEquipment = review.recipe.eligibilityEvidence?.requiredAppliances != nil && !requiresEquipmentCheck(for: review.recipe)
            let hasKitchenLead = review.hasConfirmedPantryFood ||
                uncertain.contains { $0.foodID != nil } ||
                (review.ingredients.isEmpty && review.recipe.ingredients.contains {
                    matches[review.id]?[$0.id] != nil
                })
            let readiness: PantryIdeaReadiness
            if !review.eligibility.eligible || !uncertain.isEmpty || !knownEquipment || !hasMethod || needsThawCheck {
                readiness = .needsReview
            } else if !missing.isEmpty {
                readiness = missing.count == 1 ? .missingOne : .missingSeveral
            } else if review.measuredIngredientsCovered && review.canChooseUsingPantry {
                readiness = .ready
            } else {
                readiness = .needsReview
            }
            ideas.append(.init(review: review, readiness: readiness, missingIngredients: missing,
                               uncertainIngredients: uncertain, suggestedMatchCount: suggestedCount,
                               hasKitchenLead: hasKitchenLead, needsThawCheck: needsThawCheck,
                               needsEquipmentCheck: !knownEquipment, needsMethod: !hasMethod))
        }
        let feedback = input.feedbackOwner.map { input.workspace.mealFeedbackSignals(owner: $0, at: Date()) } ?? [:]
        let ordered: [PantryMealMatcher.Review]
        if let selectedLot {
            ordered = DinnerLibraryPairings.usingBatch(selectedLot.id, reviews: reviews, feedback: feedback)
        } else {
            ordered = PantryMealMatcher.ranked(reviews, feedback: feedback)
        }
        let rank = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, $0.offset) })
        let sorted = ideas.sorted { left, right in
            if batch == nil, left.readiness != right.readiness { return left.readiness.rawValue < right.readiness.rawValue }
            // The stock ranker only ranks confirmed matches. When neither has
            // one, prefer the dish with more actual pantry names to review.
            switch (rank[left.id], rank[right.id]) {
            case let (first?, second?): return first < second
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                if left.suggestedMatchCount != right.suggestedMatchCount { return left.suggestedMatchCount > right.suggestedMatchCount }
                if left.uncertainIngredients.count != right.uncertainIngredients.count { return left.uncertainIngredients.count < right.uncertainIngredients.count }
                return left.id.uuidString < right.id.uuidString
            }
        }
        // When a cook has several versions with the same display name, show other
        // dishes with the same readiness before those alternates.
        guard batch == nil else { return sorted }
        return [PantryIdeaReadiness.ready, .missingOne, .needsReview, .missingSeveral].flatMap { group in
            var seen = Set<String>(), unique: [PantryIdea] = [], alternates: [PantryIdea] = []
            for idea in sorted where idea.readiness == group {
                let title = idea.review.recipe.title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if seen.insert(title).inserted { unique.append(idea) } else { alternates.append(idea) }
            }
            return unique + alternates
        }
    }
}
