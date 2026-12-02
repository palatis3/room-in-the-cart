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

        let example = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", spanish ? "Compra de ejemplo" : "Example groceries")).firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 8))
        let subtotal = app.descendants(matching: .any).matching(identifier: "membership.sample.subtotal").firstMatch
        reveal(subtotal)
        let tacos = subtotal.label + (subtotal.value as? String ?? "")
        let soupChoice = app.buttons[spanish ? "Sopa de tortilla" : "Tortilla soup"]
        if spanish {
            let bar = app.navigationBars["Ejemplo de comparación de cenas"]
            XCTAssertTrue(bar.exists)
            let window = app.windows.firstMatch.frame
            let contentTop = bar.frame.maxY
            let content = CGRect(x: window.minX, y: contentTop, width: window.width, height: window.maxY - contentTop)
            reveal(soupChoice, towardTop: true, within: content)
        } else {
            reveal(soupChoice, towardTop: true)
        }
        soupChoice.tap()
        XCTAssertTrue(soupChoice.isSelected)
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

        tap(app.tabBars.buttons[spanish ? "Compras" : "Shop"])
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledger.reuseList"])
        tap(app.buttons[spanish ? "Revisar productos habituales" : "Review prior staples"])
        let grocery = app.descendants(matching: .any).matching(identifier: "quickGrocery.name").firstMatch
        tap(grocery)
        grocery.typeText("Arroz")
        tap(app.buttons["quickGrocery.keyboardAdd"])
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false, within content: CGRect? = nil,
                        file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for step in 0..<24 {
            let frame = element.exists ? element.frame : .zero
            if let content {
                if !frame.isEmpty, content.contains(frame), element.isHittable { return }
                let pullDown = frame.isEmpty ? (step < 16) == towardTop : frame.midY < content.midY
                let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                let offset = content.height * (pullDown ? 0.22 : -0.22)
                center.press(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 0, dy: offset)),
                             withVelocity: .slow, thenHoldForDuration: 0)
            } else {
                if !frame.isEmpty, window.contains(CGPoint(x: frame.midX, y: frame.midY)), element.isHittable { return }
                if (step < 16) == towardTop { app.swipeDown() } else { app.swipeUp() }
            }
        }
        XCTFail("Could not reach \(element)", file: file, line: line)
    }

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, file: file, line: line)
        element.tap()
    }
}
