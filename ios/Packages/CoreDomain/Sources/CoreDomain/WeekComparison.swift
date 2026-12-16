import Foundation

/// A comparison is private and read-only. Only the four-night result can produce
/// a proposal. Prices describe this estimate and never become a retailer quote.
public enum WeekComparison {
    public struct Review: Codable, Equatable, Sendable {
        public let startedAt: Date
        public let unpriced: Int
        public let knownAmount: Money?
        public let allChargesEntered: Bool
        public let prepMinutes: Int?
        public let cap: Money?

        func validate(_ proposal: DinnerProposal) throws {
            try dinnerDate(startedAt)
            let meals = proposal.changes.compactMap { change -> PlannedDinner? in
                if case .choose(let meal) = change { return meal }
                return nil
            }
            let days = meals.compactMap(\.day)
            guard proposal.tool == .weekComparison, proposal.namespace.hasPrefix("local:"),
                  !proposal.isIsolatedPreview, proposal.changes.count == 4, days.count == 4,
                  startedAt <= proposal.createdAt, (0...10_000).contains(unpriced),
                  knownAmount.map({ $0.minorUnits >= 0 }) ?? (unpriced > 0),
                  cap.map({ $0.minorUnits >= 0 }) != false,
                  prepMinutes.map({ (0...5760).contains($0) }) != false,
                  meals.allSatisfy({ !$0.template.ingredients.isEmpty }),
                  Dictionary(grouping: meals, by: \.template.id).values.allSatisfy({ $0.count <= 2 })
            else { throw DinnerPlanningError.invalid("weekComparison") }
            _ = try Currency.matching([knownAmount?.currency, cap?.currency])
            try validateDays(days)
        }
    }

    public static func canPlan(_ day: MealDay, at now: Date) -> Bool {
        guard let today = try? MealDay(date: now, timeZoneIdentifier: day.timeZoneIdentifier) else { return false }
        return day.iso8601 >= today.iso8601
    }

    public struct Swap: Identifiable, Sendable {
        public let id: UUID
        public let title: String
        public let otherDate: MealDay?
        public let assignments: [Int: UUID]
    }

    public struct Plan: Sendable {
        public let days: [MealDay]
        public let recipes: [MealTemplate]
        public let lines: [ThreeDinnerBasket.Line]
        public let subtotal: Money?
        public let charges: Money?
        public let review: Review
        public let lunch: Rational
        fileprivate let origin: String
        fileprivate let actor: String
        fileprivate let shopID: UUID
        fileprivate let revision: UUID
        fileprivate let planningRevision: UUID
        fileprivate let prepCount: Int
        fileprivate let knownMinutes: Int
        fileprivate let packSelections: [LedgerPackSelection]

        /// When a recipe is already used as often as allowed, offer an exchange
        /// with an unlocked night. The same search reprices all four assignments.
        public func swaps(at index: Int, among options: [MealTemplate], locks: [Int: UUID],
                          allowRepeats: Bool) -> [Swap] {
            guard days.count == 4, days.indices.contains(index), locks[index] == nil else { return [] }
            let current = Dictionary(uniqueKeysWithValues: recipes.enumerated().map { ($0.offset, $0.element.id) })
            guard locks.allSatisfy({ current[$0.key] == $0.value }) else { return [] }
            return options.compactMap { option in
                guard option.id != recipes[index].id else { return nil }
                var result = current
                var otherDate: MealDay?
                let used = recipes.indices.filter { recipes[$0].id == option.id }
                if used.count >= (allowRepeats ? 2 : 1) {
                    guard let other = used.first(where: { locks[$0] == nil }) else { return nil }
                    result[other] = recipes[index].id
                    otherDate = days[other]
                }
                result[index] = option.id
                return Swap(id: option.id, title: option.title, otherDate: otherDate, assignments: result)
            }
        }

        public func preview(lunchName: String, workspace: LedgerWorkspace, access: DinnerAccessContext,
                            phase: BasketPhase, at now: Date) throws -> DinnerPreview {
            try access.validate(shopID: shopID, at: now, applying: true, budget: true)
            guard days.count == 4, case .local = access.scope, access.namespace == origin, access.actorID == actor,
                  access.hasPaidTools, phase == .draft else { throw DinnerPlanningError.forbidden }
            guard workspace.selectedShopID == shopID, let shop = workspace.shops.first(where: { $0.id == shopID }),
                  shop.revisionID == revision, workspace.dinnerPlanning.revisionID == planningRevision,
                  workspace.packSelections.filter({ $0.shopID == shopID }) == packSelections
            else { throw DinnerPlanningError.stalePreview }
            let meals = try recipes.map { recipe in
                let source = try DinnerPlanningSource(recipe: recipe, workspace: workspace, hasPaidTools: access.hasPaidTools)
                return (recipe.id, source.acceptedID, recipe)
            }
            let changes = try ThreeDinnerBasket.changes(meals: meals, lines: lines, days: days, lunch: lunch, lunchName: lunchName)
            return try DinnerPlanningEngine.makePreview(id: UUID(), changes: changes, tool: .weekComparison,
                ledger: shop, state: workspace.dinnerPlanning, access: access, phase: phase, at: now,
                isolated: false, quoteSelection: nil, repeatWeek: nil, staples: [], revisionID: UUID(),
                weekReview: review, savedTemplates: workspace.mealTemplates)
        }
    }

