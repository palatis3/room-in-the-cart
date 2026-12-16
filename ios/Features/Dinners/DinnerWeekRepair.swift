import Foundation
import CoreDomain

/// A shortage is tied to a reviewed demand, not a food label. The list of
/// ingredients still to get is informational and never increases stock.
struct DinnerRepairGap: Equatable, Identifiable {
    let id: UUID
    let foodID: UUID
    let name: String
    let amount: Quantity
}

struct DinnerRepairTopUp: Identifiable, Equatable {
    let id: UUID
    let name: String
    let amount: Quantity?
    let packSize: Quantity?
    let extraPacks: Int64?

    static func group(_ gaps: [DinnerRepairGap], offers: [UUID: PackOffer]) -> [Self] {
        // Round once per food even if more than one dinner came up short.
        Dictionary(grouping: gaps, by: \.foodID).compactMap { food, rows -> Self? in
            guard let first = rows.first else { return nil }
            let unit = first.amount.unit
            let total = try? rows.reduce(Rational.zero) { sum, gap in
                guard let value = try gap.amount.converted(to: unit) else { throw PickupError.missingConversion }
                return try sum.adding(value)
            }
            let amount = total.map { Quantity(amount: $0, unit: unit, originalLiteral: $0.description) }
            let offer = offers[food]
            var count: Int64?
            if let total, let size = try? offer?.usableQuantity?.converted(to: unit, using: offer?.confirmedConversion),
               size > .zero {
                count = try? total.divided(by: size).roundedUp()
            }
            return Self(id: food, name: first.name, amount: amount,
                        packSize: offer?.usableQuantity, extraPacks: count)
        }.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }
}

struct DinnerWeekRepair {
    struct Dinner: Identifiable {
        let id: UUID
        let title: String
        let day: MealDay
        let locked: Bool
        let gaps: [DinnerRepairGap]
        let unknown: Bool
        let useFirst: [String]
        let leadMinutes: Int?
        var ready: Bool { gaps.isEmpty && !unknown }
    }
    enum Trigger: Equatable {
        case cancelled(MealDay)
        case replenish(MealDay)
    }
    struct Option: Identifiable {
        let id: [Int]
        let moves: [UUID: MealDay]
        let review: DinnerWeekChange
    }
    let basis: DinnerWeekBasis
    let days: [MealDay]
    let blocked: Set<MealDay>
    let dinners: [Dinner]
    let protected: [String]
    let pendingPrep: [DinnerPrepTask]
    let topUps: [DinnerRepairTopUp]
    let hasPackReviews: Bool

    var firstShortage: MealDay? { dinners.first { !$0.gaps.isEmpty }?.day }

    /// A fixed dinner can still have prep due on the canceled night, even
    /// when the dinner itself sits just outside this week.
    func fixedPrep(on day: MealDay, locked: Set<UUID>) -> DinnerPrepTask? {
        let movable = Set(dinners.filter { !$0.locked && !locked.contains($0.id) }.map(\.id))
        return pendingPrep.first { task in
            guard !movable.contains(task.occurrenceID) else { return false }
            guard let due = try? MealDay(date: task.dueDate(), timeZoneIdentifier: day.timeZoneIdentifier) else { return true }
            return due == day
        }
    }

