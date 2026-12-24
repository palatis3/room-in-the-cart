import Foundation

/// A private recipe can be used for a whole meal or as a source for individual
/// shopping lines. Only choosing the whole meal creates meal demand.
public struct SavedDinnerReview: Identifiable, Sendable {
    public enum Action: Sendable {
        case planTonight
        case plan(day: MealDay, servings: Rational)
        case groceries(Set<UUID>)
    }

    public let id: UUID
    public let recipe: MealTemplate
    public let shopID: UUID
    public let destinationTitle: String
    public let ingredients: [MealIngredient]
    public let plansDinner: Bool
    private let shortfallBasis: LedgerCanonicalPackStockEvidence.Basis?
    private let shortfallPreferenceRevision: UUID?
    private let source: DinnerPlanningSource?
    private let checksPreferences: Bool
    private let scope: DinnerAccessContext.Scope
    private let actor: String
    private let originalSelection: UUID?
    private let newList: ShoppingLedger?
    private let originalRevision: UUID
    private let planningRevision: UUID
    private let proposal: DinnerProposal?
    public let plannedDay: MealDay?
    public let plannedServings: Rational?
    public let pantryProducts: DinnerPantryProducts?
    private let reservedFoods: Set<UUID>
    private let preparationDay: MealDay?
    public let receipt: DinnerGroceryReceipt
    public var occurrenceID: UUID? {
        guard let proposal, case let .choose(meal) = proposal.changes.first else { return nil }
        return meal.occurrenceID
    }

