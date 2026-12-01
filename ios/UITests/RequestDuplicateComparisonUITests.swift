#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

@MainActor final class RequestDuplicateComparisonUITests: XCTestCase {
    private var app: XCUIApplication!
    private var expectsDecisionSheet = false
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier:"dev.roominthecart.app.debug")
        expectsDecisionSheet = false
    }
    override func tearDownWithError() throws {
        capture(testRun?.failureCount ?? 0 > 0 ? "S23-duplicate-comparison-failure" : "S23-duplicate-comparison-completed")
        app.terminate()
    }
    func testAssignedShopperCanReportThenBlockOnlyTheOtherAuthorsRequest() {
        launch(language: "en", locale: "en_US")
        XCTAssertFalse(app.buttons["safety.open"].exists)
        app.terminate()
        launch(language: "en", locale: "en_US", extraArguments: ["--s23-shopper-request-safety"])
        let sam = app.buttons["household.request.a4444444-4444-4444-8444-444444444441"]
        let own = app.buttons["household.request.a4444444-4444-4444-8444-444444444442"]
        reveal(sam)
        XCTAssertEqual(app.buttons.matching(identifier: "safety.open").count, 1)
        XCTAssertEqual(app.buttons["safety.open"].label, "Report or block")
        tap(app.buttons["safety.open"])
        let send = app.buttons["safety.confirm"]
        XCTAssertFalse(send.isEnabled)
        tap(element("safety.reason"))
        tap(element("Another reason"))
        XCTAssertFalse(element("safety.excerpt").exists)
        tap(send)
        XCTAssertTrue(app.staticTexts["Your private report was received."].waitForExistence(timeout: 10))
        tap(app.buttons["Block sender"])
        tap(send)
        let blocked = element("safety.status")
        let expected = "This sender’s shared messages are blocked from your view."
        let confirmation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected),
                                                     object: blocked)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmation], timeout: 10), .completed)
        tap(app.buttons["Close"])
        XCTAssertTrue(sam.waitForNonExistence(timeout: 10))
        reveal(own)
        XCTAssertFalse(app.buttons["safety.open"].exists)
        XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: 0")
    }

    func testSameItemReviewsAnUnboundMealAndHandlesOnlyTheSelectedRequest() {
        launch(language:"en",locale:"en_US",meal:true)
        openRequest(element("household.request.a4444444-4444-4444-8444-444444444441"),step:"unbound-meal")
        tap(app.buttons["Check planned meal needs"])
        tap(app.buttons["household.duplicates.sameMeal.b0000000-0000-4000-8000-000000000000"])
        assertVisible("Breakfast")
        assertVisible("1 bowl")
        assertVisible("Mark only this request as handled.",contains:true)
        tap(app.buttons["household.decision.apply"])
        XCTAssertTrue(cancelButton.waitForNonExistence(timeout:10))
        expectsDecisionSheet = false
        XCTAssertEqual(element("household.request.outcome.a4444444-4444-4444-8444-444444444441").label, "Handled")
        XCTAssertEqual(element("fixture.s23.commands").label,"Fixture applied decisions: 1")
        XCTAssertEqual(element("fixture.s23.lines").label,"Fixture saved lines: 1")
    }

    func testShopperReviewsTwoUnaddedRequestsAndUndoesThePairFromTheOtherRequest() {
        launch(language: "en", locale: "en_US", extraArguments: ["--s23-request-pair"])
        let sam = "a4444444-4444-4444-8444-444444444441"
        let lee = "a4444444-4444-4444-8444-444444444443"
        func open(_ id: String) {
            openRequest(app.buttons["household.request." + id], step: id == sam ? "Sam-pair" : "Lee-pair")
        }
        func apply() {
            tap(app.buttons["household.decision.apply"])
            XCTAssertTrue(cancelButton.waitForNonExistence(timeout: 10))
            expectsDecisionSheet = false
        }
        func assertOpenRequests(commands: Int) {
            XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: " + String(commands))
            XCTAssertEqual(element("fixture.s23.lines").label, "Fixture saved lines: 0")
            for id in [sam, lee] {
                let outcome = app.staticTexts["household.request.outcome." + id]
                reveal(outcome)
                XCTAssertEqual(outcome.label, "Received, waiting for review")
            }
        }

        open(sam)
        tap(app.buttons["household.duplicates.pair.additional." + lee])
        assertVisible("Both requests stay open.", contains: true)
        closeDecision()
        assertOpenRequests(commands: 0)
        open(sam)
        tap(app.buttons["household.duplicates.pair.same." + lee])
        assertVisible("Both requests stay open.", contains: true)
        apply()
        assertOpenRequests(commands: 1)
        open(lee)
        assertComparisonValue("amount", request: "sam", value: "1 box for breakfasts")
        assertComparisonValue("amount", request: "lee", value: "2 boxes for the school snack drive")
        tap(app.buttons["household.duplicates.pair.undo." + sam])
        apply()
        assertOpenRequests(commands: 2)
        open(lee)
        reveal(app.buttons["household.duplicates.pair.same." + sam])
        reveal(app.buttons["household.duplicates.pair.additional." + sam])
        closeDecision()
    }

    func testOlderServerShowsOtherOpenRequestWithoutPairActions() {
        launch(language: "en", locale: "en_US", extraArguments: ["--s23-request-pair", "--s23-older-server"])
        let lee = "a4444444-4444-4444-8444-444444444443"
        openRequest(app.buttons["household.request.a4444444-4444-4444-8444-444444444441"], step: "legacy-pair")
        assertComparisonValue("amount", request: "lee", value: "2 boxes for the school snack drive")
        for action in ["same", "additional", "undo"] {
            XCTAssertFalse(app.buttons["household.duplicates.pair." + action + "." + lee].exists)
        }
        closeDecision()
        XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: 0")
    }

    func testSplitPageComparisonPreservesBothUsesAndCancelHasNoWriteThenDecidesOnlySam() {
        launch(language:"en",locale:"en_US")
        let sam = element("household.request.a4444444-4444-4444-8444-444444444441")
        openRequest(sam,step:"Sam-page-one")
        assertVisible("No matching name among the loaded requests yet. Other requests have not been checked.")
        XCTAssertFalse(app.staticTexts["2 boxes for the school snack drive"].exists)
        capture("S23-page-one-before-check-more")
        tap(app.buttons["household.duplicates.loadMore"])
        capture("S23-page-two-loaded-in-same-decision-sheet")
        assertComparisonValue("selection",request:"sam",value:"Deciding this request")
        assertComparisonValue("author",request:"sam",value:"Sam",contains:true)
        assertComparisonValue("amount",request:"sam",value:"1 box for breakfasts")
        assertComparisonValue("author",request:"lee",value:"Lee",contains:true)
        assertComparisonValue("amount",request:"lee",value:"2 boxes for the school snack drive")
        assertComparisonValue("outcome",request:"pat",value:"Handled",contains:true)
        capture("S23-original-authors-uses-and-separate-outcomes")
        closeDecision()
        XCTAssertEqual(element("fixture.s23.commands").label,"Fixture applied decisions: 0")
        XCTAssertEqual(element("fixture.s23.lines").label,"Fixture saved lines: 1")
        XCTAssertEqual(element("fixture.s23.loaded").label,"Fixture loaded requests: 4")
        openRequest(sam,step:"Sam-before-individual-decision")
        tap(element("household.decision.review"))
        let apply = element("household.decision.apply")
        tap(apply)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                object: cancelButton)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 10), .completed)
        expectsDecisionSheet = false
        let outcome = element("household.request.outcome.a4444444-4444-4444-8444-444444444441")
        XCTAssertTrue(sam.exists && sam.isHittable)
        XCTAssertTrue(outcome.exists && outcome.isHittable)
        XCTAssertEqual(outcome.label, "Saved for next shop")
        XCTAssertEqual(element("fixture.s23.commands").label,"Fixture applied decisions: 1")
        XCTAssertEqual(element("fixture.s23.lines").label,"Fixture saved lines: 1")
        tap(app.buttons["Load more requests"])
        let lee = element("household.request.a4444444-4444-4444-8444-444444444443")
        openRequest(lee,step:"Lee-after-Sam-outcome")
        assertComparisonValue("outcome",request:"sam",value:"Saved for next shop",contains:true)
        assertComparisonValue("selection",request:"lee",value:"Deciding this request")
        assertComparisonValue("author",request:"lee",value:"Lee",contains:true)
        assertComparisonValue("amount",request:"lee",value:"2 boxes for the school snack drive")
        assertComparisonValue("outcome",request:"lee",value:"Received, waiting for review",contains:true)
        capture("S23-one-decision-keeps-other-request-pending")
    }
    func testConfirmedLaterPageDecisionReturnsToSameLeeOutcomeWithoutScrolling() {
        launch(language: "en", locale: "en_US")
        let loadedFirstPage = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Fixture loaded requests: 2"),
            object: element("fixture.s23.loaded"))
        XCTAssertEqual(XCTWaiter.wait(for: [loadedFirstPage], timeout: 5), .completed)
        tap(app.buttons["Load more requests"])
        XCTAssertEqual(element("fixture.s23.loaded").label, "Fixture loaded requests: 4")
        let lee = app.buttons["household.request.a4444444-4444-4444-8444-444444444443"]
        XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: 0")
        openRequest(lee, step: "Lee-originally-on-page-two")
        assertComparisonValue("selection", request: "lee", value: "Deciding this request")
        assertComparisonValue("amount", request: "lee", value: "2 boxes for the school snack drive")
        tap(element("household.decision.review"))
        tap(element("household.decision.apply"))
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                object: cancelButton)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 10), .completed)
        expectsDecisionSheet = false
        let outcome = app.staticTexts["household.request.outcome.a4444444-4444-4444-8444-444444444443"]
        // No reveal, tap or scrolling after Apply may make these assertions pass.
        // Sheet disappearance can precede the inbox's onDismiss scroll/layout.
        let returnedOutcome = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            lee.exists && lee.isHittable && outcome.exists && outcome.isHittable
                && outcome.label == "Saved for next shop"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returnedOutcome], timeout: 10), .completed)
        XCTAssertTrue(lee.exists && lee.isHittable)
        XCTAssertTrue(lee.label.contains("Lee") && lee.label.contains("2 boxes for the school snack drive"))
        XCTAssertTrue(outcome.exists && outcome.isHittable)
        XCTAssertEqual(outcome.label, "Saved for next shop")
        XCTAssertEqual(app.buttons.matching(identifier: lee.identifier).count, 1)
        XCTAssertEqual(element("fixture.s23.loaded").label, "Fixture loaded requests: 4")
        XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: 1")
        XCTAssertEqual(element("fixture.s23.lines").label, "Fixture saved lines: 1")
        capture("S23-later-page-Lee-returned-to-durable-outcome-without-scroll")

        // After proving the return location, inspect the refreshed sibling outcomes.
        openRequest(lee, step: "Lee-after-own-confirmed-outcome")
        assertComparisonValue("outcome", request: "sam", value: "Received, waiting for review", contains: true)
        assertComparisonValue("outcome", request: "pat", value: "Handled", contains: true)
        assertComparisonValue("outcome", request: "lee", value: "Saved for next shop", contains: true)
        closeDecision()
        XCTAssertEqual(element("fixture.s23.commands").label, "Fixture applied decisions: 1")
        XCTAssertEqual(element("fixture.s23.lines").label, "Fixture saved lines: 1")
    }
    func testSpanishLargeTypeKeepsOriginalRequestWordsAndReadOnlyComparison() {
        launch(language:"es",locale:"es_US",largeType:true)
        let sam = element("household.request.a4444444-4444-4444-8444-444444444441")
        openRequest(sam,step:"Spanish-Sam-page-one")
        tap(app.buttons["household.duplicates.loadMore"])
        capture("S23-Spanish-page-two-loaded-in-same-decision-sheet")
        let explanation = app.staticTexts["household.duplicates.separateOutcomes"]
        reveal(explanation, initiallyForward: false)
        XCTAssertTrue(explanation.label.contains("Cada solicitante conserva un resultado por separado."))
        assertComparisonValue("selection",request:"sam",value:"Decidiendo esta solicitud")
        assertComparisonValue("author",request:"sam",value:"Sam",contains:true)
        assertComparisonValue("amountLabel",request:"sam",value:"Cantidad y uso, tal como se escribieron")
        assertComparisonValue("amount",request:"sam",value:"1 box for breakfasts")
        assertComparisonValue("author",request:"lee",value:"Lee",contains:true)
        assertComparisonValue("amount",request:"lee",value:"2 boxes for the school snack drive")
        capture("S23-Spanish-large-type-original-request-words")
        closeDecision()
        XCTAssertEqual(element("fixture.s23.commands").label,"Fixture applied decisions: 0")
        XCTAssertEqual(element("fixture.s23.lines").label,"Fixture saved lines: 1")
    }
    private func launch(language:String,locale:String,largeType:Bool=false,meal:Bool=false,extraArguments:[String]=[]) {
        app.launchArguments = ["--ui-testing","--request-duplicates-fixture","-AppleLanguages","(\(language))","-AppleLocale",locale]
        app.launchArguments += extraArguments
        if meal { app.launchArguments.append("--s23-same-meal") }
        if largeType { app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        XCTAssertTrue(element("fixture.s23.loaded").waitForExistence(timeout:20))
        capture("S23-launched-\(language)")
    }
    private func openRequest(_ request:XCUIElement,step:String) {
        // Lazy collection rows do not exist until their portion is scrolled in.
        reveal(request)
        XCTAssertTrue(request.waitForExistence(timeout:5))
        tap(request)
        let cancel = cancelButton
        XCTAssertTrue(cancel.waitForExistence(timeout:5))
        XCTAssertTrue(cancel.isHittable)
        expectsDecisionSheet = true
        capture("S23-opened-\(step)")
    }
    private func closeDecision() {
        tap(cancelButton)
        expectsDecisionSheet = false
        XCTAssertTrue(cancelButton.waitForNonExistence(timeout: 10), "Cancel must dismiss the request review")
    }
    // Cancellation is a Button. Keep disappearance checks scoped to that type
    // instead of searching every accessibility descendant after the sheet closes.
    private var cancelButton: XCUIElement { app.navigationBars.buttons.matching(identifier: "household.decision.cancel").firstMatch }
    private func element(_ id:String)->XCUIElement { app.descendants(matching:.any).matching(identifier:id).firstMatch }
    private func tap(_ target:XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable,target.debugDescription); target.tap() }
    private func assertComparisonValue(_ field:String,request:String,value:String,contains:Bool=false,initiallyForward:Bool=true) {
        let suffix: String
        switch request {
        case "sam": suffix = "1"
        case "lee": suffix = "3"
        case "pat": suffix = "4"
        default: XCTFail("Unknown fictional request identity"); return
        }
        let id = "household.duplicates.\(field).a4444444-4444-4444-8444-44444444444\(suffix)"
        let predicate = NSPredicate(format:contains ? "label CONTAINS %@" : "label == %@",value)
        // LabeledContent speaks its caption and value together. Require the
        // actual typed static-text value for this request inside the comparison,
        // rather than a same-word node in the covered inbox or request summary.
        let matches = app.staticTexts.matching(identifier:id).matching(predicate)
        let found = scanForVisibleElement(description:"\(request)-\(field)-\(value)",initiallyForward:initiallyForward) {
            matches.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        } candidate: {
            matches.allElementsBoundByIndex.last ?? matches.firstMatch
        }
        XCTAssertTrue(found,"Missing visible comparison value \(id): \(value)")
    }
    private func assertVisible(_ text:String,contains:Bool=false) {
        let predicate = NSPredicate(format:contains ? "label CONTAINS %@" : "label == %@",text)
        let matches = app.staticTexts.matching(predicate)
        let found = scanForVisibleElement(description:text) {
            matches.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
        } candidate: {
            // The covered inbox can contain the same text. Prefer the sheet's
            // last matching node, and recheck visible matches after each drag.
            matches.allElementsBoundByIndex.last ?? matches.firstMatch
        }
        XCTAssertTrue(found,"Missing visible text: \(text)")
    }
    private func reveal(_ target:XCUIElement, initiallyForward:Bool = true) {
        let description = target.exists ? target.identifier : "unmaterialized-control"
        let found = scanForVisibleElement(description:description, initiallyForward:initiallyForward) {
            target.exists && target.isHittable ? target : nil
        } candidate: {
            target
        }
        XCTAssertTrue(found,"Missing actionable UI element: \(target.debugDescription)")
    }
    private func scanForVisibleElement(description:String,initiallyForward:Bool=true,visible:()->XCUIElement?,candidate:()->XCUIElement)->Bool {
        var forward = initiallyForward
        var reversed = false
        var previousSignature = ""
        var unmoved = 0
        for attempt in 0..<48 {
            let cancel = cancelButton
            if expectsDecisionSheet && (!cancel.exists || !cancel.isHittable) {
                capture("S23-unexpected-sheet-dismissal-\(attempt)")
                XCTFail("The decision sheet disappeared while revealing \(description)")
                return false
            }
            if visible() != nil { return true }
            guard let container = activeScrollableContent() else {
                capture("S23-no-active-scroll-container")
                return false
            }
            let area = unobscuredArea(in:container)
            guard area.height >= 80, area.width >= 80 else {
                capture("S23-no-unobscured-scroll-area")
                return false
            }
            let target = candidate()
            if target.exists, !target.frame.isEmpty {
                if target.frame.maxY <= area.minY { forward = false }
                else if target.frame.minY >= area.maxY { forward = true }
            }
            guard let observation = scrollObservation(in:container,area:area) else {
                capture("S23-scroll-observation-unavailable")
                return false
            }
            let position = observation.position
            if forward && position.map({ $0 >= 100 }) == true {
                if reversed { break }
                forward = false; reversed = true
            } else if !forward && position.map({ $0 <= 0 }) == true {
                // A down-drag at the beginning of a modal list dismisses its
                // sheet. Stop at the observed boundary instead of doing that.
                break
            }
            let signature = observation.signature
            unmoved = signature == previousSignature ? unmoved + 1 : 0
            previousSignature = signature
            if unmoved >= 2 {
                if !forward || reversed { break }
                forward = false; reversed = true; unmoved = 0
            }
            if attempt == 0 || attempt % 8 == 0 { capture("S23-reveal-\(attempt)-\(description)") }
            scroll(in:area,forward:forward)
        }
        capture("S23-reveal-exhausted-\(description)")
        return false
    }
    private func activeScrollableContent()->XCUIElement? {
        let viewport = app.frame
        let cancelFrame = expectsDecisionSheet ? cancelButton.frame : nil
        for candidates in [app.collectionViews.allElementsBoundByIndex,app.tables.allElementsBoundByIndex,app.scrollViews.allElementsBoundByIndex] {
            let visible = candidates.filter { candidate in
                guard candidate.exists else { return false }
                let frame = candidate.frame.intersection(viewport)
                guard frame.width >= 80, frame.height >= 80 else { return false }
                if let cancelFrame {
                    // The sheet's form extends behind its toolbar. Exclude the
                    // inbox, which is still in the tree below the fixture counters.
                    return !cancelFrame.isEmpty && frame.minY <= cancelFrame.midY && frame.maxY > cancelFrame.maxY
                }
                return true
            }
            // A native list can contain visible rows and accept a viewport drag
            // even when XCTest cannot resolve a hit point for the list itself.
            if visible.count == 1 { return visible.first }
            if let active = visible.last(where: { $0.isHittable }) { return active }
        }
        return nil
    }
    private func unobscuredArea(in container:XCUIElement)->CGRect {
        var area = container.frame.intersection(app.frame)
        let bars = app.navigationBars.allElementsBoundByIndex.filter { $0.exists && $0.isHittable && $0.frame.intersects(area) }
        var top = max(area.minY,bars.map { $0.frame.maxY }.max() ?? area.minY)
        if expectsDecisionSheet { top = max(top,cancelButton.frame.maxY) }
        let keyboardTop = app.keyboards.allElementsBoundByIndex.filter { $0.exists }.map { $0.frame.minY }.min() ?? area.maxY
        let bottom = min(area.maxY,keyboardTop,app.frame.maxY-20)
        area = CGRect(x:area.minX+24,y:top+16,width:max(0,area.width-48),height:max(0,bottom-top-32))
        return area
    }
    private func scrollObservation(in container:XCUIElement,area:CGRect)->(position:Double?,signature:String)? {
        // These are observations, not actions. Read one fresh tree instead of
        // resolving each node's label and frame through another remote query.
        guard let snapshot = try? container.snapshot() else { return nil }
        var nodes:[XCUIElementSnapshot] = []
        var pending = Array(snapshot.children.reversed())
        while let node = pending.popLast() {
            nodes.append(node)
            pending.append(contentsOf:node.children.reversed())
        }
        var position:Double?
        for element in nodes.reversed() where element.elementType == .other {
            let label = element.label.lowercased()
            guard label.contains("vertical"),
                  label.contains("scroll") || label.contains("desplazamiento"),
                  let value = element.value as? String, value.hasSuffix("%"),
                  let percent = Double(value.dropLast().replacingOccurrences(of:",",with:".")) else { continue }
            position = percent
            break
        }
        let signature = nodes.filter {
            $0.elementType == .staticText && $0.frame.intersects(area)
        }.map { "\($0.label)@\(Int($0.frame.minY))" }.joined(separator:"|")
        return (position,signature)
    }
    private func scroll(in area:CGRect,forward:Bool) {
        let distance = min(240,area.height*0.42)
        let high = area.midY-distance/2, low = area.midY+distance/2
        let frame = app.frame
        let origin = app.coordinate(withNormalizedOffset:.zero)
        let start = origin.withOffset(CGVector(dx:area.midX-frame.minX,dy:(forward ? low : high)-frame.minY))
        let end = origin.withOffset(CGVector(dx:area.midX-frame.minX,dy:(forward ? high : low)-frame.minY))
        start.press(forDuration:0.05,thenDragTo:end)
    }
    private func capture(_ name:String) {
        let attachment = XCTAttachment(screenshot:app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let hierarchy = XCTAttachment(string:app.debugDescription)
        hierarchy.name = name + "-accessibility"; hierarchy.lifetime = .keepAlways; add(hierarchy)
    }
}
#endif
