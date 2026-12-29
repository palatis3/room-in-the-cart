import Foundation
import CoreDomain

extension TonightMealModel {
    enum PantryIdeaReadiness: Int {
        case ready, missingOne, needsReview, missingSeveral
    }

    /// A spelling suggestion is not an allocation. Only the exact food's live,
    /// globally free lots can describe its balance, independent of any hold.
    enum PantryMatchEvidence: Equatable {
        enum Availability: Equatable {
            case unknown, noneFree
            case measured(batches: [Quantity], partiallyUncounted: Bool)
        }

        case ambiguous
        case food(id: UUID, name: String, reserved: Bool, availability: Availability)

        var hasReservation: Bool {
            if case .food(_, _, true, _) = self { return true }
            return false
        }
    }

    struct PantryIdea: Identifiable, Equatable {
        let review: PantryMealMatcher.Review
        let readiness: PantryIdeaReadiness
        let missingIngredients: [PantryMealMatcher.IngredientReview]
        let uncertainIngredients: [PantryMealMatcher.IngredientReview]
        let suggestedMatchCount: Int
        let candidateNames: [String]
        let evidenceByIngredient: [UUID: PantryMatchEvidence]
        let hasKitchenLead: Bool
        let needsThawCheck: Bool
        let needsEquipmentCheck: Bool
        let needsMethod: Bool
        var tasteReason: TasteReason?
        var hasPersonalHistory = false
        var id: UUID { review.id }
    }

    /// Keep browse-only results available for a deliberately opened recipe or a bookmark.
    var recommendedPantryIdeas: [PantryIdea] {
        pantryIdeas.filter(\.hasKitchenLead)
    }

    /// The first screen and the shelf use this same ordered projection. Keep browse-only
    /// recipes available for explicit browsing, and keep all tentative links out of the allocator.
    var discoveryIdeas: [PantryIdea] {
        pantryIdeas.filter { $0.hasKitchenLead || !$0.candidateNames.isEmpty }
    }

    var focusedReviewLot: InventoryLot? {
        guard let batch, let input, batch.originID == input.basis.originID else { return nil }
        return input.reviewLots.first { lot in
            guard lot.id == batch.lotID, !input.confirmedZeroFoods.contains(lot.foodID) else { return false }
            return selectedLot != nil || (lot.count.quantity == nil && !input.reservedFoods.contains(lot.foodID))
        }
    }

    /// A portion note is independent of stock allocation. Only offer live, usable or
    /// genuinely uncounted batches, and never conflate identically named products.
    func portionLots(for ingredient: MealIngredient, in idea: PantryIdea) -> [InventoryLot] {
        guard let input, idea.review.eligibility.eligible, let required = ingredient.quantity,
              let row = idea.review.numericIngredients.first(where: { $0.ingredient == ingredient }),
              !isConfirmedAbsent(recipeID: idea.id, ingredientID: ingredient.id) else { return [] }
        let recipe = idea.review.recipe
        let foods = row.foodID.map { [$0] } ?? candidateFoods(for: ingredient, in: recipe).map(\.id)
        let distinct = Set(foods).subtracting(input.foods.filter {
            foods.contains($0.id) && !canLinkGroupedFood($0, to: ingredient, in: recipe)
        }.map(\.id))
        let exact = Set(suggestedFoods(for: ingredient, in: recipe).map(\.id))
        let focusFood = selectedLot?.foodID ?? focusedReviewLot?.foodID
        let focusedLine = focusFood.map(distinct.contains) == true
        return input.reviewLots.filter { lot in
            guard distinct.contains(lot.foodID), !input.reservedFoods.contains(lot.foodID),
                  !focusedLine || batch?.lotID == lot.id else { return false }
            if row.foodID == nil && !exact.contains(lot.foodID) { return true }
            return !row.covered && (lot.count.quantity == nil || lot.unit.dimension != required.unit.dimension ||
                row.needsShoppingCountReview || foods.count > 1) || lot.location == .freezer && idea.needsThawCheck
        }
    }

    func publicTokens(for idea: PantryIdea) -> Set<String> {
        guard let input, !failed, !busy, pantryIdeas.contains(idea), idea.review.eligibility.eligible,
              isBundledRecipe(idea.review.recipe) else { return [] }
        var tokens = Set<String>()
        for row in idea.review.numericIngredients {
            let candidates: [Food]
            if let foodID = row.foodID {
                candidates = input.foods.filter { $0.id == foodID }
            } else {
                candidates = candidateFoods(for: row.ingredient, in: idea.review.recipe)
            }
            for food in candidates where food.recordedNames.count <= 1 && !input.unresolvedFoods.contains(food.id) &&
                !input.confirmedZeroFoods.contains(food.id) && input.freeLots.contains(where: { $0.foodID == food.id && $0.usable.amount > .zero }) {
                guard let token = DinnerPatternCatalog.publicToken(for: food.name),
                      DinnerPatternCatalog.publicToken(for: row.ingredient.name) == token else { continue }
                tokens.insert(token)
            }
        }
        return tokens
    }