    /// Search at most seven dated slots. Exclude nights with fixed plans before
    /// enumerating moves. Keep all dinners and prefer the existing dinner nights.
    func ranked(_ trigger: Trigger, locked: Set<UUID>) -> [[UUID: MealDay]] {
        let affected: [Dinner]
        var available = days.filter { !blocked.contains($0) }
        switch trigger {
        case .cancelled(let day):
            guard fixedPrep(on: day, locked: locked) == nil else { return [] }
            available.removeAll { $0 == day }
            affected = dinners.filter { $0.day == day }
        case .replenish(let day):
            affected = dinners.filter { !$0.gaps.isEmpty && $0.day.iso8601 < day.iso8601 }
        }
        guard !affected.isEmpty, !affected.contains(where: { $0.locked || locked.contains($0.id) }) else { return [] }
        let movable = dinners.filter { !$0.locked && !locked.contains($0.id) }
        let fixed = Set(dinners.filter { $0.locked || locked.contains($0.id) }.map(\.day))
        available.removeAll { fixed.contains($0) }
        guard available.count >= movable.count, movable.count <= 7 else { return [] }
        let calendar = Dictionary(uniqueKeysWithValues: days.enumerated().map { ($0.element, $0.offset) })
        let original = movable.compactMap { calendar[$0.day] }
        guard original.count == movable.count else { return [] }
        let affectedDays = Set(affected.map(\.day))
        let originalIndices = Set(original)
        let choices = movable.map { meal in
            available.compactMap { target -> Int? in
                if case .replenish(let day) = trigger {
                    if !meal.gaps.isEmpty && target.iso8601 < day.iso8601 { return nil }
                    if meal.unknown && meal.gaps.isEmpty && target != meal.day { return nil }
                    if affectedDays.contains(target) && !meal.ready { return nil }
                }
                if let task = pendingPrep.first(where: { $0.occurrenceID == meal.id }) {
                    guard let due = try? task.moved(to: target).dueDate(),
                          let dueDay = try? MealDay(date: due, timeZoneIdentifier: target.timeZoneIdentifier) else { return nil }
                    switch trigger {
                    case .cancelled(let day) where dueDay == day: return nil
                    case .replenish(let day) where !meal.gaps.isEmpty && dueDay.iso8601 < day.iso8601: return nil
                    default: break
                    }
                }
                return calendar[target]
            }
        }
        var ranked: [(score: [Int], slots: [Int])] = []
        func search(_ slots: [Int], firstFood: Int, changes: Int, distance: Int) {
            let i = slots.count
            if i == movable.count {
                let lost = originalIndices.subtracting(slots).count
                ranked.append(([lost, firstFood, changes, distance], slots))
                return
            }
            for slot in choices[i] where !slots.contains(slot) {
                search(slots + [slot], firstFood: firstFood + (movable[i].useFirst.isEmpty ? 0 : slot),
                       changes: changes + (slot == original[i] ? 0 : 1), distance: distance + abs(slot - original[i]))
            }
        }
        search([], firstFood: 0, changes: 0, distance: 0)
        ranked.sort { lhs, rhs in
            lhs.score == rhs.score ? lhs.slots.lexicographicallyPrecedes(rhs.slots) : lhs.score.lexicographicallyPrecedes(rhs.score)
        }
        // Compare distinct outcomes for the affected dinners. Changes to an
        // unrelated dinner alone do not make a useful second suggestion.
        let targets = movable.indices.filter { affectedDays.contains(movable[$0].day) }
        var seen = Set<[Int]>()
        var result: [[UUID: MealDay]] = []
        for item in ranked {
            guard seen.insert(targets.map { item.slots[$0] }).inserted else { continue }
            var moves: [UUID: MealDay] = [:]
            for i in movable.indices where item.slots[i] != original[i] { moves[movable[i].id] = days[item.slots[i]] }
            result.append(moves)
            if result.count == 12 { break }
        }
        return result
    }
}

extension DinnerFeatureModel {
    func weekRepair(start: MealDay, pickup: PickupModel) throws -> DinnerWeekRepair {
        let basis = try DinnerWeekBasis(model: self, pickup: pickup)
        guard let shop, let ledger = pickup.recoveryLedger, let workspaceID = localIdeaWorkspaceID,
              start.timeZoneIdentifier == shop.basis.timeZoneIdentifier else { throw DinnerPlanningError.forbidden }
        let week = try week(start: start)
        let current = try currentMeals(pickup: pickup)
        let days = week.days.filter { $0.day.iso8601 >= basis.today.iso8601 }
        let journey = pickup.journeys.first { $0.id == shop.id }
        let placed = basis.phase == .reportedPlaced
        let stock = try DinnerRepairStock(journey: journey, model: pickup, ledger: ledger, shop: shop,
                                          workspaceID: workspaceID, now: clock())
        var blocked = Set<MealDay>()
        var dinners: [DinnerWeekRepair.Dinner] = []
        var holds: [String] = []
        var protectedGaps: [DinnerRepairGap] = []
        for source in shop.contributions where source.removedAt == nil && source.source.isProtected {
            guard case .protectedNeed(let purpose) = source.source,
                  shop.lines.contains(where: { $0.id == source.lineID && !$0.isTrashed }) else { continue }
            let day = state.protectedDays.first { $0.shopID == shop.id && $0.contributionID == source.id }?.day
            if let day, !days.contains(where: { $0.day.hasSameCivilDate(as: day) }) { continue }
            var summary = [purpose, source.productName, dinnerQuantity(source.quantity)]
            if let day { summary.append(DinnerWeekDate.label(day, locale: .current)) }
            if let gap = stock.protectedGap(for: source.id, name: source.productName) {
                protectedGaps.append(gap)
                summary.append(weekRepairFormat("Short by %@", dinnerQuantity(gap.amount)))
            }
            holds.append(summary.joined(separator: " · "))
        }
        for slot in days {
            let rows = current.on(slot.day)
            let guests = slot.notes.contains { $0.kind == .guests }
            if guests || slot.notes.contains(where: { $0.kind == .away }) || !current.cooked(on: slot.day).isEmpty || rows.count > 1 {
                blocked.insert(slot.day)
            }
            for row in rows {
                guard !row.isHidden else { blocked.insert(slot.day); continue }
                let meal: MealOccurrence
                let locked: Bool
                switch row {
                case .original(let value):
                    meal = value
                    locked = guests || rows.count > 1 || value.scheduledDay != slot.day ||
                        !DinnerPrepAlerts.canNotify(value, shopID: shop.id, pickup: pickup) ||
                        value.servingGroups.contains(where: \.isProtected) ||
                        journey?.awayCarryovers.contains(where: { $0.phase != .cancelled && $0.intent.plan.source.id == row.id }) == true
                case .recovered(let original, _):
                    meal = original
                    locked = true
                }
                if locked { blocked.insert(slot.day) }
                for group in meal.servingGroups where group.isProtected { holds.append(dinnerProtectedServings(group)) }
                let info = stock.foods(for: meal, shop: shop, placed: placed)
                dinners.append(.init(id: row.id, title: row.title, day: slot.day, locked: locked,
                    gaps: info.gaps, unknown: info.unknown, useFirst: info.useFirst, leadMinutes: meal.leadTimeMinutes))
            }
        }
        let pendingPrep = state.prepTasks.filter { task in
            task.shopID == shop.id && task.completedAt == nil && shop.mealOccurrences.contains { meal in
                meal.id == task.occurrenceID && meal.scheduledDay == task.dinnerDay &&
                    DinnerPrepAlerts.canNotify(meal, shopID: shop.id, pickup: pickup)
            }
        }
        return .init(basis: basis, days: days.map(\.day), blocked: blocked, dinners: dinners,
                     protected: holds, pendingPrep: pendingPrep,
                     topUps: DinnerRepairTopUp.group(dinners.flatMap(\.gaps) + protectedGaps, offers: stock.offers),
                     hasPackReviews: !placed && workspace.packSelections.contains { $0.shopID == shop.id && $0.shopRevisionID == shop.revisionID })
    }

