import Foundation

/// A personal preparation record. A portion here describes the cook's intent.
/// Only cooking and pantry actions can create, reserve or consume physical food.
public struct PackedMeal: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case breakfast, lunch }
    public enum Adult: String, Codable, Sendable, CaseIterable { case me, second }
    public enum Equipment: String, Codable, Sendable, CaseIterable { case cold, microwave, insulated }
    public enum Check: String, Codable, Sendable, CaseIterable { case portion, storage, gear }
    public enum Status: String, Codable, Sendable { case planned, changed, packed, skipped }

    public struct Slot: Codable, Hashable, Sendable {
        public let day: MealDay
        public let kind: Kind
        public let adult: Adult
        public init(day: MealDay, kind: Kind, adult: Adult = .me) {
            self.day = day; self.kind = kind; self.adult = adult
        }
    }

    public enum Yield {
        case planned, unavailable, measured(BatchCookingWeek.MeasuredYield)
    }
    public typealias Measurement = (UUID, BatchCookingWeek?) -> Yield

    /// An ordinary dinner can offer only its unassigned servings. A basket
    /// lunch uses the existing promise, including a matching cooked lunch hold.
    /// Other protected food stays unavailable even when the cook made less.
    fileprivate static func singleCookCapacity(_ meal: MealOccurrence, lunch: ServingGroup?, yield: Yield) throws -> Int {
        var available = meal.servings
        switch yield {
        case .unavailable: return 0
        case .planned: break
        case .measured(let actual):
            var remaining = actual.made
            var heldForLunch = Rational.zero
            for hold in actual.holds {
                switch hold {
                case .dinner(let amount, _), .other(let amount):
                    remaining = try remaining.subtracting(amount)
                case .lunch(let amount):
                    heldForLunch = try heldForLunch.adding(amount)
                }
            }
            guard remaining >= heldForLunch else { return 0 }
            let unmatched = try heldForLunch.subtractingClampedToZero(lunch?.servings ?? .zero)
            available = min(available, try remaining.subtracting(unmatched))
        }
        for group in meal.servingGroups where group.id != lunch?.id {
            available = try available.subtractingClampedToZero(group.servings)
        }
        if let lunch { available = min(lunch.servings, available) }
        return Int(available.numerator / available.denominator)
    }

    public struct Dinner: Codable, Equatable, Sendable, Identifiable {
        public let id: UUID
        public let title: String
        public let servings: Rational
        public let promised: Bool
        public let capacity: Int
    }

    public struct Recipe: Codable, Equatable, Sendable {
        public var person: String
        public var title: String
        public var directions: String
        public var equipment: Equipment
        public var dinner: Dinner?
        public init(person: String, title: String, directions: String, equipment: Equipment, dinner: Dinner? = nil) {
            self.person = person; self.title = title; self.directions = directions
            self.equipment = equipment; self.dinner = dinner
        }

        public mutating func select(_ source: Dinner?, directionsFor: (String) -> String) {
            if title.isEmpty || title == dinner?.title { title = source?.title ?? "" }
            if directions.isEmpty || directions == dinner.map({ directionsFor($0.title) }) {
                directions = source.map { directionsFor($0.title) } ?? ""
            }
            dinner = source
        }

        /// A library recipe supplies its own ingredients. It must not inherit
        /// a serving claim from a previously selected dinner.
        public mutating func useIndependentRecipe(title: String, directions: String) {
            self.title = title
            self.directions = directions
            dinner = nil
        }

        public func validate() throws {
            try ledgerText(person, nonempty: true, maximum: 120)
            try ledgerText(title, nonempty: true, maximum: 512)
            try ledgerText(directions, nonempty: true)
            if let dinner {
                try ledgerText(dinner.title, nonempty: true, maximum: 512)
                guard dinner.capacity > 0, Int64(dinner.capacity) <= dinner.servings.numerator / dinner.servings.denominator
                else { throw DinnerPlanningError.invalid("packedDinner") }
            }
        }
    }

    public enum Action: Sendable {
        case save(Recipe), check(Check, Bool), pack, confirm, skip
    }

    public let id: UUID
    let owner: String
    let workspaceID: UUID
    let shopID: UUID
    public let slot: Slot
    public private(set) var revision: UUID
    public private(set) var recipe: Recipe
    public private(set) var checks: [Check]
    public private(set) var status: Status
    public private(set) var confirmedAt: Date?

    public var needsConfirmation: Bool { status != .skipped && confirmedAt == nil }
    public var readyToPack: Bool { checks == Check.allCases }

    public static func days(at now: Date, zone: String, paid: Bool) throws -> [MealDay] {
        let today = try MealDay(date: now, timeZoneIdentifier: zone)
        return try (0...(paid ? 7 : 1)).map { try dinnerDay(today, adding: $0) }
    }

    fileprivate init(owner: String, workspaceID: UUID, shopID: UUID, slot: Slot, recipe: Recipe) {
        self.id = UUID(); self.owner = owner; self.workspaceID = workspaceID; self.shopID = shopID
        self.slot = slot; self.revision = UUID(); self.recipe = recipe
        self.checks = []; self.status = .planned
    }

    fileprivate mutating func apply(_ action: Action, today: MealDay, now: Date) throws {
        switch action {
        case .save(let revised):
            if revised != recipe || status == .skipped {
                recipe = revised; checks = []; status = .changed; confirmedAt = nil
            }
        case .check(let step, let checked):
            guard status == .planned || status == .changed else { throw DinnerPlanningError.stalePreview }
            checks = Check.allCases.filter { $0 == step ? checked : checks.contains($0) }
        case .pack:
            guard readyToPack, status == .planned || status == .changed else { throw DinnerPlanningError.stalePreview }
            status = .packed
        case .confirm:
            guard today == slot.day, status == .packed, confirmedAt == nil else { throw DinnerPlanningError.stalePreview }
            confirmedAt = now
        case .skip:
            status = .skipped; checks = []; confirmedAt = nil
        }
        revision = UUID()
    }

    fileprivate func validate() throws {
        try slot.day.validate()
        try recipe.validate()
        try ledgerText(owner, nonempty: true, maximum: 128)
        guard checks == Check.allCases.filter(checks.contains), status != .packed || readyToPack,
              status != .skipped || checks.isEmpty,
              recipe.dinner?.promised != true || slot.kind == .lunch else { throw DinnerPlanningError.invalid("packing") }
        if let confirmedAt {
            guard status == .packed, try MealDay(date: confirmedAt, timeZoneIdentifier: slot.day.timeZoneIdentifier) == slot.day
            else { throw DinnerPlanningError.invalid("packingDay") }
        }
    }
}

