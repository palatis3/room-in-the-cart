import CoreDomain
import Foundation

extension TonightMealModel {
    struct QuickDinner: Identifiable, Equatable {
        enum Action: Equatable {
            case cook
            case recount(InventoryLot, MealIngredient)
            case confirm(links: [UUID: UUID], equipment: [String])
        }
        let idea: PantryIdea
        let source: DinnerPlanningSource
        let action: Action
        var recipe: MealTemplate { idea.review.recipe }
        var id: UUID { recipe.id }
    }

    /// Alternatives share the same unreserved balance. They are never a two-meal plan.
    /// Preserve the pantry rank within each group, keeping checks behind confirmed dinners.
    func quickDinners(hasPaidTools: Bool) -> [QuickDinner] {
        guard batch == nil, !busy, !failed, let input else { return [] }
        var ready: [QuickDinner] = [], checks: [QuickDinner] = []
        var count: QuickDinner?
        var titles = Set<String>()
        for idea in discoveryIdeas {
            let review = idea.review, recipe = review.recipe
            let title = Food.nameKey(recipe.title)
            guard !titles.contains(title), let minutes = recipe.leadTimeMinutes, (1...15).contains(minutes),
                  review.eligibility.eligible, !review.hasHandCheckedIngredients,
                  recipe.eligibilityEvidence?.requiredAppliances != nil,
                  !idea.needsMethod, !idea.needsThawCheck, idea.missingIngredients.isEmpty,
                  let source = try? DinnerPlanningSource(recipe: recipe, workspace: input.workspace, hasPaidTools: hasPaidTools,
                      catalog: isBundledRecipe(recipe) ? DinnerPatternCatalog.patterns : nil) else { continue }
            if idea.readiness == .ready, review.allIngredientsCovered, canPlanFromPantry(review) {
                ready.append(.init(idea: idea, source: source, action: .cook))
                titles.insert(title)
                if ready.count == 2 { return ready }
            } else if let action = quickDinnerCheck(idea, input: input) {
                let option = QuickDinner(idea: idea, source: source, action: action)
                if case .recount = action {
                    if count == nil { count = option }
                } else if checks.count < 2 {
                    checks.append(option)
                }
            }
        }
        // A single uncertain count deserves one specific question.
        if let count { return ready + [count] }
        for option in checks where ready.count < 2 && titles.insert(Food.nameKey(option.recipe.title)).inserted {
            ready.append(option)
        }
        return ready
    }

    /// Unreviewed names can prompt a confirmation, never a stock allocation. Only
    /// confirmSuggestions and the normal pantry ranker can move them to .cook.
    private func quickDinnerCheck(_ idea: PantryIdea, input: Input) -> QuickDinner.Action? {
        let recipe = idea.review.recipe
        var links: [UUID: UUID] = [:]
        var count: (InventoryLot, MealIngredient)?
        for row in idea.uncertainIngredients {
            let line = row.ingredient
            guard let required = line.quantity, required.amount > .zero, !row.needsShoppingCountReview,
                  case let .food(id, _, reserved, availability) = idea.evidenceByIngredient[line.id],
                  !input.confirmedZeroFoods.contains(id) else { return nil }
            if row.foodID == nil {
                guard suggestedFoods(for: line, in: recipe).map(\.id) == [id],
                      candidateFoods(for: line, in: recipe).map(\.id) == [id] else { return nil }
                links[line.id] = id
            }
            if row.foodID == nil, case .measured = availability {
                // Skip exact-name suggestions that cannot possibly supply this line.
                // Only the matcher can allocate repeated needs or verify a count measure.
                var amount = Rational.zero
                for lot in input.freeLots where lot.foodID == id && lot.source != .freezer {
                    guard let available = try? lot.usable.converted(to: required.unit),
                          let sum = try? amount.adding(available) else { continue }
                    amount = sum
                }
                if amount >= required.amount { continue }
            }
            let unknown = recountLots(for: id, in: input.reviewLots)
            guard !reserved, count == nil, unknown.count == 1, let lot = unknown.first,
                  lot.location != .freezer, lot.unit.dimension == required.unit.dimension,
                  idea.review.ingredients.filter({ $0.foodID == id }).count <= 1 else { return nil }
            count = (lot, line)
        }
        let equipment = requiresEquipmentCheck(for: recipe) ? recipe.eligibilityEvidence?.requiredAppliances ?? [] : []
        if !links.isEmpty || !equipment.isEmpty { return .confirm(links: links, equipment: equipment) }
        guard let (lot, ingredient) = count, idea.uncertainIngredients.count == 1,
              idea.review.ingredients.allSatisfy({ $0.covered || $0.id == ingredient.id }) else { return nil }
        return .recount(lot, ingredient)
    }

    func confirmQuickDinner(_ option: QuickDinner, hasPaidTools: Bool) throws {
        guard case let .confirm(links, equipment) = option.action,
              quickDinners(hasPaidTools: hasPaidTools).contains(option) else { throw Failure.stale }
        if !links.isEmpty { try confirmSuggestions(links, for: option.recipe) }
        if !equipment.isEmpty { try confirmEquipment(for: option.recipe) }
    }

    func canStartQuickDinner(_ option: QuickDinner, from original: Input, hasPaidTools: Bool) -> Bool {
        option.action == .cook && input == original && quickDinners(hasPaidTools: hasPaidTools).contains(option)
    }
}