    func weekRepairChoices(_ review: DinnerWeekRepair, trigger: DinnerWeekRepair.Trigger, locked: Set<UUID>,
                           pickup: PickupModel) throws -> [DinnerWeekRepair.Option] {
        guard try DinnerWeekBasis(model: self, pickup: pickup) == review.basis else { throw DinnerPlanningError.stalePreview }
        var options: [DinnerWeekRepair.Option] = []
        for moves in review.ranked(trigger, locked: locked) {
            guard let change = try? previewWeekChange(moves: moves, pickup: pickup) else { continue }
            let id = review.dinners.compactMap { review.days.firstIndex(of: moves[$0.id] ?? $0.day) }
            options.append(.init(id: id, moves: moves, review: change))
            if options.count == 2 { break }
        }
        return options
    }
}

private struct DinnerRepairStock {
    struct Info {
        var unknown = false
        var gaps: [DinnerRepairGap] = []
        var useFirst: [String] = []
    }
    var offers: [UUID: PackOffer] = [:]
    private var details: [UUID: [PickupNeedDetail]] = [:]
    private var coverage: [UUID: StockDemandCoverage] = [:]
    private var useFirstNeeds = Set<UUID>()
    private var useFirstFoods = Set<UUID>()
    private var observed = Set<UUID>()

    @MainActor init(journey: PickupJourney?, model: PickupModel, ledger: LedgerModel,
                    shop: ShoppingLedger, workspaceID: UUID, now: Date) throws {
        if let context = try model.pantryReviewContext() {
            let supply = try DinnerPantrySupply.build(context: context, shopID: shop.id)
            useFirstFoods = Set(supply.globallyFreeLots.filter { $0.useFirst == true }.map(\.foodID))
        }
        guard let journey, journey.basket?.phase == .reportedPlaced,
              let arrival = journey.pickup, journey.mealSource != nil else { return }
        let history = try journey.checkedMealRecoveryHistory(shop: shop, workspaceID: workspaceID, at: now)
        let allocation: StockAllocationResult
        let urgentLots: Set<UUID>
        if model.pantryIsActive {
            guard let projection = try model.liveStockProjection(for: shop.id) else { throw DinnerPlanningError.stalePreview }
            allocation = try projection.legacyAllocation()
            urgentLots = Set(projection.lots.filter { $0.current.useFirst }.map(\.readerID))
        } else {
            allocation = try journey.carryoverAllocation(at: now)
            urgentLots = Set(journey.stockLots.filter { $0.useFirst == true && $0.confirmedAt <= now }.map(\.id))
        }
        for detail in journey.recoveryCurrentDetails {
            if let mealID = detail.sourceOccurrenceID { details[mealID, default: []].append(detail) }
        }
        for demand in allocation.demands { coverage[demand.id] = demand }
        useFirstNeeds = Set(allocation.allocations.filter { urgentLots.contains($0.lotID) && $0.amount > .zero }.map(\.needID))
        observed = Self.observedFoods(arrival, at: now)
        // Use the pack sealed into the pickup only as a size reference.
        // The previous price and today's availability remain unverified.
        let original = history.source.shop
        for choice in model.dinnerAuthorizedPacks(journey.ledgerPackSelections, ledger: ledger, shop: original) {
            guard choice.sourceWorkspaceID == workspaceID, choice.shopRevisionID == original.revisionID,
                  choice.reviewedAt <= now, !choice.isNoPurchase, (try? choice.validateReference(in: original)) != nil,
                  let line = journey.basket?.current.lines.first(where: { $0.id == choice.lineID }),
                  choice.matchesAppliedPurchase(line, shop: original) else { continue }
            offers[choice.lineID] = choice.selectedOffer
        }
    }