    public init(recipe: MealTemplate, action: Action, workspace: LedgerWorkspace,
                access: DinnerAccessContext, phase: BasketPhase, at now: Date,
                pantryReview: (match: PantryMealMatcher.Review, originID: UUID)? = nil, reservedFoods: Set<UUID> = [],
                omittedIngredientIDs: Set<UUID>? = nil, rememberChoices: Bool = false, newList: ShoppingLedger? = nil,
                catalog: [MealTemplate]? = nil, shortfall: DinnerShoppingShortfall? = nil,
                shopping: RecipeShoppingPlan? = nil, plannedStock: DinnerGroceryReceipt.PlannedStock? = nil) throws {
        guard case let .local(localID) = access.scope, let owner = access.receiptOwner, DinnerGroceryReceipt.validOwner(owner) else { throw DinnerPlanningError.forbidden }
        originalSelection = workspace.selectedShopID
        self.newList = newList
        let stored = workspace.shops.first { $0.id == access.shopID }
        if let newList {
            guard newList.id == access.shopID, stored == nil, newList.revision == 0,
                  newList.lines.isEmpty, newList.mealOccurrences.isEmpty, workspace.shops.count < 100
            else { throw DinnerPlanningError.stalePreview }
            try newList.validate()
        }
        guard let shop = stored ?? newList else { throw DinnerPlanningError.stalePreview }
        try access.validate(shopID: shop.id, at: now, applying: true)
        guard phase == .draft else { throw DinnerPlanningError.lockedBasket }
        shortfallBasis = shortfall?.basis ?? shopping?.basis
        shortfallPreferenceRevision = (shortfall?.match ?? shopping?.match)?.preferenceRevision
        checksPreferences = shortfall != nil || shopping != nil
        if let shopping {
            guard case let .groceries(ids) = action, shopping.original == recipe,
                  ids == Set(shopping.missing.map(\.id)), shopping.unresolved.isEmpty,
                  shortfall == nil, pantryReview == nil, catalog == nil,
                  shortfallPreferenceRevision == workspace.dinnerPlanning.privateMealPreferences?.revision else {
                throw DinnerPlanningError.stalePreview
            }
        }
        if shopping?.saved == false {
            // A newly reviewed import may add groceries without consuming a reusable
            // dinner slot. It can never stand in for an existing recipe or plan a meal.
            guard Self.isNew(recipe, in: workspace) else { throw DinnerPlanningError.stalePreview }
            source = nil
        } else {
            source = try DinnerPlanningSource(recipe: recipe, workspace: workspace, hasPaidTools: access.hasPaidTools, catalog: catalog)
        }
        if let shortfall {
            guard case .groceries = action, shortfall.match.recipe == recipe,
                  shortfall.match.preferenceRevision == workspace.dinnerPlanning.privateMealPreferences?.revision
            else { throw DinnerPlanningError.stalePreview }
        }
        self.recipe = recipe
        self.reservedFoods = reservedFoods
        shopID = shop.id
        destinationTitle = shop.title
        scope = access.scope
        actor = access.actorID
        originalRevision = shop.revisionID
        planningRevision = workspace.dinnerPlanning.revisionID
        id = UUID()
        if let pantryReview {
            guard case .local = access.scope, pantryReview.match.recipe == recipe else { throw DinnerPlanningError.forbidden }
            pantryProducts = try DinnerPantryProducts(review: pantryReview.match, workspace: workspace, originID: pantryReview.originID,
                destinationShopID: shop.id, reservedFoods: reservedFoods)
        } else { pantryProducts = nil }
        let omitted = omittedIngredientIDs ?? Set(recipe.ingredients.filter(\.suggestedShoppingExtra).map(\.id))
        guard omitted.isSubset(of: Set(recipe.ingredients.map(\.id))) else { throw DinnerPlanningError.invalid("optionalIngredients") }
        let chosen: [MealIngredient]
        if plannedStock != nil {
            guard case let .plan(_, servings) = action, access.hasPaidTools, servings == recipe.servings,
                  omittedIngredientIDs == nil, !rememberChoices, pantryReview == nil else {
                throw DinnerPlanningError.forbidden
            }
            chosen = []
        } else if let shopping {
            chosen = shopping.missing
        } else if case let .groceries(ids) = action {
            chosen = try recipe.ingredients.filter { ids.contains($0.id) }.map { item in
                guard let shortfall else { return item }
                guard let needed = shortfall.ingredient(for: item.id) else { throw DinnerPlanningError.reviewRequired("shortfall") }
                return needed
            }
        } else {
            chosen = recipe.ingredients.filter { !omitted.contains($0.id) }
        }
        // A derived count may lose a package qualifier ("2 bunches"). Preserve
        // its identity as a separate purchase instead of merging with count rows.
        let mergeable = !checksPreferences ? chosen : chosen.filter { $0.quantity?.unit != .count }
        let matched = pantryProducts == nil ? Self.matches(mergeable, in: shop, exclusions: recipe.exclusions) : [:]
        var changes = try Self.amounts(chosen, in: shop, matched: matched)
        switch action {
        case .planTonight, .plan:
            guard let source else { throw DinnerPlanningError.forbidden }
            let tonight = try MealDay(date: now, timeZoneIdentifier: shop.basis.timeZoneIdentifier)
            let chosenDay: MealDay, servings: Rational
            if case let .plan(day, count) = action {
                guard day.timeZoneIdentifier == shop.basis.timeZoneIdentifier else { throw DinnerPlanningError.stalePreview }
                chosenDay = day; servings = count
            } else {
                chosenDay = tonight; servings = recipe.servings
            }
            var meal = PlannedDinner(acceptedDinnerID: source.acceptedID, template: recipe, lineIDs: pantryProducts?.lineIDs(for: recipe), day: chosenDay)
            meal.fromBundledCatalog = catalog == nil ? nil : true
            meal.pantryProducts = pantryProducts
            if plannedStock != nil { meal.cookingOnly = true }
            else if !omitted.isEmpty { meal.omittedIngredientIDs = omitted.sorted { $0.uuidString < $1.uuidString } }
            if !matched.isEmpty {
                let matchesForPlan = matched
                meal.reviewedGroceryLines = Dictionary(uniqueKeysWithValues: recipe.ingredients.indices.compactMap { index in
                    matchesForPlan[recipe.ingredients[index].id].map { (index, $0) }
                })
            }
            if servings != recipe.servings { meal.plannedServings = servings }
            proposal = try DinnerPlanningEngine.preview(id: id, changes: [.choose(meal)], tool: source.tool,
                ledger: shop, state: workspace.dinnerPlanning, access: access, phase: phase, at: now).proposal
            plannedDay = chosenDay; plannedServings = servings; preparationDay = tonight
            ingredients = chosen
            plansDinner = true
        case .groceries(let ids):
            guard pantryProducts == nil else { throw DinnerPlanningError.stalePreview }
            ingredients = chosen
            guard !ids.isEmpty, ingredients.count == ids.count else { throw DinnerPlanningError.reviewRequired("ingredients") }
            proposal = nil
            plannedDay = nil; plannedServings = nil; preparationDay = nil
            plansDinner = false
        }
        if case .choose(let meal) = proposal?.changes.first {
            for (row, index) in zip(changes.indices, meal.includedIngredientIndices) {
                changes[row].lineID = meal.reviewedGroceryLines?[index] ?? meal.lineIDs[index]
                changes[row].contributionID = meal.contributionIDs[index]
            }
        } else {
            for index in changes.indices {
                changes[index].lineID = matched[changes[index].id] ?? UUID()
                changes[index].contributionID = UUID()
            }
        }
        // Each cook reports its own contribution IDs. Recipe ingredient IDs
        // may be shared by many occurrences and cannot prove a particular use.
        let firstChange = proposal?.changes.first
        let committed = try plannedStock.map { stock -> DinnerGroceryReceipt.PlannedStock in
            guard case .choose(let meal) = firstChange, meal.cookingOnly == true else {
                throw DinnerPlanningError.forbidden
            }
            let uses = try stock.uses.map { use -> StockAllocationEdge in
                guard let index = recipe.ingredients.firstIndex(where: { $0.id == use.needID }) else {
                    throw DinnerPlanningError.stalePreview
                }
                return StockAllocationEdge(lotID: use.lotID, needID: meal.contributionIDs[index],
                    foodID: use.foodID, unit: use.unit, amount: use.amount)
            }
            return .init(originID: stock.originID, uses: uses)
        }
        receipt = DinnerGroceryReceipt(id: id, recipeID: recipe.id, recipeRevision: recipe.revision, actor: actor, owner: owner,
            workspaceID: localID, plannedDay: plannedDay, occurrenceID: proposal?.changes.compactMap { change in
                if case .choose(let meal) = change { return meal.occurrenceID }; return nil
            }.first, rememberedOmissions: rememberChoices && plansDinner ? omitted.sorted { $0.uuidString < $1.uuidString } : nil,
            changes: changes, fromCatalog: source == .bundled ? true : nil, reviewedShortfall: checksPreferences && chosen.allSatisfy({ $0.quantity != nil }) ? true : nil,
            plannedStock: committed)
    }

