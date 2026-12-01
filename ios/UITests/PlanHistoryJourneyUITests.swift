import XCTest

final class PlanHistoryJourneyUITests: XCTestCase {
    private let app = XCUIApplication()

    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Free sample accessibility hierarchy"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Free sample failure"
            image.lifetime = .keepAlways
            add(image)
        }
        app.terminate()
    }

    func testEnglishFreeBasketReturnsToTheSameTwoDinnerExample() {
        exerciseFreeBasket(spanish: false)
    }

    func testSpanishLargeTypeFreeBasketReturnsToTheSameTwoDinnerExample() {
        exerciseFreeBasket(spanish: true)
    }

    private func exerciseFreeBasket(spanish: Bool) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--reset-test-workspace",
                               "-AppleLanguages", spanish ? "(es-MX)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if spanish {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        tap(app.tabBars.buttons[spanish ? "Cenas" : "Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        let name = app.descendants(matching: .any).matching(identifier: "ledgerShopName")
            .matching(NSPredicate(format: "elementType IN %@", [XCUIElement.ElementType.textField.rawValue,
                                                               XCUIElement.ElementType.textView.rawValue])).firstMatch
        tap(name)
        name.typeText("Mercado Sol")
        tap(app.buttons["ledger.shopName.done"])
        tap(app.buttons["ledgerCreateShop"])
        tap(app.buttons["dinner.threeNightBasket"])
        tap(app.buttons["membership.sample"])

        let subtotal = app.descendants(matching: .any).matching(identifier: "membership.sample.subtotal").firstMatch
        reveal(subtotal)
        let tacos = subtotal.label + (subtotal.value as? String ?? "")
        let soupChoice = app.buttons[spanish ? "Sopa de tortilla" : "Tortilla soup"]
        if spanish {
            let picker = app.buttons["membership.sample.dinners"]
            reveal(picker, towardTop: true)
            picker.tap()
        }
        reveal(soupChoice, towardTop: true)
        soupChoice.tap()
        reveal(subtotal)
        let soup = subtotal.label + (subtotal.value as? String ?? "")
        XCTAssertNotEqual(soup, tacos)
        let missing = app.descendants(matching: .any).matching(identifier: "membership.sample.unpriced").firstMatch
        reveal(missing)
        XCTAssertEqual(missing.value as? String, spanish ? "Falta el precio" : "Price missing")

        tap(app.buttons["membership.sample.membership"])
        let returnToExample = app.buttons["membership.free"]
        reveal(returnToExample)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(returnToExample.frame))
        XCTAssertEqual(returnToExample.label, spanish ? "Volver al ejemplo" : "Back to the example")
        returnToExample.tap()
        XCTAssertTrue(returnToExample.waitForNonExistence(timeout: 5))
        reveal(subtotal, towardTop: true)
        XCTAssertEqual(subtotal.label + (subtotal.value as? String ?? ""), soup)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = spanish ? "Two-dinner sample after returning · es-MX · AX5" : "Two-dinner sample after returning · English"
        image.lifetime = .keepAlways
        add(image)
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for step in 0..<24 {
            if element.exists && element.isHittable && window.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { return }
            if (step < 16) == towardTop { app.swipeDown() } else { app.swipeUp() }
        }
        XCTFail("Could not reach \(element)", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, file: file, line: line)
        element.tap()
    }
}