    /// Day order is the visual order of the seven-day strip. Use civil dates,
    /// including when the week contains a daylight saving transition.
    private static func validateDays(_ days: [MealDay]) throws {
        guard let first = days.first else { throw DinnerPlanningError.invalid("weekDays") }
        for day in days { try day.validate() }
        let end = try dinnerDay(first, adding: 6)
        guard days.allSatisfy({ $0.timeZoneIdentifier == first.timeZoneIdentifier && $0.iso8601 <= end.iso8601 }),
              zip(days, days.dropFirst()).allSatisfy({ $0.iso8601 < $1.iso8601 }) else {
            throw DinnerPlanningError.invalid("weekDays")
        }
    }

    public static func eligibleRecipes(workspace: LedgerWorkspace, access: DinnerAccessContext, at now: Date) throws -> [MealTemplate] {
        try access.validate(shopID: access.shopID, at: now, budget: true)
        guard case .local = access.scope, workspace.selectedShopID == access.shopID else { throw DinnerPlanningError.forbidden }
        let state = workspace.dinnerPlanning
        var recipes = workspace.dinnerFavorites.map(\.template)
        if access.hasPaidTools { recipes += workspace.mealTemplates + state.acceptedDinners.map(\.template) }
        var seen = Set<UUID>()
        return recipes.filter {
            !$0.ingredients.isEmpty && MealEligibilityPolicy.evaluate(profile: state.preferences(for: access), template: $0).eligible
                && seen.insert($0.id).inserted
        }
    }

    public static func recordedPick(for lineID: UUID?, quantity: Quantity?, in shop: ShoppingLedger,
                                    at now: Date) -> (price: Money, date: Date)? {
        guard let lineID, shop.currentStop.name == shop.basis.branch,
              let pick = shop.priceForCurrentPick(lineID: lineID), pick.checkedAt <= now, pick.quantity == quantity,
              let amount = pick.includedTotal else { return nil }
        return (amount, pick.checkedAt)
    }

    /// Four open nights for a planner. A free preview only compares the two
    /// explicitly selected favorites on one date, without optimizing the week.
    public static func compare(days: [MealDay], recipes: [MealTemplate], prep: [UUID: Int],
                               lunch: Rational, allowRepeats: Bool, locks: [Int: UUID] = [:],
                               foods: [ThreeDinnerBasket.Food], cap: Money?, charges: Money?,
                               workspace: LedgerWorkspace, access: DinnerAccessContext,
                               startedAt: Date, now: Date) throws -> [Plan] {
        try access.validate(shopID: access.shopID, at: now, budget: true)
        guard let shop = workspace.shops.first(where: { $0.id == access.shopID }),
              case .local = access.scope else { throw DinnerPlanningError.forbidden }
        let free = !access.hasPaidTools
        if free {
            guard days.count == 1, recipes.count == 2, locks.isEmpty, !allowRepeats else {
                throw DinnerPlanningError.paidAccessRequired
            }
        } else if days.count != 4 { throw DinnerPlanningError.invalid("weekDays") }
        try validateDays(days)
        let library = try eligibleRecipes(workspace: workspace, access: access, at: now)
        let ids = Set(recipes.map(\.id))
        guard startedAt.timeIntervalSinceReferenceDate.isFinite, startedAt <= now, lunch >= .zero,
              (2...12).contains(recipes.count), ids.count == recipes.count, recipes.allSatisfy(library.contains),
              locks.allSatisfy({ days.indices.contains($0.key) && ids.contains($0.value) }),
              prep.allSatisfy({ ids.contains($0.key) && (0...1440).contains($0.value) }),
              cap?.minorUnits ?? 0 >= 0, charges?.minorUnits ?? 0 >= 0
        else { throw DinnerPlanningError.invalid("weekComparison") }
        let state = workspace.dinnerPlanning
        for day in days {
            guard day.timeZoneIdentifier == shop.basis.timeZoneIdentifier, canPlan(day, at: now),
                  !shop.mealOccurrences.contains(where: { $0.removedAt == nil && $0.scheduledDay?.hasSameCivilDate(as: day) == true }),
                  !state.weekNotes.contains(where: { $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day) })
            else { throw DinnerPlanningError.reviewRequired("openNights") }
        }
        let currency = shop.basis.currency
        let extra = charges ?? shop.basis.knownFees
        _ = try Currency.matching([currency, cap?.currency, extra?.currency] + foods.map { $0.offer?.price?.currency })
        try ThreeDinnerBasket.validateFoods(foods, recipes: recipes.map { ($0.id, $0) }, shop: shop, now: now)
        let identity = Dictionary(uniqueKeysWithValues: foods.flatMap { food in food.members.map { ($0, food.id) } })
        let selections = workspace.packSelections.filter { $0.shopID == shop.id }
        let available = try recipes.filter { recipe in
            let assigned = try recipe.servingGroups.reduce(Rational.zero) { try $0.adding($1.servings) }
            return try lunch < recipe.servings && assigned.adding(lunch) <= recipe.servings &&
                (lunch == .zero || recipe.servingGroups.count < 100)
        }

