#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

@MainActor final class PaidPickupRecoveryUITests: XCTestCase {
    private let app = XCUIApplication()
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "Paid pickup recovery failure"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        app.terminate()
    }

    func testSpanishShopperCanDistinguishStoreOrdersFromUnavailableMessageReporting() {
        app.launchArguments = ["--ui-testing", "--paid-pickup-recovery", "--reset-test-workspace", "--seed-private-recovery",
                               "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        let tellCook = app.buttons["Avisar a quien cocina"]
        XCTAssertTrue(tellCook.waitForExistence(timeout: 20))
        tap(tellCook)
        tap(app.buttons["Preparar una vista compartida actual"])
        tap(app.buttons["Acceso al hogar"])
        let unavailable = app.staticTexts["household.requestSafety.unavailable"]
        show(unavailable)
        XCTAssertTrue(unavailable.label.contains("no permite reportar mensajes") && unavailable.label.contains("Soporte"))
        XCTAssertFalse(app.staticTexts["household.requestSafety.available"].exists)
        let orders = app.buttons["household.placementReports"]
        show(orders)
        XCTAssertEqual(orders.label, "Resultados de los pedidos en la tienda")
        orders.tap()
        XCTAssertTrue(app.navigationBars["Resultados de los pedidos en la tienda"].waitForExistence(timeout: 8))
    }

    func testMatchedIngredientKeepsEveryRequiredExclusionVisibleAtLargestText() {
        app.launchArguments = ["--ui-testing", "--paid-pickup-recovery", "--reset-test-workspace", "--seed-private-recovery",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["Repair a meal"].waitForExistence(timeout: 20))
        tap(app.buttons["Repair a meal"])
        tap(app.buttons["Choose an accepted dinner for Wednesday quesadillas"])
        tap(app.buttons["Accepted bean stew"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reviewed matching food")).firstMatch)
        tap(app.buttons["Beans"])
        let names = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "mealRecovery.requiredExclusions.")).firstMatch
        show(names, within: app.frame.insetBy(dx: 0, dy: 92))
        XCTAssertTrue(names.label.contains("garlic"), names.label)
        XCTAssertTrue(names.label.contains("sesame"), names.label)
        // AX can expose the entire string when the Form drew a single truncated line.
        // Two lines at the largest Dynamic Type size need more than one 64-point line.
        XCTAssertGreaterThan(names.frame.height, 80)
        captureMembership("Required exclusions after matching beans at maximum text size")
    }

    func testNamedSeatCanApplyAcceptedRecipeAndExpiredSeatCanReadSavedCookCopy() throws {
        launch(fresh: true)
        tap(app.buttons["Repair a meal"])
        let savedAccess = app.staticTexts["mealRecovery.savedAccess"]
        show(savedAccess)
        XCTAssertTrue(savedAccess.label.contains("Use an accepted dinner"), savedAccess.label)
        let accepted = app.buttons["Choose an accepted dinner for Wednesday quesadillas"]
        show(accepted)
        let target = String(accepted.identifier.dropFirst("mealRecovery.accepted.".count))
        accepted.tap()
        tap(app.buttons["Accepted bean stew"])
        let prep = app.staticTexts["Required advance preparation (minutes): 20"]
        show(prep)
        // Back out before review. The original dinner and its identity must be intact.
        tap(app.navigationBars.buttons.firstMatch)
        show(app.buttons["Accepted bean stew"])
        tap(app.navigationBars.buttons.firstMatch)
        show(accepted)
        XCTAssertEqual(accepted.identifier, "mealRecovery.accepted." + target)
        accepted.tap()
        tap(app.buttons["Accepted bean stew"])
        show(prep)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reviewed matching food")).firstMatch)
        tap(app.buttons["Beans"])
        confirm("I reviewed every food identity, usable unit and inherited exclusion")
        tap(app.buttons["mealRecovery.preview"])
        let changed = app.descendants(matching: .any)["mealRecovery.previewMeal." + target]
        show(changed)
        XCTAssertTrue(changed.label.contains("Accepted bean stew") && changed.label.contains("Still short: 0"), changed.label)
        let tuesday = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "mealRecovery.previewMeal.", "Tuesday tacos")).firstMatch
        show(tuesday, down: false)
        XCTAssertTrue(tuesday.label.contains("Still short: 2"), tuesday.label)
        confirm("I reviewed the replacement and every other meal’s remaining shortage")
        let apply = app.buttons["mealRecovery.apply"]
        show(apply)
        XCTAssertFalse(apply.isEnabled)
        confirm("I accept that unresolved food or timing remains open")
        tap(apply)
        XCTAssertTrue(app.staticTexts["mealRecovery.saved"].waitForExistence(timeout: 10))
        app.terminate()
        launch(fresh: false)
        tap(app.buttons["Tell the cook"])
        tap(app.buttons["Prepare complete dated instruction"])
        let editor = app.textViews["Editable cook instruction"]
        show(editor)
        let copy = try XCTUnwrap(editor.value as? String)
        for expected in ["Accepted bean stew", "Simmer in a covered pot", "Rinse the beans", "4 units", "Tuesday tacos", "Lunch", "garlic", "sesame", "peanut", "20"] {
            XCTAssertTrue(copy.localizedCaseInsensitiveContains(expected), expected)
        }
        XCTAssertFalse(copy.contains("Wednesday quesadillas"))
        tap(app.buttons["Save dated copy"])
        show(app.buttons["Share saved dated copy"])
        let recipient = app.textFields["handoffRecipient"]
        tap(recipient)
        recipient.typeText("Ana\n")
        tap(app.buttons["I sent this version to this recipient"])
        let knownDestination = app.switches["I know the previous copy went to this recipient"]
        show(knownDestination)
        XCTAssertTrue(knownDestination.isEnabled)
        confirm("I know the previous copy went to this recipient")
        tap(app.buttons["Review correction"])
        let changes = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Changes to the handoff")).firstMatch
        show(changes)
        app.terminate()
        launch(fresh: false, expired: true)
        tap(app.buttons["Repair a meal"])
        let manualAccess = app.staticTexts["mealRecovery.manualAccess"]
        show(manualAccess)
        XCTAssertTrue(manualAccess.label.contains("Manual changes are free"), manualAccess.label)
        let manual = app.buttons["Replace Accepted bean stew"]
        show(manual)
        XCTAssertFalse(app.buttons["mealRecovery.accepted." + target].exists)
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["Tell the cook"])
        tap(app.buttons["Review this saved copy"])
        show(recipient)
        recipient.tap()
        recipient.typeText("Ana\n")
        show(app.staticTexts["Acknowledgment unknown"])
        let review = app.buttons["Review correction"]
        show(review)
        XCTAssertFalse(knownDestination.exists, "Free resend uses the complete dated instruction")
        review.tap()
        show(app.staticTexts["Complete current instruction"])
        tap(app.buttons["Copy reviewed correction"])
        show(app.staticTexts["Copied. Mark the version sent only after sending it."])
        show(editor, down: false)
        XCTAssertEqual(try XCTUnwrap(editor.value as? String), copy)
    }

    func testAnnualQuoteAndPendingPurchaseDoNotGrantASeatOrOfferAnotherCharge() {
        openMembership("pending", dinners: true)
        let price = membershipElement("annualPrice")
        revealMembership(price)
        XCTAssertTrue(price.label.contains("$49.99") && price.label.contains("year"), price.label)
        let subscribe = app.buttons["membership.subscribe"]
        revealMembership(subscribe)
        XCTAssertTrue(subscribe.isEnabled)
        XCTAssertTrue(subscribe.label.contains("$49.99"), subscribe.label)
        captureMembership("Annual charge before Apple confirmation")
        subscribe.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        revealMembership(membershipElement("status.purchase.pending"))
        XCTAssertFalse(subscribe.exists)
        XCTAssertFalse(membershipElement("seat.ready").exists)
        XCTAssertTrue(app.buttons["membership.restore"].exists)
        captureMembership("Pending purchase with Free access")
        finishMembership("free", expecting: ["claims=1", "purchases=1", "contacts=0", "writes=0", "access=false"])
    }

    func testMexicanSpanishUnavailableRenewalKeepsRestoreAndFreeAtLargestText() {
        openMembership("mx", spanish: true, largest: true)
        revealMembership(membershipElement("renewal.unavailable"))
        XCTAssertFalse(membershipElement("annualPrice").exists)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "499.00")).firstMatch.exists)
        let free = app.buttons["membership.free"]
        XCTAssertTrue(free.isHittable && app.frame.contains(free.frame))
        captureMembership("México sin oferta con el texto más grande")
        membershipTap("restore")
        assertRestoreVisible(membershipElement("status.notice.restored-free"))
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        finishMembership("free", expecting: ["claims=0", "purchases=0", "syncs=1", "access=false"])
    }

    func testInterruptedRestoreCanRetryWithoutBuyingOrChangingPaidAccess() {
        openMembership("restore")
        membershipTap("restore")
        let failure = membershipElement("status.notice.restore-unavailable")
        assertRestoreVisible(failure)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        XCTAssertFalse(membershipElement("annualPrice").exists)
        captureMembership("Interrupted restore")
        membershipTap("restore")
        assertRestoreVisible(membershipElement("status.notice.restored-free"))
        XCTAssertFalse(failure.exists)
        finishMembership("free", expecting: ["syncs=2", "purchases=0", "claims=0", "access=false"])
    }

    func testNamedAdultRefreshReadsOnlyTheirSeatWithoutAppleOrPayerControls() {
        openMembership("seat", spanish: true)
        revealMembership(membershipElement("seat.ready"))
        for id in ["subscribe", "restore", "manage", "seats.count", "annualPrice", "renewalNotice"] {
            XCTAssertFalse(membershipElement(id).exists, id)
        }
        captureMembership("Acceso de una persona con lugar asignado")
        membershipTap("seat.refresh")
        assertRestoreVisible(membershipElement("status.notice.restored"), footer: "continue")
        finishMembership("continue", expecting: ["reads=2", "syncs=0", "contacts=0", "writes=0", "access=true", "manages=false"])
    }

    func testPayerGraceShowsDeadlineAndManageWithoutAnotherOffer() {
        openMembership("grace")
        let deadline = membershipElement("graceEnd")
        revealMembership(deadline)
        XCTAssertFalse(deadline.label.isEmpty)
        XCTAssertTrue(membershipElement("seat.ready").exists)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        captureMembership("Verified billing grace deadline")
        revealMembership(app.buttons["membership.manage"])
        membershipTap("restore")
        assertRestoreVisible(membershipElement("status.notice.restored"), footer: "continue")
        finishMembership("continue", expecting: ["syncs=1", "purchases=0", "access=true", "manages=true"])
    }

    func testExpiredPlanPreservesRestoreAndDropsTheSeatRoster() {
        openMembership("expired")
        revealMembership(membershipElement("expired"))
        XCTAssertFalse(membershipElement("seat.ready").exists)
        XCTAssertFalse(membershipElement("seats.count").exists)
        XCTAssertTrue(app.buttons["membership.restore"].exists)
        captureMembership("Expired subscription with planning preserved")
        finishMembership("free", expecting: ["access=false", "manages=false", "claims=0", "writes=0"])
    }

    func testDuplicateAdultNamesBlockAmbiguousTargetsButLeaveSelfIdentifiable() {
        openMembership("duplicate")
        revealMembership(membershipElement("seats.ambiguous"))
        let other = app.buttons["membership.seats.manage.adult"]
        XCTAssertTrue(other.exists && other.label.contains("Ana Sol"))
        XCTAssertFalse(other.isEnabled, "An indistinguishable seat must not expose transfer or revoke.")
        let mine = app.buttons["membership.seats.manage.self"]
        revealMembership(mine)
        XCTAssertTrue(mine.label.contains("Casey Lee") && mine.label.contains("you"), mine.label)
        captureMembership("Matching adult names")
        mine.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let safe = app.buttons["Transfer to Blair Chen"]
        XCTAssertTrue(safe.waitForExistence(timeout: 5) && safe.isEnabled)
        let ambiguous = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS[c] %@", "Transfer to", "Ana")).firstMatch
        XCTAssertFalse(ambiguous.exists && ambiguous.isEnabled)
        safe.tap()
        membershipTap("seats.cancel")
        XCTAssertTrue(app.buttons["membership.seats.confirm"].waitForNonExistence(timeout: 5))
        finishMembership("continue", expecting: ["writes=0", "access=true", "manages=true"])
    }

    func testPayerReviewsAndTransfersOwnPlanningSeatWithoutMovingBilling() {
        openMembership("transfer")
        reviewOwnSeatTransfer()
        membershipTap("seats.cancel")
        XCTAssertTrue(app.buttons["membership.seats.confirm"].waitForNonExistence(timeout: 5))
        reviewOwnSeatTransfer()
        membershipTap("seats.confirm")
        checkTransferredSeat()
        finishMembership("free", expecting: ["writes=1", "access=false", "manages=true"])
    }

    func testDroppedSeatWriteAndUnavailableReadRequireExplicitRecheckWithoutResending() {
        openMembership("dropped")
        reviewOwnSeatTransfer()
        membershipTap("seats.confirm")
        let retry = app.buttons["membership.seats.retry"]
        revealMembership(retry)
        let mine = app.buttons["membership.seats.manage.self"]
        XCTAssertFalse(mine.exists && mine.isEnabled)
        XCTAssertFalse(app.buttons["membership.seats.confirm"].exists)
        captureMembership("Seat change response lost and first read unavailable")
        retry.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        checkTransferredSeat()
        XCTAssertFalse(retry.exists)
        finishMembership("free", expecting: ["writes=1", "postReads=2", "postRosters=1", "access=false", "manages=true"])
    }

    private func openMembership(_ scenario: String, spanish: Bool = false, largest: Bool = false, dinners: Bool = false) {
        app.launchArguments = ["--ui-testing", "--membership-fixture", scenario,
                               "-AppleLanguages", spanish ? "(es-MX)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if dinners { app.launchArguments.append("--membership-dinners") }
        if largest { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        let ready = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["membership.free", "membership.continue"])).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 20), "Missing signed-in membership for \(scenario)")
    }

    private func membershipElement(_ suffix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "membership." + suffix).firstMatch
    }

    private func revealMembership(_ target: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard target.waitForExistence(timeout: 8) else {
            return XCTFail("Missing membership control: \(target)", file: file, line: line)
        }
        // Hittability can include a sliver behind the pinned exit. Measure the
        // navigation bar and both types of pinned action in one accessibility tree.
        let exits: Set<String> = ["membership.free", "membership.continue", "membership.seats.cancel"]
        let pinned = exits.contains(target.identifier)
        for _ in 0..<24 {
            guard let tree = try? app.snapshot() else {
                return XCTFail("Could not measure the membership viewport", file: file, line: line)
            }
            let bounds = tree.frame
            var top = bounds.minY, bottom = bounds.maxY
            var elements = [tree]
            while let element = elements.popLast() {
                let frame = element.frame
                if !frame.isEmpty && frame.intersects(bounds) {
                    if element.elementType == .navigationBar { top = max(top, frame.maxY) }
                    if !pinned && exits.contains(element.identifier) { bottom = min(bottom, frame.minY - 8) }
                }
                elements.append(contentsOf: element.children)
            }
            let area = CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top))
            let frame = target.frame
            guard area.height > 44, !frame.isEmpty else {
                return XCTFail("Invalid membership geometry for \(target): \(frame) in \(area)", file: file, line: line)
            }
            // An AX5 explanation can be taller than the screen. In that case
            // require its central line to be visible. Controls must fit in full.
            let required = frame.height > area.height && target.elementType != .button
                ? CGRect(x: frame.minX, y: frame.midY - 22, width: frame.width, height: 44) : frame
            if area.contains(required), target.isHittable { return }
            guard !pinned else {
                return XCTFail("Pinned membership action obscured: \(frame) in \(area)", file: file, line: line)
            }
            let offset = frame.midY - area.midY
            let distance = min(area.height * 0.60, max(32, abs(offset)))
            let delta = offset > 0 ? distance / 2 : -distance / 2
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: area.midY + delta - bounds.minY))
            let end = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: area.midY - delta - bounds.minY))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTFail("Membership control outside the visible page: \(target) at \(target.frame)", file: file, line: line)
    }

    private func assertRestoreVisible(_ result: XCUIElement, footer: String = "free",
                                      file: StaticString = #filePath, line: UInt = #line) {
        let visible = NSPredicate { _, _ in
            guard result.exists, result.isHittable else { return false }
            let top = self.app.navigationBars.firstMatch.frame.maxY
            let action = self.app.buttons["membership." + footer]
            guard action.exists else { return false }
            let bottom = action.frame.minY
            return result.frame.minY >= top && result.frame.maxY <= bottom
        }
        let appeared = XCTNSPredicateExpectation(predicate: visible, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 8), .completed,
                       "Restore feedback should be visible without scrolling", file: file, line: line)
    }

    private func membershipTap(_ suffix: String) {
        let button = app.buttons["membership." + suffix]
        revealMembership(button)
        XCTAssertTrue(button.isEnabled, suffix)
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func reviewOwnSeatTransfer() {
        membershipTap("seats.manage.self")
        let recipient = app.buttons["Transfer to Blair Chen"]
        XCTAssertTrue(recipient.waitForExistence(timeout: 5))
        recipient.tap()
        revealMembership(app.buttons["membership.seats.confirm"])
        for (person, effect) in [("Casey Lee", "lose access"), ("Blair Chen", "gain access")] {
            let label = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", person, effect)
            XCTAssertTrue(app.descendants(matching: .any).matching(label).firstMatch.exists, person)
        }
        captureMembership("Review both sides of a planning seat transfer")
    }

    private func checkTransferredSeat() {
        let status = membershipElement("seats.reviewStatus")
        XCTAssertTrue(status.wait(for: \.label, toEqual: "Planning access updated.", timeout: 8))
        revealMembership(status)
        XCTAssertFalse(app.buttons["membership.seats.manage.self"].exists)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        XCTAssertTrue(app.buttons["membership.manage"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Blair Chen")).firstMatch.exists)
        captureMembership("Verified transfer with billing retained")
    }

    private func finishMembership(_ exit: String, expecting counters: [String]) {
        membershipTap(exit)
        let result = app.staticTexts["membership.fixture.result"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        let report = result.label
        let values = Set(report.split(separator: " ").map(String.init))
        for expected in ["unexpected=0"] + counters {
            XCTAssertTrue(values.contains(expected), "Missing \(expected) in \(report)")
        }
    }

    private func captureMembership(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(fresh: Bool, expired: Bool = false) {
        app.launchArguments = ["--ui-testing", "--paid-pickup-recovery", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if fresh { app.launchArguments += ["--reset-test-workspace", "--seed-private-recovery"] }
        if expired { app.launchArguments.append("--expired-recovery-seat") }
        app.launch()
        XCTAssertTrue(app.buttons["Repair a meal"].waitForExistence(timeout: 20))
    }

    private func tap(_ target: XCUIElement) {
        show(target)
        target.tap()
    }
    private func confirm(_ label: String) {
        let toggle = app.switches[label]
        show(toggle)
        if toggle.value as? String == "0" {
            let nativeSwitch = toggle.switches.firstMatch
            let control = nativeSwitch.exists ? nativeSwitch : toggle
            show(control, within: app.frame)
            control.tap()
        }
        XCTAssertEqual(toggle.value as? String, "1")
    }
    private func show(_ target: XCUIElement, down: Bool = true, within viewport: CGRect? = nil,
                      file: StaticString = #filePath, line: UInt = #line) {
        let surface = app.collectionViews.firstMatch
        func ready() -> Bool {
            target.exists && target.isHittable && (viewport?.contains(target.frame) ?? true)
        }
        for index in 0..<24 {
            if ready() { return }
            guard surface.exists else { break }
            let below: Bool
            if let viewport, target.exists { below = target.frame.midY > viewport.midY }
            else { below = (index < 14) == down }
            if below { surface.swipeUp() } else { surface.swipeDown() }
        }
        XCTAssertTrue(ready(), "Missing control: \(target)", file: file, line: line)
    }
}
#endif
