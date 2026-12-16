import XCTest
import CoreDomain
import EventKit
@testable import RoomInTheCart

final class DinnerCalendarFitTests: XCTestCase {
    private let zone = "America/New_York"

    private func day(_ index: Int) throws -> MealDay {
        try MealDay(year: 2027, month: 3, day: 13 + index, timeZoneIdentifier: zone)
    }
    private func window(_ index: Int) throws -> DateInterval {
        try XCTUnwrap(DinnerCalendarFit.window(day(index), from: 17, until: 20))
    }
    private func week(_ minutes: [Int?], fixed: Set<Int> = [], open: Set<Int> = [],
                      taskOn: Int? = nil) throws -> DinnerCalendarFit {
        var shop = ShoppingLedger(title: "Pickup", basis: ShopBasis(timeZoneIdentifier: zone))
        var nights: [DinnerCalendarFit.Night] = []
        var reserved: [DateInterval] = []
        for index in minutes.indices {
            let date = try day(index)
            let recipe = MealTemplate(title: "Meal \(index)", leadTimeMinutes: minutes[index])
            let id = try shop.chooseMeal(recipe, on: date.date)
            var task: DinnerPrepTask?
            if index == taskOn {
                let saved = DinnerPrepTask(shopID: shop.id, occurrenceID: id, instruction: "Set out pans", daysBefore: 1,
                                            hour: 18, dinnerDay: date)
                reserved.append(DateInterval(start: try saved.dueDate(), duration: 1800))
                task = saved
            }
            nights.append(.init(day: date, window: try window(index),
                                meal: open.contains(index) ? nil : shop.mealOccurrences.last,
                                prep: task, fixed: fixed.contains(index)))
        }
        return DinnerCalendarFit(shopID: shop.id, nights: nights, reserved: reserved)
    }

    func testDinnerWindowUsesCivilClockAndMergesBusyTimeWithoutCombiningShortGaps() throws {
        let first = try window(0)
        let second = try window(1)
        XCTAssertEqual(second.start.timeIntervalSince(first.start), 23 * 3600)
        let blocks = [
            DateInterval(start: second.start.addingTimeInterval(60 * 60), duration: 3600),
            DateInterval(start: second.start.addingTimeInterval(45 * 60), duration: 3600),
            DateInterval(start: second.start.addingTimeInterval(45 * 60), duration: 600),
            DateInterval(start: second.end, duration: 600)
        ]
        let gaps = DinnerCalendarFit.gaps(second, busy: blocks, now: second.start.addingTimeInterval(300))
        XCTAssertEqual(gaps.map(\.duration), [40 * 60, 60 * 60])
        XCTAssertTrue(DinnerCalendarFit.gaps(first, busy: blocks, now: second.start).isEmpty)
    }

    func testCalendarFiltersCancelledFreeAndOutsideEventsAndClipsAllDayEvents() throws {
        let slot = try window(1)
        func block(status: EKEventStatus = .confirmed, availability: EKEventAvailability = .busy,
                   start: Date? = nil) -> DateInterval? {
            DinnerBusyCalendar.busyTime(start: start ?? slot.start.addingTimeInterval(-3600),
                end: slot.end.addingTimeInterval(3600), status: status, availability: availability, in: slot)
        }
        XCTAssertNil(block(status: .canceled))
        XCTAssertNil(block(availability: .free))
        XCTAssertNil(block(start: slot.end))
        XCTAssertEqual(block(), slot)
        XCTAssertEqual(block(status: .tentative), slot)
    }

    func testManualOrImportedBlockReordersOnlyKnownMovableMealsAndChangeReversesSuggestion() throws {
        let fit = try week([85, 20, 5, nil, 10], fixed: [2])
        let slow = try XCTUnwrap(fit.nights[0].meal)
        let fast = try XCTUnwrap(fit.nights[1].meal)
        let pinned = try XCTUnwrap(fit.nights[4].meal)
        let late = DateInterval(start: try window(0).start, duration: 150 * 60)
        var choices = DinnerCalendarFit.Choices()
        choices.pinned.insert(pinned.id)
        choices.manual[try day(0)] = [late]
        let manual = fit.suggest(choices, calendar: [], now: .distantPast, instruction: "Get pans")
        XCTAssertEqual(manual.moves, [slow.id: try day(1), fast.id: try day(0)])
        XCTAssertFalse(manual.dinners.contains(where: \.conflict))
        XCTAssertEqual(manual.dinners.filter { $0.minutes == nil }.count, 1)
        choices.manual.removeAll()
        let imported = fit.suggest(choices, calendar: [late], now: .distantPast, instruction: "Get pans")
        XCTAssertEqual(imported.moves, manual.moves)
        let moved = DateInterval(start: try window(1).start, duration: 150 * 60)
        XCTAssertTrue(fit.suggest(choices, calendar: [moved], now: .distantPast, instruction: "Get pans").moves.isEmpty)
        XCTAssertEqual(slow.scheduledDay, try day(0))
    }

