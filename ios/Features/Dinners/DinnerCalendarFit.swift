import Foundation
import CoreDomain

/// A private, in-memory view of one week. Only the final dates and accepted
/// prep tasks are handed to DinnerWeekChange. Busy times never enter a proposal.
struct DinnerCalendarFit {
    struct Night: Identifiable, Equatable {
        var id: MealDay { day }
        let day: MealDay
        let window: DateInterval
        let meal: MealOccurrence?
        let prep: DinnerPrepTask?
        let fixed: Bool
    }

    struct Choices: Equatable {
        var manual: [MealDay: [DateInterval]] = [:]
        var minutes: [UUID: String] = [:]
        var pinned: Set<UUID> = []

        func duration(_ meal: MealOccurrence) -> Int? {
            let raw = minutes[meal.id] ?? meal.leadTimeMinutes.map(String.init) ?? ""
            guard let value = Int(raw), (1...1440).contains(value) else { return nil }
            return value
        }
    }

    struct Dinner: Identifiable, Equatable {
        var id: UUID { meal.id }
        let meal: MealOccurrence
        let day: MealDay
        let minutes: Int?
        let available: Int
        var moved: Bool { meal.scheduledDay != day }
        var conflict: Bool { minutes.map { $0 > available } ?? false }
    }

    struct Prep: Identifiable, Equatable {
        var id: UUID { meal.id }
        let meal: MealOccurrence
        let previous: DinnerPrepTask?
        let task: DinnerPrepTask
    }

    struct Plan: Equatable {
        var dinners: [Dinner] = []
        var prep: [Prep] = []
        var unresolvedPrep: [UUID] = []
        var moves: [UUID: MealDay] {
            Dictionary(uniqueKeysWithValues: dinners.filter(\.moved).map { ($0.id, $0.day) })
        }
    }

    let shopID: UUID
    let nights: [Night]
    let reserved: [DateInterval]

    // Calendar arithmetic keeps the dinner window in the shop's zone across DST.
    static func window(_ day: MealDay, from: Int, until: Int) -> DateInterval? {
        guard from < until, (0...23).contains(from), (0...23).contains(until),
              let zone = TimeZone(identifier: day.timeZoneIdentifier), let noon = day.date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func hour(_ value: Int) -> Date? {
            guard let result = calendar.date(bySettingHour: value, minute: 0, second: 0, of: noon, matchingPolicy: .strict),
                  calendar.isDate(result, inSameDayAs: noon) else { return nil }
            return result
        }
        guard let start = hour(from), let end = hour(until), start < end else { return nil }
        return DateInterval(start: start, end: end)
    }

    /// Half-open intervals. Overlapping and nested blocks count only once.
    static func gaps(_ window: DateInterval, busy: [DateInterval], now: Date) -> [DateInterval] {
        var cursor = max(window.start, now)
        var gaps: [DateInterval] = []
        for block in busy.sorted(by: { $0.start < $1.start }) {
            guard block.duration > 0, block.end > cursor, block.start < window.end else { continue }
            if block.start > cursor { gaps.append(DateInterval(start: cursor, end: block.start)) }
            cursor = max(cursor, block.end)
        }
        if cursor < window.end { gaps.append(DateInterval(start: cursor, end: window.end)) }
        return gaps
    }

    private struct Slot {
        let night: Night
        let gaps: [DateInterval]
        var minutes: Int { Int((gaps.map(\.duration).max() ?? 0) / 60) }
        var short: Bool { Double(minutes * 60) <= night.window.duration / 2 }
    }

    func available(_ night: Night, choices: Choices, calendar: [DateInterval], now: Date) -> Int {
        let busy = (choices.manual[night.day] ?? []) + calendar + reserved
        return Slot(night: night, gaps: Self.gaps(night.window, busy: busy, now: now)).minutes
    }

    func suggest(_ choices: Choices, calendar: [DateInterval], now: Date, instruction: String) -> Plan {
        guard nights.count <= 7 else { return Plan() }
        let blocked = calendar + choices.manual.values.flatMap { $0 }
        let slots = nights.map { night in
            Slot(night: night, gaps: Self.gaps(night.window, busy: blocked + reserved, now: now))
        }
        let candidates = slots.indices.filter { i in
            let night = slots[i].night
            guard !night.fixed, night.prep == nil, night.window.end > now,
                  let meal = night.meal, !choices.pinned.contains(meal.id) else { return false }
            return choices.duration(meal) != nil
        }
        let order = Self.assignment(slots: slots, candidates: candidates, choices: choices)
        var plan = Plan()
        var running = blocked + reserved
        for i in slots.indices {
            let slot = slots[i]
            guard !slot.night.fixed, slot.night.window.end > now,
                  let meal = slots[order[i]].night.meal else { continue }
            let minutes = choices.duration(meal)
            plan.dinners.append(Dinner(meal: meal, day: slot.night.day, minutes: minutes, available: slot.minutes))
            // Reserve a contiguous dinner window before finding any additional prep.
            if let minutes, let gap = slot.gaps.last(where: { $0.duration >= Double(minutes * 60) }) {
                running.append(DateInterval(start: gap.end.addingTimeInterval(Double(-minutes * 60)), end: gap.end))
            } else {
                running.append(slot.night.window)
            }
        }

        for dinner in plan.dinners {
            guard let index = nights.firstIndex(where: { $0.day == dinner.day }) else { continue }
            let previous = nights[index].prep
            let priorDue = try? previous?.dueDate()
            if let previous {
                guard previous.completedAt == nil, previous.dinnerDay == dinner.day, let priorDue, priorDue > now,
                      blocked.contains(where: { $0.start < priorDue.addingTimeInterval(1800) && $0.end > priorDue })
                else { continue }
            } else {
                guard let minutes = dinner.minutes, dinner.conflict || (slots[index].short && minutes > 30) else { continue }
            }
            // Use the latest prior evening with a full free half hour, keeping
            // any existing task at least as early as the cook requested.
            var selected: DinnerPrepTask?
            for j in (0..<index).reversed() where !nights[j].fixed {
                let window = nights[j].window
                guard window.end > now, window.start < (priorDue ?? .distantFuture) else { continue }
                let gaps = Self.gaps(window, busy: running, now: now)
                guard let gap = gaps.last(where: { $0.duration >= 1800 }) else { continue }
                var clock = Calendar(identifier: .gregorian)
                clock.timeZone = TimeZone(identifier: dinner.day.timeZoneIdentifier) ?? .current
                let first = clock.component(.hour, from: window.start)
                let last = clock.component(.hour, from: gap.end.addingTimeInterval(-1800))
                for hour in stride(from: last, through: first, by: -1) {
                    let task = DinnerPrepTask(id: previous?.id ?? UUID(), shopID: shopID, occurrenceID: dinner.id,
                        instruction: previous?.instruction ?? instruction, daysBefore: index - j,
                        hour: hour, dinnerDay: dinner.day)
                    guard let due = try? task.dueDate(), due > now, due < (priorDue ?? .distantFuture),
                          gaps.contains(where: { $0.start <= due && $0.end >= due.addingTimeInterval(1800) }) else { continue }
                    running.append(DateInterval(start: due, duration: 1800))
                    selected = task
                    break
                }
                if selected != nil { break }
            }
            if let selected { plan.prep.append(Prep(meal: dinner.meal, previous: previous, task: selected)) }
            else if previous != nil { plan.unresolvedPrep.append(dinner.id) }
        }
        return plan
    }

