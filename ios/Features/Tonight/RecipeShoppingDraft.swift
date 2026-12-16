import Foundation
import CoreDomain

func recipeShopText(_ key: String, _ args: CVarArg...) -> String {
    let format = String(localized: String.LocalizationValue(key), table: "RecipeShopping")
    return args.isEmpty ? format : String(format: format, locale: .current, arguments: args)
}

@MainActor struct RecipeShoppingDraft {
    let original: MealTemplate
    let saved: Bool
    let destination: ShoppingLedger
    let input: TonightMealModel.Input?
    let ledgerRevision: Int64
    let generation: UUID
    let createsList: Bool
    var servings: Rational
    var skipped: Set<UUID>
    var alreadyListed = Set<UUID>()
    var omitted: Set<UUID> { skipped.union(servings == original.servings ? alreadyListed : []) }
    var matches = [UUID: UUID]()
    var packs = [UUID: TonightPurchaseEstimate.ReviewedPack]()

    init(recipe: MealTemplate, saved: Bool, destination: ShoppingLedger?, input: TonightMealModel.Input?,
         ledgerRevision: Int64, generation: UUID) {
        original = recipe
        self.saved = saved
        self.destination = destination ?? ShoppingLedger(title: recipe.title)
        self.input = input
        self.ledgerRevision = ledgerRevision
        self.generation = generation
        createsList = destination == nil
        servings = recipe.servings
        skipped = Set(recipe.ingredients.filter(\.suggestedShoppingExtra).map(\.id))
    }

    mutating func select(_ food: UUID?, for ingredient: UUID) {
        alreadyListed.remove(ingredient)
        matches[ingredient] = food
        skipped.remove(ingredient)
    }

    mutating func skip(_ ingredient: UUID) {
        alreadyListed.remove(ingredient)
        matches[ingredient] = nil
        skipped.insert(ingredient)
    }

    func plan(workspace: LedgerWorkspace) throws -> RecipeShoppingPlan {
        let skipped = omitted
        let portions = try RecipeShoppingPlan.portions(original, servings: servings, skipping: skipped)
        let profile = workspace.dinnerPlanning.privateMealPreferences
        let review: PantryMealMatcher.Review
        if let input {
            guard input.workspace == workspace,
                  Set(matches.values).isSubset(of: Set(input.foods.map(\.id))) else { throw DinnerPlanningError.stalePreview }
            review = try DinnerShoppingCheck.reviewProducts(recipe: portions, matches: matches, input: input, profile: profile)
        } else {
            guard matches.isEmpty else { throw DinnerPlanningError.stalePreview }
            review = try PantryMealMatcher.review(recipe: portions, reviewedFoods: [:], globallyFreeLots: [],
                                                   unresolvedFoods: [], profile: profile)
        }
        guard review.eligibility.eligible else { throw DinnerPlanningError.reviewRequired("mealPreferences") }
        return try RecipeShoppingPlan(original: original, saved: saved, match: review, skipping: skipped,
                                      basis: matches.isEmpty ? nil : input?.basis)
    }

    func estimate(for plan: RecipeShoppingPlan, workspace: LedgerWorkspace, ledgerID: UUID, now: Date) throws -> TonightPurchaseEstimate {
        var projected = workspace
        if createsList { projected.shops.append(destination) }
        return try TonightPurchaseEstimate.estimate(plan.match, workspace: projected, workspaceID: ledgerID,
                                                    shopID: destination.id, at: now, reviewedPacks: packs)
    }

    func proposal(for plan: RecipeShoppingPlan, workspace: LedgerWorkspace, access: DinnerAccessContext,
                  phase: BasketPhase, now: Date) throws -> SavedDinnerReview {
        try SavedDinnerReview(recipe: original, action: .groceries(Set(plan.missing.map(\.id))), workspace: workspace,
                              access: access, phase: phase, at: now, newList: createsList ? destination : nil, shopping: plan)
    }
}
