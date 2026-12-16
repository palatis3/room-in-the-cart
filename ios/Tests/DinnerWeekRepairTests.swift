import XCTest
import CoreDomain
@testable import RoomInTheCart

@MainActor final class DinnerWeekRepairTests: XCTestCase {
    private let zone = "America/New_York"

    private func day(_ number: Int) throws -> MealDay {
        try MealDay(year: 2026, month: 11, day: number, timeZoneIdentifier: zone)
    }

    private func count(_ number: Int64) throws -> Quantity {
        .init(amount: try Rational(number), unit: .count, originalLiteral: String(number))
    }

    private final class Permission {
        var paid = true
        var actor = "shopper"
        var assigned = "shopper"
    }

    private struct Fixture {
        let ledger: LedgerModel
        let pickup: PickupModel
        let planner: DinnerFeatureModel
        let permission: Permission
        let tacos: UUID
        let stew: UUID
        let wraps: UUID
    }

    private func fixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let now = try XCTUnwrap(day(8).date)
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"), clock: { now })
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"), clock: { now })
        cleanup.track(ledger, pickup)
        await ledger.open()
        await pickup.load()
        pickup.bindCookLedger(ledger)
        let workspace = try XCTUnwrap(ledger.sourceWorkspaceID)
        var shop = ShoppingLedger(title: "Dinners", basis: .init(branch: "Main", mode: .pickup, slot: now, timeZoneIdentifier: zone))
        let wraps = try shop.addManualLine(name: "Wraps", quantity: count(8), at: now)
        let supply = try XCTUnwrap(shop.contributions(forLineID: wraps).first?.id)
        let tacos = try shop.chooseMeal(.init(title: "Tacos", ingredients: [.init(name: "Wraps", quantity: count(6))]),
                                        on: day(10).date, at: now)
        let ingredient = try XCTUnwrap(shop.mealOccurrences.first?.ingredientContributionIDs.first)
        try shop.linkContribution(contributionID: ingredient, within: supply, quantity: count(6), at: now)
        try shop.addProtectedNeed(name: "Wraps", quantity: count(2), purpose: "Lunch", within: supply, at: now)
        let stew = try shop.chooseMeal(.init(title: "Stew", ingredients: [.init(name: "Beans", quantity: count(2))]),
                                       on: day(11).date, at: now)
        let seeded = await ledger.change(key: "dinner-week-test") { value in
            value.shops = [shop]
            value.selectedShopID = shop.id
        }
        XCTAssertTrue(seeded)
        let permission = Permission()
        let planner = DinnerFeatureModel(store: ledger, access: { id in
            .init(scope: .local(workspaceID: workspace), actorID: permission.actor, shopID: id,
                  assignedShopperID: permission.assigned, canPlan: true, canReadBudget: true, hasPaidTools: permission.paid,
                  roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        }, phase: { id in pickup.journeys.first { $0.id == id }?.basket?.phase ?? .draft },
           clock: { now }, basketPrepAccess: { true })
        return .init(ledger: ledger, pickup: pickup, planner: planner, permission: permission,
                     tacos: tacos, stew: stew, wraps: wraps)
    }

    func testTwoRankedCancellationOptionsRespectAwayNotesAndLockedDinners() async throws {
        let f = try await fixture()
        let editor = try XCTUnwrap(f.planner.editorIdentity)
        let away = try DinnerWeekNote(shopID: editor.shopID, day: day(12), kind: .away, text: "Work")
        let added = await f.planner.saveNote(away, editor: editor)
        XCTAssertTrue(added)
        let basis = f.ledger.workspace
        let week = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        let choices = try f.planner.weekRepairChoices(week, trigger: .cancelled(day(10)), locked: [f.stew], pickup: f.pickup)
        XCTAssertEqual(choices.map { $0.moves[f.tacos] }, try [day(13), day(14)])
        XCTAssertTrue(choices.allSatisfy { $0.moves[f.stew] == nil })
        XCTAssertEqual(week.protected.count, 1)
        XCTAssertEqual(basis, f.ledger.workspace)
        XCTAssertThrowsError(try f.planner.previewWeekChange(moves: [f.tacos: day(11)], pickup: f.pickup))
        XCTAssertThrowsError(try f.planner.previewWeekChange(moves: [f.tacos: day(12)], pickup: f.pickup))
    }