    /// At most seven dinners. Search all assignments, never move a dinner
    /// into a slot that cannot fit it, then minimize conflicts, time on short
    /// nights and the number of changes, in that order.
    private static func assignment(slots: [Slot], candidates: [Int], choices: Choices) -> [Int] {
        var order = Array(slots.indices)
        var best = order
        let times = slots.map { $0.night.meal.flatMap(choices.duration) ?? 0 }
        let limits = slots.map(\.minutes)
        let short = slots.map(\.short)
        var bestScore = (Int.max, Int.max, Int.max)
        func place(_ position: Int, used: Int, conflicts: Int, shortMinutes: Int, changes: Int) {
            let score = (conflicts, shortMinutes, changes)
            guard score < bestScore else { return }
            guard position < candidates.count else { best = order; bestScore = score; return }
            let target = candidates[position]
            for source in candidates where used & (1 << source) == 0 {
                let conflict = times[source] > limits[target]
                if conflict && source != target { continue }
                order[target] = source
                place(position + 1, used: used | (1 << source),
                      conflicts: conflicts + (conflict ? 1 : 0),
                      shortMinutes: shortMinutes + (short[target] ? times[source] : 0),
                      changes: changes + (source == target ? 0 : 1))
            }
        }
        place(0, used: 0, conflicts: 0, shortMinutes: 0, changes: 0)
        return best
    }
}

extension DinnerFeatureModel {
    func calendarFit(start: MealDay, from: Int, until: Int, pickup: PickupModel) throws -> DinnerCalendarFit {
        guard let shop, localIdeaWorkspaceID != nil, basketPrepAccess(), shop.basis.timeZoneIdentifier == start.timeZoneIdentifier
        else { throw DinnerPlanningError.forbidden }
        let current = try currentMeals(pickup: pickup)
        let week = try week(start: start)
        let tasks = state.prepTasks.filter { $0.shopID == shop.id }
        let scheduled = Set(state.serveSchedules.filter { $0.shopID == shop.id }.map(\.occurrenceID))
        let journey = pickup.journeys.first { $0.id == shop.id }
        guard journey?.closedAt == nil else { throw DinnerPlanningError.forbidden }
        let carryovers = Set((journey?.awayCarryovers ?? []).filter { $0.phase != .cancelled }.map(\.intent.plan.source.id))
        let nights = try week.days.map { day -> DinnerCalendarFit.Night in
            guard let window = DinnerCalendarFit.window(day.day, from: from, until: until) else { throw DinnerPlanningError.invalid("window") }
            let meals = current.on(day.day)
            var fixed = !current.cooked(on: day.day).isEmpty || day.notes.contains { $0.kind == .away || $0.kind == .guests }
            var chosen: MealOccurrence?
            if meals.count == 1, case .original(let meal) = meals[0], meal.scheduledDay == day.day,
               !meal.servingGroups.contains(where: \.isProtected), !scheduled.contains(meal.id),
               !carryovers.contains(meal.id), DinnerPrepAlerts.canNotify(meal, shopID: shop.id, pickup: pickup) {
                chosen = meal
            } else if !meals.isEmpty { fixed = true }
            return .init(day: day.day, window: window, meal: chosen,
                         prep: tasks.first { $0.occurrenceID == chosen?.id }, fixed: fixed)
        }
        let reserved = tasks.compactMap { task -> DateInterval? in
            guard task.completedAt == nil, let due = try? task.dueDate(),
                  case .original(let meal)? = try? current.occurrence(task.occurrenceID),
                  meal.scheduledDay == task.dinnerDay, DinnerPrepAlerts.canNotify(meal, shopID: shop.id, pickup: pickup)
            else { return nil }
            return DateInterval(start: due, duration: 1800)
        }
        return DinnerCalendarFit(shopID: shop.id, nights: nights, reserved: reserved)
    }
}
