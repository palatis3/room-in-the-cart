import Foundation

/// The caller supplies the current app-bundled registry, never restored records.
/// An ID match alone would allow modified recipe facts to borrow the catalog source.
public enum BundledDinnerRegistry {
    public static func contains(_ recipe: MealTemplate, in catalog: [MealTemplate], workspace: LedgerWorkspace) -> Bool {
        catalog.filter { $0.id == recipe.id } == [recipe] &&
            !workspace.mealTemplates.contains(where: { $0.id == recipe.id }) &&
            !workspace.dinnerPlanning.acceptedDinners.contains(where: { $0.template.id == recipe.id })
    }
}

/// Permission to use a specific recipe for a new private plan or grocery edit.
/// Re-resolve against the live workspace and entitlement before committing.
public enum DinnerPlanningSource: Equatable, Sendable {
    case bundled
    case savedTemplate
    case acceptedDinner(UUID)

    public init(recipe: MealTemplate, workspace: LedgerWorkspace, hasPaidTools: Bool, catalog: [MealTemplate]? = nil) throws {
        if let catalog {
            guard BundledDinnerRegistry.contains(recipe, in: catalog, workspace: workspace) else {
                throw DinnerPlanningError.stalePreview
            }
            self = .bundled
            return
        }
        let planning = workspace.dinnerPlanning
        let accepted = planning.acceptedDinners.filter { $0.template == recipe }
        if let free = accepted.first(where: { planning.freeReusableDinnerIDs.contains($0.id) }) {
            self = .acceptedDinner(free.id)
        } else if workspace.favoriteTemplates.contains(recipe) {
            self = .savedTemplate
        } else if let retained = accepted.first {
            guard hasPaidTools else { throw DinnerPlanningError.paidAccessRequired }
            self = .acceptedDinner(retained.id)
        } else {
            guard workspace.mealTemplates.contains(recipe) else { throw DinnerPlanningError.stalePreview }
            guard hasPaidTools else { throw DinnerPlanningError.paidAccessRequired }
            self = .savedTemplate
        }
    }

    var acceptedID: UUID? {
        if case .acceptedDinner(let id) = self { return id }
        return nil
    }

    var tool: DinnerPlanningTool { acceptedID == nil ? .manual : .reusableDinner }
}
