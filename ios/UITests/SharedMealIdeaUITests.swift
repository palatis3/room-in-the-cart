#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

/// Actual household UI/client against the isolated .invalid fixture; no live account or private stores.
@MainActor final class SharedMealIdeaUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
        // XCTest's iOS 17 runtime logging can terminate the app during this long edit.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            capture("S26-household-idea-failure")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "S26-household-idea-failure-accessibility"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        }
        app.terminate()
    }
    func testAdultFractionalIdeaCancelApproveThenSeparateProposalAndShopperReview() {
        app.launchArguments = ["--ui-testing", "--shared-idea-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(button("fixture.s26.open").waitForExistence(timeout: 25))
        tap(button("fixture.s26.open"))
        useEditableTemplate()
        // Back cancels the draft and dismisses its keyboard in one transition.
        replaceTemplateTitle(with: "Cancelled household idea", pressReturn: false)
        tap(app.navigationBars.buttons.element(boundBy: 0))
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "household-idea-keyboard-done"))
        waitCounter("ideas", "Fixture idea writes: 0")
        waitCounter("proposals", "Fixture meal proposals: 0")
        waitCounter("basket", "Fixture basket writes: 0")

        tap(button("fixture.s26.open"))
        useEditableTemplate()
        replaceTemplateTitle(with: "Fractional chickpea supper")
        fill("Peanuts\nMilk", into: "Shared household exclusions, one per line")
        let savedTitle = app.textFields["Meal name"]
        reveal(savedTitle, searchTowardEndFirst: false)
        XCTAssertEqual(savedTitle.value as? String, "Fractional chickpea supper",
                       "Leaving the title field must preserve the household’s wording")
        // Start with the real editable template, then retain and correct one ingredient.
        tap(app.buttons.matching(identifier: "Remove ingredient").firstMatch)
        // The retained ingredient is above the removed row's scroll position.
        for _ in 0..<3 { scrollContent(upward: false) }
        fill("Chickpeas", into: "Ingredient name", replacing: true)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Ingredient unit")).firstMatch)
        tap(app.buttons["Cups"])
        enterValue("1/2", into: "Required quantity", replacing: true)
        fill("1/4", into: "Household stock in this unit", replacing: true)
        let addReservation = app.buttons["Add named reservation"]
        reveal(addReservation, fullyVisible: true)
        XCTAssertTrue(addReservation.isHittable)
        addReservation.tap()
        enterValue("Protected lunch", into: "Named reservation", replacing: true)
        enterValue("1/8", into: "Reserved quantity", replacing: true)
        fillPackageDetails(yieldDenominator: "2", evidence: "Household measured cup and reviewed drained yield")
        tap(button("household-idea-save"))
        waitCounter("ideas", "Fixture idea writes: 1")
        assertVisibleSupplyPreview()
        capture("S26-exact-fraction-household-supply-preview")
        enableSwitch("I reviewed these household quantities, exclusions, reservations, and usable packs")
        openAdultApproval()
        tap(button("household-idea-cancel-approval"))
        waitCounter("ideas", "Fixture idea writes: 1")
        waitCounter("proposals", "Fixture meal proposals: 0")
        openAdultApproval()
        tap(app.buttons["Approve meal and quantities"])
        waitCounter("ideas", "Fixture idea writes: 2")
        waitCounter("proposals", "Fixture meal proposals: 0")
        waitCounter("basket", "Fixture basket writes: 0")
        assertText("Approved idea only")
        capture("S26-adult-approved-without-proposal-or-basket-write")

        tap(button("household-idea-propose"))
        assertProposalReady()
        tap(button("household-idea-prepare-proposal"))
        assertText("1/2")
        tap(app.buttons["Cancel proposal review"])
        waitCounter("proposals", "Fixture meal proposals: 0")
        tap(button("household-idea-prepare-proposal"))
        let submit = sendReviewedIdea
        reveal(submit, fullyVisible: true)
        let reference = String(submit.identifier.dropFirst(sendPrefix.count))
        XCTAssertEqual(reference.split(separator: ".").compactMap { UUID(uuidString: String($0)) }.count, 2)
        tap(submit)
        waitCounter("proposals", "Fixture meal proposals: 1")
        waitCounter("basket", "Fixture basket writes: 0")
        capture("S26-separate-proposal-received-without-basket-write")

        tap(button("fixture.s26.switch"))
        tap(app.buttons["Guest, ingredient, and serving-group proposals"])
        let proposal = button("meal-change-proposal." + reference)
        reveal(proposal, fullyVisible: true)
        for fact in ["Fractional chickpea supper", "Unscheduled", "Pending shopper review."] {
            XCTAssertTrue(proposal.label.contains(fact), proposal.label)
        }
        tap(proposal)
        tap(button("meal-change-details." + reference))
        assertText("1/2")
        capture("S26-shopper-visible-approved-fractional-proposal")
        tap(button("meal-change-shopper-review"))
        assertText("Entered soup packs")
        // The approved idea does not silently turn unrelated soup packs into
        // chickpeas. Add its own actual pack, leaving its unquoted price unknown.
        tap(app.buttons["Add shared line"])
        guard let chickpeaID = addedBasketLineID() else { return }
        let line = "sharedShop.line." + chickpeaID
        let item = app.textFields[line + ".item"]
        // The new row is inserted above Add; keep its identity stable after typing.
        reveal(item, fullyVisible: true, searchTowardEndFirst: false); item.tap(); item.typeText("Chickpeas\n")
        XCTAssertEqual(item.value as? String, "Chickpeas")
        let chickpeaPrice = app.textFields[line + ".price"]
        reveal(chickpeaPrice, fullyVisible: true)
        XCTAssertTrue((chickpeaPrice.value as? String ?? "").isEmpty || chickpeaPrice.value as? String == chickpeaPrice.placeholderValue)
        tap(app.buttons["Review entered shared shop"])
        XCTAssertTrue(app.navigationBars["Food quantities and sources"].waitForExistence(timeout: 12))
        assertText("Represent every basket item with an explicit source")
        waitCounter("basket", "Fixture basket writes: 0")
        tap(app.buttons["sharedTracking.cancel"])
        waitCounter("basket", "Fixture basket writes: 0")
        waitCounter("ideas", "Fixture idea writes: 2"); waitCounter("proposals", "Fixture meal proposals: 1")
        capture("S26-first-adoption-Cancel-preserves-approved-proposal-and-basket")
        tap(app.buttons["Review entered shared shop"])
        XCTAssertTrue(app.navigationBars["Food quantities and sources"].waitForExistence(timeout: 12))
        enterFirstAdoption(chickpeaID: chickpeaID)
        let reviewChanges = app.buttons["sharedTracking.preview"]
        tap(reviewChanges)
        XCTAssertTrue(reviewChanges.waitForNonExistence(timeout: 12), "The completed food and pack entries must open their review")
        // The preview begins with basket and checkout facts; the proposed
        // meal facts follow those sections.
        assertText("Fractional chickpea supper")
        assertText("1/2 cups")
        assertText("Peanuts"); assertText("Milk")
        assertText("Unpriced basket items")
        let publish = app.buttons["sharedTracking.apply"]
        reveal(publish); XCTAssertFalse(publish.isEnabled)
        waitCounter("basket", "Fixture basket writes: 0")
        capture("S26-separate-shopper-review-requires-explicit-approval")
        enableSwitch("sharedTracking.ackChanges")
        enableSwitch("sharedTracking.ackPickup")
        reveal(publish); XCTAssertFalse(publish.isEnabled, "The new pack's unknown price still requires explicit review")
        enableSwitch("sharedTracking.acceptUnknown")
        reveal(publish); XCTAssertTrue(publish.isEnabled)
        tap(publish)
        waitCounter("basket", "Fixture basket writes: 1")
        assertText("Shared shop change confirmed")
        assertText("Fixture shared soup")
        assertText("Fractional chickpea supper")
        assertText("1/2 cup")
        assertMealFact("shared-meal-exclusions", contains: "Peanuts, Milk")
        assertMealFact("shared-meal-preparation-minutes", contains: "25")
        waitCounter("ideas", "Fixture idea writes: 2")
        waitCounter("proposals", "Fixture meal proposals: 1")
        waitCounter("basket", "Fixture basket writes: 1")
        capture("S26-shopper-applied-once-original-and-half-cup-meals-retained")
    }
    func testApprovedProposalStaysReadyAfterParentDisappearsAndOnReturn() {
        app.launchArguments = ["--ui-testing", "--shared-idea-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch(); XCTAssertTrue(button("fixture.s26.open").waitForExistence(timeout: 25))
        tap(button("fixture.s26.open")); useEditableTemplate()
        replaceTemplateTitle(with: "Route lifecycle beans")
        tap(app.buttons.matching(identifier: "Remove ingredient").firstMatch)
        for _ in 0..<3 { scrollContent(upward: false) }
        enterValue("250", into: "Household stock in this unit", replacing: true)
        fillPackageDetails(yieldDenominator: "1", evidence: "Household measured beans and package")
        tap(button("household-idea-save")); waitCounter("ideas", "Fixture idea writes: 1")
        enableSwitch("I reviewed these household quantities, exclusions, reservations, and usable packs")
        openAdultApproval(); tap(app.buttons["Approve meal and quantities"])
        waitCounter("ideas", "Fixture idea writes: 2")
        tap(button("household-idea-propose"))
        assertProposalReady()
        tap(button("household-idea-prepare-proposal"))
        // Preparing inserts the reviewed meal facts above the send action in the Form.
        assertMealFact("shared-meal-preparation-minutes", contains: "25")
        assertText("Ingredient quantity, 250 grams")
        let send = sendReviewedIdea
        reveal(send, fullyVisible: true)
        XCTAssertTrue(send.isEnabled, "The approved meal must be ready to send after reviewing its facts")
        capture("S26-reviewed-proposal-action-before-cancellation")
        tap(app.buttons["Cancel proposal review"])
        assertProposalReady()
        waitCounter("proposals", "Fixture meal proposals: 0"); waitCounter("basket", "Fixture basket writes: 0")
        capture("S26-approved-proposal-enabled-after-parent-disappearance")
        tap(app.navigationBars.buttons.element(boundBy: 0))
        XCTAssertTrue(app.navigationBars["Household dinner ideas"].waitForExistence(timeout: 5))
        // On return the editor may retain its scroll position at the approved
        // idea detail. Its saved-ideas list is at the top of this same Form.
        let savedIdea = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                                         "Route lifecycle beans", "Adult approved")).firstMatch
        reveal(savedIdea, fullyVisible: true, searchTowardEndFirst: false)
        savedIdea.tap()
        tap(button("household-idea-propose")); assertProposalReady()
        waitCounter("ideas", "Fixture idea writes: 2")
        waitCounter("proposals", "Fixture meal proposals: 0"); waitCounter("basket", "Fixture basket writes: 0")
        capture("S26-approved-proposal-reopens-after-authorized-parent-refresh")
    }
    private func useEditableTemplate() {
        let template = app.buttons["Use editable household idea template"]
        // The saved-ideas section loads after navigation. Scroll only once
        // its action exists and tap the row inside the form's visible area.
        XCTAssertTrue(template.waitForExistence(timeout: 8))
        reveal(template, fullyVisible: true)
        template.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Source: app-owned editable template"].waitForExistence(timeout: 5))
    }
    private func addedBasketLineID() -> String? {
        // The editor generates the new line UUID. Read it from a snapshot once
        // the row is rendered, then use exact identifiers for both fields.
        for attempt in 0...3 {
            guard let snapshot = try? app.snapshot() else {
                XCTFail("Could not inspect the added basket line")
                return nil
            }
            var pending = snapshot.children
            while let node = pending.popLast() {
                pending.append(contentsOf: node.children)
                guard node.elementType == .textField else { continue }
                let parts = node.identifier.components(separatedBy: ".")
                if parts.count == 4, parts[0] == "sharedShop", parts[1] == "line", parts[3] == "item",
                   parts[2] != "66666666-6666-4666-8666-666666666666", UUID(uuidString: parts[2]) != nil {
                    return parts[2]
                }
            }
            // Add follows the basket rows in the lazy Form.
            if attempt < 3 { scrollContent(upward: false) }
        }
        XCTFail("Missing the newly added basket item field")
        return nil
    }
    private func enterFirstAdoption(chickpeaID: String) {
        guard let soup = revealManualSource(named: "Entered soup packs") else { return }
        let add = soup.switches["Add a manual need"]
        let manualID = soup.identifier
        if add.value as? String == "0" { add.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertEqual(add.value as? String, "1")
        enterTrackingText("Entered soup packs", field: editableField(manualID + ".name"))
        enterTrackingText("Entered soup packs", field: editableField(manualID + ".original"))
        let unknown = soup.switches["Quantity unknown"]
        reveal(unknown, fullyVisible: true); XCTAssertEqual(unknown.value as? String, "1", "Whole packs do not establish a food amount")
        let matched = soup.switches["I confirm this source matches the selected food"]
        reveal(matched, fullyVisible: true)
        if matched.value as? String == "0" { matched.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertEqual(matched.value as? String, "1")
        // The authoritative half-cup meal source has its own explicit basket
        // selection; it must not be matched to the unrelated soup pack.
        let basket = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Basket item", "Choose an item")).firstMatch
        tap(basket); tap(app.buttons["Chickpeas"])
        guard let confirm = revealUnconfirmedSourceMatch() else { return }
        confirm.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(confirm.value as? String, "1")
        assertVisibleFractionalMealNeed()
        acceptUnresolvedPack("66666666-6666-4666-8666-666666666666")
        let unit = app.buttons["sharedTracking.pack." + chickpeaID + ".unit"]
        tap(unit); tap(app.buttons["cups"])
        acceptUnresolvedPack(chickpeaID)
        capture("S26-first-adoption-explicit-soup-unknown-and-half-cup-meal-source")
    }
    private func assertVisibleFractionalMealNeed() {
        let label = "Meal need, 1/2 cups"
        _ = visibleSnapshot(label, searchTowardEndFirst: false) {
            $0.elementType == .staticText && $0.label == label
        }
    }
    private func visibleSnapshot(_ description: String, searchTowardEndFirst: Bool,
                                 matching: (any XCUIElementSnapshot) -> Bool)
        -> (element: any XCUIElementSnapshot, viewport: CGRect)? {
        // Read the requested row and viewport together while the lazy Form scrolls.
        for attempt in 0...24 {
            guard let screen = try? app.snapshot() else {
                XCTFail("Could not inspect " + description)
                return nil
            }
            let area = scrollableArea(screen: screen)
            var pending = screen.children
            var firstFrame: CGRect?
            while let node = pending.popLast() {
                if matching(node), !node.frame.isEmpty {
                    let frame = node.frame
                    if area.contains(CGPoint(x: frame.midX, y: frame.midY)),
                       frame.minY >= area.minY, frame.maxY <= area.maxY {
                        return (node, area)
                    }
                    if firstFrame == nil { firstFrame = frame }
                }
                pending.append(contentsOf: node.children)
            }
            let frame = firstFrame ?? .zero
            guard attempt < 24 else { break }
            let searchUpward = attempt < 16 ? searchTowardEndFirst : !searchTowardEndFirst
            let upward = frame.isEmpty ? searchUpward : frame.midY > area.midY
            let overflow = upward ? frame.maxY - area.maxY : area.minY - frame.minY
            let distance = !frame.isEmpty && overflow > 0 ? max(24, overflow + 16) : nil
            scrollContent(upward: upward, area: area, distance: distance)
        }
        XCTFail("Missing visible element: " + description)
        return nil
    }
    private func acceptUnresolvedPack(_ itemID: String) {
        let id = "sharedTracking.pack." + itemID
        guard let (snapshot, viewport) = visibleSnapshot(id, searchTowardEndFirst: true, matching: {
            $0.elementType == .switch && $0.identifier == id
        }) else { return }
        // A live descendant query can time out on this large Form. The native
        // switch and the identified row share the same snapshot coordinates.
        let switches = snapshot.children.filter { $0.elementType == .switch }
        guard switches.count == 1, let native = switches.first, !native.frame.isEmpty,
              snapshot.frame.contains(native.frame), viewport.contains(native.frame) else {
            XCTFail("Missing a fully visible native switch in " + id)
            return
        }
        XCTAssertTrue(native.isEnabled, id)
        XCTAssertEqual(native.value as? String, "0", id)
        let row = app.switches[id]
        XCTAssertTrue(row.isHittable, id)
        let thumbX = native.frame.minX + 0.25 * native.frame.width
        let thumb = CGVector(dx: (thumbX - snapshot.frame.minX) / snapshot.frame.width,
                             dy: (native.frame.midY - snapshot.frame.minY) / snapshot.frame.height)
        row.coordinate(withNormalizedOffset: thumb).tap()
        let accepted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [accepted], timeout: 5), .completed, itemID)
        XCTAssertEqual(row.value as? String, "1", "The reviewed switch must be on: " + itemID)
    }
    private func revealManualSource(named name: String) -> XCUIElement? {
        // A compound ancestor/descendant query can stall while this lazy Form
        // row is offscreen. Find its exact identity in one snapshot before
        // querying the live switch; retain the original 24-scroll budget.
        for attempt in 0...24 {
            guard let snapshot = try? app.snapshot() else {
                XCTFail("Could not inspect manual food sources")
                return nil
            }
            var pending = snapshot.children
            var matches: [(group: XCUIElementSnapshot, toggle: XCUIElementSnapshot)] = []
            while let node = pending.popLast() {
                pending.append(contentsOf: node.children)
                guard node.identifier.hasPrefix("sharedTracking.manual.") else { continue }
                var children = node.children
                var hasName = false
                var toggle: XCUIElementSnapshot?
                while let child = children.popLast() {
                    children.append(contentsOf: child.children)
                    if child.elementType == .staticText && (child.label == name || child.identifier == name) { hasName = true }
                    if child.elementType == .switch && (child.label == "Add a manual need" || child.identifier == "Add a manual need") { toggle = child }
                }
                if hasName, let toggle { matches.append((node, toggle)) }
            }
            guard matches.count <= 1 else {
                XCTFail("Ambiguous manual food source: " + name)
                return nil
            }
            let area = scrollableArea()
            var frame = matches.first?.toggle.frame ?? .zero
            if let match = matches.first, !frame.isEmpty,
               frame.minY >= area.minY, frame.maxY <= area.maxY {
                let group = app.descendants(matching: match.group.elementType).matching(identifier: match.group.identifier).firstMatch
                let add = group.switches["Add a manual need"]
                if add.exists {
                    frame = add.frame
                    if add.isHittable && frame.minY >= area.minY && frame.maxY <= area.maxY { return group }
                }
            }
            guard attempt < 24 else { break }
            let upward = frame.isEmpty ? attempt < 16 : frame.midY > area.midY
            let overflow = upward ? frame.maxY - area.maxY : area.minY - frame.minY
            let distance = !frame.isEmpty && overflow > 0 ? max(24, overflow + 16) : nil
            scrollContent(upward: upward, area: area, distance: distance)
        }
        XCTFail("Missing fully actionable manual food source: " + name)
        return nil
    }
    private func revealUnconfirmedSourceMatch() -> XCUIElement? {
        // Dismissing the basket picker can scroll back to the last edited field.
        // Re-enumerate the named switches after each scroll; the lazy meal row
        // may not exist yet, and index-bound controls can change as rows appear.
        for attempt in 0...24 {
            let target = app.switches.matching(identifier: "I confirm this source matches the selected food")
                .allElementsBoundByIndex.first { $0.value as? String == "0" }
            let area = scrollableArea()
            let frame = target?.frame ?? .zero
            if let target, target.isHittable, !frame.isEmpty,
               frame.minY >= area.minY, frame.maxY <= area.maxY { return target }
            guard attempt < 24 else { break }
            let upward = frame.isEmpty ? attempt < 16 : frame.midY > area.midY
            let overflow = upward ? frame.maxY - area.maxY : area.minY - frame.minY
            let distance = !frame.isEmpty && overflow > 0 ? max(24, overflow + 16) : nil
            scrollContent(upward: upward, area: area, distance: distance)
        }
        XCTFail("The meal source must still require explicit matching and be fully actionable")
        return nil
    }
    private func enterTrackingText(_ text: String, field: XCUIElement) {
        reveal(field, fullyVisible: true)
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }
    private func assertProposalReady() {
        let prepare = button("household-idea-prepare-proposal")
        reveal(prepare, fullyVisible: true)
        XCTAssertTrue(prepare.exists)
        XCTAssertTrue(prepare.isEnabled, "The scoped approved proposal must remain actionable after navigation")
    }
    private func openAdultApproval() {
        let review = button("household-idea-approve")
        reveal(review, fullyVisible: true)
        XCTAssertTrue(review.isEnabled, "The reviewed complete draft must enable adult approval")
        review.tap()
        XCTAssertTrue(app.buttons["Approve meal and quantities"].waitForExistence(timeout: 5))
        XCTAssertTrue(button("household-idea-cancel-approval").waitForExistence(timeout: 5))
    }
    private func waitCounter(_ id: String, _ label: String) {
        let counter = app.staticTexts.matching(NSPredicate(format: "identifier == %@", "fixture.s26." + id)).firstMatch
        let reached = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: counter)
        XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 12), .completed)
    }
    private let sendPrefix = "household-idea-send-proposal."
    private var sendReviewedIdea: XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", sendPrefix)).firstMatch
    }
    private func button(_ id: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func tap(_ target: XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable, target.debugDescription); target.tap() }
    private func enableSwitch(_ label: String) {
        let control = app.switches[label]
        reveal(control, fullyVisible: true)
        if control.value as? String == "0" {
            // The accessibility frame includes the Form label. Tap the trailing switch itself.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        XCTAssertEqual(control.value as? String, "1", "The reviewed switch must be on: \(label)")
    }
    private func presentedInputTop(keyboard: XCUIElement, done: XCUIElement) -> CGFloat? {
        // The keyboard can receive text while sliding in. Its Done bar must be
        // above the visible keyboard before a drag or tap goes to the next field.
        let bounds = app.frame
        var inputTop: CGFloat?
        func measure() -> Bool {
            guard keyboard.exists, done.exists else { return false }
            let keys = keyboard.frame, bar = done.frame
            guard !keys.isEmpty, !bar.isEmpty, bounds.contains(keys), bar.maxY <= keys.minY + 1 else { return false }
            inputTop = bar.minY
            return true
        }
        if !measure() {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in measure() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, "Present the editing keyboard and Done bar")
        }
        return inputTop
    }
    private func editableField(_ id: String) -> XCUIElement {
        // SwiftUI exposes a vertical-axis field as a text view on iOS 17.
        let editable = NSPredicate(format: "elementType == %d OR elementType == %d",
                                   XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
        return app.descendants(matching: .any).matching(identifier: id).matching(editable).firstMatch
    }
    private func replaceTemplateTitle(with text: String, pressReturn: Bool = true) {
        let field = app.textFields["Meal name"]
        let doneID = "household-idea-keyboard-done"
        let keyboard = app.keyboards.firstMatch, done = button(doneID)
        // The title starts near the bottom of the form. Position it above
        // the keyboard before focus changes the form's viewport.
        reveal(field, fullyVisible: true, aboveInputTop: app.frame.midY)
        XCTAssertTrue(field.isHittable)
        let template = "Bean and rice bowls"
        XCTAssertEqual(field.value as? String, template)
        let end = CGVector(dx: 0.9, dy: 0.5)
        let start = ContinuousClock.now
        field.coordinate(withNormalizedOffset: end).tap()

        // On a cold simulator InputUI can disconnect during the first tap.
        // Only restore focus if the gesture itself exceeded the focus budget,
        // both input controls vanished and the untouched template is still here.
        if start.duration(to: .now) >= .seconds(5), !keyboard.exists, !done.exists,
           field.isHittable, field.value as? String == template {
            XCTContext.runActivity(named: "Restore meal title focus after interrupted keyboard presentation") { _ in
                field.coordinate(withNormalizedOffset: end).tap()
            }
        }
        guard presentedInputTop(keyboard: keyboard, done: done) != nil else { return }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: template.count))
        // Finish the single-line title in the same input event. A separate
        // Done tap can stall the simulator as it tears down the keyboard.
        field.typeText(pressReturn ? text + "\n" : text)
        if pressReturn {
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        }
        XCTAssertEqual(field.value as? String, text)
    }
    private func fillPackageDetails(yieldDenominator: String, evidence: String) {
        // Keep focus through the adjacent evidence field in both meal flows.
        // Dismissing and reopening the keyboard here can stall XCTest at Done.
        enterValue("1", into: "Whole package quantity", replacing: true)
        enterValue("1", into: "Usable yield numerator", replacing: true)
        enterValue(yieldDenominator, into: "Usable yield denominator", replacing: true)
        fill(evidence, into: "household-idea-evidence", replacing: true)
        XCTAssertEqual(editableField("household-idea-evidence").value as? String, evidence)
    }
    private func enterValue(_ text: String, into id: String, replacing: Bool = false) {
        let field = editableField(id)
        let keyboard = app.keyboards.firstMatch, done = button("household-idea-keyboard-done")
        // UIKit can retain an offscreen keyboard after dismissal. The form
        // shows Done only while a field has focus.
        if done.exists {
            guard let top = presentedInputTop(keyboard: keyboard, done: done) else { return }
            reveal(field, fullyVisible: true, aboveInputTop: top)
        } else { reveal(field, fullyVisible: true) }
        XCTAssertTrue(field.isHittable)
        if field.elementType == .textView {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        } else { field.tap() }
        XCTAssertTrue(done.waitForExistence(timeout: 5), "Focus the editable field " + id)
        if replacing, let old = field.value as? String, !old.isEmpty, old != field.placeholderValue {
            if id == "household-idea-evidence" {
                // This multiline TextField initially places the caret at the
                // start. Use the observed native edit menu to replace all text.
                // Focusing can move the field behind the keyboard; reveal it
                // before the long press rather than scrolling for a menu item.
                reveal(field, fullyVisible: true)
                field.press(forDuration: 1.2)
                let selectAll = app.menuItems["Select All"]
                XCTAssertTrue(selectAll.waitForExistence(timeout: 5))
                XCTAssertTrue(selectAll.isHittable)
                selectAll.tap()
                field.typeText(XCUIKeyboardKey.delete.rawValue)
            } else { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        }
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text, id)
        if id == "Shared household exclusions, one per line" {
            XCTAssertEqual(field.label, id)
        }
    }
    private func fill(_ text: String, into id: String, replacing: Bool = false) {
        enterValue(text, into: id, replacing: replacing)
        if app.keyboards.firstMatch.exists {
            let doneID = "household-idea-keyboard-done"
            let done = app.buttons[doneID]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            tap(done)
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID),
                          "The keyboard and Done button must disappear after editing " + id)
        }
    }
    private func reveal(_ target: XCUIElement, fullyVisible: Bool = false, searchTowardEndFirst: Bool = true,
                        aboveInputTop: CGFloat? = nil) {
        for attempt in 0..<24 {
            let exists = target.exists
            // Most controls are already actionable. Do not query every keyboard
            // and navigation bar unless a viewport check or scroll is needed.
            if !fullyVisible && exists && target.isHittable { return }
            let area = scrollableArea(aboveInputTop: aboveInputTop)
            let frame = exists ? target.frame : .zero
            // A partly visible multiline switch can be hittable while its
            // trailing control is still behind the software keyboard.
            if !frame.isEmpty && frame.minY >= area.minY && frame.maxY <= area.maxY && target.isHittable { return }
            let upward: Bool
            if exists && !frame.isEmpty {
                upward = frame.midY > area.midY
            } else { upward = attempt < 16 ? searchTowardEndFirst : !searchTowardEndFirst }
            // A full-height drag can alternate past a nearly visible row.
            // Preserve the full-visibility check and move only its overflow.
            let overflow = upward ? frame.maxY - area.maxY : area.minY - frame.minY
            let distance = exists && !frame.isEmpty && overflow > 0 ? max(24, overflow + 16) : nil
            scrollContent(upward: upward, area: area, distance: distance)
        }
        let area = scrollableArea(aboveInputTop: aboveInputTop)
        XCTAssertTrue(target.exists && target.isHittable &&
                      (!fullyVisible || (target.frame.minY >= area.minY && target.frame.maxY <= area.maxY)),
                      "Missing fully actionable UI element: \(target.debugDescription)")
    }
    private func scrollableArea(aboveInputTop: CGFloat? = nil, screen: (any XCUIElementSnapshot)? = nil) -> CGRect {
        // Observe the keyboard, navigation bars and Done button in the same layout.
        guard let screen = screen ?? (try? app.snapshot()) else {
            XCTFail("Could not read the shared meal form viewport")
            return .zero
        }
        let bounds = screen.frame
        var inputTop = aboveInputTop ?? bounds.maxY
        var barBottom = bounds.minY + 88
        var elements: [any XCUIElementSnapshot] = [screen]
        while let element = elements.popLast() {
            let frame = element.frame
            if !frame.isEmpty && frame.intersects(bounds) {
                if element.elementType == .keyboard ||
                    (element.elementType == .button && element.identifier == "household-idea-keyboard-done") {
                    inputTop = min(inputTop, frame.minY)
                } else if element.elementType == .navigationBar {
                    barBottom = max(barBottom, frame.maxY)
                } else if (element.elementType == .tabBar || element.elementType == .toolbar),
                          frame.midY > bounds.midY, frame.height <= 100 {
                    inputTop = min(inputTop, frame.minY)
                }
            }
            elements.append(contentsOf: element.children)
        }
        let top = max(bounds.minY + 88, min(barBottom + 12, inputTop - 140))
        let bottom = min(bounds.maxY - 40, inputTop - 16)
        return CGRect(x: bounds.minX + 24, y: top, width: bounds.width - 48, height: max(80, bottom - top))
    }
    private func scrollContent(upward: Bool, area observedArea: CGRect? = nil, distance: CGFloat? = nil) {
        // Whole-app swipes can start on the software keyboard. Drag only in
        // the observed unobscured content, and still require real hittability.
        let area = observedArea ?? scrollableArea(), bounds = app.frame
        let high = area.minY + area.height * 0.2, low = area.minY + area.height * 0.8
        let travel = min(distance ?? (low - high), low - high)
        let startY = upward ? low : high
        let endY = startY + (upward ? -travel : travel)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: startY - bounds.minY))
        let end = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: endY - bounds.minY))
        if distance != nil {
            // A focused field can coast past the viewport on release. Stop at
            // the measured position before lifting the finger.
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        } else {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }
    private func assertVisibleSupplyPreview() {
        let expected = [
            "Remaining household stock, 1/8",
            "Uncovered quantity, 3/8",
            "Price unresolved. The shopper must separately review shared packs and budget.",
        ]
        for attempt in 0...3 {
            let viewport = scrollableArea()
            let missing = expected.filter { text in
                !app.staticTexts.matching(NSPredicate(format: "label == %@", text)).allElementsBoundByIndex.contains {
                    guard $0.exists else { return false }
                    let frame = $0.frame
                    return viewport.intersects(frame) && frame.minY >= viewport.minY && frame.maxY <= viewport.maxY
                }
            }
            if missing.isEmpty { return }
            guard attempt < 3 else {
                XCTFail("Missing visible household supply text: \(missing.joined(separator: ", "))")
                return
            }
            // The passive supply rows follow the editor. Scan forward without
            // reversing when a visible label does not expose an actionable hit point.
            scrollContent(upward: true)
        }
    }
    private func assertMealFact(_ identifier: String, contains expected: String) {
        let fact = element(identifier)
        reveal(fact)
        XCTAssertTrue((fact.label + " " + (fact.value as? String ?? "")).contains(expected), fact.debugDescription)
    }
    private func assertText(_ text: String) {
        // Read-only labels can be visible without an activation point.
        _ = visibleSnapshot(text, searchTowardEndFirst: true) {
            $0.elementType == .staticText && $0.label.contains(text)
        }
    }
    private func assertElementContains(_ id: String, _ text: String) {
        let target = element(id); reveal(target); XCTAssertTrue(target.label.contains(text), target.label)
    }
    private func choose(_ label: String, value: String) {
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
        tap(app.buttons[value])
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

#endif