    private static func isNew(_ recipe: MealTemplate, in workspace: LedgerWorkspace) -> Bool {
        !workspace.mealTemplates.contains { $0.id == recipe.id } &&
            !workspace.dinnerPlanning.acceptedDinners.contains { $0.template.id == recipe.id }
    }

    public func isApplied(in workspace: LedgerWorkspace) -> Bool {
        if plansDinner { return workspace.dinnerPlanning.applyReceipts.contains { $0.id == id && $0.proposal == proposal } }
        return workspace.shops.first(where: { $0.id == shopID })?.revisions.contains {
            $0.id == id && $0.operation == "savedDinnerGroceries" && $0.savedDinnerReceipt == receipt
        } == true
    }

    public func validateDestination(in workspace: LedgerWorkspace, access: DinnerAccessContext, phase: BasketPhase, at now: Date,
                                    catalog: [MealTemplate]? = nil, pantryBasis: LedgerCanonicalPackStockEvidence.Basis? = nil) throws {
        if receipt.plannedStock != nil && !access.hasPaidTools { throw DinnerPlanningError.paidAccessRequired }
        guard access.scope == scope, access.actorID == actor, access.receiptOwner == receipt.owner else { throw DinnerPlanningError.forbidden }
        try access.validate(shopID: shopID, at: now, applying: true)
        guard phase == .draft else { throw DinnerPlanningError.lockedBasket }
        let stored = workspace.shops.first { $0.id == shopID }
        guard workspace.selectedShopID == originalSelection,
              newList == nil || (stored == nil && workspace.shops.count < 100),
              let shop = stored ?? newList,
              shop.revisionID == originalRevision, shop.title == destinationTitle,
              workspace.dinnerPlanning.revisionID == planningRevision else { throw DinnerPlanningError.stalePreview }
        try pantryProducts?.verifyNewLines(in: workspace, destinationShopID: shopID, reservedFoods: reservedFoods)
        guard shortfallBasis == pantryBasis,
              !checksPreferences || shortfallPreferenceRevision == workspace.dinnerPlanning.privateMealPreferences?.revision
        else { throw DinnerPlanningError.stalePreview }
        if let source {
            let current = try DinnerPlanningSource(recipe: recipe, workspace: workspace, hasPaidTools: access.hasPaidTools, catalog: catalog)
            guard current == source else { throw DinnerPlanningError.stalePreview }
        } else {
            guard catalog == nil, !plansDinner, Self.isNew(recipe, in: workspace) else { throw DinnerPlanningError.stalePreview }
        }
        if let preparationDay, preparationDay != (try MealDay(date: now, timeZoneIdentifier: shop.basis.timeZoneIdentifier)) { throw DinnerPlanningError.stalePreview }
    }

