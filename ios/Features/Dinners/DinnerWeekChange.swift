import Foundation
import CoreDomain

/// Both weekly tools operate on the same private list. Keep authority out of
/// the saved ledger and invalidate the review if either source changes.
struct DinnerWeekBasis: Equatable {
    let origin: DinnerFeatureModel.ChosenMealsOrigin
    let ledgerRevision: Int64
    let pickupWorkspace: UUID
    let pantryGeneration: UUID
    let selectedPickup: UUID?
    let pickupHeads: [UUID: Int64]
    let pantry: DinnerPantrySupply.Basis?
    let phase: BasketPhase
    let today: MealDay
    let paid: Bool

    @MainActor init(model: DinnerFeatureModel, pickup: PickupModel) throws {
        guard let origin = model.chosenMealsOrigin, let shop = model.shop,
              model.basketPrepAccess(), model.localIdeaWorkspaceID != nil,
              let ledger = pickup.recoveryLedger, ledger === model.store, ledger.ready,
              pickup.ready, !pickup.saving, !pickup.hasPendingSave, let workspace = pickup.sourceWorkspaceID,
              pickup.journeys.first(where: { $0.id == shop.id })?.closedAt == nil
        else { throw DinnerPlanningError.forbidden }
        self.origin = origin
        ledgerRevision = ledger.revision
        pickupWorkspace = workspace
        pantryGeneration = pickup.privatePantryGeneration
        selectedPickup = pickup.selectedID
        pickupHeads = pickup.sourceHeads(for: [shop.id])
        pantry = try pickup.pantryReviewContext()?.dinnerBasis
        phase = model.phaseProvider(shop.id)
        today = try MealDay(date: model.clock(), timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        paid = model.paid
    }
}

struct DinnerWeekChange {
    fileprivate let basis: DinnerWeekBasis
    fileprivate let proposal: DinnerProposal?
    fileprivate let datesBefore: [UUID: MealDay]
    let prepBefore: [DinnerPrepTask]
    let prepAfter: [DinnerPrepTask]
    let scheduleBefore: [DinnerServeSchedule]
    let scheduleAfter: [DinnerServeSchedule]
    var isolated: Bool { !basis.paid }

    fileprivate func timesAvailable(at now: Date) -> Bool {
        prepAfter.allSatisfy { task in
            guard let due = try? task.dueDate() else { return false }
            return due > now
        } && scheduleAfter.allSatisfy { schedule in
            guard let start = try? schedule.sequence().first?.start else { return false }
            return start > now && start >= schedule.earliestStart
        }
    }

    // Re-date by wall time. A skipped or repeated hour needs the cook's review.
    fileprivate static func moved(_ schedule: DinnerServeSchedule, to day: MealDay) throws -> DinnerServeSchedule {
        var calendar = Calendar(identifier: .gregorian)
        guard let zone = TimeZone(identifier: day.timeZoneIdentifier), let noon = day.date else {
            throw DinnerPlanningError.stalePreview
        }
        calendar.timeZone = zone
        let hour = calendar.component(.hour, from: schedule.serveAt)
        let minute = calendar.component(.minute, from: schedule.serveAt)
        let second = calendar.component(.second, from: schedule.serveAt)
        guard let first = calendar.date(bySettingHour: hour, minute: minute, second: second, of: noon,
                                        matchingPolicy: .strict, repeatedTimePolicy: .first),
              let last = calendar.date(bySettingHour: hour, minute: minute, second: second, of: noon,
                                       matchingPolicy: .strict, repeatedTimePolicy: .last),
              first == last, calendar.isDate(noon, inSameDayAs: first)
        else { throw DinnerPlanningError.reviewRequired("serveTime") }
        var updated = schedule
        updated.dinnerDay = day
        updated.serveAt = first
        return updated
    }

