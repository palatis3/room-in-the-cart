import XCTest

/// Shipping app, ordinary typed entry and native navigation. Relaunch uses the
/// same durable workspace with no prefilled model or replacement app root.
@MainActor final class NavigationRestorationUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws { app.terminate() }

    func testFourAdultDestinationsAndPantryRestoreWithoutEnablingInventory() {
        launch(reset: true)
        let tabs = app.tabBars.buttons
        XCTAssertEqual(tabs.allElementsBoundByIndex.map(\.label), ["Pantry", "Shop", "Dinners", "History"])
        XCTAssertTrue(tabs["Pantry"].isSelected, "A fresh adult workspace starts in Pantry.")
        XCTAssertTrue(app.buttons["pantry.setup.apply"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["pantry.setup.firstFood"].label, "Add my first food")
        capture("Market Journal - Pantry first use")
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(tabs["Pantry"].isSelected)
        XCTAssertTrue(app.buttons["pantry.setup.apply"].waitForExistence(timeout: 10))
        tap(tabs["Shop"])
        XCTAssertTrue(element("quickGrocery.name").waitForExistence(timeout: 10))
        capture("Market Journal - Shop")
        tap(tabs["Dinners"])
        XCTAssertTrue(app.staticTexts["No dinner planned"].waitForExistence(timeout: 8))
        capture("Market Journal - Dinners")
        tap(tabs["History"])
        XCTAssertTrue(app.buttons["records.startComparison"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["records.findComparison"].exists)
        XCTAssertFalse(app.buttons["records.sharedPlacementReports"].exists)
        XCTAssertFalse(app.buttons["records.priceBudgetHistory"].exists)
        XCTAssertFalse(app.buttons["Family decision history"].exists)
        capture("Market Journal - Records")
    }

    func testShopLastCheckKeepsUnpricedBasketAvailableThroughRelaunchAndUndo() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let field = element("quickGrocery.name")
        tap(field)
        field.typeText("Pears\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        XCTAssertTrue(app.buttons["shop.startPicking"].waitForExistence(timeout: 8))
        tap(app.buttons["Check Pears"])
        let review = app.buttons["shop.reviewBasket"]
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(app.buttons["shop.startPicking"].exists)
        XCTAssertFalse(app.buttons["shop.resumePicking"].exists)
        XCTAssertEqual(app.buttons.matching(identifier: "openPickupList").count, 1)
        XCTAssertEqual(app.buttons.matching(identifier: "shop.receipts").count, 1)
        capture("Shop - Last item checked")
        review.tap()
        let store = app.navigationBars["Shop in store"]
        XCTAssertTrue(store.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["inStoreSubtotal"].wait(for: \.label, toEqual: "Picked subtotal unknown", timeout: 8))
        capture("Shop - Basket without a price")
        tap(store.buttons["Done"])
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 8))
        tap(app.buttons["shop.undoCheck"])
        XCTAssertTrue(app.buttons["shop.startPicking"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Check Pears"].exists)
        XCTAssertFalse(review.exists)
        XCTAssertFalse(app.buttons["shop.receipts"].exists, "Receipt history should be back under More shopping tools.")
    }

    func testShopReceiptHistoryOpensPrivateSetupWithoutCreatingFoodOrAList() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        XCTAssertTrue(element("quickGrocery.name").waitForExistence(timeout: 8))
        let receipts = app.shopToolButton("shop.receipts")
        reveal(receipts)
        XCTAssertEqual(receipts.label, "Receipt history")
        receipts.tap()
        XCTAssertTrue(app.navigationBars["Receipt history"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["No reviewed receipts on this iPhone yet."].waitForExistence(timeout: 10))
        capture("Shop - Private receipts before setup")
        tap(app.navigationBars.firstMatch.buttons.firstMatch)
        XCTAssertTrue(element("quickGrocery.firstDestination").waitForExistence(timeout: 8))
        tap(app.tabBars.buttons["Pantry"])
        XCTAssertTrue(app.buttons["pantry.setup.firstFood"].waitForExistence(timeout: 8))
    }

    func testShopMissingAmountUpdatesListBeforeSavingAPrivateDraftAndPromotesReceiptHistory() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["shop.addFirstList"])
        let editor = app.textViews["ledgerImportText"]
        tap(editor)
        editor.typeText("2 wraps\nMilk")
        tap(app.buttons["ledgerReviewImport"])
        tap(app.buttons["ledgerCommitImport"])
        let checkout = app.buttons["ledger.reviewCheckout"]
        XCTAssertTrue(checkout.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        tap(checkout)
        let milk = app.buttons["Set amount for Milk"]
        XCTAssertTrue(milk.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(milk.value as? String, "Saving updates this grocery on your shopping list.")
        capture("Shop - Milk needs a quantity")
        milk.tap()
        let amount = app.textFields["Amount to buy"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        let update = app.buttons["ledgerSaveContributionChanges"]
        XCTAssertFalse(update.isEnabled)
        tap(amount)
        amount.typeText("1")
        XCTAssertTrue(update.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        XCTAssertEqual(update.label, "Update shopping list")
        capture("Shop - Update Milk on the shopping list")
        update.tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
        XCTAssertFalse(milk.exists)
        tap(app.buttons["checkoutReview.prepare"])
        let save = app.buttons["checkoutReview.save"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(save.frame))
        XCTAssertGreaterThanOrEqual(save.frame.height, 44)
        XCTAssertEqual(save.label, "Save private draft")
        XCTAssertTrue(app.staticTexts["No order will be placed."].exists)
        capture("Shop - Saving a private draft")
        for (name, expected) in [("wraps", "2 units"), ("Milk", "1 unit")] {
            let row = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "checkoutReview.purchase.", name
            )).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.value as? String, expected)
            if app.frame.height >= 812 && app.frame.width >= 375 {
                XCTAssertTrue(app.windows.firstMatch.frame.contains(row.frame))
                XCTAssertGreaterThan(row.frame.height, 0)
                XCTAssertLessThan(row.frame.maxY, save.frame.minY)
            }
        }
        save.tap()
        XCTAssertTrue(app.staticTexts["Draft · no order placed"].waitForExistence(timeout: 10))
        capture("Shop - Private pickup draft")
        tap(app.buttons["ledger.closeCheckout"])
        XCTAssertTrue(checkout.waitForExistence(timeout: 8))
        let item = app.fullListGrocery(labeled: "Inspect Milk")
        reveal(item)
        XCTAssertTrue((item.value as? String)?.contains("1 item") == true)
        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        let receipts = app.buttons["shop.receipts"]
        XCTAssertTrue(receipts.waitForExistence(timeout: 8))
        reveal(receipts)
        receipts.tap()
        XCTAssertTrue(app.navigationBars["Receipt history"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["pantry.setup.apply"].waitForExistence(timeout: 10))
        capture("Shop - Receipt privacy and reservations")
        tap(app.navigationBars.firstMatch.buttons.firstMatch)
        XCTAssertTrue(app.buttons["openPickupList"].waitForExistence(timeout: 8))
    }

    func testListCheckoutReviewReturnsToTheSameListWithoutApplyingTheCopy() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let field = element("quickGrocery.name")
        tap(field)
        for name in ["2 Pears", "4 Limes", "1 Milk"] {
            field.typeText(name + "\n")
            let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                         "quickGrocery.undo", name)).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 8))
        }
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        let checkout = app.buttons["ledger.reviewCheckout"]
        XCTAssertTrue(checkout.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        capture("Shop - Full list before review")
        tap(checkout)
        let review = app.buttons["checkoutReview.prepare"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        capture("Shop - Check the list before copying")
        tap(review)
        let apply = app.buttons["checkoutReview.save"]
        reveal(apply)
        XCTAssertTrue(apply.isHittable)
        capture("Shop - Unsaved checkout review")
        tap(app.buttons["ledger.closeCheckout"])
        XCTAssertTrue(checkout.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["ledger.outstandingCount"].label, "3 to buy")
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(checkout.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["ledger.outstandingCount"].label, "3 to buy")
        tap(checkout)
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Open saved checkout"].exists)
        XCTAssertFalse(app.buttons["checkoutReview.save"].exists)
    }

    func testShopPreviewOpensQuantityWithoutCheckingAndRestoresOnlyTheCheckedGrocery() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        capture("Market Journal - Shop first use")
        tap(entry)
        for name in ["Pears", "Eggs"] {
            entry.typeText(name + "\n")
            let receipt = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                          "quickGrocery.undo", name)).firstMatch
            XCTAssertTrue(receipt.waitForExistence(timeout: 8))
        }
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        let check = app.buttons["Check Pears"]
        let otherCheck = app.buttons["Check Eggs"]
        reveal(check)
        let id = check.identifier.replacingOccurrences(of: "shop.check-", with: "")
        let inspect = app.buttons["shop.inspect-" + id]
        XCTAssertTrue(inspect.isHittable)
        XCTAssertGreaterThanOrEqual(check.frame.width, 44)
        XCTAssertGreaterThanOrEqual(inspect.frame.height, 44)
        XCTAssertFalse(check.frame.intersects(inspect.frame))
        capture("Market Journal - Shop with two groceries")
        tap(inspect)
        let details = app.navigationBars["Item details"]
        XCTAssertTrue(details.waitForExistence(timeout: 8))
        tap(app.buttons["ledgerEditQuantityAndNotes"])
        let editor = app.navigationBars["Quantity and notes"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        capture("Market Journal - Grocery quantity and notes")
        tap(editor.buttons["Cancel"])
        tap(details.buttons["Close"])
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        let before = otherCheck.frame.midY
        tap(check)
        let undo = app.buttons["shop.undoCheck"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertTrue(undo.label.contains("Pears"))
        let checked = app.buttons["shop.check-" + id]
        XCTAssertTrue(checked.isSelected)
        XCTAssertTrue(checked.label.contains("Pears"))
        XCTAssertTrue(otherCheck.isHittable)
        let after = otherCheck.frame.midY
        XCTAssertEqual(before, after, accuracy: 2, "Checking Pears must leave the center of the Eggs target in place.")
        let geometry = XCTAttachment(string: "Eggs center before: \(before) pt. After: \(after) pt.")
        geometry.name = "Shop neighbor tap center"; geometry.lifetime = .keepAlways; add(geometry)
        capture("Market Journal - Checked pears beside eggs")
        tap(undo)
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        XCTAssertFalse(check.isSelected)
        XCTAssertFalse(otherCheck.isSelected)
        XCTAssertFalse(undo.exists)
        tap(check)
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertTrue(checked.isSelected)
        XCTAssertFalse(otherCheck.isSelected)
        app.terminate()
        launch(reset: false)
        XCTAssertFalse(check.exists)
        XCTAssertTrue(otherCheck.exists)
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertTrue(undo.label.contains("Pears"))
        tap(undo)
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        XCTAssertTrue(otherCheck.exists)
    }

    func testNumberOpensQuantityEditorInShopAndFullListAndCartonsSurviveRelaunch() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("2 Milk\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        let inspect = app.buttons["Inspect Milk"]
        let editor = app.navigationBars["Quantity and notes"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 8))
        let id = inspect.identifier.replacingOccurrences(of: "shop.inspect-", with: "")
        func tapNumber(_ button: XCUIElement, beside inspect: XCUIElement, checkbox: XCUIElement) {
            reveal(button)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertFalse(button.frame.intersects(inspect.frame))
            XCTAssertFalse(button.frame.intersects(checkbox.frame))
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
        }
        let quickAmount = app.buttons["shop.editAmount-" + id]
        tapNumber(quickAmount, beside: inspect, checkbox: app.buttons["shop.check-" + id])
        XCTAssertEqual(app.staticTexts["ledgerContributionName"].label, "Milk")
        XCTAssertTrue(app.staticTexts["Original wording: 2 Milk"].exists)
        let unit = app.buttons["ledgerContributionUnit"]
        tap(unit)
        tap(app.buttons["cartons"])
        XCTAssertEqual(unit.value as? String, "cartons")
        tap(app.buttons["ledgerSaveContributionChanges"])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))

        app.terminate()
        launch(reset: false)
        XCTAssertTrue(quickAmount.waitForExistence(timeout: 8))
        XCTAssertEqual(quickAmount.value as? String, "Milk, 2 cartons")
        tap(app.buttons["openPickupList"])
        let fullAmount = app.buttons["ledgerEditAmount-" + id]
        let fullCheck = app.buttons["ledgerCheck-" + id]
        tapNumber(fullAmount, beside: app.fullListGrocery(labeled: "Inspect Milk"), checkbox: fullCheck)
        XCTAssertEqual(app.textFields["Quantity (optional)"].value as? String, "2")
        XCTAssertEqual(unit.value as? String, "cartons")
        tap(editor.buttons["Cancel"])
        XCTAssertTrue(fullCheck.waitForExistence(timeout: 8))
        XCTAssertEqual(fullAmount.value as? String, "Milk, 2 cartons")

        tap(app.buttons["ledgerInStore"])
        let aisle = app.collectionViews["inStoreAisle"]
        let remainingMilk = aisle.cells.containing(.button, identifier: "inStoreCheck-" + id).element
        let tripRow = remainingMilk.buttons["tripDetails-" + id]
        tap(tripRow)
        tap(app.buttons["tripPickPart"])
        let picked = app.textFields["tripPartialAmount"]
        XCTAssertTrue(picked.waitForExistence(timeout: 8))
        XCTAssertTrue([picked.label, picked.placeholderValue ?? ""].contains("Amount picked (cartons)"))
        assertPartialPickReady(picked)
        let one = app.keyboards.keys["1"]
        XCTAssertTrue(one.waitForExistence(timeout: 5))
        one.tap()
        saveSinglePartialPick(picked)
        let store = app.navigationBars["Shop in store"]
        tap(store.buttons["Done"])
        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        let summary = "1 carton of 2 cartons picked · 1 carton still needed"
        func assertPartiallyPickedMilk() {
            let row = app.buttons["shop.inspect-" + id]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            XCTAssertEqual(row.label, "Inspect Milk")
            XCTAssertEqual(row.value as? String, summary)
            XCTAssertTrue(row.staticTexts["1 carton still needed"].exists)
            XCTAssertEqual(app.buttons["shop.check-" + id].label, "Review remaining amount for Milk")
            XCTAssertFalse(quickAmount.exists, "An existing partial pick protects its original requested quantity.")
        }
        assertPartiallyPickedMilk()

        app.terminate()
        launch(reset: false)
        assertPartiallyPickedMilk()
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerInStore"])
        XCTAssertTrue(tripRow.waitForExistence(timeout: 8))
        XCTAssertTrue((tripRow.value as? String)?.contains(summary) == true, tripRow.debugDescription)
        tap(tripRow)
        tap(app.buttons["Undo for Milk"])
        XCTAssertTrue(tripRow.waitForExistence(timeout: 8))
        XCTAssertEqual(tripRow.label, "Details for Milk")
        let restored = tripRow.value as? String ?? ""
        XCTAssertTrue(restored.contains("2 cartons"), restored)
        XCTAssertFalse(restored.contains("still needed"), restored)
        XCTAssertFalse(aisle.buttons["inStoreUncheck-" + id].exists)
        tap(store.buttons["Done"])
        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        XCTAssertTrue(quickAmount.waitForExistence(timeout: 8))
        XCTAssertEqual(quickAmount.value as? String, "Milk, 2 cartons")
    }

    func testPickedDiscountAndUnknownMilkReopenInTheGuestTrip() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let field = element("quickGrocery.name")
        tap(field)
        for name in ["Beans", "Rice", "Milk"] {
            field.typeText(name + "\n")
            let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                         "quickGrocery.undo", name)).firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 8))
        }
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerInStore"])

        func enter(_ text: String, into id: String) {
            let input = app.textFields[id]
            tap(input)
            input.typeText(text)
            tap(app.buttons["inStoreAmountDone"])
        }
        @discardableResult func pick(_ grocery: String) -> String {
            let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                         "inStoreCheck-", "Check " + grocery)).element
            XCTAssertTrue(check.wait(for: \.isHittable, toEqual: true, timeout: 8), check.debugDescription)
            let lineID = String(check.identifier.dropFirst("inStoreCheck-".count))
            check.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return lineID
        }
        pick("Beans")
        tap(app.buttons["inStoreLastPrice"])
        tap(app.buttons["inStorePriceBasis"])
        tap(app.buttons["Per pack"])
        enter("2.50", into: "inStoreAmount")
        enter("2", into: "inStoreMeasuredAmount")
        enter("1.00", into: "inStoreDiscount")
        XCTAssertTrue(app.staticTexts["Picked line total · $4.00"].exists)
        tap(app.buttons["Save price"])
        pick("Rice")
        tap(app.buttons["inStoreLastPrice"])
        enter("3.00", into: "inStoreAmount")
        tap(app.buttons["Save price"])
        let milkID = pick("Milk")

        func verifySubtotal() {
            let subtotal = app.staticTexts["inStoreSubtotal"]
            XCTAssertTrue(subtotal.wait(for: \.label, toEqual: "$7.00 · 2 of 3 prices included", timeout: 8))
            XCTAssertTrue(app.staticTexts["Missing total · Milk"].exists)
        }
        verifySubtotal()
        app.terminate()
        launch(reset: false)
        // The list is restored after the tab bar appears. Its in-store sheet opens on request.
        XCTAssertTrue(app.buttons["ledgerShopPicker"].waitForExistence(timeout: 15))
        tap(app.buttons["ledgerInStore"])
        verifySubtotal()
        let milkPrice = app.buttons["inStorePrice-" + milkID]
        reveal(milkPrice)
        XCTAssertEqual(milkPrice.label, "Enter price for Milk")
        XCTAssertTrue((milkPrice.value as? String)?.contains("Price unknown") == true)
    }

    func testProductBackupSurvivesRelaunchBesideTheUncheckedGrocery() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Oats\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "ledgerInspect-", "Oats")).firstMatch
        tap(item)
        tap(app.buttons["stapleProduct.open"])
        let preferred = app.textFields["stapleProduct.preferred.detail"]
        tap(preferred)
        preferred.typeText("Blue tin\n")
        capture("Pin a favorite product")
        tap(app.buttons["stapleProduct.addBackup"])
        let backup = app.textFields["stapleProduct.backup.detail"]
        tap(backup)
        backup.typeText("Green bag\n")
        let ask = app.switches["stapleProduct.ask"]
        reveal(ask)
        ask.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(ask.value as? String, "1")
        let save = app.buttons["stapleProduct.save"]
        reveal(save)
        capture("Review product and backup")
        tap(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        tap(app.tabBars.buttons["Shop"])
        if !item.exists { tap(app.buttons["openPickupList"]) }
        reveal(item)
        let present = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@ AND value CONTAINS %@", "Blue tin", "Green bag"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [present], timeout: 8), .completed)
        capture("Pinned choices on the shopping list")
    }

    func testExistingGroceryStockLookupReturnsToTheUncheckedRowWithInactivePantry() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Pears\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerInStore"])
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                    "tripDetails-", "Pears")).firstMatch
        tap(row)
        tap(app.buttons["trip.stock.open"])
        XCTAssertTrue(app.staticTexts["trip.stock.unavailable"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["trip.stock.noMatch"].exists)
        tap(app.navigationBars["Check pantry stock"].buttons.firstMatch)
        tap(app.navigationBars["Item details"].buttons["Done"])
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Check Pears"].exists)
    }

    func testShopShowsRemainingQuantityAfterAPartialPick() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Pears\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        // Return keeps the first entry session open. Finish the last grocery
        // with Add so a separate dismissal cannot race the receipt update.
        entry.typeText("Limes")
        XCTAssertEqual(entry.value as? String, "Limes")
        tap(app.buttons["quickGrocery.add"])
        let addedLimes = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                         "quickGrocery.undo", "Limes")).firstMatch
        XCTAssertTrue(addedLimes.waitForExistence(timeout: 8))
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.dismissKeyboard"))
        let inspect = app.buttons["Inspect Pears"]
        XCTAssertTrue(inspect.waitForExistence(timeout: 8))
        let amountID = inspect.identifier.replacingOccurrences(of: "shop.inspect-", with: "shop.editAmount-")
        let directAmount = app.buttons[amountID]
        XCTAssertEqual(directAmount.value as? String, "Pears")
        tap(directAmount)
        let editor = app.navigationBars["Quantity and notes"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let quantity = app.textFields["Quantity (optional)"]
        quantity.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).tap()
        quantity.typeText("4")
        XCTAssertEqual(quantity.value as? String, "4")
        let saveQuantity = app.buttons["ledgerSaveContributionChanges"]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerSaveContributionChanges"))
        XCTAssertTrue(saveQuantity.isEnabled && saveQuantity.isHittable)
        saveQuantity.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(inspect.waitForExistence(timeout: 8))
        XCTAssertTrue((directAmount.value as? String)?.contains("4") == true)
        XCTAssertTrue(directAmount.isHittable)
        XCTAssertFalse(directAmount.frame.intersects(inspect.frame))
        capture("Market Journal - Four pears in Shop")
        tap(directAmount)
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(quantity.value as? String, "4")
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.buttons["Check Pears"].waitForExistence(timeout: 8))
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerInStore"])
        let tripRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "tripDetails-", "Pears")).firstMatch
        let partial = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                      "tripPartShortcut-", "Pick part of Pears")).firstMatch
        reveal(partial)
        XCTAssertGreaterThanOrEqual(partial.frame.width, 44)
        XCTAssertGreaterThanOrEqual(partial.frame.height, 44)
        XCTAssertTrue(tripRow.isHittable)
        XCTAssertFalse(partial.frame.intersects(tripRow.frame))
        capture("Shop - Pick part from the amount")
        tap(partial)
        let picked = app.textFields["tripPartialAmount"]
        assertPartialPickReady(picked)
        let guidance = app.staticTexts["tripPartialAmountGuidance"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        XCTAssertTrue(guidance.label.contains("4"), guidance.label)
        XCTAssertFalse(app.buttons["tripSavePart"].isEnabled)
        let one = app.keyboards.keys["1"]
        XCTAssertTrue(one.waitForExistence(timeout: 5), "The first keyboard should offer numbers for the picked amount.")
        one.tap()
        let dismissKeyboard = app.buttons["tripPartKeyboardDone"]
        XCTAssertTrue(dismissKeyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(dismissKeyboard.label, "Dismiss keyboard")
        let savePick = app.buttons["tripSavePartAboveKeyboard"]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "tripSavePartAboveKeyboard"))
        XCTAssertEqual(savePick.label, "Pick 1 item")
        XCTAssertTrue(savePick.isEnabled)
        capture("Shop - Confirm a partial pick above the keyboard")
        tap(savePick)
        XCTAssertTrue(picked.waitForNonExistence(timeout: 8))
        let priceID = amountID.replacingOccurrences(of: "shop.editAmount-", with: "inStorePrice-")
        let price = app.buttons[priceID]
        if app.frame.height >= 850 {
            XCTAssertTrue(price.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertTrue(app.buttons["inStore.jumpToBasket"].waitForNonExistence(timeout: 5),
                          "Do not offer a jump to the fully visible picked grocery.")
        }
        capture("Shop - One picked and three to go")
        let store = app.navigationBars["Shop in store"]
        tap(store.buttons["Done"])
        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        XCTAssertTrue(inspect.waitForExistence(timeout: 8))
        reveal(inspect)
        let amount = inspect.value as? String ?? ""
        XCTAssertTrue(amount.contains("1") && amount.contains("3"), amount)
        XCTAssertTrue(app.buttons["shop.resumePicking"].exists)
        XCTAssertFalse(app.buttons["shop.startPicking"].exists)
        XCTAssertFalse(app.buttons["shop.reviewBasket"].exists)
        let remainingReview = app.buttons["Review remaining amount for Pears"]
        XCTAssertTrue(remainingReview.exists)
        tap(remainingReview)
        XCTAssertTrue(app.buttons["trip.pickRemaining"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["trip.editRequestedQuantity"].exists)
        tap(app.navigationBars["Item details"].buttons["Done"])
        XCTAssertEqual(inspect.value as? String, amount)
        capture("Market Journal - Shop after picking one of four pears")
    }

    func testStopOutcomeFromShopAndFullListSurvivesSpanishRelaunch() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Limes\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "quickGrocery.dismissKeyboard"))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.dismissKeyboard"))
        let id = app.buttons["Check Limes"].identifier.replacingOccurrences(of: "shop.check-", with: "")
        tap(app.buttons["shop.startPicking"])
        tap(app.buttons["tripDetails-" + id])
        tap(app.buttons["Department for Limes"])
        tap(app.buttons["Produce"])
        tap(app.buttons["trip.editRequestedQuantity"])
        let amount = app.textFields["Quantity (optional)"]
        tap(amount)
        app.typeText("3")
        XCTAssertEqual(amount.value as? String, "3")
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "ledgerSaveContributionChanges"))
        tap(app.buttons["ledgerSaveContributionChanges"])
        XCTAssertTrue(app.buttons["ledgerSaveContributionChanges"].waitForNonExistence(timeout: 8))
        tap(app.buttons["tripUnavailable"])
        tap(app.buttons["tripReminders.finish"])
        let observation = app.buttons["shop.check-" + id]
        reveal(observation)
        XCTAssertEqual(observation.label, "Review stop for Limes")
        XCTAssertEqual(observation.value as? String, "Couldn’t find it at this stop")
        XCTAssertFalse(app.buttons["Check Limes"].exists)
        capture("Shop shows the saved stop outcome")

        app.terminate()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        reveal(observation)
        XCTAssertEqual(observation.label, "Revisar la parada para Limes")
        XCTAssertEqual(observation.value as? String, "No lo encontré en esta tienda")
        tap(app.buttons["openPickupList"])
        let row = app.buttons["ledgerCheck-" + id]
        reveal(row)
        XCTAssertEqual(row.value as? String, "No lo encontré en esta tienda")
        capture("Spanish large text full list keeps the same visit")
        tap(row)
        let detailTitle = "Detalles del artículo"
        XCTAssertTrue(app.navigationBars[detailTitle].waitForExistence(timeout: 8))
        tap(app.buttons["Deshacer el cambio de Limes"])
        app.revealRestoredGrocery(row, afterDismissing: detailTitle)
        XCTAssertEqual(row.label, "Marcar Limes")
        let details = app.buttons["ledgerInspect-" + id]
        // At AX5 the check can be hittable while the inspection link is clipped.
        // Undo reflows the row, so the link can be on either side of the viewport.
        app.revealRestoredGrocery(details, afterDismissing: detailTitle)
        XCTAssertTrue((details.value as? String)?.contains("3") == true)
        XCTAssertTrue((details.value as? String)?.contains("Produce") == true)
    }

    func testHistoryRestoresTrashWithoutChangingTheWorkingList() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Papaya\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        let picker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let original = picker.label
        let fruit = app.fullListGrocery(labeled: "Inspect Papaya")
        reveal(fruit)
        let originalID = fruit.identifier
        tap(fruit)
        tap(app.buttons["Review removing this item"])
        tap(app.buttons["Move item to Trash"])
        XCTAssertTrue(element("ledger.inTrash").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["ledgerEditItemDetails"].exists)
        XCTAssertFalse(app.buttons["ledgerEditQuantityAndNotes"].exists)
        XCTAssertFalse(app.buttons["Review removing this item"].exists)
        capture("Shop - Removed grocery can be restored")
        let back = app.navigationBars["Item details"].buttons.firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 8))
        back.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        XCTAssertFalse(fruit.exists)
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let name = element("ledgerShopName")
        tap(name)
        name.typeText("Friday market")
        tap(app.buttons["ledgerCreateShop"])
        app.assertSelectedShoppingList(named: "Friday market")
        tap(entry)
        entry.typeText("Oranges\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["Check Oranges"])
        tap(entry)
        entry.typeText("Chiles")
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.tabBars.buttons["History"])
        let history = app.buttons["records.checkedGroceries"]
        reveal(history)
        XCTAssertTrue(history.label.contains("Friday market") && history.label.contains("Oranges"), history.label)
        tap(history)
        let source = element("history.checked.source")
        XCTAssertTrue(source.label.contains("Friday market"), source.label)
        tap(source)
        tap(app.buttons[original])
        let restore = app.buttons["Restore Papaya"]
        XCTAssertTrue(restore.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.buyAgain-")).firstMatch.exists)
        tap(restore)
        let result = element("history.result")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(result.label.contains("Papaya") && result.label.contains(original) && result.label.contains("To buy"), result.label)
        XCTAssertTrue(source.label.contains(original), source.label)
        XCTAssertFalse(restore.exists)
        tap(app.navigationBars["List history"].buttons["Done"])
        tap(app.tabBars.buttons["Shop"])
        app.assertSelectedShoppingList(named: "Friday market")
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertEqual(entry.value as? String, "Chiles")
        XCTAssertFalse(fruit.exists)
        tap(picker)
        tap(app.buttons[original])
        app.assertSelectedShoppingList(named: original)
        XCTAssertTrue(fruit.waitForExistence(timeout: 8))
        XCTAssertEqual(fruit.identifier, originalID)
        app.terminate()
        launch(reset: false)
        app.assertSelectedShoppingList(named: original)
        XCTAssertTrue(fruit.waitForExistence(timeout: 8))
        XCTAssertEqual(fruit.identifier, originalID)
        XCTAssertEqual(app.collectionViews.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                                        "ledgerInspect-", "Inspect Papaya")).count, 1)
    }

    func testCheckedGroceryHistoryCopiesToExplicitDestinationWithoutReopening() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Oat milk\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        let checked = app.buttons["Check Oat milk"]
        let originalID = checked.identifier.replacingOccurrences(of: "shop.check-", with: "")
        tap(checked)
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerShopPicker"])
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let name = element("ledgerShopName")
        tap(name)
        name.typeText("Friday market")
        tap(app.buttons["ledgerCreateShop"])
        app.assertSelectedShoppingList(named: "Friday market")
        tap(app.tabBars.buttons["History"])
        let history = app.buttons["records.checkedGroceries"]
        reveal(history)
        XCTAssertTrue(history.label.contains("Oat milk") && history.label.contains("Shopping list"))
        tap(history)
        let buyAgain = app.buttons["history.buyAgain-" + originalID]
        XCTAssertTrue(buyAgain.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertGreaterThanOrEqual(buyAgain.frame.width, 44)
        XCTAssertGreaterThanOrEqual(buyAgain.frame.height, 44)
        capture("History — Reopen or buy again")
        tap(buyAgain)
        let review = app.buttons["history.buyAgain.review"]
        XCTAssertFalse(review.isEnabled)
        tap(element("history.buyAgain.destination"))
        tap(app.buttons["Friday market"])
        tap(review)
        XCTAssertTrue(app.staticTexts["Add to Friday market"].exists || app.staticTexts["ADD TO FRIDAY MARKET"].exists)
        tap(app.buttons["history.buyAgain.apply"])
        let reopen = app.buttons["Reopen Oat milk"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 8))
        let result = element("history.result")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(result.label.contains("Friday market"), result.label)
        tap(reopen)
        XCTAssertTrue(reopen.waitForNonExistence(timeout: 8))
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(result.label.contains("Shopping list") && result.label.contains("Oat milk"), result.label)
        XCTAssertTrue(element("history.checked.source").label.contains("Shopping list"))
        tap(app.navigationBars["List history"].buttons["Done"])
        tap(app.tabBars.buttons["Shop"])
        app.assertSelectedShoppingList(named: "Friday market")
        let added = app.buttons["Check Oat milk"]
        reveal(added)
        XCTAssertNotEqual(added.identifier, "ledgerCheck-" + originalID)
    }

    func testNamedCheckUndoSurvivesRelaunchAndRestoresOnlyTheCheckedRow() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("milk\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 10))
        entry.typeText("eggs\n")
        let eggsAdded = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "quickGrocery.undo", "eggs")).firstMatch
        XCTAssertTrue(eggsAdded.waitForExistence(timeout: 10))
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let viewList = app.buttons["openPickupList"]
        XCTAssertTrue(viewList.isHittable)
        XCTAssertEqual(app.buttons.matching(identifier: "openPickupList").count, 1)
        XCTAssertEqual(viewList.label, "View shopping list")
        XCTAssertLessThanOrEqual(viewList.frame.maxY, keyboard.frame.minY)
        capture("Quick entry with View shopping list and Undo")
        viewList.tap()
        let milk = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "ledgerCheck-", "milk")).firstMatch
        let eggs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "ledgerCheck-", "eggs")).firstMatch
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        let milkID = milk.identifier, eggsID = eggs.identifier
        let inspect = app.fullListGrocery(labeled: "Inspect milk")
        XCTAssertTrue(inspect.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertGreaterThanOrEqual(inspect.frame.height, 44)
        inspect.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        let detail = app.navigationBars["Item details"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["milk"].exists)
        tap(detail.buttons.firstMatch)
        XCTAssertTrue(detail.waitForNonExistence(timeout: 8))
        let department = app.buttons["Department for milk"]
        XCTAssertTrue(department.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertGreaterThanOrEqual(department.frame.width, 44)
        XCTAssertGreaterThanOrEqual(department.frame.height, 44)
        department.tap()
        tap(app.buttons["Bakery"])
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Bakery"), object: department)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        tap(milk)
        let undo = app.buttons["ledgerUndoCheck"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertTrue(undo.label.contains("milk"))
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        tap(undo)
        XCTAssertTrue(app.buttons[milkID].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons[eggsID].exists)
        XCTAssertFalse(undo.exists)
    }

    func testInListPickupCreationAndSwitchRestoreTheChosenList() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        app.createEmptyShoppingList { tap($0) }
        let picker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let firstName = picker.label
        let secondName = "Second pickup"
        let search = app.textFields["ledgerSearch"]
        tap(search)
        search.typeText("rice")
        XCTAssertEqual(search.value as? String, "rice")
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let name = element("ledgerShopName")
        tap(name)
        name.typeText(secondName)
        tap(app.buttons["ledgerCreateShop"])
        app.assertSelectedShoppingList(named: secondName)
        XCTAssertTrue(search.exists && search.value as? String == search.placeholderValue)
        app.terminate(); launch(reset: false)
        app.assertSelectedShoppingList(named: secondName)
        capture("Second pickup restored after process relaunch")
        tap(picker)
        tap(app.buttons[firstName])
        app.assertSelectedShoppingList(named: firstName)
        app.terminate(); launch(reset: false)
        app.assertSelectedShoppingList(named: firstName)
    }

    func testPreviousTripAddsOnlyTheSelectedGroceryToTheNamedDestination() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        for name in ["milk", "eggs"] {
            entry.typeText(name + "\n")
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                           "quickGrocery.undo", name)).firstMatch.waitForExistence(timeout: 8))
        }
        tap(app.buttons["openPickupList"])
        let picker = app.buttons["ledgerShopPicker"]
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let title = element("ledgerShopName")
        tap(title)
        title.typeText("Friday market")
        tap(app.buttons["ledgerCreateShop"])
        app.assertSelectedShoppingList(named: "Friday market")
        tap(app.buttons["ledgerImport"])
        let destination = element("ledger.importDestination")
        XCTAssertTrue(destination.waitForExistence(timeout: 8))
        XCTAssertEqual(destination.label, "Adding to Friday market")
        tap(app.navigationBars["Add groceries"].buttons["Cancel"])
        tap(app.buttons["ledger.reuseList"])
        XCTAssertTrue(app.staticTexts["Reuse groceries for Friday market"].waitForExistence(timeout: 8))
        tap(app.buttons["Choose groceries from a previous trip"])
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "previousGroceries.trip-")).firstMatch)
        let add = app.buttons["previousGroceries.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertFalse(add.isEnabled)
        let milk = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
                                                   "previousGroceries.row-", "milk")).firstMatch
        tap(milk)
        XCTAssertTrue(add.isEnabled)
        tap(add)
        XCTAssertTrue(add.waitForNonExistence(timeout: 8))
        app.assertSelectedShoppingList(named: "Friday market")
        let added = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "ledgerCheck-", "milk")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 8) && added.isHittable, "The reviewed grocery should be visible when the previous trip closes.")
        let eggs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "ledgerCheck-", "eggs")).firstMatch
        XCTAssertEqual(element("ledger.outstandingCount").label, "1 to buy")
        XCTAssertFalse(eggs.exists)

        app.terminate()
        launch(reset: false)
        app.assertSelectedShoppingList(named: "Friday market")
        app.revealRestoredGrocery(added, afterDismissing: "Previous trips")
        XCTAssertEqual(element("ledger.outstandingCount").label, "1 to buy")
        XCTAssertFalse(eggs.exists)
    }

    func testInStoreListPickerOpensTheChosenListAndPreservesItsStopAndGroceries() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        func addGrocery(_ text: String) {
            tap(entry)
            entry.typeText(text + "\n")
            XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
            tap(app.buttons["quickGrocery.dismissKeyboard"])
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "quickGrocery.dismissKeyboard"))
            XCTAssertTrue(app.buttons["quickGrocery.undo"].exists, "Dismissing must keep the saved grocery")
        }
        addGrocery("Rice")
        tap(app.buttons["openPickupList"])
        let picker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let firstList = picker.label
        let secondList = "Weekend groceries"
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let name = element("ledgerShopName")
        tap(name)
        name.typeText(secondList)
        tap(app.buttons["ledgerCreateShop"])
        app.assertSelectedShoppingList(named: secondList)
        addGrocery("3 Pears")
        let inStore = app.buttons["ledgerInStore"]
        tap(inStore)

        tap(app.buttons["tripNextStore"])
        let stop = app.textFields["Store name"]
        tap(stop)
        stop.typeText("Corner market")
        tap(app.buttons["tripStoreKeyboardDone"])
        tap(app.buttons["Start this stop"])
        let pear = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "tripDetails-", "Pears")).firstMatch
        tap(pear)
        tap(app.buttons["tripPickPart"])
        let picked = app.textFields["tripPartialAmount"]
        assertPartialPickReady(picked)
        tap(app.keyboards.keys["1"])
        // Confirm the pick from the keyboard before switching lists. The
        // carton test exercises dismissal followed by a separate save.
        XCTAssertEqual(picked.value as? String, "1")
        let confirmID = "tripSavePartAboveKeyboard"
        let confirm = app.buttons[confirmID]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: confirmID, timeout: 5))
        XCTAssertEqual(confirm.label, "Pick 1 item")
        XCTAssertTrue(confirm.isEnabled && confirm.isHittable)
        confirm.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "tripPartKeyboardDone"))
        XCTAssertTrue(picked.waitForNonExistence(timeout: 8))
        XCTAssertTrue(pear.waitForExistence(timeout: 8))
        XCTAssertEqual(pear.label, "Details for Pears")
        let partial = pear.value as? String
        XCTAssertTrue(partial?.contains("1 item of 3 items picked · 2 items still needed") == true, pear.debugDescription)

        let choose = app.buttons["inStoreListPicker"]
        func chooseList(_ title: String) {
            tap(choose)
            XCTAssertTrue(app.staticTexts["Open another shopping list"].waitForExistence(timeout: 5))
            tap(app.buttons[title])
            app.assertSelectedShoppingList(named: title)
        }
        XCTAssertEqual(choose.label, "Shopping list · " + secondList)
        XCTAssertTrue(app.staticTexts["Corner market"].exists)
        chooseList(firstList)
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect Rice").exists)
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Pears").exists)
        tap(inStore)
        chooseList(secondList)
        app.terminate()
        launch(reset: false)
        app.assertSelectedShoppingList(named: secondList)
        tap(inStore)
        XCTAssertTrue(pear.waitForExistence(timeout: 8))
        XCTAssertEqual(pear.label, "Details for Pears")
        XCTAssertEqual(pear.value as? String, partial)
        XCTAssertTrue(app.staticTexts["Corner market"].exists)
    }

    func testKillRelaunchRestoresRecordsDetailAndIndependentShoppingList() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(element("openPickupList"))
        app.createEmptyShoppingList { tap($0) }
        let pickupName = "Restoration Saturday pickup"
        app.renameSelectedPickup(pickupName)
        app.assertSelectedShoppingList(named: pickupName)
        tap(app.tabBars.buttons["History"])
        tap(app.tabBars.buttons["Shop"])
        app.assertSelectedShoppingList(named: pickupName)
        tap(app.navigationBars["Shopping list"].buttons["Shop"])
        tap(element("newComparison"))
        fillComparisonField("Restoration family wraps", into: "itemName")
        fillComparisonField("12", into: "needed"); fillComparisonField("8", into: "aQuantity"); fillComparisonField("3", into: "aPrice")
        fillComparisonField("6", into: "bQuantity"); fillComparisonField("2", into: "bPrice")
        tap(element("compare")); tap(element("saveComparison"))
        tap(app.tabBars.buttons["History"]); tap(element("savedComparison"))
        XCTAssertTrue(app.buttons["editComparison"].waitForExistence(timeout: 8))
        capture("Records detail before process termination")
        app.terminate(); launch(reset: false)
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
        XCTAssertTrue(app.buttons["editComparison"].waitForExistence(timeout: 10), "The same saved comparison should reopen without selecting its row again")
        XCTAssertTrue(app.staticTexts["Restoration family wraps"].exists)
        capture("Records detail restored after process relaunch")
        // Open the independent shop route, then kill there too.
        tap(app.tabBars.buttons["Shop"])
        let back = app.navigationBars.buttons["Shop"]
        if back.exists { tap(back) }
        tap(element("openPickupList"))
        app.assertSelectedShoppingList(named: pickupName)
        app.terminate(); launch(reset: false)
        XCTAssertTrue(app.tabBars.buttons["Shop"].isSelected)
        app.assertSelectedShoppingList(named: pickupName)
        tap(app.tabBars.buttons["History"])
        XCTAssertTrue(app.buttons["editComparison"].waitForExistence(timeout: 8), "Both explicit stacks survive the second process death")
        XCTAssertTrue(app.staticTexts["Restoration family wraps"].exists)
        capture("Independent Shop and Records stacks restored")
    }
    func testKillRelaunchRestoresSelectedDinnersTabWithoutRestoringUnsavedComparison() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(element("newComparison")); fillComparisonField("Unsaved draft", into: "itemName")
        tap(app.tabBars.buttons["Dinners"])
        app.terminate(); launch(reset: false)
        XCTAssertTrue(app.tabBars.buttons["Dinners"].isSelected)
        tap(app.tabBars.buttons["Shop"])
        XCTAssertTrue(element("newComparison").waitForExistence(timeout: 8))
        XCTAssertFalse(element("itemName").exists, "Transient unsaved forms do not become restored records")
        capture("Selected Dinners tab restored")
    }
    func testColdCaptureShortcutOpensEntryForTheCurrentPickup() throws {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        app.createEmptyShoppingList { tap($0) }
        XCTAssertTrue(app.buttons["ledgerShopPicker"].waitForExistence(timeout: 8))
        tap(app.tabBars.buttons["Pantry"])
        XCTAssertTrue(app.tabBars.buttons["Pantry"].isSelected)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        let shortcut = try XCTUnwrap(URL(string: "roominthecart-debug://surface/capture"))
        app.open(shortcut)
        XCTAssertTrue(app.textViews["ledgerImportText"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["ledgerCommitImport"].exists)
    }

    func testBrowsingAnEmptyShoppingListAndCancellingCreationDoesNotCreateAPickup() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        let create = app.buttons["shop.createEmptyList"]
        let picker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        XCTAssertFalse(picker.exists)
        tap(create)
        XCTAssertEqual(element("ledgerShopName").value as? String, "Shopping list")
        tap(app.buttons["Cancel"])
        XCTAssertTrue(create.waitForExistence(timeout: 8))

        app.terminate()
        launch(reset: false)
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertFalse(picker.exists, "Browsing, cancelling and restoring must leave the workspace without a pickup.")
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Limes\n")
        XCTAssertTrue(picker.waitForExistence(timeout: 12))
        XCTAssertEqual(picker.label, "Shopping list")
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect Limes").waitForExistence(timeout: 8))
    }

    private func launch(reset: Bool) {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Shop"].waitForExistence(timeout: 15))
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tap(_ element: XCUIElement) { reveal(element); XCTAssertTrue(element.isHittable, element.debugDescription); element.tap() }
    private func fillComparisonField(_ text: String, into id: String) {
        let field: XCUIElement
        let bar = app.navigationBars["Compare pack prices"]
        if id == "itemName" {
            XCTAssertTrue(bar.waitForExistence(timeout: 8), "The comparison editor must open after the Shop tap")
            // The multiline name is a TextView on iOS 17 and a TextField on newer iOS.
            // It starts at the top. Swiping before the push settles scrolls it out of view.
            let inputTypes: [XCUIElement.ElementType] = [.textField, .textView]
            field = app.descendants(matching: .any).matching(identifier: id)
                .matching(NSPredicate(format: "elementType IN %@", inputTypes.map(\.rawValue))).firstMatch
            XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 8),
                          "The new comparison must start with the accessible item name showing")
        } else {
            field = app.textFields[id]
            reveal(field)
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let doneID = "comparison.done." + id
        let done = bar.buttons[doneID]
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable, "Expected Done in the comparison toolbar for " + id)
        app.typeText(text)
        XCTAssertEqual(field.value as? String, text)
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
    }
    private func assertPartialPickReady(_ field: XCUIElement) {
        // Pick part already focuses the input. A second tap can open the text
        // selection menu and would mask a regression in that first tap.
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "tripPartKeyboardDone", timeout: 5))
        XCTAssertTrue(field.isHittable)
    }

    private func saveSinglePartialPick(_ field: XCUIElement) {
        let doneID = "tripPartKeyboardDone"
        XCTAssertEqual(field.value as? String, "1")
        // Dismiss is present before the amount is valid. Confirm the new
        // pick action has settled beside it, with a separate touch target.
        let saveID = "tripSavePartAboveKeyboard"
        let save = app.buttons[saveID]
        let dismiss = app.buttons[doneID]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: saveID, timeout: 5))
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5))
        XCTAssertTrue(save.isEnabled && save.isHittable && dismiss.isHittable)
        XCTAssertFalse(save.frame.intersects(dismiss.frame))
        dismiss.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        XCTAssertEqual(field.value as? String, "1")
        tap(app.buttons["tripSavePart"])
    }

    private func reveal(_ element: XCUIElement) {
        for _ in 0..<12 {
            if element.exists && element.isHittable { return }
            let bounds = app.frame
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bounds.midX, dy: bounds.height * 0.68))
            let end = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bounds.midX, dy: bounds.height * 0.28))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.exists && element.isHittable, element.debugDescription)
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor
extension XCUIApplication {
    var pantryTab: XCUIElement {
        let labels = ["Pantry", "Despensa"]
        let tab = tabBars.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        if tab.waitForExistence(timeout: 5) { return tab }
        return buttons.matching(NSPredicate(format: "label IN %@ AND identifier == %@", labels, "cabinet")).firstMatch
    }