    public func apply(to workspace: inout LedgerWorkspace, access: DinnerAccessContext, phase: BasketPhase, at now: Date,
                      catalog: [MealTemplate]? = nil, pantryBasis: LedgerCanonicalPackStockEvidence.Basis? = nil) throws {
        guard access.scope == scope, access.actorID == actor, access.receiptOwner == receipt.owner else { throw DinnerPlanningError.forbidden }
        try access.validate(shopID: shopID, at: now, applying: true)
        if isApplied(in: workspace) { return }
        try validateDestination(in: workspace, access: access, phase: phase, at: now, catalog: catalog, pantryBasis: pantryBasis)
        let index = workspace.shops.firstIndex { $0.id == shopID }
        guard var shop = index.map({ workspace.shops[$0] }) ?? newList else { throw DinnerPlanningError.stalePreview }
        if let proposal {
            _ = try DinnerPlanningEngine.apply(proposal, ledger: &shop, state: &workspace.dinnerPlanning,
                access: access, phase: phase, at: now)
        } else {
            try shop.addSavedDinnerGroceries(ingredients, exclusions: recipe.exclusions, receipt: receipt, at: now)
        }
        shop.attachDinnerReceipt(receipt)
        if let index { workspace.shops[index] = shop }
        else { workspace.shops.append(shop) }
        if workspace.selectedShopID == nil { workspace.selectedShopID = shopID }
    }
}

extension MealIngredient {
    /// Explicit source labels, never food-name guesses (wine can be a required ingredient).
    public var suggestedShoppingExtra: Bool {
        let labels = ["optional", "opcional", "optional garnish", "suggested pairing", "wine pairing", "maridaje sugerido", "guarnición opcional"]
        return [name, notes, originalWording ?? ""].contains { text in
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return labels.contains { label in
                clean == label || clean.hasPrefix(label + ":") || clean.hasPrefix(label + " –") ||
                clean.hasSuffix("(" + label + ")") || clean.hasSuffix(", " + label)
            }
        }
    }
}

