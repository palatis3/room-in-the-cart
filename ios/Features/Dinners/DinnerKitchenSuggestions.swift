import CoreDomain
import Foundation

func kitchenPlanText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "KitchenSuggestions")
}
func kitchenPlanFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: kitchenPlanText(key), locale: .current, arguments: arguments)
}

/// A spelling match is only a question. The adult must confirm that the food
/// and its form work for the listed recipes before it contributes to a plan.
struct DinnerKitchenFood: Identifiable, Equatable, Sendable {
    typealias Member = ThreeDinnerBasket.Member
    let id: UUID
    let name: String
    let free: Quantity
    let amounts: [Member: Rational]
    let titles: [String]

    static func candidates(recipes: [MealTemplate], supply: DinnerPantrySupply.Snapshot,
                           profile: MealPreferenceProfile?, excluding: Set<String> = []) -> [Self] {
        let byLabel = Dictionary(grouping: supply.foods, by: { key($0.name) })
        let byID = Dictionary(grouping: supply.foods, by: \.id)
        guard Set(supply.globallyFreeLots.map(\.id)).count == supply.globallyFreeLots.count else { return [] }
        let stock = Dictionary(grouping: supply.globallyFreeLots, by: \.foodID)
        var ingredients: [String: [(MealTemplate, MealIngredient)]] = [:]
        for recipe in recipes where MealEligibilityPolicy.evaluate(profile: profile, template: recipe).eligible {
            for ingredient in recipe.ingredients where ingredient.notes.isEmpty && ingredient.exclusions.isEmpty &&
                recipe.exclusions.isEmpty && ingredient.quantity != nil {
                ingredients[key(ingredient.name), default: []].append((recipe, ingredient))
            }
        }
        return ingredients.keys.sorted().compactMap { label in
            guard !excluding.contains(label), let rows = ingredients[label], let records = byLabel[label],
                  let food = records.first, Set(records.map(\.id)).count == 1, byID[food.id]?.count == records.count,
                  !supply.unresolvedFoodIDs.contains(food.id), let lots = stock[food.id], let first = lots.first,
                  MealEligibilityPolicy.evaluateFood(profile: profile, labels: [food.name], evidence: nil).eligible
            else { return nil }
            let unit = first.usable.unit
            var available = Rational.zero
            for lot in lots {
                guard lot.source != .freezer, key(lot.name) == label, lot.usable.unit == unit,
                      let sum = try? available.adding(lot.usable.amount) else { return nil }
                available = sum
            }
            guard available > .zero else { return nil }
            var amounts: [Member: Rational] = [:], titles: [String] = []
            for (recipe, ingredient) in rows {
                guard let quantity = ingredient.quantity, quantity.amount > .zero, quantity.unit.dimension == unit.dimension,
                      let amount = try? quantity.converted(to: unit) else { continue }
                if unit == .count {
                    let measure = GroceryCountMeasure(quantity: quantity, literal: quantity.originalLiteral, name: ingredient.name)
                    guard measure == .plain,
                          ingredient.originalWording.map({ GroceryCountMeasure(quantity: quantity, literal: $0, name: ingredient.name) == .plain }) != false,
                          lots.allSatisfy({ GroceryCountMeasure(quantity: $0.usable, literal: $0.usable.originalLiteral, name: $0.name) == .plain })
                    else { continue }
                }
                amounts[Member(recipe.id, ingredient.id)] = amount
                if !titles.contains(recipe.title) { titles.append(recipe.title) }
            }
            guard !amounts.isEmpty else { return nil }
            return Self(id: food.id, name: food.name,
                free: Quantity(amount: available, unit: unit, originalLiteral: available.description),
                amounts: amounts, titles: titles)
        }
    }