    func testCanceledNightCannotKeepPrepForALockedDinner() async throws {
        let f = try await fixture()
        let shop = try XCTUnwrap(f.ledger.shop)
        let editor = try XCTUnwrap(f.planner.editorIdentity)
        let canceled = try day(10)
        let task = try DinnerPrepTask(shopID: shop.id, occurrenceID: f.stew, instruction: "Soak beans",
                                      daysBefore: 1, hour: 18, dinnerDay: day(11))
        let added = await f.planner.savePrep(task, previous: nil, mealID: f.stew, revision: shop.revisionID, editor: editor)
        XCTAssertTrue(added)
        let week = try f.planner.weekRepair(start: canceled, pickup: f.pickup)
        let blocked = try f.planner.weekRepairChoices(week, trigger: .cancelled(canceled), locked: [f.stew], pickup: f.pickup)
        XCTAssertTrue(blocked.isEmpty)
        XCTAssertEqual(week.fixedPrep(on: canceled, locked: [f.stew]), task)
        let available = try f.planner.weekRepairChoices(week, trigger: .cancelled(canceled), locked: [], pickup: f.pickup)
        XCTAssertEqual(available.count, 2)
        for option in available {
            let updated = try XCTUnwrap(option.review.prepAfter.first { $0.id == task.id })
            XCTAssertNotEqual(try MealDay(date: updated.dueDate(), timeZoneIdentifier: zone), canceled)
        }
    }

    func testGuestNightsStayFixedWhetherOccupiedOrEmpty() async throws {
        let f = try await fixture()
        let editor = try XCTUnwrap(f.planner.editorIdentity)
        let guestDinner = try day(11), guestOpening = try day(12)
        for date in [guestDinner, guestOpening] {
            let note = DinnerWeekNote(shopID: editor.shopID, day: date, kind: .guests, text: "Friends")
            let added = await f.planner.saveNote(note, editor: editor)
            XCTAssertTrue(added)
        }
        let week = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        XCTAssertEqual(week.dinners.first(where: { $0.id == f.stew })?.locked, true)
        let options = try f.planner.weekRepairChoices(week, trigger: .cancelled(day(10)), locked: [], pickup: f.pickup)
        XCTAssertEqual(options.map { $0.moves[f.tacos] }, try [day(13), day(14)])
        XCTAssertTrue(options.allSatisfy { $0.moves[f.stew] == nil })
        let blocked = try f.planner.weekRepairChoices(week, trigger: .cancelled(guestDinner), locked: [], pickup: f.pickup)
        XCTAssertTrue(blocked.isEmpty)
        XCTAssertThrowsError(try f.planner.previewWeekChange(moves: [f.stew: day(13)], pickup: f.pickup))
        XCTAssertThrowsError(try f.planner.previewWeekChange(moves: [f.tacos: guestOpening], pickup: f.pickup))
        let task = try DinnerPrepTask(shopID: editor.shopID, occurrenceID: f.tacos, instruction: "Mix",
                                      daysBefore: 1, hour: 18, dinnerDay: day(13))
        XCTAssertThrowsError(try f.planner.previewWeekChange(moves: [f.tacos: day(13)], prep: [task], pickup: f.pickup))
    }

    func testSwappedNightsMovePrepAndServeScheduleInOneSaveAndUndoPreservesLunch() async throws {
        let f = try await fixture()
        let shop = try XCTUnwrap(f.ledger.shop)
        let editor = try XCTUnwrap(f.planner.editorIdentity)
        let tuesday = try day(10), wednesday = try day(11)
        let task = DinnerPrepTask(shopID: shop.id, occurrenceID: f.tacos, instruction: "Mix filling",
                                  daysBefore: 1, hour: 18, dinnerDay: tuesday)
        let schedule = DinnerServeSchedule(shopID: shop.id, occurrenceID: f.tacos, dinnerDay: tuesday,
            serveAt: try XCTUnwrap(tuesday.date).addingTimeInterval(6 * 3600),
            dishes: [.init(name: "Tacos", steps: [.init(instruction: "Fill", minutes: 10)])])
        let savedTask = await f.planner.savePrep(task, previous: nil, mealID: f.tacos, revision: shop.revisionID, editor: editor)
        let savedSchedule = await f.planner.saveServeSchedule(schedule, previous: nil, mealID: f.tacos,
            revision: shop.revisionID, editor: editor, pickup: f.pickup)
        XCTAssertTrue(savedTask && savedSchedule)
        let revision = f.ledger.revision
        let proposal = try f.planner.previewWeekChange(moves: [f.tacos: wednesday, f.stew: tuesday], pickup: f.pickup)
        XCTAssertEqual(proposal.prepBefore, [task])
        XCTAssertEqual(proposal.scheduleBefore, [schedule])
        let receipt = await f.planner.applyWeekChange(proposal, pickup: f.pickup)
        let undo = try XCTUnwrap(receipt)
        XCTAssertEqual(f.ledger.revision, revision + 1)
        XCTAssertEqual(f.planner.state.applyReceipts.last?.proposal.changes.count, 2)
        XCTAssertEqual(f.planner.state.prepTasks, [task.moved(to: wednesday)])
        XCTAssertEqual(f.planner.state.serveSchedules.first?.serveAt, try XCTUnwrap(wednesday.date).addingTimeInterval(6 * 3600))
        XCTAssertEqual(f.ledger.shop?.allocations, shop.allocations)
        XCTAssertEqual(f.ledger.shop?.contributions, shop.contributions)
        let restored = await f.planner.undoWeekChange(undo, pickup: f.pickup)
        XCTAssertTrue(restored)
        XCTAssertEqual(f.ledger.revision, revision + 2)
        XCTAssertEqual(f.ledger.shop?.mealOccurrences, shop.mealOccurrences)
        XCTAssertEqual(f.planner.state.prepTasks, [task])
        XCTAssertEqual(f.planner.state.serveSchedules, [schedule])
        XCTAssertEqual(f.ledger.shop?.allocations, shop.allocations)
        let secondUndo = await f.planner.undoWeekChange(undo, pickup: f.pickup)
        XCTAssertFalse(secondUndo)
    }

