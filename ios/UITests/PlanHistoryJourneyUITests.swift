import XCTest
import Vision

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

    @MainActor
    func testEnglishFreeBasketReturnsToTheSameTwoDinnerExample() {
        exerciseFreeBasket(spanish: false, accessibilitySize: false)
    }

    @MainActor
    func testSpanishLargeTypeFreeBasketReturnsToTheSameTwoDinnerExample() {
        exerciseFreeBasket(spanish: true, accessibilitySize: true)
    }

    func testEnglishPlanFirstDinnerCarriesThroughListCreationAndRestoresManualValues() throws {
        try exerciseFirstDinner(spanish: false)
    }

    func testSpanishPlanFirstDinnerCarriesThroughListCreationAndRestoresManualValues() throws {
        try exerciseFirstDinner(spanish: true)
    }

    private func exerciseFirstDinner(spanish: Bool) throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages",
                               spanish ? "(es-MX)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if spanish {
            app.launchArguments += ["-appearance", "dark", "-UIPreferredContentSizeCategoryName",
                                    "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launch()
        tap(app.tabBars.buttons[spanish ? "Cenas" : "Dinners"])
        let first = app.buttons["dinner.firstPlan"]
        let actionTitle = spanish ? "Planear una cena" : "Plan a dinner"
        let emptyTitle = spanish ? "No hay cena planeada" : "No dinner planned"
        XCTAssertTrue(app.staticTexts[emptyTitle].exists)
        XCTAssertEqual(first.label, actionTitle)
        reveal(first)
        try assertRendered(actionTitle, in: first, spanish: spanish)
        // At AX5 the Recipes section is below the fold and the native list
        // creates it only when scrolled into view. Check both actions in order.
        let saveRecipe = app.buttons["dinner.saveFirstRecipe"]
        reveal(saveRecipe)
        XCTAssertEqual(saveRecipe.label, spanish ? "Guardar una receta" : "Save a recipe")
        reveal(first, towardTop: true)
        let shopName = app.descendants(matching: .any).matching(identifier: "ledgerShopName")
            .matching(NSPredicate(format: "elementType IN %@", [XCUIElement.ElementType.textField.rawValue,
                                                               XCUIElement.ElementType.textView.rawValue])).firstMatch
        tap(first)
        XCTAssertTrue(shopName.waitForExistence(timeout: 5))
        tap(app.buttons[spanish ? "Cancelar" : "Cancel"])
        tap(first)
        tap(shopName)
        shopName.typeText("Mercado")
        let create = app.buttons["ledgerCreateShop"]
        // Also exercise creating directly from the keyboard on screens where
        // the button is already visible. At AX5 dismiss it to reach the button.
        if spanish || !create.isHittable { tap(app.buttons["ledger.shopName.done"]) }
        tap(create)
        let name = app.textFields["ledgerDinnerTitle"]
        let servings = app.textFields["ledgerDinnerServings"]
        let done = app.otherElements["dinnerFocusedKeyboardDoneBar"].buttons[spanish ? "Listo" : "Done"]
        let meal = spanish ? "Tacos de frijoles" : "Bean tacos"
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        // Sending keys without tapping either field catches an editor that
        // opens on servings, or a second presentation that drops the name.
        app.typeText(meal)
        XCTAssertEqual(name.value as? String, meal)
        app.typeText(XCUIKeyboardKey.return.rawValue)
        app.typeText("2")
        XCTAssertEqual(servings.value as? String, "2")
        tap(done)
        let date = app.datePickers["dinner.manual.date"]
        reveal(date)
        func selectedDate() -> String {
            if let value = date.value as? String, !value.isEmpty { return value }
            let button = date.buttons.firstMatch
            if let value = button.value as? String, !value.isEmpty { return value }
            return button.label
        }
        let chosenDay = selectedDate()
        XCTAssertTrue(chosenDay.contains(where: \.isNumber), chosenDay)
        let review = app.buttons["ledgerReviewDinner"]
        tap(review)
        let previewBar = app.navigationBars[spanish ? "Vista previa de cenas" : "Dinner preview"]
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5))
        let previewMeal = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewMeal-'"))
        reveal(previewMeal.firstMatch)
        XCTAssertEqual(previewMeal.count, 1)
        XCTAssertTrue(previewMeal.firstMatch.label.contains(meal))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewNeed-'")).firstMatch.exists)
        let emptyGroceries = app.staticTexts["dinner.preview.noGroceries"]
        reveal(emptyGroceries)
        XCTAssertEqual(emptyGroceries.label, spanish ? "No hay productos que añadir." : "No groceries to add.")
        tap(app.buttons["dinner.preview.cancel"])
        reveal(name, towardTop: true)
        XCTAssertFalse(done.exists)
        XCTAssertEqual(name.value as? String, meal)
        reveal(servings)
        XCTAssertEqual(servings.value as? String, "2")
        reveal(date)
        XCTAssertEqual(selectedDate(), chosenDay)
        tap(review)
        tap(app.buttons["dinnerApply"])
        let receipt = app.descendants(matching: .any).matching(identifier: "dinner.manual.saved").firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 10))
        let outcome = app.staticTexts["dinner.manual.groceryResult"]
        reveal(outcome)
        XCTAssertEqual(outcome.label, spanish ? "No se añadieron artículos a Mercado." : "No groceries added to Mercado.")
        let savedDate = app.staticTexts["dinner.manual.savedDate"]
        reveal(savedDate)
        XCTAssertFalse(savedDate.label.isEmpty)
        tap(app.buttons["dinner.manual.done"])
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertFalse(create.exists)
        let planned = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinner.tonight.meal.'")).firstMatch
        reveal(planned, towardTop: true)
        XCTAssertEqual(planned.label, meal + (spanish ? ", Porciones: 2" : ", Servings: 2"))
        XCTAssertFalse(app.staticTexts[emptyTitle].exists)
        try assertRendered(meal, in: planned, spanish: spanish)
        tap(app.buttons["dinner.earlier"])
        let finder = app.searchFields.firstMatch
        tap(finder)
        finder.typeText("Tacos\n")
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-'"))
        reveal(found.firstMatch)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.firstMatch.label.contains(meal))
    }

    // A button with an invisible title still exposes its full accessibility label.
    private func assertRendered(_ title: String, in element: XCUIElement, spanish: Bool,
                                file: StaticString = #filePath, line: UInt = #line) throws {
        // Keep the edges of the serif letters inside the recognition region.
        // An element-only crop can cut the top of the capital T at AX5.
        let screenshot = app.screenshot()
        let frame = app.frame
        let bounds = element.frame.insetBy(dx: -8, dy: -8).intersection(frame)
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let crop = bounds.offsetBy(dx: -frame.minX, dy: -frame.minY).applying(
            CGAffineTransform(scaleX: CGFloat(image.width) / frame.width, y: CGFloat(image.height) / frame.height))
        let rendered = try XCTUnwrap(image.cropping(to: crop.integral))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = title
        attachment.lifetime = .keepAlways
        add(attachment)
        // Vision's accurate model can misread a fully visible serif capital T at AX5.
        // Retry with the fast model on the same pixels, keeping the complete wording as the requirement.
        var readings: [String] = []
        for mode in [VNRequestTextRecognitionLevel.accurate, .fast] {
            let text = VNRecognizeTextRequest()
            text.recognitionLevel = mode
            text.recognitionLanguages = [spanish ? "es-ES" : "en-US"]
            try VNImageRequestHandler(cgImage: rendered).perform([text])
            let visible = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if visible.localizedCaseInsensitiveContains(title) { return }
            readings.append(visible)
        }
        XCTFail("Visible text: " + readings.joined(separator: " / "), file: file, line: line)
    }

    @MainActor
    private func exerciseFreeBasket(spanish: Bool, accessibilitySize: Bool) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--reset-test-workspace",
                               "-AppleLanguages", spanish ? "(es-MX)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if accessibilitySize {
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
        app.finishKeyboardEntry(name, expected: "Mercado Sol", doneID: "ledger.shopName.done")
        tap(app.buttons["ledgerCreateShop"])
        tap(app.buttons["dinner.threeNightBasket"])
        tap(app.buttons["membership.sample"])

        let example = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", spanish ? "Compra de ejemplo" : "Example groceries")).firstMatch
        XCTAssertTrue(example.waitForExistence(timeout: 8))
        let subtotal = app.descendants(matching: .any).matching(identifier: "membership.sample.subtotal").firstMatch
        revealAmount(subtotal)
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
        revealAmount(subtotal)
        let soup = subtotal.label + (subtotal.value as? String ?? "")
        XCTAssertNotEqual(soup, tacos)
        let missing = app.descendants(matching: .any).matching(identifier: "membership.sample.unpriced").firstMatch
        revealAmount(missing)
        XCTAssertEqual(missing.value as? String, spanish ? "Falta el precio" : "Price missing")

        tap(app.buttons["membership.sample.membership"])
        let returnToExample = app.buttons["membership.free"]
        reveal(returnToExample)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(returnToExample.frame))
        XCTAssertEqual(returnToExample.label, spanish ? "Volver al ejemplo" : "Back to the example")
        returnToExample.tap()
        XCTAssertTrue(returnToExample.waitForNonExistence(timeout: 5))
        revealAmount(subtotal, towardTop: true)
        XCTAssertEqual(subtotal.label + (subtotal.value as? String ?? ""), soup)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = spanish ? "Two-dinner sample after returning · es-MX · AX5" : "Two-dinner sample after returning · English"
        image.lifetime = .keepAlways
        add(image)

        let sampleBar = app.navigationBars[spanish ? "Ejemplo de comparación de cenas" : "Dinner comparison example"]
        // The dinner decision owns the basket. Its example is a separate sheet on iOS 17
        // and a navigation push on later runtimes.
        if #available(iOS 18, *) {
            tap(sampleBar.buttons["BackButton"])
        } else {
            tap(sampleBar.buttons[spanish ? "Cerrar" : "Close"])
        }
        XCTAssertTrue(sampleBar.waitForNonExistence(timeout: 5))
        let closeBasket = app.navigationBars.buttons["dinnerDecisionCancel"]
        tap(closeBasket)
        XCTAssertTrue(closeBasket.waitForNonExistence(timeout: 5))
        let shopTab = app.tabBars.buttons[spanish ? "Compras" : "Shop"]
        XCTAssertTrue(shopTab.wait(for: \.isHittable, toEqual: true, timeout: 5))
        shopTab.tap()
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledger.reuseList"])
        tap(app.buttons[spanish ? "Revisar productos habituales" : "Review prior staples"])
        let grocery = app.descendants(matching: .any).matching(identifier: "quickGrocery.name").firstMatch
        XCTAssertTrue(grocery.wait(for: \.isHittable, toEqual: true, timeout: 8))
        grocery.tap()
        grocery.typeText("Arroz")
        let add = app.buttons[accessibilitySize ? "quickGrocery.keyboardAdd" : "quickGrocery.add"]
        tap(add)
        let receiptUndo = app.buttons["quickGrocery.undo"]
        XCTAssertTrue(receiptUndo.waitForExistence(timeout: 8))
        XCTAssertTrue(receiptUndo.label.contains("Arroz"))
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
    }

    // The grouped amount is read-only and has no activation point. Verify the
    // visible accessibility frame and announced value without requesting a tap.
    private func revealAmount(_ element: XCUIElement, towardTop: Bool = false,
                              file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        let bar = app.navigationBars.firstMatch
        let top = bar.exists ? max(window.minY, bar.frame.maxY) : window.minY
        let content = CGRect(x: window.minX, y: top, width: window.width, height: window.maxY - top)
        reveal(element, towardTop: towardTop, within: content, readOnlyAmount: true, file: file, line: line)
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false, within content: CGRect? = nil,
                        readOnlyAmount: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.firstMatch.frame
        for step in 0..<24 {
            let frame = element.exists ? element.frame : .zero
            // At accessibility sizes the offscreen total can be several pages
            // away. Use a full swipe until the lazy list creates its row.
            if readOnlyAmount && frame.isEmpty {
                if (step < 16) == towardTop { app.swipeDown() } else { app.swipeUp() }
                continue
            }
            if let content {
                if !frame.isEmpty, content.contains(frame) {
                    if readOnlyAmount {
                        if let value = element.value as? String, !value.isEmpty { return }
                    } else if element.isHittable {
                        return
                    }
                }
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
