#if DEBUG && targetEnvironment(simulator)
import XCTest

/// The ordinary private application: create a dinner, cancel cooking, then
/// explicitly record untracked use and reopen its saved unresolved status.
@MainActor final class CookCompletionUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let hierarchy = XCTAttachment(string: app.debugDescription); hierarchy.lifetime = .keepAlways; add(hierarchy)
            let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.lifetime = .keepAlways; add(screenshot)
        }
        app.terminate()
    }
    func testDinnerCookingCancelExplicitUntrackedConfirmationAndReopen() throws {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launch()
        tap(app.pantryTab); tap(app.buttons["pantry.setup.apply"])
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        // iOS 17 exposes multiline SwiftUI fields as native text views.
        let textInputs = app.descendants(matching: .any).matching(NSPredicate(format: "elementType IN %@",
            [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue]))
        fill(textInputs["ledgerShopName"], "Cooking review")
        let create = app.buttons["ledgerCreateShop"]
        tap(create)
        XCTAssertTrue(create.waitForNonExistence(timeout: 10))
        // The compact list can keep the setup row's offset when the agenda appears.
        // The manual action is in Tonight, above that row.
        tapVisibleFormControl(app.buttons["dinnerManual"], in: "Dinners", towardTopWhenAbsent: true)
        let dinnerName = app.textFields["ledgerDinnerTitle"]
        // Use screen coordinates after the sheet settles. Older XCTest versions resolve
        // a form text field's activation point independently from its visible caption.
        XCTAssertTrue(dinnerName.waitForExistence(timeout: 4) && dinnerName.isHittable)
        let initialFrame = dinnerName.frame
        captureScreen("Manual dinner before tapping the name caption")
        XCTAssertEqual(dinnerName.frame, initialFrame, "The editor must settle before tapping its caption")
        let nameRow = app.cells.containing(.textField, identifier: "ledgerDinnerTitle").firstMatch.frame
        let caption = app.staticTexts["Dinner name"]
        let captionFrame = caption.exists ? caption.frame : .zero
        let captionPoint = captionFrame.isEmpty
            ? CGPoint(x: nameRow.minX + 42, y: nameRow.minY + 17)
            : CGPoint(x: captionFrame.midX, y: captionFrame.midY)
        XCTAssertTrue(nameRow.contains(captionPoint))
        print("Dinner name row \(nameRow), field \(initialFrame), caption \(captionFrame), tap \(captionPoint)")
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: captionPoint.x, dy: captionPoint.y)).tap()
        let focusedDone = app.descendants(matching: .any)["dinnerFocusedKeyboardDoneBar"].buttons["Done"]
        XCTAssertTrue(focusedDone.waitForExistence(timeout: 4))
        focusedDone.tap()
        fill(dinnerName, "Actual rice dinner", at: CGVector(dx: 0.75, dy: 0.72))
        XCTAssertEqual(dinnerName.value as? String, "Actual rice dinner")
        fill(app.textFields["ledgerDinnerServings"], "2", at: CGVector(dx: 0.75, dy: 0.72))
        let ingredient = textInputs.matching(NSPredicate(format: "identifier BEGINSWITH 'ingredient.' AND identifier ENDSWITH '.name'")).firstMatch
        tapVisibleFormControl(ingredient, in: "Manual dinner")
        ingredient.typeText("Rice")
        XCTAssertTrue(focusedDone.waitForExistence(timeout: 4))
        focusedDone.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "dinnerFocusedKeyboardDoneBar"))
        // Review follows the ingredients, below the field we just edited.
        tapVisibleFormControl(app.buttons["ledgerReviewDinner"], in: "Manual dinner", towardTopWhenAbsent: false,
                              captureName: "Manual dinner Review above tab bar")
        XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 4), app.debugDescription)
        captureScreen("Dinner preview opened from the visible Review button")
        if #unavailable(iOS 18) {
            let cancelPreview = app.navigationBars["Dinner preview"].buttons["dinner.preview.cancel"]
            XCTAssertTrue(cancelPreview.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
            cancelPreview.tap()
            XCTAssertTrue(dinnerName.waitForExistence(timeout: 8), app.debugDescription)
            XCTAssertEqual(dinnerName.value as? String, "Actual rice dinner")
            XCTAssertEqual(app.textFields["ledgerDinnerServings"].value as? String, "2")
            tapVisibleFormControl(app.buttons["ledgerReviewDinner"], in: "Manual dinner")
            XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 4), app.debugDescription)
        }
        tap(app.buttons["dinnerApply"])
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.buttons["dinnerApply"])
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 15), .completed, app.debugDescription)
        // The iOS 17 sheet returns to Dinners as soon as the save finishes.
        let dinnersBar = app.navigationBars["Dinners"]
        if #available(iOS 18, *) {
            let dinnerSaved = app.descendants(matching: .any).matching(identifier: "dinner.manual.saved").firstMatch
            XCTAssertTrue(dinnerSaved.waitForExistence(timeout: 8) && dinnerSaved.isHittable, app.debugDescription)
            XCTAssertTrue(app.staticTexts["Actual rice dinner"].exists)
            XCTAssertFalse(dinnerName.exists)
            tap(app.buttons["dinner.manual.done"])
            XCTAssertTrue(dinnerSaved.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertTrue(dinnersBar.waitForExistence(timeout: 4), app.debugDescription)
        tap(app.buttons["dinner.sections"])
        tap(app.buttons["Earlier plans"])
        tapVisibleFormControl(app.buttons["All chosen dinners, including earlier dates"], in: "Dinners")
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS 'Actual rice dinner'")).firstMatch)
        tap(app.buttons["cooking.openDinner"])
        XCTAssertTrue(app.staticTexts["This recipe has no written instructions."].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Rice"].exists)
        let finish = app.buttons["cooking.finish"]
        XCTAssertTrue(finish.isHittable, "A dinner without written steps should offer the finish review beside its instructions.")
        tap(finish)
        XCTAssertTrue(app.textFields["cook.servings"].waitForExistence(timeout: 12), app.debugDescription)
        tap(app.buttons["Cancel"])
        tap(app.buttons["cooking.finish"])
        XCTAssertFalse(app.staticTexts["cook.saved"].exists, "Cancel must not record cooking")
        let editable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: app.textFields["cook.servings"])
        XCTAssertEqual(XCTWaiter.wait(for: [editable], timeout: 10), .completed, app.debugDescription)
        let ingredientPicker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cook.ingredient.'")).element
        let currentUse = ingredientPicker.staticTexts["Choose what happened"]
        tapVisibleFormControl(currentUse, in: "Record cooking")
        let used = app.buttons["Used"]
        XCTAssertTrue(used.waitForExistence(timeout: 4) && used.isHittable, app.debugDescription)
        used.tap()
        let partPicker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cook.part.'")).element
        tapVisibleFormControl(partPicker.staticTexts["Choose a record type"], in: "Record cooking")
        tap(app.buttons["Food not tracked in this pantry"])
        let relationPicker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cook.relation.'")).element
        tapVisibleFormControl(relationPicker.staticTexts["Review the food used"], in: "Record cooking")
        tap(app.buttons["The planned ingredient"])
        tapVisibleFormControl(app.buttons["cook.leftoverChoice"].staticTexts["Choose what remains"], in: "Record cooking")
        tap(app.buttons["No leftovers"])
        tapVisibleFormControl(app.buttons["cook.review"], in: "Record cooking")
        XCTAssertTrue(app.navigationBars["Confirm cooking"].waitForExistence(timeout: 10), app.debugDescription)
        tapVisibleFormControl(app.buttons["cook.confirm"], in: "Confirm cooking")
        let saved = app.staticTexts["cook.saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12), app.debugDescription)
        let receiptBar = app.navigationBars["Record cooking"]
        XCTAssertTrue(receiptBar.waitForExistence(timeout: 4))
        XCTAssertGreaterThanOrEqual(saved.frame.minY, receiptBar.frame.maxY,
                                    "The first saved status must appear below the navigation title.")
        captureScreen("First saved cooking receipt")
        XCTAssertTrue(app.staticTexts["cook.inventoryStatus"].label.contains("Inventory needs review"), app.debugDescription)
        tap(app.buttons["cook.mealFeedback"])
        let reaction = app.switches["mealFeedback.makeAgain"]
        XCTAssertTrue(reaction.waitForExistence(timeout: 10), app.debugDescription)
        reaction.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(reaction.value as? String, "1")
        tap(app.buttons["mealFeedback.save"])
        revealSavedReceiptRow(saved)
        tap(app.buttons["cook.mealFeedback"])
        XCTAssertTrue(app.buttons["mealFeedback.remove"].waitForExistence(timeout: 10), app.debugDescription)
        tap(app.buttons["mealFeedback.remove"])
        revealSavedReceiptRow(saved)
        tap(app.buttons["Close"]); tap(app.buttons["cooking.finish"])
        XCTAssertTrue(app.staticTexts["cook.saved"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["cook.confirm"].exists, "Saved cooking cannot be recorded twice")
        tap(app.buttons["cook.resolution.open"])
        tap(app.buttons["cook.resolution.action"])
        tap(app.buttons["The food came from outside this pantry"])
        tap(app.buttons["cook.resolution.review"])
        tap(app.buttons["cook.resolution.confirm"])
        XCTAssertTrue(app.staticTexts["cook.resolution.complete"].waitForExistence(timeout: 12), app.debugDescription)
        // The covered cooking screen also has Cancel. Dismiss the visible
        // resolution sheet so its onDismiss reload can publish the saved status.
        tap(app.navigationBars["Review unresolved ingredient use"].buttons["Cancel"])
        let savedStatus = app.staticTexts["cook.inventoryStatus"]
        revealSavedReceiptRow(savedStatus)
        let resolved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Inventory changes recorded."), object: savedStatus)
        XCTAssertEqual(XCTWaiter.wait(for: [resolved], timeout: 10), .completed, app.debugDescription)
        XCTAssertFalse(app.buttons["cook.resolution.open"].exists, "The original unresolved history must not appear as unfinished after resolution")
    }
    private func revealSavedReceiptRow(_ row: XCUIElement) {
        // The receipt preserves the shopper's position after a sheet closes.
        // Its heading and status may be above the Form's materialized rows.
        XCTAssertTrue(app.navigationBars["Record cooking"].waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<8 {
            if row.exists && row.isHittable { return }
            app.collectionViews.firstMatch.swipeDown()
        }
        XCTAssertTrue(row.exists && row.isHittable, app.debugDescription)
    }
    private func captureScreen(_ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    private func tapVisibleFormControl(_ control: XCUIElement, in screen: String,
                                       towardTopWhenAbsent: Bool = false, captureName: String? = nil) {
        // A compact Form can expose a control while its activation point is still behind a bar.
        let bar = app.navigationBars[screen]
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        let tabs = app.tabBars.firstMatch
        for _ in 0..<8 {
            let top = bar.frame.maxY
            let bottom = tabs.exists && tabs.isHittable ? tabs.frame.minY : app.frame.maxY - 12
            let frame = control.exists ? control.frame : .zero
            print("\(screen) control frame: \(frame), visible form: \(top)...\(bottom)")
            if !frame.isEmpty, frame.minY >= top, frame.maxY <= bottom {
                // Older XCTest can report an empty visible frame for the native
                // collection, even with this enabled row wholly on screen.
                if #available(iOS 18, *) { XCTAssertTrue(control.isHittable, app.debugDescription) }
                XCTAssertTrue(control.isEnabled, app.debugDescription)
                if let captureName { captureScreen(captureName) }
                app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
                return
            }
            // A full swipe can send the same row from below the tabs to above the title.
            // Drag within the visible form and pause before lifting to avoid momentum.
            let middle = (top + bottom) / 2
            let step = (bottom - top) / 3
            let towardTop = frame.isEmpty ? towardTopWhenAbsent : frame.midY < middle
            let distance = towardTop ? step : -step
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.midX, dy: middle))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTFail("Could not reveal the control between the navigation and tab bars on \(screen). " + app.debugDescription)
    }
    private func tap(_ element: XCUIElement, at offset: CGVector? = nil) {
        _ = element.waitForExistence(timeout: 4)
        for _ in 0..<16 {
            if element.exists && element.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable, app.debugDescription)
        if let offset { element.coordinate(withNormalizedOffset: offset).tap() }
        else { element.tap() }
    }
    private func fill(_ element: XCUIElement, _ value: String, at offset: CGVector? = nil) {
        tap(element, at: offset)
        element.typeText(value)
        if app.keyboards.buttons["Done"].exists { app.keyboards.buttons["Done"].tap() }
        else if app.buttons["Done"].exists && app.buttons["Done"].isHittable { app.buttons["Done"].tap() }
        else { app.swipeUp() }
    }
}
#endif
