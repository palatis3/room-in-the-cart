import XCTest

/// Real visible local journey; all data uses the isolated DEBUG UI-test workspace.
@MainActor final class PickupOfferUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("Offer-review-failure") }
        app.terminate()
    }

    private func freezeReviewedPickup(groceries: String = "2 wraps") {
        launch(reset: true)
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledgerImport"]); fill(groceries, into: "ledgerImportText", fieldType: .textView)
        tap(app.buttons["ledgerReviewImport"]); tap(app.buttons["ledgerCommitImport"])
        shopRoot()
        tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"])
        let apply = app.buttons["checkoutReview.save"]
        reveal(apply)
        // XCTest can report a partly clipped row as hittable and tap its edge.
        // Scroll the action's center above the bottom tab bar before applying.
        if apply.frame.midY > scrollableArea().maxY { scrollContent(upward: true) }
        let center = CGPoint(x: apply.frame.midX, y: apply.frame.midY)
        XCTAssertTrue(apply.isHittable && scrollableArea().contains(center), apply.debugDescription)
        apply.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let checkout = app.buttons["Review whole checkout"]
        XCTAssertTrue(checkout.waitForExistence(timeout: 8), "Applying the reviewed copy should open the pickup")
        tap(checkout)
        let checkoutFacts = [("Store", "Family market"), ("Branch", "Main branch"),
                             ("Pickup or delivery slot", "Tuesday 5 PM"), ("Source of these prices", "Retailer preview")]
        for (name, value) in checkoutFacts {
            let field = app.textFields[name]
            tap(field)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            if let current = field.value as? String, !current.isEmpty, current != field.placeholderValue {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
            }
            field.typeText(value)
        }
        tap(app.buttons["pickup.checkout.keyboardDone"])
        // End editing before checking the committed fields. XCTest previously
        // read an incomplete value while the failure screenshot showed the full
        // input. Each field is still entered once and checked exactly; no retyping.
        for (name, value) in checkoutFacts {
            let field = app.textFields[name]
            reveal(field)
            // Read the retained value from a captured field instead of asking
            // XCTest to resolve a second query filtered by a changing value.
            let entered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let snapshot = try? field.snapshot() else { return false }
                return snapshot.value as? String == value
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [entered], timeout: 5), .completed,
                           "The single typed value should finish appearing in \(name)")
            XCTAssertEqual(field.value as? String, value, name)
        }
        enableSwitch("Retailer total already includes all charges")
        fill("3.00", into: "Inclusive total")
        XCTAssertEqual(app.textFields["Inclusive total"].value as? String, "3.00")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let save = app.buttons["Save and evaluate checkout"]
        reveal(save, requireVisibleCenter: true, reserveKeyboardSpace: false)
        XCTAssertTrue(save.isEnabled)
        save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // Saving the local quote is asynchronous. Keep this screen open until
        // the same saved-result section a shopper reviews is visible.
        assertText("Saved checkout result")
        back(to: "Prepare retailer handoff")
        tap(app.buttons["Prepare retailer handoff"])
        tap(app.buttons["Freeze reviewed basket"])
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "pickup.handoff.unconfirmed").firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Freeze reviewed basket"].exists)
    }

    func testArrivalSeparatesOriginalLinesAndSplitDeliveries() throws {
        freezeReviewedPickup(groceries: "2 wraps\n4 apples")
        let place = app.buttons["I placed this order"]
        reveal(place)
        for _ in 0..<12 {
            let area = scrollableArea(), frame = place.frame
            if place.isHittable && frame.minY >= area.minY && frame.maxY <= area.maxY { break }
            scrollContent(upward: frame.midY > area.midY)
        }
        let area = scrollableArea()
        XCTAssertTrue(place.isHittable && place.frame.minY >= area.minY && place.frame.maxY <= area.maxY)
        place.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let handoff = app.navigationBars["Retailer handoff"]
        if handoff.exists { handoff.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(app.navigationBars["Pickup"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Placement reported · original order locked"].waitForExistence(timeout: 10))
        tap(app.buttons["Record what came home"])

        let name = "Actual item name", received = "Physical amount received"
        let usable = "Confirmed usable amount (optional)", match = "I checked the identity, units and meal constraints"
        let segment = "Split delivery reference", event = "Receipt or delivery reference"
        let save = app.buttons["Save observed arrival"]
        let doneID = "arrival.keyboardDone"
        func enterArrivalValue(_ value: String, into label: String, replacing: Bool = false,
                               initiallyUpward: Bool = true, keepEditing: Bool = false) {
            let field = app.textFields[label]
            reveal(field, requireVisibleCenter: true, initiallyUpward: initiallyUpward,
                   reserveKeyboardSpace: app.buttons[doneID].exists)
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if replacing {
                let previous = field.value as? String ?? ""
                if !previous.isEmpty && previous != field.placeholderValue {
                    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
                }
            }
            field.typeText(value)
            // Keep adjacent edits in one session. Verify each field immediately
            // and the last one again after the keyboard has settled and closed.
            if keepEditing {
                XCTAssertEqual(field.value as? String, value)
            } else {
                app.finishKeyboardEntry(field, expected: value, doneID: doneID)
            }
        }
        func arrivalPicker(_ label: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        }
        func returnToLinePicker() {
            reveal(arrivalPicker("Original order line"), requireVisibleCenter: true, initiallyUpward: false)
        }
        func chooseArrival(_ label: String, value: String) {
            let picker = arrivalPicker(label)
            reveal(picker, requireVisibleCenter: true, initiallyUpward: label == "Unit")
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            let option = app.buttons[value]
            XCTAssertTrue(option.waitForExistence(timeout: 5), "Open the \(label) picker to select \(value)")
            option.tap()
        }
        func requireEmpty(_ fieldName: String) {
            let field = app.textFields[fieldName]
            reveal(field)
            XCTAssertTrue(field.value == nil || (field.value as? String) == "" || (field.value as? String) == field.placeholderValue, fieldName)
        }
        func checkSavedRows(_ count: Int) {
            let correction = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Correct usable amount"))
            reveal(correction.element(boundBy: count - 1))
            XCTAssertEqual(correction.count, count)
            XCTAssertFalse(app.staticTexts["pickup-save-error"].exists)
        }
        func saveTwiceAndCheckRows(_ count: Int) {
            tap(save)
            checkSavedRows(count)
            // The saved rows are below Save. Scroll back toward the form if
            // the lazy list dropped the button while revealing those rows.
            reveal(save, requireVisibleCenter: true, initiallyUpward: false, reserveKeyboardSpace: false)
            save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            checkSavedRows(count)
        }

        let initialPicker = arrivalPicker("Original order line")
        reveal(initialPicker)
        XCTAssertTrue(initialPicker.label.contains("Choose a line") || initialPicker.value as? String == "Choose a line")
        chooseArrival("Original order line", value: "wraps · 2 units")
        chooseArrival("What happened", value: "Wrong item")
        enterArrivalValue("replacement wraps", into: name, replacing: true, keepEditing: true)
        enterArrivalValue("1", into: received, keepEditing: true)
        enterArrivalValue("1", into: usable)
        tap(app.buttons["arrival.references"])
        let deliveryID = "receipt-719"
        enterArrivalValue(deliveryID, into: event, keepEditing: true)
        enterArrivalValue("first bag", into: segment)
        enableSwitch(match)

        chooseArrival("Original order line", value: "apples · 4 units")
        requireEmpty(received)
        requireEmpty(usable)
        XCTAssertEqual(app.textFields[name].value as? String, "apples")
        XCTAssertEqual(app.switches[match].value as? String, "0")
        // Selecting the line brings the top of the form back into view.
        // Scroll to each retained delivery reference before reading its value.
        for (label, expected) in [(event, deliveryID), (segment, "first bag")] {
            let field = app.textFields[label]
            reveal(field, requireVisibleCenter: true, reserveKeyboardSpace: false)
            XCTAssertEqual(field.value as? String, expected, label)
        }
        enterArrivalValue("4", into: received, initiallyUpward: false, keepEditing: true)
        enterArrivalValue("3", into: usable)
        XCTAssertEqual(app.textFields[received].value as? String, "4")
        XCTAssertEqual(app.textFields[usable].value as? String, "3")
        let quantities = XCTAttachment(screenshot: app.screenshot())
        quantities.name = "Physical and confirmed usable amounts before saving"
        quantities.lifetime = .keepAlways
        add(quantities)
        enableSwitch(match)
        saveTwiceAndCheckRows(1)

        // Reopening preselects the only still-unobserved line. A live edit stays on the user's selection.
        returnToLinePicker()
        let current = arrivalPicker("Original order line")
        XCTAssertTrue(current.label.contains("apples") || (current.value as? String)?.contains("apples") == true)
        app.navigationBars["What came home"].buttons.element(boundBy: 0).tap()
        tap(app.buttons["Record what came home"])
        let remaining = arrivalPicker("Original order line")
        reveal(remaining)
        XCTAssertTrue(remaining.label.contains("wraps") || (remaining.value as? String)?.contains("wraps") == true)
        XCTAssertEqual(app.textFields[name].value as? String, "replacement wraps")
        XCTAssertEqual(app.textFields[received].value as? String, "1")
        XCTAssertEqual(app.textFields[usable].value as? String, "1")
        chooseArrival("What happened", value: "None arrived")
        app.alerts.buttons["Cancel"].tap()
        XCTAssertEqual(app.textFields[received].value as? String, "1")
        chooseArrival("What happened", value: "None arrived")
        app.alerts.buttons["Use zero received"].tap()
        XCTAssertFalse(app.textFields[usable].exists)
        chooseArrival("What happened", value: "Received")
        XCTAssertEqual(app.textFields[name].value as? String, "replacement wraps")
        XCTAssertEqual(app.textFields[received].value as? String, "1")
        chooseArrival("What happened", value: "None arrived")
        app.alerts.buttons["Use zero received"].tap()
        saveTwiceAndCheckRows(2)

        chooseArrival("What happened", value: "Wrong item")
        XCTAssertEqual(app.switches[match].value as? String, "0")
        enterArrivalValue("other food", into: name, replacing: true, initiallyUpward: false, keepEditing: true)
        enableSwitch(match)
        enterArrivalValue("different food", into: name, replacing: true, initiallyUpward: false, keepEditing: true)
        reveal(app.switches[match], requireVisibleCenter: true)
        XCTAssertEqual(app.switches[match].value as? String, "0")
        enableSwitch(match)
        chooseArrival("Unit", value: "gram")
        XCTAssertEqual(app.switches[match].value as? String, "0")
        let another = app.buttons["Start another delivery for this item"]
        reveal(another, requireVisibleCenter: true, reserveKeyboardSpace: app.buttons[doneID].exists)
        another.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        returnToLinePicker()
        let disposition = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "What happened")).firstMatch
        XCTAssertTrue(disposition.label == "What happened, Received" || disposition.value as? String == "Received")
        XCTAssertEqual(app.textFields[name].value as? String, "wraps")
        requireEmpty(received)
        requireEmpty(usable)
        XCTAssertEqual(app.switches[match].value as? String, "0")
        tap(app.buttons["arrival.references"])
        requireEmpty(segment)
        XCTAssertEqual(app.textFields[event].value as? String, deliveryID)
        enterArrivalValue("second bag", into: segment, keepEditing: true)
        enterArrivalValue("1", into: received, initiallyUpward: false, keepEditing: true)
        enterArrivalValue("1", into: usable)
        enableSwitch(match)
        tap(save)
        checkSavedRows(3)
        enterArrivalValue("different bag", into: segment, replacing: true, initiallyUpward: false)
        returnToLinePicker()
        requireEmpty(received)
        requireEmpty(usable)
        XCTAssertEqual(app.switches[match].value as? String, "0")

        restart()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Record what came home"])
        checkSavedRows(3)
    }

    func testStillCheckingOutAndReportedOrderKeepTheReviewedSnapshotAfterRestart() {
        freezeReviewedPickup()
        let pending = app.buttons["Still checking out"]
        reveal(app.buttons["I placed this order"])
        XCTAssertTrue(pending.waitForExistence(timeout: 5), "Offer an explicit return with placement unconfirmed")
        tap(pending)
        XCTAssertTrue(app.staticTexts["Frozen · placement unconfirmed"].waitForExistence(timeout: 8))
        tap(app.buttons["Prepare retailer handoff"])
        tap(app.buttons["I placed this order"])
        app.terminate()
        launch(reset: false)
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["View placed order"])
        let receipt = app.staticTexts["pickup.placedSnapshot"]
        reveal(receipt)
        XCTAssertTrue(receipt.label.contains("wraps"))
        XCTAssertTrue(receipt.label.contains("2 units"))
        let reporter = app.descendants(matching: .any).matching(identifier: "pickup.placementReporter").firstMatch
        XCTAssertTrue(reporter.label.contains("Local shopper on this iPhone") || reporter.value as? String == "Local shopper on this iPhone")
        XCTAssertFalse(app.buttons["I placed this order"].exists)
        XCTAssertFalse(app.buttons["Reopen draft and recheck prices"].exists)
        capture("S06-reopened-reported-order")

        // The next-shop action is below the fold in the pickup list. First return
        // from this receipt to its parent, then scroll within that destination.
        let handoff = app.navigationBars["Retailer handoff"]
        XCTAssertTrue(handoff.waitForExistence(timeout: 8))
        let parentLabel = handoff.buttons["Pickup"]
        let back = parentLabel.exists ? parentLabel : handoff.buttons["BackButton"]
        XCTAssertTrue(back.isHittable, back.debugDescription)
        back.tap()
        XCTAssertTrue(app.navigationBars["Pickup"].waitForExistence(timeout: 8))
        let nextShop = app.buttons["Start the next shop"]
        reveal(nextShop, requireVisibleCenter: true, reserveKeyboardSpace: false)
        nextShop.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tap(app.buttons["Create fresh next-shop draft"])
        let currentDraft = element("pickupOpenCreatedNextList")
        XCTAssertTrue(currentDraft.waitForExistence(timeout: 8))

        tap(app.tabBars.buttons["History"])
        let orders = app.buttons["records.placedOrders"]
        XCTAssertTrue(orders.waitForExistence(timeout: 8), "Records should open an older placed order independently of the active pickup")
        tap(orders)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "records.placedOrder."))
        XCTAssertEqual(rows.count, 1, "The unplaced next-shop draft must stay out of placed order history")
        XCTAssertTrue(rows.firstMatch.label.contains("Family market"))
        XCTAssertTrue(rows.firstMatch.label.contains("Reported"))
        XCTAssertFalse(rows.firstMatch.label.contains("Includes later changes"))
        tap(rows.firstMatch)
        assertElementContains("pickup.reportSource", "The shopper reported placing this order")
        XCTAssertFalse(app.buttons["pickup.amendment.open"].exists)
        reveal(receipt)
        XCTAssertTrue(receipt.label.contains("2 units") && receipt.label.contains("wraps"))
        let total = element("pickup.placementReviewedTotal")
        reveal(total)
        XCTAssertTrue(total.label.contains("$3.00") || total.value as? String == "$3.00")
        XCTAssertFalse(app.buttons["I placed this order"].exists)
        capture("S20-prior-order-frozen-quote")
        tap(app.tabBars.buttons["Shop"])
        XCTAssertTrue(currentDraft.waitForExistence(timeout: 8), "Reading a prior order must preserve the active next-shop draft")
    }

    func testRetailerConfirmedAmendmentChangesTheOrderAndKeepsItsPlacedSnapshotAfterRestart() {
        freezeReviewedPickup()
        tap(app.buttons["I placed this order"])
        let start = app.buttons["pickup.amendment.open"]
        XCTAssertTrue(start.waitForExistence(timeout: 8), "A placed receipt needs an entry for independent retailer confirmation")
        tap(start)
        tap(app.buttons["Edit wraps"])
        let amount = app.textFields["pickup.amendment.amount"]
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "2")
        amount.tap()
        app.typeText(XCUIKeyboardKey.delete.rawValue + "5")
        tap(app.buttons["Done"])
        tap(app.buttons["pickup.amendment.keepLine"])
        fill("Market confirmation ABC-51", into: "pickup.amendment.reference")
        tap(app.buttons["pickup.amendment.preview"])
        let confirm = app.buttons["pickup.amendment.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        assertText("5 units")
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["View placed order"])
        let original = app.staticTexts["pickup.placedSnapshot"]
        reveal(original)
        XCTAssertTrue(original.label.contains("2 units"), original.label)
        assertText("Market confirmation ABC-51")
        assertText("5 units")
        capture("S06-confirmed-amendment-and-original-receipt")
        tap(app.tabBars.buttons["History"])
        tap(app.buttons["records.placedOrders"])
        let order = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "records.placedOrder.")).firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 8))
        XCTAssertTrue(order.label.contains("Includes later changes"), order.label)
        tap(order)
        reveal(original)
        XCTAssertTrue(original.label.contains("2 units"))
        assertText("5 units")
        assertText("Market confirmation ABC-51")
        XCTAssertFalse(app.buttons["pickup.amendment.open"].exists)
    }

    func testCancellationOfLastOrderLineAllowsUndoAndLeavesNoEmptyOfferRoute() {
        freezeReviewedPickup()
        tap(app.buttons["I placed this order"])
        tap(app.buttons["pickup.amendment.open"])
        let edit = app.buttons["Edit wraps"]
        let remove = app.buttons["Remove from the amended order"]
        tap(edit)
        tap(remove)
        let undo = app.buttons["pickup.amendment.undoRemoval"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertEqual(undo.label, "Undo removal of wraps")
        capture("Shop - Undo removing the last ordered item")
        tap(undo)
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertFalse(undo.exists)
        tap(edit)
        tap(remove)
        fill("Market cancellation DEF-52", into: "pickup.amendment.reference")
        tap(app.buttons["pickup.amendment.preview"])
        let confirm = app.buttons["pickup.amendment.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        back(to: "Record what came home")
        assertText("All ordered items were cancelled.")
        XCTAssertFalse(app.buttons["Review a store offer"].exists)
        XCTAssertFalse(app.buttons["pickup.offer.new"].exists)
        XCTAssertTrue(app.buttons["Close the pickup"].exists)
        capture("Shop - Order cancelled without a new offer")
    }

    func testSavedOfferReopensAndUpdatesResponseAfterRestart() throws {
        freezeReviewedPickup()
        tap(app.buttons["I placed this order"])
        back(to: "Review a store offer")
        tap(app.buttons["Review a store offer"])
        tap(app.buttons["pickup.offer.new"])
        choose("Original line", value: "wraps")
        enterOfferField("Large wrap pack", into: "pickup.offer.replacement")
        enterOfferField("2", into: "pickup.offer.required")
        enterOfferField("0", into: "pickup.offer.remaining")
        enterOfferField("4.00", into: "pickup.offer.price")
        enterOfferField("3.00", into: "pickup.offer.ceiling")
        enterOfferField("1", into: "pickup.offer.usable")
        tapOfferControl(app.buttons["pickup.offer.retained.kind"]); tap(app.buttons["Exact price"])
        enterOfferField("0.00", into: "pickup.offer.retained.lower")
        enterOfferField("3.00", into: "pickup.offer.lineAllowance")
        let dish = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pickup.offer.dish.")).firstMatch
        tapOfferControl(dish); tap(app.buttons["Approved for this dish"])
        tapOfferControl(app.buttons["pickup.offer.otherCost.kind"]); tap(app.buttons["Exact price"])
        enterOfferField("3.00", into: "pickup.offer.otherCost.lower")
        enterOfferField("6.00", into: "pickup.offer.wholeCap")
        enterOfferField("Reviewed retained checkout charges excluding replacement", into: "pickup.offer.checkoutSource", replacing: true)
        enterOfferField("Please leave unresolved", into: "pickup.offer.preference")
        app.textFields["pickup.offer.preference"].typeText(XCUIKeyboardKey.return.rawValue)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        tap(app.buttons["pickup.offer.review"])
        assertElementContains("pickup.offer.forecast.combined", "$7.00")
        let warning = element("pickup.offer.forecast.checkout")
        reveal(warning)
        XCTAssertEqual(warning.label, "The combined forecast exceeds the reviewed whole-checkout allowance.")
        assertElementContains("pickup.offer.forecast.overage", "$1.00")
        capture("Shop - Full offer warning beside the overage")
        assertElementContains("pickup.offer.forecast.noteCeiling", "$3.00")
        capture("Offer-reviewed-joint-cost-overage")
        let shortfall = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pickup.offer.forecast.shortfall.")).firstMatch
        reveal(shortfall); XCTAssertTrue(shortfall.label.contains(": 1 "), shortfall.label)
        capture("Offer-reviewed-uncovered-quantity")
        approveOffer()
        tap(app.buttons["pickup.offer.save"])
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pickup.offer.edit.")).firstMatch
        reveal(edit)
        let editID = edit.identifier
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pickup.offer.edit.")).count, 1)
        capture("Offer-saved-with-price-warning")
        restart()
        // Current app snapshots expose the saved deadline on the normal Shop route.
        // The untouched editor cutoff is past by restart; arrival remains a separate review.
        let savedStatus = app.staticTexts["shop.resumeOfferStatus"]
        XCTAssertTrue(savedStatus.waitForExistence(timeout: 15), "The saved offer must reappear on Shop after relaunch")
        reveal(savedStatus)
        XCTAssertEqual(savedStatus.label, "Await pickup · fill still unknown")
        assertText("Large wrap pack")
        let cutoff = app.staticTexts["shop.resumeOfferCutoff"]
        reveal(cutoff)
        let fields = cutoff.label.components(separatedBy: " · ")
        XCTAssertEqual(fields.count, 3, cutoff.label)
        XCTAssertEqual(fields.first, "Cutoff")
        XCTAssertEqual(fields.last, TimeZone.current.identifier)
        let deadline = try XCTUnwrap(fields.dropFirst().dropLast().first)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        XCTAssertNotNil(formatter.date(from: deadline), "Show both the cutoff date and time.")
        capture("Offer-expired-resume-card-after-restart")
        tap(app.buttons["shop.resumeOffer"])
        XCTAssertTrue(app.navigationBars["What came home"].waitForExistence(timeout: 8))
        capture("Offer-resume-opens-actual-arrival")
        let arrivalBar = app.navigationBars["What came home"]
        let shopBack = arrivalBar.buttons["Shop"]
        // iOS 17 exposes the destination label; later runtimes may expose BackButton.
        let back = shopBack.exists ? shopBack : arrivalBar.buttons["BackButton"]
        XCTAssertTrue(back.waitForExistence(timeout: 5) && back.isHittable)
        back.tap()
        XCTAssertTrue(app.navigationBars["Shop"].waitForExistence(timeout: 8))
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Review a store offer"])
        // Match each rendered fact directly. A containing query selects the
        // much taller saved-facts ancestor and tests the wrong visible frame.
        assertText("Combined expected cost: $7.00")
        assertText("Reviewed maximum in the retailer note: $3.00")
        tap(app.buttons[editID])
        XCTAssertEqual(app.textFields["pickup.offer.replacement"].value as? String, "Large wrap pack")
        fill("Retailer response still pending", into: "pickup.offer.response")
        tap(app.buttons["pickup.offer.review"])
        approveOffer()
        tap(app.buttons["pickup.offer.save"])
        reveal(app.buttons[editID])
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pickup.offer.edit.")).count, 1)
        assertText("Retailer response: Retailer response still pending")
        tap(app.buttons["Copy retailer note without changing decision"])
        reveal(app.buttons[editID])
        capture("Offer-updated-after-restart-and-copied")
        restart()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Review a store offer"])
        tap(app.buttons[editID])
        reveal(app.textFields["pickup.offer.response"])
        XCTAssertEqual(app.textFields["pickup.offer.response"].value as? String, "Retailer response still pending")
        fill("Discard this edit", into: "pickup.offer.response", replacing: true)
        tap(app.buttons["pickup.offer.cancel"])
        tap(app.buttons[editID])
        reveal(app.textFields["pickup.offer.response"])
        XCTAssertEqual(app.textFields["pickup.offer.response"].value as? String, "Retailer response still pending")
        capture("Offer-cancel-keeps-saved-response")
    }

    private func approveOffer() {
        let control = app.switches["pickup.offer.approve"]
        for attempt in 0..<64 {
            let area = scrollableArea()
            if control.exists && !control.frame.isEmpty {
                let coordinate = control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
                let point = coordinate.screenPoint
                // A hittable Form row can still put its trailing switch below
                // the viewport. Check the actual touch point before tapping.
                if control.isHittable && area.contains(point) {
                    if control.value as? String == "0" { coordinate.tap() }
                    XCTAssertEqual(control.value as? String, "1")
                    return
                }
                scrollContent(upward: point.y > area.midY, area: area)
            } else {
                scrollContent(upward: attempt < 32, area: area)
            }
        }
        XCTFail("No visible approval switch tap point: \(control.debugDescription)")
    }
    private func launch(reset: Bool) {
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        app.launch()
        if reset { tap(app.tabBars.buttons["Shop"]) }
        XCTAssertTrue(app.buttons["newComparison"].waitForExistence(timeout: 15))
    }
    private func restart() { app.terminate(); launch(reset: false) }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tap(_ target: XCUIElement) { reveal(target); target.tap() }
    private func enableSwitch(_ label: String) {
        let control = app.switches[label]
        reveal(control, requireVisibleCenter: true, reserveKeyboardSpace: app.buttons["arrival.keyboardDone"].exists)
        if control.value as? String == "0" {
            // The row spans the multiline label. Use the native switch's own bounds.
            let toggle = control.switches.firstMatch
            XCTAssertTrue(toggle.isEnabled && toggle.isHittable, label)
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
            let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed, label)
        }
        XCTAssertEqual(control.value as? String, "1", "The reviewed switch must be on: \(label)")
    }
    private func fill(_ text: String, into id: String, replacing: Bool = false, fieldType: XCUIElement.ElementType = .textField) {
        let field = app.descendants(matching: fieldType).matching(identifier: id).firstMatch
        tap(field)
        if replacing, let old = field.value as? String, !old.isEmpty, old != field.placeholderValue { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        app.typeText(text)
        let done = app.buttons.matching(NSPredicate(format: "label == %@", "Done")).firstMatch
        if done.exists && done.isHittable { done.tap() }
    }
    private func enterOfferField(_ text: String, into id: String, replacing: Bool = false) {
        let field = app.textFields[id]
        tapOfferControl(field)
        if replacing, let old = field.value as? String, old != field.placeholderValue, !old.isEmpty {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text, id)
    }
    private func tapOfferControl(_ target: XCUIElement) {
        // The keyboard can cover the Form row even when XCTest reports it as hittable.
        reveal(target, requireVisibleCenter: true)
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    private func reveal(_ target: XCUIElement, requireVisibleCenter: Bool = false, initiallyUpward: Bool = true,
                        reserveKeyboardSpace: Bool = true) {
        for attempt in 0...64 {
            // A lazy Form may not expose an offscreen row yet. Asking for
            // isHittable first makes XCTest retry a missing element before
            // every scroll. Resolve existence once, then test real visibility.
            let exists = target.exists
            if exists && target.isHittable && !requireVisibleCenter { return }
            var area = scrollableArea()
            if requireVisibleCenter {
                // XCTest briefly hides the software keyboard during typeText. It can
                // rise over a lower field between a successful query and the tap.
                if reserveKeyboardSpace { area.size.height = min(area.height, app.frame.midY - area.minY) }
                if exists && target.isHittable {
                    let frame = target.frame
                    if area.contains(CGPoint(x: frame.midX, y: frame.midY)) { return }
                }
            }
            if attempt == 64 { break }
            let searchUpward = attempt < 32 ? initiallyUpward : !initiallyUpward
            let upward: Bool
            if exists {
                let frame = target.frame
                upward = frame.isEmpty ? searchUpward : frame.midY > area.midY
            } else { upward = searchUpward }
            // Stop the drag beside the fields before lifting. A fling can skip
            // a lazy row entirely in the small viewport above the keyboard.
            app.scrollForm(in: area, upward: upward, besideFields: requireVisibleCenter)
        }
        XCTFail("Missing actionable UI element: \(target.debugDescription)")
    }
    private func scrollableArea() -> CGRect {
        // Navigation and sheet transitions can replace a bar between separate
        // XCUI queries. Measure the keyboard and bars from one captured tree.
        let snapshot = try? app.snapshot()
        let bounds = snapshot?.frame ?? app.frame
        var keyboardTop = bounds.maxY
        var barBottom = bounds.minY + 88
        var elements = snapshot.map { [$0] } ?? []
        while let element = elements.popLast() {
            let frame = element.frame
            if frame.height > 0 && frame.intersects(bounds) {
                if element.elementType == .keyboard { keyboardTop = min(keyboardTop, frame.minY) }
                if element.elementType == .navigationBar { barBottom = max(barBottom, frame.maxY) }
            }
            elements.append(contentsOf: element.children)
        }
        let top = max(bounds.minY + 88, min(barBottom + 12, keyboardTop - 140))
        let bottom = min(bounds.maxY - 100, keyboardTop - 16)
        return CGRect(x: bounds.minX + 24, y: top, width: bounds.width - 48, height: max(80, bottom - top))
    }
    private func scrollContent(upward: Bool, area: CGRect? = nil) {
        app.scrollForm(in: area ?? scrollableArea(), upward: upward)
    }
    private func assertText(_ text: String, hasPrefix: Bool = false) {
        let predicate = NSPredicate(format: hasPrefix ? "label BEGINSWITH %@" : "label == %@", text)
        reveal(app.staticTexts.matching(predicate).firstMatch)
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
        returnToVisibleAnchor(app.buttons["newComparison"])
    }
    private func back(to label: String) {
        returnToVisibleAnchor(app.buttons.matching(identifier: label).firstMatch)
    }
    private func returnToVisibleAnchor(_ target: XCUIElement) {
        for _ in 0..<8 {
            if target.exists {
                // A covered parent can still exist in the accessibility tree.
                // Scroll only to reveal it, and return only if it is actionable.
                for _ in 0..<2 {
                    if target.isHittable { return }
                    scrollContent(upward: true)
                }
                for _ in 0..<4 {
                    if target.isHittable { return }
                    scrollContent(upward: false)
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
