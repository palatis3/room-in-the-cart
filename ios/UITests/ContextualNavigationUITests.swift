import XCTest
import UIKit

/// Visible navigation on an isolated Free workspace, without seeded account authority.
@MainActor final class ContextualNavigationUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("Contextual-navigation-failure") }
        app.terminate()
    }

    func testMixedEnglishAndSpanishListMeasuresMergeAndSurviveRestart() {
        launch(reset: true)
        tap(app.buttons["openPickupList"])
        tap(element("ledgerImport"))
        let english = "1 1/2 cups of arroz"
        let spanish = "1 1/2 tazas de arroz"
        func review(_ original: String) {
            let editor = app.textViews["ledgerImportText"]
            revealContent(editor)
            editor.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            editor.typeText(original)
            XCTAssertEqual(editor.value as? String, original)
            // Review list ends editing and stages the wording in one action.
            let review = app.buttons["ledgerReviewImport"]
            revealContent(review, above: app.buttons["Done"])
            review.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        review(english)
        tap(element("ledgerCommitImport"))
        let food = app.fullListGrocery(labeled: "Inspect arroz")
        XCTAssertTrue(food.wait(for: \.isHittable, toEqual: true, timeout: 8), "The reviewed ingredient must be actionable when the import sheet closes.")
        let lineID = food.identifier
        XCTAssertTrue(lineID.hasPrefix("ledgerInspect-"))
        tap(element("ledgerImport"))
        review(spanish)
        let apply = element("ledgerCommitImport")
        XCTAssertFalse(apply.isEnabled)
        let decision = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "How to add this line")).firstMatch
        tap(decision)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Merge same need")).firstMatch)
        tap(apply)
        XCTAssertTrue(element(lineID).wait(for: \.isHittable, toEqual: true, timeout: 8))
        restart()
        let saved = element(lineID)
        if !element("ledgerSearch").waitForExistence(timeout: 4) { tap(app.buttons["openPickupList"]) }
        tap(saved)
        assertText("3/2 US cups")
        assertText(english)
        assertText(spanish)
    }

    func testFirstRunCheckOneChangeCanLeaveOrSaveAndReopenExactRetailerEvidence() {
        launch(reset: true)
        var shortcut: XCUIElement { app.shopToolButton("shop.checkOneChange") }
        tap(shortcut)
        XCTAssertTrue(app.navigationBars["Check one change"].waitForExistence(timeout: 5))
        tap(app.buttons["Leave without saving"])
        XCTAssertTrue(element("openPickupList").label.contains("Open shopping list"))
        tap(shortcut)
        XCTAssertTrue(app.navigationBars["Check one change"].waitForExistence(timeout: 5))
        let doneID = "oneChange.done"
        let doneTyping = app.buttons[doneID]
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        func enter(_ id: String, _ value: String) {
            let field = app.textFields["oneChange." + id]
            revealContent(field, above: doneTyping, within: form)
            field.tap()
            let ready = id == "change" ? firstKeyboardReady(doneID: doneID)
                : app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5)
            XCTAssertTrue(ready,
                          "One tap on \(id) must present the keyboard and a stable Done action.")
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
        // Enter the basis first. Changing it clears the charge confirmations.
        // Keep focus through the prices and dismiss once after the final edit.
        enter("change", "Defer coffee, keep salsa")
        enter("branch", "North Market West")
        enter("source", "Retailer app")
        enter("before", "40.90")
        enableSwitch("oneChange.beforeIncludesCharges", above: doneTyping, within: form)
        enter("after", "36.30")
        enableSwitch("oneChange.afterIncludesCharges", above: doneTyping, within: form)
        enter("cap", "38")
        // Entering a decimal can move the accessory after the field receives
        // focus. Check it again with the completed value before the one tap.
        app.finishKeyboardEntry(app.textFields["oneChange.cap"], expected: "38", doneID: doneID)
        enableSwitch("oneChange.samePickup")
        tap(element("oneChange.review"))

        func verifyComparison() {
            assertText("North Market West")
            assertText("Retailer app")
            let delta = element("oneChange.difference")
            reveal(delta)
            XCTAssertTrue(delta.label.contains("-$4.60") || (delta.value as? String)?.contains("-$4.60") == true, delta.debugDescription)
            if app.frame.height >= 850 && app.frame.width >= 390 {
                for total in ["$40.90", "$36.30"] {
                    let value = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", total)).firstMatch
                    XCTAssertTrue(value.exists && value.isHittable, "Both estimates should fit alongside the difference.")
                }
            }
            assertText("$40.90")
            assertText("$2.90")
            assertText("$36.30")
            assertText("$1.70")
        }
        verifyComparison()
        capture("Shop - See both retailer previews")
        tap(app.buttons["Cancel preview"])
        tap(element("oneChange.review"))
        tap(element("oneChange.save"))
        let done = element("oneChange.finish")
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        tap(done)
        restart()
        XCTAssertTrue(shortcut.label.contains("Review checkout"))
        tap(shortcut)
        XCTAssertTrue(app.buttons["oneChange.savedReview"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["checkoutReview.prepare"].exists)
        capture("Shop - Saved comparison before the first grocery")
        tap(element("oneChange.savedReview"))
        verifyComparison()
        capture("S01-reopened-private-change-evidence")
    }

    /// A new simulator can replace its first keyboard with the iOS slide-to-type lesson.
    /// Only accept that specific card in the keyboard area, never an app Continue action.
    private func firstKeyboardReady(doneID: String) -> Bool {
        let done = app.buttons[doneID]
        let tip = app.staticTexts["Speed up your typing by sliding your finger across the letters to compose a word."]
        let buttons = app.buttons.matching(identifier: "Continue")
        // The lesson may replace an already visible keyboard during its entrance.
        // Require a stable action and real keys, or the identified lesson.
        var previousDone: CGRect?
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            if tip.exists { return buttons.count == 1 && buttons.element.isHittable }
            let keyboard = self.app.keyboards.firstMatch
            guard keyboard.exists, keyboard.keys.firstMatch.exists, done.exists,
                  done.frame.maxY <= keyboard.frame.minY + 1 else {
                previousDone = nil
                return false
            }
            let frame = done.frame
            defer { previousDone = frame }
            return previousDone == frame
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed else { return false }
        guard tip.exists else { return true }
        guard buttons.count == 1, done.exists, tip.frame.minY >= done.frame.maxY,
              buttons.element.frame.minY >= tip.frame.maxY, buttons.element.isHittable else { return false }
        buttons.element.tap()
        return tip.waitForNonExistence(timeout: 5) && app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5)
    }

    func testUnknownProduceWeightUsesSavedWholePickupCapAndBillingIncrement() {
        enterWeighedPickup(knownTax: true)
    }

    func testUnknownTaxKeepsWeighedPickupUnresolved() {
        enterWeighedPickup(knownTax: false)
    }

    func testRangedPackNeedsAnExactAmountAndKeepsItsOriginalAfterRelaunch() {
        launch(reset: true)
        tap(element("openPickupList"))
        tap(element("ledgerImport"))
        let source = "2 packs of 6 to 8 wraps"
        fill(source, into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport"))
        assertText("Packs on the original label: 2")
        let unresolved = "Amount per pack on the original label: Quantity unresolved"
        assertText(unresolved)
        let amount = app.textFields["ledgerImportAmount-1"]
        reveal(amount)
        let value = amount.value as? String
        XCTAssertTrue(value == "" || (value != nil && value == amount.placeholderValue))
        // Validate and correct the same amount without ending its input session.
        revealContent(amount, above: app.buttons["Done"])
        amount.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let amountError = app.staticTexts["ledgerImportAmountError-1"]
        app.typeText("1/0")
        XCTAssertTrue(amountError.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "1/0")
        XCTAssertFalse(element("ledgerCommitImport").exists)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        app.typeText("14")
        XCTAssertTrue(amountError.waitForNonExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "14")
        let commit = app.buttons["ledgerCommitImport"]
        XCTAssertFalse(commit.exists)
        tap(app.buttons["Done"])
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertTrue(commit.waitForExistence(timeout: 5) && commit.isEnabled)
        commit.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        let food = app.fullListGrocery(labeled: "Inspect wraps")
        XCTAssertTrue(food.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let id = food.identifier
        restart()
        if !element("ledgerSearch").waitForExistence(timeout: 4) { tap(element("openPickupList")) }
        tap(element(id))
        assertText("14 items")
        assertText(source)
        assertText(unresolved)
    }

    func testReviewedQuantityAndOriginalPackLabelSurviveRestartIndependently() {
        launch(reset: true)
        tap(element("openPickupList"))
        tap(element("ledgerImport"))
        let original = "2x15 oz pinto beans"
        fill(original, into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport"))
        assertText("Packs on the original label: 2")
        assertText("Amount per pack on the original label: 15 ounces (weight)")
        let amount = element("ledgerImportAmount-1")
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "30")
        fill("28", into: "ledgerImportAmount-1", replacing: true)
        tap(element("ledgerCommitImport"))
        let food = app.fullListGrocery(labeled: "Inspect pinto beans")
        XCTAssertTrue(food.wait(for: \.isHittable, toEqual: true, timeout: 8), "The reviewed ingredient must be actionable when the import sheet closes.")
        let id = food.identifier
        restart()
        if !element("ledgerSearch").waitForExistence(timeout: 4) { tap(element("openPickupList")) }
        tap(element(id))
        assertText("28 ounces (weight)")
        assertText(original)
        assertText("Packs on the original label: 2")
        assertText("Amount per pack on the original label: 15 ounces (weight)")
    }

    func testPrintedFluidOuncesKeepTheirVolumeAndPackLabelAfterRestart() {
        launch(reset: true)
        tap(element("openPickupList"))
        tap(element("ledgerImport"))
        let label = "2 cans of seltzer, 12 fl. oz. each"
        fill(label, into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport"))
        assertText("Amount per pack on the original label: 12 US fluid ounces")
        XCTAssertEqual(element("ledgerImportAmount-1").value as? String, "24")
        tap(element("ledgerCommitImport"))
        let item = app.fullListGrocery(labeled: "Inspect seltzer")
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8), "The reviewed ingredient must be actionable when the import sheet closes.")
        let id = item.identifier
        restart()
        if !element("ledgerSearch").waitForExistence(timeout: 4) { tap(element("openPickupList")) }
        tap(element(id))
        assertText(label)
        assertText("24 US fluid ounces")
        assertText("Amount per pack on the original label: 12 US fluid ounces")
    }

    func testMessageListAndInStoreComparison() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        capture("Shop with an empty shopping list")
        tap(app.buttons["shop.addFirstList"])
        let paste = app.buttons["Paste list"]
        let editor = app.textViews["ledgerImportText"]
        let review = app.buttons["ledgerReviewImport"]
        revealContent(paste)
        let pastePoint = CGVector(dx: 0.14, dy: 0.5)
        let beforePaste = editor.value as? String
        // Set local-only fixtures just before each tap. The SwiftUI Form row
        // can report enabled independently of its hosted system paste control.
        let clipboard = UIPasteboard.general
        clipboard.setItems([], options: [.localOnly: true])
        XCTAssertEqual(clipboard.numberOfItems, 0)
        paste.coordinate(withNormalizedOffset: pastePoint).tap()
        XCTAssertEqual(editor.value as? String, beforePaste)
        XCTAssertFalse(review.isEnabled)
        capture("Editable list when the clipboard is empty")

        tap(editor)
        editor.typeText("Bananas")
        XCTAssertEqual(editor.value as? String, "Bananas")
        let editorDone = "ledgerImport.keyboardDone"
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: editorDone))
        app.buttons[editorDone].tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: editorDone))
        revealContent(paste)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        clipboard.setItems([["public.png": image]], options: [.localOnly: true])
        XCTAssertTrue(clipboard.hasImages)
        XCTAssertFalse(clipboard.hasStrings)
        paste.coordinate(withNormalizedOffset: pastePoint).tap()
        XCTAssertEqual(editor.value as? String, "Bananas")
        XCTAssertTrue(review.isEnabled)
        capture("Image-only clipboard preserves manually entered grocery")

        clipboard.setItems([["public.utf8-plain-text": Data("Eggs\nRolled oats".utf8)]], options: [.localOnly: true])
        XCTAssertTrue(clipboard.hasStrings)
        paste.coordinate(withNormalizedOffset: pastePoint).tap()
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Eggs\nRolled oats"), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 8), .completed)
        capture("Pasted message before review")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        app.assertSelectedShoppingList(named: "Shopping list")
        app.renameSelectedPickup("Pickup")
        app.assertSelectedShoppingList(named: "Pickup")
        let grocery = element("quickGrocery.name")
        tap(grocery)
        grocery.typeText("Carrots")
        tap(app.buttons["quickGrocery.add"])
        let confirmation = element("quickGrocery.added")
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        XCTAssertEqual(confirmation.label, "Added Carrots to the list “Pickup”.")
        capture("Confirmation for a list actually named Pickup")
        tap(app.buttons["ledgerInStore"])
        tap(app.buttons["inStoreTripOptions"])
        tap(app.buttons["inStoreComparePacks"])
        let compare = app.navigationBars["Compare pack prices"]
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        capture("Pack comparison entered from the aisle")
        compare.buttons.firstMatch.tap()
        tap(app.navigationBars["List options"].buttons["Done"])
        XCTAssertTrue(app.navigationBars["Shop in store"].waitForExistence(timeout: 8))
    }

    func testOversizedNativePasteKeepsTheOriginalAndAcceptsASmallerList() {
        let original = Array(repeating: "2 wraps", count: 1_001).joined(separator: "\n")
        UIPasteboard.general.string = original
        launch(reset: true)
        tap(element("openPickupList"))
        tap(element("ledgerImport"))
        let paste = app.buttons["Paste list"]
        let editor = app.textViews["ledgerImportText"]
        let review = element("ledgerReviewImport")
        func pasteAndReview(_ text: String) {
            revealContent(paste)
            XCTAssertTrue(paste.isEnabled)
            paste.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).tap()
            let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: editor)
            XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 8), .completed)
            tap(review)
        }
        pasteAndReview(original)
        let feedback = app.staticTexts["ledgerImportSizeError"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 8), "An oversized source must stay in the editable list form")
        XCTAssertTrue(feedback.label.contains("nonblank items"), feedback.label)
        XCTAssertGreaterThan(feedback.frame.height, 0)
        XCTAssertTrue(app.frame.contains(feedback.frame), "The size limit should be visible when Review list is tapped")
        XCTAssertEqual(editor.value as? String, original)
        XCTAssertTrue(paste.isHittable && app.frame.contains(paste.frame))
        XCTAssertLessThanOrEqual(paste.frame.maxY, editor.frame.minY, "Replacing a long list must not require scrolling through its editor")
        XCTAssertFalse(element("ledgerCommitImport").exists)

        tap(app.navigationBars["Add groceries"].buttons["Close"])
        tap(element("ledgerImport"))
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, original, "Reopening the private draft should restore every pasted line")
        tap(review)
        XCTAssertTrue(feedback.waitForExistence(timeout: 8))
        UIPasteboard.general.string = "3 pears"
        pasteAndReview("3 pears")
        XCTAssertFalse(feedback.exists)
        tap(element("ledgerCommitImport"))
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-"))
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.firstMatch.label, "Inspect pears")
        let identity = items.firstMatch.identifier
        restart()
        shopRoot()
        tap(element("openPickupList"))
        XCTAssertTrue(element(identity).waitForExistence(timeout: 8))
        XCTAssertEqual(items.count, 1)
    }

    func testLargeTextKeepsLongNativePasteEditableAndReviewReachable() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ReleaseLedger500", withExtension: "txt"))
        let fixture = try String(contentsOf: url, encoding: .utf8)
        let sourceLines = fixture.split(separator: "\n")
        XCTAssertEqual(sourceLines.count, 500)
        UIPasteboard.general.string = fixture

        launch(reset: true, largestText: true)
        tap(element("openPickupList"))
        tap(element("ledgerImport"))
        let navigation = app.navigationBars["Add groceries"]
        XCTAssertTrue(navigation.waitForExistence(timeout: 8))

        let editor = app.textViews["ledgerImportText"]
        revealContent(editor)
        let initialHeight = editor.frame.height
        XCTAssertGreaterThan(initialHeight, 0)
        let paste = app.buttons["Paste list"]
        revealContent(paste, initiallyUpward: false)
        XCTAssertTrue(paste.isEnabled)
        // At the largest text size the Form can remove the editor from its
        // accessibility tree while Paste is visible. Measure the visible row.
        let pasteY = paste.frame.midY
        let review = app.buttons["ledgerReviewImport"]
        XCTAssertFalse(review.isEnabled)
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: review)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        XCTAssertEqual(paste.frame.midY, pasteY, accuracy: 1, "Native Paste must preserve the scroll position")

        // Bring the editor back to its original height before reading its contents.
        for _ in 0..<4 {
            if editor.exists && abs(editor.frame.height - initialHeight) <= 1 { break }
            app.scrollForm(in: scrollableArea(), upward: true, besideFields: true)
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, fixture, "Native Paste must preserve all 500 lines")
        XCTAssertEqual(editor.frame.height, initialHeight, accuracy: 1, "The populated editor must retain its full height")
        XCTAssertLessThan(editor.frame.height, app.windows.firstMatch.frame.height / 2)

        let keyboard = app.keyboards.firstMatch
        func focusPastedEditor() {
            let form = app.collectionViews["ledgerImportForm"]
            for attempt in 0...3 {
                guard navigation.exists, form.exists else {
                    XCTFail("Add groceries must remain open while focusing the pasted editor")
                    return
                }
                let viewport = form.frame.intersection(app.windows.firstMatch.frame)
                let top = max(viewport.minY, navigation.frame.maxY, review.frame.maxY)
                let bottom = keyboard.exists ? min(viewport.maxY, keyboard.frame.minY) : viewport.maxY
                let content = CGRect(x: viewport.minX, y: top, width: viewport.width, height: max(0, bottom - top))
                    .insetBy(dx: 4, dy: 4)
                if editor.exists && editor.isHittable {
                    // Tap text within the visible form viewport, below the pinned action.
                    let visibleEditor = editor.frame.intersection(content)
                    if visibleEditor.width >= 12 && visibleEditor.height >= 12 {
                        let bounds = app.frame
                        app.coordinate(withNormalizedOffset: .zero).withOffset(
                            CGVector(dx: visibleEditor.midX - bounds.minX, dy: visibleEditor.midY - bounds.minY)
                        ).tap()
                        return
                    }
                }
                guard attempt < 3, content.height >= 100 else { break }
                // The editor follows Paste. Drag beside the text to scroll the
                // form down to it without moving the insertion point.
                app.scrollForm(in: content, upward: true, besideFields: true)
            }
            XCTFail("Pasted editor text must have an unobscured focus tap point in Add groceries")
        }
        focusPastedEditor()
        if !keyboard.waitForExistence(timeout: 2) { focusPastedEditor() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Tapping inside the pasted editor must open the keyboard")
        app.typeText("x")
        XCTAssertEqual((editor.value as? String)?.count, fixture.count + 1, "The pasted list must remain editable")
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(review.isEnabled && review.isHittable, "Review must be available while editing the pasted list")
        XCTAssertGreaterThanOrEqual(review.frame.minY, navigation.frame.maxY)
        XCTAssertLessThanOrEqual(review.frame.maxY, keyboard.frame.minY)
        capture("S02-review-visible-while-editing-native-paste")
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "Done", timeout: 5), "Done must dismiss the editor keyboard")
        XCTAssertTrue(editor.value as? String == fixture, "Editing and Done must preserve the original paste after undoing the edit")
        capture("S02-500-line-native-paste-at-largest-text")

        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(review.isEnabled)
        XCTAssertGreaterThanOrEqual(review.frame.minY, navigation.frame.maxY)
        XCTAssertLessThanOrEqual(review.frame.maxY, app.windows.firstMatch.frame.maxY)
        let point = CGPoint(x: review.frame.midX, y: review.frame.midY)
        capture("S02-review-action-reachable-at-largest-text")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY)).tap()
        let editPrefix = "ledgerImportEdit-"
        let importForm = app.collectionViews["ledgerImportForm"]
        let firstEdit = importForm.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", editPrefix)).firstMatch
        XCTAssertTrue(firstEdit.waitForExistence(timeout: 8))
        // Scrolling can change which preview row is first in the Form's accessibility tree.
        let editID = firstEdit.identifier
        let edit = importForm.buttons[editID]
        let rowNumber = try XCTUnwrap(Int(editID.dropFirst(editPrefix.count)))
        XCTAssertTrue((1...sourceLines.count).contains(rowNumber))
        let originalLine = sourceLines[rowNumber - 1]
        let originalAmount = String(try XCTUnwrap(originalLine.split(separator: " ").first))
        XCTAssertFalse(editor.exists)
        let commitActions = app.buttons.matching(identifier: "ledgerCommitImport")
        let commit = commitActions.firstMatch
        XCTAssertTrue(commit.waitForExistence(timeout: 5), "The reviewed-list action must be present without scrolling through 500 preview rows")
        XCTAssertEqual(commitActions.count, 1, "Review must have one confirmation action")
        XCTAssertTrue(commit.isHittable && commit.isEnabled, "A complete distinct-line preview must be confirmable from the current viewport")
        XCTAssertGreaterThanOrEqual(commit.frame.minY, navigation.frame.maxY)
        XCTAssertLessThanOrEqual(commit.frame.maxY, app.windows.firstMatch.frame.maxY)
        XCTAssertGreaterThanOrEqual(commit.frame.height, 44)
        capture("S02-editable-staged-preview-at-largest-text")
        revealContent(edit, above: commit)
        edit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Edit item"].waitForExistence(timeout: 8))
        let sourceWording = app.staticTexts["ledgerImportOriginal-\(rowNumber)"]
        revealContent(sourceWording)
        XCTAssertEqual(sourceWording.label, "Original wording: \(originalLine)")
        let amount = app.textFields["ledgerImportAmount-\(rowNumber)"]
        revealContent(amount)
        XCTAssertEqual(amount.value as? String, originalAmount)
        tap(amount)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(amount.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThanOrEqual(amount.frame.maxY, keyboard.frame.minY)
        app.typeText(originalAmount)
        XCTAssertEqual(amount.value as? String, originalAmount + originalAmount)
        let fieldDone = "ledgerImport.lineKeyboardDone"
        tap(app.buttons[fieldDone])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: fieldDone))
        tap(app.buttons["ledgerImportApplyLine"])
        XCTAssertTrue(commit.wait(for: \.isHittable, toEqual: true, timeout: 5) && commit.isEnabled)
        commit.tap()
        XCTAssertTrue(navigation.waitForNonExistence(timeout: 20), "Adding the edited list must finish the review")
        app.assertSelectedShoppingList(named: "Shopping list")
        let searchButton = app.buttons["ledgerToggleSearch"]
        XCTAssertTrue(searchButton.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(searchButton.label, "Search active items")
        XCTAssertEqual(app.staticTexts["ledger.outstandingCount"].label, "500 to buy")

        app.terminate()
        launch(reset: false, largestText: true)
        if !app.navigationBars["Shopping list"].waitForExistence(timeout: 3) { tap(element("openPickupList")) }
        app.assertSelectedShoppingList(named: "Shopping list")
        XCTAssertTrue(searchButton.wait(for: \.isHittable, toEqual: true, timeout: 8))
        searchButton.tap()
        let search = app.textFields["ledgerSearch"]
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(search.label, "Search active items")
        XCTAssertEqual(searchButton.label, "Close search")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "Opening Search must focus the field")
        let editedName = String(try XCTUnwrap(originalLine.split(separator: " ", maxSplits: 1).last))
        let uniqueToken = String(try XCTUnwrap(editedName.split(separator: " ").last))
        search.typeText(uniqueToken + "\n")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "Return must dismiss the search keyboard before revealing the saved grocery")
        let saved = app.fullListGrocery(labeled: "Inspect " + editedName)
        revealContent(saved)
        XCTAssertEqual(saved.value as? String, originalAmount + originalAmount + " items")
        capture("S02-cold-reopened-edited-grocery")

        tap(app.buttons["ledgerClearSearch"])
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        search.typeText("zzzznoresult\n")
        let noResults = app.staticTexts["No active items match your search."]
        XCTAssertTrue(noResults.waitForExistence(timeout: 8))
        searchButton.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(noResults.waitForNonExistence(timeout: 5))
        XCTAssertEqual(searchButton.label, "Search active items")
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        revealContent(app.collectionViews.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-")).firstMatch)
    }

    func testDinnerOnlyCapAndCancelledSlotChangeSurviveRelaunch() {
        launch(reset: true)
        shopRoot(); tap(element("openPickupList"))
        app.createEmptyShoppingList { tap($0) }
        let details = element("ledgerFacts")
        func openDetails() {
            revealContent(details); details.tap()
            XCTAssertTrue(app.navigationBars["Describe this pickup"].waitForExistence(timeout: 5))
        }
        openDetails()
        let slot = app.switches["Set a pickup date and time"]
        enableSwitch("Set a pickup date and time")
        fill("35", into: "ledgerCap")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerFactsKeyboardDone"),
                      "Done must dismiss the decimal keyboard and its input bar")
        XCTAssertEqual(app.textFields["ledgerCap"].value as? String, "35")
        choose("What the cap covers", value: "Dinners only")
        tap(element("ledgerReviewFacts"))
        assertText("$35.00 · Dinners only")
        assertText("Fees: Unknown")
        tap(element("ledgerCommitFacts"))
        XCTAssertTrue(app.navigationBars["Describe this pickup"].waitForNonExistence(timeout: 8))
        revealContent(details)
        XCTAssertTrue(details.label.contains("$35.00 · Dinners only"))
        let savedLabel = details.label
        XCTAssertFalse(savedLabel.contains("Date not set"))

        openDetails()
        revealContent(slot)
        XCTAssertEqual(slot.value as? String, "1")
        slot.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(slot.value as? String, "0")
        tap(element("ledgerReviewFacts"))
        assertText("Date not set")
        tap(app.navigationBars["Describe this pickup"].buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Describe this pickup"].waitForNonExistence(timeout: 8))
        revealContent(details)
        XCTAssertEqual(details.label, savedLabel)
        restart()
        shopRoot(); tap(element("openPickupList"))
        revealContent(details)
        XCTAssertEqual(details.label, savedLabel)
        openDetails()
        XCTAssertEqual(slot.value as? String, "1")
        let cap = app.textFields["ledgerCap"]
        revealContent(cap)
        XCTAssertEqual(cap.value as? String, "35")
        capture("S03-saved-dinner-cap-and-cancelled-slot-after-relaunch")
    }

    func testChangedPickupTermsKeepEarlierFeesAndPreviewUnderTheirOriginalBranch() {
        launchRetailerHistoryWalk()
        tap(element("openPickupList"))
        app.createEmptyShoppingList { tap($0) }
        func openFacts() {
            tap(element("ledgerFacts"))
            XCTAssertTrue(app.navigationBars["Describe this pickup"].waitForExistence(timeout: 5))
        }
        func saveFacts() {
            tap(element("ledgerCommitFacts"))
            XCTAssertTrue(app.navigationBars["Describe this pickup"].waitForNonExistence(timeout: 8))
        }
        let doneID = "ledgerFactsKeyboardDone"
        let done = app.buttons[doneID]
        func reviewWhileEditing() {
            // Review resigns the field itself, without an extra keyboard transition.
            let review = element("ledgerReviewFacts")
            revealContent(review, above: done)
            tap(review)
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        }
        func enterFact(_ id: String, _ value: String) {
            // Captions and inputs can have the same name. Scroll beside the
            // inputs, keeping each tap above the keyboard accessory.
            let editors = [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue]
            let field = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier == %@ AND elementType IN %@", id, editors)).element
            revealContent(field, above: done)
            field.tap()
            let ready = id == "ledgerBranch" ? firstKeyboardReady(doneID: doneID)
                : app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5)
            guard ready else {
                return XCTFail("The keyboard did not settle for " + id)
            }
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
        openFacts()
        // Record the branch before attaching pricing evidence. Stay in the
        // editor until Review so a Done transition cannot interrupt entry.
        enterFact("ledgerBranch", "West Market")
        enterFact("Known fees (USD, unknown if blank)", "2.40")
        enableSwitch("Record a retailer preview", above: done)
        enterFact("Retailer total (USD, unknown if blank)", "37.20")
        enterFact("ledgerRetailerPreviewSource", "West retailer page")
        reviewWhileEditing()
        assertText("Retailer preview: $37.20")
        assertText("West retailer page")
        saveFacts()

        openFacts()
        replaceRetailerField(element("ledgerBranch"), with: "East Market", finish: false)
        reviewWhileEditing()
        assertText("West Market"); assertText("Retailer preview: $37.20")
        assertText("East Market"); assertText("Fees: Unknown")
        saveFacts()
        restart()
        shopRoot(); tap(element("openPickupList")); openFacts()
        let branch = element("ledgerBranch")
        revealContent(branch)
        XCTAssertEqual(branch.value as? String, "East Market")
        let activePreview = app.switches["Record a retailer preview"]
        revealContent(activePreview)
        XCTAssertEqual(activePreview.value as? String, "0")
        openHistoryDisclosure("ledger.earlierRetailerEvidence", label: "Earlier retailer evidence")
        assertText("West Market"); assertText("Fees: $2.40")
        assertText("West retailer page"); assertText("Retailer preview: $37.20")
        capture("S03-earlier-retailer-evidence-after-branch-change")
    }

    func testAuthorizationHoldIsOptionalAndSeparateFromCheckoutCap() {
        launch(reset: true)
        shopRoot(); tap(element("openPickupList"))
        tap(element("ledgerImport")); fill("2 wraps", into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        let apply = app.buttons["checkoutReview.save"]
        revealContent(apply)
        apply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let checkout = app.buttons["Review whole checkout"]
        XCTAssertTrue(checkout.waitForExistence(timeout: 8), "Applying the reviewed copy should open the pickup")
        tap(checkout)
        let done = app.buttons["pickup.checkout.keyboardDone"]
        enterCheckoutTerms([("Store", "Family market"), ("Branch", "Main branch"),
                            ("Pickup or delivery slot", "Tuesday 5 PM"), ("Source of these prices", "Retailer quote"),
                            ("Spending cap (USD)", "38")], above: done)
        XCTAssertTrue(done.waitForExistence(timeout: 3) && done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        enableSwitch("Retailer total already includes all charges")
        fill("30", into: "Inclusive total")
        tap(app.buttons["Save and evaluate checkout"])
        let capResult = "Within this scope’s cap · room remaining $8.00"
        assertText(capResult)

        let option = "Compare an authorization hold"
        let compareHold = app.switches[option]
        let holdLabel = "Retailer-displayed hold (USD)"
        let fundsLabel = "Available funds (private, this screen only)"
        let hold = app.textFields[holdLabel]
        let funds = app.textFields[fundsLabel]
        reveal(compareHold)
        XCTAssertEqual(compareHold.value as? String, "0")
        XCTAssertFalse(hold.exists)
        XCTAssertFalse(funds.exists)
        enableSwitch(option)
        fill("40", into: fundsLabel)
        assertText("Hold comparison unresolved")
        fill("45", into: holdLabel)
        assertText("Hold less available funds: $5.00")
        XCTAssertEqual(hold.value as? String, "45")
        XCTAssertEqual(funds.value as? String, "40")
        capture("S05-reviewed-hold-and-available-funds")
        assertText(capResult)

        reveal(compareHold)
        compareHold.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(compareHold.value as? String, "0")
        XCTAssertFalse(hold.exists)
        XCTAssertFalse(funds.exists)
        enableSwitch(option)
        reveal(funds)
        XCTAssertEqual(funds.value as? String, funds.placeholderValue)
        reveal(hold)
        XCTAssertEqual(hold.value as? String, hold.placeholderValue)
        assertText("Hold comparison unresolved")
        backOnce(from: "Whole checkout", to: "Pickup")
        tap(app.buttons["Review whole checkout"])
        reveal(compareHold)
        XCTAssertEqual(compareHold.value as? String, "0")
        assertText(capResult)
    }

    func testCheckoutRequiresFreshBranchPricingAndPreservesEarlierInclusiveQuote() {
        launchRetailerHistoryWalk()
        shopRoot(); tap(element("openPickupList"))
        tap(element("ledgerImport")); fill("2 wraps", into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        tap(app.buttons["checkoutReview.save"]); tap(app.buttons["Review whole checkout"])
        let done = app.buttons["pickup.checkout.keyboardDone"]
        enterCheckoutTerms([("Store", "Market"), ("Branch", "West branch"),
                            ("Pickup or delivery slot", "Tuesday 5 PM")], above: done)
        replaceRetailerField(app.textFields["Source of these prices"], with: "West checkout", above: done)
        let save = app.buttons["Save and evaluate checkout"]
        func saveInclusiveTotal(_ total: String) {
            enableSwitch("Retailer total already includes all charges")
            let amount = app.textFields["Inclusive total"]
            revealContent(amount)
            XCTAssertEqual(amount.value as? String, amount.placeholderValue)
            amount.tap()
            amount.typeText(total)
            XCTAssertEqual(amount.value as? String, total)
            // Submit directly from the amount field, with Save clear of the keyboard.
            revealContent(save, above: done)
            save.tap()
        }
        saveInclusiveTotal("37.20")
        assertText("Saved checkout result")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone"))

        for _ in 0..<4 where !app.textFields["Branch"].isHittable { app.scrollForm(in: scrollableArea(), upward: false) }
        replaceRetailerField(app.textFields["Branch"], with: "East", above: done)
        revealContent(save)
        XCTAssertFalse(save.isEnabled)
        tap(app.buttons["Replace pricing after review"])
        tap(app.buttons["Start replacement pricing"])
        let source = app.textFields["Source of these prices"]
        for _ in 0..<4 where !source.isHittable { app.scrollForm(in: scrollableArea(), upward: false) }
        revealContent(source)
        XCTAssertEqual(source.value as? String, source.placeholderValue)
        fill("East checkout", into: "Source of these prices")
        saveInclusiveTotal("39.05")
        XCTAssertTrue(app.navigationBars["Review checkout changes"].waitForExistence(timeout: 5))
        assertText("Market · West branch"); assertText("West checkout"); assertText("$37.20")
        assertText("Market · East"); assertText("East checkout"); assertText("$39.05")
        tap(app.buttons["Save reviewed checkout"])
        XCTAssertTrue(app.navigationBars["Review checkout changes"].waitForNonExistence(timeout: 8))
        assertText("Saved checkout result"); assertText("$39.05")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone"))
        openHistoryDisclosure("checkout.earlierQuotes", label: "Earlier checkout quotes")
        assertText("Market · West branch"); assertText("West checkout"); assertText("$37.20")
        capture("S05-original-and-reviewed-replacement-checkout")
    }

    private func enterCheckoutTerms(_ terms: [(String, String)], above done: XCUIElement) {
        for (id, value) in terms {
            let field = app.textFields[id]
            revealContent(field, above: done)
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            if let old = field.value as? String, !old.isEmpty, old != field.placeholderValue {
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            app.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
    }

    private func enterWeighedPickup(knownTax: Bool) {
        launch(reset: true)
        shopRoot(); tap(element("openPickupList"))
        tap(element("ledgerImport")); fill("1 apples\n1 rice", into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        tap(app.buttons["checkoutReview.save"]); tap(app.buttons["Review whole checkout"])
        let done = app.buttons["pickup.checkout.keyboardDone"]
        let terms = [("Store", "Family market"), ("Branch", "Main branch"),
                     ("Pickup or delivery slot", "Tuesday 5 PM"), ("Source of these prices", "Retailer quote"),
                     ("Spending cap (USD)", "38")]
        let charges: [(String, String?)] = [("Price for rice", "34"), ("Fee below threshold or fixed fee", "0"),
                                            ("Eligible discount", "0"), ("Tax", knownTax ? "0" : nil),
                                            ("Deposits and other charges", "0")]
        // Move focus between checkout fields in Form order, then dismiss once.
        enterCheckoutTerms(terms, above: done)
        for (id, value) in charges {
            let field = app.textFields[id]
            revealContent(field, above: done)
            guard let value else {
                let displayed = field.value as? String ?? ""
                XCTAssertTrue(displayed.isEmpty || displayed == field.placeholderValue, "Tax should remain unknown: \(displayed)")
                continue
            }
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The field must have keyboard focus: \(id)")
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
        XCTAssertTrue(done.waitForExistence(timeout: 3) && done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        tap(app.buttons["Save and evaluate checkout"])
        let unknownApples = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Price for apples:")).firstMatch
        reveal(unknownApples)
        tap(element("checkout.weightReview"))
        tap(element("checkout.weightLine")); tap(app.buttons["apples"])
        func enterWeightTerms(rate: String, increment: String, replacing: Bool = false) {
            let done = app.buttons["Done"]
            let price = app.textFields["checkout.weightRate"]
            let step = app.textFields["checkout.weightIncrement"]
            revealContent(price, above: done)
            price.tap()
            if replacing {
                XCTAssertEqual(price.value as? String, "2")
                price.typeText(XCUIKeyboardKey.delete.rawValue)
            }
            // The live result can move the decimal pad. Enter the rate on its visible key.
            let digit = app.keyboards.firstMatch.keys[rate]
            XCTAssertTrue(digit.waitForExistence(timeout: 5) && digit.isHittable)
            digit.tap()
            XCTAssertEqual(price.value as? String, rate)
            revealContent(step, above: done)
            step.tap()
            if replacing {
                XCTAssertEqual(step.value as? String, "0.01")
                step.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
            }
            step.typeText(increment)
            XCTAssertEqual(step.value as? String, increment)
            XCTAssertTrue(done.isHittable)
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 5))
            XCTAssertEqual(price.value as? String, rate)
            XCTAssertEqual(step.value as? String, increment)
        }
        enterWeightTerms(rate: "2", increment: "0.01")
        if !knownTax {
            reveal(element("checkout.weightUnresolved"))
            XCTAssertFalse(element("checkout.maximumWeight").exists)
            XCTAssertFalse(element("checkout.maximumTotal").exists)
            capture("S05-unknown-tax-keeps-weight-conditional")
            return
        }
        let result = element("checkout.maximumWeight")
        reveal(result)
        XCTAssertTrue(result.label.contains("2 pounds") || (result.value as? String)?.contains("2 pounds") == true, result.debugDescription)
        for (id, amount) in [("checkout.maximumLineCharge", "$4.00"), ("checkout.maximumTotal", "$38.00")] {
            let row = element(id)
            reveal(row)
            XCTAssertTrue(row.label.contains(amount) || (row.value as? String)?.contains(amount) == true, row.debugDescription)
        }
        capture("S05-billed-weight-under-saved-cap")
        enterWeightTerms(rate: "3", increment: "1/3", replacing: true)
        reveal(result)
        XCTAssertTrue(result.label.contains("4/3 pounds") || (result.value as? String)?.contains("4/3 pounds") == true, result.debugDescription)
        for (id, amount) in [("checkout.maximumLineCharge", "$4.00"), ("checkout.maximumTotal", "$38.00")] {
            let row = element(id)
            reveal(row)
            XCTAssertTrue(row.label.contains(amount) || (row.value as? String)?.contains(amount) == true, row.debugDescription)
        }
        tap(app.navigationBars["Check price by weight"].buttons["Whole checkout"])
        XCTAssertTrue(app.navigationBars["Whole checkout"].waitForExistence(timeout: 5))
        let price = app.textFields["Price for apples"]
        // The basket's price fields are above the weight-review link we just left.
        for _ in 0..<8 {
            if price.exists && price.isHittable { break }
            app.scrollForm(in: scrollableArea(), upward: false)
        }
        XCTAssertTrue(price.exists && price.isHittable)
        XCTAssertTrue(price.value as? String == price.placeholderValue || price.value as? String == "", price.debugDescription)
    }

    func testFreeContextualRoutesKeepPrivateAndSharedWorkSeparate() throws {
        launch(reset: true)
        XCTAssertFalse(element("shop.familyInbox").exists)
        tap(app.tabBars.buttons["History"])
        XCTAssertFalse(element("records.managedViews").exists)
        shopRoot()
        tap(element("openPickupList"))
        tap(element("ledgerImport")); fill("2 wraps", into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        shopRoot(); tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"]); tap(app.buttons["checkoutReview.save"])
        tap(app.buttons["Review whole checkout"])
        tap(element("checkout.twoStoreQuotes"))
        XCTAssertTrue(app.navigationBars["Two store trips"].waitForExistence(timeout: 8))
        assertText("Same commitments at both stores")
        capture("Checkout-direct-two-store-quotes")
        backOnce(from: "Two store trips", to: "Whole checkout")
        let done = app.buttons["pickup.checkout.keyboardDone"]
        enterCheckoutTerms([("Store", "Family market"), ("Branch", "Main branch"),
                            ("Pickup or delivery slot", "Tuesday 5 PM"), ("Source of these prices", "Retailer preview")],
                           above: done)
        XCTAssertTrue(done.waitForExistence(timeout: 3) && done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        enableSwitch("Retailer total already includes all charges")
        fill("3.00", into: "Inclusive total")
        tap(app.buttons["Save and evaluate checkout"])
        backOnce(from: "Whole checkout", to: "Pickup")
        tap(app.buttons["Prepare retailer handoff"])
        tap(app.buttons["Freeze reviewed basket"]); tap(app.buttons["I placed this order"])
        backOnce(from: "Retailer handoff", to: "Pickup")
        tap(app.buttons["Tell the cook"])
        tap(element("cook.currentSharedView"))
        assertText("Your private cook note is not copied here")
        XCTAssertFalse(element("cook.openSharedComposer").exists)
        capture("Cook-distinct-private-copy-and-current-view")
        backOnce(from: "Current shared view", to: "Tell the cook")
        backOnce(from: "Tell the cook", to: "Pickup")
        tap(app.buttons["Start the next shop"])
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.buttons["Start the next shop"].waitForExistence(timeout: 8))
        tap(app.buttons["Start the next shop"])
        tap(app.buttons["Create fresh next-shop draft"])
        tap(element("nextShop.reuseDinner"))
        XCTAssertTrue(app.navigationBars["Dinner library"].waitForExistence(timeout: 10))
        assertText("Keep up to three favorite dinners on Free")
        assertText("No accepted dinners yet.")
        XCTAssertTrue(element("ledgerNewTemplate").exists)
        capture("Next-shop-direct-Free-dinner-library")
    }

    func testEnteredStoreQuotesKeepTripCostsSeparateAndAdoptOnlyReviewedSavedProof() {
        launch(reset: true)
        func assertCurrentPickupBranch() {
            let branch = app.staticTexts["quoteCurrentBranch"]
            for _ in 0..<24 {
                if branch.exists && branch.isHittable {
                    XCTAssertEqual(branch.label, "Current pickup branch: East branch")
                    return
                }
                // This header is in the first section. A lazy absent row is above
                // the reviewed result, so search toward the top rather than down.
                let upward: Bool
                if branch.exists && !branch.frame.isEmpty {
                    upward = branch.frame.midY > scrollableArea().midY
                } else {
                    upward = false
                }
                app.scrollForm(in: scrollableArea(), upward: upward)
            }
            XCTAssertTrue(branch.exists && branch.isHittable, "The adopted pickup branch must be visible")
            XCTAssertEqual(branch.label, "Current pickup branch: East branch")
        }
        tap(element("openPickupList"))
        tap(element("ledgerImport")); fill("2 wraps", into: "ledgerImportText", fieldType: .textView)
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        shopRoot(); tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"]); tap(app.buttons["checkoutReview.save"])
        tap(app.buttons["Review whole checkout"]); tap(element("checkout.twoStoreQuotes"))

        enterQuoteFields([("Commitment name", "Dinner and protected lunch"), ("Required portions", "3")])
        func enterStore(_ slot: String, name: String, branch: String, items: String, total: String, terms: String, cash: String?, minutes: String) {
            let prefix = "quote." + slot + "."
            enterQuoteFields([
                (prefix + "label", name), (prefix + "storeID", name), (prefix + "branch", branch),
                (prefix + "source", "Customer entered quote"), (prefix + "itemSubtotal", items),
                (prefix + "eligibilityTerms", terms), (prefix + "total", total)
            ])
            enableSwitch(prefix + "allChargesIncluded", nativeThumb: true)
            enableSwitch(prefix + "quantitiesMatched")
            enableSwitch(prefix + "singleStore")
            enableSwitch(prefix + "eligibility")
            tap(element(prefix + "purchaseMinimum"))
            if slot == "second" {
                tap(app.buttons["Minimum applies"])
                enterQuoteFields([(prefix + "minimumAmount", "30"), (prefix + "eligibleSubtotal", "32")])
            } else { tap(app.buttons["No purchase minimum"]) }
            tap(element(prefix + "availability")); tap(app.buttons["Reviewed available"])
            var tripFields: [(String, String)] = []
            if let cash { tripFields.append((prefix + "tripCash", cash)) }
            tripFields.append((prefix + "extraMinutes", minutes))
            enterQuoteFields(tripFields)
            if slot == "first" { enableSwitch(prefix + "alreadyPlanned") }
        }
        enterStore("first",name: "Market A",branch: "North branch",items: "36",total: "38",terms: "Pickup price",cash: "0",minutes: "0")
        enterStore("second",name: "Market B",branch: "East branch",items: "32",total: "35",terms: "Card price",cash: nil,minutes: "18")
        tapQuoteRow("Review two complete trips")
        assertText("Second trip cash break-even: $3.00")
        assertText("Total trip cash is unresolved")
        XCTAssertFalse(app.buttons["Preview using Market B"].exists)
        capture("S27-unknown-trip-break-even")

        let edit = app.buttons["quoteEditReviewed"]
        tap(edit)
        XCTAssertFalse(edit.exists)
        let cashField = app.textFields["quote.second.tripCash"]
        for _ in 0..<6 {
            if cashField.exists && cashField.isHittable { break }
            app.collectionViews.firstMatch.swipeUp(velocity: .fast)
        }
        fillQuote("4",into: "quote.second.tripCash")
        tapQuoteRow("Review two complete trips")
        let first = element("quoteFirstResult"), second = element("quoteSecondResult")
        reveal(first)
        for part in ["North branch","Pickup price","Items before fees and discounts: $36.00","Checkout: $38.00","Incremental trip cash: $0.00","Checkout plus incremental trip cash: $38.00"] { XCTAssertTrue(first.label.contains(part),first.label) }
        reveal(second)
        let reviewedSecondStore = second.label
        for part in ["East branch","Store slot:","Card price","Items before fees and discounts: $32.00","Checkout: $35.00","Incremental trip cash: $4.00","Checkout plus incremental trip cash: $39.00"] { XCTAssertTrue(second.label.contains(part),second.label) }
        assertText("Items before fees and discounts, second minus first: -$4.00")
        assertText("Checkout change, second minus first: -$3.00")
        assertText("Checkout plus trip cash, second minus first: $1.00")
        assertText("Extra minutes change: 18")
        capture("S27-complete-store-differences")
        XCTAssertFalse(app.buttons["Preview using Market B"].exists)
        tapQuoteRow("Save reviewed comparison")
        tapQuoteRow("Preview using Market B")
        assertText("East branch")
        let adoptedSlot = app.staticTexts["quoteAdoptionSlot"]
        reveal(adoptedSlot)
        let adoptedSlotLabel = adoptedSlot.label
        XCTAssertTrue(adoptedSlotLabel.hasPrefix("Store slot: ") && reviewedSecondStore.contains(adoptedSlotLabel), adoptedSlotLabel)
        tap(app.buttons["dinnerCancelPreview"])
        XCTAssertFalse(app.staticTexts["Current pickup branch: East branch"].exists)
        tapQuoteRow("Preview using Market B"); tap(app.buttons["dinnerApply"])
        assertCurrentPickupBranch()
        assertText("This saved comparison uses an earlier pickup revision.")
        let adoptAgain = app.buttons["Preview using Market B"]
        reveal(adoptAgain); XCTAssertFalse(adoptAgain.isEnabled)
        restart(); tap(app.tabBars.buttons["Dinners"]); tap(app.buttons["Compare two store trips"])
        assertCurrentPickupBranch()
        tap(app.buttons["Market A and Market B"])
        assertText("This saved comparison uses an earlier pickup revision.")
        capture("S27-reopened-adopted-branch-and-dated-comparison")
        tap(app.buttons["quoteEditReviewed"])
        let restoredName = app.textFields["Commitment name"]
        // Commitment fields precede the store sections at the retained offset.
        revealContent(restoredName, initiallyUpward: false)
        XCTAssertEqual(restoredName.value as? String, "Dinner and protected lunch")
        XCTAssertEqual(app.textFields["Required portions"].value as? String, "3")
        let corrected = app.textFields["quote.second.eligibilityTerms"]
        tap(corrected)
        XCTAssertEqual(corrected.value as? String, "Card price")
        // A center tap can put the caret between the two words. After
        // focus, tap the empty end of this short, single-line field.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        corrected.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.typeText(" with membership")
        XCTAssertEqual(corrected.value as? String, "Card price with membership")
        tap(app.buttons["quoteKeyboardDone"])
        tapQuoteRow("Review two complete trips")
        reveal(second)
        XCTAssertEqual(second.label, reviewedSecondStore.replacingOccurrences(of: "Card price", with: "Card price with membership"))
        assertText("Checkout plus trip cash, second minus first: $1.00")
        XCTAssertFalse(app.buttons["Preview using Market B"].exists)
        tapQuoteRow("Save reviewed comparison")
        let revisedAdoption = app.buttons["Preview using Market B"]
        reveal(revisedAdoption); XCTAssertTrue(revisedAdoption.isEnabled)
        restart(); tap(app.tabBars.buttons["Dinners"]); tap(app.buttons["Compare two store trips"])
        tap(app.buttons["Market A and Market B · comparison 1"])
        reveal(second); XCTAssertEqual(second.label, reviewedSecondStore)
        assertText("This saved comparison uses an earlier pickup revision.")
        capture("S27-original-observations-survive-corrected-comparison")
    }

    func testMissingStorePricesAndAvailabilityRemainConditionalAfterSaving() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"]); tap(element("dinnerStartPickup"))
        fill("Unpriced pickup",into: "ledgerShopName"); tap(element("ledgerCreateShop"))
        tap(app.buttons["Compare two store trips"])
        enterQuoteFields([("Commitment name", "Two dinners"), ("Required portions", "2")])
        for (slot,name) in [("first","A"),("second","B")] {
            let prefix = "quote." + slot + "."
            enterQuoteFields([
                (prefix + "label", name), (prefix + "storeID", name),
                (prefix + "branch", "Main"), (prefix + "source", "Shopper note")
            ])
            enableSwitch(prefix + "quantitiesMatched", nativeThumb: slot == "second")
            enableSwitch(prefix + "singleStore")
        }
        tapQuoteRow("Review two complete trips")
        assertText("Checkout change, second minus first: Unresolved")
        assertText("Required product availability is unknown or unavailable")
        assertText("Checkout terms are incomplete")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Second trip cash break-even:")).firstMatch.exists)
        tapQuoteRow("Save reviewed comparison")
        let adopt = app.buttons["Preview using B"]
        reveal(adopt)
        XCTAssertFalse(adopt.isEnabled)
        capture("S27-saved-unknown-availability-and-prices")
    }

    private func tapQuoteRow(_ id: String) {
        let row = app.buttons[id]
        let table = app.collectionViews.firstMatch
        let bounds = app.frame
        let top = bounds.minY + 85
        let tab = app.tabBars.buttons["Shop"]
        let bottom = tab.exists ? min(bounds.maxY,tab.frame.minY) - 4 : bounds.maxY - 8
        let viewport = CGRect(x: bounds.minX,y: top,width: bounds.width,height: bottom - top)
        for attempt in 0..<20 {
            if row.exists {
                let rect = row.frame
                if !rect.isEmpty && viewport.contains(CGPoint(x: rect.midX, y: rect.midY)) && row.isHittable { row.tap(); return }
                if !rect.isEmpty && rect.midY < viewport.minY { table.swipeDown(); continue }
            }
            if attempt < 14 { table.swipeUp() } else { table.swipeDown() }
        }
        XCTFail("Quote action did not scroll above the tab bar: " + id)
    }
    private func fillQuote(_ text: String, into id: String) {
        enterQuoteFields([(id, text)])
    }

    /// Move directly between observations, then end editing to review the group.
    private func enterQuoteFields(_ fields: [(String, String)]) {
        let done = app.buttons["quoteKeyboardDone"]
        for (id, value) in fields {
            let field = app.textFields[id]
            revealContent(field, above: done)
            field.tap()
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
        XCTAssertTrue(done.waitForExistence(timeout: 3) && done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
    }

    private func launch(reset: Bool, largestText: Bool = false) {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        if largestText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let shop = app.tabBars.buttons["Shop"]
        XCTAssertTrue(shop.waitForExistence(timeout: 15))
        if reset { tap(shop) }
    }
    private func restart() { app.terminate(); launch(reset: false) }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tap(_ target: XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable, target.debugDescription); target.tap() }
    private func enableSwitch(_ label: String, nativeThumb: Bool = false, above inputBar: XCUIElement? = nil,
                              within form: XCUIElement? = nil) {
        let control = app.switches[label]
        let native = control.switches.firstMatch
        let offThumb = CGVector(dx: 0.25, dy: 0.5)
        if nativeThumb {
            revealContent(native, above: inputBar, within: form, tapOffset: offThumb)
        } else {
            revealContent(control, above: inputBar, within: form)
        }
        if label == "quote.first.allChargesIncluded" {
            captureQuoteSwitchBoundary(control, native: native, offset: offThumb, phase: "before-tap")
        }
        if nativeThumb {
            XCTAssertEqual(control.switches.count, 1, "Expected one native switch inside the quote row")
            let coordinate = native.coordinate(withNormalizedOffset: offThumb)
            XCTAssertTrue(control.isEnabled && control.isHittable && native.isEnabled && native.isHittable)
            XCTAssertTrue(scrollableArea().contains(coordinate.screenPoint), "The native thumb must be inside visible content")
            if native.value as? String == "0" { coordinate.tap() }
        } else if control.value as? String == "0" {
            // The accessibility frame includes the Form label. Tap the trailing switch itself.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        if label == "quote.first.allChargesIncluded" {
            captureQuoteSwitchBoundary(control, native: native, offset: offThumb, phase: "after-tap-before-assertion")
        }
        if nativeThumb { XCTAssertEqual(native.value as? String, "1", label) }
        XCTAssertEqual(control.value as? String, "1", "The reviewed switch must be on: \(label)")
    }
    /// Bounded read-only observation for the original synthetic S27 journey.
    /// The recorded point is the frame-derived intended point, not proof of delivered touch coordinates.
    private func captureQuoteSwitchBoundary(_ control: XCUIElement, native: XCUIElement, offset: CGVector, phase: String) {
        let started = ProcessInfo.processInfo.systemUptime
        func rect(_ value: CGRect) -> [Double] {
            [Double(value.minX), Double(value.minY), Double(value.width), Double(value.height)]
        }
        func state(_ element: XCUIElement) -> [String: Any] {
            guard element.exists else { return ["exists": false] }
            return ["exists": true, "frame": rect(element.frame), "enabled": element.isEnabled,
                    "hittable": element.isHittable, "value": element.value as? String ?? "<non-string>"]
        }
        let nativeFrame = native.frame
        var record: [String: Any] = [
            "schema": 2, "phase": phase, "wallTime": Date().timeIntervalSince1970,
            "startUptime": started,
            "control": state(control), "nativeFrame": rect(nativeFrame), "applicationFrame": rect(app.frame),
            "navigation": state(app.navigationBars.firstMatch), "tabs": state(app.tabBars.firstMatch),
            "keyboard": state(app.keyboards.firstMatch), "done": state(app.buttons["quoteKeyboardDone"]),
            "intendedNormalizedPoint": [Double(offset.dx), Double(offset.dy)],
            "intendedFrameDerivedPoint": [Double(nativeFrame.minX + nativeFrame.width * offset.dx),
                                          Double(nativeFrame.minY + nativeFrame.height * offset.dy)]
        ]
        record["endUptime"] = ProcessInfo.processInfo.systemUptime
        let json = (try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"observationSerializationFailed\":true}"
        let details = XCTAttachment(string: json)
        details.name = "S27-quote-switch-" + phase + "-public-state"
        details.lifetime = .keepAlways; add(details)
        capture("S27-quote-switch-" + phase)
    }
    private func launchRetailerHistoryWalk() {
        if #unavailable(iOS 18) {
            // iOS 17 XCTest crashed fetching a field placeholder in its OSLog
            // high-volume callback. Scope the workaround to this walk's app process.
            app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        }
        launch(reset: true)
    }

    private func openHistoryDisclosure(_ id: String, label: String) {
        let header = app.buttons[id]
        revealContent(header)
        XCTAssertEqual(header.label, label)
        XCTAssertEqual(header.value as? String, "Collapsed")
        XCTAssertGreaterThanOrEqual(header.frame.height, 44)
        XCTAssertGreaterThan(header.frame.width, app.frame.width / 2)
        // Tap the label side. The whole header must activate, including on a small iPhone.
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertEqual(header.value as? String, "Expanded")
    }

    private func replaceRetailerField(_ field: XCUIElement, with text: String, above inputBar: XCUIElement? = nil, finish: Bool = true) {
        revealContent(field, above: inputBar)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // These short, single-line test values leave trailing whitespace. Position
        // the insertion point there after focus and keyboard layout have settled.
        let previous = field.value as? String ?? ""
        XCTAssertFalse(previous.isEmpty)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        // A focused empty field can expose its shortened placeholder as its AX value.
        let emptyPresentation = field.value as? String ?? ""
        XCTContext.runActivity(named: "Replace \(field.label) after deletion displayed \(String(reflecting: emptyPresentation))") { _ in
            app.typeText(text)
            XCTAssertEqual(field.value as? String, text)
        }
        guard finish else { return }
        let done = inputBar ?? app.buttons["Done"]
        if done.isHittable { done.tap() }
    }
    private func fill(_ text: String, into id: String, replacing: Bool = false, fieldType: XCUIElement.ElementType = .textField) {
        let field = app.descendants(matching: fieldType).matching(identifier: id).firstMatch
        revealContent(field)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "The field must have keyboard focus: \(id)")
        if replacing, let old = field.value as? String, old != field.placeholderValue { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        app.typeText(text)
        let done = app.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        if done.exists && done.isHittable { done.tap() }
    }
    private func revealContent(_ target: XCUIElement, above inputBar: XCUIElement? = nil, within form: XCUIElement? = nil,
                               initiallyUpward: Bool = true, tapOffset: CGVector? = nil) {
        for attempt in 0..<24 {
            // A sibling Done bar can receive a drag meant for the form. Measure
            // the current form after each focus change and confine both endpoints.
            let screenArea = scrollableArea()
            let area = form.map { screenArea.intersection($0.frame) } ?? screenArea
            guard !area.isEmpty else { return XCTFail("The form has no visible scroll area.") }
            if target.exists && !target.frame.isEmpty {
                let point = tapOffset.map { target.coordinate(withNormalizedOffset: $0).screenPoint }
                    ?? CGPoint(x: target.frame.midX, y: target.frame.midY)
                let bounds = app.frame
                let navigation = app.navigationBars.firstMatch
                let tabs = app.tabBars.firstMatch
                // Enumerate present keyboards: probing a missing firstMatch
                // stalled after Done in the hosted store-price journey.
                let keyboardTop = app.keyboards.allElementsBoundByIndex
                    .filter { $0.exists }.map { $0.frame.minY }.min() ?? bounds.maxY
                let top = navigation.exists ? navigation.frame.maxY : bounds.minY
                // The app's Done bar sits above the system keyboard and can cover
                // a text field that XCTest still considers hittable.
                let inputBarTop = inputBar.flatMap { $0.exists ? $0.frame.minY : nil } ?? bounds.maxY
                let bottom = min(tabs.exists ? tabs.frame.minY : bounds.maxY,
                                 keyboardTop, inputBarTop)
                let viewport = CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top))
                // A partly visible Form row can be hittable while its center is
                // behind the tab bar. Scroll its tap point into clear content.
                let clearContent = viewport.insetBy(dx: 0, dy: 4)
                let tapArea = tapOffset == nil && form == nil ? clearContent : clearContent.intersection(area)
                if tapArea.contains(point) && target.isHittable { return }
                app.scrollForm(in: area, upward: point.y > area.midY, besideFields: inputBar != nil)
            } else {
                app.scrollForm(in: area, upward: attempt < 16 ? initiallyUpward : !initiallyUpward,
                               besideFields: inputBar != nil)
            }
        }
        XCTFail("Content tap point is obscured: \(target.debugDescription)")
    }
    private func reveal(_ target: XCUIElement) {
        for attempt in 0..<24 {
            if target.exists && target.isHittable { return }
            let area = scrollableArea()
            let upward: Bool
            if target.exists && !target.frame.isEmpty {
                upward = target.frame.midY > area.midY
            } else { upward = attempt < 16 }
            app.scrollForm(in: scrollableArea(), upward: upward)
        }
        XCTAssertTrue(target.exists && target.isHittable, "Missing actionable UI element: \(target.debugDescription)")
    }
    private func scrollableArea() -> CGRect {
        let bounds = app.frame
        let keyboardTop = app.keyboards.allElementsBoundByIndex.filter { $0.exists }.map { $0.frame.minY }.min() ?? bounds.maxY
        // Navigation bar containers do not have an activation point during a sheet dismissal.
        let top = max(bounds.minY + 88, min(bounds.minY + 140, keyboardTop - 140))
        let bottom = min(bounds.maxY - 100, keyboardTop - 16)
        return CGRect(x: bounds.minX + 24, y: top, width: bounds.width - 48, height: max(80, bottom - top))
    }
    private func assertText(_ text: String) {
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        reveal(target); XCTAssertTrue(target.exists && target.isHittable, "Missing visible text: \(text)")
    }
    private func assertElementContains(_ id: String, _ text: String) {
        let target = element(id); reveal(target); XCTAssertTrue(target.label.contains(text), target.label)
    }
    private func choose(_ label: String, value: String) {
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
        tap(app.buttons[value])
    }
    private func dinnerRoot() { returnToVisibleAnchor(element("dinnerLibrary")) }
    private func shopRoot() {
        tap(app.tabBars.buttons["Shop"])
        returnToVisibleAnchor(element("newComparison"))
    }
    private func backOnce(from source: String, to destination: String) {
        let sourceBar = app.navigationBars[source]
        XCTAssertTrue(sourceBar.waitForExistence(timeout: 8))
        let destinationLabel = sourceBar.buttons[destination]
        let back = destinationLabel.exists ? destinationLabel : sourceBar.buttons["BackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertTrue(back.isHittable, back.debugDescription)
        back.tap()
        // Assert the navigation destination itself. An offscreen form button is
        // not an anchor: absence from the lazy tree must never pop another screen.
        XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 8))
    }
    private func returnToVisibleAnchor(_ target: XCUIElement) {
        for _ in 0..<8 {
            if target.exists {
                // A covered parent can still exist in the accessibility tree.
                // Scroll only to reveal it, and return only if it is actionable.
                for _ in 0..<2 {
                    if target.isHittable { return }
                    app.scrollForm(in: scrollableArea(), upward: true)
                }
                for _ in 0..<4 {
                    if target.isHittable { return }
                    app.scrollForm(in: scrollableArea(), upward: false)
                }
                if target.isHittable { return }
            }
            let leading = app.navigationBars.buttons.allElementsBoundByIndex.filter {
                $0.exists && $0.isHittable && $0.identifier != "settings" && $0.frame.midX < app.frame.midX
            }.sorted { $0.frame.minX < $1.frame.minX }
            guard let button = leading.first else {
                XCTFail("No visible back control while returning to \(target)")
                return
            }
            button.tap()
        }
        XCTAssertTrue(target.exists && target.isHittable, "Root or destination is not visible: \(target)")
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