extension LedgerWorkspace {
    func validatePackedMeals() throws {
        struct Key: Hashable { let owner: String; let workspace: UUID; let shop: UUID; let slot: PackedMeal.Slot }
        guard packedMeals.count <= 5000 else { throw DinnerPlanningError.invalid("packedMeals") }
        try dinnerUnique(packedMeals.map(\.id))
        var seen = Set<Key>()
        for meal in packedMeals {
            try meal.validate()
            guard seen.insert(Key(owner: meal.owner, workspace: meal.workspaceID, shop: meal.shopID, slot: meal.slot)).inserted
            else { throw DinnerPlanningError.invalid("packingSlot") }
        }
    }

    public func packingPlans(owner: String, workspaceID: UUID) -> [PackedMeal] {
        packedMeals.filter { $0.owner == owner && $0.workspaceID == workspaceID && $0.shopID == selectedShopID }
    }

    /// Prefer the existing dated batch promise or basket hold. Never offer the
    /// same batch's remaining dinners or another named group's protected food.
    public func packingDinners(for slot: PackedMeal.Slot, access: DinnerAccessContext, at now: Date,
                               measurement: PackedMeal.Measurement = { _, _ in .planned }) throws -> [PackedMeal.Dinner] {
        guard case .local = access.scope, let shop = shops.first(where: { $0.id == selectedShopID }) else {
            throw DinnerPlanningError.forbidden
        }
        try access.validate(shopID: shop.id, at: now)
        let previous = try dinnerDay(slot.day, adding: -1)
        var results: [PackedMeal.Dinner] = []
        var sources: [UUID: (PlannedDinner, BatchCookingWeek?, Int)] = [:]
        for receipt in dinnerPlanning.applyReceipts where receipt.proposal.shopID == shop.id &&
            receipt.proposal.namespace == access.namespace && receipt.appliedBy == access.actorID {
            var index = 0
            for change in receipt.proposal.changes {
                guard case .choose(let cook) = change else { continue }
                if receipt.proposal.batchWeek != nil || cook.lunchHold != nil {
                    sources[cook.occurrenceID] = (cook, receipt.proposal.batchWeek, index)
                }
                index += 1
            }
        }
        for meal in shop.mealOccurrences where meal.removedAt == nil && !meal.isHidden && meal.carryover == nil {
            guard let day = meal.scheduledDay, day.iso8601 <= previous.iso8601 else { continue }
            let source = sources[meal.id]
            let capacity: Int
            if let (cook, batch, i) = source, let week = batch {
                guard slot.kind == .lunch, let offset = week.days.indices.first(where: { (try? week.date($0)) == slot.day }),
                      week.sessionIndex(on: offset) == i, cook.day == day,
                      meal.servingGroups == cook.template.servingGroups, meal.servings == cook.template.servings
                else { continue }
                switch measurement(meal.id, week) {
                case .planned: capacity = week.days[offset].lunches
                case .unavailable: continue
                case .measured(let actual):
                    var yields: [BatchCookingWeek.MeasuredYield?] = [nil, nil]
                    guard yields.indices.contains(i) else { continue }
                    yields[i] = actual
                    // Dinner coverage never displaces a lunch in the batch allocator.
                    guard let coverage = try? week.reconcile(yields: yields, otherDinnerCoverage: week.days.map(\.covered))
                    else { continue }
                    capacity = week.days[offset].lunches - coverage.gaps[offset].lunches
                }
            } else {
                guard day == previous else { continue }
                let lunch = source?.0.lunchHold
                if let lunch, slot.kind != .lunch || !meal.servingGroups.contains(lunch) { continue }
                guard let count = try? PackedMeal.singleCookCapacity(meal, lunch: lunch, yield: measurement(meal.id, nil))
                else { continue }
                capacity = count
            }
            if capacity > 0 {
                results.append(.init(id: meal.id, title: meal.title, servings: meal.servings,
                                     promised: source != nil, capacity: capacity))
            }
        }
        return results
    }