    func rankPantryIdeas(_ reviews: [PantryMealMatcher.Review], input: Input) -> [PantryIdea] {
        let focusFood = selectedLot?.foodID ?? focusedReviewLot?.foodID
        if batch != nil && focusFood == nil { return [] }
        let reviewable = Set(input.reviewLots.filter {
            $0.count.quantity == nil && !input.reservedFoods.contains($0.foodID)
        }.map(\.foodID)).union(input.freeLots.filter { $0.usable.amount > .zero }.map(\.foodID))
        let frozenFoods = Set(input.freeLots.filter { $0.source == .freezer }.map(\.foodID))
        let lots = Dictionary(grouping: input.freeLots, by: \.foodID)
        let evidence = Dictionary(uniqueKeysWithValues: input.foods.map { food in
            let amounts = lots[food.id, default: []].map(\.usable).filter { $0.amount > .zero }
            let partial = input.partiallyUncountedFoods.contains(food.id)
            let availability: PantryMatchEvidence.Availability
            if input.unresolvedFoods.contains(food.id) || (focusFood == food.id && selectedLot == nil) {
                availability = .unknown
            } else if !amounts.isEmpty {
                availability = .measured(batches: amounts, partiallyUncounted: partial)
            } else if !partial && input.confirmedZeroFoods.contains(food.id) {
                availability = .noneFree
            } else {
                availability = .unknown
            }
            return (food.id, PantryMatchEvidence.food(id: food.id, name: food.packLabel ?? food.name,
                reserved: input.reservedFoods.contains(food.id), availability: availability))
        })
        var ideas: [PantryIdea] = []
        for review in reviews where review.eligibility.blocked.isEmpty {
            var missing: [PantryMealMatcher.IngredientReview] = []
            var uncertain: [PantryMealMatcher.IngredientReview] = []
            var candidateNames: [String] = []
            var suggestedIDs = Set<UUID>()
            var suggestedBatch = false
            var byIngredient: [UUID: PantryMatchEvidence] = [:]
            for row in review.numericIngredients {
                if let id = row.foodID { byIngredient[row.id] = evidence[id] }
                guard !row.covered else { continue }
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
                    let possible = candidateFoods(for: row.ingredient, in: review.recipe)
                    if let first = possible.first {
                        let leads = possible.filter { reviewable.contains($0.id) && !input.confirmedZeroFoods.contains($0.id) }
                        if let lead = leads.first(where: { !suggestedIDs.contains($0.id) }) {
                            suggestedIDs.insert(lead.id)
                            candidateNames.append(leads.count == 1 ? lead.name : row.ingredient.name)
                        }
                        byIngredient[row.id] = possible.count == 1 && canLinkGroupedFood(first, to: row.ingredient, in: review.recipe)
                            ? evidence[first.id] : .ambiguous
                    }
                    if let focusFood, possible.contains(where: { $0.id == focusFood }) { suggestedBatch = true }
                }
            }

            // The domain suppresses allocation rows while ingredient or brand
            // restrictions remain unresolved. Retain only the overlap for review.
            if review.ingredients.isEmpty, !review.eligibility.unresolved.isEmpty {
                for ingredient in review.recipe.ingredients where ingredient.checkedWithoutAmount != true {
                    let possible = candidateFoods(for: ingredient, in: review.recipe)
                    let leads = possible.filter { reviewable.contains($0.id) && !input.confirmedZeroFoods.contains($0.id) }
                    if let lead = leads.first(where: { !suggestedIDs.contains($0.id) }) {
                        suggestedIDs.insert(lead.id)
                        candidateNames.append(ingredient.name)
                    }
                    if let focusFood, leads.contains(where: { $0.id == focusFood }) ||
                        matches[review.id]?[ingredient.id] == focusFood { suggestedBatch = true }
                }
            }

            // A focused batch is a filter, including plausible links the cook can
            // review. An unrelated dish must never pose as a use for that lot.
            if let focusFood, !suggestedBatch && !review.ingredients.contains(where: { $0.foodID == focusFood }) { continue }

            // A frozen ingredient needs a preparation check until the method records its usable form.
            let frozenRows = review.ingredients.filter { $0.hasConfirmedStock && $0.foodID.map(frozenFoods.contains) == true }
            var needsThawCheck = selectedLot?.source == .freezer && review.batchUse?.lotID == selectedLot?.id
            if !needsThawCheck && !frozenRows.isEmpty {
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
            if !usesFocusedBatch(review) || !review.eligibility.eligible || !uncertain.isEmpty || !knownEquipment || !hasMethod || needsThawCheck {
                readiness = .needsReview
            } else if !missing.isEmpty {
                readiness = missing.count == 1 ? .missingOne : .missingSeveral
            } else if review.measuredIngredientsCovered && review.canChooseUsingPantry {
                readiness = .ready
            } else {
                readiness = .needsReview
            }
            ideas.append(.init(review: review, readiness: readiness, missingIngredients: missing,
                               uncertainIngredients: uncertain, suggestedMatchCount: candidateNames.count, candidateNames: candidateNames,
                               evidenceByIngredient: byIngredient, hasKitchenLead: hasKitchenLead, needsThawCheck: needsThawCheck,
                               needsEquipmentCheck: !knownEquipment, needsMethod: !hasMethod))
        }
        let ordered: [PantryMealMatcher.Review]
        var scores: [MealFeedbackSource: Double] = [:]
        if let selectedLot {
            // Focused comparisons keep their existing batch and portion priority.
            let feedback = input.feedbackOwner.map { input.workspace.mealFeedbackSignals(owner: $0, at: Date()) } ?? [:]
            ordered = DinnerLibraryPairings.usingBatch(selectedLot.id, reviews: reviews, feedback: feedback)
        } else {
            scores = tasteScores(for: &ideas, input: input)
            ordered = PantryMealMatcher.ranked(reviews, preferenceScores: scores)
        }
        let rank = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element.id, $0.offset) })
        var sorted = ideas.sorted { left, right in
            if batch == nil, left.readiness != right.readiness { return left.readiness.rawValue < right.readiness.rawValue }
            // The stock ranker only ranks confirmed matches. When neither has
            // one, prefer the dish with more actual pantry names to review.
            switch (rank[left.id], rank[right.id]) {
            case let (first?, second?): return first < second
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                let lhs = left.suggestedMatchCount * max(1, right.review.numericIngredients.count)
                let rhs = right.suggestedMatchCount * max(1, left.review.numericIngredients.count)
                if lhs != rhs { return lhs > rhs }
                if left.suggestedMatchCount != right.suggestedMatchCount { return left.suggestedMatchCount > right.suggestedMatchCount }
                if left.uncertainIngredients.count != right.uncertainIngredients.count { return left.uncertainIngredients.count < right.uncertainIngredients.count }
                return left.id.uuidString < right.id.uuidString
            }
        }
        // When a cook has several versions with the same display name, show other
        // dishes with the same readiness before those alternates.
        guard batch == nil else { return sorted }
        // Tentative matches have no stock rank. Move only within equal sets
        // of review checks, without moving an unresolved recipe or granting
        // a name match any stock. Keep ordinary browsing order for all ties.
        if !scores.isEmpty {
            let tentative = sorted.indices.filter {
                rank[sorted[$0].id] == nil && sorted[$0].review.eligibility.eligible
            }
            for indices in Dictionary(grouping: tentative, by: { TentativeTie(sorted[$0]) }).values where indices.count > 1 {
                let group = indices.map { sorted[$0] }.sorted { lhs, rhs in
                    let left = scores[.recipe(id: lhs.id, revision: lhs.review.recipe.revision)] ?? 0
                    let right = scores[.recipe(id: rhs.id, revision: rhs.review.recipe.revision)] ?? 0
                    return left > right
                }
                for (index, idea) in zip(indices, group) { sorted[index] = idea }
            }
        }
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

private struct TentativeTie: Hashable {
    let readiness: Int
    let ingredients: Int
    let suggestions: Int
    let uncertain: Int
    let missing: Int
    let checks: [Bool]
    let softDifferences: Int
    let effort: String?

    init(_ idea: TonightMealModel.PantryIdea) {
        readiness = idea.readiness.rawValue
        ingredients = idea.review.numericIngredients.count
        suggestions = idea.suggestedMatchCount
        uncertain = idea.uncertainIngredients.count
        missing = idea.missingIngredients.count
        checks = [idea.hasKitchenLead, idea.needsThawCheck, idea.needsEquipmentCheck, idea.needsMethod]
        softDifferences = idea.review.eligibility.softDifferences.count
        effort = idea.review.recipe.eligibilityEvidence?.effort?.rawValue
    }
}
