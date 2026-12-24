import UIKit
import XCTest

/// Real typed entry through the shipping screens. The DEBUG launch switch only
/// isolates/clears the test database; it does not prefill or seed comparisons.
@MainActor
final class RoomInTheCartUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0 { screenshot("Failure") }
        app.terminate()
    }

    func testQuickGrocerySpellingCanBeRestoredAndAddedAsTyped() {
        launch()
        let field = element("quickGrocery.name")
        let suggestion = app.buttons["quickGrocery.suggestSpelling"]
        tap(field)
        field.typeText("wggs")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestion.label, "Did you mean “eggs”?")
        XCTAssertEqual(field.value as? String, "wggs")
        tap(suggestion)
        XCTAssertEqual(field.value as? String, "eggs")
        tap(app.buttons["quickGrocery.restoreSpelling"])
        XCTAssertEqual(field.value as? String, "wggs")
        tap(app.buttons["quickGrocery.add"])
        let added = element("quickGrocery.added")
        XCTAssertTrue(added.waitForExistence(timeout: 8))
        XCTAssertTrue(added.label.contains("wggs"))
    }

    func testSpanishQuickGrocerySpellingRequiresChoosingTheSuggestion() {
        launch(language: "es", region: "MX")
        let field = element("quickGrocery.name")
        let suggestion = app.buttons["quickGrocery.suggestSpelling"]
        tap(field)
        field.typeText("huveos")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(suggestion.label, "¿Quisiste decir «huevos»?")
        XCTAssertEqual(field.value as? String, "huveos")
        tap(suggestion)
        XCTAssertEqual(app.buttons["quickGrocery.restoreSpelling"].label, "Restaurar «huveos»")
        tap(app.buttons["quickGrocery.add"])
        let added = element("quickGrocery.added")
        XCTAssertTrue(added.waitForExistence(timeout: 8))
        XCTAssertTrue(added.label.contains("huevos"))
    }

    func testMultilineBananasCanEditAmountBesideNameWithoutCheckingOrChangingLimes() {
        launch()
        tap(app.buttons["shop.addFirstList"])
        let editor = app.textViews["ledgerImportText"]
        tap(editor)
        editor.typeText("Bananas\nLimes")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        let banana = app.fullListGrocery(labeled: "Inspect Bananas")
        reveal(banana)
        let id = String(banana.identifier.dropFirst("ledgerInspect-".count))
        let edit = app.buttons["ledgerEditAmount-" + id]
        tap(edit)
        XCTAssertEqual(app.staticTexts["ledgerContributionName"].label, "Bananas")
        let field = app.textFields["Quantity (optional)"]
        tap(field)
        field.typeText("6")
        tap(app.buttons["ledgerSaveContributionChanges"])
        reveal(edit)
        XCTAssertTrue(edit.value as? String == "Bananas, 6 items", String(describing: edit.value))
        XCTAssertTrue(app.buttons["ledgerCheck-" + id].exists)
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect Limes").exists)
        tap(edit)
        tap(app.buttons["Cancel"])
        reveal(edit)
        XCTAssertEqual(edit.value as? String, "Bananas, 6 items")
    }

    func testLargeTextListStartsReviewAtFirstGroceryAndKeepsCheckoutBesideStoreMode() {
        launch(contentSize: .accessibilityExtraLarge)
        tap(app.buttons["shop.addFirstList"])
        let editor = app.textViews["ledgerImportText"]
        tap(editor)
        editor.typeText("2 wraps\n1 Milk\n3 Limes\n6 Eggs\n4 Tomatoes\n2 Pears")
        tap(app.buttons["ledgerReviewImport"])
        let first = app.buttons["ledgerImportEdit-1"]
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "The review should start at line one even if typing scrolled the form.")
        XCTAssertEqual(first.label, "Edit wraps")
        let confirm = app.buttons["ledgerCommitImport"]
        XCTAssertTrue(confirm.isHittable)
        screenshot("Shop - First of six groceries at large text")
        confirm.tap()
        let count = app.staticTexts["ledger.outstandingCount"]
        XCTAssertTrue(count.wait(for: \.label, toEqual: "6 to buy", timeout: 10))
        let store = app.buttons["ledgerInStore"]
        let checkout = app.buttons["ledger.reviewCheckout"]
        reveal(checkout)
        XCTAssertTrue(store.exists && store.isHittable && checkout.isHittable)
        XCTAssertLessThanOrEqual(store.frame.maxY, checkout.frame.minY)
        screenshot("Shop - Both trip options at large text")
        checkout.tap()
        XCTAssertTrue(app.navigationBars["Review checkout"].waitForExistence(timeout: 8))
        tap(app.buttons["ledger.closeCheckout"])
        XCTAssertTrue(store.waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, "6 to buy")
    }

    func testShopJumpsToAnOffscreenPickAndRetiresTheShortcutWhenItArrives() {
        launch(contentSize: .large)
        tap(app.buttons["shop.addFirstList"])
        let editor = app.textViews["ledgerImportText"]
        tap(editor)
        editor.typeText("2 Apples\nPears\nLimes\nMilk\nCarrots\nTomatoes\nEggs\nBread\nBananas\nRice\nBeans\nTea\nCoffee\nPasta")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        let store = app.buttons["ledgerInStore"]
        XCTAssertTrue(store.waitForExistence(timeout: 10))
        tap(store)
        let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                     "inStoreCheck-", "Check Apples")).firstMatch
        XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let id = String(check.identifier.dropFirst("inStoreCheck-".count))
        let price = app.buttons["inStorePrice-" + id]
        let jump = app.buttons["inStore.jumpToBasket"]
        let undo = app.buttons["inStoreUndo"]
        check.tap()
        XCTAssertTrue(jump.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(price.exists && price.isHittable)
        XCTAssertTrue(undo.isHittable)
        XCTAssertTrue(undo.label.contains("Apples"))
        screenshot("Shop - Offscreen apples in a long list")
        jump.tap()
        XCTAssertTrue(price.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
        XCTAssertEqual(price.label, "Enter price for Apples")
        XCTAssertLessThanOrEqual(price.frame.maxY, app.staticTexts["inStoreSubtotal"].frame.minY)
        screenshot("Shop - Jump lands on the picked apples")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        XCTAssertFalse(jump.exists)
        XCTAssertFalse(price.exists)
        reveal(check)
        XCTAssertTrue(check.isHittable)
    }

    func testShopBreakfastListShowsTheGroceriesAndKeepsTheVisibleNoteThroughUndo() {
        launch()
        tap(app.buttons["shop.addFirstList"])
        let editor = app.textViews["ledgerImportText"]
        tap(editor)
        editor.typeText("Pears\n6 Eggs\nToast")
        screenshot("Shop - Type three groceries")
        tap(app.buttons["ledgerReviewImport"])
        let confirm = app.buttons["ledgerCommitImport"]
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 8))
        screenshot("Shop - Review three groceries")
        tap(confirm)
        XCTAssertTrue(app.staticTexts["ledger.outstandingCount"].wait(for: \.label, toEqual: "3 to buy", timeout: 10))
        let pears = app.fullListGrocery(labeled: "Inspect Pears")
        let eggs = app.fullListGrocery(labeled: "Inspect Eggs")
        if app.frame.height >= 812 && app.frame.width >= 375 {
            let tabs = app.tabBars.firstMatch
            for row in [pears, eggs] {
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 8))
                XCTAssertLessThanOrEqual(row.frame.maxY, tabs.frame.minY, "Show the first two groceries above the tabs.")
            }
        }
        screenshot("Shop - Breakfast list before scrolling")
        reveal(eggs)
        let id = String(eggs.identifier.dropFirst("ledgerInspect-".count))
        let amount = app.buttons["ledgerEditAmount-" + id]
        XCTAssertEqual(amount.value as? String, "Eggs, 6 items")
        tap(amount)
        let quantity = app.navigationBars["Quantity and notes"]
        XCTAssertTrue(quantity.waitForExistence(timeout: 8))
        tap(app.buttons["Remove this item from the list"])
        let message = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "moves the item to Trash")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Remove Eggs from your shopping list?"].exists)
        let cancel = app.alerts.firstMatch.buttons["Cancel"]
        XCTAssertTrue(cancel.isHittable)
        screenshot("Shop - What removing the only entry would do")
        cancel.tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        tap(quantity.buttons["Cancel"])
        XCTAssertTrue(quantity.waitForNonExistence(timeout: 8))
        tap(eggs)
        let item = app.navigationBars["Item details"]
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["ledgerEditQuantityAndNotes"].label, "Edit quantity")
        screenshot("Shop - Choose which note to edit")
        tap(app.buttons["ledgerEditItemDetails"])
        let notes = element("ledger.visibleNotes")
        XCTAssertTrue(notes.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(notes.label, "Visible notes")
        notes.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerEditItemDone"))
        notes.typeText("Free range")
        let save = app.buttons["Save item"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
        screenshot("Shop - Grocery note above the keyboard")
        tap(save)
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Free range"].exists)
        tap(item.buttons.firstMatch)
        XCTAssertTrue(eggs.waitForExistence(timeout: 8))
        XCTAssertTrue((eggs.value as? String)?.contains("Free range") == true)
        tap(app.buttons["ledgerUndoImport"])
        let warning = app.alerts.firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.staticTexts["Undo last import · 3 entries"].exists)
        XCTAssertTrue(warning.staticTexts.matching(NSPredicate(
            format: "label CONTAINS 'Pears' AND label CONTAINS 'Eggs' AND label CONTAINS 'Toast'")).firstMatch.exists)
        XCTAssertTrue(warning.buttons["Remove imported entries"].exists)
        screenshot("Shop - Protect later changes to the import")
        warning.buttons["Keep entries"].tap()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
        XCTAssertTrue((eggs.value as? String)?.contains("Free range") == true)
        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        let preview = app.buttons["shop.inspect-" + id]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        for checked in [false, true] {
            XCTAssertTrue((preview.value as? String)?.contains("Free range") == true)
            XCTAssertTrue((preview.value as? String)?.contains("6 items") == true)
            reveal(preview)
            screenshot(checked ? "Shop - Checked eggs keep their note" : "Shop - Eggs with a visible note")
            if checked { tap(app.buttons["shop.undoCheck"]) }
            else { tap(app.buttons["shop.check-" + id]) }
        }
        XCTAssertTrue(app.buttons["Check Eggs"].waitForExistence(timeout: 8))
        XCTAssertTrue((preview.value as? String)?.contains("Free range") == true)
        tap(app.buttons["shop.editAmount-" + id])
        tap(app.buttons["Remove this item from the list"])
        tap(app.alerts.firstMatch.buttons["Move item to Trash"])
        let restore = app.buttons["ledger.restoreRemoved"]
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(restore.label, "Restore Eggs")
        XCTAssertFalse(preview.exists)
        screenshot("Shop - Restore Eggs from the list preview")
        restore.tap()
        XCTAssertTrue(preview.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(restore.exists)
        XCTAssertTrue((preview.value as? String)?.contains("Free range") == true)
        XCTAssertTrue((preview.value as? String)?.contains("6 items") == true)
        screenshot("Shop - Restored eggs with quantity and note")
    }

    func testBatchShortcutPreservesUnsentGroceryAcrossFirstSaveAndPopulatedReturn() {
        launch()
        let field = element("quickGrocery.name")
        let batch = app.buttons["shop.addFirstList"]
        let editor = app.textViews["ledgerImportText"]
        func verifyDraft() {
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Unsent oats"), object: field)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed)
        }
        tap(field)
        field.typeText("Unsent oats")
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(batch)
        tap(editor)
        editor.typeText("Milk\nLimes")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        let count = app.staticTexts["ledger.outstandingCount"]
        XCTAssertTrue(count.wait(for: \.label, toEqual: "2 to buy", timeout: 10))
        let milk = app.fullListGrocery(labeled: "Inspect Milk")
        let limes = app.fullListGrocery(labeled: "Inspect Limes")
        reveal(milk)
        let milkID = milk.identifier
        reveal(limes)
        let limesID = limes.identifier
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Unsent oats").exists)
        tap(app.navigationBars.firstMatch.buttons.firstMatch)
        XCTAssertTrue(batch.waitForExistence(timeout: 8))
        verifyDraft()
        tap(batch)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "")
        tap(app.buttons["Cancel"])
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(batch.waitForExistence(timeout: 8))
        verifyDraft()
        tap(batch)
        tap(editor)
        editor.typeText("Red peppers")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        XCTAssertTrue(count.wait(for: \.label, toEqual: "3 to buy", timeout: 10))
        verifyDraft()
        reveal(milk)
        XCTAssertEqual(milk.identifier, milkID)
        reveal(limes)
        XCTAssertEqual(limes.identifier, limesID)
        reveal(app.fullListGrocery(labeled: "Inspect Red peppers"))
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Unsent oats").exists)
    }

    func testOpenPantryDinnerChooserWithAnActivePickup() {
        launch()
        let grocery = element("quickGrocery.name")
        tap(grocery)
        grocery.typeText("Lentils")
        tap(app.buttons["quickGrocery.add"])
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        tap(tabButton("Pantry", symbol: "cabinet"))
        let setup = app.buttons["pantry.setup.apply"]
        XCTAssertTrue(setup.waitForExistence(timeout: 8), app.debugDescription)
        let setupFrame = setup.frame
        let pantryBar = app.navigationBars["My Pantry"]
        let tabBar = app.tabBars.firstMatch
        let contentTop = pantryBar.exists ? pantryBar.frame.maxY : app.frame.minY
        let contentBottom = tabBar.exists ? tabBar.frame.minY : app.frame.maxY
        XCTAssertTrue(setup.isEnabled && !setupFrame.isEmpty &&
                      setupFrame.midY > contentTop && setupFrame.midY < contentBottom)
        // iOS 17 can report the visible list row as non-hittable after switching tabs.
        tapScreenCenter(of: setupFrame)
        let directory = app.collectionViews["pantry.tools"]
        let toolsBar = app.navigationBars["Pantry tools"]
        XCTAssertTrue(toolsBar.waitForExistence(timeout: 20), app.debugDescription)
        let directoryTop = toolsBar.frame.maxY
        let directoryBottom = tabBar.exists ? tabBar.frame.minY : app.frame.maxY
        let visibleTools = CGRect(x: app.frame.minX + 12, y: directoryTop,
                                  width: app.frame.width - 24, height: directoryBottom - directoryTop)
        let findPack = directory.buttons["pantry.findPack"]
        let toolsVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard findPack.exists else { return false }
            let row = findPack.frame
            return !row.isEmpty && visibleTools.contains(CGPoint(x: row.midX, y: row.midY))
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [toolsVisible], timeout: 15), .completed, app.debugDescription)

        let tonight = directory.buttons["pantry.tonight"]
        for _ in 0..<12 {
            if tonight.exists {
                let row = tonight.frame
                if !row.isEmpty && visibleTools.contains(CGPoint(x: row.midX, y: row.midY)) { break }
            }
            app.scrollForm(in: visibleTools, upward: true, besideFields: true)
        }
        XCTAssertTrue(tonight.exists && tonight.isEnabled, app.debugDescription)
        let tonightFrame = tonight.frame
        XCTAssertTrue(!tonightFrame.isEmpty && visibleTools.contains(CGPoint(x: tonightFrame.midX, y: tonightFrame.midY)))
        tapScreenCenter(of: tonightFrame)
        let chooser = app.navigationBars["Tonight"]
        XCTAssertTrue(chooser.waitForExistence(timeout: 8))
        tapVisibleControl(chooser.buttons["Pantry tools"])
        XCTAssertTrue(toolsBar.waitForExistence(timeout: 8))
        tapVisibleControl(toolsBar.buttons["My Pantry"])
        XCTAssertTrue(app.buttons["pantry.moreTools"].waitForExistence(timeout: 8))
        tapVisibleControl(tabButton("Dinners", symbol: "fork.knife"))
        let dinners = app.navigationBars["Dinners"]
        XCTAssertTrue(dinners.waitForExistence(timeout: 8))
        tapVisibleControl(app.buttons["dinner.tonight"])
        let discovery = app.navigationBars["What can I make?"]
        XCTAssertTrue(discovery.waitForExistence(timeout: 8))
        tap(app.buttons["pantryMeals.library"])
        XCTAssertTrue(chooser.waitForExistence(timeout: 8))
        tapVisibleControl(app.buttons["tonight.addRecipe"])
        let editor = app.navigationBars["Enter a recipe"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        tapVisibleControl(editor.buttons["Cancel"])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(chooser.waitForExistence(timeout: 8))
        tapVisibleControl(chooser.buttons.firstMatch)
        XCTAssertTrue(chooser.waitForNonExistence(timeout: 8))
        XCTAssertTrue(discovery.waitForExistence(timeout: 8))
        let returnToDinners = discovery.buttons.matching(NSPredicate(format: "label IN %@", ["Dinners", "Close"])).firstMatch
        tapVisibleControl(returnToDinners)
        XCTAssertTrue(discovery.waitForNonExistence(timeout: 8))
        XCTAssertTrue(dinners.waitForExistence(timeout: 8))
    }

    func testOpenProductScannerFromAddFoodAndEnterABarcode() {
        launch()
        tap(tabButton("Pantry", symbol: "cabinet"))
        tap(app.buttons["pantry.setup.firstFood"])
        let addFoodForm = app.collectionViews.containing(.textField, identifier: "pantry.foodName")
        tap(addFoodForm.buttons["Scan products"])
        XCTAssertTrue(app.navigationBars["Scan products"].waitForExistence(timeout: 8))
        let code = app.textFields["productBatch.code"]
        tap(code)
        code.typeText("1234")
        XCTAssertEqual(code.value as? String, "1234")
        tap(app.navigationBars["Scan products"].buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Add food"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.textFields["pantry.foodName"].isHittable)
    }

    func testLargestTextQuickGroceryFitsAndSubmitsWithReturn() {
        launch(language: "es", largeDark: true)
        let field = element("quickGrocery.name")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(shopViewport.contains(CGPoint(x: field.frame.midX, y: field.frame.midY)),
                      "The first grocery should be reachable before scrolling past privacy information.")
        revealFullyInShop(field)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let lineHeight = UIFont.preferredFont(forTextStyle: .body, compatibleWith: largest).lineHeight
        XCTAssertGreaterThanOrEqual(field.frame.height, floor(lineHeight))
        XCTAssertEqual(field.label, "Nombre del producto")
        XCTAssertFalse(app.staticTexts["Nombre del producto"].exists,
                       "VoiceOver should encounter the name once, on the editable field.")
        screenshot("Largest-text-Spanish-grocery-name")
        let emptyHeight = field.frame.height
        let name = "aceite de oliva virgen extra"
        field.tap()
        let add = app.buttons["quickGrocery.keyboardAdd"]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "quickGrocery.keyboardAdd"))
        field.typeText(name)
        XCTAssertEqual(field.value as? String, name)
        XCTAssertGreaterThan(field.frame.height, emptyHeight, "A long entry should wrap at this text size.")
        XCTAssertTrue(add.isHittable)
        XCTAssertLessThanOrEqual(field.frame.maxY, add.frame.minY + 1, "The keyboard actions must leave the typed grocery visible.")
        screenshot("Largest-text-Spanish-grocery-entry")
        field.typeText("\n")
        let undo = app.buttons["quickGrocery.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertTrue(undo.label.contains(name))
        XCTAssertEqual(field.frame.height, emptyHeight, accuracy: 1, "Submitting should restore the empty line.")
        let viewList = app.buttons["openPickupList"]
        XCTAssertTrue(viewList.waitForExistence(timeout: 5))
        XCTAssertEqual(viewList.label, "Ver lista de compras")
        XCTAssertLessThanOrEqual(undo.frame.maxY, viewList.frame.minY, "Accessibility text sizes should stack the receipt actions.")
        XCTAssertGreaterThanOrEqual(viewList.frame.height, 44)
    }

    func testLargestTextQuickGroceryDoneDismissesKeyboardAndKeepsDraft() {
        launch(language: "es", largeDark: true)
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("peras")

        let identifier = "quickGrocery.keyboardDone"
        let done = app.buttons[identifier]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: identifier))
        XCTAssertTrue(done.isHittable)
        XCTAssertGreaterThanOrEqual(done.frame.width, 44)
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: identifier))
        XCTAssertEqual(field.value as? String, "peras")
        XCTAssertTrue(app.buttons["shop.addFirstList"].exists)
    }

    func testPrivateQuickEntrySurvivesAnOrdinaryBackgroundInterruption() {
        launch()
        let field = element("quickGrocery.name")
        reveal(field)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "quickGrocery.name").count, 1)
        XCTAssertTrue([.textField, .textView].contains(field.elementType))
        XCTAssertFalse(app.staticTexts["Add a grocery"].exists)
        // Touch the visible prompt on the leading side of the empty field.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("Oats")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Oats")
        tap(app.buttons["quickGrocery.add"])
        let added = app.buttons["quickGrocery.undo"]
        XCTAssertTrue(added.waitForExistence(timeout: 10))
        XCTAssertTrue(added.label.contains("Oats"))
        XCTAssertTrue(app.staticTexts["Added Oats to your shopping list."].exists)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.dismissKeyboard"),
                      "Tapping Add after returning to Shop should close the keyboard.")
        tap(app.buttons["openPickupList"])
        let originalRow = app.fullListGrocery(labeled: "Inspect Oats")
        XCTAssertTrue(originalRow.waitForExistence(timeout: 8))
        let editID = originalRow.identifier.replacingOccurrences(of: "ledgerInspect-", with: "ledgerEditRow-")
        originalRow.swipeLeft()
        tap(app.buttons[editID])
        let itemName = element("ledgerEditItemName")
        XCTAssertEqual(itemName.label, "Item name")
        reveal(itemName)
        XCTAssertEqual(itemName.value as? String, "Oats")
        // Place the caret after the name with one tap. A second tap can select
        // the word or bring up the edit menu while the keyboard is appearing.
        itemName.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerEditItemDone"))
        itemName.typeText(" (rolled)")
        XCTAssertEqual(itemName.value as? String, "Oats (rolled)")
        itemName.typeText("\n")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerEditItemDone"))
        XCTAssertTrue(element("ledgerUnsavedItem").exists)
        tap(app.buttons["Save item"])
        tap(app.fullListGrocery(labeled: "Inspect Oats (rolled)"))
        let edit = app.buttons["ledgerEditItemDetails"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertEqual(edit.label, "Edit name, notes and department")
        XCTAssertTrue(app.staticTexts["Oats"].exists)
        XCTAssertTrue(app.staticTexts["Original wording"].isHittable)
        screenshot("Renamed quick grocery keeps its original wording")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.fullListCheck(labeled: "Check Oats (rolled)"))
        tap(element("ledgerRecentlyChecked"))
        XCTAssertTrue(app.buttons["Reopen Oats (rolled)"].waitForExistence(timeout: 8))
    }

    func testQuickGroceryDraftSurvivesColdRelaunchUntilExplicitAdd() {
        launch()
        let field = element("quickGrocery.name")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shop.inspect-"))
        tap(field)
        field.typeText("Milk")
        app.terminate()
        launch(reset: false)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Milk"), object: field)], timeout: 10), .completed)
        XCTAssertTrue(field.label.contains("Restored draft"))
        XCTAssertEqual(rows.count, 0)

        tap(element("quickGrocery.add"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        tap(field)
        field.typeText("Oranges\n")
        let undoOranges = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                           "quickGrocery.undo", "Oranges")).firstMatch
        XCTAssertTrue(undoOranges.waitForExistence(timeout: 10))
        field.typeText("Car")
        XCTAssertFalse(undoOranges.exists)
        app.terminate()
        launch(reset: false)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Car"), object: field)], timeout: 10), .completed)
        XCTAssertEqual(rows.count, 2)
        XCTAssertFalse(element("quickGrocery.added").exists)

        tap(field)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Place the caret after the restored word now that the wrapping field has focus.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        field.typeText("rots")
        XCTAssertEqual(field.value as? String, "Carrots")
        field.typeText("\n")
        let carrots = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                       "quickGrocery.undo", "Carrots")).firstMatch
        XCTAssertTrue(carrots.waitForExistence(timeout: 10))
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(element("quickGrocery.add").isEnabled)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.matching(NSPredicate(format: "label == %@", "Inspect Carrots")).firstMatch.exists)
    }

    func testReviewedQuickGroceryClearsOnlyAfterSavingToExistingPickup() {
        launch()
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("Oats\n")
        XCTAssertTrue(element("quickGrocery.undo").waitForExistence(timeout: 10))
        let name = "Peppers / pimientos"
        field.typeText(name + "\n")
        let commit = element("ledgerCommitImport")
        XCTAssertTrue(commit.waitForExistence(timeout: 10))
        tap(app.buttons["Cancel"])
        // The underlying field can already be visible while the review sheet
        // is still sliding off the screen. Wait for the form to leave first.
        XCTAssertTrue(commit.waitForNonExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, name)
        tap(element("quickGrocery.add"))
        let amount = element("ledgerImportAmount-1")
        tap(amount)
        amount.typeText("2")
        tap(app.buttons.matching(identifier: "Done").firstMatch)
        tap(commit)
        XCTAssertTrue(commit.waitForNonExistence(timeout: 10))
        tap(field)
        field.typeText("Milk")
        XCTAssertEqual(field.value as? String, "Milk")
    }

    func testDirectLocalDictationCanReturnToTypedGroceryWithoutAddingIt() {
        launch()
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("Apples\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        field.typeText("Brown rice")
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["quickGrocery.dictate"])
        // A supported simulator can present the system prompt before capture.
        // Unavailable hardware still reaches the same editable capture surface.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let capture = app.navigationBars["Capture a list"]
        let deadline = Date().addingTimeInterval(22)
        while !capture.exists && Date() < deadline {
            let deny = springboard.alerts.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "No permitir"])).firstMatch
            if deny.waitForExistence(timeout: 1) { deny.tap() }
        }
        XCTAssertTrue(capture.exists)
        let editor = app.textViews["capture.editor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "Brown rice")
        tap(capture.buttons["Cancel"])
        XCTAssertTrue(capture.waitForNonExistence(timeout: 8))
        let groceries = app.navigationBars["Add groceries"]
        XCTAssertTrue(groceries.waitForExistence(timeout: 8))
        tap(groceries.buttons["Cancel"])
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "Brown rice")
        let added = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "shop.inspect-", "Brown rice")).firstMatch
        XCTAssertFalse(added.exists)
    }

    func testFirstPesoRequestKeepsItsWordsAndUnknownQuantityAcrossRelaunch() {
        launch(language: "es", region: "MX")
        let wording = "30 pesos de tortillas"
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText(wording + "\n")
        let review = app.buttons["ledgerReviewImport"]
        tap(review)
        let name = element("ledgerImportName-1")
        reveal(name)
        XCTAssertEqual(name.value as? String, wording)
        let amount = element("ledgerImportAmount-1")
        reveal(amount)
        XCTAssertEqual(amount.value as? String ?? "", "")
        tap(app.buttons["ledgerCommitImport"])
        XCTAssertTrue(app.buttons["ledgerCommitImport"].waitForNonExistence(timeout: 8))
        app.terminate()
        launch(language: "es", region: "MX", reset: false)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "shop.inspect-", wording)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertFalse((row.value as? String ?? "").contains("30 unidades"))
    }

    func testTypedContainerOfGroceriesCanBeReviewedCorrectedAndReopenedInBothLanguages() {
        for language in ["en", "es"] {
            let spanish = language == "es"
            let wording = spanish ? "2 cartones de leche de avena" : "2 cartons of oat milk"
            let product = spanish ? "leche de avena" : "oat milk"
            let cartons = spanish ? "cartones" : "cartons"
            let bottles = spanish ? "botellas" : "bottles"
            launch(language: language)
            let field = element("quickGrocery.name")
            tap(field)
            if !spanish {
                field.typeText("Apples\n")
                XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
            }
            field.typeText(wording + "\n")
            let form = app.collectionViews["ledgerImportForm"]
            XCTAssertTrue(form.waitForExistence(timeout: 8))
            if spanish { tap(app.buttons["ledgerReviewImport"]) }
            reveal(app.staticTexts["ledgerImportOriginal-1"])
            XCTAssertTrue(app.staticTexts["ledgerImportOriginal-1"].label.contains(wording))
            let name = element("ledgerImportName-1")
            reveal(name)
            XCTAssertEqual(name.value as? String, product)
            let amount = app.textFields["ledgerImportAmount-1"]
            reveal(amount)
            XCTAssertEqual(amount.value as? String, "2")
            let unit = app.buttons["ledgerImportUnit-1"]
            let commit = app.buttons["ledgerCommitImport"]
            revealReviewAction(unit, above: commit)
            XCTAssertEqual(unit.value as? String, cartons)
            unit.tap()
            let bottleOption = app.buttons[bottles]
            XCTAssertTrue(bottleOption.waitForExistence(timeout: 5))
            bottleOption.tap()
            XCTAssertEqual(unit.value as? String, bottles)
            if !spanish {
                revealReviewAction(unit, above: commit)
                unit.tap()
                tap(app.buttons[cartons])
            }
            let savedUnit = spanish ? bottles : cartons
            tap(commit)
            XCTAssertTrue(form.waitForNonExistence(timeout: 8))
            app.terminate()
            launch(language: language, reset: false)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@",
                "shop.editAmount-", product + ", 2 " + savedUnit)).firstMatch
            reveal(row)
            let id = String(row.identifier.dropFirst("shop.editAmount-".count))
            tap(app.buttons["openPickupList"])
            tap(app.buttons["ledgerEditAmount-" + id])
            XCTAssertEqual(app.staticTexts["ledgerContributionName"].label, product)
            XCTAssertEqual(app.buttons["ledgerContributionUnit"].value as? String, savedUnit)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", wording)).firstMatch.exists)
            app.terminate()
        }
    }

    func testQuickGroceryReturnUndoAndDuplicateReviewInSpanish() {
        launch(language: "es")
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("huevos\n")
        let undo = app.buttons["quickGrocery.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertTrue(undo.label.contains("huevos"))
        field.typeText("1 limón\n")
        let lemonUndo = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                        "quickGrocery.undo", "limón")).firstMatch
        XCTAssertTrue(lemonUndo.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(lemonUndo.frame.width, 44)
        XCTAssertGreaterThanOrEqual(lemonUndo.frame.height, 44)
        lemonUndo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(lemonUndo.waitForNonExistence(timeout: 10))
        tap(field)
        field.typeText("huevos\n")
        XCTAssertTrue(element("ledgerImportForm").waitForExistence(timeout: 10))
        app.terminate()
        launch(language: "es", reset: false)
        tap(element("openPickupList"))
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-"))
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(items.count, 1)
        XCTAssertTrue(items.firstMatch.label.contains("huevos"))
    }

    func testSpanishPrivateGroceryEditsQuantityAndNotesFromItemDetailsAndReopens() {
        launch(language: "es", largeDark: true, contentSize: .accessibilityLarge)
        reveal(app.staticTexts["Lista privada en este iPhone"])
        let name = "garbanzos"
        let note = "Sin sal"
        let field = element("quickGrocery.name")
        tap(field)
        let add = app.buttons["quickGrocery.keyboardAdd"]
        let paste = app.buttons["quickGrocery.keyboardPaste"]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "quickGrocery.keyboardAdd"))
        XCTAssertTrue(paste.isHittable)
        XCTAssertFalse(add.isEnabled)
        field.typeText(name)
        XCTAssertTrue(add.isEnabled && add.isHittable)
        XCTAssertGreaterThanOrEqual(add.frame.height, 44)
        add.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.keyboardAdd"))
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 10))
        let openList = app.buttons["openPickupList"]
        revealFullyInShop(openList)
        openList.tap()

        let list = app.navigationBars["Lista de compras"]
        let item = app.fullListGrocery(labeled: "Ver detalles de " + name)
        let check = app.fullListCheck(labeled: "Marcar " + name)
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        // At accessibility sizes the list controls precede the lazy grocery rows.
        reveal(item)
        let rowID = item.identifier
        XCTAssertTrue(rowID.hasPrefix("ledgerInspect-"))
        XCTAssertTrue(check.exists)
        let checkID = check.identifier
        tap(item)
        let detail = app.navigationBars["Detalles del artículo"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        let edit = app.buttons["ledgerEditQuantityAndNotes"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5) && edit.isHittable, "Quantity editing must be reachable without scrolling to the source")
        XCTAssertEqual(edit.label, "Editar cantidad")
        XCTAssertGreaterThanOrEqual(edit.frame.height + 1e-9, 44)
        let packs = app.buttons["ledgerPackChoice"]
        if packs.exists && !packs.frame.isEmpty { XCTAssertLessThanOrEqual(edit.frame.maxY, packs.frame.minY) }
        screenshot("Spanish ordinary grocery quantity near the total")
        edit.tap()
        let editor = app.navigationBars["Cantidad y notas"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let currentItem = app.staticTexts["ledgerContributionName"]
        XCTAssertTrue(currentItem.waitForExistence(timeout: 5))
        XCTAssertEqual(currentItem.label, name)
        let done = app.buttons["ledgerContributionDone"]
        func finishInput() {
            XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable)
            XCTAssertEqual(done.label, "Ocultar teclado")
            XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerContributionDone"))
            done.tap()
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerContributionDone"))
        }
        let quantity = app.textFields["Cantidad (opcional)"]
        let notes = element("ledgerContributionNotes")
        func editInputs(quantity amount: String, note: String) {
            reveal(quantity)
            quantity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
            app.typeText(amount)
            XCTAssertEqual(quantity.value as? String, amount)
            finishInput()
            reveal(notes)
            // iOS 17 places the empty text view's accessibility activation point on its top border.
            notes.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
            XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerContributionDone"))
            notes.typeText(note)
            XCTAssertEqual(notes.value as? String, note)
            finishInput()
        }
        reveal(quantity)
        let originalAmount = quantity.value as? String
        reveal(notes)
        let originalNote = notes.value as? String
        editInputs(quantity: "7", note: "Borrador")
        tap(editor.buttons["Cancelar"])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(edit.waitForExistence(timeout: 5) && edit.isHittable)
        edit.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        reveal(quantity)
        XCTAssertEqual(quantity.value as? String, originalAmount)
        reveal(notes)
        XCTAssertEqual(notes.value as? String, originalNote)
        editInputs(quantity: "2", note: note)
        let save = app.buttons["ledgerSaveContributionChanges"]
        reveal(save)
        XCTAssertEqual(save.label, "Guardar cambios")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        let total = element("ledgerIngredientTotal")
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertEqual(total.label, "2 unidades")
        reveal(app.staticTexts["Entrada manual"])
        reveal(app.staticTexts[note])
        XCTAssertFalse(app.buttons["Editar cantidad y notas de Entrada manual"].exists)
        tap(detail.buttons.firstMatch)
        XCTAssertTrue(list.waitForExistence(timeout: 8))

        app.terminate()
        launch(language: "es", reset: false, largeDark: true, contentSize: .accessibilityLarge)
        if !list.waitForExistence(timeout: 5) { tap(app.buttons["openPickupList"]) }
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        reveal(item)
        XCTAssertEqual(item.identifier, rowID)
        XCTAssertEqual(item.value as? String, "2 unidades")
        XCTAssertTrue(check.exists && check.isEnabled, "The same grocery remains active and unchecked")
        XCTAssertEqual(check.identifier, checkID)
        tap(item)
        XCTAssertTrue(edit.waitForExistence(timeout: 5) && edit.isHittable)
        edit.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        reveal(quantity)
        XCTAssertEqual(quantity.value as? String, "2")
        reveal(notes)
        XCTAssertEqual(notes.value as? String, note)
        screenshot("Spanish private grocery quantity and note after cold reopen")
    }

    func testColdAddItemShortcutOpensEditableFirstDraftWithoutCreatingPickup() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--test-shopping-add-intent",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let editor = app.textViews["ledgerImportText"]
        let firstList = app.buttons["shop.addFirstList"]
        func assertEmptyShop(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(firstList.waitForExistence(timeout: 12), file: file, line: line)
            XCTAssertTrue(tabButton("Shop", symbol: "cart").isSelected, file: file, line: line)
            XCTAssertEqual(app.buttons["openPickupList"].label, "Open shopping list", file: file, line: line)
        }
        XCTAssertTrue(editor.waitForExistence(timeout: 30))
        XCTAssertEqual(editor.value as? String, "2 kg rice")
        tap(app.buttons["Close"])
        assertEmptyShop()
        app.terminate()
        launch(reset: false)
        assertEmptyShop()
        tap(firstList)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "", "Closing untouched Shortcut wording must not save it in a seven-day draft")
        tap(app.buttons["Close"])
        let dinners = tabButton("Dinners", symbol: "fork.knife")
        tap(dinners)
        XCTAssertTrue(dinners.isSelected)
        app.terminate()

        app.launchArguments.append("--test-shopping-add-intent")
        app.launch()
        XCTAssertTrue(editor.waitForExistence(timeout: 30))
        XCTAssertEqual(editor.value as? String, "2 kg rice")
        tap(editor)
        editor.typeText(" noodles")
        let edited = editor.value as? String
        XCTAssertTrue(edited?.contains("noodles") == true)
        XCTAssertTrue(edited?.contains("2 kg rice") == true)
        let done = app.buttons["Done"]
        if done.exists, done.isHittable { done.tap() }
        tap(app.buttons["Close"])
        assertEmptyShop()
        tap(firstList)
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, edited)
    }

    func testEditingReviewedGroceryKeepsCommitAwayFromKeyboardAndPreservesBothRows() {
        launch()
        tap(app.buttons["shop.addFirstList"])
        let original = app.textViews["ledgerImportText"]
        let review = app.buttons["ledgerReviewImport"]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        let reviewPosition = review.frame.midY
        tap(original)
        let misspelling = "scalllions"
        original.typeText(misspelling + "\ncorn tortillas")
        let done = app.buttons["Done"]
        let visibleEditor = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard original.exists, done.exists, self.app.keyboards.firstMatch.exists else { return false }
            let top = max(review.frame.maxY, original.frame.minY)
            let bottom = min(done.frame.minY, original.frame.maxY)
            return bottom - top >= 35
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visibleEditor], timeout: 5), .completed)
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(review.isEnabled)
        XCTAssertEqual(review.frame.midY, reviewPosition, accuracy: 1)
        review.tap()
        let commit = app.buttons["ledgerCommitImport"]
        XCTAssertTrue(commit.waitForExistence(timeout: 8))
        let edit = app.buttons["ledgerImportEdit-1"]
        revealReviewAction(edit, above: commit)
        tap(edit)
        let editor = app.navigationBars["Edit item"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let name = element("ledgerImportName-1")
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(commit.exists && commit.isEnabled && commit.isHittable, "The open row editor must prevent adding the list while typing.")
        let rowDone = app.buttons["ledgerImport.lineKeyboardDone"]
        XCTAssertTrue(rowDone.isHittable)
        XCTAssertGreaterThanOrEqual(name.frame.minY, editor.frame.maxY)
        XCTAssertLessThanOrEqual(name.frame.maxY, rowDone.frame.minY)
        XCTAssertLessThanOrEqual(rowDone.frame.maxY, app.keyboards.firstMatch.frame.minY + 1)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: misspelling.count) + "scallions")
        tap(rowDone)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerImport.lineKeyboardDone"))
        // Read the committed edit once the system keyboard finishes composing it, before applying the row.
        XCTAssertEqual(name.value as? String, "scallions")
        XCTAssertFalse(commit.exists && commit.isEnabled && commit.isHittable, "Dismissing the keyboard must keep the row editor in front of the list commit.")
        tap(editor.buttons["ledgerImportApplyLine"])
        XCTAssertTrue(commit.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertEqual(edit.label, "Edit scallions")
        tap(commit)
        let corrected = app.fullListGrocery(labeled: "Inspect scallions")
        XCTAssertTrue(corrected.waitForExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        if !app.navigationBars["Shopping list"].waitForExistence(timeout: 3) { tap(app.buttons["openPickupList"]) }
        XCTAssertTrue(corrected.waitForExistence(timeout: 8))
        let tortillas = app.fullListGrocery(labeled: "Inspect corn tortillas")
        reveal(tortillas)
        XCTAssertTrue(tortillas.exists)
        tap(corrected)
        let optional = app.staticTexts["Quantity optional"]
        reveal(optional)
        XCTAssertTrue(optional.exists)
        XCTAssertTrue(app.staticTexts["scalllions"].exists)
        XCTAssertFalse(app.staticTexts["Review the quantity and unit."].exists)
    }

    func testEnglishFirstListSurvivesRelaunchAndUndoesItsImport() {
        verifyFirstListRecovery(language: "en", region: "US")
    }

    func testMexicanSpanishFirstListSurvivesRelaunchAndUndoesItsImportAtLargestText() {
        verifyFirstListRecovery(language: "es", region: "MX")
    }

    private func verifyFirstListRecovery(language: String, region: String) {
        launch(language: language, region: region, largeDark: language == "es")
        let add = app.buttons["shop.addFirstList"]
        let destination = language == "en" ? "Shopping list" : "Lista de compras"
        let firstDestination = app.staticTexts["quickGrocery.destinationTitle"]
        XCTAssertTrue(firstDestination.waitForExistence(timeout: 10))
        XCTAssertEqual(firstDestination.label, destination)
        XCTAssertTrue(shopViewport.contains(firstDestination.frame))
        XCTAssertLessThanOrEqual(firstDestination.frame.maxY, element("quickGrocery.name").frame.minY,
                                 "Show the actual destination before the grocery field.")
        let offline = app.staticTexts["quickGrocery.firstDestination"]
        XCTAssertEqual(offline.label, language == "en" ? "Works offline without an account." : "Funciona sin conexión y sin cuenta.")
        XCTAssertEqual(add.label, language == "en" ? "Type or paste a list" : "Escribir o pegar una lista")
        tap(add)
        let close = app.buttons[language == "en" ? "Close" : "Cerrar"]
        tap(close)
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        tap(add)
        let field = app.textViews["ledgerImportText"]
        let wording = language == "en" ? "2 apples\n2 apple" : "2 manzanas\n2 manzana"
        tap(field)
        field.typeText(wording)
        XCTAssertEqual(field.value as? String, wording)
        let done = app.buttons["ledgerImport.keyboardDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable)
        XCTAssertEqual(done.label, language == "en" ? "Done" : "Listo")
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerImport.keyboardDone"))
        let form = app.collectionViews["ledgerImportForm"]
        let saved = app.staticTexts["firstList.draftStatus"]
        for _ in 0..<5 {
            if saved.exists && saved.isHittable { break }
            form.swipeDown(velocity: .fast)
        }
        XCTAssertTrue(saved.exists && saved.isHittable)
        let label = language == "en" ? "Private draft saved on this device. It expires 7 days after your last edit." :
            "Borrador privado guardado en este dispositivo. Caduca 7 días después del último cambio."
        expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: saved)
        waitForExpectations(timeout: 10)
        tap(app.buttons["firstList.discard"])
        let confirmation = app.alerts.firstMatch
        let keepEditing = confirmation.buttons[language == "en" ? "Keep editing" : "Seguir editando"]
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmation.buttons[language == "en" ? "Discard draft" : "Descartar el borrador"].exists)
        keepEditing.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        XCTAssertTrue(form.exists)
        app.terminate()
        launch(language: language, region: region, reset: false, largeDark: language == "es")
        tap(add)
        XCTAssertTrue(form.waitForExistence(timeout: 5))
        reveal(field)
        XCTAssertEqual(field.value as? String, wording)
        tap(app.buttons["ledgerReviewImport"])
        let compact = language == "es"
        let summary = app.buttons["ledgerImportSummary"]
        let confirm = app.buttons["ledgerCommitImport"]
        func assertSummary(_ expected: String, line: UInt = #line) {
            XCTAssertEqual(summary.value as? String, expected, line: line)
        }
        let both = language == "en" ? "Shopping list · Selected: 2 · Skipped: 0" : "Lista de compras · Incluidos: 2 · Omitidos: 0"
        let onlyOne = language == "en" ? "Shopping list · Selected: 1 · Skipped: 1" : "Lista de compras · Incluidos: 1 · Omitidos: 1"
        XCTAssertTrue(summary.waitForExistence(timeout: 10))
        XCTAssertEqual(confirm.label, language == "en" ? "Add and open list" : "Agregar y abrir lista")
        assertSummary(both)
        let jump = app.buttons["ledgerReviewRepeat"]
        tap(jump)
        // The shortcut scrolls to the decision, without changing the selection.
        assertSummary(both)
        let skipSecond = app.buttons["ledgerImportSkip-2"]
        revealReviewAction(skipSecond, above: compact ? confirm : summary)
        let advisory = app.staticTexts["ledgerImportRepeat-2"]
        XCTAssertTrue(advisory.waitForExistence(timeout: 5))
        XCTAssertFalse(advisory.frame.isEmpty)
        XCTAssertEqual(advisory.label, language == "en" ? "Similar to line 1: 2 apples" : "Se parece a la línea 1: 2 manzanas")
        tap(skipSecond)
        assertSummary(onlyOne)
        XCTAssertFalse(app.textFields["ledgerImportAmount-2"].exists)
        XCTAssertFalse(advisory.exists)
        let includeSecond = form.buttons["ledgerImportInclude-2"]
        let edit = form.buttons["ledgerImportEdit-2"]
        let footer = summary.frame.minY < confirm.frame.minY ? summary : confirm
        if compact {
            let area = reviewActionViewport(above: footer)
            guard area.height > 44, area.width > 0 else { return XCTFail("The pinned totals cover the review form.") }
            let visible = area.insetBy(dx: 0, dy: 8)
            func isVisible(_ action: XCUIElement) -> Bool {
                guard action.exists, action.isHittable else { return false }
                let frame = action.frame
                return !frame.isEmpty && visible.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
            // The repeat shortcut and advisory disappear together. The shopper
            // must stay on the skipped second grocery without hunting for it.
            let retainsRow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                isVisible(edit) || isVisible(includeSecond)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [retainsRow], timeout: 5), .completed)
            if !isVisible(includeSecond) { app.scrollForm(in: area, upward: true, besideFields: true) }
            XCTAssertTrue(isVisible(includeSecond), "Include on the skipped grocery must be reachable within one scroll.")
        } else {
            revealReviewAction(includeSecond, above: footer, initiallyUpward: false)
        }
        XCTAssertTrue(includeSecond.isEnabled)
        includeSecond.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        assertSummary(both)
        if compact { XCTAssertEqual(confirm.value as? String, both) }
        XCTAssertTrue(confirm.isHittable && confirm.isEnabled)
        if compact {
            // Including the row can leave the large-type form below its groceries.
            // Use the repeat shortcut to return to this row from the earlier section.
            for _ in 0..<8 where !jump.exists || !jump.isHittable { form.swipeDown(velocity: .fast) }
            tap(jump)
        }
        revealReviewAction(edit, above: confirm)
        tap(edit)
        let amount = app.textFields["ledgerImportAmount-2"]
        XCTAssertEqual(amount.value as? String, "2")
        tap(amount)
        amount.typeText("..")
        let apply = app.buttons["ledgerImportApplyLine"]
        XCTAssertFalse(apply.isEnabled)
        tap(app.buttons[language == "en" ? "Cancel" : "Cancelar"])
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertSummary(both)
        tap(edit)
        XCTAssertEqual(amount.value as? String, "2", "Cancel must discard the invalid amount")
        tap(apply)
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
        screenshot(language == "es" ? "Spanish largest text compact review and reachable confirmation" : "English review and reachable confirmation")
        tap(confirm)
        // The first-list sheet returns through Shop before the new list
        // mounts. Wait for its selected pickup before scrolling for Undo.
        let listTitle = language == "en" ? "Shopping list" : "Lista de compras"
        XCTAssertTrue(app.navigationBars[listTitle].waitForExistence(timeout: 10))
        let pickup = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(pickup.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(pickup.label, destination)
        let count = app.staticTexts["ledger.outstandingCount"]
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertEqual(count.label, language == "en" ? "2 to buy" : "2 por comprar")
        let viewport = visibleFormArea(in: app.windows.firstMatch.frame)
        XCTAssertTrue(viewport.contains(pickup.frame), "The actual named destination should fit above the tabs.")
        XCTAssertTrue(viewport.contains(count.frame))
        XCTAssertLessThanOrEqual(pickup.frame.maxY, count.frame.minY + 1)
        let entry = element("quickGrocery.name")
        XCTAssertTrue(entry.exists && entry.isHittable && viewport.contains(entry.frame))
        let groceries = app.collectionViews.firstMatch
        let firstGrocery = groceries.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-")).firstMatch
        let buyingArea = visibleFormArea(in: groceries.frame)
        if !firstGrocery.exists || !firstGrocery.isHittable || !buyingArea.contains(firstGrocery.frame) {
            app.scrollForm(in: buyingArea.insetBy(dx: 16, dy: 0), upward: true, besideFields: true)
        }
        XCTAssertTrue(firstGrocery.exists && firstGrocery.isHittable && buyingArea.contains(firstGrocery.frame),
                      "The first grocery must fit on screen within one ordinary scroll.")
        XCTAssertTrue(firstGrocery.label.localizedCaseInsensitiveContains(language == "en" ? "apple" : "manzana"))
        if compact { screenshot("Shop - First Spanish grocery and department after one scroll") }
        let undo = app.buttons["ledgerUndoImport"]
        tapVisibleImportUndo(undo, expectedLabel: language == "en" ? "Undo last import · 2 entries" : "Deshacer la última importación · 2 entradas")
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
        let shopTab = tabButton(language == "en" ? "Shop" : "Compras", symbol: "cart")
        XCTAssertTrue(shopTab.isSelected)
        let empty = app.staticTexts[language == "en" ? "Add your first grocery." : "Añade tu primer producto."]
        XCTAssertTrue(empty.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "Undo should return to the empty list without scrolling past pickup settings.")
        XCTAssertFalse(app.buttons["ledgerRecentlyChecked"].exists)
        XCTAssertFalse(app.buttons["ledger.reviewCheckout"].exists)
        screenshot("Shop - Undo returns to the empty list")
        app.terminate()
        launch(language: language, region: region, reset: false, largeDark: language == "es")
        XCTAssertTrue(app.navigationBars[listTitle].waitForExistence(timeout: 10))
        XCTAssertTrue(shopTab.isSelected)
        reveal(pickup)
        XCTAssertEqual(pickup.label, destination)
        XCTAssertEqual(count.label, language == "en" ? "0 to buy" : "0 por comprar")
        reveal(empty)
        XCTAssertTrue(empty.isHittable, "The reopened list should have neither imported grocery.")
    }

    func testQuickUndoRetiresAfterAListOnlyDepartmentChange() {
        launch()
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("Oats\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        openListAfterQuickEntry()
        XCTAssertTrue(app.navigationBars["Shopping list"].waitForExistence(timeout: 8))
        tap(field)
        field.typeText("Milk")
        tap(app.buttons["quickGrocery.add"])
        let quickUndo = app.buttons["quickGrocery.undo"]
        XCTAssertTrue(quickUndo.waitForExistence(timeout: 8))
        XCTAssertTrue(quickUndo.label.contains("Milk"))
        let department = app.buttons["Department for Milk"]
        tap(department)
        tap(app.buttons["Produce"])
        XCTAssertTrue(quickUndo.waitForNonExistence(timeout: 8))
        XCTAssertEqual(department.value as? String, "Produce")
        let protected = app.buttons["ledgerUndoImport"]
        XCTAssertTrue(protected.waitForExistence(timeout: 8))
        XCTAssertEqual(protected.value as? String, "Milk")
        tap(protected)
        let warning = app.alerts.firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 5))
        XCTAssertTrue(warning.staticTexts.matching(NSPredicate(
            format: "label CONTAINS 'Milk' AND NOT label CONTAINS 'Oats'")).firstMatch.exists)
        XCTAssertTrue(warning.buttons["Remove imported entries"].exists)
        screenshot("Shop - Protect a department choice before Undo")
        tap(warning.buttons["Keep entries"])
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect Oats").exists)
        XCTAssertEqual(department.value as? String, "Produce")
    }

    func testImportUndoKeepsAnEarlierManualGroceryOnTheSameList() {
        launch()
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("Oats\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        openListAfterQuickEntry()
        app.renameSelectedPickup("Thursday market")
        tap(app.buttons["ledgerImport"])
        let original = app.textViews["ledgerImportText"]
        tap(original)
        original.typeText("Limes\nMilk")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        let picker = app.buttons["ledgerShopPicker"]
        let undo = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
            "ledgerUndoImport", "Undo last import · 2 entries")).firstMatch
        tapVisibleImportUndo(undo)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect Oats").wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(tabButton("Shop", symbol: "cart").isSelected)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(app.navigationBars["Shopping list"].waitForExistence(timeout: 8))
        XCTAssertTrue(tabButton("Shop", symbol: "cart").isSelected)
        XCTAssertEqual(picker.label, "Thursday market")
        XCTAssertEqual(app.staticTexts["ledger.outstandingCount"].label, "1 to buy")
        let oats = app.fullListGrocery(labeled: "Inspect Oats")
        reveal(oats)
        XCTAssertTrue(oats.isHittable)
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Limes").exists)
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Milk").exists)
        let search = app.textFields["ledgerSearch"]
        tap(search)
        search.typeText("No match\n")
        XCTAssertTrue(app.staticTexts["No active items match your search."].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["ledger.outstandingCount"].label, "1 to buy")
        screenshot("Shop - Search did not remove the oats")
        tap(app.buttons["ledgerClearSearch"])
        tap(app.navigationBars.firstMatch.buttons.firstMatch)
        let count = app.staticTexts["shop.outstandingCount"]
        let namedLink = app.buttons["openPickupList"]
        if count.waitForExistence(timeout: 3) {
            XCTAssertEqual(count.label, "1 to buy")
        } else {
            XCTAssertTrue(namedLink.label.contains("Thursday market"))
            XCTAssertTrue(namedLink.label.contains("1 to buy"))
        }
    }

    private func tapVisibleImportUndo(_ undo: XCUIElement, expectedLabel: String = "Undo last import · 2 entries", file: StaticString = #filePath, line: UInt = #line) {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8), file: file, line: line)
        for _ in 0..<24 {
            let viewport = visibleFormArea(in: list.frame)
            let bounds = undo.exists ? undo.frame : .zero
            if !bounds.isEmpty && viewport.contains(bounds) && undo.isHittable {
                XCTAssertEqual(undo.label, expectedLabel, file: file, line: line)
                XCTAssertGreaterThanOrEqual(bounds.height, 44, file: file, line: line)
                undo.tap()
                return
            }
            app.scrollForm(in: viewport.insetBy(dx: 16, dy: 0), upward: bounds.isEmpty || bounds.minY >= viewport.minY, besideFields: true)
        }
        XCTFail("Import Undo must be fully visible above the tabs.", file: file, line: line)
    }

    func testCompactReviewRetainsBothSkipsAndInStoreDetailsDoesNotPick() {
        for language in ["en", "es"] {
            let spanish = language == "es"
            let words = spanish
                ? ["Manzanas", "Plátanos", "Avena", "Leche", "Huevos", "Zanahorias", "Pasta", "Garbanzos", "Lentejas"]
                : ["Apples", "Bananas", "Oats", "Milk", "Eggs", "Carrots", "Pasta", "Chickpeas", "Lentils"]
            launch(language: language, region: spanish ? "MX" : "US")
            tap(app.buttons["shop.addFirstList"])
            let editor = app.textViews["ledgerImportText"]
            tap(editor)
            editor.typeText(words.prefix(8).joined(separator: "\n"))
            tap(app.buttons["ledgerReviewImport"])
            let commit = app.buttons["ledgerCommitImport"]
            for index in [3, 7] {
                let skip = app.buttons["ledgerImportSkip-\(index)"]
                revealReviewAction(skip, above: commit)
                skip.tap()
            }
            tap(app.buttons["ledgerImportAppend"])
            let append = element("ledgerImportAppendText")
            tap(append)
            append.typeText(words[8])
            let confirmAppend = app.buttons["ledgerImportAppendConfirm"]
            XCTContext.runActivity(named: "Return from append to grocery review (\(language))") { _ in
                tap(confirmAppend)
                XCTAssertTrue(confirmAppend.waitForNonExistence(timeout: 8), "Append sheet did not close")
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8), "Append keyboard stayed open")
                XCTAssertTrue(commit.wait(for: \.isHittable, toEqual: true, timeout: 8))
            }
            let corrected = spanish ? "Leche entera" : "Whole milk"
            XCTContext.runActivity(named: "Edit the fourth grocery using the keyboard (\(language))") { _ in
                let change = app.buttons["ledgerImportEdit-4"]
                revealReviewAction(change, above: commit)
                change.tap()
                XCTAssertTrue(element("ledgerImportOriginal-4").waitForExistence(timeout: 8))
                let name = element("ledgerImportName-4")
                XCTAssertTrue(name.wait(for: \.isHittable, toEqual: true, timeout: 8))
                XCTAssertEqual(name.value as? String, words[3])
                // One tap past the short name places the caret without tapping again during keyboard presentation.
                name.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
                let doneID = "ledgerImport.lineKeyboardDone"
                XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5))
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: words[3].count))
                XCTAssertEqual(name.value as? String, "")
                app.typeText(corrected)
                XCTAssertEqual(name.value as? String, corrected)
                let apply = app.buttons["ledgerImportApplyLine"]
                tap(apply)
                XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
                XCTAssertTrue(apply.waitForNonExistence(timeout: 8), "The line editor must close before review")
            }
            let summary = app.buttons["ledgerImportSummary"]
            XCTAssertTrue(summary.waitForExistence(timeout: 8))
            XCTAssertTrue((summary.value as? String)?.contains(spanish ? "Incluidos: 7 · Omitidos: 2" : "Selected: 7 · Skipped: 2") == true)
            tap(summary)
            XCTAssertTrue(app.staticTexts[corrected].waitForExistence(timeout: 8))
            tap(app.buttons[spanish ? "Volver a la revisión" : "Back to review"])
            tap(commit)
            // Closing the first-list sheet briefly exposes Shop before the saved list opens.
            let destination = spanish ? "Lista de compras" : "Shopping list"
            XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 10))
            let selected = app.buttons["ledgerShopPicker"]
            XCTAssertTrue(selected.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertEqual(selected.label, destination)
            tap(app.collectionViews.buttons["ledgerInStore"])
            let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                       "inStoreCheck-", corrected)).firstMatch
            reveal(check)
            let id = String(check.identifier.dropFirst("inStoreCheck-".count))
            let details = app.buttons["tripDetails-" + id]
            XCTAssertTrue(details.isHittable)
            XCTAssertFalse(details.frame.intersects(check.frame))
            XCTAssertGreaterThanOrEqual(details.frame.height, 44)
            tap(details)
            let bar = app.navigationBars[spanish ? "Detalles del artículo" : "Item details"]
            XCTAssertTrue(bar.waitForExistence(timeout: 8))
            tap(bar.buttons[spanish ? "Listo" : "Done"])
            XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 8))
            check.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: 0.5)).tap()
            let undo = app.buttons["inStoreUndo"]
            XCTAssertTrue(undo.waitForExistence(timeout: 8))
            XCTAssertTrue(undo.label.contains(corrected), undo.label)
            tap(undo)
            XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 8))
            app.terminate()
        }
    }

    func testSpanishLongListSkipKeepsTheMangoVisibleAndOriginalYogurtWordingSeparate() {
        let wording = "2 mangos\n2 mango\ncilantro\n2 yogures naturales\n1 kg arroz\n1 pan integral\n1 oat milk\n1 lata de garbanzos"
        UIPasteboard.general.string = wording
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL", "-UIUserInterfaceStyle", "Dark"]
        app.launch()
        tap(tabButton("Compras", symbol: "cart"))
        tap(app.buttons["shop.addFirstList"])
        let paste = app.buttons["Pegar lista"]
        reveal(paste)
        paste.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).tap()
        let editor = app.textViews["ledgerImportText"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", wording), object: editor)], timeout: 8), .completed)
        tap(app.buttons["ledgerReviewImport"])

        let summary = element("ledgerImportSummary")
        let commit = app.buttons["ledgerCommitImport"]
        let skip = app.buttons["ledgerImportSkip-2"]
        revealReviewAction(skip, above: commit)
        XCTAssertEqual(skip.label, "Omitir mango")
        skip.tap()
        let include = app.buttons["ledgerImportInclude-2"]
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard include.exists && include.isHittable && summary.exists && commit.exists else { return false }
            let totals = "Lista de compras · Incluidos: 7 · Omitidos: 1"
            let aboveFooter = min(summary.frame.minY, commit.frame.minY)
            return (summary.label == totals || summary.value as? String == totals) &&
                include.frame.midY > self.app.navigationBars.firstMatch.frame.maxY && include.frame.midY < aboveFooter
        }, object: nil)
        // No reveal or corrective swipe between tapping Omitir and reading the skipped row.
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed)
        XCTAssertEqual(include.label, "Incluir mango")
        screenshot("Spanish skipped mango remains visible in eight-line review")

        let edit = app.buttons["ledgerImportEdit-4"]
        revealReviewAction(edit, above: commit)
        tap(edit)
        let amount = app.textFields["ledgerImportAmount-4"]
        amount.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(amount.value as? String, "2")
        amount.typeText(XCUIKeyboardKey.delete.rawValue + "3")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "3"), object: amount)], timeout: 5), .completed)
        XCTAssertGreaterThan(amount.frame.midY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThan(amount.frame.midY, app.keyboards.firstMatch.frame.minY)
        tap(app.buttons["ledgerImport.lineKeyboardDone"])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "ledgerImport.lineKeyboardDone"))
        let source = app.staticTexts["ledgerImportOriginal-4"]
        reveal(source)
        XCTAssertEqual(source.label, "Texto original: 2 yogures naturales")
        XCTAssertEqual(amount.value as? String, "3")
        screenshot("Spanish source wording and corrected yogurt quantity")
        tap(app.buttons["ledgerImportApplyLine"])
        tap(commit)
        XCTAssertTrue(app.navigationBars["Lista de compras"].waitForExistence(timeout: 8))
        let yogurt = app.fullListGrocery(labeled: "Ver detalles de yogures naturales")
        reveal(yogurt)
        XCTAssertEqual(yogurt.value as? String, "3 unidades")
    }

    func testSharePreviewClosesToPrivateListWithoutSending() {
        launch()
        let name = "Roasted red peppers"
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText(name)
        tap(app.buttons["quickGrocery.add"])
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerListOptions"])
        // UIKit can expose a single dialog action as two nested buttons.
        let share = app.scrollViews.buttons.matching(identifier: "tripShare.previewCopy").firstMatch
        XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(share.label, "Preview list copy")
        share.tap()
        let row = app.switches.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        let compose = app.buttons["Preview message"]
        XCTAssertFalse(compose.isEnabled)
        XCTAssertGreaterThan(row.frame.width, app.frame.width / 2)
        let label = row.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        let mark = row.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        mark.tap()
        XCTAssertTrue(compose.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(row.value as? String, "1")
        label.tap()
        XCTAssertTrue(compose.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        XCTAssertEqual(row.value as? String, "0")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.79, dy: 0.5)).tap()
        XCTAssertTrue(compose.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        tap(compose)
        let preview = app.staticTexts["tripShareBody"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(preview.label.hasPrefix("Shopping list copy · "))
        XCTAssertTrue(preview.label.contains(name))
        XCTAssertTrue(app.staticTexts["The recipient can read this copy without the app. Later changes stay on your list."].exists)
        XCTAssertFalse(preview.label.contains("Quantity unresolved"))
        tap(app.buttons["tripShare.close"])
        XCTAssertTrue(preview.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Shopping list"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect " + name).waitForExistence(timeout: 8))
        XCTAssertTrue(app.fullListCheck(labeled: "Check " + name).exists)
    }

    func testSettingsSearchFindsBackupAndRestoresTheListAfterANonmatch() {
        launch()
        tap(app.buttons["settings"])
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        screenshot("Settings from Shop")
        tap(app.buttons["settings.search"])
        let field = app.textFields["settings.query"]
        tap(field)
        field.typeText("backup\n")
        let backup = app.buttons["settings.recovery"]
        XCTAssertTrue(backup.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.appearance"].exists)
        screenshot("Search by everyday words")
        tap(backup)
        let destination = app.navigationBars["Data and recovery"]
        XCTAssertTrue(destination.waitForExistence(timeout: 8))
        tap(destination.buttons.firstMatch)
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "backup")
        XCTAssertTrue(backup.isHittable)
        tap(app.buttons["settings.clear"])
        field.typeText("account settings\n")
        XCTAssertTrue(app.buttons["Household requests"].waitForExistence(timeout: 8))
        XCTAssertFalse(backup.exists)
        tap(app.buttons["settings.clear"])
        field.typeText("restore a file\n")
        XCTAssertTrue(backup.waitForExistence(timeout: 8))
        tap(app.buttons["settings.clear"])
        field.typeText("zzqq\n")
        let showAll = app.buttons["settings.showAll"]
        XCTAssertTrue(showAll.waitForExistence(timeout: 8))
        XCTAssertFalse(backup.exists)
        screenshot("Settings search recovery")
        tap(showAll)
        XCTAssertTrue(app.buttons["settings.appearance"].waitForExistence(timeout: 8))
        XCTAssertFalse(field.exists)
        tap(app.buttons["settings.done"])
        XCTAssertTrue(app.navigationBars["Shop"].waitForExistence(timeout: 8))
    }

    func testSpanishSettingsSearchFindsSpellingWithoutAccentAtLargestType() {
        launch(language: "es", region: "MX", largeDark: true)
        tap(app.buttons["settings"])
        tap(app.buttons["settings.search"])
        let search = app.textFields["settings.query"]
        tap(search)
        search.typeText("ortografia\n")
        let corrections = app.buttons["settings.corrections"]
        XCTAssertTrue(corrections.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["settings.showAll"].exists)
        screenshot("Spelling by synonym at largest text")
        tap(corrections)
        let editor = app.navigationBars["Correcciones de escritura"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        tap(editor.buttons.firstMatch)
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "ortografia")
        tap(app.buttons["settings.search"])
        XCTAssertTrue(app.buttons["settings.appearance"].waitForExistence(timeout: 8))
    }

    func testSpanishSettingsExposeAppearanceAndAppLanguageAtLargestType() {
        launch(language: "es", region: "MX", largeDark: true)
        tap(app.buttons["settings"])
        let form = app.collectionViews.firstMatch
        XCTAssertTrue(app.navigationBars["Configuración"].waitForExistence(timeout: 8))
        let appearance = form.buttons["settings.appearance"]
        reveal(appearance)
        XCTAssertEqual(appearance.label, "Apariencia")
        XCTAssertEqual(appearance.value as? String, "Oscuro")
        tap(appearance)
        let dark = app.buttons["Oscuro"]
        XCTAssertTrue(dark.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Claro"].exists)
        XCTAssertTrue(app.buttons["Usar la apariencia del iPhone"].exists)
        screenshot("Settings appearance options — Mexican Spanish, Dark, largest type")
        dark.tap()
        let language = form.buttons["settings.language"]
        reveal(language)
        XCTAssertTrue(language.label.contains("Idioma de la app: Español"))
        XCTAssertTrue(language.label.contains("Abrir la configuración del iPhone"))
        screenshot("Settings — Mexican Spanish, Dark, largest type")
    }

    func testOfflineHelpSearchKeepsMexicanSpanishQueryAndRestoresTopics() {
        launch(language: "es", region: "MX", largeDark: true)
        tap(app.buttons["settings"])
        let settings = app.navigationBars["Configuración"]
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        let appearance = app.buttons["settings.appearance"]
        XCTAssertTrue(appearance.isHittable)
        screenshot("Kitchen 3 Settings — device preferences first — es-MX AX5")
        tap(app.buttons["settings.help"])
        let help = app.navigationBars["Ayuda"]
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        let search = app.textFields["help.search"]
        tap(search)
        search.typeText("ticket\n")
        let pantry = app.buttons["help.topic.pantry"]
        reveal(pantry)
        screenshot("Kitchen 3 offline Help — ticket result — es-MX AX5")
        tap(pantry)
        let article = app.navigationBars["Llevar el control de alimentos en Despensa"]
        XCTAssertTrue(article.waitForExistence(timeout: 8))
        tap(article.buttons.firstMatch)
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "ticket")
        XCTAssertTrue(pantry.exists)
        let draft = app.buttons["help.topic.receiptDraft"]
        reveal(draft)
        tap(draft)
        let draftArticle = app.navigationBars["Cómo continuar un borrador de recibo"]
        XCTAssertTrue(draftArticle.waitForExistence(timeout: 8))
        tap(draftArticle.buttons.firstMatch)
        XCTAssertEqual(search.value as? String, "ticket")
        tap(app.buttons["help.search.clear"])
        tap(search)
        search.typeText("celular perdido\n")
        tap(app.buttons["help.topic.lostDevice"])
        let lostDevice = app.navigationBars["Dispositivo perdido"]
        XCTAssertTrue(lostDevice.waitForExistence(timeout: 8))
        tap(lostDevice.buttons.firstMatch)
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "celular perdido")
        tap(app.buttons["help.search.clear"])
        tap(search)
        search.typeText("zzqq\n")
        let noMatch = app.staticTexts["help.search.empty"]
        XCTAssertTrue(noMatch.waitForExistence(timeout: 8))
        let showAll = app.buttons["help.search.showAll"]
        reveal(showAll)
        screenshot("Kitchen 3 offline Help — empty and recovery — es-MX AX5")
        tap(showAll)
        XCTAssertFalse(noMatch.exists)
        XCTAssertTrue(app.buttons["help.topic.list"].waitForExistence(timeout: 8))
        tap(help.buttons.firstMatch)
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        tap(app.buttons["settings.done"])
        XCTAssertTrue(app.navigationBars["Compras"].waitForExistence(timeout: 8))
    }

    func testHouseholdHelpShowsPrivateSharingBeforeDetailedPermissions() {
        launch(language: "es")
        tap(app.buttons["settings"])
        func openRow(_ identifier: String, from screen: String, to destination: String) {
            let navigation = app.navigationBars[screen]
            XCTAssertTrue(navigation.waitForExistence(timeout: 8))
            let form = app.collectionViews.firstMatch
            XCTAssertTrue(form.waitForExistence(timeout: 8))
            let row = form.buttons[identifier]
            for attempt in 0...8 {
                let bounds = form.frame.intersection(app.frame)
                let top = max(bounds.minY, navigation.frame.maxY)
                let viewport = CGRect(x: bounds.minX, y: top, width: bounds.width,
                                      height: max(0, bounds.maxY - top)).insetBy(dx: 0, dy: 12)
                let frame = row.exists ? row.frame : .zero
                // A native link can be hittable while its center is below the sheet.
                if !frame.isEmpty && viewport.contains(frame) && row.isHittable {
                    row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 8),
                                  "Tapping the visible row must open \(destination).")
                    return
                }
                if attempt == 8 { break }
                if !frame.isEmpty && frame.midY < viewport.midY { form.swipeDown(velocity: .slow) }
                else { form.swipeUp(velocity: .slow) }
            }
            XCTFail("Could not reveal the complete \(identifier) row in \(screen).")
        }
        openRow("settings.help", from: "Configuración", to: "Ayuda")
        openRow("help.topic.household", from: "Ayuda", to: "Compartir en el hogar")
        // SwiftUI can apply the guide's identifier to both text nodes. Find
        // the instruction by the action the shopper will look for instead.
        let share = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Vista previa de la lista")).firstMatch
        reveal(share)
        XCTAssertTrue(share.label.hasPrefix("Agrega un producto primero. En Lista de compras, abre Opciones de la lista (…) y después Vista previa de la lista."))
        XCTAssertTrue(share.label.contains("revisa el mensaje antes de elegir un destinatario"))
        XCTAssertTrue(share.label.contains("Podrá leerlo sin la app. Los cambios posteriores son privados."))
        screenshot("Spanish Help private list preview guidance")

        let permissions = app.buttons["help.householdPermissions"]
        let article = app.collectionViews.firstMatch
        XCTAssertTrue(article.exists)
        // When the form has not mounted the disclosure yet, search only below the visible sharing instructions.
        for _ in 0..<8 {
            if permissions.exists {
                if share.exists && !share.frame.isEmpty && !permissions.frame.isEmpty {
                    XCTAssertLessThanOrEqual(share.frame.maxY, permissions.frame.minY, "Private sharing instructions must precede detailed permissions.")
                }
                if permissions.isHittable { break }
            }
            article.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(permissions.exists && permissions.isHittable)
        XCTAssertEqual(permissions.label, "Solicitudes y permisos")
        XCTAssertEqual(permissions.value as? String, "Contraído")
        XCTAssertGreaterThanOrEqual(permissions.frame.height, 44)
        XCTAssertGreaterThan(permissions.frame.width, article.frame.width / 2)
        let rule = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
                                                        "los presupuestos del hogar siguen siendo privados")).firstMatch
        XCTAssertFalse(rule.exists)
        permissions.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertEqual(permissions.value as? String, "Expandido")
        reveal(rule)
        screenshot("Spanish Help expanded household permissions")
        let safety = article.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
                                                          "Para reportar un mensaje compartido")).firstMatch
        reveal(safety)
        XCTAssertTrue(safety.label.contains("Reportar o bloquear") && safety.label.contains("Revisar solicitudes de la familia"))
    }

    func testEmptyShopToolsRevealFamilySharingAndReturnToPrivateDraft() {
        launch(language: "es", largeDark: true)
        let name = element("quickGrocery.name")
        tap(name)
        name.typeText("peras")
        XCTAssertEqual(name.value as? String, "peras")

        // Start the family settings journey from a cold-restored private Shop draft.
        app.terminate()
        launch(language: "es", reset: false, largeDark: true)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "peras"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.keyboardDone"))
        XCTAssertTrue(name.isHittable)
        XCTAssertTrue(app.buttons["quickGrocery.add"].isEnabled)
        XCTAssertTrue(app.buttons["shop.addFirstList"].exists)

        let family = app.shopToolButton("shop.familySharing")
        XCTAssertTrue(family.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(shopViewport.contains(family.frame),
                      "Expanding More shopping tools should reveal the entire first action.")
        XCTAssertEqual(family.label, "Configuración del hogar")
        family.tap()

        let requests = app.buttons["Solicitudes del hogar"]
        XCTAssertTrue(requests.waitForExistence(timeout: 8))
        tap(app.buttons["guardian.familyGuide"])
        let scope = app.staticTexts["guardian.familyGuide.scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 8))
        XCTAssertTrue(scope.label.contains("sus propias solicitudes"))
        tap(app.buttons["guardian.familyGuide.settings"])
        tap(requests)
        let household = app.navigationBars["Hogar"]
        XCTAssertTrue(household.waitForExistence(timeout: 8))
        tap(household.buttons.element(boundBy: 0))
        tap(app.buttons["settings.done"])

        // The draft is at the top of Shop. UIKit gives the offscreen text view an empty frame.
        let shop = app.scrollViews["shopContentScroll"]
        for _ in 0..<8 {
            if name.isHittable { break }
            shop.swipeDown()
        }
        XCTAssertTrue(name.isHittable)
        XCTAssertEqual(name.value as? String, "peras")
        XCTAssertTrue(app.buttons["shop.addFirstList"].exists)
    }

    func testSpanishFamilyGuideReturnsToTheSameTwoUncheckedGroceries() {
        launch(language: "es")
        let list = openSpanishFamilyGroceries()
        let originalRows = spanishFamilyUncheckedRows()
        XCTAssertEqual(originalRows.count, 2)
        let options = app.buttons["ledgerListOptions"]
        tap(options)
        let familyGuide = app.buttons["Permisos de menores"]
        XCTAssertTrue(familyGuide.waitForExistence(timeout: 5))
        XCTAssertTrue(familyGuide.isHittable, "Family help should be visible when list options open.")
        familyGuide.tap()
        let guide = app.navigationBars["Permisos de menores"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        let scope = app.staticTexts["guardian.familyGuide.scope"]
        reveal(scope)
        XCTAssertTrue(scope.label.contains("sus propias solicitudes"))
        XCTAssertTrue(scope.label.contains("presupuesto del hogar es privado"))
        let start = app.staticTexts["guardian.familyGuide.start"]
        reveal(start)
        XCTAssertTrue(start.label.contains("Solicitudes del hogar") && start.label.contains("Controles del tutor"))
        let help = app.staticTexts["guardian.familyGuide.joinHelp"]
        reveal(help)
        XCTAssertTrue(help.label.contains("Soporte") && help.label.contains("códigos de acceso"))
        let offline = app.staticTexts["guardian.familyGuide.offline"]
        reveal(offline)
        // The ordinary Debug scheme uses the companion Help address from config/staging.json.
        XCTAssertEqual(offline.label, "Puedes consultar esta guía en este iPhone sin conexión a internet.")
        let online = element("guardian.familyGuide.online")
        reveal(online)
        XCTAssertTrue(online.isHittable)
        XCTAssertEqual(online.label, "Leer la guía familiar en línea")
        tap(app.buttons["guardian.familyGuide.support"])
        let support = app.navigationBars["Soporte"]
        XCTAssertTrue(support.waitForExistence(timeout: 6))
        tap(support.buttons.element(boundBy: 0))
        XCTAssertTrue(guide.waitForExistence(timeout: 6))
        tap(app.buttons["guardian.familyGuide.done"])
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        XCTAssertEqual(spanishFamilyUncheckedRows(), originalRows)

        tap(app.buttons["ledgerListOptions"])
        // The native list-options dialog can expose the same action through its
        // wrapper and its button. Older iOS versions expose only the visible title.
        let householdSettings = app.buttons.matching(identifier: "ledger.householdSettings").firstMatch
        let titledSettings = app.buttons.matching(identifier: "Configuración del hogar").firstMatch
        tap(householdSettings.exists ? householdSettings : titledSettings)
        let settingsDone = app.buttons["settings.done"]
        XCTAssertTrue(settingsDone.waitForExistence(timeout: 8))
        tap(settingsDone)
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        XCTAssertEqual(spanishFamilyUncheckedRows(), originalRows)

        tap(app.buttons["ledgerInStore"])
        tap(app.buttons["inStoreTripOptions"])
        tap(app.buttons["guardian.familyGuide"])
        XCTAssertTrue(guide.waitForExistence(timeout: 6))
        tap(app.buttons["guardian.familyGuide.done"])
        XCTAssertTrue(app.buttons["inStoreTripOptions"].waitForExistence(timeout: 6))

        app.terminate()
        launch(language: "es", reset: false)
        if !list.waitForExistence(timeout: 5) {
            let openList = app.buttons["openPickupList"]
            XCTAssertTrue(openList.waitForExistence(timeout: 8), app.debugDescription)
            tap(openList)
        }
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        XCTAssertEqual(spanishFamilyUncheckedRows(), originalRows)
    }

    func testFamilyPermissionGuideExplainsChildScopeAndGuardianStartOffline() {
        launch(language: "es", region: "MX", largeDark: true)
        let list = openSpanishFamilyGroceries()
        let originalRows = spanishFamilyUncheckedRows()
        XCTAssertEqual(originalRows.count, 2)
        screenshot("Shopping list before family help — Mexican Spanish, Dark, largest type")
        let back = list.buttons["Compras"]
        tap(back.exists ? back : list.buttons["BackButton"])
        tap(app.buttons["settings"])
        let entry = app.buttons["guardian.familyGuide"]
        reveal(entry)
        let startTime = ProcessInfo.processInfo.systemUptime
        entry.tap()
        let guide = app.navigationBars["Permisos de menores"]
        XCTAssertTrue(guide.waitForExistence(timeout: 8))
        let scope = app.staticTexts["guardian.familyGuide.scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 8))
        let presentationTime = ProcessInfo.processInfo.systemUptime - startTime
        XCTAssertLessThan(presentationTime, 15, "The guide and its role explanation must appear promptly after the tap.")
        XCTAssertTrue(scope.label.contains("sus propias solicitudes"))
        XCTAssertTrue(scope.label.contains("presupuesto del hogar es privado"))
        screenshot("Offline family guide — Mexican Spanish, Dark, largest type")
        let start = app.staticTexts["guardian.familyGuide.start"]
        reveal(start)
        XCTAssertTrue(start.label.contains("Solicitudes del hogar"))
        XCTAssertTrue(start.label.contains("Controles del tutor"))
        let offline = app.staticTexts["guardian.familyGuide.offline"]
        reveal(offline)
        XCTAssertTrue(offline.label.contains("sin conexión a internet"))
        tap(app.buttons["guardian.familyGuide.support"])
        XCTAssertTrue(app.navigationBars["Soporte"].waitForExistence(timeout: 8))
        tap(app.buttons["guardian.familyGuide.exitSupport"])
        XCTAssertTrue(element("quickGrocery.name").waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Configuración"].waitForNonExistence(timeout: 8))
        XCTAssertTrue(guide.waitForNonExistence(timeout: 8))
        tap(app.buttons["openPickupList"])
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        XCTAssertEqual(spanishFamilyUncheckedRows(), originalRows)
        screenshot("Shopping list after family help — Mexican Spanish, Dark, largest type")
    }

    private let spanishFamilyGroceries = ["pan", "peras"]

    private func openSpanishFamilyGroceries() -> XCUIElement {
        let field = element("quickGrocery.name")
        for name in spanishFamilyGroceries {
            tap(field)
            field.typeText(name + "\n")
            let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                         "quickGrocery.undo", name)).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
        }
        openListAfterQuickEntry()
        let list = app.navigationBars["Lista de compras"]
        XCTAssertTrue(list.waitForExistence(timeout: 8))
        return list
    }

    private func spanishFamilyUncheckedRows() -> Set<String> {
        Set(spanishFamilyGroceries.map { name in
            let check = app.fullListCheck(labeled: "Marcar " + name)
            reveal(check)
            XCTAssertTrue(check.isHittable)
            XCTAssertTrue(check.identifier.hasPrefix("ledgerCheck-"))
            return check.identifier
        })
    }

    func testAccountDeletionSettingsExplainsScopeInEnglishAndSpanishBeforeSignIn() {
        for language in ["en", "es"] {
            launch(language: language)
            tap(app.buttons["settings"])
            tap(app.buttons[language == "en" ? "Household requests" : "Solicitudes del hogar"])
            let configured = !app.staticTexts[language == "en" ? "Household sign-in is unavailable" : "No se puede iniciar sesión en el hogar"].exists
            tap(app.buttons["household.accountDeletion"])
            let title = language == "en" ? "Account deletion" : "Eliminación de la cuenta"
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            let unavailable = language == "en" ? "Account deletion is unavailable on this iPhone. Open Support in Settings for help." :
                "La eliminación de cuentas no está disponible en este iPhone. Para obtener ayuda, abre Soporte en Configuración."
            let signIn = language == "en" ? "Sign in to your adult account to review deletion. Saved receipts can be checked after sign-out." :
                "Inicia sesión con tu cuenta de adulto para revisar la eliminación. Puedes consultar los comprobantes guardados después de cerrar sesión."
            reveal(app.staticTexts.matching(NSPredicate(format: "label == %@", configured ? signIn : unavailable)).firstMatch)
            let renewal = language == "en" ?
                "If you have an App Store subscription, cancel it before deleting your account to avoid future charges. Apple can continue billing after you delete this account." :
                "Si tienes una suscripción del App Store, cancélala antes de eliminar tu cuenta para evitar cargos futuros. Apple puede seguir cobrándote después de que elimines esta cuenta."
            reveal(app.staticTexts.matching(NSPredicate(format: "label == %@", renewal)).firstMatch)
            XCTAssertFalse(app.buttons[language == "en" ? "Request permanent deletion" : "Solicitar la eliminación permanente"].exists)
            screenshot("Account-deletion-scope-" + language)
            app.terminate()
        }
    }

    func testFirstSharedTextCreatesANamedListAndReturnsToExplicitReviewInBothLanguages() {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--shared-text-inbox-fixture",
                "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
            app.launch()
            tap(tabButton(spanish ? "Compras" : "Shop", symbol: "cart"))
            tap(app.buttons["shop.sharedGroceryDrafts"])
            let create = app.buttons["sharedText.createList"]
            XCTAssertTrue(create.waitForExistence(timeout: 8))
            XCTAssertEqual(create.label, spanish ? "Crear lista de compras" : "Create shopping list")
            tap(create)
            tap(app.navigationBars.buttons[spanish ? "Cancelar" : "Cancel"])
            XCTAssertTrue(create.waitForExistence(timeout: 5))
            let draftID = "sharedText.discard.42980000-0000-4000-8000-000000000001"
            XCTAssertTrue(app.buttons[draftID].exists)
            tap(create)
            let name = app.descendants(matching: .any).matching(identifier: "ledgerShopName").firstMatch
            tap(name)
            name.typeText("Lista de Ana")
            tap(app.buttons["ledger.shopName.done"])
            tap(app.buttons["ledgerCreateShop"])
            XCTAssertTrue(app.buttons[draftID].waitForExistence(timeout: 8))
            tap(app.buttons["sharedText.review.42980000-0000-4000-8000-000000000001"])
            XCTAssertTrue(app.staticTexts["Lista de Ana"].waitForExistence(timeout: 5))
            let wording = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Arroz y frijoles")).firstMatch
            XCTAssertTrue(wording.exists)
            tap(app.navigationBars.buttons[spanish ? "Cancelar" : "Cancel"])
            XCTAssertTrue(app.buttons[draftID].waitForExistence(timeout: 8))
            app.terminate()
        }
    }

    func testSharedTextDraftCanCancelDiscardAndConfirmOnlyThatDraftInBothLanguages() {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--shared-text-inbox-fixture",
                "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
            app.launch()
            tap(tabButton(spanish ? "Compras" : "Shop", symbol: "cart"))
            tap(app.buttons["shop.sharedGroceryDrafts"])
            let source = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Arroz y frijoles")).firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 8), app.debugDescription)
            let discard = app.buttons["sharedText.discard.42980000-0000-4000-8000-000000000001"]
            tap(discard)
            let alert = app.alerts.firstMatch
            let confirm = alert.buttons.matching(identifier: "sharedText.confirmDiscard").firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            screenshot("Shared grocery draft discard review - " + (spanish ? "es-MX" : "en-US"))
            alert.buttons[spanish ? "Cancelar" : "Cancel"].tap()
            XCTAssertTrue(source.exists)
            tap(discard)
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            confirm.tap()
            XCTAssertTrue(discard.waitForNonExistence(timeout: 8))
            app.terminate()
        }
    }

    func testBulkSelectionProducesOnlyTheChosenSpanishCookCopy() {
        let chosen = "Arroz para hoy", other = "Arroz para mañana"
        launch(language: "es", region: "MX")
        for title in [chosen, other] {
            openEmptyComparison()
            enterComparison(item: title, firstQuantity: "8", cap: "30")
            compare()
            saveAndAssertDurableStatus(savedLabel: "Guardado en este iPhone")
            app.navigationBars.buttons.firstMatch.tap()
        }
        tap(tabButton("Historial", symbol: "clock.arrow.circlepath"))
        tap(app.buttons["records.recovery"])
        let selectAll = app.buttons["Seleccionar todos los registros disponibles"]
        tap(selectAll)
        let source = app.switches.matching(NSPredicate(format: "label == %@ AND identifier BEGINSWITH 'records.source.'", chosen)).firstMatch
        // Selecting everything inserts copy controls above the records. SwiftUI
        // creates the next source switch only when its row enters the viewport.
        reveal(source)
        XCTAssertEqual(source.value as? String, "1")
        let recordID = String(source.identifier.dropFirst("records.source.".count))
        let cookCopy = app.buttons["records.onlyCookCopy." + recordID]
        reveal(cookCopy)
        let copyValue = (cookCopy.value as? String) ?? ""
        XCTAssertTrue(copyValue.contains(chosen), copyValue)
        XCTAssertFalse(copyValue.contains(other), copyValue)
        tap(cookCopy)
        tap(app.buttons["records.readablePreview"])
        let preview = element("records.readableText")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(preview.label.contains(chosen))
        XCTAssertFalse(preview.label.contains(other))
        XCTAssertFalse(preview.label.contains("$"))
        screenshot("Solo un registro en la copia para cocinar")
        tap(app.buttons["records.discardFile"])
        tap(app.buttons["records.clearSelection"])
        XCTAssertFalse(app.buttons["records.saveFile"].exists)
    }

    func testOwnerExportReviewAndCancelledDeletionPreserveComparisonAfterRestart() throws {
        let title = "Fictional recovery rice"
        launch()
        openEmptyComparison()
        enterComparison(item: title, firstQuantity: "8", cap: "30")
        compare()
        saveAndAssertDurableStatus()
        tap(tabButton("History", symbol: "clock.arrow.circlepath"))
        tap(app.buttons["records.recovery"])
        XCTAssertTrue(app.navigationBars["Data and recovery"].waitForExistence(timeout: 5))

        let delete = app.buttons["Delete this source"]
        reveal(delete)
        let deleteValue = try XCTUnwrap(delete.value as? String)
        XCTAssertTrue(deleteValue.contains(title) && deleteValue.contains("Pack comparison"), deleteValue)
        tap(delete)
        let confirmation = app.alerts[title]
        XCTAssertTrue(confirmation.buttons["Delete from this iPhone"].waitForExistence(timeout: 5))
        let cancel = confirmation.buttons["Cancel"]
        XCTAssertTrue(cancel.isHittable, "A destructive confirmation must offer an explicit, reachable Cancel action")
        screenshot("Local-deletion-confirmation-with-cancel")
        cancel.tap()
        XCTAssertTrue(app.switches[title].exists, "Cancelling deletion must retain the source")
        tap(app.buttons["Select all available records"])
        tap(app.buttons["records.clearSelection"])
        XCTAssertFalse(app.buttons["Prepare readable owner export"].exists)
        tap(app.buttons["Select all available records"])

        let ownerExport = app.buttons["Prepare readable owner export"]
        reveal(ownerExport)
        XCTAssertFalse(ownerExport.isEnabled, "Private export requires an explicit acknowledgement")
        let acknowledgement = app.switches["I understand a readable owner export includes private record data."]
        reveal(acknowledgement)
        XCTAssertEqual(acknowledgement.value as? String, "0")
        // On iOS 17 the switch accessibility frame spans the entire labeled row.
        let nativeSwitch = acknowledgement.switches.firstMatch
        (nativeSwitch.exists ? nativeSwitch : acknowledgement).tap()
        XCTAssertEqual(acknowledgement.value as? String, "1")
        XCTAssertTrue(ownerExport.isEnabled)
        tap(ownerExport)
        let previewRow = app.buttons["records.readablePreview"]
        let saveFile = app.buttons["records.saveFile"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: previewRow)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, "Preparing a readable file must reveal its preview without scrolling")
        XCTAssertTrue(app.staticTexts["Private owner file ready"].exists)
        XCTAssertFalse(app.staticTexts["Redacted copy ready"].exists)
        XCTAssertTrue(saveFile.exists)
        XCTAssertLessThanOrEqual(previewRow.frame.maxY, saveFile.frame.minY + 1)
        previewRow.tap()
        let preview = app.staticTexts.containing(NSPredicate(format:
            "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", title, "Source:", "Revision:")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5), "The reviewed file must contain the selected source and revision")
        let ownerText = preview.label
        for expected in ["Item-only comparison", "Item cost to buy enough: $6.00", "Item cost to buy enough: $4.00",
                         "Room within the item limit: $26.00", "Lower cost to buy enough for this item"] {
            XCTAssertTrue(ownerText.contains(expected), expected)
        }
        XCTAssertFalse(ownerText.contains("normalizedRequest"))
        screenshot("Private-owner-export-reviewed-with-fictional-data")
        tap(app.buttons["Discard prepared file"])
        XCTAssertFalse(app.buttons["Save file…"].exists, "Discard must remove the prepared export")
        XCTAssertFalse(app.staticTexts["Your file is ready to review and save."].exists)
        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: title)
        assertKnownTotals()
    }

    func testComparisonLibraryCanStartAnotherCalculationSortAndClearAMiss() {
        launch()
        openEmptyComparison()
        enterComparison(item: "Cherries", firstQuantity: "8")
        compare()
        saveAndAssertDurableStatus()
        tap(tabButton("History", symbol: "clock.arrow.circlepath"))
        tap(app.buttons["records.findComparison"])
        tap(app.buttons["records.newComparison"])
        enterComparison(item: "Apricots", firstQuantity: "6")
        compare()
        saveAndAssertDurableStatus()
        tap(app.navigationBars.buttons.firstMatch)
        let rows = app.buttons.matching(identifier: "savedComparison")
        let sort = app.buttons["records.sortComparisons"]
        XCTAssertTrue(sort.waitForExistence(timeout: 8))
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.firstMatch.label.contains("Apricots"))
        tap(sort)
        tap(app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)",
            "Oldest first", XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch)
        XCTAssertTrue(rows.firstMatch.label.contains("Cherries"))
        let search = app.searchFields.firstMatch
        tap(search)
        search.typeText("figs")
        tap(app.buttons["records.clearComparisonSearch"])
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.firstMatch.label.contains("Cherries"))
    }

    func testFindSavedComparisonByItemNameAndReturnToHistoryInSpanishAtLargestText() {
        launch()
        openEmptyComparison()
        enterComparison(item: "Café de prueba", firstQuantity: "8")
        compare()
        saveAndAssertDurableStatus()
        app.terminate()

        launch(language: "es", region: "MX", reset: false, contentSize: .accessibilityExtraExtraExtraLarge)
        tap(tabButton("Historial", symbol: "clock.arrow.circlepath"))
        tap(app.buttons["records.findComparison"])
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        tap(search)
        search.typeText("frijol")
        XCTAssertTrue(app.staticTexts["records.comparisonSearchEmpty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["savedComparison"].exists)
        let clear = search.buttons.firstMatch
        XCTAssertTrue(clear.isHittable)
        clear.tap()
        search.typeText("cafe\n")
        let row = app.buttons["savedComparison"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Café de prueba"))
        screenshot("Kitchen 3 - Saved comparison found in Mexican Spanish at AX5")
        tap(row)
        XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 8))
        let saved = element("comparison.savedCalculation")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.label.contains("Cálculo guardado"), saved.label)
        XCTAssertTrue(saved.label.contains(":"), "The saved time must remain visible with the calculation.")
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        XCTAssertEqual(search.value as? String, "cafe")
        let finder = app.navigationBars["Comparaciones guardadas"]
        // The native search action is named “Cancelar” on iOS 17 and “Cerrar” on iOS 27.
        let dismissSearch = finder.buttons.matching(NSPredicate(format: "label IN %@", ["Cancelar", "Cerrar"])).firstMatch
        XCTAssertTrue(dismissSearch.waitForExistence(timeout: 5))
        dismissSearch.tap()
        XCTAssertTrue(finder.waitForExistence(timeout: 5))
        XCTAssertNotEqual(search.value as? String, "cafe")
        XCTAssertTrue(row.exists)
        tap(finder.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Historial"].waitForExistence(timeout: 5))
    }

    func testHistoryShowsPrivateSourcesAndFreeRecoveryInEnglishAndMexicanSpanish() {
        for spanish in [false, true] {
            launch(language: spanish ? "es" : "en", region: spanish ? "MX" : "US",
                   contentSize: spanish ? .accessibilityExtraExtraExtraLarge : .large)
            let history = spanish ? "Historial" : "History"
            tap(tabButton(history, symbol: "clock.arrow.circlepath"))
            let receipts = app.buttons["records.privateReceipts"]
            XCTAssertTrue(receipts.waitForExistence(timeout: 8))
            reveal(receipts)
            screenshot(spanish ? "Kitchen 2 — History — es-MX AX5" : "Kitchen 2 — History — en-US")
            tap(app.buttons["records.recovery"])
            let title = spanish ? "Datos y recuperación" : "Data and recovery"
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["records.prepareOwnerText"].exists)
            screenshot(spanish ? "Kitchen 2 — Recovery — es-MX AX5" : "Kitchen 2 — Recovery — en-US")
            tap(app.buttons["records.toolDirectory"])
            let restore = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ AND (elementType == %d OR elementType == %d)",
                spanish ? "Recuperar desde un archivo" : "Restore from a file",
                XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch
            XCTAssertTrue(restore.waitForExistence(timeout: 5), app.debugDescription)
            restore.tap()
            let introduction = app.staticTexts["records.restoreIntroduction"]
            let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: introduction)
            XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed, "Jump to the recovery instructions without selecting any file")
            XCTAssertTrue(app.navigationBars[title].exists)
            tap(app.navigationBars[title].buttons.firstMatch)
            XCTAssertTrue(app.navigationBars[history].waitForExistence(timeout: 8))
            tap(app.buttons["records.goToDinners"])
            XCTAssertTrue(tabButton(spanish ? "Cenas" : "Dinners", symbol: "fork.knife").isSelected)
            app.terminate()
        }
    }

    func testConfirmedComparisonDeletionSurvivesRestart() throws {
        launch()
        openEmptyComparison()
        type([("itemName", "Fictional record to delete")])
        type([("needed", "2")])
        openComparisonDisclosure("comparisonStockDisclosure")
        type([("stock", "3")])
        compare()
        assertContains("No packs needed for this item.")
        saveAndAssertDurableStatus()
        tap(tabButton("History", symbol: "clock.arrow.circlepath"))
        tap(app.buttons["records.recovery"])
        tap(app.buttons["Delete this source"])
        tap(app.buttons["Delete from this iPhone"])
        let status = app.staticTexts["records.status"]
        let deletionCompleted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND label == %@",
                                   "The selected source was deleted from this iPhone."), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [deletionCompleted], timeout: 8), .completed)
        screenshot("Confirmed-fictional-source-deletion")
        app.terminate()
        launch(reset: false)
        tap(tabButton("History", symbol: "clock.arrow.circlepath"))
        let start = app.buttons["records.startComparison"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        XCTAssertEqual(start.label, "Compare pack prices, See which pack costs less and save the calculation")
        XCTAssertFalse(app.buttons["records.findComparison"].exists)
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "savedComparison").count, 0)
    }

    func testBackingOutOfComparisonEditsRestoresTheOriginalResultAndSavedStatus() {
        launch()
        openEmptyComparison()
        let recalculate = app.navigationBars.buttons["comparison.recalculate"]
        XCTAssertFalse(recalculate.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("newComparison").waitForExistence(timeout: 5))

        openEmptyComparison()
        type([("itemName", "Avena"), ("needed", "600"), ("aQuantity", "400"), ("aPrice", "3.25"),
              ("bQuantity", "750"), ("bPrice", "5.45")])
        compare()
        let menu = app.buttons["comparison.setAsidePack"]
        revealFullyInComparison(menu)
        menu.tap()
        tap(app.buttons["Pack A"])
        let unsaved = app.buttons["comparison.toolbarSave"]
        let saved = element("comparison.toolbarSaved")

        func backToResult() {
            XCTAssertTrue(recalculate.waitForExistence(timeout: 5))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 5))
            revealFullyInComparison(menu)
            XCTAssertEqual(menu.value as? String, "Pack A")
            XCTAssertTrue(element("aCostSummary").label.contains("$6.50"))
            XCTAssertTrue(element("bCostSummary").label.contains("$5.45"))
        }

        editComparisonResult()
        backToResult()
        XCTAssertTrue(unsaved.exists)
        tap(unsaved)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: "Avena")
        editComparisonResult()
        backToResult()
        XCTAssertTrue(saved.exists)

        editComparisonResult()
        let editedAmount = comparisonInput("aQuantity")
        reveal(editedAmount)
        XCTAssertEqual(editedAmount.value as? String, "400")
        // Tap beyond the existing digits to place the caret at the end.
        editedAmount.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let amountDone = "comparison.done.aQuantity"
        XCTAssertTrue(app.buttons[amountDone].waitForExistence(timeout: 5))
        editedAmount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
        let cleared = editedAmount.value as? String
        XCTAssertTrue(cleared == nil || cleared == "" || cleared == editedAmount.placeholderValue)
        editedAmount.typeText("9")
        XCTAssertEqual(editedAmount.value as? String, "9")
        dismissComparisonKeyboard(amountDone)
        backToResult()
        XCTAssertTrue(saved.exists)
        XCTAssertFalse(unsaved.exists)
        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: "Avena")
        editComparisonResult()
        let amount = comparisonInput("aQuantity")
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "400")
        backToResult()
        XCTAssertTrue(saved.exists)
    }

    func testStandaloneOnePackShowsWholePackCostAndNoCompetitor() {
        launch()
        openEmptyComparison()
        type([("itemName", "Oats"), ("needed", "3"), ("aQuantity", "2"), ("aPrice", "3")])
        tap(app.buttons["comparison.singlePack"])
        let total = element("comparison.singleTotal")
        revealFullyInComparison(total)
        XCTAssertTrue(total.label.contains("$6.00"), total.label)
        XCTAssertFalse(element("bCostSummary").exists)
        XCTAssertFalse(app.buttons["bAddPrice"].exists)
        assertContains("Item-only comparison")
    }

    private func enterTwoPacksWithNext(item: String, first: (String, String), second: (String, String)) {
        // After a Dynamic Type audit, a visible editor can still be waiting for focus.
        // Verify the field and keyboard, then leave them active for the first Next tap.
        type([("itemName", item)], dismissKeyboard: false)
        for (id, literal) in [("needed", "12"), ("aQuantity", first.0), ("aPrice", first.1),
                              ("bQuantity", second.0), ("bPrice", second.1)] {
            let next = app.buttons["comparison.next." + id]
            XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 8))
            next.tap()
            XCTAssertTrue(app.buttons["comparison.done." + id].waitForExistence(timeout: 8))
            let field = comparisonInput(id)
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 8))
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
            for character in literal {
                tapComparisonKey(character, on: keyboard)
            }
            XCTAssertEqual(field.value as? String, literal)
        }
    }

    func testShopNextWalksThePackFieldsAndKeepingAConfirmsTheSameSavingsAfterReopening() {
        launch()
        openEmptyComparison()
        enterTwoPacksWithNext(item: "Tortillas", first: ("6", "2"), second: ("10", "2.60"))
        screenshot("Shop - Pack total over the keyboard")
        tap(app.buttons["comparison.compareWhileEditing"])
        let summary = element("comparisonDecision")
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("$4.00"))
        XCTAssertTrue(element("comparisonUnitDecision").label.contains("Pack B"))
        XCTAssertTrue(element("comparisonCheckoutDifference").label.contains("$1.20"))
        screenshot("Shop - Two six-packs cost less today")
        let keepA = app.buttons["comparison.keep.a"]
        XCTAssertEqual(keepA.label, "Keep Pack A")
        tap(keepA)
        let difference = element("comparison.keptDifference")
        XCTAssertTrue(difference.wait(for: \.label, toEqual: "$1.20 less than Pack B", timeout: 8))
        XCTAssertTrue(summary.label.contains("Pack A"))
        XCTAssertEqual(keepA.label, "Undo keeping Pack A")
        screenshot("Shop - Keep A directly")
        let choices = app.buttons["comparison.setAsidePack"]
        revealFullyInComparison(choices)
        XCTAssertEqual(choices.value as? String, "Pack A")
        tap(app.buttons["comparison.toolbarSave"])
        XCTAssertTrue(element("comparison.toolbarSaved").waitForExistence(timeout: 10))
        app.terminate()
        launch(reset: false)
        let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                     "savedComparison", "Tortillas")).firstMatch
        reveal(saved)
        XCTAssertTrue(saved.label.contains("2 × 6 items"))
        XCTAssertTrue(saved.label.contains("$4.00"))
        screenshot("Shop - Saved pack on the list screen")
        saved.tap()
        XCTAssertTrue(difference.wait(for: \.label, toEqual: "$1.20 less than Pack B", timeout: 8))
        XCTAssertEqual(keepA.label, "Undo keeping Pack A")
        screenshot("Shop - Reopened tortilla savings")
        tap(app.buttons["comparison.keep.b"])
        XCTAssertTrue(difference.wait(for: \.label, toEqual: "$1.20 more than Pack A", timeout: 8))
        tap(app.buttons["comparison.keep.b"])
        XCTAssertTrue(element("comparisonUnitDecision").waitForExistence(timeout: 8))
        XCTAssertTrue(element("comparisonCheckoutDifference").label.contains("$1.20"))
    }

    func testKnownComparisonSavesAndReopensWithItemOnlyLimit() throws {
        launch()
        XCTAssertEqual(app.buttons["newComparison"].label, "Compare pack prices")
        XCTAssertFalse(element("savedComparison").exists)
        openEmptyComparison()
        enterComparison(item: "Family wraps", firstQuantity: "7 1/2", cap: "30", omitPriceFor: "b")
        compare()
        let bar = app.navigationBars.firstMatch
        let save = bar.buttons["comparison.toolbarSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5) && save.isHittable, "Save must be available with the first result")
        XCTAssertEqual(save.label, "Save comparison")
        let addPrice = app.buttons["bAddPrice"]
        XCTAssertEqual(addPrice.label, "Add Pack B price")
        XCTAssertFalse(app.buttons["aAddPrice"].exists)
        tap(addPrice)
        let price = app.textFields["bPrice"]
        XCTAssertTrue(price.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["comparison.done.bPrice"].waitForExistence(timeout: 5))
        price.typeText("2")
        tap(app.buttons["comparison.updatePrice"])
        XCTAssertTrue(price.waitForNonExistence(timeout: 5))
        let unitSummary = element("aCostSummary")
        revealFullyInComparison(unitSummary)
        XCTAssertTrue(unitSummary.label.contains("$0.40 per 1 item"))
        XCTAssertTrue(element("bCostSummary").label.contains("$0.3333 per 1 item"))
        let decision = app.descendants(matching: .any).matching(identifier: "comparisonDecision").firstMatch
        revealFullyInComparison(decision)
        XCTAssertTrue(decision.label.contains("Pack B"))
        assertScope("Item-only comparison")
        assertContains("whole pickup fits your budget")
        assertContains("Confirmed at home for this need: Not entered")
        XCTAssertFalse(app.staticTexts["comparisonNeedAfterStock"].exists)
        screenshot("English-item-scope")
        assertContains("Usable amount in one pack: 7 1/2 items")
        assertContains("Price for one pack (USD): $3.00")
        assertKnownTotals()
        assertContains("Room within the item limit: $26.00")
        screenshot("English-known-item-only-result")
        revealFullyInComparison(app.buttons["saveComparison"])
        XCTAssertTrue(app.buttons["saveComparison"].isHittable)
        tap(save)
        let saved = bar.descendants(matching: .any).matching(identifier: "comparison.toolbarSaved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(saved.label, "Saved on this iPhone")
        XCTAssertFalse(save.exists)
        screenshot("English-saved-result")

        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: "Family wraps")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertFalse(save.exists)
        assertScope("Item-only comparison")
        assertKnownTotals()
        assertSavedStatus("Saved on this iPhone")
        XCTAssertFalse(element("saveComparison").exists)
        screenshot("English-reopened-same-result")
        editComparisonResult()
        let savedYield = app.textFields["aQuantity"]
        reveal(savedYield)
        XCTAssertEqual(savedYield.value as? String, "7 1/2")
        let recalculate = app.navigationBars.buttons["comparison.recalculate"]
        XCTAssertTrue(recalculate.isHittable, "Review edited inputs without scrolling through both packs")
        recalculate.tap()
        XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 5))
        revealFullyInComparison(element("comparisonSourceNote"))
        XCTAssertFalse(app.buttons["saveComparison"].exists, "Reviewing the same values must keep the saved result")
        assertSavedStatus("Saved on this iPhone")
    }

    func testCurrencyMenuAcceptsEitherEdgeAtLargestSpanishText() {
        launch(language: "es", contentSize: .accessibilityExtraExtraExtraLarge)
        openEmptyComparison()
        let picker = app.groceryCurrencyPicker("comparison.currency")
        // The row can report as hittable even when the pinned Compare action
        // covers both edges. Recheck its bounds as the currency name reflows.
        revealComparisonInput(picker, scrollUpToFind: true)
        XCTAssertTrue(comparisonInputViewport().contains(picker.frame))
        XCTAssertEqual(picker.label, "Moneda")
        XCTAssertEqual(picker.value as? String, "Dólares estadounidenses (USD)")
        XCTAssertGreaterThanOrEqual(picker.frame.height, 44)
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
        app.selectGroceryCurrency(code: "MXN", label: "Pesos mexicanos (MXN)")
        XCTAssertEqual(picker.value as? String, "Pesos mexicanos (MXN)")
        revealComparisonInput(picker, scrollUpToFind: true)
        XCTAssertTrue(comparisonInputViewport().contains(picker.frame))
        screenshot("Shop - Currency at largest Spanish text")
        picker.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        app.selectGroceryCurrency(code: "USD", label: "Dólares estadounidenses (USD)")
        XCTAssertEqual(picker.value as? String, "Dólares estadounidenses (USD)")
    }

    func testMexicanSpanishPackVerdictSeparatesCheckoutAndUnitPriceAtLargestText() {
        launch(language: "es", region: "MX", largeDark: true)
        openEmptyComparison()
        for entry in [("itemName", "Huevos"), ("needed", "6"), ("aQuantity", "6"), ("aPrice", "32"),
                      ("bQuantity", "12"), ("bPrice", "48")] {
            if entry.0 == "bQuantity" {
                type([entry]) { digit, field in
                    let viewport = self.comparisonInputViewport()
                    XCTAssertTrue(field.isHittable)
                    XCTAssertTrue(viewport.contains(CGPoint(x: field.frame.midX, y: field.frame.maxY - 22)),
                                  "Pack B must stay above the keyboard as soon as its first digit is entered.")
                    self.screenshot("Shop - Spanish Pack B after digit " + digit)
                }
            } else {
                type([entry])
            }
        }
        compare()

        let scope = element("comparisonPackScope")
        revealFullyInComparison(scope)
        XCTAssertTrue(scope.label.localizedCaseInsensitiveContains("un solo tamaño"), scope.label)
        let checkout = element("comparisonDecision")
        revealFullyInComparison(checkout)
        XCTAssertTrue(checkout.label.localizedCaseInsensitiveContains("Paquete A"), checkout.label)
        XCTAssertTrue(checkout.label.contains("MXN"), checkout.label)
        XCTAssertTrue(checkout.label.contains("32.00"), checkout.label)
        screenshot("Seis huevos — gasto de hoy — es-MX AX5")

        let unitPrice = element("comparisonUnitDecision")
        revealFullyInComparison(unitPrice)
        XCTAssertTrue(unitPrice.label.localizedCaseInsensitiveContains("Paquete B"), unitPrice.label)
        XCTAssertTrue(unitPrice.label.contains("4.00"), unitPrice.label)
        screenshot("Menor precio por unidad — es-MX AX5")
        let largerPack = element("bCostSummary")
        reveal(largerPack)
        XCTAssertTrue(largerPack.label.contains("48.00"), largerPack.label)
        XCTAssertTrue(largerPack.label.contains("4.00"), largerPack.label)
        screenshot("Precio por huevo del paquete de doce — es-MX AX5")

        let choices = app.buttons["comparison.setAsidePack"]
        revealFullyInComparison(choices)
        choices.tap()
        app.buttons["Paquete B"].tap()
        // The decision is above the picker, several screens away at AX5.
        let results = element("comparisonResultsScroll")
        for _ in 0..<12 where !checkout.exists || !checkout.isHittable {
            results.swipeDown(velocity: .slow)
        }
        revealFullyInComparison(checkout)
        XCTAssertTrue(checkout.label.contains("Paquete B"), checkout.label)
        let keptCost = element("comparison.singleTotal")
        revealFullyInComparison(keptCost)
        XCTAssertTrue(keptCost.label.contains("48.00"), keptCost.label)
        XCTAssertFalse(element("comparisonCheckoutDifference").exists)
        XCTAssertFalse(unitPrice.exists)
        XCTAssertTrue(element("comparison.keptDifference").label.contains("Paquete A"))
        screenshot("Shop - Spanish total for the chosen twelve pack")

    }

    func testPesoComparisonReopensInEnglishAfterSpanishUSSelection() {
        launch(language: "es")
        openEmptyComparison()
        let picker = app.groceryCurrencyPicker("comparison.currency")
        revealComparisonInput(picker, scrollUpToFind: true)
        assertGroceryCurrency("USD", in: picker)
        picker.tap()
        app.selectGroceryCurrency(code: "MXN", label: "Pesos mexicanos (MXN)")

        let item = "Tortillas de maíz"
        enterCurrencyComparison(item: item)
        compare()
        assertContains("Moneda: MXN")
        saveAndAssertDurableStatus(savedLabel: "Guardado en este iPhone")

        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: item)
        assertComparisonAmounts(code: "MXN", locale: "en_US")
        editComparisonResult()
        reveal(picker)
        assertGroceryCurrency("MXN", in: picker)
        XCTAssertFalse(picker.isEnabled, "Changing the currency would relabel the saved prices.")
    }

    func testDollarComparisonStaysUSDWhenReopenedInMexico() {
        launch()
        openEmptyComparison()
        let item = "Corn tortillas"
        enterCurrencyComparison(item: item)
        compare()
        assertComparisonAmounts(code: "USD", locale: "en_US")
        saveAndAssertDurableStatus()

        app.terminate()
        launch(region: "MX", reset: false)
        reopenSavedRecord(recordsLabel: "History", item: item)
        let saved = element("comparison.savedCalculation")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertTrue(saved.label.contains("Saved calculation"), saved.label)
        assertComparisonAmounts(code: "USD", locale: "en_MX")
    }

    private func enterCurrencyComparison(item: String) {
        // Keep the keyboard open through both packs. Cycling it between
        // adjacent editors can strand XCTest waiting for dismissal animations.
        enterTwoPacksWithNext(item: item, first: ("8", "3"), second: ("6", "2"))
        dismissComparisonKeyboard("comparison.done.bPrice")
        openComparisonDisclosure("comparisonItemLimitDisclosure")
        type([("itemCap", "15")])
    }

    private func assertComparisonAmounts(code: String, locale: String) {
        assertContains("Currency: " + code)
        for (id, amount) in [("comparisonItemLimit", 15), ("aTotal", 6), ("bTotal", 4)] {
            let row = app.staticTexts[id]
            reveal(row)
            let value = Decimal(amount).formatted(.number.locale(Locale(identifier: locale)).precision(.fractionLength(2)))
            XCTAssertTrue(row.label.contains(value), row.label)
            let denomination = code == "USD" && locale == "en_US" ? "$" : code
            XCTAssertTrue(row.label.contains(denomination), row.label)
        }
    }

    func testUnknownPackAmountRemainsUnresolvedAfterSaveAndRestart() throws {
        launch()
        openEmptyComparison()
        enterComparison(item: "Unknown yield wraps", firstQuantity: nil, omitPriceFor: "a")
        compare()
        XCTAssertFalse(app.buttons["bAddPrice"].exists)
        tap(app.buttons["aAddPrice"])
        let price = app.textFields["aPrice"]
        XCTAssertTrue(app.buttons["comparison.done.aPrice"].waitForExistence(timeout: 5))
        price.typeText("3")
        dismissComparisonKeyboard("comparison.done.aPrice")
        tap(app.buttons["comparison.updatePrice"])
        XCTAssertTrue(price.waitForNonExistence(timeout: 5))
        assertScope("Item-only comparison")
        assertContains("Usable amount in one pack: Not entered")
        // iOS 17 gives both the decorative Label image and its text this identifier.
        // Inspect the readable warning, not the non-interactive image.
        let unknown = app.staticTexts.matching(identifier: "aIssue_usableQuantityUnknown").firstMatch
        reveal(unknown)
        XCTAssertTrue(unknown.label.contains("How much usable food"))
        XCTAssertFalse(element("aTotal").exists)
        XCTAssertFalse(element("aPacks").exists)
        assertMoney("bTotal", amount: "4.00")
        screenshot("Unknown-pack-quantity-result")
        saveAndAssertDurableStatus()

        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: "Unknown yield wraps")
        reveal(app.staticTexts.matching(identifier: "aIssue_usableQuantityUnknown").firstMatch)
        XCTAssertFalse(element("aTotal").exists)
        XCTAssertFalse(element("aPacks").exists)
        assertMoney("bTotal", amount: "4.00")
        assertSavedStatus("Saved on this iPhone")
        screenshot("Unknown-pack-quantity-reopened")
    }

    func testMissingPackAmountCanBeCorrectedFromResultWithItsUnitAndItemLimit() {
        launch()
        openEmptyComparison()
        type([("itemName", "Frozen shelled edamame"), ("needed", "300")])
        tap(app.buttons["neededUnit"])
        tap(app.buttons["grams"])
        type([("aQuantity", "300"), ("aPrice", "3.44")])
        tap(app.buttons["aUnit"])
        tap(app.buttons["grams"])
        // The original failed first tap landed about ten points below the top price border.
        let prices = app.textFields.matching(identifier: "bPrice")
        let price = prices.element
        revealComparisonInput(price, scrollUpToFind: true)
        XCTAssertEqual(prices.count, 1)
        XCTContext.runActivity(named: "Tap the original midpoint of the visible price row \(price.frame)") { _ in
            price.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(app.buttons["comparison.done.bPrice"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        price.typeText("5.75")
        XCTAssertEqual(price.value as? String, "5.75")
        // Tap past the text to put the native caret at the end and correct its last digit.
        price.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75)).tap()
        price.typeText(XCUIKeyboardKey.delete.rawValue + "6")
        XCTAssertEqual(price.value as? String, "5.76")
        dismissComparisonKeyboard("comparison.done.bPrice")

        let firstPrice = app.textFields["aPrice"]
        revealComparisonInput(firstPrice, scrollUpToFind: false)
        firstPrice.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["comparison.done.aPrice"].waitForExistence(timeout: 5))
        firstPrice.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.75)).tap()
        firstPrice.typeText(XCUIKeyboardKey.delete.rawValue + "5")
        XCTAssertEqual(firstPrice.value as? String, "3.45")
        dismissComparisonKeyboard("comparison.done.aPrice")
        openComparisonDisclosure("comparisonItemLimitDisclosure")
        type([("itemCap", "5.50")])
        compare()

        let addAmount = app.buttons["bAddAmount"]
        XCTAssertEqual(addAmount.label, "Enter Pack B usable amount")
        XCTAssertFalse(app.buttons["aAddAmount"].exists)
        tap(addAmount)
        let amount = app.textFields["bQuantity"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        tap(app.buttons["Cancel"])
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))
        tap(addAmount)
        tap(amount)
        amount.typeText("0.6")
        dismissComparisonKeyboard("comparison.done.bQuantity")
        tap(app.buttons["bUnit"])
        tap(app.buttons["kilograms"])
        tap(app.buttons["comparison.updateAmount"])

        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))
        XCTAssertFalse(addAmount.exists)
        let cap = element("comparisonItemLimit")
        revealFullyInComparison(cap)
        XCTAssertTrue(cap.label.contains("$5.50"))
        XCTAssertTrue(element("aCostSummary").label.contains("$3.45"))
        XCTAssertTrue(element("bCostSummary").label.contains("$5.76"))
        XCTAssertTrue(element("aCostSummary").label.contains("Left over: 0 grams"))
        XCTAssertTrue(element("bCostSummary").label.contains("Left over: 300 grams"))
        assertContains("Usable amount in one pack: 0.6 kilograms")
        assertContains("Over the item limit: $0.26")
    }

    func testPackageLabelConversionResolvesOnlyAfterConfirmationAndReopens() {
        launch()
        openEmptyComparison()
        type([("itemName", "Measured oats"), ("needed", "3")])
        tap(app.buttons["neededUnit"]); tap(app.buttons["US cups"])
        type([("aQuantity", "180"), ("aPrice", "2.50")])
        tap(app.buttons["aUnit"]); tap(app.buttons["grams"])

        tap(app.buttons["aConversion"])
        let source = app.textFields["conversion.source"]
        tap(source); source.typeText("120")
        dismissComparisonKeyboard("conversion.done")
        let cancel = app.buttons["conversion.cancel"]
        tap(cancel)
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        compare()
        let unresolved = app.staticTexts["aIssue_usableConversionUnknown"].firstMatch
        reveal(unresolved)
        XCTAssertFalse(app.staticTexts["aTotal"].exists)

        editComparisonResult()
        tap(app.buttons["aConversion"])
        tap(source); source.typeText("120.0")
        let target = app.textFields["conversion.target"]
        tap(target); target.typeText("1")
        dismissComparisonKeyboard("conversion.done")
        tap(app.buttons["conversion.confirm"])
        tap(app.navigationBars.buttons["comparison.recalculate"])
        assertMoney("aTotal", amount: "5.00")
        let packs = app.staticTexts["aPacks"]
        reveal(packs); XCTAssertTrue(packs.label.contains("2"))
        let basis = app.staticTexts["aConversionBasis"]
        reveal(basis)
        let originalBasis = basis.label
        XCTAssertTrue(originalBasis.contains("120.0 grams"))
        XCTAssertTrue(originalBasis.contains("1 cup"))
        saveAndAssertDurableStatus()

        app.terminate()
        launch(reset: false)
        reopenSavedRecord(recordsLabel: "History", item: "Measured oats")
        assertMoney("aTotal", amount: "5.00")
        reveal(basis); XCTAssertEqual(basis.label, originalBasis)
    }

    func testSpanishEntryPreservesOriginalFoodNameAndSavedAnswer() throws {
        launch(language: "es")
        XCTAssertEqual(app.buttons["newComparison"].label, "Comparar precios por tamaño")
        openEmptyComparison()
        enterComparison(item: "Abuela’s tortillas", firstQuantity: "8")
        openComparisonDisclosure("comparisonStockDisclosure")
        type([("stock", "1 1/2")])
        compare()
        assertScope("Comparación de un solo artículo")
        assertContains("Abuela’s tortillas")
        assertContains("Confirmado en casa para esta necesidad: 1 1/2 unidades")
        assertContains("Cantidad que falta tras descontar lo confirmado en casa: 10 1/2 unidades")
        screenshot("Spanish-original-food-name-and-item-scope")
        assertKnownTotals()
        screenshot("Spanish-known-result-original-food-name")
        let save = element("saveComparison")
        revealFullyInComparison(save)
        XCTAssertTrue(save.isEnabled)
        captureComparisonFrames("Spanish-save-ready")
        screenshot("Spanish-save-ready")
        saveAndAssertDurableStatus(savedLabel: "Guardado en este iPhone")

        app.terminate()
        launch(language: "es", reset: false)
        reopenSavedRecord(recordsLabel: "Historial", item: "Abuela’s tortillas")
        assertScope("Comparación de un solo artículo")
        assertContains("Abuela’s tortillas")
        assertContains("Confirmado en casa para esta necesidad: 1 1/2 unidades")
        assertContains("Cantidad que falta tras descontar lo confirmado en casa: 10 1/2 unidades")
        assertKnownTotals()
        assertSavedStatus("Guardado en este iPhone")
        screenshot("Spanish-reopened-result")
    }

    func testLargestTextSpanishComparisonCanSetAsideAPackAndKeepBothAgain() {
        launch(language: "es", largeDark: true)
        openEmptyComparison()
        type([("itemName", "Tortillas")])
        let comparePacks = app.buttons["compare"]
        XCTAssertTrue(comparePacks.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(visibleFormArea(in: app.frame).contains(comparePacks.frame),
                      "Compare must be fully visible after Done without scrolling past both packs.")
        screenshot("Shop - Spanish Compare after closing keyboard")
        compare()

        let menu = app.buttons["comparison.setAsidePack"]
        let keep = app.buttons["Conservar ambas opciones"]
        let keepA = app.buttons["Paquete A"]
        func isChecked(_ choice: XCUIElement) -> Bool {
            choice.isSelected || choice.value as? String == "1"
        }

        let repairB = app.buttons["bAddPrice"]
        revealFullyInComparison(repairB)
        revealFullyInComparison(menu)
        XCTAssertEqual(menu.label, "Paquetes para esta compra")
        XCTAssertEqual(menu.value as? String, "Conservar ambas opciones")
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let titleLine = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: largest).lineHeight
        let valueLine = UIFont.preferredFont(forTextStyle: .body, compatibleWith: largest).lineHeight
        XCTAssertGreaterThanOrEqual(menu.frame.height, floor(titleLine + valueLine))
        screenshot("Largest-text-Spanish-set-aside-menu")
        menu.tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        XCTAssertTrue(isChecked(keep))
        keepA.tap()

        XCTAssertTrue(keepA.waitForNonExistence(timeout: 5))
        revealFullyInComparison(app.buttons["aAddPrice"])
        XCTAssertFalse(repairB.exists)
        editComparisonResult()
        XCTAssertTrue(app.navigationBars.buttons["comparison.recalculate"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 5))
        revealFullyInComparison(menu)
        XCTAssertEqual(menu.value as? String, "Paquete A")
        menu.tap()
        XCTAssertTrue(keepA.waitForExistence(timeout: 5))
        XCTAssertTrue(isChecked(keepA))
        XCTAssertFalse(isChecked(keep))
        keep.tap()

        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        XCTAssertEqual(menu.value as? String, "Conservar ambas opciones")
        revealFullyInComparison(repairB)
        XCTAssertTrue(repairB.isHittable)
    }

    func testLargestDynamicTypeAndDarkAppearanceComparisonSmoke() throws {
        launch(largeDark: true)
        reveal(app.buttons["newComparison"])
        screenshot("Dark-largest-type-Shop")
        openEmptyComparison()
        enterComparison(item: "Large text wraps", firstQuantity: "8", cap: "30")
        screenshot("Dark-largest-type-entry")
        compare()
        assertScope("Item-only comparison")
        let scope = app.staticTexts["comparison.scopeExplanation"]
        revealFullyInComparison(scope)
        XCTAssertEqual(scope.label, "Other groceries, fees and taxes are not included. This does not establish whether the whole pickup fits your budget.")
        screenshot("Dark-largest-type-result-scope")
        assertMoney("aTotal", amount: "6.00")
        let totalFrame = app.staticTexts["aTotal"].frame
        XCTAssertGreaterThan(totalFrame.height, 0)
        XCTAssertLessThanOrEqual(totalFrame.width, app.windows.firstMatch.frame.width)
        screenshot("Dark-largest-type-pack-A")
        assertMoney("bTotal", amount: "4.00")
        screenshot("Dark-largest-type-pack-B")
        saveAndAssertDurableStatus()
        screenshot("Dark-largest-type-saved")
    }

    func testLargestTextEditActionGrowsInContentAndReturnsToEntry() throws {
        launch(largeDark: true)
        openEmptyComparison()
        enterComparison(item: "Accessible edit wraps", firstQuantity: "8", cap: "30")
        compare()
        // The visible control is a Button. Restrict resolution to that type;
        // the broad descendant query can stall before synthesizing this tap.
        let edit = app.buttons["editComparison"]
        revealFullyInComparison(edit)
        XCTAssertFalse(app.navigationBars.buttons["editComparison"].exists,
                       "Accessibility-sized Edit must use the expandable content row")
        XCTAssertGreaterThan(edit.frame.height, 44, "The large text label must grow beyond the compact toolbar height")
        captureComparisonFrames("Largest-text-Edit")
        screenshot("Largest-text-Edit-fully-visible")
        edit.tap()
        let name = comparisonInput("itemName")
        reveal(name)
        XCTAssertEqual(name.value as? String, "Accessible edit wraps")
        compare()
        assertKnownTotals()
    }

    func testLargestTextComparisonSavesFromNavigationAndReopensOneRecord() {
        launch(largeDark: true)
        openEmptyComparison()
        enterComparison(item: "Measured oats", firstQuantity: "8", cap: "30")
        compare()
        let bar = app.navigationBars.firstMatch
        let save = bar.buttons["comparison.toolbarSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5) && save.isHittable)
        XCTAssertEqual(save.label, "Save comparison")
        save.doubleTap()
        let saved = bar.descendants(matching: .any).matching(identifier: "comparison.toolbarSaved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(saved.label, "Saved on this iPhone")
        XCTAssertFalse(save.exists)

        app.terminate()
        launch(reset: false, largeDark: true)
        reopenSavedRecord(recordsLabel: "History", item: "Measured oats")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertFalse(save.exists)
        assertKnownTotals()
    }

    func testLargestTextSourceAndSavedDetailsAreFullyReadableAboveTabs() throws {
        launch(largeDark: true)
        openEmptyComparison()
        enterComparison(item: "Complete large text wraps", firstQuantity: "8", cap: "30")
        compare()
        for id in ["aHeader", "bHeader", "comparisonSourceNote", "saveComparison"] {
            let target = element(id)
            revealFullyInComparison(target)
            XCTAssertGreaterThan(target.frame.height, 0)
            captureComparisonFrames("Largest-text-complete-" + id)
            screenshot("Largest-text-complete-" + id)
        }
        saveAndAssertDurableStatus()
        let saved = element("comparisonSavedDetails")
        revealFullyInComparison(saved)
        XCTAssertTrue(saved.label.contains("Saved on this iPhone"))
        XCTAssertGreaterThan(saved.label.count, "Saved on this iPhone".count,
                             "The combined confirmation must include the saved date")
        captureComparisonFrames("Largest-text-complete-saved-details")
        screenshot("Largest-text-complete-saved-details")
        let back = app.navigationBars.buttons.firstMatch
        XCTAssertTrue(back.exists && back.isHittable)
        back.tap()
        XCTAssertTrue(element("newComparison").waitForExistence(timeout: 5))
    }

    func testShopPhoneShortcutsHaveACompleteTouchTargetAndReturnToShop() {
        launch()
        let disclosure = app.buttons["shop.moreTools"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["deviceShortcuts"].exists)
        let compare = app.buttons["newComparison"]
        let startPickup = app.buttons["openPickupList"]
        XCTAssertTrue(shopViewport.contains(compare.frame))
        XCTAssertTrue(shopViewport.contains(startPickup.frame))
        let shortcuts = app.shopToolButton("deviceShortcuts")
        revealFullyInShop(shortcuts)
        XCTAssertLessThan(compare.frame.midY, shortcuts.frame.minY)
        XCTAssertLessThan(startPickup.frame.midY, shortcuts.frame.minY)
        // Accessibility can report the 44-point frame as 43.99999999999994.
        let frameRoundingTolerance: CGFloat = 1e-9
        XCTAssertGreaterThanOrEqual(shortcuts.frame.height, 44 - frameRoundingTolerance)
        XCTAssertTrue(shopViewport.contains(shortcuts.frame))
        shortcuts.tap()
        let destination = app.navigationBars["Device shortcuts"]
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["newComparison"].waitForExistence(timeout: 5))
    }

    func testShopRepairShortcutRemainsInsideViewportAndOpens() throws {
        verifyShopRepairShortcut(largeDark: false)
    }

    func testLargestTextShopRepairShortcutRemainsInsideViewportAndOpens() throws {
        verifyShopRepairShortcut(largeDark: true)
    }

    func testExpandedShopToolsAreReadableInDarkMode() throws {
        launch(largeDark: true, contentSize: .large)
        let repair = app.shopToolButton("urgentRepairShortcut")
        let lastTool = app.buttons["deviceShortcuts"]
        XCTAssertTrue(lastTool.waitForExistence(timeout: 5))
        let tools = app.buttons["shop.moreTools"].frame.union(lastTool.frame)
        if tools.height <= shopViewport.height {
            XCTAssertTrue(shopViewport.contains(lastTool.frame) && lastTool.isHittable)
        }
        revealFullyInShop(repair)
        screenshot("Expanded-Shop-dark-before-audit")
        try auditAccessibility("Expanded Shop in dark mode", types: .contrast)
    }

    private func verifyShopRepairShortcut(largeDark: Bool) {
        launch(largeDark: largeDark)
        let shortcut = app.shopToolButton("urgentRepairShortcut")
        revealFullyInShop(shortcut)
        let scroll = app.scrollViews["shopContentScroll"]
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.exists)
        XCTAssertLessThanOrEqual(scroll.frame.maxY, tabs.frame.minY,
                                 "Shop scrolling content must end above the tabs")
        XCTAssertTrue(shopViewport.contains(shortcut.frame), "The entire repair shortcut must be visible")
        XCTAssertTrue(shortcut.isHittable)
        XCTAssertEqual(shortcut.label, "Missing a meal ingredient?")
        captureShopFrames(largeDark ? "Largest-Shop-repair-visible" : "Default-Shop-repair-visible")
        screenshot(largeDark ? "Largest-Shop-repair-visible" : "Default-Shop-repair-visible")
        shortcut.tap()
        XCTAssertTrue(app.navigationBars["Missing ingredient"].waitForExistence(timeout: 5),
                      "The visible shortcut must open the real repair screen")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Use your shopping list for groceries you want to buy.")).firstMatch.exists)
        screenshot(largeDark ? "Largest-urgent-repair-opened" : "Default-urgent-repair-opened")
    }

    func testComparisonSaveStaysInsideViewportAboveTabBar() throws {
        launch()
        openEmptyComparison()
        enterComparison(item: "Viewport wraps", firstQuantity: "8", cap: "30")
        compare()
        let list = element("comparisonResultsScroll")
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(list.exists)
        XCTAssertTrue(tabs.exists)
        XCTAssertLessThanOrEqual(list.frame.maxY, tabs.frame.minY,
                                 "The results viewport must end above the tab bar")
        let save = app.buttons["saveComparison"]
        for _ in 0..<18 {
            if save.exists && list.frame.contains(save.frame) { break }
            list.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(save.exists && save.isHittable)
        XCTAssertTrue(list.frame.contains(save.frame), "The whole Save control must be visible")
        XCTAssertLessThanOrEqual(save.frame.maxY, tabs.frame.minY)
        screenshot("Save-fully-visible-above-tabs")
        saveAndAssertDurableStatus()
    }

    func testAutomatedAccessibilityAuditOnShopAndKnownResults() throws {
        // Collect failures from every viewport in this audit-only test.
        continueAfterFailure = true
        launch()
        let grocery = element("quickGrocery.name")
        let disclosure = app.buttons["shop.moreTools"]
        XCTAssertTrue(disclosure.waitForExistence(timeout: 5))
        XCTAssertTrue(grocery.waitForExistence(timeout: 5))
        let shop = app.scrollViews["shopContentScroll"]
        let heading = shop.staticTexts["Shopping list"].firstMatch
        XCTAssertTrue(heading.exists)
        XCTAssertTrue(shop.buttons["shop.addFirstList"].exists)
        let openList = shop.buttons["openPickupList"]
        XCTAssertTrue(openList.isHittable)
        XCTAssertEqual(openList.label, "Open shopping list")
        XCTAssertEqual(shop.buttons.matching(NSPredicate(format: "label == %@", "Open shopping list")).count, 1)
        XCTAssertEqual(shop.buttons["newComparison"].label, "Compare pack prices")
        if heading.exists {
            let headingFrame = heading.frame
            let offline = shop.staticTexts["quickGrocery.firstDestination"]
            XCTAssertTrue(offline.exists)
            XCTAssertLessThanOrEqual(headingFrame.maxY, offline.frame.minY,
                                     "The empty title must not claim the whole illustrated header.")
            let headerImages = shop.images.allElementsBoundByIndex.filter {
                $0.frame.minY < headingFrame.maxY && $0.frame.maxY > headingFrame.minY
            }
            XCTAssertTrue(headerImages.isEmpty, "The empty list heading's decorative artwork must not add a VoiceOver stop.")
        }
        let groceryBefore = grocery.frame
        let disclosureBefore = disclosure.frame
        captureShopFrames("Initial-Shop-before-audit")
        screenshot("Initial-Shop-before-audit")
        XCTAssertNoThrow(try auditAccessibility("Initial Shop"))
        let groceryAfter = grocery.frame
        XCTAssertEqual(groceryAfter.height, groceryBefore.height, accuracy: 1,
                       "The empty field should return to one line at the original text size.")
        XCTAssertEqual(disclosure.frame.minY - groceryAfter.minY, disclosureBefore.minY - groceryBefore.minY, accuracy: 1,
                       "The restored text size should preserve the distance between the field and tools disclosure.")
        // Retain the initial audit; add full-category coverage after the
        // complete repair shortcut is visible above bottom navigation.
        let repair = app.shopToolButton("urgentRepairShortcut")
        let shortcuts = app.buttons["deviceShortcuts"]
        XCTAssertTrue(shortcuts.waitForExistence(timeout: 5))
        if disclosure.frame.union(shortcuts.frame).height <= shopViewport.height {
            XCTAssertTrue(shopViewport.contains(shortcuts.frame) && shortcuts.isHittable,
                          "The last expanded tool should be fully visible when the tools fit in Shop.")
        }
        revealFullyInShop(repair)
        captureShopFrames("Complete-repair-shortcut-before-audit")
        screenshot("Complete-repair-shortcut-before-audit")
        // Dynamic Type changes the scroll offset while it resizes this expanded stack.
        // Audit the actual, settled pixels before that sweep samples the resized controls.
        XCTAssertNoThrow(try auditAccessibility("Complete repair shortcut contrast", types: .contrast))
        XCTAssertNoThrow(try auditAccessibility("Complete repair shortcut remaining checks", types: .all.subtracting(.contrast)))
        openEmptyComparison()
        // Follow the visible Next actions instead of cycling the keyboard between each field.
        enterTwoPacksWithNext(item: "Audit wraps", first: ("8", "3"), second: ("6", "2"))
        dismissComparisonKeyboard("comparison.done.bPrice")
        openComparisonDisclosure("comparisonItemLimitDisclosure")
        type([("itemCap", "30")])
        compare()
        // Cover both the initial viewport and the lower results after scrolling.
        screenshot("Initial-result-before-audit")
        captureComparisonFrames("Initial-result-before-audit")
        let purchaseCount = element("comparisonPurchaseCount")
        let purchaseHeadroom = element("comparisonPurchaseHeadroom")
        XCTAssertTrue(purchaseCount.isHittable && comparisonViewport.contains(purchaseCount.frame))
        XCTAssertTrue(purchaseCount.label.contains("12 items"))
        XCTAssertTrue(purchaseHeadroom.isHittable && comparisonViewport.contains(purchaseHeadroom.frame))
        XCTAssertTrue(purchaseHeadroom.label.contains("$26.00"))
        // Keep audit failures separate from persistence so every functional
        // restart check still runs. No issue categories/elements are filtered.
        XCTAssertNoThrow(try auditAccessibility("Initial comparison results contrast", types: .contrast))
        XCTAssertNoThrow(try auditAccessibility("Initial comparison results remaining checks", types: .all.subtracting(.contrast)))
        let choiceStatus = app.staticTexts["comparison.choiceStatus"]
        let firstPackSummary = element("aCostSummary")
        let secondPackSummary = element("bCostSummary")
        let scope = element("comparison.scopeExplanation")
        // Keep the unit price and its tax qualifier above the two packs in
        // view too. Centering just the cards can cut that price in half at
        // the navigation bar after the Dynamic Type sweep.
        let priceScope = element("comparison.priceScope")
        let unitDecision = element("comparisonUnitDecision")
        let stock = element("comparisonConfirmedStock")
        let throughStock = priceScope.frame.union(stock.frame)
        let lastFact = throughStock.height <= comparisonViewport.height ? stock : scope
        revealFullyInComparison(lastFact, including: priceScope)
        let choiceArea = comparisonViewport.insetBy(dx: -0.25, dy: -0.25)
        // The first viewport audits the item limit. Keep the bars between
        // complete lines, including the neighboring facts after reflow.
        for row in [purchaseHeadroom, stock] {
            XCTAssertTrue(!comparisonViewport.intersects(row.frame) || choiceArea.contains(row.frame),
                          "A navigation bar cuts through the adjacent price or stock information.")
        }
        for row in [priceScope, unitDecision, firstPackSummary, app.buttons["comparison.keep.a"], secondPackSummary,
                    app.buttons["comparison.keep.b"], app.buttons["editComparison"],
                    app.buttons["comparison.setAsidePack"], choiceStatus, element("comparison.scopeTitle"), scope] {
            XCTAssertTrue(row.exists && row.isHittable && choiceArea.contains(row.frame),
                          "The entire choice and its price scope should be visible: \(row)")
        }
        screenshot("Complete-pack-choice-before-audit")
        XCTAssertNoThrow(try auditAccessibility("Complete pack choice contrast", types: .contrast))
        XCTAssertNoThrow(try auditAccessibility("Complete pack choice remaining checks", types: .all.subtracting(.contrast)))
        assertKnownTotals()
        let headroom = app.staticTexts["bItemLimit"]
        XCTAssertEqual(headroom.label, "Room within the item limit: $26.00")
        reveal(headroom)
        positionPackBForAudit(headroom: headroom)
        screenshot("Scrolled-result-before-audit")
        captureComparisonFrames("Scrolled-result-before-audit")
        XCTAssertNoThrow(try auditAccessibility("Scrolled comparison results"))
        // Additional coverage: retain both earlier audits, then audit the complete
        // Save control in the visible content area. No issue is suppressed.
        revealFullyInComparison(element("saveComparison"))
        captureComparisonFrames("Complete-Save-before-audit")
        screenshot("Complete-Save-before-audit")
        let sourceNote = app.staticTexts["comparisonSourceNote"]
        XCTAssertTrue(sourceNote.isHittable && comparisonViewport.contains(sourceNote.frame))
        // Measure contrast before the Dynamic Type audit resizes and scrolls the results.
        XCTAssertNoThrow(try auditAccessibility("Complete Save contrast", types: .contrast))
        XCTAssertNoThrow(try auditAccessibility("Complete Save remaining checks", types: .all.subtracting(.contrast)))
    }

    private var shopViewport: CGRect {
        visibleFormArea(in: app.scrollViews["shopContentScroll"].frame)
    }

    private func visibleFormArea(in scroll: CGRect) -> CGRect {
        let window = app.windows.firstMatch.frame
        let navigation = app.navigationBars.firstMatch
        let tabs = app.tabBars.firstMatch
        let keyboard = app.keyboards.firstMatch
        let top = max(scroll.minY, window.minY, navigation.exists ? navigation.frame.maxY : window.minY)
        let bottom = min(scroll.maxY, window.maxY, tabs.exists ? tabs.frame.minY : window.maxY,
                         keyboard.exists ? keyboard.frame.minY : window.maxY)
        return CGRect(x: max(scroll.minX, window.minX), y: top,
                      width: max(0, min(scroll.maxX, window.maxX) - max(scroll.minX, window.minX)),
                      height: max(0, bottom - top))
    }

    private func openListAfterQuickEntry() {
        // Return intentionally keeps the keyboard open for typing the next grocery.
        // Scroll the Shop itself so the horizontal suggestion strip cannot intercept these gestures.
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let dismiss = app.buttons["quickGrocery.dismissKeyboard"]
            revealFullyInShop(dismiss)
            dismiss.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        let list = app.buttons["openPickupList"]
        revealFullyInShop(list)
        list.tap()
    }

    private func revealFullyInShop(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let scroll = app.scrollViews["shopContentScroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5), file: file, line: line)
        for _ in 0..<36 {
            let viewport = shopViewport
            guard viewport.height > 0 else { break }
            if !target.exists { scroll.swipeUp(velocity: .slow); continue }
            let frame = target.frame
            if target.isHittable && viewport.contains(frame) { return }
            guard frame.height <= viewport.height, frame.width <= viewport.width else { break }
            if frame.minY > viewport.maxY + viewport.height { scroll.swipeUp(velocity: .slow); continue }
            if frame.maxY < viewport.minY - viewport.height { scroll.swipeDown(velocity: .slow); continue }
            let limit = viewport.height * 0.3
            let correction = min(limit, max(-limit, viewport.midY - frame.midY))
            guard correction != 0 else { break }
            let window = app.windows.firstMatch
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - window.frame.minX, dy: viewport.midY - window.frame.minY))
            let end = origin.withOffset(CGVector(dx: viewport.midX - window.frame.minX, dy: viewport.midY - window.frame.minY + correction))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        captureShopFrames("Shop-full-visibility-failure")
        XCTFail("The complete shortcut must be reachable inside the Shop viewport: \(target)", file: file, line: line)
    }

    private func captureShopFrames(_ name: String) {
        let scroll = app.scrollViews["shopContentScroll"]
        let target = element("urgentRepairShortcut")
        let grocery = element("quickGrocery.name")
        let addButton = app.buttons["quickGrocery.add"]
        let rows = ["Window: \(app.windows.firstMatch.frame)", "Shop scroll: \(scroll.frame)",
                    grocery.exists ? "Grocery field: \(grocery.frame)" : "Grocery field: absent",
                    addButton.exists ? "Add grocery: \(addButton.frame)" : "Add grocery: absent",
                    "Navigation: \(app.navigationBars.firstMatch.frame)", "Tabs: \(tabFrameDescription)",
                    "Visible Shop: \(shopViewport)",
                    target.exists ? "Repair shortcut: \(target.frame); hittable=\(target.isHittable); \(target.label)" : "Repair shortcut: absent"]
        let attachment = XCTAttachment(string: rows.joined(separator: "\n"))
        attachment.name = name + " — exact frames"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private var comparisonViewport: CGRect {
        let list = element("comparisonResultsScroll").frame
        let window = app.windows.firstMatch.frame
        let navigation = app.navigationBars.firstMatch
        let tabs = app.tabBars.firstMatch
        let top = max(list.minY, window.minY, navigation.exists ? navigation.frame.maxY : window.minY)
        let bottom = min(list.maxY, window.maxY, tabs.exists ? tabs.frame.minY : window.maxY)
        return CGRect(x: max(list.minX, window.minX), y: top,
                      width: min(list.maxX, window.maxX) - max(list.minX, window.minX), height: max(0, bottom - top))
    }

    private func positionPackBForAudit(headroom: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let header = app.staticTexts["bHeader"]
        let source = app.staticTexts["comparisonSourceNote"]
        let purchase = app.staticTexts["bPacks"]
        let total = app.staticTexts["bTotal"]
        // Keep the complete purchase, limit and source together in the middle viewport.
        // A hittable result can have ink behind the navigation bar or the following row
        // partly under the tab bar after a swipe. The other audits cover both ends.
        reveal(source, file: file, line: line)
        for _ in 0..<10 {
            let viewport = comparisonViewport
            guard header.exists, source.exists, viewport.height > 0 else { break }
            let group = header.frame.union(source.frame)
            // Align the final source row to the bottom content inset. The last
            // audit separately shows the full Save button on the following row.
            let offset = viewport.maxY - 12 - group.maxY
            if abs(offset) <= 12 && viewport.contains(group) {
                for row in [header, total, purchase, headroom, source] {
                    XCTAssertTrue(row.exists && row.isHittable && viewport.contains(row.frame),
                                  "Expected a complete Pack B result in the audit viewport: \(row)", file: file, line: line)
                }
                return
            }
            guard group.height <= viewport.height else { break }
            let window = app.windows.firstMatch
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - window.frame.minX, dy: viewport.midY - window.frame.minY))
            let distance = min(viewport.height / 3, max(-viewport.height / 3, offset))
            let end = start.withOffset(CGVector(dx: 0, dy: distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        captureComparisonFrames("Pack-B-position-failure")
        XCTFail("Could not position the complete Pack B results and their source for the audit.", file: file, line: line)
    }

    private func revealFullyInComparison(_ target: XCUIElement, including context: XCUIElement? = nil,
                                         file: StaticString = #filePath, line: UInt = #line) {
        let list = element("comparisonResultsScroll")
        XCTAssertTrue(list.exists, file: file, line: line)
        // A native swipe can carry the preceding pack facts under the navigation bar.
        // Position the whole group using its measured bounds.
        if context == nil || !target.exists { reveal(target, file: file, line: line) }
        var previousDrag: (center: CGFloat, distance: CGFloat)?
        for _ in 0..<20 {
            let viewport = comparisonViewport
            guard target.exists, context?.exists != false, viewport.height > 0 else { break }
            let frame = context.map { target.frame.union($0.frame) } ?? target.frame
            // A scroll offset can accumulate rounding across many large-text rows.
            // One quarter point is less than one physical pixel on tested iPhones.
            let tolerance: CGFloat = 0.25
            let offset = viewport.midY - frame.midY
            if target.isHittable && context?.isHittable != false &&
                (context == nil || abs(offset) <= 3) &&
                viewport.insetBy(dx: -tolerance, dy: -tolerance).contains(frame) { return }
            guard frame.height <= viewport.height, frame.width <= viewport.width else { break }
            // Center both pack cards and the disclosure as one unit, including
            // the price scope beneath it, clear of both bars.
            let limit = viewport.height * 0.3
            // A scroll view uses the start of a drag to recognise the gesture.
            // Measure the unscrolled distance when the group almost fills the
            // viewport, so the final small drag can still center the labels.
            var travel = offset
            if context != nil, let previousDrag {
                let moved = abs(frame.midY - previousDrag.center)
                let allowance = max(0, abs(previousDrag.distance) - moved)
                travel += offset < 0 ? -allowance : allowance
            }
            let correction = min(limit, max(-limit, travel))
            guard correction != 0 else { break }
            previousDrag = (frame.midY, correction)
            let window = app.windows.firstMatch
            let origin = window.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - window.frame.minX,
                                                  dy: viewport.midY - window.frame.minY))
            let end = origin.withOffset(CGVector(dx: viewport.midX - window.frame.minX,
                                                dy: viewport.midY - window.frame.minY + correction))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        captureComparisonFrames("Full-visibility-failure")
        XCTFail("The complete control must fit in the visible results area: \(target)", file: file, line: line)
    }

    private func captureComparisonFrames(_ name: String) {
        var rows = ["Window: \(app.windows.firstMatch.frame)", "List: \(element("comparisonResultsScroll").frame)",
                    "Navigation: \(app.navigationBars.firstMatch.frame)", "Tabs: \(tabFrameDescription)",
                    "Visible results: \(comparisonViewport)"]
        for id in ["editComparison", "aHeader", "bHeader", "comparisonSourceNote", "saveComparison", "savedStatus", "comparisonSavedDetails"] {
            let target = element(id)
            rows.append(target.exists ? "\(id): \(target.frame); hittable=\(target.isHittable); \(target.label)" : "\(id): absent from current hierarchy")
        }
        let attachment = XCTAttachment(string: rows.joined(separator: "\n"))
        attachment.name = name + " — exact frames"; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func auditAccessibility(_ viewport: String, types: XCUIAccessibilityAuditType = .all) throws {
        try XCTContext.runActivity(named: "Accessibility audit — " + viewport) { _ in
            try app.performAccessibilityAudit(for: types) { issue in
                let context = "\(viewport); category=\(issue.auditType.rawValue); \(issue.compactDescription)"
                let element = issue.element
                if let element {
                    print("Accessibility audit [\(context)]: \(issue.detailedDescription), id=\(element.identifier), label=\(element.label), frame=\(element.frame)")
                } else {
                    print("Accessibility audit [\(context)]: \(issue.detailedDescription), no element supplied")
                }
                // XCTest can supply only a screenshot. Keep the hierarchy and public audit category.
                let hierarchy = element?.debugDescription ?? self.app.debugDescription
                let details = XCTAttachment(string: "\(context)\n\(issue.detailedDescription)\n\(hierarchy)")
                details.name = "Accessibility issue — " + context
                details.lifetime = .keepAlways
                self.add(details)
                return false // Record every issue as a failure; never suppress it.
            }
        }
    }

    private func launch(language: String = "en", region: String = "US", reset: Bool = true, largeDark: Bool = false, contentSize: UIContentSizeCategory? = nil) {
        // On iOS 17, XCTest's in-app snapshot logging can crash in the log-quarantine callback.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)",
                               "-appearance", largeDark ? "dark" : "light"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        if largeDark || contentSize != nil {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", (contentSize ?? .accessibilityExtraExtraExtraLarge).rawValue]
        }
        if largeDark { app.launchArguments += ["-UIUserInterfaceStyle", "Dark"] }
        app.launch()
        let shop = tabButton(language == "es" ? "Compras" : "Shop", symbol: "cart")
        XCTAssertTrue(shop.exists || shop.waitForExistence(timeout: 15))
        if reset { tap(shop) }
    }

    private func tabButton(_ label: String, symbol: String) -> XCUIElement {
        let tab = app.tabBars.buttons[label]
        if tab.exists { return tab }
        // iPhone Duo exposes native side tabs as labeled symbol buttons.
        return app.buttons.matching(NSPredicate(format: "label == %@ AND identifier == %@", label, symbol)).firstMatch
    }

    private var tabFrameDescription: String {
        let bar = app.tabBars.firstMatch
        return bar.exists ? String(describing: bar.frame) : "No bottom tab bar"
    }

    private func openEmptyComparison() {
        tap(element("newComparison"))
        let name = comparisonInput("itemName")
        // The comparison form may still be replacing the Shop scroll view.
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        reveal(name)
        let value = name.value as? String ?? ""
        XCTAssertTrue(value.isEmpty || value == "Item name" || value == "Nombre del artículo", "Fresh form must not contain seeded food: \(value)")
    }

    private func enterComparison(item: String, firstQuantity: String?, cap: String? = nil, omitPriceFor: String? = nil) {
        type([("itemName", item)])
        type([("needed", "12")])
        for (prefix, quantity, price) in [("a", firstQuantity, "3"), ("b", "6", "2")] {
            var fields: [(id: String, text: String)] = []
            if let quantity { fields.append((prefix + "Quantity", quantity)) }
            if prefix != omitPriceFor { fields.append((prefix + "Price", price)) }
            for field in fields { type([field]) }
        }
        if let cap {
            openComparisonDisclosure("comparisonItemLimitDisclosure")
            type([("itemCap", cap)])
        }
    }

    private func compare() {
        // The shipping action is a button. A broad Any query traverses text-field
        // placeholder snapshots while this large-text Form is scrolling.
        tap(app.buttons["compare"])
        // At accessibility sizes the first result can fill the screen before List creates its Edit row.
        XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 5))
    }

    private func assertKnownTotals() {
        assertMoney("aTotal", amount: "6.00")
        reveal(element("aPacks"))
        XCTAssertTrue(element("aPacks").label.contains("2"))
        assertMoney("bTotal", amount: "4.00")
        reveal(element("bPacks"))
        XCTAssertTrue(element("bPacks").label.contains("2"))
    }

    private func assertMoney(_ id: String, amount: String) {
        let total = app.staticTexts[id]
        reveal(total)
        let label = total.label
        XCTAssertTrue(label.contains(amount), "Expected \(amount) in accessible cost: \(label)")
        XCTAssertTrue(label.contains("$") || label.contains("USD"))
        screenshot("Visible-\(id)-\(amount.replacingOccurrences(of: ".", with: "-"))")
    }

    private func assertScope(_ label: String) { assertContains(label) }

    private func assertContains(_ text: String) {
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        reveal(target)
        XCTAssertTrue(target.exists, "Missing visible text: \(text)")
    }

    private func saveAndAssertDurableStatus(savedLabel: String = "Saved on this iPhone") {
        let save = app.buttons["saveComparison"]
        revealFullyInComparison(save)
        save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Saving can replace this list row asynchronously. Wait for the durable
        // navigation status before moving the list that contains the local status.
        guard element("comparison.toolbarSaved").waitForExistence(timeout: 10) else {
            captureComparisonFrames("Save-status-missing")
            screenshot("Save-status-missing")
            XCTFail("Saving the comparison must publish its durable status")
            return
        }
        assertSavedStatus(savedLabel)
        XCTAssertFalse(app.buttons["saveComparison"].exists)
    }

    private func assertSavedStatus(_ text: String) {
        // SwiftUI combines the saved label with its date; either the child ID or
        // the combined accessibility element may own the final accessible text.
        let status = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        reveal(status)
        XCTAssertTrue(status.waitForExistence(timeout: 10), "Save must publish success only after durable storage")
    }

    private func editComparisonResult() {
        let edit = app.buttons["editComparison"]
        let results = element("comparisonResultsScroll")
        // The entire visible Edit row, including the space beside the word, must activate.
        for _ in 0..<8 where !edit.exists { results.swipeDown(velocity: .slow) }
        revealFullyInComparison(edit)
        edit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(results.waitForNonExistence(timeout: 5), "Edit must open the comparison input form")
    }

    private func reopenSavedRecord(recordsLabel: String, item: String) {
        tap(tabButton(recordsLabel, symbol: "clock.arrow.circlepath"))
        // Persistence checks intentionally reopen from the records list. A
        // restored comparison remains open until the person uses native Back.
        for _ in 0..<4 {
            if app.navigationBars[recordsLabel].exists { break }
            let destinationLabel = app.navigationBars.buttons[recordsLabel].firstMatch
            let back = destinationLabel.exists ? destinationLabel : app.navigationBars.buttons["BackButton"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 5), "Return from the restored destination through its native Back control")
            tap(back)
        }
        XCTAssertTrue(app.navigationBars[recordsLabel].waitForExistence(timeout: 5))
        let rows = app.buttons.matching(identifier: "savedComparison")
        let row = rows.firstMatch
        // Records creates offscreen rows lazily, especially at accessibility text sizes.
        reveal(row)
        XCTAssertTrue(row.exists && row.isHittable)
        XCTAssertEqual(rows.count, 1, "One save must produce one durable record")
        XCTAssertTrue(row.label.contains(item), "Original item name should survive restart: \(row.label)")
        row.tap()
        XCTAssertTrue(element("comparisonResultsScroll").waitForExistence(timeout: 5))
    }

    private func comparisonInput(_ id: String) -> XCUIElement {
        guard id == "itemName" else { return app.textFields[id] }
        // The vertical editor can be either native input type. After an
        // accessibility audit its styling can also appear in the full element tree.
        let editableTypes = [XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue]
        return app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND elementType IN %@", id, editableTypes
        )).element
    }

    private func revealComparisonInput(_ field: XCUIElement, scrollUpToFind: Bool, forCenteredTap: Bool = false) {
        for _ in 0..<12 {
            let viewport = comparisonInputViewport()
            guard viewport.height > 44 else { break }
            let frame = field.exists ? field.frame : .zero
            // At AX5 the field can include a multi-line caption. Reveal that
            // whole row when it fits. Even a taller row needs 44 points of
            // usable space around the actual tap above both pinned actions.
            let centerOnly = forCenteredTap && frame.height > viewport.height
            let tapArea = centerOnly ? frame.insetBy(dx: max(0, (frame.width - 44) / 2),
                                                      dy: max(0, (frame.height - 44) / 2)) : frame
            if !frame.isEmpty, field.isHittable, viewport.contains(tapArea) { return }
            var dragArea = viewport.insetBy(dx: 12, dy: 4)
            if !frame.isEmpty {
                // scrollForm drags between 20% and 80% of this area. A
                // proportional drag avoids overshooting a partially visible row.
                let height = min(dragArea.height, max(72, abs(frame.midY - viewport.midY) / 0.6))
                dragArea = dragArea.insetBy(dx: 0, dy: (dragArea.height - height) / 2)
            }
            app.scrollForm(in: dragArea,
                           upward: frame.isEmpty ? scrollUpToFind : frame.midY > viewport.midY, besideFields: true)
        }
        XCTFail("The comparison input \(field) at \(field.exists ? field.frame : .zero) must be reachable in \(comparisonInputViewport())")
    }

    private func comparisonInputViewport() -> CGRect {
        let form = app.collectionViews.firstMatch
        var area = visibleFormArea(in: form.exists ? form.frame : app.frame)
        // Review A only stacks above Compare at larger text sizes. A tap in
        // that area submits a one-pack review instead of activating Pack B.
        let identifiers = ["compare", "comparison.singlePack", "comparison.compareWhileEditing"]
        let actions = app.buttons.matching(NSPredicate(
            format: "identifier IN %@ OR identifier BEGINSWITH %@", identifiers, "comparison.next."))
        for action in actions.allElementsBoundByIndex where action.isHittable {
            area.size.height = max(0, min(area.maxY, action.frame.minY) - area.minY)
        }
        return area
    }

    private func openComparisonDisclosure(_ identifier: String) {
        // A partially exposed disclosure can be hittable while its center is
        // still behind Compare. Use the same visible region as the editors.
        let disclosure = app.buttons[identifier]
        revealComparisonInput(disclosure, scrollUpToFind: true)
        let frame = disclosure.frame
        XCTAssertTrue(comparisonInputViewport().contains(frame))
        let collapsed = disclosure.value as? String
        tapScreenCenter(of: frame)
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = disclosure.value as? String else { return false }
            return value != collapsed
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 5), .completed, identifier)
    }

    private func focusComparisonInput(_ field: XCUIElement) {
        // A full-collection swipe can begin inside the keyboard or the pinned
        // Compare button. Scroll beside the editors within the visible Form.
        revealComparisonInput(field, scrollUpToFind: true, forCenteredTap: true)
        XCTContext.runActivity(named: "Tap the visible editor at \(field.frame)") { _ in
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func dismissComparisonKeyboard(_ identifier: String) {
        // Sample the focused button and keyboard together. Separate live queries can
        // cross a keyboard transition or spend the entire wait resolving one element.
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let root = try? self.app.snapshot() else { return false }
            var nodes = [root]
            var keyboard: CGRect?
            var button: CGRect?
            while let node = nodes.popLast() {
                nodes.append(contentsOf: node.children)
                guard !node.frame.isEmpty, root.frame.intersects(node.frame) else { continue }
                if node.elementType == .keyboard { keyboard = node.frame }
                if node.elementType == .button, node.identifier == identifier { button = node.frame }
            }
            guard let keyboard, let button else { return false }
            return button.maxY <= keyboard.minY + 1
        }, object: nil)
        guard XCTWaiter.wait(for: [visible], timeout: 10) == .completed else {
            XCTFail("Expected \(identifier) above the visible comparison keyboard")
            return
        }
        app.buttons[identifier].tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: identifier))
    }

    private func tapComparisonKey(_ character: Character, on keyboard: XCUIElement) {
        let key = keyboard.keys[String(character)]
        // A new simulator can present the bilingual setup card when Next
        // changes the item-name keyboard to a numeric keypad.
        if !key.waitForExistence(timeout: 5) || !key.isHittable {
            dismissBilingualKeyboardCardIfPresent()
            guard key.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                XCTFail("The numeric keyboard must offer the requested key.")
                return
            }
        }
        key.tap()
    }

    private func dismissBilingualKeyboardCardIfPresent() {
        let title = app.staticTexts["Type español e inglés"]
        guard title.exists else { return }
        let detail = app.staticTexts["Type both languages on the same keyboard. Customize in Settings."]
        let next = app.buttons["Continue"]
        guard detail.exists, next.exists, next.isHittable else {
            XCTFail("Expected the bilingual keyboard setup card and its Continue button.")
            return
        }
        next.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    private func type(_ fields: [(id: String, text: String)], dismissKeyboard: Bool = true,
                      afterDigit: ((String, XCUIElement) -> Void)? = nil) {
        var previousDone: String?
        for entry in fields {
            let (id, text) = entry
            let field = comparisonInput(id)
            // A partially exposed row can be hittable underneath the software keyboard.
            if let previousDone {
                if app.buttons[previousDone].exists &&
                    (!field.exists || !field.isHittable || !comparisonInputViewport().contains(field.frame)) {
                    dismissComparisonKeyboard(previousDone)
                }
            }
            focusComparisonInput(field)
            let fieldDone = app.buttons["comparison.done." + id]
            if !fieldDone.exists && !fieldDone.waitForExistence(timeout: 3) {
                if let previousDone, app.buttons[previousDone].exists { dismissComparisonKeyboard(previousDone) }
                focusComparisonInput(field)
                guard fieldDone.exists || fieldDone.waitForExistence(timeout: 3) else {
                    XCTFail("The comparison field must own keyboard focus before typing: " + id)
                    return
                }
            }
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 5))
            // For a standalone whole number, operate the displayed keys before
            // dismissing the numeric keyboard. The needed amount may have multiple digits.
            let numericFields = ["needed", "stock", "aQuantity", "aPrice", "bQuantity", "bPrice", "itemCap"]
            if fields.count == 1, numericFields.contains(id), !text.isEmpty,
               text.allSatisfy({ $0.isASCII && $0.isNumber }) {
                for digit in text {
                    tapComparisonKey(digit, on: keyboard)
                    afterDigit?(String(digit), field)
                }
            } else if field.exists {
                field.typeText(text)
            } else {
                // At accessibility sizes the focused row can scroll out of the snapshot.
                app.typeText(text)
            }
            previousDone = "comparison.done." + id
        }
        if dismissKeyboard, let previousDone { dismissComparisonKeyboard(previousDone) }
        for (id, text) in fields {
            let field = comparisonInput(id)
            // UIKit exposes the value of an offscreen row while it is still in the hierarchy.
            if !field.exists { reveal(field) }
            XCTAssertEqual(field.value as? String, text, "Typed input must reach its intended field")
        }
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func reviewActionViewport(above footer: XCUIElement) -> CGRect {
        let form = app.collectionViews["ledgerImportForm"]
        let top = max(form.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        return CGRect(x: form.frame.minX + 18, y: top, width: max(0, form.frame.width - 36),
                      height: max(0, footer.frame.minY - top))
    }

    private func revealReviewAction(_ target: XCUIElement, above summary: XCUIElement, initiallyUpward: Bool = true,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let area = reviewActionViewport(above: summary)
        guard area.width > 0, area.height > 44 else {
            XCTFail("The review form has no usable space above its pinned totals.", file: file, line: line)
            return
        }
        for attempt in 0..<36 {
            let frame = target.exists ? target.frame : .zero
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if !frame.isEmpty && area.insetBy(dx: 0, dy: 8).contains(center) && target.isHittable { return }
            let upward = frame.isEmpty ? (attempt < 18 ? initiallyUpward : !initiallyUpward) : frame.midY > area.midY
            app.scrollForm(in: area, upward: upward, besideFields: true)
        }
        XCTFail("Could not reach the review action above the pinned totals: \(target)", file: file, line: line)
    }

    private func tap(_ target: XCUIElement) {
        reveal(target)
        target.tap()
    }

    private func tapScreenCenter(of frame: CGRect) {
        let origin = app.frame.origin
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - origin.x, dy: frame.midY - origin.y)).tap()
    }

    private func tapVisibleControl(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(target.waitForExistence(timeout: 8) && target.isEnabled,
                      "Could not find an enabled \(target)", file: file, line: line)
        let frame = target.frame
        XCTAssertTrue(!frame.isEmpty && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)),
                      "Control is outside the screen \(target)", file: file, line: line)
        tapScreenCenter(of: frame)
    }

    /// Query by stable identifiers and scroll the native container. No screen
    /// coordinates, content seeding, or hardcoded screen-size assumptions.
    private func reveal(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if target.exists && target.isHittable { return }
        let scroll: XCUIElement
        if app.collectionViews.firstMatch.exists { scroll = app.collectionViews.firstMatch }
        else if app.tables.firstMatch.exists { scroll = app.tables.firstMatch }
        else if app.scrollViews.firstMatch.exists { scroll = app.scrollViews.firstMatch }
        else { scroll = app }
        // After keyboard dismissal, a previous row can sit above the visible form.
        if target.exists {
            let frame = target.frame
            if !frame.isEmpty && frame.midY < scroll.frame.midY {
                scroll.swipeDown(velocity: .slow)
                if target.exists && target.isHittable { return }
            }
        }
        for _ in 0..<18 {
            scroll.swipeUp(velocity: .slow)
            if target.exists && target.isHittable { return }
        }
        for _ in 0..<24 {
            scroll.swipeDown(velocity: .slow)
            if target.exists && target.isHittable { return }
        }
        XCTFail("Could not reveal \(target)", file: file, line: line)
    }

    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

@MainActor
extension XCUIApplication {
    func groceryCurrencyPicker(_ screenID: String) -> XCUIElement {
        buttons.matching(NSPredicate(format: "identifier IN %@", [screenID, "grocery.currency"])).firstMatch
    }

    func selectGroceryCurrency(code: String, label: String) {
        let choice = buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                   "grocery.currency." + code, label)).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "Expected a currency option named " + label)
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
    }
}

@MainActor
func assertGroceryCurrency(_ expected: String, in picker: XCUIElement, file: StaticString = #filePath,
                           line: UInt = #line) {
    let displayed = [picker.label, picker.value as? String ?? ""].joined(separator: " ")
    XCTAssertTrue(displayed.contains(expected), "Expected " + expected + " in " + displayed, file: file, line: line)
}
