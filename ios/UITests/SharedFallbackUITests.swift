#if CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

final class SharedFallbackUITests: XCTestCase {
    private let app = XCUIApplication()
    private var capture = [String: Any]()
    private var target: String { ((capture["source"] as! [String: Any])["occurrenceId"] as! String).uppercased() }
    private var candidates: [[String: Any]] { capture["options"] as! [[String: Any]] }
    private func candidateID(_ index: Int) -> String { (candidates[index]["candidateId"] as! String).uppercased() }

    private func sourceToggle(for index: Int) throws -> XCUIElement {
        let library = capture["library"] as! [String: Any]
        let recipes = library["candidates"] as! [[String: Any]]
        let candidate = try XCTUnwrap(recipes.first { ($0["candidateId"] as? String)?.uppercased() == candidateID(index) })
        let ingredients = (candidate["recipe"] as! [String: Any])["ingredients"] as! [[String: Any]]
        let sources = (capture["desk"] as! [String: Any])["sourceOptions"] as! [[String: Any]]
        XCTAssertEqual(ingredients.count, 1); XCTAssertEqual(sources.count, 1)
        let ingredientID = try XCTUnwrap(ingredients.first?["id"] as? String).uppercased()
        let sourceID = try XCTUnwrap(sources.first?["sourceId"] as? String).uppercased()
        return app.switches["fallback.source." + ingredientID + "." + sourceID]
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "SharedFallbackShop", withExtension: "json"))
        let bytes = try Data(contentsOf: file)
        capture = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        app.launchEnvironment["RITC_FALLBACK_SHOP"] = String(decoding: try JSONSerialization.data(withJSONObject: capture), as: UTF8.self)
    }

    private func launch(_ flags: String...) {
        app.launchArguments = ["--ui-testing","--shared-delivery-fixture","--shared-pantry-fixture","--shared-recovery-fixture",
                               "--shared-fallback-fixture","-AppleLanguages","(en)","-AppleLocale","en_US"] + flags
        app.launch()
        tap(app.buttons["sharedShop.deliveryEvidence"])
        tap(app.buttons["recovery.open"])
        tap(app.buttons["recovery.fallbackLibrary"])
    }

    private func reveal(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        if element.exists || element.waitForExistence(timeout: 2), element.isHittable { return }
        for step in 0..<14 {
            if element.exists && element.isHittable { return }
            if element.exists && !element.frame.isEmpty {
                if element.frame.midY > app.frame.midY { app.swipeUp() } else { app.swipeDown() }
            } else if (step / 5).isMultiple(of: 2) { app.swipeUp() } else { app.swipeDown() }
        }
        XCTAssertTrue(element.exists && element.isHittable, "Could not reveal \(element)\n\(app.debugDescription)",file:file,line:line)
    }
    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(element,file:file,line:line); element.tap()
    }
    private func toggle(_ element: XCUIElement, to value: String = "1", file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, file: file, line: line)
        // SwiftUI may expose a row and a native switch. Keep the native thumb
        // geometry and values, without asking XCTest to resolve a nested query.
        func nativeSwitches(in row: XCUIElementSnapshot) -> [XCUIElementSnapshot] {
            var pending = row.children
            var switches: [XCUIElementSnapshot] = []
            while let child = pending.popLast() {
                if child.elementType == .switch { switches.append(child) }
                pending.append(contentsOf: child.children)
            }
            return switches
        }

        let bounds = app.frame
        var rowIdentifier = ""
        var rowLabel = ""
        var usedNativeSwitch = false
        for attempt in 0..<3 {
            guard let row = try? element.snapshot() else {
                return XCTFail("Could not read the switch row", file: file, line: line)
            }
            let switches = nativeSwitches(in: row)
            XCTAssertLessThanOrEqual(switches.count, 1, file: file, line: line)
            let control = switches.first ?? row
            let frame = control.frame
            if attempt < 2 && frame.midY > bounds.maxY - 72 { app.swipeUp(); continue }
            if attempt < 2 && frame.midY < bounds.minY + 72 { app.swipeDown(); continue }
            let fraction: CGFloat = control.value as? String == "1" ? 0.75 : 0.25
            let thumb = CGPoint(x: frame.minX + frame.width * fraction, y: frame.midY)
            guard !frame.isEmpty, bounds.contains(thumb) else {
                return XCTFail("Switch thumb outside the viewport: \(frame)", file: file, line: line)
            }
            rowIdentifier = row.identifier
            rowLabel = row.label
            XCTAssertFalse(rowIdentifier.isEmpty && rowLabel.isEmpty, file: file, line: line)
            usedNativeSwitch = !switches.isEmpty
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: thumb.x - bounds.minX, dy: thumb.y - bounds.minY)).tap()
            break
        }

        let applied = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            // SwiftUI can replace the accessibility row when the agreement changes.
            // Read the updated row and its thumb from the same application snapshot.
            guard let screen = try? self.app.snapshot() else { return false }
            var pending = screen.children
            while let row = pending.popLast() {
                let matches = rowIdentifier.isEmpty ? row.label == rowLabel : row.identifier == rowIdentifier
                if row.elementType == .switch && matches {
                    guard row.value as? String == value else { return false }
                    let switches = nativeSwitches(in: row)
                    return usedNativeSwitch
                        ? switches.count == 1 && switches[0].value as? String == value
                        : switches.isEmpty
                }
                pending.append(contentsOf: row.children)
            }
            return false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 3), .completed, file: file, line: line)
    }
    private func enter(_ value: String, _ field: String, done: String, file: StaticString = #filePath, line: UInt = #line) {
        let element = app.textFields[field]
        let finish = app.buttons[done]
        tap(element, file: file, line: line)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3), field, file: file, line: line)
        XCTAssertTrue(finish.waitForExistence(timeout: 3), field, file: file, line: line)
        element.typeText(value)
        XCTAssertEqual(element.value as? String, value, "Before Done: \(field)", file: file, line: line)
        tap(finish, file: file, line: line)
        XCTAssertEqual(element.value as? String, value, "After Done: \(field)", file: file, line: line)
    }
    private func back(_ title: String) { tap(app.navigationBars[title].buttons.firstMatch) }
    private func captureScreen(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
    private func has(_ fragments: String...) -> XCUIElement {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: fragments.map { fragment in
            NSPredicate(format:"label CONTAINS %@ OR value CONTAINS %@",fragment,fragment)
        })
        return app.descendants(matching:.any).matching(predicate).firstMatch
    }

    func testExplicitRecipeReviewCanBeRefusedThenSavedOnceAfterLostReply() {
        launch("--fallback-drop-first-accept")
        tap(app.buttons["fallback.library"])
        tap(app.buttons["Review a scheduled meal or approved idea"])
        tap(app.buttons["fallback.meal." + target])
        reveal(app.staticTexts["Protected lunch"])
        reveal(has("Portions","2"))
        reveal(has("Portions","4"))
        tap(app.buttons["Cancel"])
        tap(app.buttons["fallback.disclose"])
        for (id, value) in [("fallback.recipe.title", "Bean bowl for four"),
                            ("fallback.recipe.portions", "4"),
                            ("fallback.recipe.ingredient", "Kidney beans"),
                            ("fallback.recipe.quantity", "4")] {
            let field = app.textFields[id]
            tapEntryField(field, screen: "Share one fallback recipe", doneID: "fallback.recipe.done")
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, id)
        }
        tap(app.buttons["fallback.recipe.done"])
        XCTAssertEqual(app.textFields["fallback.recipe.ingredient"].value as? String, "Kidney beans")
        XCTAssertEqual(app.textFields["fallback.recipe.quantity"].value as? String, "4")
        tap(app.buttons["fallback.recipe.review"])
        reveal(app.staticTexts["Bean bowl for four"])
        reveal(has("Kidney beans"))
        tap(app.buttons["fallback.accept"])
        XCTAssertTrue(app.staticTexts.matching(identifier: "Refresh the household recipe list and review the current record.").firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["Cancel"])
        captureScreen("Lost approval receipt and exact retry")
        tap(app.buttons["fallback.retry"])
        let entry = app.buttons["Bean bowl for four"]
        reveal(entry)
        XCTAssertEqual(app.buttons.matching(identifier:"Bean bowl for four").count,1)
        XCTAssertFalse(app.buttons["fallback.retry"].exists)
        tap(entry)
        reveal(has("Kidney beans"))
        app.terminate()
        verifyRetainedAccessAfterExpiry()
    }

    func testPackNameDoneDismissesKeyboardAndTheNextQuantityRemainsEditable() {
        launch()
        tap(app.buttons["fallback.target." + target])
        toggle(app.switches["fallback.trip.include"])
        let larger = candidateID(1)
        toggle(app.switches["fallback.select." + larger])
        let details = app.buttons["fallback.food." + larger]
        tap(details)
        toggle(app.switches["Enter a reviewed pack offer"])
        enter("Two wraps", "Pack name", done: "fallback.food.done")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 3))
        let quantity = app.textFields["Usable food per pack"]
        tap(quantity)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        quantity.typeText("2")
        XCTAssertEqual(quantity.value as? String, "2")
        back("Review ingredients, food and time")
        tap(details)
        let name = app.textFields["Pack name"]
        reveal(name)
        XCTAssertEqual(name.value as? String, "Two wraps")
        reveal(quantity)
        XCTAssertEqual(quantity.value as? String, "2")
    }

    /// A field may report hittable through either translucent bar. Keep the
    /// keyboard open and position the whole input between navigation and Done.
    private func tapEntryField(_ field: XCUIElement, screen: String, doneID: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[screen]
        let done = app.buttons[doneID]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), file: file, line: line)
        for attempt in 0...14 {
            let bounds = app.frame
            let top = bar.frame.maxY + 12
            let bottom = done.exists ? done.frame.minY - 12 : bounds.maxY - 68
            let frame = field.exists ? (try? field.snapshot().frame) ?? .zero : .zero
            if !frame.isEmpty, frame.minY >= top, frame.maxY <= bottom, field.isHittable {
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            guard attempt < 14, bottom - top > 100 else { break }
            // The next input is below the last one. A full-screen swipe can
            // overshoot it and leave the test oscillating across the keyboard.
            let mid = (top + bottom) / 2
            let up = frame.isEmpty || frame.midY > mid
            let travel = min((bottom - top) * 0.65, max(44, abs(frame.midY - mid)))
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: 22, dy: (up ? bottom : top) - bounds.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: up ? -travel : travel))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTFail("Cannot position the field between the bars: \(field)", file: file, line: line)
    }

    func testFiveUsableWrapsProtectLunchAndCompareUsualDinnerWithTwoPackTrip() throws {
        launch()
        tap(app.buttons["fallback.target." + target])
        let usual = candidateID(0), larger = candidateID(1)
        toggle(app.switches["fallback.select." + larger])
        tap(app.buttons["fallback.food." + larger])
        toggle(try sourceToggle(for: 1))
        back("Review ingredients, food and time")
        tap(app.buttons["fallback.compare"])
        reveal(has("No reviewed recipe meets all requirements"))
        captureScreen("No fit leaves the original dinner open")
        XCTAssertFalse(app.buttons["fallback.choose." + larger].exists)
        reveal(has("Meal deadline","2098"))
        toggle(app.switches["fallback.trip.include"])
        enter("8","Round-trip minutes",done:"fallback.trip.done")
        enter("5","Whole-trip spending limit (USD)",done:"fallback.trip.done")
        enter("0.50","Extra charges and travel cost (USD)",done:"fallback.trip.done")
        tap(app.buttons["fallback.food." + larger])
        toggle(app.switches["Enter a reviewed pack offer"])
        let offerFields = [("Pack name", "Two wraps"), ("Usable food per pack", "2"),
                           ("Price per pack (USD)", "2"), ("Packs available", "2")]
        for (label, value) in offerFields {
            let field = app.textFields[label]
            tapEntryField(field, screen: "Review ingredients, food and time", doneID: "fallback.food.done")
            if label == "Pack name" {
                XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
                XCTAssertTrue(app.buttons["fallback.food.done"].waitForExistence(timeout: 3))
            }
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, label)
        }
        back("Review ingredients, food and time")
        tap(app.buttons["fallback.food." + larger])
        for (label, value) in offerFields {
            let field = app.textFields[label]
            reveal(field)
            XCTAssertEqual(field.value as? String, value, label)
        }
        back("Review ingredients, food and time")
        toggle(app.switches["fallback.select." + usual])
        tap(app.buttons["fallback.food." + usual]); toggle(try sourceToggle(for: 0)); back("Review ingredients, food and time")
        tap(app.buttons["fallback.compare"])
        reveal(has("Usual accepted option (minutes)","10"))
        reveal(has("Minutes longer than usual","6"))
        reveal(has("Extra charges and travel cost (USD)","0.50"))
        reveal(has("Whole-trip extra cash","4.50"))
        reveal(has("Two wraps","Packs required 2","4.00"))
        captureScreen("Usual fallback and smallest two-pack trip")
        tap(app.buttons["fallback.choose." + larger])
        reveal(has("Food coverage","Still unresolved"))
        reveal(app.switches["recovery.agreeRepeat"])
        // The ranking remains behind the sheet. Check the facts in the foreground confirmation.
        for label in ["Whole-trip extra cash, $4.50", "Minutes longer than usual, 6"] {
            let rows = app.staticTexts.matching(NSPredicate(format: "label == %@", label))
            XCTAssertTrue(rows.allElementsBoundByIndex.contains(where: { $0.isHittable }), label)
        }
        captureScreen("Confirmed trip price and comparison alongside separate agreements")
        reveal(app.buttons["recovery.keepCurrent"])
        toggle(app.switches["recovery.agreeRepeat"])
        toggle(app.switches["recovery.agreeTrip"])
        toggle(app.switches["recovery.agreeUnresolved"])
        tap(app.buttons["recovery.reviewAgreements"])
        tap(app.buttons["recovery.apply"])
        tap(app.buttons["recovery.currentCoverage"])
        tap(app.buttons["recovery.cook." + target])
        let copy = app.staticTexts["delivery.cook.preview"]
        reveal(copy)
        captureScreen("Published dinner with protected lunch and remaining shortage")
        for fragment in ["Protected lunch","Dinner group","Warm before serving","Still needed: 3 units"] {
            XCTAssertTrue(copy.label.contains(fragment),copy.label)
        }
    }

    private func verifyRetainedAccessAfterExpiry() {
        launch("--expired-recovery-seat")
        XCTAssertFalse(app.buttons["fallback.target." + target].exists)
        tap(app.buttons["fallback.library"])
        XCTAssertFalse(app.buttons["fallback.disclose"].exists)
        let title = "Three warm wraps"
        tap(app.buttons.matching(NSPredicate(format:"label CONTAINS %@",title)).firstMatch)
        reveal(has("Warm before serving"))
        tap(app.buttons["fallback.withdraw"])
        let action = app.sheets.buttons.matching(identifier: "fallback.withdrawConfirm").firstMatch
        if action.waitForExistence(timeout: 2) { tap(action) }
        else {
            // UIKit may expose a system confirmation action under its visible label only.
            let system = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                "Withdraw household approval", "fallback.withdraw")).firstMatch
            tap(system)
        }
        let retained = app.buttons["Reviewed supper"]
        reveal(retained)
        captureScreen("Expired shopper retained the other recipe after withdrawal")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format:"label CONTAINS %@",title)).firstMatch.exists)
    }
}

#endif