public struct DinnerGroceryReceipt: Codable, Equatable, Sendable, Identifiable {
    /// Expected use from the free pantry at scheduling time. Never treat a
    /// plan as a physical deduction or an inventory reservation.
    public struct PlannedStock: Codable, Equatable, Sendable {
        public let originID: UUID
        public let uses: [StockAllocationEdge]
        public init(originID: UUID, uses: [StockAllocationEdge]) {
            self.originID = originID
            self.uses = uses
        }
    }
    public struct Change: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let name: String
        public let before: Quantity?
        public let added: Quantity?
        public let after: Quantity?
        // Receipts recorded before per-ingredient links retain their historical amounts.
        public fileprivate(set) var lineID: UUID?
        public fileprivate(set) var contributionID: UUID?
    }
    public let id: UUID
    public let recipeID: UUID
    public let recipeRevision: Int
    public let actor: String
    /// Absent from older archives, which do not prove who added the groceries.
    public let owner: String?
    public let workspaceID: UUID
    public let plannedDay: MealDay?
    public let occurrenceID: UUID?
    public let rememberedOmissions: [UUID]?
    public let changes: [Change]
    public fileprivate(set) var fromCatalog: Bool? = nil
    public fileprivate(set) var reviewedShortfall: Bool? = nil
    public fileprivate(set) var plannedStock: PlannedStock? = nil

    public func belongs(to actor: String, owner: String?, workspaceID: UUID) -> Bool {
        guard let owner, self.owner == owner else { return false }
        return self.actor == actor && self.workspaceID == workspaceID
    }

    static func validOwner(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    func validate(revision: LedgerRevision) throws {
        if let plannedStock {
            guard occurrenceID != nil, plannedDay != nil, changes.isEmpty,
                  plannedStock.uses.count <= 10_000, plannedStock.uses.allSatisfy({ $0.amount > .zero })
            else { throw LedgerError.invalid("plannedDinnerStock") }
        }
        if let owner, !Self.validOwner(owner) { throw LedgerError.invalid("dinnerReceiptOwner") }
        try plannedDay?.validate()
        let expected = occurrenceID == nil ? "savedDinnerGroceries" : "dinner:" + id.uuidString
        guard revision.operation == expected, occurrenceID != nil || id == revision.id,
              recipeRevision >= 0, !actor.isEmpty, actor.utf8.count <= 512, changes.count <= 200,
              Set(changes.map(\.id)).count == changes.count else { throw LedgerError.invalid("dinnerReceipt") }
        guard fromCatalog != false, reviewedShortfall != false,
              reviewedShortfall != true || (occurrenceID == nil && changes.allSatisfy { ($0.added?.amount ?? .zero) > .zero })
        else { throw LedgerError.invalid("dinnerReceipt") }
        if let rememberedOmissions {
            guard rememberedOmissions.count <= 200, Set(rememberedOmissions).count == rememberedOmissions.count else {
                throw LedgerError.invalid("dinnerReceipt")
            }
        }
        for row in changes {
            guard (row.lineID == nil) == (row.contributionID == nil), !row.name.isEmpty, row.name.utf8.count <= 2048 else { throw LedgerError.invalid("dinnerReceipt") }
            if let before = row.before, let added = row.added, let after = row.after {
                try before.validate(); try added.validate(); try after.validate()
                guard before.unit == added.unit, added.unit == after.unit,
                      try before.amount.adding(added.amount) == after.amount else { throw LedgerError.invalid("dinnerReceipt") }
            } else if row.before != nil || row.added != nil || row.after != nil { throw LedgerError.invalid("dinnerReceipt") }
        }
    }
}

extension SavedDinnerReview {
    /// An explicit preview combines only a unique, open exact match. Imported packs,
    /// allocated stock, differing exclusions, and ambiguous duplicates stay separate.
    static func matches(_ ingredients: [MealIngredient], in shop: ShoppingLedger, exclusions: [String]) -> [UUID: UUID] {
        let open = Dictionary(grouping: shop.lines.filter { !$0.isChecked && !$0.isHandled && !$0.isTrashed && $0.tripPick == nil && $0.packagePick == nil }, by: \.name)
        let sources = Dictionary(grouping: shop.contributions.filter { $0.removedAt == nil }, by: \.lineID)
        let allocated = Set(shop.allocations.flatMap { [$0.demandContributionID, $0.supplyContributionID] })
        var matches: [UUID: UUID] = [:]
        for ingredient in ingredients {
            guard let quantity = ingredient.quantity else { continue }
            let candidates = (open[ingredient.name] ?? []).filter { line in
                guard line.notes == ingredient.notes, let rows = sources[line.id], !rows.isEmpty else { return false }
                return rows.allSatisfy { row in
                    switch row.source { case .manual, .meal: break; default: return false }
                    guard let existing = row.quantity, existing.unit == quantity.unit,
                          existing.confirmedConversion == quantity.confirmedConversion else { return false }
                    if quantity.unit == .count, countWording(existing, name: ingredient.name) != countWording(quantity, name: ingredient.name) {
                        return false
                    }
                    return !allocated.contains(row.id) && row.productName == ingredient.name && row.notes == ingredient.notes &&
                        row.originalPack == nil && row.capture == nil &&
                        Set(row.exclusions) == Set(exclusions + ingredient.exclusions)
                }
            }
            if candidates.count == 1 { matches[ingredient.id] = candidates[0].id }
        }
        return matches
    }
    /// A count can refer to a bunch or a box. Only group when the original measure agrees.
    private static func countWording(_ quantity: Quantity, name: String) -> String {
        let words = quantity.originalLiteral.lowercased().split(whereSeparator: { !$0.isLetter }).joined(separator: " ")
        return words == name.lowercased() ? "" : words
    }