    fileprivate func write(undo: Bool, shop: inout ShoppingLedger, state: inout DinnerPlanningState,
                           access: DinnerAccessContext, at now: Date) throws {
        try access.validate(shopID: shop.id, at: now, applying: true)
        guard case .local = access.scope, !isolated, access.hasPaidTools else { throw DinnerPlanningError.forbidden }
        if let proposal {
            let operation: DinnerProposal
            if undo {
                let changes = datesBefore.map { DinnerLedgerChange.move(occurrenceID: $0.key, day: $0.value) }
                operation = try DinnerPlanningEngine.preview(changes: changes, tool: .recovery, ledger: shop,
                    state: state, access: access, phase: basis.phase, at: now).proposal
            } else { operation = proposal }
            _ = try DinnerPlanningEngine.apply(operation, ledger: &shop, state: &state,
                access: access, phase: basis.phase, at: now)
        }
        for task in prepAfter {
            let previous = prepBefore.first { $0.occurrenceID == task.occurrenceID }
            try state.setPrep(undo ? previous : task, replacing: undo ? task : previous, mealID: task.occurrenceID,
                              ledger: shop, expectedRevision: shop.revisionID, access: access, at: now)
        }
        for (old, updated) in zip(scheduleBefore, scheduleAfter) {
            try state.setServeSchedule(undo ? old : updated, replacing: undo ? updated : old, mealID: old.occurrenceID,
                                       ledger: shop, expectedRevision: shop.revisionID, access: access, at: now)
        }
    }
}

/// A compensating operation is available only for the exact saved version.
/// It never rolls the entire workspace back to a prior snapshot.
struct DinnerWeekUndo {
    fileprivate let review: DinnerWeekChange
    fileprivate let basis: DinnerWeekBasis
}

extension DinnerFeatureModel {
    func previewWeekChange(moves: [UUID: MealDay], prep: [DinnerPrepTask] = [],
                           pickup: PickupModel) throws -> DinnerWeekChange {
        let basis = try DinnerWeekBasis(model: self, pickup: pickup)
        let affected = Set(moves.keys).union(prep.map(\.occurrenceID))
        guard editable, let shop, !affected.isEmpty, affected.count <= 7,
              Set(prep.map(\.occurrenceID)).count == prep.count,
              Set(moves.values).count == moves.count else { throw DinnerPlanningError.stalePreview }
        let current = try currentMeals(pickup: pickup)
        let journey = pickup.journeys.first { $0.id == shop.id }
        let notes = state.weekNotes.filter { $0.shopID == shop.id }
        let guests = Set(notes.filter { $0.kind == .guests }.map(\.day.iso8601))
        let blocked = guests.union(notes.filter { $0.kind == .away }.map(\.day.iso8601))
        var before: [UUID: MealDay] = [:]
        var tasks: [DinnerPrepTask] = [], updates: [DinnerPrepTask] = []
        var schedules: [DinnerServeSchedule] = [], movedSchedules: [DinnerServeSchedule] = []
        for id in affected.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard case .original(let meal) = try current.occurrence(id),
                  DinnerPrepAlerts.canNotify(meal, shopID: shop.id, pickup: pickup),
                  let date = meal.scheduledDay, date.timeZoneIdentifier == basis.today.timeZoneIdentifier,
                  date.iso8601 >= basis.today.iso8601, !guests.contains(date.iso8601),
                  !journeyContainsCarryover(meal: id, journey: journey)
            else { throw DinnerPlanningError.stalePreview }
            let target = moves[id] ?? date
            if let day = moves[id] {
                guard day != date, day.timeZoneIdentifier == date.timeZoneIdentifier,
                      day.iso8601 >= basis.today.iso8601, !blocked.contains(day.iso8601),
                      !meal.servingGroups.contains(where: \.isProtected),
                      current.cooked(on: day).isEmpty, current.on(day).allSatisfy({ moves[$0.id] != nil })
                else { throw DinnerPlanningError.reviewRequired("openNights") }
                before[id] = date
                if let schedule = state.serveSchedules.first(where: { $0.shopID == shop.id && $0.occurrenceID == id }) {
                    guard schedule.dinnerDay == date else { throw DinnerPlanningError.stalePreview }
                    schedules.append(schedule)
                    movedSchedules.append(try DinnerWeekChange.moved(schedule, to: day))
                }
            }
            let old = state.prepTasks.first { $0.shopID == shop.id && $0.occurrenceID == id }
            let replacement = prep.first(where: { $0.occurrenceID == id }) ?? old?.moved(to: target)
            if let replacement, replacement != old {
                guard old?.completedAt == nil, old == nil || (old?.id == replacement.id && old?.dinnerDay == date),
                      replacement.shopID == shop.id, replacement.dinnerDay == target, replacement.completedAt == nil,
                      !replacement.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      replacement.instruction.utf8.count <= 512,
                      !blocked.contains(try MealDay(date: replacement.dueDate(), timeZoneIdentifier: target.timeZoneIdentifier).iso8601)
                else { throw DinnerPlanningError.reviewRequired("prepTime") }
                if let old { tasks.append(old) }
                updates.append(replacement)
            }
        }
        guard !before.isEmpty || !updates.isEmpty else { throw DinnerPlanningError.stalePreview }
        let changes = moves.sorted { $0.value.iso8601 < $1.value.iso8601 }
            .map { DinnerLedgerChange.move(occurrenceID: $0.key, day: $0.value) }
        let proposal = changes.isEmpty ? nil : try DinnerPlanningEngine.preview(changes: changes, tool: .recovery,
            ledger: shop, state: state, access: access(for: shop.id), phase: basis.phase, at: clock(),
            isolated: !basis.paid).proposal
        let review = DinnerWeekChange(basis: basis, proposal: proposal, datesBefore: before, prepBefore: tasks,
            prepAfter: updates, scheduleBefore: schedules, scheduleAfter: movedSchedules)
        guard review.timesAvailable(at: clock()) else { throw DinnerPlanningError.reviewRequired("prepTime") }
        return review
    }