    public func packingCount(for dinner: PackedMeal.Dinner, slot: PackedMeal.Slot, owner: String, workspaceID: UUID) -> Int {
        1 + packingPlans(owner: owner, workspaceID: workspaceID).filter {
            $0.slot != slot && $0.slot.day == slot.day && $0.status != .skipped && $0.recipe.dinner?.id == dinner.id
        }.count
    }

    /// A reduced measured yield keeps the first assignments. Checklist edits
    /// do not move a bag to the back of the queue.
    public func packingSource(_ dinner: PackedMeal.Dinner, options: [PackedMeal.Dinner], slot: PackedMeal.Slot,
                              owner: String, workspaceID: UUID) -> PackedMeal.Dinner? {
        guard let live = options.first(where: { $0.id == dinner.id && $0.title == dinner.title &&
            $0.servings == dinner.servings && $0.promised == dinner.promised }) else { return nil }
        let assigned = packingPlans(owner: owner, workspaceID: workspaceID).filter {
            $0.slot.day == slot.day && $0.status != .skipped && $0.recipe.dinner?.id == dinner.id
        }
        let position = assigned.firstIndex { $0.slot == slot } ?? assigned.count
        return position < live.capacity ? live : nil
    }

    /// Expired membership and date windows must never prevent removal of one's own notes.
    public mutating func deletePacking(_ plan: PackedMeal, owner: String, access: DinnerAccessContext, at now: Date) throws {
        guard case .local(let workspaceID) = access.scope, let shopID = selectedShopID,
              packingPlans(owner: owner, workspaceID: workspaceID).contains(plan)
        else { throw DinnerPlanningError.stalePreview }
        try access.validate(shopID: shopID, at: now, applying: true)
        packedMeals.removeAll { $0.id == plan.id }
    }

    public mutating func updatePacking(_ action: PackedMeal.Action, slot: PackedMeal.Slot, owner: String,
                                       expectedRevision: UUID?, access: DinnerAccessContext, at now: Date,
                                       measurement: PackedMeal.Measurement = { _, _ in .planned }) throws {
        guard case .local(let workspaceID) = access.scope, let shop = shops.first(where: { $0.id == selectedShopID })
        else { throw DinnerPlanningError.forbidden }
        try access.validate(shopID: shop.id, at: now, applying: true)
        let days = try PackedMeal.days(at: now, zone: shop.basis.timeZoneIdentifier, paid: access.hasPaidTools)
        guard days.contains(slot.day), slot.adult == .me || access.hasPaidTools else { throw DinnerPlanningError.paidAccessRequired }
        let existing = packingPlans(owner: owner, workspaceID: workspaceID).first { $0.slot == slot }
        guard existing?.revision == expectedRevision else { throw DinnerPlanningError.stalePreview }
        var candidate: PackedMeal
        if let existing {
            candidate = existing
            try candidate.apply(action, today: days[0], now: now)
        } else {
            guard case .save(let recipe) = action else { throw DinnerPlanningError.stalePreview }
            candidate = .init(owner: owner, workspaceID: workspaceID, shopID: shop.id, slot: slot, recipe: recipe)
        }
        try candidate.validate()
        if candidate.status != .skipped, let dinner = candidate.recipe.dinner {
            let options = try packingDinners(for: slot, access: access, at: now, measurement: measurement)
            guard packingSource(dinner, options: options, slot: slot, owner: owner, workspaceID: workspaceID) != nil
            else { throw DinnerPlanningError.stalePreview }
        }
        let cutoff = try dinnerDay(days[0], adding: -7)
        packedMeals.removeAll { $0.owner == owner && $0.workspaceID == workspaceID && $0.shopID == shop.id &&
            $0.slot.day.iso8601 < cutoff.iso8601 }
        if let i = packedMeals.firstIndex(where: { $0.id == candidate.id }),
           existing?.status != .skipped && existing?.recipe.dinner?.id == candidate.recipe.dinner?.id {
            packedMeals[i] = candidate
        } else {
            packedMeals.removeAll { $0.id == candidate.id }
            packedMeals.append(candidate)
        }
    }
}
