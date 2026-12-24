import CoreDomain
import Foundation

/// All trials use the same unreserved pantry snapshot. The extra lot exists only
/// in this calculation. A name can group questions, never establish stock.
struct OnePackPlanner {
    enum Key: Hashable {
        case product(UUID)
        case absent(String, UnitDimension)
    }

    struct Dish: Identifiable, Equatable {
        let review: PantryMealMatcher.Review
        let gap: PantryMealMatcher.IngredientReview
        let bundled: Bool
        var id: UUID { review.id }
        var recipe: MealTemplate { review.recipe }
    }

    struct Group: Identifiable, Equatable {
        let id: Key
        let name: String
        let unit: UnitOfMeasure
        var dishes: [Dish]
    }

    struct Quote: Equatable {
        let offer: PackOffer
        let source: String
        let observed: Date
        // Explicit confirmation applies only to the reviewed dishes.
        let dishes: [Dish]
    }

    struct Result: Identifiable, Equatable {
        enum Status: Int { case withinLimit, unknown, overLimit, insufficient }
        let group: Group
        let quote: Quote?
        let status: Status
        let alternatives: [Dish]
        let nights: [Dish]
        let limiting: [String]
        let exhaustive: Bool
        var id: Key { group.id }
    }

    let workspace: LedgerWorkspace
    let workspaceID: UUID
    let freeLots: [ConfirmedStockLot]
    let foodEvidence: [UUID: MealEligibilityEvidence]
    let groups: [Group]
    var pantryID: UUID?
    var reservations: [InventoryReservation] = []
    private(set) var reconciledUses: [UUID: Set<UUID>] = [:]

    var shop: ShoppingLedger? { workspace.shops.first { $0.id == workspace.selectedShopID } }
    var currency: Currency { shop?.basis.currency ?? .groceryDefault() }

    /// Only the exact contribution's reviewed use can release its promise.
    /// An active cook with no parts (or still unresolved use) is insufficient.
    mutating func accountForCook(_ draft: CookCompletionDraft, remainingUnresolved: [UUID]) {
        guard draft.ledgerID == workspaceID, draft.inventoryID == (pantryID ?? workspaceID),
              draft.recoveredMeal == nil,
              let list = workspace.shops.first(where: { $0.id == draft.shopID }),
              let meal = list.mealOccurrences.first(where: { $0.id == draft.meal.id && $0.removedAt == nil }),
              meal.ingredientContributionIDs == draft.meal.ingredientContributionIDs else { return }
        let unresolved = Set(remainingUnresolved)
        let byIngredient = Dictionary(grouping: draft.parts, by: \.contributionID)
        for id in meal.ingredientContributionIDs {
            guard let parts = byIngredient[id], !parts.isEmpty,
                  parts.allSatisfy({ !unresolved.contains($0.id) }) else { continue }
            reconciledUses[meal.id, default: []].insert(id)
        }
    }

    /// Physical holds are already excluded. Keep each planned amount separate
    /// until its ingredient use is reconciled or the meal is removed.
    private var availableLots: [ConfirmedStockLot] {
        var promised: [UUID: [StockAllocationEdge]] = [:]
        for list in workspace.shops {
            let active = Set(list.mealOccurrences.filter { $0.removedAt == nil }.map(\.id))
            guard !active.isEmpty else { continue }
            for revision in list.revisions {
                guard let receipt = revision.savedDinnerReceipt, receipt.workspaceID == workspaceID,
                      let meal = receipt.occurrenceID, active.contains(meal),
                      let stock = receipt.plannedStock, stock.originID == (pantryID ?? workspaceID) else { continue }
                for use in stock.uses where reconciledUses[meal]?.contains(use.needID) != true {
                    promised[use.lotID, default: []].append(use)
                }
            }
        }
        return freeLots.compactMap { lot in
            guard lot.source != .freezer else { return nil }
            guard let uses = promised[lot.id] else { return lot }
            var remaining = lot.usable.amount
            for use in uses {
                let quantity = Quantity(amount: use.amount, unit: use.unit, originalLiteral: use.amount.description)
                guard use.foodID == lot.foodID,
                      let taken = try? quantity.converted(to: lot.usable.unit, using: lot.usable.confirmedConversion),
                      let rest = try? remaining.subtracting(taken), rest > .zero else { return nil }
                remaining = rest
            }
            return ConfirmedStockLot(id: lot.id, foodID: lot.foodID, name: lot.name,
                usable: lot.usable.projectedBalance(remaining, named: lot.name), confirmedAt: lot.confirmedAt,
                source: lot.source, useFirst: lot.useFirst == true)
        }
    }