    static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    struct Balance: Identifiable, Equatable, Sendable {
        let food: DinnerKitchenFood
        let needed: Quantity
        let gap: Quantity
        var id: UUID { food.id }

        /// A combined price requires a single reviewed grocery covering every
        /// selected need. Never carry a quote across split or existing lines.
        func packEstimate(lines: [ThreeDinnerBasket.Line], recipes: [MealTemplate]) throws -> (Int64, Money)? {
            let activeIDs = Set(recipes.map(\.id))
            let inputs = Set(food.amounts.keys.filter { activeIDs.contains($0.recipe) })
            let matches = lines.filter { !$0.food.members.isDisjoint(with: inputs) }
            guard gap.amount > .zero, matches.count == 1, let line = matches.first, line.food.existingLine == nil,
                  Set(line.food.members.filter { activeIDs.contains($0.recipe) }) == inputs, line.cost != nil,
                  let offer = line.food.offer, let price = offer.price, let pack = offer.usableQuantity,
                  GroceryCountMeasure(quantity: pack, literal: pack.originalLiteral, name: line.food.name) == .plain
            else { return nil }
            guard let size = try pack.converted(to: gap.unit, using: offer.confirmedConversion),
                  size > .zero else { return nil }
            let count = try gap.amount.divided(by: size).roundedUp()
            return (count, try price.multiplied(by: count))
        }
    }

    /// Repeated dinners count repeatedly. The canonical free balance is
    /// subtracted only once, after summing all four nights.
    func balance(for recipes: [MealTemplate]) throws -> Balance? {
        var total = Rational.zero
        for recipe in recipes {
            for item in recipe.ingredients {
                if let amount = amounts[Member(recipe.id, item.id)] { total = try total.adding(amount) }
            }
        }
        guard total > .zero else { return nil }
        let gap = try total.subtractingClampedToZero(free.amount)
        return Balance(food: self,
            needed: .init(amount: total, unit: free.unit, originalLiteral: total.description),
            gap: .init(amount: gap, unit: free.unit, originalLiteral: gap.description))
    }
}

/// Propose an additional arrangement for the existing four-night comparison.
/// Only WeekComparison can admit, price and prepare any proposed arrangement.
enum DinnerKitchenWeek {
    struct Score: Equatable, Comparable {
        let covered: Int
        let gaps: Int
        static func < (a: Self, b: Self) -> Bool {
            a.gaps == b.gaps ? a.covered < b.covered : a.gaps > b.gaps
        }
    }

    /// Other recipe demand stays separate unless the grocery editor explicitly
    /// combined it. Preserve unmeasured ingredients as unresolved.
    struct OtherNeed: Identifiable {
        let id: UUID
        let name: String
        let amount: Quantity?
    }

    static func otherNeeds(_ plan: WeekComparison.Plan, foods: [DinnerKitchenFood]) -> [OtherNeed] {
        let matched = Set(foods.flatMap { $0.amounts.keys })
        return plan.lines.compactMap { line in
            let other = line.food.members.subtracting(matched)
            guard !other.isEmpty else { return nil }
            let items = plan.recipes.flatMap { recipe in
                recipe.ingredients.filter { other.contains(.init(recipe.id, $0.id)) }
            }
            guard !items.isEmpty else { return nil }
            let unknown = OtherNeed(id: line.id, name: line.food.name, amount: nil)
            guard let first = items.first?.quantity else { return unknown }
            var total = Rational.zero
            for item in items {
                guard let value = item.quantity, value.unit.dimension == first.unit.dimension,
                      let amount = try? value.converted(to: first.unit), let sum = try? total.adding(amount)
                else { return unknown }
                if value.unit == .count {
                    guard GroceryCountMeasure(quantity: value, literal: value.originalLiteral, name: item.name) == .plain,
                          item.originalWording.map({ GroceryCountMeasure(quantity: value, literal: $0, name: item.name) == .plain }) != false
                    else { return unknown }
                }
                total = sum
            }
            return OtherNeed(id: line.id, name: line.food.name,
                amount: .init(amount: total, unit: first.unit, originalLiteral: total.description))
        }
    }

