import Foundation
import CoreDomain

extension TonightMealModel {
    enum PantryIdeaReadiness: Int {
        case ready, needsReview, missingOne, missingSeveral
    }

    struct PantryIdea: Identifiable, Equatable {
        let review: PantryMealMatcher.Review
        let readiness: PantryIdeaReadiness
        let missingIngredients: [PantryMealMatcher.IngredientReview]
        let uncertainIngredients: [PantryMealMatcher.IngredientReview]
        let suggestedMatchCount: Int
        var id: UUID { review.id }
    }

    func rankPantryIdeas(_ reviews: [PantryMealMatcher.Review], input: Input) -> [PantryIdea] {
        if batch != nil && selectedLot == nil { return [] }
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

            let readiness: PantryIdeaReadiness
            if !review.eligibility.eligible || !uncertain.isEmpty {
                readiness = .needsReview
            } else if !missing.isEmpty {
                readiness = missing.count == 1 ? .missingOne : .missingSeveral
            } else if review.measuredIngredientsCovered && review.canChooseUsingPantry &&
                review.recipe.eligibilityEvidence?.requiredAppliances != nil && !requiresEquipmentCheck(for: review.recipe) {
                readiness = .ready
            } else {
                readiness = .needsReview
            }
            ideas.append(.init(review: review, readiness: readiness, missingIngredients: missing,
                               uncertainIngredients: uncertain, suggestedMatchCount: suggestedCount))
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
            case (nil, nil): return left.suggestedMatchCount > right.suggestedMatchCount
            }
        }
        // When a cook has several versions with the same display name, show other
        // dishes with the same readiness before those alternates.
        guard batch == nil else { return sorted }
        return [PantryIdeaReadiness.ready, .needsReview, .missingOne, .missingSeveral].flatMap { group in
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
