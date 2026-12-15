import Foundation

/// Template IDs and accepted version IDs live in different namespaces.
public enum DinnerFavorite: Equatable, Sendable, Identifiable {
    case saved(MealTemplate)
    case accepted(AcceptedDinner)

    public var id: String {
        switch self {
        case .saved(let template): "template:" + template.id.uuidString
        case .accepted(let dinner): "accepted:" + dinner.id.uuidString
        }
    }
    public var template: MealTemplate {
        switch self {
        case .saved(let template): template
        case .accepted(let dinner): dinner.template
        }
    }
}

public extension LedgerWorkspace {
    /// Keep the legacy template order. Accepted favorites and saved templates share
    /// a single allowance, even after an import or a membership change.
    var favoriteTemplates: ArraySlice<MealTemplate> {
        mealTemplates.prefix(DinnerPlanningState.freeReusableDinnerLimit - dinnerPlanning.freeReusableDinnerIDs.count)
    }
    var dinnerFavorites: [DinnerFavorite] {
        favoriteTemplates.map(DinnerFavorite.saved) + dinnerPlanning.freeReusableDinnerIDs.compactMap { id in
            dinnerPlanning.acceptedDinners.first { $0.id == id }.map(DinnerFavorite.accepted)
        }
    }
    var hasRoomForFavorite: Bool { dinnerFavorites.count < DinnerPlanningState.freeReusableDinnerLimit }

    /// A private recipe can be saved before a shop exists. A fourth favorite
    /// requires an explicit swap. Retain the displaced recipe in the library.
    mutating func saveFavoriteTemplate(_ template: MealTemplate, replacing prior: DinnerFavorite? = nil) throws {
        try template.validate()
        guard mealTemplates.count < 500, !mealTemplates.contains(where: { $0.id == template.id }) else {
            throw DinnerPlanningError.operationConflict
        }
        try updateFavorites(adding: .saved(template), replacing: prior)
    }

    mutating func selectDinnerFavorite(_ choice: DinnerFavorite, replacing prior: DinnerFavorite? = nil,
                                       access: DinnerAccessContext, at now: Date) throws {
        guard let selectedShopID else { throw DinnerPlanningError.stalePreview }
        try access.validate(shopID: selectedShopID, at: now)
        switch choice {
        case .accepted(let dinner):
            guard dinnerPlanning.acceptedDinners.contains(dinner) else { throw DinnerPlanningError.stalePreview }
        case .saved(let template):
            guard mealTemplates.contains(template) else { throw DinnerPlanningError.stalePreview }
        }
        if dinnerFavorites.contains(choice) { return }
        try updateFavorites(adding: choice, replacing: prior)
    }

    private mutating func updateFavorites(adding choice: DinnerFavorite, replacing prior: DinnerFavorite?) throws {
        var favorites = dinnerFavorites
        if let prior {
            guard !hasRoomForFavorite, let index = favorites.firstIndex(of: prior) else {
                throw DinnerPlanningError.stalePreview
            }
            favorites[index] = choice
        } else {
            guard hasRoomForFavorite else { throw DinnerPlanningError.reviewRequired("chooseFavoriteToReplace") }
            favorites.append(choice)
        }
        let templates = favorites.compactMap { if case .saved(let recipe) = $0 { return recipe }; return nil }
        let ids = Set(templates.map(\.id))
        mealTemplates = templates + mealTemplates.filter { !ids.contains($0.id) }
        dinnerPlanning.setFavoriteIDs(favorites.compactMap { if case .accepted(let dinner) = $0 { return dinner.id }; return nil })
    }
}