    func testPaidScopeAndLiveRecheckRequiredEvenForPrepOnlyAndStaleUndo() async throws {
        let f = try await fixture()
        let shop = try XCTUnwrap(f.ledger.shop)
        let task = try DinnerPrepTask(shopID: shop.id, occurrenceID: f.tacos, instruction: "Mix",
                                      daysBefore: 1, hour: 17, dinnerDay: day(10))
        let original = f.ledger.workspace
        f.permission.paid = false
        let preview = try f.planner.previewWeekChange(moves: [f.tacos: day(12)], pickup: f.pickup)
        XCTAssertTrue(preview.isolated)
        f.permission.paid = true
        let free = await f.planner.applyWeekChange(preview, pickup: f.pickup)
        XCTAssertNil(free)
        let review = try f.planner.previewWeekChange(moves: [:], prep: [task], pickup: f.pickup)
        f.permission.assigned = "another shopper"
        let reassigned = await f.planner.applyWeekChange(review, pickup: f.pickup)
        XCTAssertNil(reassigned)
        f.permission.assigned = "shopper"
        f.permission.paid = false
        let expired = await f.planner.applyWeekChange(review, pickup: f.pickup)
        XCTAssertNil(expired)
        f.permission.paid = true
        let revoked = await f.planner.applyWeekChange(review, pickup: f.pickup, authorize: { false })
        XCTAssertNil(revoked)
        XCTAssertEqual(f.ledger.workspace, original)
        let applied = await f.planner.applyWeekChange(review, pickup: f.pickup)
        let undo = try XCTUnwrap(applied)
        let later = try DinnerWeekNote(shopID: shop.id, day: day(11), kind: .away, text: "Travel")
        let owner = try XCTUnwrap(f.planner.editorIdentity)
        let changed = await f.planner.saveNote(later, editor: owner)
        XCTAssertTrue(changed)
        let undone = await f.planner.undoWeekChange(undo, pickup: f.pickup)
        XCTAssertFalse(undone)
        XCTAssertEqual(f.planner.state.prepTasks, [task])
        XCTAssertEqual(f.planner.state.weekNotes, [later])
    }

    func testTwoShortDinnersShareOnePackAndUnknownConversionsStayUnknown() throws {
        let id = UUID()
        let offer = try PackOffer(id: "wraps", label: "Six wraps", usableQuantity: count(6), price: nil)
        func gap(_ amount: Quantity) -> DinnerRepairGap {
            .init(id: UUID(), foodID: id, name: "Wraps", amount: amount)
        }
        var gaps = try [gap(count(1)), gap(count(5))]
        let combined = DinnerRepairTopUp.group(gaps, offers: [id: offer])
        XCTAssertEqual(combined.count, 1)
        XCTAssertEqual(combined.first?.extraPacks, 1)
        XCTAssertNil(DinnerRepairTopUp.group(gaps, offers: [:]).first?.extraPacks)
        gaps.append(gap(.init(amount: .one, unit: .gram, originalLiteral: "1 g")))
        XCTAssertNil(DinnerRepairTopUp.group(gaps, offers: [id: offer]).first?.extraPacks)
    }