    static func score(_ recipes: [MealTemplate], foods: [DinnerKitchenFood]) throws -> Score {
        let reviewed = Set(foods.flatMap { $0.amounts.keys })
        var gaps = 0, covered = 0
        for recipe in recipes {
            for line in recipe.ingredients where !reviewed.contains(.init(recipe.id, line.id)) { gaps += 1 }
        }
        for food in foods {
            guard let row = try food.balance(for: recipes) else { continue }
            if row.gap.amount == .zero { covered += 1 } else { gaps += 1 }
        }
        return Score(covered: covered, gaps: gaps)
    }

    /// Select one night at a time with the locked nights already accounted
    /// for. This is a suggestion, never a claim of a global minimum.
    static func propose(recipes: [MealTemplate], foods: [DinnerKitchenFood], pins: [Int: UUID],
                        repeats: Bool, lunch: Rational) throws -> [Int: UUID]? {
        guard !foods.isEmpty, pins.keys.allSatisfy((0..<4).contains) else { return nil }
        let available = try recipes.filter { recipe in
            let assigned = try recipe.servingGroups.reduce(Rational.zero) { try $0.adding($1.servings) }
            return try lunch < recipe.servings && assigned.adding(lunch) <= recipe.servings &&
                (lunch == .zero || recipe.servingGroups.count < 100)
        }
        var choices = pins
        var meals = pins.keys.sorted().compactMap { index in available.first { $0.id == pins[index] } }
        guard meals.count == pins.count else { return nil }
        for index in 0..<4 where choices[index] == nil {
            var best: (MealTemplate, Score)?
            for recipe in available where meals.filter({ $0.id == recipe.id }).count < (repeats ? 2 : 1) {
                let candidate = try score(meals + [recipe], foods: foods)
                if best.map({ candidate > $0.1 }) ?? true { best = (recipe, candidate) }
            }
            guard let recipe = best?.0 else { return nil }
            choices[index] = recipe.id
            meals.append(recipe)
        }
        return choices
    }

    static func preferred(_ plans: [WeekComparison.Plan], foods: [DinnerKitchenFood]) throws -> WeekComparison.Plan? {
        var best: (WeekComparison.Plan, Score)?
        for plan in plans {
            let value = try score(plan.recipes, foods: foods)
            if let (prior, score) = best {
                guard value >= score else { continue }
                if value == score {
                    if plan.review.unpriced > prior.review.unpriced { continue }
                    if plan.review.unpriced == prior.review.unpriced {
                        guard let lhs = plan.subtotal, let rhs = prior.subtotal, lhs < rhs else { continue }
                    }
                }
            }
            best = (plan, value)
        }
        return best?.0
    }
}

/// Independent, session-only shopping quantities. Never write these back to
/// meal ingredients or count pre-existing list demand a second time.
struct DinnerKitchenChecklist: Equatable {
    struct Row: Equatable, Identifiable {
        enum ID: Hashable { case shortage(UUID), ingredient(UUID) }
        let id: ID
        let name: String
        let amount: Quantity?
        let packs: Int64?
        let cost: Money?

        var text: String {
            let label = name.components(separatedBy: .newlines).joined(separator: " ")
            let price = cost.map { dinnerMoney($0) } ?? dinnerPlanText("Unpriced")
            let count = packs.map { dinnerPlanFormat("Whole packs: %lld", $0) }
            return [label, dinnerQuantity(amount, named: name), count, price].compactMap { $0 }.joined(separator: " · ")
        }
    }

    let days: [MealDay]
    let recipes: [MealTemplate]
    let basis: DinnerPantrySupply.Basis
    let balances: [DinnerKitchenFood.Balance]
    let rows: [Row]
    let subtotal: Money?
    var missing: Int { rows.filter { $0.cost == nil }.count }

    var priceLabel: String {
        kitchenPlanFormat("Known grocery subtotal · %@", dinnerMoney(subtotal))
    }

