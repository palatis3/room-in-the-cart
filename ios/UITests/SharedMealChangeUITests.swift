#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

/// Isolated fixture target only. Normal full-suite builds contain no shared-meal fixture tests.
/// Shopper Apply starts with one explicitly tracked, unknown-quantity manual
/// soup item. These journeys cover proposal editing, not initial adoption.
@MainActor final class SharedMealChangeUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("S17-shared-meal-failure") }
        app.terminate()
    }
    private func launch(shopperSeed: Bool = false, deadline: Bool = false, ingredientRemoval: Bool = false, repeatWeek: Bool = false) {
        app.launchArguments = ["--ui-testing", "--shared-meal-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + (shopperSeed ? ["--shopper-meal-seed"] : []) + (deadline ? ["--shared-meal-deadline-fixture"] : [])
        if repeatWeek { app.launchArguments.append("--shared-repeat-week-fixture") }
        if ingredientRemoval { app.launchArguments += ["--shared-meal-group-amount-fixture", "--shared-meal-removal-fixture"] }
        app.launch()
        let ready = deadline ? app.navigationBars["Shared household shop"] : app.buttons["meal-change-occurrence"]
        XCTAssertTrue(ready.waitForExistence(timeout: 25))
    }
    private func chooseOccurrence() {
        tap(app.buttons["meal-change-occurrence"])
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Fixture shared soup")).firstMatch)
    }
    private func proposalFromShopper() {
        if !app.buttons["Guest, ingredient, and serving-group proposals"].isHittable {
            tap(app.navigationBars.buttons.element(boundBy: 0))
        }
        tap(app.buttons["Guest, ingredient, and serving-group proposals"])
        let proposals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
            "meal-change-proposal.55555555-5555-4555-8555-555555555555."))
        let proposal = proposals.firstMatch
        reveal(proposal, fullyVisible: true)
        XCTAssertEqual(proposals.count, 1)
        XCTAssertTrue(proposal.label.contains("Fixture guest soup"), proposal.label)
        let reference = String(proposal.identifier.dropFirst("meal-change-proposal.".count))
        tap(proposal)
        let details = app.buttons["meal-change-details." + reference]
        tap(details)
        XCTAssertEqual(details.value as? String, "Expanded")
        assertText("Original reviewed meal")
        assertText("Fixture shared soup")
        tap(details)
        tap(element("meal-change-shopper-review"))
    }
    private func openFoodReview() {
        tap(app.buttons["Review entered shared shop"])
        XCTAssertTrue(app.buttons["sharedFood.cancel"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Amounts and sources"].exists)
    }
    private func reviewFoodAmounts() {
        enableSwitch("I reviewed the changed meal and all retained food commitments")
        enableSwitch("I accept unresolved quantities or restrictions for this item")
        tap(app.buttons["sharedFood.preview"])
        assertFoodApplyDisabled()
    }
    private func assertFoodApplyDisabled() {
        for attempt in 0..<24 {
            guard let screen = try? app.snapshot() else { continue }
            let (bounds, area) = scrollGeometry(screen: screen)
            var nodes = [screen]
            var upward = attempt < 16
            while let node = nodes.popLast() {
                if node.elementType == .button && node.identifier == "sharedFood.apply" && !node.frame.isEmpty {
                    if area.contains(CGPoint(x: node.frame.midX, y: node.frame.midY)) {
                        XCTAssertFalse(node.isEnabled, "The shopper must acknowledge the review before applying")
                        return
                    }
                    upward = node.frame.midY > area.midY
                    break
                }
                nodes.append(contentsOf: node.children)
            }
            scrollContent(upward: upward, area: area, bounds: bounds)
        }
        XCTFail("The preview must show a disabled Apply before acknowledgement")
    }
    private func approveSharedDraft() {
        assertText("Entered soup packs")
        openFoodReview()
        assertText("Fixture guest soup")
        reviewFoodAmounts()
        assertText("Entered soup packs")
        assertText("Unresolved quantities or restrictions accepted for this item")
        capture("S17-actual-shared-pack-and-checkout-review")
        acknowledgeFoodReview()
        tap(app.buttons["sharedFood.apply"])
        let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Fixture shared applications: 1"), object: element("fixture.s17.applications"))
        XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 10), .completed)
        XCTAssertTrue(app.buttons["sharedFood.apply"].waitForNonExistence(timeout: 10))
        capture("S17-actual-shared-apply-confirmed-once")
    }
    func testSavedWeekResumesAfterLostFirstNightReplyInEnglish() {
        checkSavedWeekRecovery(spanish: false)
    }

    func testSavedWeekResumesAfterLostFirstNightReplyInMexicanSpanish() {
        checkSavedWeekRecovery(spanish: true)
    }

    private func checkSavedWeekRecovery(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--shared-meal-fixture", "--saved-week-ui-fixture",
                               "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        tap(element("fixture.s17.switch"))
        tap(app.buttons[spanish ? "Fechas de comidas compartidas" : "Shared meal dates"])
        let retry = app.buttons["savedWeek.retryConnection"]
        reveal(retry)
        XCTAssertEqual(retry.label, spanish ? "Volver a intentar la conexión" : "Retry connection")
        XCTAssertFalse(app.buttons["savedWeek.open"].exists)
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        tap(retry)
        tap(app.buttons["savedWeek.open"])
        let preview = app.buttons["savedWeek.preview"]
        reveal(preview)
        XCTAssertFalse(preview.isEnabled)
        let firstNight = "savedWeek.select.55555555-5555-4555-8555-555555555555"
        let secondNight = "savedWeek.select.88888888-8888-4888-8888-888888888888"
        enableSwitch(firstNight)
        enableSwitch(secondNight)
        XCTAssertFalse(app.switches["savedWeek.select.bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"].exists,
                       "A protected lunch is outside the removable dinner selection.")
        tap(preview)
        assertText("Almuerzo")
        func assertBasketRow(_ id: String, name: String, packs: String, reason: String) {
            let row = element("savedWeek.basket." + id)
            reveal(row)
            let detail = [row.label, row.value as? String ?? ""].joined(separator: " ")
            for fact in [name, packs, reason] { XCTAssertTrue(detail.contains(fact), detail) }
        }
        assertBasketRow("66666666-6666-4666-8666-666666666666", name: "Arroz", packs: "2 → 1",
                        reason: spanish ? "Incluye una cantidad apartada." : "Includes a protected reservation.")
        assertBasketRow("99999999-9999-4999-8999-999999999999", name: "Café", packs: "1 → 1",
                        reason: spanish ? "Incluye un artículo agregado por separado." : "Includes an independent grocery item.")
        let writes = element("fixture.s17.applications")
        XCTAssertEqual(writes.label, "Fixture shared applications: 0")
        tap(app.buttons["savedWeek.confirm"])

        // The fixture durably committed night one before dropping its reply.
        XCTAssertTrue(element("savedWeek.error").waitForExistence(timeout: 12))
        XCTAssertEqual(writes.label, "Fixture shared applications: 1")
        tap(app.buttons["savedWeek.reload"])
        let resume = app.buttons["savedWeek.resume"]
        tap(resume)
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Fixture shared applications: 2"),
                                                object: writes)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 12), .completed)
        XCTAssertTrue(resume.waitForNonExistence(timeout: 10))
        tap(app.buttons["savedWeek.reload"])
        reveal(preview)
        XCTAssertFalse(preview.isEnabled)
        XCTAssertFalse(app.switches[firstNight].exists)
        XCTAssertFalse(app.switches[secondNight].exists)
        XCTAssertEqual(writes.label, "Fixture shared applications: 2")
    }

    func testSavedWeekSeatLossClearsPreviewAndRejectsLateReply() {
        app.launchArguments = ["--ui-testing", "--shared-meal-fixture", "--saved-week-ui-fixture", "--week-seat-change",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let open = app.buttons["savedWeek.open"]
        let preview = app.buttons["savedWeek.preview"]
        let confirm = app.buttons["savedWeek.confirm"]
        let resume = app.buttons["savedWeek.resume"]
        let basket = element("savedWeek.basket.66666666-6666-4666-8666-666666666666")
        let writes = element("fixture.s17.applications")
        let requests = element("fixture.week.requests")
        let release = app.buttons["fixture.week.release"]
        let notice = element("savedWeek.seatNotice")

        func expectCount(_ count: Int) {
            let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@",
                "Fixture shared applications: \(count)"), object: writes)
            XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 10), .completed)
            XCTAssertEqual(requests.label, "\(count == 0 ? 0 : 1) confirmations · \(count) steps")
        }
        func requestPreview() {
            tap(open)
            reveal(preview)
            XCTAssertFalse(preview.isEnabled, "A new seat must not inherit an old selection.")
            enableSwitch("savedWeek.select.55555555-5555-4555-8555-555555555555")
            enableSwitch("savedWeek.select.88888888-8888-4888-8888-888888888888")
            tap(preview)
        }
        func removeSeat() {
            tap(app.buttons["fixture.week.remove"])
            XCTAssertTrue(app.buttons["fixture.week.reassign"].waitForExistence(timeout: 10))
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
            XCTAssertTrue(basket.waitForNonExistence(timeout: 5))
            XCTAssertTrue(resume.waitForNonExistence(timeout: 5))
            XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        }
        func returnToOrdinaryPlan() {
            // SwiftUI may pop a navigation link whose source was removed, or leave its access notice open.
            let bar = app.navigationBars["Change saved nights"]
            if bar.exists { tap(bar.buttons.firstMatch) }
            reveal(notice)
            XCTAssertFalse(open.exists)
            let proposals = app.buttons["Guest, ingredient, and serving-group proposals"]
            reveal(proposals)
            XCTAssertTrue(proposals.isEnabled)
            reveal(app.buttons["Refresh meal plan"])
            XCTAssertTrue(app.buttons["Refresh meal plan"].isEnabled)
        }
        func restoreAndRefresh() {
            tap(app.buttons["fixture.week.reassign"])
            XCTAssertTrue(app.buttons["fixture.week.remove"].waitForExistence(timeout: 5))
            XCTAssertFalse(open.exists, "The server-side assignment alone must not unlock cached results.")
            tap(app.buttons["Refresh meal plan"])
            reveal(open)
            XCTAssertFalse(notice.exists)
        }

        // Use the real initial offline failure and retry before changing only the named seat.
        XCTAssertTrue(app.navigationBars["Shared meal plan"].waitForExistence(timeout: 20))
        tap(app.buttons["savedWeek.retryConnection"])
        requestPreview()
        reveal(basket)
        reveal(confirm)
        removeSeat()
        returnToOrdinaryPlan()
        expectCount(0)
        capture("Week seat removed, ordinary shopper actions remain")

        restoreAndRefresh()
        requestPreview()
        XCTAssertTrue(release.waitForExistence(timeout: 10))
        removeSeat()
        tap(release)
        XCTAssertTrue(element("fixture.week.delivered").waitForExistence(timeout: 5))
        returnToOrdinaryPlan()
        XCTAssertFalse(basket.exists)
        XCTAssertFalse(confirm.exists)
        expectCount(0)

        restoreAndRefresh()
        requestPreview()
        reveal(basket)
        tap(confirm)
        // Night one committed before its reply was lost. A seat change must never auto-resume it.
        XCTAssertTrue(element("savedWeek.error").waitForExistence(timeout: 12))
        tap(app.buttons["savedWeek.reload"])
        reveal(resume)
        expectCount(1)
        removeSeat()
        returnToOrdinaryPlan()
        restoreAndRefresh()
        tap(open)
        reveal(resume)
        expectCount(1)
        tap(resume)
        expectCount(2)
        XCTAssertTrue(resume.waitForNonExistence(timeout: 10))
        tap(app.buttons["savedWeek.reload"])
        reveal(preview)
        XCTAssertFalse(preview.isEnabled)
        expectCount(2)
        capture("Reassigned shopper resumed just the unsaved night")
    }

    func testSharedRepeatReviewLoadsWhenOpenedForTheFirstTime() {
        let lastWeek = Calendar.current.date(byAdding: .day, value: -7, to: Date())!
        let sourceDate = lastWeek.formatted(Date.FormatStyle(date: .long, time: .omitted, locale: Locale(identifier: "en_US")))
        launch(repeatWeek: true)
        tap(element("fixture.s17.switch"))
        tap(app.buttons["Shared meal dates"])
        tap(app.buttons["week.series.open"])
        let sourceID = "week.series.select.55555555-5555-4555-8555-555555555555"
        let source = app.switches[sourceID]
        reveal(source, fullyVisible: true)
        XCTAssertTrue(source.label.contains("Fixture shared soup"), source.label)
        XCTAssertTrue(source.label.contains(sourceDate), source.label)
        XCTAssertEqual(source.value as? String, "0")
        enableSwitch(sourceID)
        let save = app.buttons["week.series.stage"]
        reveal(save)
        XCTAssertTrue(save.isEnabled)
    }
    func testPlannerCancelThenSendAndSeparateShopperCancelThenApplyExactlyOnce() {
        launch(); chooseOccurrence()
        enterReasonAndPrepare("Two guests; reviewed local ingredients")
        assertText("Fixture guest soup")
        capture("S17-planner-original-and-proposed-review")
        tap(app.buttons["Cancel proposal review"])
        XCTAssertEqual(element("fixture.s17.proposals").label, "Fixture shared proposals: 0")
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        tap(element("meal-change-prepare")); tap(element("meal-change-send"))
        let received = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Fixture shared proposals: 1"), object: element("fixture.s17.proposals"))
        XCTAssertEqual(XCTWaiter.wait(for: [received], timeout: 10), .completed)
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        capture("S17-proposal-received-without-basket-write")
        tap(element("fixture.s17.switch")); proposalFromShopper()
        tap(app.buttons["Cancel shared shop edit"])
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        proposalFromShopper()
        // The submitted proposal shows read-only meal facts in the shopper’s editor.
        assertText("Fixture guest soup")
        approveSharedDraft()
        XCTAssertEqual(element("fixture.s17.proposals").label, "Fixture shared proposals: 1")
    }
    func testAssignedShopperMapsLocalSeedWithoutPlannerPostAndCanCancel() {
        launch(shopperSeed: true); chooseOccurrence()
        tap(element("meal-change-shopper-seed"))
        let enteredMeal = app.textFields["Meal name"]
        reveal(enteredMeal); XCTAssertEqual(enteredMeal.value as? String, "Fixture guest soup")
        tap(app.buttons["Cancel shared shop edit"])
        XCTAssertEqual(element("fixture.s17.proposals").label, "Fixture shared proposals: 0")
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        tap(element("fixture.s17.seed")); chooseOccurrence(); tap(element("meal-change-shopper-seed"))
        approveSharedDraft()
        XCTAssertEqual(element("fixture.s17.proposals").label, "Fixture shared proposals: 0")
    }
    func testRemovingBoundSideReachesProposalReviewAndCancelMakesNoSharedWrite() {
        launch(ingredientRemoval: true); chooseOccurrence()
        tap(app.buttons["Tomato side"])
        tap(app.buttons["Remove proposed ingredient"])
        XCTAssertFalse(app.buttons["Tomato side"].exists)
        enterReasonAndPrepare("Remove only the tomato side; keep the protected lunch")
        reveal(app.buttons["meal-change-send"])
        XCTAssertTrue(app.buttons["meal-change-send"].isEnabled)
        capture("S17-bound-side-removed-review-keeps-other-allocations")
        tap(app.buttons["Cancel proposal review"])
        XCTAssertEqual(element("fixture.s17.proposals").label, "Fixture shared proposals: 0")
        XCTAssertEqual(element("fixture.s17.applications").label, "Fixture shared applications: 0")
        tap(app.buttons["Lunch"])
        tap(app.buttons["Refresh shared changes"])
        chooseOccurrence()
        let restoredSide = app.buttons["Tomato side"]
        reveal(restoredSide, fullyVisible: true)
        XCTAssertTrue(restoredSide.isHittable)
        capture("S17-cancelled-side-removal-original-draft-reopened")
    }
    func testShopperReviewsRepeatedClockTimeThenMovesDayWithoutExtendingDeadline() {
        launch(deadline: true)
        tap(app.buttons["Edit shared items and quote"])
        tap(app.buttons["Edit this meal"])
        tap(element("sharedMeal.editDeadline"))
        let preview = element("sharedMeal.deadlinePreview")
        assertElementContains("sharedMeal.deadlinePreview", "November 1, 2026")
        XCTAssertTrue(preview.label.contains("1:30"))
        XCTAssertTrue(preview.label.contains("America/New_York (UTC−04:00)"))
        tap(element("sharedMeal.deadlineZone"))
        let zoneList = app.navigationBars["Scheduled time zone"]
        XCTAssertTrue(zoneList.waitForExistence(timeout: 8))
        zoneList.buttons.firstMatch.tap()
        assertElementContains("sharedMeal.deadlinePreview", "America/New_York (UTC−04:00)")
        tap(element("sharedMeal.deadlineZone"))
        XCTAssertTrue(zoneList.waitForExistence(timeout: 8))
        let zoneSearch = app.searchFields.firstMatch
        if !zoneSearch.exists { app.swipeDown() }
        tap(zoneSearch)
        zoneSearch.typeText("America/New_York")
        tap(app.buttons["America/New_York"])
        assertElementContains("sharedMeal.deadlinePreview", "America/New_York (UTC−04:00)")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Repeated clock time")).firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "UTC−05:00")).firstMatch)
        assertElementContains("sharedMeal.deadlinePreview", "1:30")
        XCTAssertTrue(preview.label.contains("America/New_York (UTC−05:00)"))
        tap(element("sharedMeal.useDeadline"))
        openFoodReview()
        assertText("Before"); assertText("After")
        assertDeadline(contains: "America/New_York (UTC−04:00)")
        assertDeadline(contains: "America/New_York (UTC−05:00)")
        reviewFoodAmounts()
        assertDeadline(contains: "America/New_York (UTC−04:00)")
        assertDeadline(contains: "America/New_York (UTC−05:00)")
        acknowledgeFoodReview()
        tap(app.buttons["sharedFood.apply"])
        let count = element("fixture.s17.applications")
        let published = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Fixture shared applications: 1"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [published], timeout: 10), .completed)
        XCTAssertTrue(app.buttons["sharedFood.apply"].waitForNonExistence(timeout: 10))

        tap(app.buttons["Edit shared items and quote"])
        tap(app.buttons["Edit this meal"])
        let picker = element("sharedMeal.day")
        tap(picker)
        XCTAssertEqual(element("sharedMeal.dayPreview").label, "November 1, 2026")
        let nextDay = element("sharedMeal.dayCalendar").collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", "November 2")).firstMatch
        XCTAssertTrue(nextDay.waitForExistence(timeout: 5))
        tap(nextDay)
        XCTAssertEqual(element("sharedMeal.dayPreview").label, "November 2, 2026")
        tap(element("sharedMeal.cancelDay"))
        XCTAssertEqual(picker.value as? String, "November 1, 2026")
        assertText("America/New_York (UTC−05:00)")
        tap(picker)
        // Confirming the unchanged date must also preserve the reviewed deadline.
        tap(element("sharedMeal.useDay"))
        assertText("America/New_York (UTC−05:00)")
        tap(picker)
        tap(nextDay)
        tap(element("sharedMeal.useDay"))
        XCTAssertTrue(element("sharedMeal.dayCalendar").waitForNonExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "November 2, 2026")
        assertText("The new day has no deadline until you set one.")
        openFoodReview()
        assertText("Before"); assertText("After")
        assertDeadline(contains: "America/New_York (UTC−05:00)")
        assertText("November 2, 2026")
        assertDeadline(contains: "Unknown")
        reviewFoodAmounts()
        assertDeadline(contains: "America/New_York (UTC−05:00)")
        assertDeadline(contains: "Unknown")
        XCTAssertEqual(count.label, "Fixture shared applications: 1")
        capture("S09-shopper-reviewed-day-move-without-deadline")
    }

    private func assertDeadline(contains expected: String) {
        // The editor behind the sheet also exposes deadline facts. Limit the
        // lookup to the form containing this review's Before and After values.
        // Reviewing packs ends at the bottom; the lazy section header must be
        // visible again before it can identify the review's collection.
        reveal(app.staticTexts["Reviewed meal change"], fullyVisible: true, searchTowardEndFirst: false)
        let forms = app.collectionViews.containing(.staticText, identifier: "Reviewed meal change")
        XCTAssertEqual(forms.count, 1, "The active meal review must have one form")
        let row = forms.firstMatch.staticTexts.matching(identifier: "sharedMeal.deadlineFact")
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", expected, expected)).firstMatch
        reveal(row, fullyVisible: true, searchTowardEndFirst: false)
        XCTAssertTrue((row.label + " " + (row.value as? String ?? "")).contains(expected), row.debugDescription)
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tap(_ target: XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable, target.debugDescription); target.tap() }
    private func enableSwitch(_ label: String) {
        let control = app.switches[label]
        reveal(control, fullyVisible: true)
        if control.value as? String == "0" {
            // The accessibility frame includes the Form label. Tap the trailing switch itself.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(control.value as? String, "1", "The reviewed switch must be on: \(label)")
    }
    private func acknowledgeFoodReview() {
        let id = "sharedFood.acknowledged"
        let control = app.switches[id]
        reveal(control, fullyVisible: true)
        XCTAssertEqual(control.value as? String, "0")
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        // The hosted failure's hierarchy already showed value 1 while XCTest
        // repeatedly stalled resolving the live switch after the tap. Read
        // its stable identifier from a fresh tree, keeping the state assertion.
        func value() -> String? {
            guard let snapshot = try? app.snapshot() else { return nil }
            var nodes = [snapshot]
            while let node = nodes.popLast() {
                if node.elementType == .switch && node.identifier == id {
                    return node.value as? String
                }
                nodes.append(contentsOf: node.children)
            }
            return nil
        }
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in value() == "1" }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        XCTAssertEqual(value(), "1", "The reviewed switch must be on")
    }
    private func enterReasonAndPrepare(_ reason: String) {
        let field = element("meal-change-reason")
        reveal(field, fullyVisible: true)
        field.tap()
        let doneID = "meal-change-keyboard-done"
        let done = app.buttons[doneID]
        XCTAssertTrue(done.waitForExistence(timeout: 5), "The planner must be editing the proposal reason")
        field.typeText(reason)
        XCTAssertEqual(field.value as? String, reason)
        tap(done)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        let review = app.buttons["meal-change-prepare"]
        reveal(review, fullyVisible: true)
        review.tap()
    }
    private func reveal(_ target: XCUIElement, fullyVisible: Bool = false, searchTowardEndFirst: Bool = true) {
        for attempt in 0...24 {
            let (bounds, area) = scrollGeometry()
            // Removing an ingredient can recycle the reason field between
            // exists and a live frame read. Reacquire it on the next scroll.
            let frame = target.exists ? ((try? target.snapshot().frame) ?? .zero) : .zero
            let visible = !frame.isEmpty && (!fullyVisible || (frame.minY >= area.minY && frame.maxY <= area.maxY))
            if visible && target.isHittable { return }
            if attempt == 24 { break }
            let upward: Bool
            if !frame.isEmpty {
                upward = frame.midY > area.midY
            } else { upward = attempt < 16 ? searchTowardEndFirst : !searchTowardEndFirst }
            scrollContent(upward: upward, area: area, bounds: bounds)
        }
        XCTFail("Missing actionable UI element: \(target.debugDescription)")
    }
    private func scrollGeometry(screen: (any XCUIElementSnapshot)? = nil) -> (bounds: CGRect, area: CGRect) {
        // Opening a review can dismiss the keyboard between live XCUI queries.
        // Use one captured layout for the keyboard, navigation bars and drag.
        let snapshot = screen ?? (try? app.snapshot())
        let bounds = snapshot?.frame ?? app.frame
        var keyboardTop = bounds.maxY
        var barBottom = bounds.minY + 88
        var elements = snapshot.map { [$0] } ?? []
        while let element = elements.popLast() {
            let frame = element.frame
            if !frame.isEmpty && frame.intersects(bounds) {
                if element.elementType == .keyboard { keyboardTop = min(keyboardTop, frame.minY) }
                if element.elementType == .navigationBar { barBottom = max(barBottom, frame.maxY) }
            }
            elements.append(contentsOf: element.children)
        }
        let top = max(bounds.minY + 88, min(barBottom + 12, keyboardTop - 140))
        let bottom = min(bounds.maxY - 100, keyboardTop - 16)
        let area = CGRect(x: bounds.minX + 24, y: top, width: bounds.width - 48, height: max(80, bottom - top))
        return (bounds, area)
    }
    private func scrollContent(upward: Bool, area: CGRect, bounds: CGRect) {
        // Whole-app swipes can start on the software keyboard. Drag only in
        // the observed unobscured content, and still require real hittability.
        let high = area.minY + area.height * 0.2, low = area.minY + area.height * 0.8
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? low : high) - bounds.minY))
        let end = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? high : low) - bounds.minY))
        start.press(forDuration: 0.05, thenDragTo: end)
    }
    private func assertText(_ text: String) {
        for attempt in 0..<24 {
            guard let screen = try? app.snapshot() else { continue }
            let (bounds, area) = scrollGeometry(screen: screen)
            // The form can recycle an offscreen row between a live query and reading its frame.
            var nodes = [screen]
            var frames: [CGRect] = []
            while let node = nodes.popLast() {
                if node.elementType == .staticText && node.label.contains(text) && !node.frame.isEmpty {
                    frames.append(node.frame)
                }
                nodes.append(contentsOf: node.children.reversed())
            }
            if frames.contains(where: {
                area.contains(CGPoint(x: $0.midX, y: $0.midY)) && $0.minY >= area.minY && $0.maxY <= area.maxY
            }) { return }
            let upward = frames.first.map { $0.midY > area.midY } ?? (attempt < 16)
            scrollContent(upward: upward, area: area, bounds: bounds)
        }
        XCTFail("Missing visible text: \(text)")
    }
    private func assertElementContains(_ id: String, _ text: String) {
        let target = element(id); reveal(target); XCTAssertTrue(target.label.contains(text), target.label)
    }
    private func choose(_ label: String, value: String) {
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
        tap(app.buttons[value])
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
#endif
