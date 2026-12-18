#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

/// Real production entry/models/client against a guarded transport. No physical VoiceOver claim.
@MainActor final class HistoryGrantReadUITests: XCTestCase {
    private var app: XCUIApplication!
    private let launchLocale = Locale(identifier: "en_US")
    private let allowed = "90000000-0000-4000-8000-000000000005"
    private let foreign = "90000000-0000-4000-8000-000000000006"
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier:"dev.roominthecart.app.debug")
        app.launchArguments = ["--ui-testing","--history-grant-read-fixture","-AppleLanguages","(en)","-AppleLocale",launchLocale.identifier,"-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryL"]
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("E09-grant-read-failure") }; app.terminate()
    }
    func testFreeGrantDiscoversReadOnlyShopOpensRawRecordsAndRejectsPaidAndForeignAccess() {
        openGrantedHistory()
        let create = element("history.newObservation"); reveal(create); XCTAssertFalse(create.isEnabled)
        let guidance = element("history.observationAccess")
        reveal(guidance)
        XCTAssertTrue(guidance.label.contains("Only the assigned shopper can record a price."))
        XCTAssertFalse(app.staticTexts[foreign].exists,"A remembered foreign source must not become a visible saved reference")
        let remembered = element("history.savedReference." + allowed)
        reveal(remembered)
        XCTAssertTrue(remembered.label.contains(allowed))
        XCTAssertFalse(remembered.label.contains("Shop reference"))
        XCTAssertFalse(remembered.label.contains("90000000-0000-4000-8000-000000000003"))
        XCTAssertFalse(remembered.label.contains("Grant-only oats"))
        openAllowedObservation()
        reveal(remembered)
        XCTAssertTrue(remembered.label.contains("Grant-only oats"))
        XCTAssertTrue(remembered.label.contains("12 oz dry pack"))
        assertText("Grant-only oats"); assertText("12 oz dry pack")
        reveal(displayedUSD(minorUnits: 349))
        capture("E09-free-granted-observation-without-shopper-authority")
        let search = element("history.loadPrices")
        reveal(search)
        XCTAssertEqual(search.label, "Check price history access")
        tap(search); atLeast("paid",1)
        assertText("Your authorized saved raw records remain available")
        XCTAssertFalse(app.staticTexts["Conditional minimum remaining"].exists)
        periodTab(); openRawPlan()
        assertText("Saved raw plan · no calculated balance"); assertText("Permitted saved November plan")
        capture("E09-free-saved-period-envelope-without-calculated-balance")
        let totals = element("history.analyzePeriod")
        reveal(totals)
        XCTAssertEqual(totals.label, "Check access to period totals")
        XCTAssertFalse(element("history.newPeriod").exists)
        tap(totals); atLeast("paid",2)
        XCTAssertFalse(app.staticTexts["Permitted saved November plan"].exists)
        XCTAssertFalse(app.staticTexts["Conditional maximum remaining"].exists)
        openRawPlan()
        assertText("This raw record does not calculate a remaining balance")
        XCTAssertFalse(app.buttons["Edit this period plan"].exists)
        XCTAssertFalse(element("history.applyReviewed").exists)
        assertNoWrites()
        capture("E09-granted-raw-plan-has-no-write-action")
        pricesTab()
        let reference = app.textFields["Saved observation reference"]
        fill(foreign,field:reference)
        tap(element("history.openSavedObservation")); atLeast("denied",1)
        XCTAssertTrue(app.buttons["Check access again"].waitForExistence(timeout:12))
        XCTAssertFalse(app.staticTexts["Grant-only oats"].exists)
        XCTAssertFalse(app.staticTexts["Permitted saved November plan"].exists)
        assertNoWrites()
        capture("E09-foreign-reference-clears-protected-disclosure")
    }
    func testPaidBasketOpensWithLoadedHistoryAndExpiryPreservesOnlyTheFreeRecord() {
        app.launchArguments.append("--history-paid-basket")
        openGrantedHistory()
        openAllowedObservation()
        tap(element("history.loadPrices"))
        let filters = element("history.priceFilters")
        tap(filters)
        fill("Rice", field: app.textFields["history.filterStore"])
        tap(filters)
        XCTAssertTrue(element("history.matchCount").exists)
        tap(element("history.clearFilters"))
        XCTAssertFalse(element("history.activeFilters").exists)
        let compare = element("history.compareBasket")
        tap(compare)
        assertText("Choose the first store")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap(compare)
        assertText("Choose the first store")
        tap(element("fixture.h09.expireSeat"))
        assertText("Planning access changed or expired")
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Choose the first store")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Prices and period budgets"].waitForExistence(timeout: 10))
        XCTAssertFalse(element("history.priceFilters").exists)
        XCTAssertFalse(element("history.activeFilters").exists)
        XCTAssertFalse(compare.exists)
        XCTAssertFalse(app.staticTexts["Basket-only rice"].exists)
        let remembered = element("history.savedReference." + allowed)
        for _ in 0..<12 where !remembered.isHittable { app.swipeDown() }
        XCTAssertTrue(remembered.isHittable)
        XCTAssertTrue(remembered.label.contains("Grant-only oats"))
        XCTAssertTrue(remembered.label.contains("12 oz dry pack"))
        assertText("Grant-only oats")
        assertNoWrites()
    }

    func testRevokedBudgetGrantClearsPreviouslyOpenedRawPeriodAndRememberedSource() {
        openGrantedHistory(); openAllowedObservation(); assertText("Grant-only oats")
        periodTab(); openRawPlan(); assertText("Permitted saved November plan")
        tap(element("history.loadPeriods"))
        XCTAssertTrue(element("history.openRawPeriod").waitForExistence(timeout: 8))
        assertText("Permitted saved November plan")
        XCTAssertFalse(displayedUSD(minorUnits: 10_000).exists)
        openRawPlan(); assertText("Permitted saved November plan")
        let savedBudget = displayedUSD(minorUnits: 10_000)
        reveal(savedBudget)
        tap(element("fixture.h09.revoke"))
        tap(element("history.openRawPeriod")); atLeast("denied",1)
        XCTAssertTrue(app.buttons["Check access again"].waitForExistence(timeout:12))
        XCTAssertFalse(app.staticTexts["Permitted saved November plan"].exists)
        XCTAssertFalse(app.staticTexts["Grant-only oats"].exists)
        XCTAssertFalse(app.buttons.containing(NSPredicate(format:"label CONTAINS %@",allowed)).firstMatch.exists)
        tap(app.buttons["Check access again"])
        XCTAssertFalse(app.staticTexts["Permitted saved November plan"].exists)
        XCTAssertFalse(savedBudget.exists)
        assertNoWrites()
        capture("E09-revocation-clears-raw-envelope-and-saved-source")
    }
    func testRefreshingHistoryAfterAnUnavailableRecordClearsBothDateFilters() throws {
        app.launchArguments.append("--history-paid-basket")
        openGrantedHistory()
        tap(element("history.loadPrices"))
        tap(element("history.priceFilters"))
        let start = app.switches["Filter from an evidence date"]
        let end = app.switches["Filter through an evidence date"]
        func setFilter(_ row: XCUIElement, enabled: Bool) {
            reveal(row, requiringVisibleCenter: true)
            XCTAssertEqual(row.value as? String, enabled ? "0" : "1")
            let thumb = row.switches.firstMatch
            let control = thumb.exists ? thumb : row
            reveal(control, requiringVisibleCenter: true)
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertEqual(row.value as? String, enabled ? "1" : "0")
        }
        setFilter(start, enabled: true)
        let date = app.datePickers.buttons.matching(NSPredicate(format: "label MATCHES %@", ".*[0-9]{4}$")).firstMatch
        reveal(date)
        let initial = date.label
        let bar = app.navigationBars["Prices and period budgets"].frame
        let origin = app.frame.origin
        let title = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: bar.midX - origin.x, dy: bar.midY - origin.y))
        date.tap()
        let days = app.datePickers.collectionViews.buttons
        let day = days.matching(NSPredicate(format: "enabled == true AND selected == false")).firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        func containsCalendar(_ node: any XCUIElementSnapshot, inPicker: Bool = false) -> Bool {
            if inPicker && node.elementType == .collectionView { return true }
            return node.children.contains { containsCalendar($0, inPicker: inPicker || node.elementType == .datePicker) }
        }
        if containsCalendar(try app.snapshot()) {
            title.tap()
        }
        reveal(date)
        let chosen = date.label
        XCTAssertNotEqual(chosen, initial)
        setFilter(start, enabled: false)
        XCTAssertFalse(app.staticTexts["Observed on or after"].exists)
        setFilter(start, enabled: true)
        XCTAssertEqual(date.label, chosen)
        setFilter(end, enabled: true)
        // On an iPhone SE the picker starts below its switch in the scrolling form.
        let endPickerLabel = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Observed on or before")).firstMatch
        reveal(endPickerLabel)
        XCTAssertTrue(endPickerLabel.isHittable)
        setFilter(end, enabled: false)
        XCTAssertEqual(start.value as? String, "1")
        setFilter(end, enabled: true)

        let reference = app.textFields["Saved observation reference"]
        fill(foreign, field: reference)
        tap(element("history.openSavedObservation"))
        atLeast("denied", 1)
        let refresh = app.buttons["Check access again"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 12))
        tap(refresh)
        XCTAssertTrue(element("history.newObservation").waitForExistence(timeout: 12))
        tap(element("history.loadPrices"))
        tap(element("history.priceFilters"))
        reveal(start)
        XCTAssertEqual(start.value as? String, "0", "Reloading history clears its lower date bound")
        reveal(end)
        XCTAssertEqual(end.value as? String, "0", "Reloading history clears its upper date bound")
        XCTAssertFalse(app.staticTexts["Observed on or after"].exists)
        XCTAssertFalse(app.staticTexts["Observed on or before"].exists)
        setFilter(start, enabled: true)
        XCTAssertNotEqual(date.label, chosen, "A refreshed history session starts with a new date selection")
    }
    private func displayedUSD(minorUnits: Int) -> XCUIElement {
        let amount = (Decimal(minorUnits) / 100).formatted(.currency(code: "USD").presentation(.isoCode).locale(launchLocale))
        return app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", amount)).firstMatch
    }

    private func openGrantedHistory() {
        app.launch()
        XCTAssertTrue(element("fixture.h09.openHistory").waitForExistence(timeout:20))
        tap(element("fixture.h09.openHistory"))
        XCTAssertTrue(element("history.newObservation").waitForExistence(timeout:15))
        XCTAssertFalse(element("history.newObservation").isEnabled)
        tap(app.buttons["Choose shared shop"])
        let granted = app.buttons["household.shopChoice.90000000-0000-4000-8000-000000000003"]
        XCTAssertTrue(granted.waitForExistence(timeout:15))
        XCTAssertTrue(element("household.shopChoiceScope").label.contains("throughout the app"))
        XCTAssertFalse(app.buttons["household.shopChoice.90000000-0000-4000-8000-000000000004"].exists)
        tap(granted)
        if app.buttons["Check access again"].waitForExistence(timeout:3) { tap(app.buttons["Check access again"]) }
        XCTAssertTrue(element("history.newObservation").waitForExistence(timeout:15))
        XCTAssertFalse(element("history.newObservation").isEnabled)
        assertNoWrites()
        capture("E09-grant-only-shop-discovered-independently-of-owned-shops")
    }
    private func openAllowedObservation() {
        tap(app.buttons.containing(NSPredicate(format:"label CONTAINS %@",allowed)).firstMatch)
    }
    private func openRawPlan() { tap(element("history.openRawPeriod")) }
    private func periodTab() { selectRecordsTab("Period budgets", destination: "history.loadPeriods") }
    private func pricesTab() { selectRecordsTab("Price records", destination: "history.newObservation") }
    private func selectRecordsTab(_ label: String, destination: String) {
        let control = app.segmentedControls.buttons[label]
        // Like tapWeekRow, require a visible action center: a clipped segment can
        // report hittable while XCTest's activation point lies under the header.
        for _ in 0..<24 {
            let area = historyContentArea().insetBy(dx: 0, dy: 8)
            guard area.width > 0, area.height > 44 else {
                XCTFail("No unobscured content area for records tab"); return
            }
            let exists = control.exists
            if exists && control.isHittable {
                let frame = control.frame
                if area.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                    control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: control)
                    XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed, "The requested records tab must be selected")
                    XCTAssertTrue(element(destination).waitForExistence(timeout: 8), "The requested records tab must expose its destination")
                    return
                }
            }
            let frame = exists ? control.frame : .zero
            // The section picker precedes the records in this form. When a lazy
            // row has left the accessibility tree, return toward the top instead
            // of spending twelve gestures searching farther down the records.
            let upward = !frame.isEmpty ? frame.midY > area.midY : false
            let bounds = app.frame, high = area.minY + area.height * 0.18, low = area.minY + area.height * 0.82
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? low : high) - bounds.minY))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? high : low) - bounds.minY)))
        }
        XCTFail("No visible center for records tab: " + control.debugDescription)
    }
    private func historyContentArea() -> CGRect {
        // One tree keeps the measured navigation/header and keyboard consistent.
        let snapshot = try? app.snapshot()
        let bounds = snapshot?.frame ?? app.frame
        var keyboardTop = bounds.maxY, barBottom = bounds.minY + 100
        var elements = snapshot.map { [$0] } ?? []
        while let value = elements.popLast() {
            let frame = value.frame
            if !frame.isEmpty && frame.intersects(bounds) {
                if value.elementType == .keyboard { keyboardTop = min(keyboardTop, frame.minY) }
                if value.elementType == .navigationBar || value.identifier == "fixture.h09.revoke" {
                    barBottom = max(barBottom, frame.maxY)
                }
            }
            elements.append(contentsOf: value.children)
        }
        let top = barBottom + 16, bottom = min(bounds.maxY - 70, keyboardTop - 20)
        return CGRect(x: bounds.minX + 24, y: top, width: max(0, bounds.width - 48), height: max(0, bottom - top))
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching:.any).matching(identifier:id).firstMatch }
    private func tap(_ value: XCUIElement) { reveal(value); XCTAssertTrue(value.isHittable,value.debugDescription); value.tap() }
    private func fill(_ text: String, field: XCUIElement) {
        // The fixed grant header can cover the center of a partly hittable field.
        reveal(field, requiringVisibleCenter: true)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
        let done = app.buttons.matching(identifier: "Done").firstMatch
        if done.exists && done.isHittable { done.tap() } else { app.swipeDown() }
    }
    private func assertText(_ text: String) { let value = app.staticTexts.containing(NSPredicate(format:"label CONTAINS %@",text)).firstMatch; reveal(value); XCTAssertTrue(value.isHittable,text) }
    private func assertNoWrites(file: StaticString = #filePath, line: UInt = #line) {
        // The fixture header is always mounted, and its write count only increases.
        let counter = app.staticTexts["fixture.h09.writes"]
        XCTAssertEqual(try counter.snapshot().label, "Writes: 0", file: file, line: line)
    }
    private func atLeast(_ id: String, _ minimum: Int) {
        let value = element("fixture.h09."+id)
        let e = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard value.exists, let number = Int(value.label.split(separator:":").last?.trimmingCharacters(in:.whitespaces) ?? "") else { return false }
            return number >= minimum
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[e],timeout:12),.completed)
    }
    private func reveal(_ value: XCUIElement, requiringVisibleCenter: Bool = false) {
        func visible() -> Bool {
            guard value.exists && value.isHittable else { return false }
            guard requiringVisibleCenter else { return true }
            // A clipped switch can be hittable even when its activation point is at the screen edge.
            let frame = value.frame
            return !frame.isEmpty && historyContentArea().contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        for attempt in 0..<30 {
            if visible() { return }
            let bounds = app.frame
            let keyboard = app.keyboards.allElementsBoundByIndex.filter(\.exists).map { $0.frame.minY }.min() ?? bounds.maxY
            let bars = app.navigationBars.allElementsBoundByIndex.filter(\.exists).map { $0.frame.maxY }.max() ?? bounds.minY+110
            let top = max(bounds.minY+100,min(bars+16,keyboard-150)), bottom = min(bounds.maxY-70,keyboard-20)
            let middle = (top+bottom)/2, high = top+(bottom-top)*0.18, low = top+(bottom-top)*0.82
            let up = value.exists && !value.frame.isEmpty ? value.frame.midY > middle : (attempt/6)%2 == 0
            let origin = app.coordinate(withNormalizedOffset:.zero)
            origin.withOffset(CGVector(dx:bounds.midX-bounds.minX,dy:(up ? low:high)-bounds.minY))
                .press(forDuration:0.05,thenDragTo:origin.withOffset(CGVector(dx:bounds.midX-bounds.minX,dy:(up ? high:low)-bounds.minY)))
        }
        XCTAssertTrue(visible(), "Missing visible history control: " + value.debugDescription)
    }
    private func capture(_ name: String) { let a = XCTAttachment(screenshot:app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }
}
#endif