    func text(checked: Set<Row.ID>) -> String {
        let title = kitchenPlanText("Four dinners · shopping checklist")
        let limits = kitchenPlanText("Excludes existing list items, fees and tax. Check unknown amounts and prices.")
        return ([title] + rows.map { (checked.contains($0.id) ? "☑ " : "☐ ") + $0.text } +
                [priceLabel, limits]).joined(separator: "\n")
    }

    /// Re-run at review, confirmation and copy. The native preview verifies the
    /// actor, shop, prices, revision and full meal sources without applying them.
    static func make(plan: WeekComparison.Plan, selected: [MealTemplate], confirmed: [DinnerKitchenFood],
                     supply: DinnerPantrySupply.Snapshot, basis: DinnerPantrySupply.Basis,
                     workspace: LedgerWorkspace, access: DinnerAccessContext, phase: BasketPhase,
                     now: Date, lunchName: String) throws -> Self {
        guard supply.basis == basis, plan.days.allSatisfy({ WeekComparison.canPlan($0, at: now) }),
              let shop = workspace.shops.first(where: { $0.id == access.shopID }),
              plan.recipes.allSatisfy(selected.contains),
              plan.lines.allSatisfy({ ($0.food.observedAt ?? now) <= now })
        else { throw DinnerPlanningError.stalePreview }
        _ = try plan.preview(lunchName: lunchName, workspace: workspace, access: access, phase: phase, at: now)

        let existing = Set(shop.lines.filter { !$0.isTrashed && !$0.isHandled }.map { DinnerKitchenFood.key($0.name) })
        let candidates = DinnerKitchenFood.candidates(recipes: selected, supply: supply,
            profile: workspace.dinnerPlanning.preferences(for: access), excluding: existing)
        let ids = Set(confirmed.map(\.id))
        guard ids.count == confirmed.count, candidates.filter({ ids.contains($0.id) }) == confirmed
        else { throw DinnerPlanningError.stalePreview }

        let balances = try confirmed.compactMap { try $0.balance(for: plan.recipes) }
        guard !balances.isEmpty else { throw DinnerPlanningError.stalePreview }
        var rows: [Row] = []
        for row in balances where row.gap.amount > .zero {
            let estimate = try row.packEstimate(lines: plan.lines, recipes: plan.recipes)
            rows.append(Row(id: .shortage(row.id), name: row.food.name, amount: row.gap,
                            packs: estimate?.0, cost: estimate?.1))
        }

        // Reuse a whole-line price only when every active member still needs
        // buying. Partial lines and mixed existing demand have no transferable price.
        let inputs = Set(confirmed.flatMap { $0.amounts.keys })
        let lines = Dictionary(uniqueKeysWithValues: plan.lines.map { ($0.id, $0) })
        for need in DinnerKitchenWeek.otherNeeds(plan, foods: confirmed) {
            guard let line = lines[need.id] else { throw DinnerPlanningError.stalePreview }
            let plainPack = line.food.offer?.usableQuantity.map {
                GroceryCountMeasure(quantity: $0, literal: $0.originalLiteral, name: need.name) == .plain
            } == true
            let priced = need.amount != nil && plainPack && line.food.existingLine == nil &&
                line.food.members.isDisjoint(with: inputs) && line.cost != nil
            rows.append(Row(id: .ingredient(need.id), name: need.name, amount: need.amount,
                            packs: priced ? line.packs : nil, cost: priced ? line.cost : nil))
        }
        let costs = rows.compactMap(\.cost)
        let zero = Money(minorUnits: 0, currency: shop.basis.currency)
        let subtotal = try costs.reduce(zero) { try $0.adding($1) }
        return Self(days: plan.days, recipes: plan.recipes, basis: basis, balances: balances, rows: rows,
                    subtotal: costs.isEmpty && !rows.isEmpty ? nil : subtotal)
    }
}