    /// A restored grocery can be above the retained footer or below a refreshed list header.
    func revealRestoredGrocery(_ grocery: XCUIElement, afterDismissing sheetTitle: String = "List history",
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(navigationBars[sheetTitle].waitForNonExistence(timeout: 8), file: file, line: line)
        let list = collectionViews.firstMatch
        for attempt in 0..<16 {
            if grocery.exists && grocery.isHittable { return }
            if attempt < 8 { list.swipeDown(velocity: .slow) }
            else { list.swipeUp(velocity: .slow) }
        }
        XCTAssertTrue(grocery.exists && grocery.isHittable, "The restored grocery must return to the active list.", file: file, line: line)
    }

    /// Shop groups infrequent actions under More shopping tools, including on an existing trip.
    func shopToolButton(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let tool = buttons[identifier]
        let collapsed = buttons.matching(NSPredicate(format: "identifier == %@ AND value IN %@",
            "shop.moreTools", ["Collapsed", "Contraído"])).firstMatch
        if collapsed.exists {
            let scroll = scrollViews["shopContentScroll"]
            for _ in 0..<12 {
                if collapsed.isHittable && scroll.frame.contains(collapsed.frame) { break }
                if collapsed.frame.midY < scroll.frame.minY { scroll.swipeDown() }
                else { scroll.swipeUp() }
            }
            XCTAssertTrue(collapsed.isHittable, "More shopping tools should open from Shop.", file: file, line: line)
            collapsed.tap()
        }
        return tool
    }