    func testPlacedPickupMovesCoveredDinnerFirstAndKeepsReceiptsAndClaims() async throws {
        let f = try await fixture()
        let shop = try XCTUnwrap(f.ledger.shop)
        let now = f.planner.clock()
        let packs = try LedgerPackReview.prepare(ledger: f.ledger, shopID: shop.id, lineID: f.wraps,
            offerA: .init(id: "four", label: "Four wraps", usableQuantity: count(4), price: .init(minorUnits: 200)),
            offerB: .init(id: "six", label: "Six wraps", usableQuantity: count(6), price: .init(minorUnits: 300)),
            itemCap: nil, at: now, source: "Package")
        let packed = try await packs.save(offerID: "four", ledger: f.ledger)
        XCTAssertTrue(packed)
        let checkout = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: f.ledger.revision,
            previous: nil, packSelections: f.ledger.workspace.packSelections, workspaceID: f.ledger.sourceWorkspaceID)
        let applied = try await LedgerCheckoutAdapter.apply(checkout, ledger: f.ledger, pickup: f.pickup)
        XCTAssertTrue(applied)
        let quoted = await f.pickup.setQuote(.init(scope: .wholeCheckout, context: checkout.context,
            pricing: .inclusiveTotal(.exact(.init(minorUnits: 700)))), cap: nil)
        let frozen = await f.pickup.freeze()
        let placed = await f.pickup.reportPlaced()
        XCTAssertTrue(quoted && frozen && placed)
        let pending = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        XCTAssertTrue(pending.topUps.isEmpty, "An unobserved arrival is not a shortage.")
        let meals = try f.pickup.recoveryDefinitions()
        XCTAssertNil(DinnerWeekRepair.pickupStart(meals, pickup: f.pickup, ledger: f.ledger))
        for line in checkout.lines {
            let wraps = line.id == f.wraps
            let key = ReceiptKey(sourceEventID: line.name, orderLineID: line.id, branchID: "Main", segmentID: "one")
            let quantity = try count(wraps ? 4 : 2)
            let recorded = await f.pickup.receive(.init(key: key, itemName: line.name, received: quantity,
                disposition: wraps ? .partial : .received, receivedAt: now),
                usable: .init(id: UUID(), receipt: key, usable: quantity, confirmedAt: now, confirmedMatchToOrderLine: true))
            XCTAssertTrue(recorded)
        }
        let live = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        XCTAssertEqual(live.firstShortage, try day(10))
        XCTAssertEqual(DinnerWeekRepair.pickupStart(meals, pickup: f.pickup, ledger: f.ledger), try day(10))
        XCTAssertEqual(live.topUps.first?.amount?.amount, try Rational(4))
        XCTAssertEqual(live.topUps.first?.extraPacks, 1)
        let options = try f.planner.weekRepairChoices(live, trigger: .replenish(day(11)), locked: [], pickup: f.pickup)
        XCTAssertEqual(options.count, 2)
        let best = try XCTUnwrap(options.first)
        XCTAssertEqual(best.moves[f.tacos], try day(11))
        XCTAssertEqual(best.moves[f.stew], try day(10))
        let pickupBefore = f.pickup.journey
        let saved = await f.planner.applyWeekChange(best.review, pickup: f.pickup)
        XCTAssertNotNil(saved)
        XCTAssertEqual(f.pickup.journey, pickupBefore)
        XCTAssertEqual(f.ledger.shop?.allocations, shop.allocations)

        let first = try XCTUnwrap(pickupBefore?.pickup?.usableObservations.first { $0.receipt.orderLineID == f.wraps })
        let changed = try await f.pickup.confirmUsable(.init(id: UUID(), receipt: first.receipt, usable: count(1),
            confirmedAt: now, supersedesID: first.id, confirmedMatchToOrderLine: true))
        XCTAssertTrue(changed)
        let reduced = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        XCTAssertEqual(reduced.topUps.first?.amount?.amount, try Rational(7), "Include the lunch shortage once.")
        XCTAssertEqual(reduced.topUps.first?.extraPacks, 2)

        let split = ReceiptKey(sourceEventID: "Wraps", orderLineID: f.wraps, branchID: "Main", segmentID: "two")
        let unconfirmed = try await f.pickup.receive(.init(key: split, itemName: "Wraps", received: count(1),
            disposition: .partial, receivedAt: now), usable: nil)
        XCTAssertTrue(unconfirmed)
        let mixed = try f.planner.weekRepair(start: day(10), pickup: f.pickup)
        XCTAssertTrue(mixed.topUps.isEmpty)
        XCTAssertNil(DinnerWeekRepair.pickupStart(meals, pickup: f.pickup, ledger: f.ledger))
    }
}