    static func amounts(_ ingredients: [MealIngredient], in shop: ShoppingLedger,
                        matched: [UUID: UUID]) throws -> [DinnerGroceryReceipt.Change] {
        var running: [UUID: Quantity] = [:]
        return try ingredients.map { item in
            guard let amount = item.quantity else {
                return .init(id: item.id, name: item.name, before: nil, added: nil, after: nil)
            }
            let line = matched[item.id]
            let before: Quantity
            if let line, let previous = running[line] { before = previous }
            else if let line, let current = try shop.quantity(forLineID: line) { before = current }
            else { before = Quantity(amount: .zero, unit: amount.unit, originalLiteral: "0") }
            let total = try before.amount.adding(amount.amount)
            let after = Quantity(amount: total, unit: amount.unit, originalLiteral: total.description)
            if let line { running[line] = after }
            return .init(id: item.id, name: item.name, before: before, added: amount, after: after)
        }
    }
}

extension LedgerWorkspace {
    public struct DinnerGroceryDetail {
        public let saved: DinnerGroceryReceipt.Change
        public let line: ShoppingLine?
        public let contribution: LedgerContribution?
        public let total: Quantity?
    }

    /// Look up the saved identity in the original list each time the detail is read.
    public func dinnerGroceryDetail(shopID: UUID, receiptID: UUID, ingredientID: UUID,
                                    workspaceID: UUID, actor: String, owner: String?) -> DinnerGroceryDetail? {
        guard let shop = shops.first(where: { $0.id == shopID }),
              let receipt = shop.revisions.lazy.compactMap(\.savedDinnerReceipt).first(where: {
                  $0.id == receiptID && $0.belongs(to: actor, owner: owner, workspaceID: workspaceID)
              }), let saved = receipt.changes.first(where: { $0.id == ingredientID }) else { return nil }

        var lineID = saved.lineID
        var contributionID = saved.contributionID
        if lineID == nil, let occurrence = receipt.occurrenceID,
           let proposal = dinnerPlanning.applyReceipts.first(where: { $0.id == receiptID && $0.appliedBy == actor })?.proposal,
           proposal.shopID == shopID, case .choose(let dinner) = proposal.changes.first,
           dinner.occurrenceID == occurrence, let index = dinner.includedIngredientIndices.first(where: {
               dinner.template.ingredients[$0].id == ingredientID
           }) {
            lineID = dinner.reviewedGroceryLines?[index] ?? dinner.lineIDs[index]
            contributionID = dinner.contributionIDs[index]
        }
        let contribution = shop.contributions.first { source in
            guard source.id == contributionID, source.removedAt == nil else { return false }
            if let occurrence = receipt.occurrenceID { return source.source == .meal(occurrenceID: occurrence) }
            return source.source == .manual
        }
        let currentLineID = contribution?.lineID ?? lineID
        let line = shop.lines.first { $0.id == currentLineID && !$0.isTrashed && !$0.isHandled }
        return .init(saved: saved, line: line, contribution: line == nil ? nil : contribution,
                     total: line.flatMap { try? shop.quantity(forLineID: $0.id) })
    }
}
