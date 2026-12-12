import XCTest

/// Unseeded production routes and isolated local persistence. Run in the parent's
/// exclusive simulator acceptance lane; no account, retailer, or provider calls.
@MainActor final class LedgerConfirmedStockPackUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "confirmed-stock-pack-failure"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        }
        app.terminate()
    }

    func testTwelveNeededEightConfirmedEightPerPackReviewsOneWholePack() {
        createListAndConfirmStock(amount: "8")
        tap(element("ledgerPackChoice"))
        enterReviewedPacks()
        tap(element("ledgerReviewPacks"))
        assertText("Confirmed food allocated to this need: 8 items")
        let count = element("ledgerPackCount-a"); reveal(count)
        XCTAssertTrue(count.label.contains("1"), count.label)
        capture("twelve-needed-eight-confirmed-one-eight-pack")
        tap(element("ledgerChoosePack-a")); tap(element("ledgerPackDone"))
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        assertText("Confirmed at home for this need: 8")
        assertText("Purchased usable amount: 8")
        tap(app.buttons["checkoutReview.save"])
        app.terminate(); launch(reset: false); shopRoot()
        openSavedList()
        let preview = app.scrollViews["shopContentScroll"].buttons["Inspect wraps"]
        let previewCovered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false OR hittable == false"), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [previewCovered], timeout: 8), .completed,
                       "The Shop preview must stop receiving taps when the full list is open.")
        tap(app.fullListGrocery(labeled: "Inspect wraps"))
        assertText("Confirmed at home for this need: 8")
        capture("confirmed-stock-pack-choice-durable-after-restart")
    }

    func testOnePackCanReachCheckoutWithoutASecondOffer() {
        createListAndConfirmStock(amount: "8")
        tap(element("ledgerPackChoice"))
        fill("Eight wraps", into: "First pack label")
        fill("3", into: "First pack price, USD")
        fill("Shelf", into: "Where you checked these packs and prices")
        tap(element("ledgerReviewPacks"))
        let price = element("ledgerPackEnteredPrice-a")
        reveal(price)
        XCTAssertTrue(price.label.contains("$3.00"), price.label)
        reveal(element("ledgerPackIssue-a-usableQuantityUnknown"))
        XCTAssertFalse(element("ledgerPackIssue-a-priceUnknown").exists)
        XCTAssertFalse(element("ledgerChoosePack-a").exists)
        tap(app.buttons["Keep editing"])
        fill("8", into: "First pack usable amount")
        tap(element("ledgerReviewPacks"))
        XCTAssertFalse(element("ledgerPackCount-b").exists)
        assertText("Left after this need")
        tap(element("ledgerChoosePack-a"))
        tap(element("ledgerPackDone"))
        shopRoot()
        tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"])
        assertText("Purchased usable amount: 8")
    }

    func testFullyCoveredSavesUseAtHomePlanWithoutPurchasedItemOrRetailerOrder() {
        createListAndConfirmStock(amount: "12")
        tap(element("ledgerPackChoice")); tap(element("ledgerReviewAtHome"))
        assertText("Use confirmed food at home · no purchase needed")
        XCTAssertFalse(element("ledgerChoosePack-a").exists)
        tap(element("ledgerUseAtHome")); tap(element("ledgerPackDone"))
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        tap(element("ledgerSaveAtHomePlan"))
        assertText("No retailer order was created.")
        assertText("Meal needs kept in this plan")
        XCTAssertFalse(app.buttons["Prepare retailer handoff"].exists)
        XCTAssertFalse(app.buttons["I placed this order"].exists)
        capture("fully-covered-explicit-use-at-home-plan")
        app.terminate(); launch(reset: false); shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        XCTAssertFalse(app.buttons["Prepare retailer handoff"].exists)
        tap(app.buttons["Use-at-home plan"])
        assertText("No retailer order was created.")
        capture("use-at-home-plan-durable-without-retailer-placement")

        tap(app.buttons["Confirm pantry or freezer food"])
        let batch = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "stockBatch-")).firstMatch
        tap(batch)
        let amount = app.textFields["stockReview.amount"]
        tap(amount)
        amount.typeText("12")
        dismissKeyboard()
        enable("stockReview.identityChecked")
        tap(app.buttons["stockReview.preview"])
        enable("stockReview.effectsChecked")
        tap(app.buttons["stockReview.apply"])
        let stock = app.navigationBars["Confirm pantry or freezer food"]
        XCTAssertTrue(stock.waitForExistence(timeout: 8))
        stock.buttons.element(boundBy: 0).tap()
        assertText("Current quantities still cover the meal needs.")
        assertText("Confirmed at home for this need: 12")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Confirmed food no longer covers every need")).firstMatch.exists)
        capture("same-twelve-recount-requires-review-and-still-covers-meals")

        app.terminate(); launch(reset: false, spanish: true); shopRoot(spanish: true)
        tap(app.shopToolButton("Recogida, ajustes y entregas"))
        tap(app.buttons["Plan para usar comida en casa"])
        assertText("Las cantidades actuales aún cubren lo que necesitan estas comidas.")
        capture("es-recuento-de-doce-cubre-las-comidas")
    }

    func testHidingProtectedLunchKeepsTotalAndTwoWholePacksWithoutStock() {
        createWrapList()
        tap(app.fullListGrocery(labeled: "Inspect wraps"))
        XCTAssertFalse(element("ledgerShowProtectedNeeds").exists)
        tap(app.buttons["Protect an amount for lunch or another need"])
        fill("School lunch", into: "Who or what this is for")
        fill("2", into: "Amount, unknown if blank")
        tap(element("ledgerProtectedReservation"))
        tap(app.buttons["Within 12 items"])
        tap(app.buttons["Save protected need"])
        assertText("Protected: School lunch")

        let visibility = app.switches["ledgerShowProtectedNeeds"]
        reveal(visibility, aboveTabs: true)
        XCTAssertEqual(visibility.value as? String, "1")
        // SwiftUI exposes a row-wide switch containing the actual trailing
        // control; tapping the row center can hit its noninteractive label.
        visibility.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(visibility.value as? String, "0")
        XCTAssertFalse(app.staticTexts["Protected: School lunch"].exists)
        assertText("Hidden protected needs still count toward the total and whole packs.")
        let total = element("ledgerIngredientTotal")
        reveal(total)
        XCTAssertEqual(total.label, "12 items")

        tap(element("ledgerPackChoice"))
        // The reservation must remain protected, not merely absorbed by the
        // unchanged imported total after its row disappears from the detail.
        XCTAssertTrue(app.staticTexts["Protected inside that amount, 2 items"].waitForExistence(timeout: 5))
        enterReviewedPacks()
        tap(element("ledgerReviewPacks"))
        let packs = element("ledgerPackCount-a")
        reveal(packs)
        XCTAssertEqual(packs.label, "Whole packs to buy, 2")
        capture("hidden-lunch-still-needs-two-eight-packs")
        tap(app.buttons["Cancel"])
        // Dismissing the sheet can leave the trailing switch beneath the History tab.
        reveal(visibility, aboveTabs: true)
        XCTAssertEqual(visibility.value as? String, "0")
        visibility.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(visibility.value as? String, "1")
        assertText("Protected: School lunch")

        app.terminate(); launch(reset: false); shopRoot()
        openSavedList(); tap(app.fullListGrocery(labeled: "Inspect wraps"))
        assertText("Protected: School lunch")
        reveal(total)
        XCTAssertEqual(total.label, "12 items")
    }

    private func openSavedList() {
        tap(element("openPickupList"))
        XCTAssertTrue(app.navigationBars["Shopping list"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["ledgerShopPicker"].wait(for: \.isHittable, toEqual: true, timeout: 8))
    }

    private func createWrapList() {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        tap(element("openPickupList"))
        XCTAssertTrue(app.buttons["shop.createEmptyList"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["ledgerShopPicker"].exists)
        tap(element("ledgerImport"))
        let original = editableElement("ledgerImportText")
        tap(original); app.typeText("12 wraps")
        dismissKeyboard()
        XCTAssertEqual(original.value as? String, "12 wraps")
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        app.assertSelectedShoppingList(named: "Shopping list")
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect wraps").wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "The reviewed wraps must be actionable when the import sheet closes.")
    }

    private func createListAndConfirmStock(amount: String) {
        createWrapList()
        shopRoot(); tap(app.shopToolButton("Review checkout")); tap(app.buttons["checkoutReview.prepare"])
        tap(app.buttons["checkoutReview.save"])
        shopRoot(); openSavedList(); tap(app.fullListGrocery(labeled: "Inspect wraps"))
        tap(app.buttons["Confirm pantry or freezer food"])
        fill("Checked freezer wraps", into: "Actual food or freezer batch")
        let usableAmount = editableElement("Confirmed usable amount")
        tap(usableAmount); app.typeText(amount)
        dismissKeyboard()
        XCTAssertEqual(usableAmount.value as? String, amount)
        enable("I reviewed identity, exclusions and usable quantity")
        tap(app.buttons["Confirm this separate stock lot"])
        let batch = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "stockBatch-")).firstMatch
        reveal(batch); XCTAssertTrue(batch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("ledgerPackChoice").waitForExistence(timeout: 8))
    }
    private func launch(reset: Bool, spanish: Bool = false) {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_US" : "en_US"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons[spanish ? "Compras" : "Shop"].waitForExistence(timeout: 15))
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func editableElement(_ id: String) -> XCUIElement {
        // Persistent labels can share an input's accessible name. Select only
        // an editable control, including lazily materialized multiline fields.
        let types: [XCUIElement.ElementType] = [.textField, .textView, .secureTextField, .searchField]
        return app.descendants(matching: .any).matching(identifier: id)
            .matching(NSPredicate(format: "elementType IN %@", types.map { $0.rawValue })).firstMatch
    }
    private func tap(_ target: XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable, target.debugDescription); target.tap() }
    private func fill(_ text: String, into id: String) {
        tap(editableElement(id)); app.typeText(text)
        let done = app.buttons["Done"]
        if done.exists && done.isHittable { done.tap() }
    }
    private func enterReviewedPacks() {
        enable("ledgerCompareAnotherPack")
        let fields = [
            ("First pack label", "Eight wraps"), ("First pack usable amount", "8"), ("First pack price, USD", "3.00"),
            ("Second pack label", "Six wraps"), ("Second pack usable amount", "6"), ("Second pack price, USD", "2.50"),
            ("Where you checked these packs and prices", "Reviewed shelf")
        ]
        // These are consecutive fields on one form. Finish editing once after entering the evidence source.
        for (label, value) in fields {
            // Pack entry uses native single-line fields. Avoid resolving every
            // descendant type when the visible field already has a known type.
            let field = app.textFields[label]
            reveal(field, keyboardDone: app.buttons["Done"])
            field.tap()
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, label)
        }
        dismissKeyboard()
    }
    private func dismissKeyboard() {
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(done.isHittable, "The editor must offer a reachable keyboard dismissal control")
        done.tap()
    }
    private func enable(_ id: String) {
        let control = app.switches[id]
        // A row's leading label can be hittable while the trailing toggle is under History.
        reveal(control, aboveTabs: true)
        if control.value as? String == "0" { control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertEqual(control.value as? String, "1")
    }
    private func reveal(_ target: XCUIElement, keyboardDone: XCUIElement? = nil, aboveTabs: Bool = false) {
        for attempt in 0..<20 {
            let bounds = app.frame
            let obstruction = aboveTabs ? app.tabBars.firstMatch : keyboardDone
            let bottom = obstruction.flatMap { $0.exists ? $0.frame.minY : nil } ?? bounds.maxY
            let height = bottom - bounds.minY
            let frame = target.exists ? target.frame : .zero
            if !frame.isEmpty && target.isHittable && (aboveTabs ? frame.maxY : frame.midY) < bottom { return }
            let upward = frame.isEmpty ? attempt < 13 : frame.midY > bounds.minY + height * 0.5
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: bounds.width * 0.5, dy: height * (upward ? 0.78 : 0.28)))
            let end = origin.withOffset(CGVector(dx: bounds.width * 0.5, dy: height * (upward ? 0.28 : 0.78)))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTFail("Could not reveal " + target.debugDescription)
    }
    private func shopRoot(spanish: Bool = false) {
        tap(app.tabBars.buttons[spanish ? "Compras" : "Shop"])
        for _ in 0..<8 {
            if element("newComparison").exists && element("newComparison").isHittable { return }
            let back = app.navigationBars.buttons.element(boundBy: 0)
            if back.exists { back.tap() }
        }
        reveal(element("newComparison"))
    }
    private func assertText(_ text: String) {
        let target = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        reveal(target); XCTAssertTrue(target.exists, text)
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
