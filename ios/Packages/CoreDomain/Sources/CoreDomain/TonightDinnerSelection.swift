import Foundation

/// The destination for a new pickup exists only in this preview until the meal and
/// its ledger receipt can be committed together.
public struct TonightDinnerSelection: Equatable, Sendable {
    public let preview: DinnerPreview
    public let recipe: MealTemplate
    public let destinationTitle: String
    public var createsPickup: Bool { newPickup != nil }
    public let pantryProducts: DinnerPantryProducts?
    private let source: DinnerPlanningSource
    private let reservedFoods: Set<UUID>
    private let newPickup: ShoppingLedger?
    private let originalSelection: UUID?
    public let plannedDay: MealDay
    private let previewedDay: MealDay

    public static func prepare(match: PantryMealMatcher.Review, destination: ShoppingLedger, createsPickup: Bool,
                               workspace: LedgerWorkspace, access: DinnerAccessContext,
                               phase: BasketPhase, now: Date, plannedDate: Date? = nil, pantryProductOrigin: UUID? = nil, reservedFoods: Set<UUID> = [], catalog: [MealTemplate]? = nil) throws -> Self {
        guard case .local = access.scope else { throw DinnerPlanningError.forbidden }
        guard match.canChooseUsingPantry else { throw DinnerPlanningError.reviewRequired("tonightSupply") }
        try access.validate(shopID: destination.id, at: now, applying: true)
        guard phase == .draft else { throw DinnerPlanningError.lockedBasket }
        let stored = workspace.shops.first { $0.id == destination.id }
        guard createsPickup ? (stored == nil && destination.revisions.isEmpty && workspace.shops.count < 100)
                            : stored == destination else { throw DinnerPlanningError.stalePreview }
        guard match.preferenceRevision == workspace.dinnerPlanning.privateMealPreferences?.revision else { throw DinnerPlanningError.stalePreview }
        let source = try DinnerPlanningSource(recipe: match.recipe, workspace: workspace, hasPaidTools: access.hasPaidTools, catalog: catalog)
        let day = try MealDay(date: now, timeZoneIdentifier: destination.basis.timeZoneIdentifier)
        let plannedDay = try plannedDate.map { try MealDay(date: $0, timeZoneIdentifier: day.timeZoneIdentifier) } ?? day
        let products = try pantryProductOrigin.map { try DinnerPantryProducts(review: match, workspace: workspace, originID: $0, destinationShopID: destination.id, reservedFoods: reservedFoods) }
        var meal = PlannedDinner(acceptedDinnerID: source.acceptedID, template: match.recipe, lineIDs: products?.lineIDs(for: match.recipe), day: plannedDay)
        meal.fromBundledCatalog = catalog == nil ? nil : true
        meal.pantryProducts = products
        let preview = try DinnerPlanningEngine.preview(changes: [.choose(meal)], tool: source.tool, ledger: destination,
            state: workspace.dinnerPlanning, access: access, phase: phase, at: now)
        return Self(preview: preview, recipe: match.recipe, destinationTitle: destination.title,
                    pantryProducts: products, source: source, reservedFoods: reservedFoods, newPickup: createsPickup ? destination : nil, originalSelection: workspace.selectedShopID, plannedDay: plannedDay, previewedDay: day)
    }

    public func validateSource(in workspace: LedgerWorkspace, hasPaidTools: Bool, catalog: [MealTemplate]? = nil) throws {
        let current = try DinnerPlanningSource(recipe: recipe, workspace: workspace, hasPaidTools: hasPaidTools, catalog: catalog)
        guard current == source else { throw DinnerPlanningError.stalePreview }
    }

    public func apply(to workspace: inout LedgerWorkspace, access: DinnerAccessContext,
                      phase: BasketPhase, now: Date, catalog: [MealTemplate]? = nil) throws {
        let proposal = preview.proposal
        guard case .local = access.scope, proposal.authorID == access.actorID else { throw DinnerPlanningError.forbidden }
        try access.validate(shopID: proposal.shopID, at: now, applying: true)
        let index = workspace.shops.firstIndex { $0.id == proposal.shopID }
        let replay = workspace.dinnerPlanning.applyReceipts.contains { $0.id == proposal.id }
        if !replay {
            try validateSource(in: workspace, hasPaidTools: access.hasPaidTools, catalog: catalog)
            try pantryProducts?.verifyNewLines(in: workspace, destinationShopID: proposal.shopID, reservedFoods: reservedFoods)
            guard workspace.selectedShopID == originalSelection,
                  (newPickup != nil ? index == nil : index != nil),
                  previewedDay == (try MealDay(date: now, timeZoneIdentifier: previewedDay.timeZoneIdentifier))
            else { throw DinnerPlanningError.stalePreview }
        }
        guard var destination = index.map({ workspace.shops[$0] }) ?? newPickup else { throw DinnerPlanningError.stalePreview }
        var state = workspace.dinnerPlanning
        _ = try DinnerPlanningEngine.apply(proposal, ledger: &destination, state: &state, access: access, phase: phase, at: now)
        if replay { return }
        if let index { workspace.shops[index] = destination }
        else {
            guard workspace.shops.count < 100 else { throw DinnerPlanningError.invalid("workspaceSize") }
            workspace.shops.append(destination)
        }
        if workspace.selectedShopID == nil { workspace.selectedShopID = destination.id }
        workspace.dinnerPlanning = state
    }
}