    private func journeyContainsCarryover(meal: UUID, journey: PickupJourney?) -> Bool {
        journey?.awayCarryovers.contains { $0.phase != .cancelled && $0.intent.plan.source.id == meal } == true
    }

    @discardableResult
    func applyWeekChange(_ review: DinnerWeekChange, pickup: PickupModel,
                         authorize: @escaping @MainActor () -> Bool = { true }) async -> DinnerWeekUndo? {
        guard !review.isolated else { report(DinnerPlanningError.paidAccessRequired); return nil }
        guard await writeWeekChange(review, basis: review.basis, undo: false, pickup: pickup, authorize: authorize),
              let saved = try? DinnerWeekBasis(model: self, pickup: pickup),
              saved.ledgerRevision == review.basis.ledgerRevision + 1, saved.origin == review.basis.origin,
              saved.pickupHeads == review.basis.pickupHeads, saved.pantry == review.basis.pantry,
              saved.pickupWorkspace == review.basis.pickupWorkspace, saved.phase == review.basis.phase,
              saved.pantryGeneration == review.basis.pantryGeneration
        else { return nil }
        return DinnerWeekUndo(review: review, basis: saved)
    }

    @discardableResult
    func undoWeekChange(_ undo: DinnerWeekUndo, pickup: PickupModel) async -> Bool {
        await writeWeekChange(undo.review, basis: undo.basis, undo: true, pickup: pickup, authorize: { true })
    }

    private func writeWeekChange(_ review: DinnerWeekChange, basis: DinnerWeekBasis, undo: Bool,
                                 pickup: PickupModel, authorize: @escaping @MainActor () -> Bool) async -> Bool {
        let live = { @MainActor [weak self, weak pickup] in
            guard let self, let pickup, basis.paid, authorize(),
                  (try? DinnerWeekBasis(model: self, pickup: pickup)) == basis,
                  let actor = try? self.access(for: basis.origin.shopID),
                  (try? actor.validate(shopID: basis.origin.shopID, at: self.clock(), applying: true)) != nil
            else { return false }
            return undo || review.timesAvailable(at: self.clock())
        }
        guard editable, live() else { report(DinnerPlanningError.stalePreview); return false }
        return await mutate(key: "dinner-week-\(UUID())", shopID: basis.origin.shopID,
                            reviewedPantryBasis: basis.pantry, reauthorize: live) { workspace, index, access, now in
            try review.write(undo: undo, shop: &workspace.shops[index], state: &workspace.dinnerPlanning,
                             access: access, at: now)
        }
    }
}