    func isCurrent(_ observed: Date, at now: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shop.flatMap { TimeZone(identifier: $0.basis.timeZoneIdentifier) } ?? .current
        return observed <= now && calendar.isDate(observed, inSameDayAs: now)
    }

    /// Never reuse an old subtotal, a multi-pack requirement, or its stock credits.
    /// Only an observed price per pack from this shop and business day can compete.
    func savedQuote(for group: Group, at now: Date) -> Quote? {
        guard let shop, case let .product(food) = group.id else { return nil }
        if let selection = try? workspace.currentPackSelection(shopID: shop.id, lineID: food, workspaceID: workspaceID),
           let offer = selection.selectedOffer, !selection.isNoPurchase,
           shop.lines.contains(where: { $0.id == food && !$0.isTrashed && !$0.isHandled && $0.tripPick == nil }),
           isCurrent(selection.reviewedAt, at: now), offer.price?.currency == currency {
            return Quote(offer: offer, source: selection.source, observed: selection.reviewedAt, dishes: group.dishes)
        }
        let planning = workspace.dinnerPlanning
        var quotes: [Quote] = []
        for dish in group.dishes {
            let sources = Set(planning.acceptedDinners.filter { $0.template == dish.recipe }.compactMap(\.sourceIdeaID))
            for idea in planning.ideas where sources.contains(idea.id) {
                for row in idea.supplyEvidence ?? [] {
                    guard row.id == dish.gap.id, row.ingredientName == dish.gap.ingredient.name, row.foodID == food,
                          row.workspaceID == workspaceID, row.shopID == shop.id, row.basisRevision == shop.basisRevision,
                          let observed = row.observedAt, isCurrent(observed, at: now), let source = row.source,
                          let offer = row.pack, offer.price?.currency == currency,
                          MealEligibilityPolicy.evaluateFood(profile: planning.privateMealPreferences,
                              labels: [offer.label], evidence: row.foodDetails).eligible else { continue }
                    quotes.append(Quote(offer: offer, source: source, observed: observed, dishes: group.dishes))
                }
            }
        }
        guard let first = quotes.first, quotes.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func ranked(limit: Money, entered: [Key: Quote], at now: Date) -> [Result] {
        guard limit.currency == currency, limit.minorUnits >= 0 else { return [] }
        let stock = availableLots
        return groups.map { group in
            let quote = entered[group.id] ?? savedQuote(for: group, at: now)
            return compare(group, quote: quote, limit: limit, now: now, stock: stock)
        }.sorted { a, b in
            if a.status != b.status { return a.status.rawValue < b.status.rawValue }
            if a.nights.count != b.nights.count { return a.nights.count > b.nights.count }
            if a.alternatives.count != b.alternatives.count { return a.alternatives.count > b.alternatives.count }
            let left = a.quote?.offer.price?.minorUnits ?? .max, right = b.quote?.offer.price?.minorUnits ?? .max
            if left != right { return left < right }
            return a.group.name.localizedStandardCompare(b.group.name) == .orderedAscending
        }
    }

    private func compare(_ group: Group, quote: Quote?, limit: Money, now: Date, stock: [ConfirmedStockLot]) -> Result {
        guard let quote, isCurrent(quote.observed, at: now), let size = quote.offer.usableQuantity, size.amount > .zero,
              quote.offer.price.map({ $0.currency == currency && (0...1_000_000_000).contains($0.minorUnits) }) ?? true,
              quote.dishes.allSatisfy(group.dishes.contains) else {
            return Result(group: group, quote: nil, status: .unknown, alternatives: [], nights: [], limiting: [], exhaustive: true)
        }
        let product: UUID
        switch group.id {
        case .product(let id): product = id
        case .absent: product = UUID()
        }
        let usable = Quantity(amount: size.amount, unit: size.unit, originalLiteral: size.originalLiteral,
                              confirmedConversion: quote.offer.confirmedConversion ?? size.confirmedConversion)
        let pack = ConfirmedStockLot(id: UUID(), foodID: product, name: quote.offer.label, usable: usable, confirmedAt: quote.observed)
        let relevant = Set(quote.dishes.flatMap { $0.review.ingredients.compactMap(\.foodID) })
        let lots = stock.filter { relevant.contains($0.foodID) } + [pack]
        let trials = quote.dishes.compactMap { dish -> Trial? in
            var links: [UUID: UUID] = [:]
            var needs: [StockNeed] = []
            for row in dish.review.ingredients {
                guard let amount = row.ingredient.quantity, amount.amount > .zero,
                      let food = row.foodID ?? (row.id == dish.gap.id ? product : nil) else { return nil }
                links[row.id] = food
                // Copies of a saved recipe can retain the original ingredient IDs.
                needs.append(StockNeed(id: UUID(), foodID: food, name: row.ingredient.name, amount: amount, priority: .required))
            }
            // Recheck the new label, count measure, exclusions and product evidence.
            // Pantry evidence for the old product cannot certify a newly entered pack.
            var evidence = foodEvidence
            evidence[product] = nil
            guard MealEligibilityPolicy.evaluateFood(profile: workspace.dinnerPlanning.privateMealPreferences,
                    labels: [pack.name], evidence: nil).eligible,
                  let review = try? PantryMealMatcher.review(recipe: dish.recipe, reviewedFoods: links, globallyFreeLots: lots,
                      unresolvedFoods: [], profile: workspace.dinnerPlanning.privateMealPreferences,
                      foodEvidence: evidence, firstLotID: pack.id),
                  review.allIngredientsCovered else { return nil }
            return Trial(dish: dish, needs: needs)
        }
        let result = Self.bestSet(trials, lots: lots)
        let status: Result.Status
        if trials.isEmpty { status = .insufficient }
        else if let price = quote.offer.price { status = price.minorUnits <= limit.minorUnits ? .withinLimit : .overLimit }
        else { status = .unknown }
        return Result(group: group, quote: quote, status: status, alternatives: trials.map(\.dish), nights: result.nights,
                      limiting: result.limiting, exhaustive: result.exhaustive)
    }

    private struct Trial {
        let dish: Dish
        let needs: [StockNeed]
    }

    /// Search subsets, including those that skip the top-ranked recipe. Every
    /// candidate set pays for *all* its ingredients together, including any
    /// pantry remainder that reduced the individual pack shortfalls.
    private static func bestSet(_ trials: [Trial], lots: [ConfirmedStockLot]) -> (nights: [Dish], limiting: [String], exhaustive: Bool) {
        var best: [Trial] = []
        var checks = 0
        var complete = true
        func blockers(_ selection: [Trial]) -> [String]? {
            let needs = selection.flatMap(\.needs)
            let products = Set(needs.map(\.foodID))
            let stock = lots.filter { products.contains($0.foodID) }
            guard let allocation = try? ConfirmedStockAllocator.allocate(lots: stock, needs: needs) else { return nil }
            // A second dinner can reach a sibling lot that neither individual
            // trial used. Its count still has to mean the same thing.
            for edge in allocation.allocations where edge.unit == .count && edge.amount > .zero {
                guard let lot = stock.first(where: { $0.id == edge.lotID }),
                      let trial = selection.first(where: { $0.needs.contains(where: { $0.id == edge.needID }) }),
                      let index = trial.needs.firstIndex(where: { $0.id == edge.needID }) else { return nil }
                let ingredient = trial.dish.review.ingredients[index].ingredient
                guard let quantity = ingredient.quantity else { return nil }
                let measure = GroceryCountMeasure(quantity: quantity,
                    literal: ingredient.reviewedGroceryCountLabel ?? quantity.originalLiteral, name: ingredient.name)
                let supply = GroceryCountMeasure(quantity: lot.usable, literal: lot.usable.originalLiteral, name: lot.name)
                guard measure.agrees(with: supply) else { return [ingredient.name] }
            }
            return zip(needs, allocation.demands).compactMap { need, coverage in
                coverage.issues.isEmpty && coverage.allocated != nil && coverage.shortfall == .zero ? nil : need.name
            }
        }
        func visit(_ start: Int, _ chosen: [Trial]) {
            for i in start..<trials.count {
                guard chosen.count + trials.count - i > best.count else { return }
                // Keep large private collections responsive and label a lower bound.
                guard checks < 2048, chosen.count < 31 else { complete = false; return }
                checks += 1
                let next = chosen + [trials[i]]
                guard blockers(next)?.isEmpty == true else { continue }
                if next.count > best.count { best = next }
                visit(i + 1, next)
            }
        }
        visit(0, [])
        let chosen = Set(best.map { $0.dish.id })
        var limiting = Set<String>()
        for trial in trials where !chosen.contains(trial.dish.id) {
            limiting.formUnion(blockers(best + [trial]) ?? [])
        }
        return (best.map(\.dish), limiting.sorted(), complete)
    }
}

extension OnePackPlanner {
    private func cookedDays(for shop: ShoppingLedger) -> Set<String> {
        Set(reservations.compactMap { claim in
            guard let dinner = claim.cookedDinner, dinner.ledgerID == workspaceID, dinner.shopID == shop.id,
                  claim.state == .active || dinner.servedAt != nil else { return nil }
            return dinner.day.iso8601
        })
    }

