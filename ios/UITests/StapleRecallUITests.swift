#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

@MainActor final class StapleRecallUITests: XCTestCase {
    private var enteredFields = 0
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")

    func testShopperClosesExactCoffeeAfterFilteringAndReopensOnlyThePriorMarketCheck() {
        continueAfterFailure = false
        launch(fresh: true)
        let start = ProcessInfo.processInfo.systemUptime
        let reuse = app.buttons["ledger.reuseList"]
        show(reuse)
        reuse.tap()
        app.buttons["Review prior staples"].tap()
        let coffee = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Coffee", "School lunches")).firstMatch
        XCTAssertTrue(coffee.waitForExistence(timeout: 8))
        XCTAssertTrue(coffee.label.contains("North market") && coffee.label.contains("Previously checked"), coffee.label)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "West store")).firstMatch.exists)
        let soap = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Soap")).firstMatch
        XCTAssertTrue(soap.exists)
        let filter = app.textFields["Filter by purpose"]
        enter("School", in: filter)
        XCTAssertFalse(soap.exists)
        coffee.tap()
        let buyer = app.textFields["Handled by"]
        let mark = app.buttons["Mark this list item handled"]
        let pick = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Item bought on this list")).firstMatch
        show(pick); pick.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Item 2", "School lunches")).firstMatch.tap()
        show(mark); XCTAssertFalse(mark.isEnabled)
        enter("Ana", in: buyer)
        if app.keyboards.buttons["Done"].isHittable { app.keyboards.buttons["Done"].tap() }
        show(mark); mark.tap()
        XCTAssertTrue(app.navigationBars["Review prior staples"].waitForExistence(timeout: 8))
        XCTAssertFalse(coffee.exists)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let measurement = XCTAttachment(string: "Recall review through save: \(elapsed) seconds; text fields entered: \(enteredFields)")
        measurement.name = "P05 assisted re-entry on simulator"
        measurement.lifetime = .keepAlways
        add(measurement)

        app.terminate(); launch(fresh: false)
        let active = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-"))
        XCTAssertEqual(active.count, 1)
        active.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Office"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        let shopPicker = app.buttons["ledgerShopPicker"]
        XCTAssertEqual(shopPicker.label, "This trip")
        app.buttons["ledgerListOptions"].tap()
        app.buttons["List history"].tap()
        let handled = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Handled by Ana")).firstMatch
        XCTAssertTrue(handled.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        shopPicker.tap()
        XCTAssertTrue(app.staticTexts["Current list: This trip"].waitForExistence(timeout: 5))
        app.buttons["Previous market"].tap()
        let previousMarket = app.buttons.matching(identifier: "ledgerShopPicker")
            .matching(NSPredicate(format: "label == %@", "Previous market")).firstMatch
        XCTAssertTrue(previousMarket.waitForExistence(timeout: 8))
        let checked = app.buttons["Reopen Coffee"]
        let footerHistory = app.buttons["ledgerHistory"]
        show(footerHistory)
        footerHistory.tap()
        show(checked)
        XCTAssertFalse(handled.exists)
        checked.tap()
        XCTAssertTrue(checked.waitForNonExistence(timeout: 6))
        app.buttons["Done"].tap()
        // Closing history returns to its footer. The reopened grocery is in the active list above it.
        let reopened = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "ledgerInspect-", "Inspect Coffee")).firstMatch
        app.revealRestoredGrocery(reopened)
        XCTAssertEqual(shopPicker.label, "Previous market")
        reopened.tap()
        XCTAssertTrue(app.navigationBars["Item details"].waitForExistence(timeout: 6))
    }

    func testNoMatchingStaplesCanClearPurposeAndStoreWithoutChangingTheList() {
        continueAfterFailure = false
        launch(fresh: true)
        let reuse = app.buttons["ledger.reuseList"]
        show(reuse)
        reuse.tap()
        app.buttons["Review prior staples"].tap()
        let filter = app.textFields["Filter by purpose"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        enter("Nothing matches", in: filter)
        let reset = app.buttons["staples.clearFilters"]
        show(reset)
        reset.tap()
        XCTAssertFalse(reset.exists)
        let coffee = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Coffee")).firstMatch
        let otherStore = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "West store")).firstMatch
        XCTAssertTrue(coffee.waitForExistence(timeout: 8))
        XCTAssertTrue(otherStore.exists)
    }

    func testInStoreCheckPriceCoverageAndOneHandedUndo() {
        continueAfterFailure = false
        launch(fresh: true)
        let inStore = app.buttons["ledgerInStore"]
        show(inStore)
        inStore.tap()
        let checks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-"))
        XCTAssertTrue(checks.firstMatch.waitForExistence(timeout: 8))
        let firstCheckID = checks.firstMatch.identifier
        let firstLineID = firstCheckID.dropFirst("inStoreCheck-".count)
        checks.firstMatch.tap()
        let subtotal = app.staticTexts["inStoreSubtotal"]
        func waitForSubtotal(_ expected: String) {
            let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", expected), object: subtotal)
            XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 8), .completed)
        }
        waitForSubtotal("Picked subtotal unknown")
        captureSearchEvidence("Shop - First pick without a price")
        app.buttons["inStoreLastPrice"].tap()
        let amount = app.textFields["inStoreAmount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts.matching(identifier: "Saved on this iPhone").firstMatch.isHittable)
        enter("4.25", in: amount)
        if app.buttons["inStoreAmountDone"].isHittable { app.buttons["inStoreAmountDone"].tap() }
        let save = app.buttons["Save price"]
        show(save)
        captureSearchEvidence("Shop - Review the picked price")
        save.tap()
        waitForSubtotal("$4.25 · 1 price included")
        let secondCheck = app.buttons[checks.firstMatch.identifier]
        let originalRowY = secondCheck.frame.midY
        secondCheck.tap()
        waitForSubtotal("$4.25 · 1 of 2 prices included")
        captureSearchEvidence("Shop - One of two prices known")
        app.buttons["inStoreUndo"].tap()
        waitForSubtotal("$4.25 · 1 price included")
        XCTAssertTrue(secondCheck.isHittable)
        XCTAssertEqual(secondCheck.frame.midY, originalRowY, accuracy: secondCheck.frame.height / 2,
                       "Undo should keep a grocery that was already in view near the shopper's thumb.")
        app.buttons["Done"].tap()
        app.terminate()
        launch(fresh: false)
        show(inStore)
        inStore.tap()
        waitForSubtotal("$4.25 · 1 price included")
        checks.firstMatch.tap()
        waitForSubtotal("$4.25 · 1 of 2 prices included")
        let firstPrice = app.buttons["inStorePrice-" + firstLineID]
        XCTAssertTrue((firstPrice.value as? String)?.contains("Saved price · $4.25") == true)
        firstPrice.tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()
        let firstUncheck = app.buttons["inStoreUncheck-" + firstLineID]
        XCTAssertTrue(firstUncheck.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(firstUncheck.frame.width, 44)
        XCTAssertGreaterThanOrEqual(firstUncheck.frame.height, 44)
        firstUncheck.tap()
        waitForSubtotal("Picked subtotal unknown")
        XCTAssertTrue(app.buttons[firstCheckID].exists)
        app.buttons["inStoreUndo"].tap()
        waitForSubtotal("$0.00 · No items picked")
    }

    func testMeasuredApplesAndLeavingBreadForNextTime() {
        continueAfterFailure = false
        launch(fresh: true, shelfBudget: true)
        let store = app.buttons["ledgerInStore"]
        show(store)
        store.tap()

        func aisleCheckbox(_ grocery: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                             "inStoreCheck-", "Check " + grocery)).element
        }
        let checkApples = aisleCheckbox("Apples")
        XCTAssertTrue(checkApples.waitForExistence(timeout: 8))
        checkApples.tap()
        app.buttons["inStoreLastPrice"].tap()
        let basis = app.buttons["inStorePriceBasis"]
        XCTAssertTrue(basis.waitForExistence(timeout: 8))
        basis.tap()
        app.buttons["By weight"].tap()
        enter("2.75", in: app.textFields["inStoreAmount"])
        app.buttons["inStoreAmountDone"].tap()
        enter("1.5", in: app.textFields["inStoreMeasuredAmount"])
        app.buttons["inStoreAmountDone"].tap()
        show(app.buttons["Save price"])
        app.buttons["Save price"].tap()
        waitForBudgetSubtotal("$4.13 · 1 price included")
        XCTAssertEqual(app.buttons["inStoreLastPrice"].label, "Edit price for Apples")

        aisleCheckbox("Coffee").tap()
        waitForBudgetSubtotal("$4.13 · 1 of 2 prices included")
        let bread = aisleCheckbox("Bread")
        let breadID = String(bread.identifier.dropFirst("inStoreCheck-".count))
        bread.tap()
        waitForBudgetSubtotal("$4.13 · 1 of 3 prices included")
        app.buttons["inStoreLastPrice"].tap()
        enter("4.50", in: app.textFields["inStoreAmount"])
        app.buttons["inStoreAmountDone"].tap()
        show(app.buttons["Save price"])
        app.buttons["Save price"].tap()
        waitForBudgetSubtotal("$8.63 · 2 of 3 prices included")

        let inspect = app.cells.containing(.button, identifier: "inStorePrice-" + breadID).buttons["Details for Bread"]
        show(inspect)
        inspect.tap()
        let budget = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreBudget-")).firstMatch
        show(budget)
        budget.tap()
        let flexible = app.switches["Flexible pick"]
        XCTAssertTrue(flexible.waitForExistence(timeout: 8))
        enableAisleSwitch(flexible)
        let preview = app.buttons["Preview putting it back"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        show(preview)
        preview.tap()
        XCTAssertTrue(app.staticTexts["Known item subtotal · $8.63 → $4.13"].exists)
        let leave = app.buttons["inStoreLeaveForNextTime"]
        show(leave)
        leave.tap()
        XCTAssertTrue(app.navigationBars["Item details"].waitForExistence(timeout: 8))
        app.navigationBars["Item details"].buttons["Done"].tap()
        waitForBudgetSubtotal("$4.13 · 1 of 2 prices included")
    }

    func testSkipStorePreviewRequiresExplicitStopsAndReturnsWithoutStartingOne() {
        continueAfterFailure = false
        launch(fresh: true, shelfBudget: true)
        tapTrip(app.buttons["ledgerInStore"])
        tapTrip(app.buttons["tripNextStore"])
        tapTrip(app.buttons["trip.skipPreview"])
        let choice = app.buttons["trip.skipChoice"]
        XCTAssertFalse(choice.exists)
        let store = app.textFields["Another planned store"]
        enter("New market", in: store)
        if app.buttons["tripSkipKeyboardDone"].isHittable { app.buttons["tripSkipKeyboardDone"].tap() }
        tapTrip(app.buttons["Include this store"])
        tapTrip(choice)
        tapTrip(app.buttons["New market"])
        XCTAssertTrue(app.staticTexts["No groceries would lose a planned store."].waitForExistence(timeout: 8))
        let unassigned = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Unassigned groceries")).firstMatch
        show(unassigned)
        XCTAssertTrue(unassigned.isHittable)
        let previewBar = app.navigationBars["Preview skipping a store"]
        let storeSwitch = app.switches["New market"].switches.firstMatch
        // A sliver of the row can be hittable while the switch is behind the navigation bar.
        for _ in 0..<4 {
            if storeSwitch.exists && storeSwitch.isHittable && storeSwitch.frame.minY >= previewBar.frame.maxY { break }
            app.swipeDown()
        }
        XCTAssertTrue(storeSwitch.isHittable)
        XCTAssertGreaterThanOrEqual(storeSwitch.frame.minY, previewBar.frame.maxY)
        XCTAssertEqual(storeSwitch.value as? String, "1")
        storeSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 6))
        XCTAssertEqual(storeSwitch.value as? String, "0")
        tapTrip(previewBar.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Next store"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Start this stop"].isEnabled)
        tapTrip(app.navigationBars["Next store"].buttons["Done"])
        XCTAssertTrue(app.navigationBars["Shop in store"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "inStoreCheck-", "Apples")).firstMatch.exists)
    }

    func testPartialPickUnavailableHandoffAndSecondStoreUndoAfterRestart() throws {
        continueAfterFailure = false
        launch(fresh: true, shelfBudget: true)
        tapTrip(app.buttons["ledgerInStore"])
        let apple = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "tripDetails-", "Apples")).firstMatch
        XCTAssertTrue(apple.waitForExistence(timeout: 8))
        let id = String(apple.identifier.dropFirst("tripDetails-".count))
        tapTrip(apple)
        tapTrip(app.buttons["tripPickPart"])
        let amount = app.textFields["tripPartialAmount"]
        let doneID = "tripPartKeyboardDone"
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5))
        XCTAssertTrue(amount.isHittable)
        amount.typeText("1")
        XCTAssertEqual(amount.value as? String, "1")
        app.buttons[doneID].tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        XCTAssertEqual(amount.value as? String, "1")
        tapTrip(app.buttons["tripSavePart"])
        tapTrip(apple)
        tapTrip(app.buttons["tripUnavailable"])
        XCTAssertTrue(app.staticTexts["Couldn’t find it at this stop"].waitForExistence(timeout: 10))
        tapTrip(app.buttons["tripAddFind"])
        let field = app.textFields["tripFindName"]
        field.tap(); field.typeText("Lime")
        if app.buttons["tripFindKeyboardDone"].isHittable { app.buttons["tripFindKeyboardDone"].tap() }
        tapTrip(app.buttons["Add to picked items"])
        tapTrip(app.buttons["inStoreTripOptions"])
        XCTAssertTrue(app.staticTexts["Live Activities are unavailable. You can still shop here."]
            .waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["shoppingCount.start"].exists)
        tapTrip(app.buttons["tripShare.previewCopy"])
        let apples = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Apples")).firstMatch
        enableAisleSwitch(apples)
        tapTrip(app.buttons["Preview message"])
        let preview = app.staticTexts["tripShareBody"]
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        XCTAssertTrue(preview.label.contains("Apples") && preview.label.contains("3"))
        XCTAssertFalse(preview.label.contains("Coffee") || preview.label.contains("Lime"))
        app.terminate()
        launch(fresh: false, shelfBudget: true)
        tapTrip(app.buttons["ledgerInStore"])
        tapTrip(app.buttons["tripNextStore"])
        let store = app.textFields["Store name"]
        store.tap(); store.typeText("East market")
        if app.buttons["tripStoreKeyboardDone"].isHittable { app.buttons["tripStoreKeyboardDone"].tap() }
        tapTrip(app.buttons["Start this stop"])
        XCTAssertTrue(app.navigationBars["Next store"].waitForNonExistence(timeout: 8))
        let check = app.buttons["inStoreCheck-" + id]
        let navigation = app.navigationBars["Shop in store"]
        let subtotal = app.staticTexts["inStoreSubtotal"]
        let list = app.collectionViews["inStoreAisle"]
        let stop = list.staticTexts["East market"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 8))
        func revealCurrentStop() {
            // The aisle restores its scroll position. Read the named stop at the
            // top independently of where the next grocery happened to land.
            for _ in 0..<6 {
                if stop.exists, stop.isHittable, stop.frame.minY >= navigation.frame.maxY { break }
                list.swipeDown()
            }
            XCTAssertTrue(stop.isHittable && stop.frame.minY >= navigation.frame.maxY, "Expected East market above this aisle.")
        }
        func revealRemainingApples() {
            for _ in 0..<6 {
                if check.exists, check.isHittable, check.frame.minY >= navigation.frame.maxY,
                   check.frame.maxY <= subtotal.frame.minY { break }
                if check.exists && check.frame.minY < navigation.frame.maxY { list.swipeDown(velocity: .slow) }
                else { list.swipeUp(velocity: .slow) }
            }
            XCTAssertTrue(check.isHittable)
        }
        revealCurrentStop()
        revealRemainingApples()
        func footerUndo(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "inStoreUndo", title)).firstMatch
        }
        let limeUndo = footerUndo("Undo for Lime")
        XCTAssertTrue(limeUndo.waitForExistence(timeout: 6))
        let partial = "1 item of 4 items picked · 3 items still needed"
        XCTAssertTrue((check.value as? String)?.contains(partial) == true, check.debugDescription)

        var previous = CGRect.null
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard check.exists, check.isHittable else { return false }
            let frame = check.frame
            defer { previous = frame }
            // XCTest can transform a 44-point AX height into 43.99999999999994 screen points.
            let minimumTarget: CGFloat = 44 - 0.000001
            return frame == previous && frame.width >= minimumTarget && frame.height >= minimumTarget &&
                frame.minY >= navigation.frame.maxY && frame.maxY <= subtotal.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed,
                       "The whole checkbox must be visible and stationary. Last frame: \(previous)")
        let target = XCTAttachment(screenshot: app.screenshot())
        target.name = "East market · Apples checkbox " + NSCoder.string(for: previous)
        target.lifetime = .keepAlways
        add(target)
        check.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapTrip(app.buttons["trip.pickRemaining"])
        let appleUndo = footerUndo("Undo pick of Apples")
        XCTAssertTrue(appleUndo.waitForExistence(timeout: 8))
        XCTAssertTrue(check.waitForNonExistence(timeout: 8))
        appleUndo.tap()

        func assertRestoredPick() {
            revealRemainingApples()
            XCTAssertTrue((check.value as? String)?.contains(partial) == true, check.debugDescription)
            XCTAssertTrue(limeUndo.waitForExistence(timeout: 8), "The separate Lime find must still be the latest pick.")
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                "inStoreUndo", "Apples")).firstMatch.exists)
        }
        assertRestoredPick()
        app.terminate()
        launch(fresh: false, shelfBudget: true)
        tapTrip(app.buttons["ledgerInStore"])
        revealCurrentStop()
        assertRestoredPick()
    }

    private func enableAisleSwitch(_ row: XCUIElement) {
        show(row)
        if row.value as? String != "1" {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.91, dy: 0.5)).tap()
        }
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
    }

    private func tapTrip(_ element: XCUIElement) {
        _ = element.waitForExistence(timeout: 6)
        if element.exists, !element.isHittable, element.frame.minY < app.frame.minY + 110 {
            for _ in 0..<5 where !element.isHittable { app.swipeDown() }
        }
        show(element)
        element.tap()
    }

    func testPackageCueKeyboardDoneReturnsToSaveAndInStoreRow() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--staple-recall-fixture", "--package-row-photo-fixture",
                               "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let inStore = app.buttons["ledgerInStore"]
        XCTAssertTrue(inStore.waitForExistence(timeout: 15)); show(inStore); inStore.tap()
        let detail = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tripDetails-")).firstMatch
        show(detail)
        let rowID = detail.identifier.replacingOccurrences(of: "tripDetails-", with: "")
        detail.tap()
        let references = app.buttons["ledger.scanReferences"]; show(references); references.tap()
        let edit = app.buttons["privatePackagePhoto.edit"]; show(edit); edit.tap()
        let cue = app.textFields["privatePackagePhoto.cue"]; show(cue); cue.tap(); cue.typeText("Blue lid")
        let dismissKeyboard = app.buttons["privatePackagePhoto.keyboardDone"]
        XCTAssertTrue(dismissKeyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(dismissKeyboard.isHittable); dismissKeyboard.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let save = app.buttons["privatePackagePhoto.save"]; show(save)
        XCTAssertGreaterThanOrEqual(save.frame.height, 44); save.tap()
        let saved = app.staticTexts["Blue lid"]
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        app.navigationBars["Source references"].buttons.firstMatch.tap()
        app.navigationBars["Item details"].buttons["Done"].tap()
        let check = app.buttons["inStoreCheck-" + rowID]; show(check)
        XCTAssertTrue((check.value as? String)?.contains("Blue lid") == true)
        app.buttons["inStoreSearch"].tap()
        enter("blue lid\n", in: app.textFields["inStoreSearchQuery"])
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        XCTAssertTrue((check.value as? String)?.contains("Matching photo cue, Blue lid") == true)
        XCTAssertTrue((app.buttons["tripDetails-" + rowID].value as? String)?.contains("Blue lid") == true)
    }

    func testSpanishTripReasonAndPackedJugStaySeparateAcrossRelaunch() {
        continueAfterFailure = false
        let args = ["--ui-testing", "--staple-recall-fixture", "--trip-reminders-fixture",
                    "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launchArguments = args + ["--reset-test-workspace"]
        app.launch()
        XCTAssertTrue(app.buttons["ledgerListOptions"].waitForExistence(timeout: 25))
        let inspect = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-")).firstMatch
        tapTrip(inspect)
        tapTrip(app.buttons["tripReminders.edit"])
        let reason = app.buttons["tripReminders.mainReason"]
        tapTrip(reason)
        XCTAssertTrue(reason.wait(for: \.label, toEqual: "Quitar como motivo principal", timeout: 8))
        let jug = app.buttons["tripReminders.emptyJug"]
        tapTrip(jug)
        XCTAssertTrue(jug.wait(for: \.label, toEqual: "Quitar el recordatorio del garrafón", timeout: 8))
        tapTrip(app.buttons["tripReminders.closeEditor"])
        app.terminate()
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.buttons["ledgerListOptions"].waitForExistence(timeout: 25))
        tapTrip(app.buttons["tripReminders.departure"])
        let pack = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tripReminders.pack-")).firstMatch
        tapTrip(pack)
        let packed = NSPredicate(format: "label CONTAINS %@", "Ya lo llevo")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: packed, object: pack)], timeout: 8), .completed)
        let inStore = app.buttons["ledgerInStore"]
        func revealInStoreEntry() {
            // Closing the reminder sheet restores its row near the end of the list.
            let list = app.collectionViews.firstMatch
            for _ in 0..<6 {
                if inStore.exists && inStore.isHittable { break }
                list.swipeDown()
            }
            XCTAssertTrue(inStore.isHittable)
        }
        tapTrip(app.buttons["tripReminders.closeDeparture"])
        revealInStoreEntry()
        inStore.tap()
        XCTAssertTrue(packed.evaluate(with: pack))
        let finish = app.buttons["tripReminders.finish"]
        tapTrip(finish)
        XCTAssertTrue(app.alerts.staticTexts["Agua sigue en tu lista."].waitForExistence(timeout: 5))
        app.alerts.buttons["Dejar en la lista y terminar"].tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 8))
        revealInStoreEntry()
        inStore.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-")).firstMatch.exists)
        tapTrip(finish)
        XCTAssertTrue(finish.waitForNonExistence(timeout: 8))
        revealInStoreEntry()
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    private func waitForBudgetSubtotal(_ text: String) {
        let expected = NSPredicate(format: "label CONTAINS %@", text)
        let result = XCTNSPredicateExpectation(predicate: expected, object: app.staticTexts["inStoreSubtotal"])
        XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 8), .completed)
    }

    func testSavedPlaceReturnsToExactCurrentStopGroceryWithoutPicking() {
        continueAfterFailure = false
        openLongCurrentStop()
        app.buttons["inStoreSearch"].tap()
        enter("cafe", in: app.textFields["inStoreSearchQuery"])
        let variants = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Café"))
        let ground = variants.matching(NSPredicate(format: "value CONTAINS %@", "Molido")).firstMatch
        XCTAssertTrue(ground.waitForExistence(timeout: 8))
        let id = String(ground.identifier.dropFirst("inStoreCheck-".count))
        app.buttons["tripDetails-" + id].tap()
        let save = app.buttons["inStorePlace.save"]
        show(save)
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertTrue(app.buttons["inStorePlace.clear"].waitForExistence(timeout: 8))
        app.navigationBars["Item details"].buttons["Done"].tap()
        app.buttons["inStoreClearSearch"].tap()

        // A new process recreates the signed-in adult, ledger and view graph on the same fixture enrollment.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        XCTAssertTrue(app.buttons["ledgerListOptions"].waitForExistence(timeout: 30))
        let inStore = app.buttons["ledgerInStore"]
        show(inStore)
        inStore.tap()
        let resume = app.buttons["inStorePlace.return"]
        for _ in 0..<10 where !resume.isHittable { app.swipeDown() }
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        XCTAssertTrue(resume.label.contains("Café"))
        XCTAssertTrue(resume.label.contains("Molido"))
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(resume.waitForExistence(timeout: 10))
        resume.tap()
        let clear = app.buttons["inStorePlace.clear"]
        show(clear)
        clear.tap()
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(clear.isHittable)
        app.navigationBars["Item details"].buttons["Done"].tap()
        let check = app.buttons["inStoreCheck-" + id]
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: check)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 8), .completed)
        XCTAssertFalse(app.buttons["inStoreUncheck-" + id].exists)

        app.buttons["tripDetails-" + id].tap()
        show(clear)
        clear.tap()
        app.alerts.buttons["Clear saved place"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        app.navigationBars["Item details"].buttons["Done"].tap()
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertFalse(resume.exists)
    }

    func testSpanishChecklistKeepsNeighborInPlaceAndCorrectsExactPickAtLargestType() {
        continueAfterFailure = false
        openLongCurrentStop(largeSpanish: true)
        app.buttons["inStoreSectionIndex"].tap()
        app.buttons["Marcar en el orden de la lista"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreChecklist-"))
        let first = rows.matching(NSPredicate(format: "label ENDSWITH %@", "Pasillo 01")).firstMatch
        let next = rows.matching(NSPredicate(format: "label ENDSWITH %@", "Pasillo 02")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(first.isHittable && next.isHittable)
        let initialY = next.frame.midY
        let initialLabel = first.label
        first.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed)
        XCTAssertFalse(next.isSelected)
        XCTAssertEqual(next.frame.midY, initialY, accuracy: 2)
        let state = XCTAttachment(screenshot: app.screenshot())
        state.name = "Spanish fixed-order checklist with AX5 text"
        state.lifetime = .keepAlways
        add(state)
        first.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == false"), object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed)
        XCTAssertEqual(first.label, initialLabel)
        XCTAssertEqual(next.frame.midY, initialY, accuracy: 2)
    }

    func testCrowdedAisleIndexOpensExactGroceryComparisonAndPickedCorrection() {
        continueAfterFailure = false
        openLongCurrentStop()
        let index = app.buttons["inStoreSectionIndex"]
        XCTAssertTrue(index.waitForExistence(timeout: 8))
        index.tap()
        let end = app.buttons["Last to pick: Café"]
        XCTAssertTrue(end.waitForExistence(timeout: 5))
        let menu = XCTAttachment(screenshot: app.screenshot())
        menu.name = "Crowded store list with section shortcuts"
        menu.lifetime = .keepAlways
        add(menu)
        end.tap()
        let wholeBean = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value CONTAINS %@",
                                                     "inStoreCheck-", "En grano")).firstMatch
        let hittable = NSPredicate(format: "hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: wholeBean)], timeout: 8), .completed)
        let lineID = String(wholeBean.identifier.dropFirst("inStoreCheck-".count))
        app.buttons["tripDetails-" + lineID].tap()
        let compare = app.buttons["inStoreCompareThisGrocery"]
        show(compare)
        compare.tap()
        let inputTypes = [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue]
        let item = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND elementType IN %@", "itemName", inputTypes)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertEqual(item.value as? String, "Café")
        let currency = app.groceryCurrencyPicker("comparison.currency")
        show(currency)
        XCTAssertTrue([currency.label, currency.value as? String ?? ""].joined().contains("MXN"))
        let comparison = XCTAttachment(screenshot: app.screenshot())
        comparison.name = "Shelf comparison opened for the selected MXN grocery"
        comparison.lifetime = .keepAlways
        add(comparison)
        app.navigationBars["Compare pack prices"].buttons.firstMatch.tap()
        app.navigationBars["Item details"].buttons["Done"].tap()
        wholeBean.tap()
        let undo = app.buttons["inStoreUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        index.tap()
        app.buttons["Picked items (1)"].tap()
        let picked = app.buttons["inStoreUncheck-" + lineID]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: hittable, object: picked)], timeout: 8), .completed)
        undo.tap()
        XCTAssertTrue(wholeBean.waitForExistence(timeout: 8))
        XCTAssertFalse(picked.exists)
    }

    func testCurrentStopSearchRestoresAisleAndChecksOnlySelectedCoffee() {
        continueAfterFailure = false
        openLongCurrentStop()
        let original = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Pasillo 20")).firstMatch
        show(original)
        XCTAssertTrue(original.isHittable)
        app.buttons["inStoreSearch"].tap()
        let field = app.textFields["inStoreSearchQuery"]
        enter("cafe", in: field)
        let coffees = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Café"))
        XCTAssertEqual(coffees.count, 2)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Café para otra tienda")).firstMatch.exists)
        let ground = coffees.matching(NSPredicate(format: "value CONTAINS %@", "Molido")).firstMatch
        let id = String(ground.identifier.dropFirst("inStoreCheck-".count))
        ground.tap()
        XCTAssertTrue(app.buttons["inStoreUncheck-" + id].waitForExistence(timeout: 8))
        app.buttons["inStoreClearSearch"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 6))
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: original)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 6), .completed)
        XCTAssertFalse(app.buttons["inStoreCheck-" + id].exists)
    }

    func testStoreSearchRecoveryKeepsBothIntentsDistinctAndRestoresTheQueryOnCancel() {
        continueAfterFailure = false
        openLongCurrentStop()
        app.buttons["inStoreSearch"].tap()
        let field = app.textFields["inStoreSearchQuery"]
        enter("Tea\n", in: field)
        // Tea exists in a different private list in this fixture.
        XCTAssertFalse(app.staticTexts["Already on this list"].exists)
        let needed = app.buttons["inStoreSearch.needed"]
        let picked = app.buttons["inStoreSearch.picked"]
        show(needed)
        captureSearchEvidence("Store search — blank result actions with current store")
        needed.tap()
        let name = app.textFields["tripFindName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Tea")
        let save = app.buttons["tripFindSave"]
        XCTAssertEqual(save.label, "Add to list")
        captureSearchEvidence("Store search — unchecked grocery, selected list and stop")
        app.buttons["inStoreSearch.cancelEntry"].tap()
        XCTAssertTrue(needed.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "Tea")
        show(picked)
        picked.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Tea")
        XCTAssertEqual(save.label, "Add to picked items")
        let amount = app.textFields["tripFindAmount"]
        XCTAssertEqual(amount.label, "Amount picked (optional)")
        enter("250", in: amount)
        let keyboardDone = app.buttons["tripFindKeyboardDone"]
        XCTAssertTrue(keyboardDone.waitForExistence(timeout: 5))
        keyboardDone.tap()
        let unit = app.buttons["tripFindUnit"]
        show(unit)
        unit.tap()
        app.buttons["grams"].tap()
        XCTAssertEqual(amount.value as? String, "250")
        captureSearchEvidence("Store search — picked review with edited amount and unit")
        show(save)
        save.tap()
        let tea = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "inStoreUncheck-", "Tea")).firstMatch
        XCTAssertTrue(tea.waitForExistence(timeout: 8))
        let teaID = String(tea.identifier.dropFirst("inStoreUncheck-".count))
        let priceRow = app.buttons["inStorePrice-" + teaID]
        XCTAssertTrue((priceRow.value as? String)?.contains("250") == true && (priceRow.value as? String)?.contains("gram") == true)
        captureSearchEvidence("Store search — confirmed basket with entered weight")
        XCTAssertFalse(needed.exists)
        XCTAssertFalse(picked.exists)
        app.buttons["inStoreClearSearch"].tap()
        app.buttons["inStoreSearch"].tap()
        enter("Nectarines\n", in: field)
        show(needed)
        needed.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Nectarines")
        show(save)
        save.tap()
        let unchecked = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Nectarines")).firstMatch
        XCTAssertTrue(unchecked.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "inStoreUncheck-", "Nectarines")).firstMatch.exists)
    }

    func testSpanishLargeSearchCanDismissKeyboardAndReviewEitherNoMatchOutcome() {
        continueAfterFailure = false
        openLongCurrentStop(largeSpanish: true)
        app.buttons["inStoreSearch"].tap()
        let query = app.textFields["inStoreSearchQuery"]
        enter("Mamey", in: query)
        let hide = app.buttons["inStoreSearch.dismissKeyboard"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        XCTAssertTrue(hide.isHittable)
        captureSearchEvidence("No match — Spanish AX5 with keyboard")
        hide.tap()
        XCTAssertEqual(query.value as? String, "Mamey")
        captureSearchEvidence("No match — Spanish AX5 showing both outcomes")
        let needed = app.buttons["inStoreSearch.needed"]
        let picked = app.buttons["inStoreSearch.picked"]
        for outcome in [needed, picked] {
            XCTAssertTrue(outcome.waitForExistence(timeout: 5))
            XCTAssertTrue(outcome.isHittable, outcome.debugDescription)
            outcome.tap()
            let name = app.textFields["tripFindName"]
            XCTAssertTrue(name.waitForExistence(timeout: 8))
            XCTAssertEqual(name.value as? String, "Mamey")
            app.buttons["inStoreSearch.cancelEntry"].tap()
            XCTAssertEqual(query.value as? String, "Mamey")
        }
    }

    func testStoreSearchRecoveryShowsOtherStopBeforeSeparateGroceryAtSpanishLargestText() {
        continueAfterFailure = false
        openLongCurrentStop(largeSpanish: true)
        app.buttons["inStoreSearch"].tap()
        let field = app.textFields["inStoreSearchQuery"]
        enter("Café para otra tienda\n", in: field)
        let match = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreSearchExisting-")).firstMatch
        show(match)
        XCTAssertTrue(match.label.contains("Café para otra tienda"))
        XCTAssertTrue(match.label.contains("West store"))
        XCTAssertFalse(app.buttons["inStoreSearch.picked"].exists)
        captureSearchEvidence("Store search — es-MX AX5 match at another stop")
        let separate = app.buttons["inStoreSearch.addSeparate"]
        show(separate)
        XCTAssertEqual(separate.label, "Agregar otro producto")
        XCTAssertGreaterThanOrEqual(separate.frame.height, 44)
        separate.tap()
        let needed = app.buttons["inStoreSearch.needed"]
        show(needed)
        needed.tap()
        let name = app.textFields["tripFindName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Café para otra tienda")
        let heading = app.staticTexts["tripFindHeading"]
        XCTAssertTrue(heading.isHittable)
        XCTAssertEqual(heading.label, "Todavía lo necesito")
        captureSearchEvidence("Store search — es-MX AX5 complete review title")
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Store search — presented review accessibility hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        let reviewForm = app.collectionViews.containing(.textField, identifier: "tripFindName")
        XCTAssertEqual(reviewForm.staticTexts.matching(NSPredicate(format: "label == %@", heading.label)).count, 1)
        let navigationHeading = app.navigationBars.staticTexts[heading.label]
        XCTAssertFalse(navigationHeading.exists && navigationHeading.isHittable)
        XCTAssertFalse(needed.exists && needed.isHittable)
        let amount = app.textFields["tripFindAmount"]
        show(amount)
        XCTAssertEqual(amount.label, "Cantidad necesaria (opcional)")
        captureSearchEvidence("Store search — es-MX AX5 persistent amount field")
        let save = app.buttons["tripFindSave"]
        show(save)
        XCTAssertFalse(save.isEnabled)
        app.buttons["inStoreSearch.cancelEntry"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "Café para otra tienda")
        app.buttons["inStoreClearSearch"].tap()
        XCTAssertTrue(app.collectionViews["inStoreAisle"].waitForExistence(timeout: 8))
    }

    private func captureSearchEvidence(_ title: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = title
        image.lifetime = .keepAlways
        add(image)
    }

    func testEmptyCurrentStopHidesMountedAisleActionsDuringSearch() {
        continueAfterFailure = false
        openLongCurrentStop(fixture: "--empty-current-stop-fixture")
        let nextStore = app.buttons["tripNextStore"]
        XCTAssertTrue(nextStore.waitForExistence(timeout: 8))
        app.buttons["inStoreSearch"].tap()
        enter("coffee\n", in: app.textFields["inStoreSearchQuery"])
        let results = app.collectionViews["inStoreSearchResults"]
        XCTAssertTrue(results.staticTexts["No matching groceries at this stop."].waitForExistence(timeout: 8))
        XCTAssertFalse(nextStore.exists)
        app.buttons["inStoreClearSearch"].tap()
        XCTAssertTrue(app.collectionViews["inStoreAisle"].buttons["tripNextStore"].waitForExistence(timeout: 8))
    }

    func testCurrentStopSearchShowsSoldOutNoteAndSeparateNameMatch() throws {
        try assertSearchSourceContext(spanish: false)
    }

    func testLongMatchedNoteOpensCompleteWordingInItemDetails() {
        continueAfterFailure = false
        openLongCurrentStop(fixture: "--search-source-fixture")
        app.buttons["inStoreSearch"].tap()
        enter("green tea\n", in: app.textFields["inStoreSearchQuery"])
        let ending = "The green tea sold out. I bought the black tea."
        let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-")).firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        let spoken = check.value as? String ?? ""
        XCTAssertTrue(spoken.contains("Matching list note, Read the full text in Item details."))
        XCTAssertFalse(spoken.contains(ending))
        let id = String(check.identifier.dropFirst("inStoreCheck-".count))
        app.buttons["tripDetails-" + id].tap()
        XCTAssertTrue(app.navigationBars["Item details"].waitForExistence(timeout: 8))
        let fullNote = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                                           "Compare the wording on the tin.", ending)).firstMatch
        XCTAssertTrue(fullNote.waitForExistence(timeout: 8))
    }

    func testSpanishCurrentStopSearchKeepsEnglishNoteAtLargestType() throws {
        try assertSearchSourceContext(spanish: true)
    }

    private func assertSearchSourceContext(spanish: Bool) throws {
        continueAfterFailure = false
        openLongCurrentStop(largeSpanish: spanish, fixture: "--search-source-fixture")
        let note = "The sugar-free carton sold out. I bought the sweetened one."
        let noteCaption = spanish ? "Nota de la lista" : "List note"
        let matchedNote = spanish ? "Coincide con la nota de la lista" : "Matching list note"
        let matchedName = spanish ? "Coincide con el nombre del artículo" : "Matching item name"
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-"))
        let substitute = buttons.matching(NSPredicate(format: "value CONTAINS %@", note)).firstMatch
        XCTAssertTrue(substitute.waitForExistence(timeout: 8))
        let id = String(substitute.identifier.dropFirst("inStoreCheck-".count))
        XCTAssertTrue((substitute.value as? String)?.contains(noteCaption) == true)

        app.buttons["inStoreSearch"].tap()
        let input = app.textFields["inStoreSearchQuery"]
        enter("sugar-free\n", in: input)
        let results = app.collectionViews["inStoreSearchResults"]
        XCTAssertTrue(results.waitForExistence(timeout: 8))
        let resultButtons = results.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-"))
        let check = results.buttons["inStoreCheck-" + id]
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        XCTAssertTrue((check.value as? String)?.contains(matchedNote + ", " + note) == true)
        if !spanish { XCTAssertEqual(resultButtons.count, 2) }
        // Only the active list can expose this grocery's actionable checkbox.
        XCTAssertEqual(app.buttons.matching(identifier: "inStoreCheck-" + id).count, 1)
        let detail = results.buttons["tripDetails-" + id]
        XCTAssertTrue((detail.value as? String)?.contains(note) == true)
        XCTAssertTrue((detail.value as? String)?.contains(matchedNote) == true)
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = spanish ? "es-MX large text saved note search" : "Saved note search"
        frame.lifetime = .keepAlways
        add(frame)
        detail.tap()
        let detailBar = app.navigationBars[spanish ? "Detalles del artículo" : "Item details"]
        XCTAssertTrue(detailBar.waitForExistence(timeout: 8))
        // Native sheets can leave their presenting window in the diagnostic tree.
        // The background grocery must not be actionable while its detail is frontmost.
        let coveredCheck = app.buttons["inStoreCheck-" + id]
        let covered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == false"), object: coveredCheck)
        XCTAssertEqual(XCTWaiter.wait(for: [covered], timeout: 6), .completed)
        let explanation = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", matchedNote, note)).firstMatch
        XCTAssertTrue(explanation.waitForExistence(timeout: 8))
        let detailFrame = XCTAttachment(screenshot: app.screenshot())
        detailFrame.name = spanish ? "es-MX large text full note in Item details" : "Full note in Item details"
        detailFrame.lifetime = .keepAlways
        add(detailFrame)
        if !spanish, #available(iOS 27, *) { try assertModalSourceSpeech() }
        detailBar.buttons[spanish ? "Listo" : "Done"].tap()
        XCTAssertTrue(detailBar.waitForNonExistence(timeout: 8))
        XCTAssertTrue(detail.waitForExistence(timeout: 8))

        // A full note can consume the entire largest-type viewport. Reach the
        // second result before asking XCTest about its separate source and identity.
        let named = resultButtons.matching(NSPredicate(format: "value CONTAINS %@", matchedName)).firstMatch
        for _ in 0..<5 {
            if named.exists && named.isHittable { break }
            results.swipeUp()
        }
        XCTAssertTrue(named.isHittable)
        XCTAssertNotEqual(named.identifier, "inStoreCheck-" + id)
        app.buttons["inStoreClearSearch"].tap()
        XCTAssertTrue(input.waitForNonExistence(timeout: 8))
        let returned = app.collectionViews["inStoreAisle"].buttons["inStoreCheck-" + id]
        XCTAssertTrue((returned.value as? String)?.contains(noteCaption + ", " + note) == true)
        XCTAssertFalse(app.buttons["inStoreUncheck-" + id].exists)
    }

    @available(iOS 27, *)
    private func assertModalSourceSpeech() throws {
        let service = XCUIDevice.shared.voiceOverService
        let wasEnabled = service.isEnabled
        if !wasEnabled {
            addTeardownBlock {
                if XCUIDevice.shared.voiceOverService.isEnabled { try XCUIDevice.shared.voiceOverService.disable() }
            }
            try service.enable()
        }
        // The service returned a 64-character prefix in this sheet. The complete
        // literal is checked on the actual detail element before this traversal.
        func isMatchingSource(_ utterance: String) -> Bool {
            utterance.localizedCaseInsensitiveContains("Matching list note")
                && utterance.localizedCaseInsensitiveContains("The sugar-free carton sold out.")
        }
        var utterances = [try service.currentSpeech().utterance]
        for _ in 0..<16 {
            if utterances.contains(where: isMatchingSource) { break }
            utterances.append(try service.moveForward().utterance)
        }
        // Finish and verify cleanup before an XCTest assertion can end this case.
        if !wasEnabled { try service.disable() }
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            XCUIDevice.shared.voiceOverService.isEnabled == wasEnabled
        }, object: nil)
        let restorationResult = XCTWaiter.wait(for: [restored], timeout: 5)
        let speech = XCTAttachment(data: try JSONEncoder().encode(utterances), uniformTypeIdentifier: "public.json")
        speech.name = "Item details VoiceOver source traversal"
        speech.lifetime = .keepAlways
        add(speech)
        XCTAssertEqual(restorationResult, .completed, "VoiceOver must return to its original setting.")
        XCTAssertTrue(utterances.contains(where: isMatchingSource))
        XCTAssertFalse(utterances.contains { $0.localizedCaseInsensitiveContains("Check Oat drink") || $0.localizedCaseInsensitiveContains("Check Sugar-free oat drink") })
    }

    func testLargestTypeCanUndoLastPickFromCurrentViewport() {
        continueAfterFailure = false
        openLongCurrentStop(largeSpanish: true)
        app.swipeUp()
        // A tall cell can be hittable at one edge while its center is covered
        // by the pinned section menu. Pick a visible grocery below that menu.
        let index = app.buttons["inStoreSectionIndex"]
        XCTAssertTrue(index.waitForExistence(timeout: 8))
        let menuBottom = index.frame.maxY
        let viewport = app.frame
        let checks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-"))
        guard let row = checks.allElementsBoundByIndex.first(where: {
            let frame = $0.frame
            return frame.minY >= menuBottom && frame.midY < viewport.maxY - 44 && $0.isHittable
        }) else { return XCTFail("Expected a checkbox in the aisle viewport.") }
        let id = row.identifier
        let nameBeforePicking = row.label
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let undo = app.buttons["inStoreReachableUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true AND enabled == true"), object: undo)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, undo.debugDescription)
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = "Current aisle with last-pick Undo at largest Spanish text"
        evidence.lifetime = .keepAlways
        add(evidence)
        let name = undo.label
        XCTAssertTrue(name.contains("Pasillo"), name)
        XCTAssertTrue(name.contains(nameBeforePicking.replacingOccurrences(of: "Marcar ", with: "")), name)
        undo.tap()
        let restored = app.buttons[id]
        let visibleAgain = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: restored)
        XCTAssertEqual(XCTWaiter.wait(for: [visibleAgain], timeout: 8), .completed, restored.debugDescription)
    }

    func testSimpleLineTotalSavesFromKeyboardAndUnknownHasNoShortcut() {
        continueAfterFailure = false
        openLongCurrentStop()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "inStoreCheck-", "Check Pasillo 01")).firstMatch
        show(row)
        row.tap()
        app.buttons["inStoreLastPrice"].tap()
        let amount = app.textFields["inStoreAmount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(amount.label.contains("MXN"))
        let otherCurrency = app.buttons["inStorePrice.otherCurrency"]
        show(otherCurrency)
        otherCurrency.tap()
        let alternate = app.staticTexts["ledger.fixedCurrency"]
        XCTAssertTrue(alternate.waitForExistence(timeout: 8))
        XCTAssertTrue(alternate.label.contains("USD"))
        app.navigationBars["Create shopping list"].buttons["Cancel"].tap()
        show(amount)
        amount.tap()
        let save = app.buttons["inStoreSaveLineTotal"]
        XCTAssertFalse(save.exists)
        amount.typeText("24.50")
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertTrue(save.label.contains("24.50"), save.label)
        XCTAssertTrue(app.buttons["inStoreAmountDone"].exists)
        save.tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
        let subtotal = app.staticTexts["inStoreSubtotal"]
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "24.50"), object: subtotal)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 8), .completed)
    }

    func testStartPesoListFromDollarPriceAndSaveOnlyInTheNewList() {
        continueAfterFailure = false
        launch(fresh: true, shelfBudget: true)
        let inStore = app.buttons["ledgerInStore"]
        show(inStore)
        inStore.tap()
        let apples = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                      "inStoreCheck-", "Check Apples")).firstMatch
        XCTAssertTrue(apples.waitForExistence(timeout: 8))
        apples.tap()
        app.buttons["inStoreLastPrice"].tap()
        let amount = app.textFields["inStoreAmount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(amount.label.contains("USD"))
        enter("28", in: amount)
        app.buttons["inStoreAmountDone"].tap()

        let otherCurrency = app.buttons["inStorePrice.otherCurrency"]
        show(otherCurrency)
        otherCurrency.tap()
        let name = app.descendants(matching: .any)["ledgerShopName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["ledger.fixedCurrency"].label.contains("MXN"))
        captureSearchEvidence("New peso list from a dollar trip")
        app.navigationBars["Create shopping list"].buttons["Cancel"].tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "28")
        show(otherCurrency)
        otherCurrency.tap()
        enter("Mercado", in: name)
        app.buttons["ledger.shopName.done"].tap()
        app.buttons["ledgerCreateShop"].tap()

        let picker = app.buttons.matching(identifier: "ledgerShopPicker")
            .matching(NSPredicate(format: "label == %@", "Mercado")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        let options = app.buttons["ledger.reuseList"]
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: options)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 8), .completed, options.debugDescription)
        options.tap()
        app.buttons["Choose groceries from a previous trip"].tap()
        let source = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                       "previousGroceries.trip-", "This trip")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        source.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                    "previousGroceries.row-", "Apples")).firstMatch
        row.tap()
        app.buttons["previousGroceries.add"].tap()
        XCTAssertTrue(inStore.waitForExistence(timeout: 8))
        show(inStore)
        inStore.tap()
        XCTAssertTrue(apples.waitForExistence(timeout: 8))
        apples.tap()
        app.buttons["inStoreLastPrice"].tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(amount.label.contains("MXN"))
        XCTAssertNotEqual(amount.value as? String, "28")
        enter("28", in: amount)
        app.buttons["inStoreSaveLineTotal"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
        app.buttons["inStoreLastPrice"].tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(amount.label.contains("MXN"))
        XCTAssertEqual(amount.value as? String, "28")
        app.navigationBars["Picked item price"].buttons["Cancel"].tap()

        app.buttons["inStoreListPicker"].tap()
        app.buttons["This trip"].tap()
        XCTAssertTrue(inStore.waitForExistence(timeout: 8))
        show(inStore)
        inStore.tap()
        app.buttons["inStoreLastPrice"].tap()
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertTrue(amount.label.contains("USD"))
        XCTAssertNotEqual(amount.value as? String, "28")
    }

    private func openLongCurrentStop(largeSpanish: Bool = false, fixture: String = "--long-current-stop-fixture") {
        app.launchArguments = ["--ui-testing", "--staple-recall-fixture", fixture, "--reset-test-workspace",
                               "-AppleLanguages", largeSpanish ? "(es)" : "(en)", "-AppleLocale", largeSpanish ? "es_MX" : "en_US",
                               "-UIPreferredContentSizeCategoryName", largeSpanish ? "UICTContentSizeCategoryAccessibilityXXXL" : "UICTContentSizeCategoryL"]
        app.launch()
        let inStore = app.buttons["ledgerInStore"]
        XCTAssertTrue(app.buttons["ledgerListOptions"].waitForExistence(timeout: 30))
        show(inStore)
        inStore.tap()
        XCTAssertTrue(app.buttons["inStoreSearch"].waitForExistence(timeout: 10))
    }

    private func enter(_ value: String, in field: XCUIElement) {
        field.tap(); field.typeText(value)
        enteredFields += 1
    }

    private func launch(fresh: Bool, shelfBudget: Bool = false) {
        app.launchArguments = ["--ui-testing", "--staple-recall-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if shelfBudget { app.launchArguments.append("--shelf-budget-fixture") }
        if fresh { app.launchArguments.append("--reset-test-workspace") }
        app.launch()
        XCTAssertTrue(app.buttons["ledgerListOptions"].waitForExistence(timeout: 25))
    }

    private func show(_ element: XCUIElement) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable, element.debugDescription)
    }
}
#endif