        // A checked line with a matching measured quantity is priced as picked.
        // It cannot be merged with new needs or counted twice as a pack offer.
        var picks: [UUID: (price: Money, date: Date)] = [:]
        for food in foods where food.members.isEmpty {
            picks[food.id] = recordedPick(for: food.existingLine, quantity: food.existingQuantity, in: shop, at: now)
        }
        func price(_ meals: [MealTemplate]) throws -> Plan {
            var basket = try ThreeDinnerBasket.price(meals.map { ($0.id, $0) }, foods: foods, identity: identity, currency: currency)
            for index in basket.lines.indices {
                let line = basket.lines[index]
                guard let pick = picks[line.id] else { continue }
                if let prior = line.cost { basket.subtotal = try basket.subtotal.subtracting(prior) }
                basket.subtotal = try basket.subtotal.adding(pick.price)
                var picked = line.food
                picked.offer = nil
                picked.source = nil
                picked.observedAt = pick.date
                basket.lines[index] = .init(food: picked, recipes: [], packs: nil, cost: pick.price)
            }
            let minutes = meals.compactMap { prep[$0.id] }
            let sum = minutes.reduce(0, +)
            let missing = basket.lines.filter { $0.cost == nil }.count
            let subtotal = missing == basket.lines.count ? nil : basket.subtotal
            let known: Money?
            if let extra, subtotal != nil || extra.minorUnits > 0 {
                known = try basket.subtotal.adding(extra)
            } else { known = subtotal }
            let review = Review(startedAt: startedAt, unpriced: missing, knownAmount: known, allChargesEntered: charges != nil,
                                prepMinutes: minutes.count == meals.count ? sum : nil, cap: cap)
            return Plan(days: days, recipes: meals, lines: basket.lines, subtotal: subtotal, charges: extra, review: review,
                        lunch: lunch, origin: access.namespace, actor: access.actorID, shopID: shop.id, revision: shop.revisionID,
                        planningRevision: state.revisionID, prepCount: minutes.count, knownMinutes: sum, packSelections: selections)
        }
        if free { return available.count == 2 ? try available.map { try price([$0]) } : [] }

        // Each unordered selection has one price and one time. Enumerate only
        // unlocked positions in library order and price a multiset once.
        var cheapest: Plan?, quickest: Plan?
        var chosen = Array<MealTemplate?>(repeating: nil, count: 4)
        for (index, id) in locks {
            guard let recipe = available.first(where: { $0.id == id }) else { return [] }
            chosen[index] = recipe
        }
        let limit = allowRepeats ? 2 : 1
        guard Dictionary(grouping: chosen.compactMap { $0 }, by: \.id).values.allSatisfy({ $0.count <= limit }) else { return [] }
        func search(_ position: Int, starting index: Int) throws {
            try Task.checkCancellation()
            if position == days.count {
                let plan = try price(chosen.compactMap { $0 })
                if let cap, let known = plan.review.knownAmount, known > cap { return }
                if cheapest.map({ cheaper(plan, than: $0) }) ?? true { cheapest = plan }
                if quickest.map({ quicker(plan, than: $0) }) ?? true { quickest = plan }
                return
            }
            if locks[position] != nil { return try search(position + 1, starting: index) }
            for i in index..<available.count {
                let recipe = available[i]
                guard chosen.filter({ $0?.id == recipe.id }).count < limit else { continue }
                chosen[position] = recipe
                try search(position + 1, starting: i)
                chosen[position] = nil
            }
        }
        try search(0, starting: 0)
        guard let cheapest, let quickest else { return [] }
        return [cheapest, quickest]
    }

    // Unknown prices or times cannot win by being silently treated as zero.
    private static func cheaper(_ lhs: Plan, than rhs: Plan) -> Bool {
        if (lhs.subtotal == nil) != (rhs.subtotal == nil) { return lhs.subtotal != nil }
        if lhs.review.unpriced != rhs.review.unpriced { return lhs.review.unpriced < rhs.review.unpriced }
        if let a = lhs.subtotal, let b = rhs.subtotal, a != b { return a < b }
        if lhs.prepCount != rhs.prepCount { return lhs.prepCount > rhs.prepCount }
        return lhs.knownMinutes < rhs.knownMinutes
    }

    private static func quicker(_ lhs: Plan, than rhs: Plan) -> Bool {
        if lhs.prepCount != rhs.prepCount { return lhs.prepCount > rhs.prepCount }
        if lhs.knownMinutes != rhs.knownMinutes { return lhs.knownMinutes < rhs.knownMinutes }
        return cheaper(lhs, than: rhs)
    }
}