    /// Dates are civil days at the destination. Never overwrite an existing
    /// dinner or fill an away day just to make the combinations fit.
    func dates(for result: Result, from now: Date) -> [MealDay] {
        guard let shop, let zone = TimeZone(identifier: shop.basis.timeZoneIdentifier) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = calendar.startOfDay(for: now)
        var occupied = cookedDays(for: shop)
        // Batch weeks schedule two cooking sessions, each feeding several dates.
        let active = Set(shop.mealOccurrences.filter { $0.removedAt == nil }.map(\.id))
        for receipt in workspace.dinnerPlanning.applyReceipts where receipt.proposal.shopID == shop.id {
            let proposal = receipt.proposal
            guard let week = proposal.batchWeek else { continue }
            for (offset, day) in week.days.enumerated() where day.diners > 0 {
                guard let session = week.sessionIndex(on: offset), proposal.changes.indices.contains(session),
                      case let .choose(cook) = proposal.changes[session], active.contains(cook.occurrenceID) else { continue }
                guard let date = try? week.date(offset) else { return [] }
                occupied.insert(date.iso8601)
            }
        }
        var days: [MealDay] = []
        for offset in 0..<31 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start),
                  let day = try? MealDay(date: date, timeZoneIdentifier: zone.identifier),
                  !occupied.contains(day.iso8601),
                  !shop.mealOccurrences.contains(where: { $0.removedAt == nil && $0.scheduledDay?.hasSameCivilDate(as: day) == true }),
                  !workspace.dinnerPlanning.weekNotes.contains(where: {
                      $0.shopID == shop.id && $0.kind == .away && $0.day.hasSameCivilDate(as: day)
                  }) else { continue }
            days.append(day)
            if days.count == result.nights.count { break }
        }
        return days.count == result.nights.count ? days : []
    }

    /// Recreate the winning allocation in dinner order. Only real pantry lots
    /// can become planned uses. A hypothetical purchase never enters inventory.
    private func plannedUses(for dinners: [Dish]) throws -> [UUID: [StockAllocationEdge]] {
        var needs: [StockNeed] = []
        var owners: [UUID: (dish: UUID, ingredient: UUID)] = [:]
        for dish in dinners {
            for row in dish.review.ingredients {
                guard let food = row.foodID, let amount = row.ingredient.quantity else { continue }
                let id = UUID()
                owners[id] = (dish.id, row.id)
                needs.append(StockNeed(id: id, foodID: food, name: row.ingredient.name, amount: amount, priority: .required))
            }
        }
        let foods = Set(needs.map(\.foodID))
        let allocation = try ConfirmedStockAllocator.allocate(lots: availableLots.filter { foods.contains($0.foodID) }, needs: needs)
        var uses: [UUID: [StockAllocationEdge]] = [:]
        for edge in allocation.allocations where edge.amount > .zero {
            guard let owner = owners[edge.needID] else { throw DinnerPlanningError.stalePreview }
            uses[owner.dish, default: []].append(StockAllocationEdge(lotID: edge.lotID, needID: owner.ingredient,
                foodID: edge.foodID, unit: edge.unit, amount: edge.amount))
        }
        return uses
    }

    /// Commit through one LedgerModel change. The only new grocery is the pack
    /// the shopper explicitly chose. No physical deduction or stock hold here.
    func applying(_ result: Result, limit: Money, entered: [Key: Quote], addPack: Bool,
                  days: [MealDay], access: DinnerAccessContext, phase: BasketPhase, now: Date,
                  catalog: [MealTemplate]) throws -> LedgerWorkspace {
        guard let shop, access.scope == .local(workspaceID: workspaceID), phase == .draft,
              addPack, result.status == .withinLimit, !result.nights.isEmpty,
              let pack = result.quote?.offer, let size = pack.usableQuantity, let price = pack.price,
              ranked(limit: limit, entered: entered, at: now).contains(result) else { throw DinnerPlanningError.stalePreview }
        try access.validate(shopID: shop.id, at: now, applying: true)
        var next = workspace
        if !days.isEmpty {
            guard access.hasPaidTools else { throw DinnerPlanningError.paidAccessRequired }
            guard dates(for: result, from: now) == days else { throw DinnerPlanningError.stalePreview }
            let uses = try plannedUses(for: result.nights)
            for (dish, day) in zip(result.nights, days) {
                let registry = dish.bundled ? catalog : nil
                let stock = DinnerGroceryReceipt.PlannedStock(originID: pantryID ?? workspaceID, uses: uses[dish.id] ?? [])
                let selection = try SavedDinnerReview(recipe: dish.recipe, action: .plan(day: day, servings: dish.recipe.servings),
                    workspace: next, access: access, phase: phase, at: now,
                    catalog: registry, plannedStock: stock)
                try selection.apply(to: &next, access: access, phase: phase, at: now, catalog: registry)
            }
        }
        guard let index = next.shops.firstIndex(where: { $0.id == shop.id }) else { throw DinnerPlanningError.stalePreview }
        let exclusions = Set(result.nights.flatMap { $0.recipe.exclusions + $0.gap.ingredient.exclusions })
        let lineID: UUID
        if days.isEmpty {
            lineID = try next.shops[index].addManualLine(name: result.group.name, quantity: size,
                notes: pack.label, exclusions: exclusions.sorted(), at: now)
        } else {
            let purpose = result.nights.map { $0.recipe.title }.joined(separator: " · ")
            let label = purpose.utf8.count <= 512 ? purpose : String(result.nights[0].recipe.title.prefix(100))
            let source = try next.shops[index].addProtectedNeed(name: result.group.name, quantity: size, purpose: label,
                notes: pack.label, exclusions: exclusions.sorted(), at: now)
            guard let line = next.shops[index].contributions.first(where: { $0.id == source })?.lineID else {
                throw DinnerPlanningError.stalePreview
            }
            lineID = line
        }
        let revision = next.shops[index].revisionID
        try next.setListEstimate(price, lineID: lineID, shopID: shop.id, expectedRevision: revision, wholePacks: true)
        return next
    }
}
