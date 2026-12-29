import CoreDomain
import Foundation

/// Voluntary ordering only. Never modifies bookmarks, meal feedback, the
/// eligibility profile or the evidence used to choose and cook a recipe.
struct DinnerTaste: Codable, Equatable {
    static let maximumBytes = 262_144
    let scope: TonightProductMemory.Scope
    private(set) var revision: UUID?
    private(set) var useSavedChoices = true
    private(set) var lessOften: [UUID: String] = [:]

    init(scope: TonightProductMemory.Scope) { self.scope = scope }

    enum Change {
        case less(UUID, digest: String)
        case restore(UUID, digest: String)
        case reset
        case useSaved
    }

    func validate(for origin: TonightProductMemory.Scope) throws {
        guard scope == origin, lessOften.count <= 2000,
              lessOften.values.allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) }) else {
            throw TonightMealModel.Failure.unavailable
        }
    }

    func applying(_ change: Change) throws -> Self {
        var next = self
        switch change {
        case let .less(id, digest): next.lessOften[id] = digest
        case let .restore(id, digest):
            guard lessOften[id] == digest else { throw TonightMealModel.Failure.stale }
            next.lessOften.removeValue(forKey: id)
        case .reset:
            next.lessOften = [:]
            next.useSavedChoices = false
        case .useSaved:
            next.useSavedChoices = true
        }
        try next.validate(for: scope)
        next.revision = UUID()
        return next
    }
}

extension TonightMealModel {
    enum TasteReason: Equatable {
        case lessOften, bookmarked, pinned, liked, effort
    }

    enum IdeaFilter: CaseIterable, Hashable {
        case all, useFirst, different, noShopping, quick

        func includes(_ idea: PantryIdea) -> Bool {
            if self == .all { return true }
            let review = idea.review
            guard review.eligibility.eligible else { return false }
            switch self {
            case .all: return true
            case .useFirst: return !review.useFirstLotIDs.isEmpty && review.hasConfirmedPantryFood
            case .different: return !idea.hasPersonalHistory
            case .noShopping:
                return idea.readiness == .ready && !review.hasHandCheckedIngredients && review.allIngredientsCovered
            case .quick:
                guard let minutes = review.recipe.leadTimeMinutes else { return false }
                return (1...20).contains(minutes) && !idea.needsMethod && !idea.needsThawCheck
            }
        }
    }

    /// A recent explicit reaction wins over a bookmark. Nothing accumulates
    /// across repeated saves. A reset stops using both without deleting either.
    func tasteScores(for ideas: inout [PantryIdea], input: Input) -> [MealFeedbackSource: Double] {
        // A failed read could conceal a reset. Fall back to neutral pantry
        // order until we can verify this adult's current choices.
        guard let owner = input.feedbackOwner, let taste = input.dinnerTaste,
              taste.scope.owner == owner, taste.scope.pantry == input.basis.originID else { return [:] }
        let workspace = input.workspace
        let feedback = workspace.mealFeedbackSignals(owner: owner, at: Date())
        let bookmarks = Set(workspace.catalogRecipeBookmarks.filter { $0.owner == owner })
        let pins = Set(workspace.cookSoonPins.filter { $0.owner == owner }.map(\.recipe))
        var scores: [MealFeedbackSource: Double] = [:]
        for i in ideas.indices where ideas[i].review.eligibility.eligible {
            let recipe = ideas[i].review.recipe
            let key = MealFeedbackSource.recipe(id: recipe.id, revision: recipe.revision)
            let saved = bookmarks.contains(.init(owner: owner, recipeID: recipe.id, revision: recipe.revision)) && isBundledRecipe(recipe)
            let pinned = pins.contains(.reviewed(recipe.id)) && !isBundledRecipe(recipe)
            let reaction = feedback[key]?.score
            ideas[i].hasPersonalHistory = saved || pinned || reaction != nil
            if let digest = taste.lessOften[recipe.id], (try? bindingDigest(recipe)) == digest {
                ideas[i].tasteReason = .lessOften
                ideas[i].hasPersonalHistory = true
                scores[key] = -2
            } else if taste.useSavedChoices {
                if let reaction, reaction != 0 {
                    ideas[i].tasteReason = reaction > 0 ? .liked : .effort
                    scores[key] = reaction
                } else if pinned || saved {
                    ideas[i].tasteReason = pinned ? .pinned : .bookmarked
                    scores[key] = 0.5
                }
            }
        }
        return scores
    }
}
