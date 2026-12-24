import Foundation
import CoreDomain

extension TonightMealModel {
    func onePackPlanner(workspaceID: UUID, hasPaidTools: Bool) -> OnePackPlanner? {
        guard batch == nil, !busy, !failed, let input else { return nil }
        var groups: [OnePackPlanner.Group] = []
        var indices: [OnePackPlanner.Key: Int] = [:]
        for idea in pantryIdeas {
            let review = idea.review, recipe = review.recipe
            guard idea.readiness == .missingOne, let gap = idea.missingIngredients.first,
                  review.canChooseUsingPantry, !review.hasHandCheckedIngredients,
                  let amount = gap.ingredient.quantity, amount.amount > .zero else { continue }
            let bundled = isBundledRecipe(recipe)
            guard (try? DinnerPlanningSource(recipe: recipe, workspace: input.workspace, hasPaidTools: hasPaidTools,
                                             catalog: bundled ? DinnerPatternCatalog.patterns : nil)) != nil else { continue }
            let key: OnePackPlanner.Key
            let name: String
            if let food = gap.foodID, let product = input.foods.first(where: { $0.id == food }) {
                guard !input.partiallyUncountedFoods.contains(food), !input.unresolvedFoods.contains(food) else { continue }
                key = .product(food)
                name = product.name
            } else {
                guard isConfirmedAbsent(recipeID: recipe.id, ingredientID: gap.id) else { continue }
                name = gap.ingredient.name
                key = .absent(name, amount.unit.dimension)
            }
            let dish = OnePackPlanner.Dish(review: review, gap: gap, bundled: bundled)
            if let index = indices[key] {
                groups[index].dishes.append(dish)
            } else {
                indices[key] = groups.count
                groups.append(.init(id: key, name: name, unit: amount.unit, dishes: [dish]))
            }
        }
        return OnePackPlanner(workspace: input.workspace, workspaceID: workspaceID, freeLots: input.freeLots,
                              foodEvidence: foodEvidence, groups: groups, pantryID: input.basis.originID)
    }
}
