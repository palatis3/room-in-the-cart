import Foundation
import HouseholdClient

struct DinnerShortlistDraft {
    enum Night { case skip, plan, cook }
    let startRange: ClosedRange<Date>
    private(set) var start: Date
    private(set) var nights: [String: Night] = [:]
    var selected = Set<UUID>()

    init(dinners: [DinnerAgreementPage.Dinner], now: Date = Date(), zone: TimeZone = .current) {
        let today = sharedMealPickerToday(now: now, timeZone: zone)
        let cutoff = now.addingTimeInterval(DinnerAgreementPage.maximumDuration - 60)
        let latest = sharedMealPickerToday(now: cutoff, timeZone: zone).addingTimeInterval(-86400)
        startRange = today...latest
        start = today
        reset(start: today, dinners: dinners)
    }

    // The shared date picker represents civil dates at UTC midnight.
    var week: [String] {
        (0..<7).map { start.addingTimeInterval(Double($0) * 86400) }
            .filter { startRange.contains($0) }.map(sharedMealDay)
    }
    var days: [String] { week.filter { nights[$0] != .skip } }
    var shopperDays: [String] { week.filter { nights[$0] == .cook } }

    mutating func reset(start: Date, dinners: [DinnerAgreementPage.Dinner]) {
        guard startRange.contains(start) else { return }
        self.start = start
        let scheduled = Set(dinners.compactMap(\.day))
        nights = Dictionary(uniqueKeysWithValues: week.map { ($0, scheduled.contains($0) ? Night.plan : Night.skip) })
        prune(dinners)
    }

    mutating func set(_ choice: Night, day: String, dinners: [DinnerAgreementPage.Dinner]) {
        guard week.contains(day) else { return }
        nights[day] = choice
        prune(dinners)
    }

    private mutating func prune(_ dinners: [DinnerAgreementPage.Dinner]) {
        let planned = days
        selected = selected.intersection(dinners.filter { !$0.fixedDay || planned.contains(where: $0.fits) }.map(\.id))
    }

    func preview(now: Date = Date(), zone: TimeZone = .current) -> DinnerAgreementAction? {
        guard let first = days.first, let last = days.last, (1...21).contains(selected.count),
              let firstEnd = DinnerAgreementPage.endOfNight(first, in: zone), firstEnd > now,
              let expiry = DinnerAgreementPage.endOfNight(last, in: zone),
              expiry.timeIntervalSince(now) <= DinnerAgreementPage.maximumDuration else { return nil }
        return .shortlist(id: UUID(), occurrences: selected.sorted { $0.uuidString < $1.uuidString },
                          days: days, shopperDays: shopperDays, expires: expiry)
    }
}

/// Ephemeral UI state only. Neither choices nor availability are part of any
/// command, cache, retry outbox, analytics event or restored view state.
struct DinnerBallot {
    enum Vote { case undecided, yes, pass }
    var votes: [UUID: Vote] = [:]
    var available = Set<String>()

    func cooks(on day: String, page: DinnerAgreementPage) -> [DinnerAgreementPage.Adult] {
        guard let plan = page.agreement, let planner = page.plannerAdult, plan.days.contains(day) else { return [] }
        var adults = [DinnerAgreementPage.Adult]()
        if plan.shopperDays.contains(day) { adults.append(page.shopperAdult) }
        if available.contains(day) { adults.append(planner) }
        return adults
    }

    func reviewed(_ page: DinnerAgreementPage) -> Bool {
        guard !page.shopper, let plan = page.agreement, plan.proposal == nil else { return false }
        return plan.occurrenceIds.allSatisfy { votes[$0, default: .undecided] != .undecided }
    }

    func alternatives(on day: String, in rows: [DinnerAgreementNight],
                      page: DinnerAgreementPage) -> [DinnerAgreementPage.Dinner] {
        let used = Set(rows.filter { $0.day != day }.compactMap(\.occurrenceId))
        return page.dinners.filter {
            votes[$0.id] == .yes && $0.fits(day) && !used.contains($0.id)
        }
    }

    func suggest(_ page: DinnerAgreementPage) -> [DinnerAgreementNight]? {
        guard reviewed(page), let plan = page.agreement else { return nil }
        let days = plan.days.sorted()
        let claimed = days.filter { !cooks(on: $0, page: page).isEmpty }
        var remaining = page.dinners.filter { votes[$0.id] == .yes }
        var meals = [String: UUID]()
        // Protect fixed dates first, then preserve other existing dates before
        // filling gaps. A flexible meal can't crowd out a date-bound one.
        for pass in 0...2 {
            for day in claimed where meals[day] == nil {
                guard let index = remaining.firstIndex(where: { meal in
                    switch pass {
                    case 0: return meal.fixedDay && meal.day == day
                    case 1: return meal.day == day
                    default: return !meal.fixedDay
                    }
                }) else { continue }
                meals[day] = remaining.remove(at: index).id
            }
        }
        // Count commitments with just one possible cook first. Split the
        // remaining nights between the adults with the fewest assigned meals.
        var counts = [UUID: Int]()
        var roster = [String: DinnerAgreementNight]()
        for count in 1...2 {
            for day in claimed {
                let adults = cooks(on: day, page: page)
                guard let meal = meals[day], adults.count == count,
                      let cook = adults.min(by: { counts[$0.id, default: 0] < counts[$1.id, default: 0] }) else { continue }
                counts[cook.id, default: 0] += 1
                roster[day] = .init(day: day, occurrenceId: meal, cookId: cook.id)
            }
        }
        return days.map { roster[$0] ?? DinnerAgreementNight(day: $0, fallback: .noCook) }
    }

    func proposal(_ rows: [DinnerAgreementNight], page: DinnerAgreementPage) -> DinnerAgreementAction? {
        guard reviewed(page), rows.map(\.day) == page.agreement?.days.sorted() else { return nil }
        for row in rows {
            if let meal = row.occurrenceId {
                guard alternatives(on: row.day, in: rows, page: page).contains(where: { $0.id == meal }),
                      cooks(on: row.day, page: page).contains(where: { $0.id == row.cookId }) else { return nil }
            } else if row.fallback == nil { return nil }
        }
        return .propose(rows)
    }
}