    func testManualDurationUnlocksUnknownDinnerButCannotMoveAConflictToAnotherNight() throws {
        let fit = try week([65, nil])
        let meal = try XCTUnwrap(fit.nights[1].meal)
        var choices = DinnerCalendarFit.Choices()
        let late = DateInterval(start: try window(0).start, duration: 150 * 60)
        func plan() -> DinnerCalendarFit.Plan {
            fit.suggest(choices, calendar: [late], now: .distantPast, instruction: "Check pans")
        }
        XCTAssertTrue(plan().moves.isEmpty)
        choices.minutes[meal.id] = "0"
        XCTAssertTrue(plan().moves.isEmpty)
        choices.minutes[meal.id] = "22"
        XCTAssertEqual(plan().moves[meal.id], try day(0))
        choices.manual[try day(1)] = [DateInterval(start: try window(1).start, duration: 150 * 60)]
        XCTAssertTrue(plan().moves.isEmpty)
    }

    func testPrepUsesAnEarlierOpenHourAndPreservesHonestDinnerConflict() throws {
        let fit = try week([nil, nil, 75], fixed: [1], open: [0, 1])
        let first = try window(0)
        let last = try window(2)
        let blocks = [DateInterval(start: first.end.addingTimeInterval(-3600), end: first.end), last]
        let plan = fit.suggest(.init(), calendar: blocks, now: .distantPast, instruction: "Check pots")
        let task = try XCTUnwrap(plan.prep.first?.task)
        XCTAssertEqual(task.daysBefore, 2)
        XCTAssertEqual(task.hour, 18)
        XCTAssertEqual(task.instruction, "Check pots")
        XCTAssertTrue(plan.dinners.first?.conflict == true)
        XCTAssertTrue(fit.suggest(.init(), calendar: blocks, now: first.end, instruction: "Check pots").prep.isEmpty)
    }

    func testConflictingSavedPrepKeepsTaskIdentityAndNeverMovesLater() throws {
        let fit = try week([nil, nil, 45], open: [0, 1], taskOn: 2)
        let old = try XCTUnwrap(fit.nights[2].prep)
        let plan = fit.suggest(.init(), calendar: [try window(1)], now: .distantPast, instruction: "Other")
        let task = try XCTUnwrap(plan.prep.first?.task)
        XCTAssertEqual(task.id, old.id)
        XCTAssertEqual(task.instruction, old.instruction)
        XCTAssertLessThan(try task.dueDate(), try old.dueDate())
        let blocked = fit.suggest(.init(), calendar: [try window(0), try window(1)], now: .distantPast, instruction: "Other")
        XCTAssertEqual(blocked.unresolvedPrep, [old.occurrenceID])
        XCTAssertTrue(blocked.prep.isEmpty)
    }

    @MainActor func testSelectBeforeQueryRecheckMovementAndRevokeAccess() async throws {
        let source = DinnerBusyCalendar.Source(id: "one", title: "Private")
        var allowed = true
        let windows = [try window(0), try window(1)]
        var current = windows[0]
        let reader = DinnerBusyReader(read: { request, selected, periods in
            if request {
                XCTAssertTrue(periods.isEmpty)
                XCTAssertTrue(selected.isEmpty)
            } else {
                XCTAssertEqual(selected, [source.id])
                XCTAssertEqual(periods, windows)
            }
            return DinnerBusyCalendar(sources: [source], blocks: selected.isEmpty ? [] : [current, current])
        }, permitted: { allowed })
        await reader.refresh(windows: windows, requestAccess: true)
        XCTAssertTrue(reader.selected.isEmpty)
        XCTAssertTrue(reader.blocks.isEmpty)
        await reader.refresh(windows: windows, selecting: [source.id])
        XCTAssertEqual(reader.blocks, [windows[0]])
        let token = reader.token
        XCTAssertTrue(reader.permits(token))
        current = windows[1]
        let unchanged = await reader.refresh(windows: windows)
        XCTAssertFalse(unchanged)
        XCTAssertFalse(reader.permits(token))
        XCTAssertEqual(reader.blocks, [windows[1]])
        allowed = false
        XCTAssertFalse(reader.permits(reader.token))
        await reader.refresh(windows: windows)
        XCTAssertTrue(reader.unavailable)
        XCTAssertTrue(reader.selected.isEmpty)
        XCTAssertTrue(reader.sources.isEmpty)
        XCTAssertTrue(reader.blocks.isEmpty)
    }

    @MainActor func testLeavingManualReviewInvalidatesAnInFlightSaveWithoutRequestingAccess() {
        let reader = DinnerBusyReader(read: { _, _, _ in XCTFail("Unexpected event query"); return nil },
                                      permitted: { false })
        let reviewed = reader.token
        XCTAssertTrue(reader.permits(reviewed))
        reader.suspend()
        XCTAssertFalse(reader.permits(reviewed))
        XCTAssertTrue(reader.permits(reader.token))
    }

    @MainActor func testPermissionDeniedAndRemovedCalendarLeaveManualInputAvailable() async throws {
        let denied = DinnerBusyReader(read: { _, _, _ in nil }, permitted: { false })
        await denied.refresh(windows: [], requestAccess: true)
        XCTAssertTrue(denied.unavailable)
        XCTAssertTrue(denied.permits(denied.token))
        let removed = DinnerBusyReader(read: { request, _, _ in
            .init(sources: [.init(id: request ? "original" : "another", title: "Calendar")], blocks: [])
        }, permitted: { true })
        await removed.refresh(windows: [], requestAccess: true)
        await removed.refresh(windows: [try window(0)], selecting: ["original"])
        XCTAssertTrue(removed.selected.isEmpty)
        XCTAssertTrue(removed.unavailable)
        XCTAssertTrue(removed.blocks.isEmpty)
    }
}