    func scrollForm(in area: CGRect, upward: Bool, besideFields: Bool = false) {
        let bounds = frame
        let high = area.minY + area.height * 0.2, low = area.minY + area.height * 0.8
        let origin = coordinate(withNormalizedOffset: .zero)
        let x = besideFields ? area.minX : area.midX
        let start = origin.withOffset(CGVector(dx: x - bounds.minX, dy: (upward ? low : high) - bounds.minY))
        let end = origin.withOffset(CGVector(dx: x - bounds.minX, dy: (upward ? high : low) - bounds.minY))
        if besideFields {
            // Drag beside the inputs to avoid selecting text. Stop before lifting
            // the finger so the next field cannot coast behind the navigation bar.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        } else {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    func chooseCalendarDay(_ date: Date, from displayedDate: Date, in picker: XCUIElement,
                                    formatter: DateFormatter, tap: (XCUIElement) -> Void) {
        let calendar = formatter.calendar!
        let visibleMonth = calendar.dateInterval(of: .month, for: displayedDate)!.start
        let targetMonth = calendar.dateInterval(of: .month, for: date)!.start
        let offset = calendar.dateComponents([.month], from: visibleMonth, to: targetMonth).month!
        let monthIndex = calendar.component(.month, from: date) - 1
        let monthName = calendar.monthSymbols[monthIndex]
        var englishCalendar = calendar
        englishCalendar.locale = Locale(identifier: "en_US")
        let englishMonth = englishCalendar.monthSymbols[monthIndex]
        let dayNumber = calendar.component(.day, from: date)
        let dayMatch = NSPredicate(
            format: "(label CONTAINS[cd] %@ OR label CONTAINS[cd] %@) AND label MATCHES %@",
            monthName, englishMonth, ".*\\b\(dayNumber)\\b.*"
        )
        let day = datePickers.collectionViews.buttons.matching(dayMatch).firstMatch
        let previous = offset < 0
        let monthButton = buttons.matching(NSPredicate(
            format: "label IN[c] %@ OR identifier CONTAINS[c] %@",
            previous ? ["Previous Month", "Mes anterior"] : ["Next Month", "Mes siguiente", "Siguiente mes"],
            previous ? "PreviousMonth" : "NextMonth"
        )).firstMatch
        tap(picker.buttons.firstMatch)
        for _ in 0..<abs(offset) {
            if day.exists && day.isHittable && day.isEnabled { break }
            XCTAssertTrue(monthButton.waitForExistence(timeout: 5) && monthButton.isHittable)
            monthButton.tap()
        }
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"), object: day)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed, formatter.string(from: date))
        day.tap()
        // Resolve the calendar and its day in one snapshot. A live day query
        // can spend minutes resolving ancestors that disappeared on dismissal.
        func calendarShowsDay() -> Bool? {
            guard let screen = try? self.snapshot(), !screen.children.isEmpty else { return nil }
            func containsDay(_ node: any XCUIElementSnapshot, inPicker: Bool, inGrid: Bool) -> Bool {
                if inGrid && node.elementType == .button && dayMatch.evaluate(with: node) { return true }
                let picker = inPicker || node.elementType == .datePicker
                let grid = inGrid || (inPicker && node.elementType == .collectionView)
                return node.children.contains { containsDay($0, inPicker: picker, inGrid: grid) }
            }
            return containsDay(screen, inPicker: false, inGrid: false)
        }
        guard let showingDay = calendarShowsDay() else {
            XCTFail("Could not inspect the calendar after selecting " + formatter.string(from: date))
            return
        }
        if showingDay {
            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.07)).tap()
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                calendarShowsDay() == false
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed, formatter.string(from: date))
        }
    }

    func waitForDoneAboveKeyboard(identifier: String, timeout: TimeInterval = 8) -> Bool {
        var lastButton: CGRect?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let screen = try? self.snapshot() else { return false }
            var elements = screen.children
            var keyboard = CGRect.null
            var button = CGRect.null
            while let element = elements.popLast() {
                if element.elementType == .keyboard {
                    keyboard = element.frame
                    continue // The keyboard's own Return key can also be identified as Done.
                }
                if element.elementType == .button && element.identifier == identifier { button = element.frame }
                elements.append(contentsOf: element.children)
            }
            guard !keyboard.isEmpty, screen.frame.intersects(keyboard), !button.isEmpty,
                  button.maxY <= keyboard.minY + 1 else {
                lastButton = nil
                return false
            }
            defer { lastButton = button }
            return lastButton == button
        }, object: nil)
        return XCTWaiter.wait(for: [settled], timeout: timeout) == .completed
    }

    /// Typing can move the app's Done button as the software keyboard settles.
    /// Match its identifier and stable position before tapping it exactly once.
    func finishKeyboardEntry(_ field: XCUIElement, expected: String, doneID: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(field.value as? String, expected, "The focused field must contain the edit.", file: file, line: line)
        guard waitForDoneAboveKeyboard(identifier: doneID) else {
            XCTFail("The app's Done button did not settle above the keyboard: " + doneID, file: file, line: line)
            return
        }
        buttons[doneID].tap()
        guard waitForKeyboardDismissal(doneIdentifier: doneID) else {
            XCTFail("The keyboard and its Done button did not dismiss: " + doneID, file: file, line: line)
            return
        }
        XCTAssertEqual(field.value as? String, expected, "Dismissing the keyboard must keep the edit.", file: file, line: line)
    }

    /// UIKit may retain a dismissed keyboard below the viewport. Measure one
    /// snapshot instead of waiting for that offscreen accessibility node to vanish.
    func waitForKeyboardDismissal(doneIdentifier: String, timeout: TimeInterval = 5,
                                  checking screenIsReady: @escaping (any XCUIElementSnapshot) -> Bool = { _ in true }) -> Bool {
        let dismissed = NSPredicate { _, _ in
            guard let root = try? self.snapshot(), !root.frame.isEmpty else { return false }
            var nodes = [root]
            while let node = nodes.popLast() {
                nodes.append(contentsOf: node.children)
                guard !node.frame.isEmpty, node.frame.intersects(root.frame) else { continue }
                if node.elementType == .keyboard { return false }
                if node.elementType == .button && node.identifier == doneIdentifier { return false }
            }
            return screenIsReady(root)
        }
        if dismissed.evaluate(with: nil) { return true }
        let ready = XCTNSPredicateExpectation(predicate: dismissed, object: nil)
        return XCTWaiter.wait(for: [ready], timeout: timeout) == .completed
    }

    func fullListGrocery(labeled label: String) -> XCUIElement {
        collectionViews.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "ledgerInspect-", label
        )).element
    }

    func fullListCheck(labeled label: String) -> XCUIElement {
        collectionViews.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "ledgerCheck-", label
        )).element
    }

    /// Use on the first list screen when the errand needs a saved, empty pickup.
    func createEmptyShoppingList(file: StaticString = #filePath, line: UInt = #line,
                                 using tap: (XCUIElement) -> Void) {
        tap(buttons["shop.createEmptyList"])
        tap(buttons["ledgerCreateShop"])
        XCTAssertTrue(buttons["ledgerShopPicker"].waitForExistence(timeout: 8),
                      "Creating the list should open the selected pickup.", file: file, line: line)
    }

    func assertSelectedShoppingList(named name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(navigationBars["Shopping list"].waitForExistence(timeout: 8), file: file, line: line)
        let selectedPickup = buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "ledgerShopPicker", name
        )).firstMatch
        XCTAssertTrue(selectedPickup.waitForExistence(timeout: 8), "Expected the selected pickup to be \(name)", file: file, line: line)
        let titleBar = navigationBars["Shopping list"]
        XCTAssertLessThanOrEqual(titleBar.frame.maxY, selectedPickup.frame.minY + 1,
                                 "The restored title must leave the list selector visible.", file: file, line: line)
    }

    func renameSelectedPickup(_ title: String, finishEditingFirst: Bool = false,
                              file: StaticString = #filePath, line: UInt = #line) {
        let picker = buttons["ledgerShopPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8), file: file, line: line)
        picker.tap()
        let rename = buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledgerRenameShop", "Rename list")).firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 8), file: file, line: line)
        rename.tap()

        let field = descendants(matching: .any).matching(identifier: "ledgerShopName").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), file: file, line: line)
        field.tap()
        // On a new device the typing lesson can still be animating when
        // Select All or Save closes the name sheet.
        XCTAssertTrue(keyboards.firstMatch.waitForExistence(timeout: 8), file: file, line: line)
        let tip = staticTexts["Speed up your typing by sliding your finger across the letters to compose a word."]
        if tip.exists {
            buttons["Continue"].tap()
            XCTAssertTrue(tip.waitForNonExistence(timeout: 5), file: file, line: line)
        }
        field.press(forDuration: 1.2)
        let selectAll = descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)", "Select All",
            XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(selectAll.waitForExistence(timeout: 5), file: file, line: line)
        selectAll.tap()
        field.typeText(title)
        XCTAssertEqual(field.value as? String, title, file: file, line: line)
        if finishEditingFirst {
            finishKeyboardEntry(field, expected: title, doneID: "ledger.shopName.done", file: file, line: line)
        } else {
            // The shopper can also save in one tap with the keyboard open.
            XCTAssertTrue(waitForDoneAboveKeyboard(identifier: "ledger.shopName.done"),
                          "Direct Save requires the open keyboard and visible name controls", file: file, line: line)
        }
        let save = buttons["ledgerSaveShopName"]
        XCTAssertTrue(save.isHittable && save.isEnabled, file: file, line: line)
        save.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), file: file, line: line)
        XCTAssertTrue(waitForKeyboardDismissal(doneIdentifier: "ledger.shopName.done"), file: file, line: line)
    }
}