    // A partial line can have multiple receipts. Any unresolved segment
    // makes a shortage uncertain, even when another segment is confirmed.
    static func observedFoods(_ arrival: PickupLedger, at now: Date) -> Set<UUID> {
        let byLine = Dictionary(grouping: arrival.receipts, by: \.key.orderLineID)
        return Set(byLine.compactMap { id, receipts in
            let confirmed = receipts.allSatisfy { receipt in
                guard receipt.receivedAt <= now else { return false }
                if receipt.disposition == .noFill || receipt.disposition == .wrongItem { return true }
                guard let match = arrival.usableObservations.last(where: { $0.receipt == receipt.key }) else { return false }
                return match.confirmedMatchToOrderLine && match.confirmedAt <= now
            }
            return confirmed ? id : nil
        })
    }

    func protectedGap(for id: UUID, name: String) -> DinnerRepairGap? {
        guard let row = coverage[id], row.issues.isEmpty, observed.contains(row.foodID),
              let gap = row.shortfall, gap > .zero else { return nil }
        return .init(id: id, foodID: row.foodID, name: name,
                     amount: .init(amount: gap, unit: row.unit, originalLiteral: gap.description))
    }

    func foods(for meal: MealOccurrence, shop: ShoppingLedger, placed: Bool) -> Info {
        var info = Info()
        let meals = details[meal.id] ?? []
        let sources = shop.contributions.filter { $0.removedAt == nil && $0.source == .meal(occurrenceID: meal.id) }
        info.unknown = !placed || meals.isEmpty || !Set(sources.map(\.id)).isSubset(of: Set(meals.compactMap(\.sourceContributionID)))
        for source in sources where !placed && useFirstFoods.contains(source.lineID) { info.useFirst.append(source.productName) }
        for detail in meals {
            guard let row = coverage[detail.id], let gap = row.shortfall, row.issues.isEmpty else {
                info.unknown = true
                continue
            }
            let name = sources.first(where: { $0.id == detail.sourceContributionID })?.productName ??
                shop.lines.first(where: { $0.id == row.foodID })?.name ?? detail.mealName
            if useFirstNeeds.contains(detail.id) { info.useFirst.append(name) }
            if gap > .zero {
                guard observed.contains(row.foodID) else { info.unknown = true; continue }
                info.gaps.append(.init(id: detail.id, foodID: row.foodID, name: name,
                    amount: .init(amount: gap, unit: row.unit, originalLiteral: gap.description)))
            }
        }
        info.useFirst = Array(Set(info.useFirst)).sorted()
        return info
    }
}

extension DinnerWeekRepair {
    /// A pickup may span several weeks. Open the first upcoming affected night.
    @MainActor static func pickupStart(_ meals: [PickupRecoveryMealDefinition], pickup: PickupModel,
                                       ledger: LedgerModel) -> MealDay? {
        guard let shop = ledger.shop, let journey = pickup.journey, journey.id == shop.id,
              pickup.recoveryLedger === ledger,
              let today = try? MealDay(date: pickup.stockReviewDate, timeZoneIdentifier: shop.basis.timeZoneIdentifier),
              let arrival = journey.pickup, let allocation = pickup.stockAllocation else { return nil }
        let observed = DinnerRepairStock.observedFoods(arrival, at: pickup.stockReviewDate)
        let completed = Set(journey.cookedMeals?.filter(\.isActive).map(\.draft.meal.id) ?? [])
        let missing = Set(allocation.demands.filter {
            observed.contains($0.foodID) && $0.issues.isEmpty && ($0.shortfall ?? .zero) > .zero
        }.map(\.id))
        return meals.compactMap { row -> MealDay? in
            guard let day = row.meal.scheduledDay, day.timeZoneIdentifier == today.timeZoneIdentifier,
                  day.iso8601 >= today.iso8601, !completed.contains(row.meal.id),
                  row.meal.needs.contains(where: { missing.contains($0.id) }) else { return nil }
            return day
        }.min { $0.iso8601 < $1.iso8601 }
    }
}
