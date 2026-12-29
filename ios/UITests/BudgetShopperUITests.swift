import XCTest

@MainActor final class BudgetShopperUITests: XCTestCase {
    func testTapFiveGroceriesUndoOneAndCheckWhatStillNeedsPricing() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func tap(_ button: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            let ready = NSPredicate(format: "exists == true AND enabled == true")
            let wait = XCTNSPredicateExpectation(predicate: ready, object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 12), .completed, file: file, line: line)
            button.tap()
        }

        func expectText(_ id: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            let condition = NSPredicate(format: "exists == true AND label CONTAINS %@", label)
            let wait = XCTNSPredicateExpectation(predicate: condition, object: element)
            XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 10), .completed, file: file, line: line)
        }

        let tab = app.tabBars.buttons["Shop"]
        let sideTab = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", "Shop", "cart")).firstMatch
        tap(tab.waitForExistence(timeout: 5) ? tab : sideTab)
        let staples = ["milk", "eggs", "tortillas", "bread", "apples"]
        for key in staples {
            let chip = app.buttons["quickGrocery.starter." + key]
            XCTAssertTrue(chip.waitForExistence(timeout: 8))
            XCTAssertGreaterThanOrEqual(chip.frame.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(chip.frame.maxX, app.frame.maxX)
            XCTAssertGreaterThanOrEqual(chip.frame.height, 44)
        }
        let shelf = XCTAttachment(screenshot: app.screenshot())
        shelf.name = "Five starter groceries fit without a horizontal swipe"
        shelf.lifetime = .keepAlways
        add(shelf)
        for key in staples {
            tap(app.buttons["quickGrocery.starter." + key])
            expectText("quickGrocery.added", key.capitalized)
        }
        let scroll = app.scrollViews["shopContentScroll"]
        let undo = app.buttons["quickGrocery.undo"]
        if !undo.isHittable { scroll.swipeUp() }
        tap(undo)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        let open = app.buttons["listCost.open"]
        if !open.isHittable { scroll.swipeUp() }
        tap(open)
        expectText("listCost.missing", "4 items need prices")
        XCTAssertFalse(app.images["listCost.missing"].exists)
        tap(app.buttons["listCost.cap"])
        let cap = app.textFields["ledgerCap"]
        XCTAssertTrue(cap.waitForExistence(timeout: 8))
        XCTAssertTrue(cap.isHittable)
        tap(app.navigationBars.buttons["Cancel"].firstMatch)
        expectText("listCost.missing", "4 items need prices")
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "listCost.edit.")).firstMatch)
        let field = app.textFields["listCost.amount"]
        tap(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8),
                      "Tapping the total row must focus the editor even on a compact phone.")
        field.typeText("4.75")
        tap(app.buttons["listCost.save"])
        expectText("listCost.subtotal", "$4.75")
        expectText("listCost.missing", "3 items need prices")
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "One estimate and three groceries still without prices"
        evidence.lifetime = .keepAlways
        add(evidence)
        tap(app.buttons["listCost.done"])
        XCTAssertTrue(app.buttons["listCost.open"].waitForExistence(timeout: 8))
    }
}
