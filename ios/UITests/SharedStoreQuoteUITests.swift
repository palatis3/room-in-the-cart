#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

/// Real fields, normal household entry, review, persistence, and shopper controls against a guarded
/// contract fixture. The companion Swift/PostgreSQL wire suite verifies the service transaction.
@MainActor final class SharedStoreQuoteUITests: XCTestCase {
    private var app: XCUIApplication!
    private var workspace = UUID().uuidString
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier:"dev.roominthecart.app.debug")
        // The iOS 17 XCTest activity logger can terminate the app during this two-store edit.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launchArguments = ["--ui-testing","--shared-store-quotes-fixture","-AppleLanguages","(en)","-AppleLocale","en_US","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryL"]
        app.launchEnvironment["RITC_QUOTES_FIXTURE_WORKSPACE"] = workspace
        app.launchEnvironment["RITC_QUOTES_FIXTURE_RESET"] = "1"
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("S27-screen-failure") }; app.terminate()
    }
    func testKnownTripUnknownBreakEvenPrivateProposalAndExplicitShopperAdoption() {
        openAdult()
        enterKnownQuotes()
        tap(element("sharedQuotes.reviewSave"))
        assertLabel("sharedQuotes.firstFacts",contains:"$38.00")
        assertLabel("sharedQuotes.secondFacts",contains:"$39.00")
        assertLabel("sharedQuotes.cashDelta",contains:"$1.00")
        capture("S27-known-checkout-trip-and-time-review")
        cancelQuoteReview()
        let reviewSave = app.buttons["sharedQuotes.reviewSave"]
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: reviewSave)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 8), .completed)
        XCTAssertTrue(scrollableArea().contains(CGPoint(x: reviewSave.frame.midX, y: reviewSave.frame.midY)),
                      "Cancel must return to the private review action in the populated editor")
        counter("saves",0); counter("proposals",0); counter("adoptions",0); counter("posts",0)
        reviewSave.tap()
        assertLabel("sharedQuotes.firstFacts",contains:"$38.00")
        assertLabel("sharedQuotes.secondFacts",contains:"$39.00")
        confirm()
        counter("saves",1); counter("proposals",0); counter("adoptions",0)

        tap(element("sharedQuotes.enter"))
        enterValue("East unknown",into:"sharedQuotes.first.label",replacing:true)
        enterValue("West unknown",into:"sharedQuotes.second.label",replacing:true)
        fill("",into:"sharedQuotes.second.tripCash",replacing:true)
        tap(element("sharedQuotes.reviewSave"))
        assertVisibleLabel("sharedQuotes.breakEven", contains: "$3.00")
        capture("S27-unknown-trip-three-dollar-break-even")
        confirm(); counter("saves",2); counter("proposals",0)
        XCTAssertTrue(pair("East unknown / West unknown").exists, "Both edited labels must survive the private save")

        let known = pair("East / West")
        reveal(known, fullyVisible: true)
        XCTAssertTrue(known.label.contains("Saved privately by you"))
        let pairID = String(known.identifier.dropFirst("sharedQuotes.pair.".count))
        XCTAssertNotNil(UUID(uuidString: pairID))
        expand(known)
        let splitHint = element("sharedQuotes.splitAccess." + pairID)
        reveal(splitHint)
        XCTAssertTrue(splitHint.label.contains("compare the full list at either store"))
        XCTAssertFalse(element("sharedQuotes.split." + pairID).exists)
        let proposeWest = app.buttons["sharedQuotes.select." + pairID + ".second"]
        reveal(proposeWest, fullyVisible: true)
        XCTAssertEqual(proposeWest.label, "Review proposing West branch")
        XCTAssertTrue(proposeWest.isEnabled)
        proposeWest.tap()
        cancelQuoteReview()
        counter("proposals",0); counter("adoptions",0)
        reveal(proposeWest, fullyVisible: true)
        proposeWest.tap()
        confirm(); counter("proposals",1); counter("adoptions",0)
        capture("S27-private-save-separated-from-explicit-proposal")

        openShopperComparison()
        XCTAssertFalse(pair("East unknown / West unknown").exists,"The shopper must not see another adult's unproposed private quote")
        let proposed = app.buttons["sharedQuotes.pair." + pairID]
        reveal(proposed, fullyVisible: true)
        XCTAssertTrue(proposed.label.contains("Proposed branch · West branch"))
        expand(proposed)
        // XCTest can report a lazy Form row hittable when only its edge meets the home indicator.
        let proposalID = "sharedQuotes.reviewProposal." + pairID + ".second"
        guard let row = visibleQuoteRow(proposalID) else { return }
        XCTAssertEqual(row.label, "Review adopting West branch")
        XCTAssertTrue(row.isEnabled)
        let proposal = app.buttons[proposalID]
        XCTAssertTrue(proposal.isHittable)
        proposal.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        guard let apply = visibleQuoteRow("sharedQuotes.confirm") else { return }
        XCTAssertEqual(apply.label, "Use West branch for this draft")
        XCTAssertFalse(apply.isEnabled,"Shopper must acknowledge exact adoption")
        counter("adoptions",0)
        capture("S27-assigned-shopper-explicit-adoption-review")
        confirm(); counter("adoptions",1)
        // Confirmation scrolls to the result at the bottom. The price warning belongs to the first section.
        let priceWarning = app.staticTexts["Prices from the former store are invalid. Review a fresh checkout quote before freezing."]
        reveal(priceWarning, searchTowardEndFirst: false)
        XCTAssertTrue(priceWarning.exists && priceWarning.isHittable)
        // Resolve the known warning directly; a partial-label predicate repeatedly
        // retried this lazy row during the hosted journey after adoption.
        let earlierRevision = app.staticTexts["Earlier revision or shopper assignment. Keep this proof; enter a fresh comparison for the current draft."]
        reveal(earlierRevision)
        XCTAssertTrue(earlierRevision.exists && earlierRevision.isHittable)
        capture("S27-adopted-draft-requires-fresh-checkout-prices")
        fixture("Freeze shared shop")
        tap(element("sharedQuotes.refresh"))
        // Refresh is below the saved proof; the frozen notice is in the first section.
        let frozenProof = app.staticTexts["This shop is frozen or placed. Saved proof is read-only; it cannot change the order."]
        reveal(frozenProof, searchTowardEndFirst: false)
        XCTAssertTrue(frozenProof.exists && frozenProof.isHittable)
        XCTAssertFalse(element("sharedQuotes.enter").exists)
        counter("adoptions",1)
        capture("S27-frozen-proof-cannot-adopt")
    }
    func testLostReplyRelaunchRestoresExactRetryWithoutDuplicatingPrivateSave() {
        openAdult(); fixture("Lose next save reply")
        enterKnownQuotes(); tap(element("sharedQuotes.reviewSave")); confirm()
        counter("saves",1); counter("posts",1)
        XCTAssertTrue(element("sharedQuotes.retry").waitForExistence(timeout:10))
        capture("S27-lost-reply-preserves-exact-retry")
        app.terminate(); app.launchEnvironment["RITC_QUOTES_FIXTURE_RESET"] = "0"; app.launch()
        openComparison()
        XCTAssertTrue(element("sharedQuotes.retry").waitForExistence(timeout:20))
        tap(element("sharedQuotes.retry"))
        counter("saves",1); counter("posts",2)
        XCTAssertFalse(element("sharedQuotes.retry").exists)
        capture("S27-relaunched-exact-retry-applies-once")
    }
    func testStaleReviewedSaveCannotBeRebasedAndLockedShopHasNoNewComparisonAction() {
        openAdult(); enterKnownQuotes(); tap(element("sharedQuotes.reviewSave"))
        fixture("Advance shared revision"); confirm()
        counter("saves",0); counter("adoptions",0)
        assertText("Changed revisions need a new review")
        capture("S27-stale-action-preserved-without-rebase")
        XCTAssertTrue(element("sharedQuotes.retry").exists)
        tap(app.buttons["Refresh and clear local retry"])
        // The first tap opens a confirmation dialog. Resolve its action in
        // that current state, without scrolling or retaining an indexed match.
        let dialog = app.sheets.containing(.staticText,identifier:"Clear local retry?").firstMatch
        XCTAssertTrue(dialog.waitForExistence(timeout:8),app.debugDescription)
        XCTAssertTrue(dialog.staticTexts["Clearing cannot undo a comparison, proposal, grant, or store adoption already received. Review the refreshed household result."].exists)
        let clearRetry = dialog.buttons["Refresh and clear local retry"]
        XCTAssertTrue(clearRetry.exists && clearRetry.isHittable)
        capture("S27-confirm-exact-local-retry-clear")
        clearRetry.tap()
        let cleared = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND label == %@","Local retry cleared after refreshing. A change already received by the household is preserved."),object:element("sharedQuotes.notice"))
        XCTAssertEqual(XCTWaiter.wait(for:[cleared],timeout:12),.completed)
        XCTAssertFalse(element("sharedQuotes.retry").exists)
        XCTAssertFalse(app.buttons["Refresh and clear local retry"].exists)
        XCTAssertTrue(element("sharedQuotes.enter").waitForExistence(timeout:8))
        XCTAssertTrue(element("sharedQuotes.enter").isEnabled)
        counter("saves",0); counter("proposals",0); counter("adoptions",0)
        capture("S27-local-retry-cleared-without-shared-write")
        fixture("Freeze shared shop"); tap(element("sharedQuotes.refresh"))
        assertText("Saved proof is read-only")
        XCTAssertFalse(element("sharedQuotes.enter").exists)
        counter("saves",0)
        counter("proposals",0); counter("adoptions",0)
        // Freeze republishes the fixture counters, including the rejected
        // stale POST. Clearing the retry must not send another command.
        counter("posts",1)
    }
    func testSpanishLargestTextKeepsRealQuoteEntryDiscoverable() {
        app.launchArguments = ["--ui-testing","--shared-store-quotes-fixture","-AppleLanguages","(es)","-AppleLocale","es_US","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]
        openAdult(); tap(element("sharedQuotes.enter"))
        fill("Tienda del barrio",into:"sharedQuotes.first.label")
        fill("Sucursal del barrio",into:"sharedQuotes.first.branch")
        reveal(element("sharedQuotes.first.source"))
        XCTAssertTrue(element("sharedQuotes.first.source").exists)
        capture("S27-spanish-largest-text-native-fields")
        counter("saves",0); counter("proposals",0); counter("adoptions",0)
    }
    func testFilledFinancialFieldsRetainVisibleMeaningAndGrantActionNamesAdult() {
        openAdult(); tap(element("sharedQuotes.enter"))
        // Enter the source and subtotal together, as in the two-store flow.
        // Focusing the low subtotal row with a cold keyboard can leave it
        // unfocused while the form moves to make room for the number pad.
        enterValue("Entered retailer checkout", into: "sharedQuotes.first.source")
        inputMeaning("38.00", id:"sharedQuotes.first.itemSubtotal", title:"Items before fees and discounts in USD, optional")
        inputMeaning("38.00", id:"sharedQuotes.first.total", title:"Whole checkout total in USD, optional")
        capture("S27-filled-subtotal-checkout-persistent-labels")
        inputMeaning("4.00", id:"sharedQuotes.first.tripCash", title:"Incremental trip cash in USD, optional")
        inputMeaning("18", id:"sharedQuotes.first.extraMinutes", title:"Extra minutes, optional")
        inputMeaning("40.00", id:"sharedQuotes.first.cap", title:"Applicable cap in USD, optional")
        capture("S27-filled-trip-time-cap-persistent-labels")
        enableSwitch("sharedQuotes.first.eligibility")
        tap(element("sharedQuotes.refresh"))
        tap(element("sharedQuotes.enter"))
        let cap = app.textFields["sharedQuotes.first.cap"]
        reveal(cap)
        assertFieldValue(cap, text: "")
        let eligibility = app.switches["sharedQuotes.first.eligibility"].firstMatch
        reveal(eligibility)
        XCTAssertEqual(eligibility.value as? String, "0", "Fresh quotes need their own eligibility review")
        counter("saves",0); counter("proposals",0); counter("adoptions",0)
        openShopperComparison()
        let named = element("sharedQuotes.grant.33333333-3333-4333-8333-333333333333")
        reveal(named)
        XCTAssertEqual(named.label,"Review revoking budget access from Second adult")
        capture("S27-named-adult-budget-grant-accessibility-label")
    }
    private func inputMeaning(_ value: String, id: String, title: String) {
        fill(value,into:id)
        let label = app.staticTexts.matching(identifier:title).firstMatch
        reveal(label)
        XCTAssertTrue(label.isHittable,title)
        XCTAssertEqual(app.textFields.matching(identifier:id).firstMatch.value as? String,value)
    }
    private func openAdult() { app.launch(); openComparison() }
    private func openShopperComparison() {
        if #unavailable(iOS 18) {
            // On this runtime the adult's quote is a scoped sheet above Household.
            let close = app.buttons["sharedQuotes.close"]
            XCTAssertTrue(close.isHittable)
            close.tap()
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: close)
            XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 6), .completed)
        }
        let memberSwitch = app.buttons["fixture.s27.switch"]
        XCTAssertEqual(memberSwitch.label, "Use shopper")
        tap(memberSwitch)
        openComparison()
    }

    private func openComparison() {
        let link = app.buttons["sharedShop.storeQuotes"]
        reveal(link, fullyVisible: true)
        link.tap()
        let ready = app.descendants(matching:.any).matching(NSPredicate(format:"identifier IN %@",["sharedQuotes.scope","sharedQuotes.retry"])).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout:15))
    }
    private func enterKnownQuotes() {
        tap(element("sharedQuotes.enter"))
        enter(prefix:"sharedQuotes.first.",label:"East",checkout:"38.00",trip:"0",minutes:"0")
        enableSwitch("sharedQuotes.first.eligibility")
        enter(prefix:"sharedQuotes.second.",label:"West",checkout:"35.00",trip:"4.00",minutes:"18")
        enableSwitch("sharedQuotes.second.eligibility")
    }
    private func enter(prefix: String, label: String, checkout: String, trip: String, minutes: String) {
        // Move focus directly between quote fields, then dismiss the keyboard
        // before reviewing the assumptions for this store.
        enterValue(label,into:prefix+"label")
        enterValue(label+" store",into:prefix+"storeID")
        enterValue(label+" branch",into:prefix+"branch")
        enterValue("Entered retailer checkout",into:prefix+"source")
        enterValue(checkout,into:prefix+"itemSubtotal")
        // Read the checkout value after Done while its row is still on screen.
        // The assumptions follow it in the form, before the separate trip inputs.
        fill(checkout,into:prefix+"total")
        enableSwitch(prefix+"allChargesIncluded")
        enableSwitch(prefix+"quantitiesMatched")
        enableSwitch(prefix+"singleStore")
        tap(element(prefix+"purchaseMinimum")); tap(app.buttons["No purchase minimum"])
        tap(element(prefix+"availability")); tap(app.buttons["Reviewed available"])
        enterValue(trip,into:prefix+"tripCash")
        fill(minutes,into:prefix+"extraMinutes")
    }
    private func cancelQuoteReview() {
        let cancel = app.buttons["sharedQuotes.cancelReview"]
        reveal(cancel, fullyVisible: true)
        XCTAssertEqual(cancel.label, "Cancel")
        cancel.tap()
    }
    private func confirm() {
        let confirmID = "sharedQuotes.confirm"
        let acknowledgmentID = "sharedQuotes.acknowledged"
        guard let initial = visibleQuoteRow(confirmID) else { return }
        XCTAssertFalse(initial.isEnabled)
        guard let acknowledgment = visibleQuoteRow(acknowledgmentID) else { return }
        XCTAssertFalse(acknowledgment.isSelected)
        let acknowledgmentButton = app.buttons[acknowledgmentID]
        XCTAssertTrue(acknowledgmentButton.isHittable)
        acknowledgmentButton.tap()
        guard let selected = visibleQuoteRow(acknowledgmentID) else { return }
        XCTAssertTrue(selected.isSelected)
        guard let reviewed = visibleQuoteRow(confirmID) else { return }
        XCTAssertTrue(reviewed.isEnabled)
        let confirmButton = app.buttons[confirmID]
        XCTAssertTrue(confirmButton.isHittable)
        confirmButton.tap()
    }
    private func fixture(_ label: String) { tap(element("fixture.s27.showControls")); tap(app.buttons[label]) }
    private func counter(_ id: String, _ n: Int) {
        let label = id == "saves" ? "Saves":id == "proposals" ? "Proposals":id == "adoptions" ? "Adoptions":"POSTs"
        let expectation = XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == true AND label == %@","\(label): \(n)"),object:element("fixture.s27."+id))
        XCTAssertEqual(XCTWaiter.wait(for:[expectation],timeout:12),.completed)
    }
    private func expand(_ header: XCUIElement) {
        XCTAssertEqual(header.value as? String, "Collapsed")
        header.tap()
        let pending = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"), object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [pending], timeout: 6), .completed)
    }
    private func pair(_ names: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", "sharedQuotes.pair.", names)).firstMatch
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching:.any).matching(identifier:id).firstMatch }
    private func tap(_ target: XCUIElement) { reveal(target); XCTAssertTrue(target.isHittable,target.debugDescription); target.tap() }
    private func enableSwitch(_ id: String) {
        for attempt in 0..<30 {
            // A review transition can remove a lazy Form row between live
            // exists/frame queries. Locate the switch and its viewport in one tree.
            guard let snapshot = try? app.snapshot() else {
                XCTFail("Could not snapshot the app while revealing switch: "+id)
                return
            }
            let area = scrollableArea(snapshot:snapshot)
            var elements = [snapshot]
            var matches: [XCUIElementSnapshot] = []
            while let element = elements.popLast() {
                if element.elementType == .switch && element.identifier == id { matches.append(element) }
                elements.append(contentsOf:element.children)
            }
            guard matches.count <= 1 else {
                XCTFail("Ambiguous switch identifier: "+id)
                return
            }
            if let match = matches.first, !match.frame.isEmpty {
                let point = CGPoint(x:match.frame.minX+match.frame.width*0.92,y:match.frame.midY)
                if match.frame.minY >= area.minY && match.frame.maxY <= area.maxY && area.contains(point) {
                    // Resolve the current editable control only after its snapshot
                    // tap point is visible, then verify the actual touch coordinate.
                    let target = app.switches.matching(identifier:id).firstMatch
                    XCTAssertEqual(target.switches.count,1,"Expected one native switch inside the quote row: "+id)
                    let control = target.switches.firstMatch
                    // Use the visible native off-position thumb, as in Records,
                    // and require both the native control and owning row to agree.
                    let coordinate = control.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.5))
                    let currentPoint = coordinate.screenPoint
                    if !area.contains(currentPoint) {
                        scrollContent(upward:currentPoint.y > area.midY,area:area)
                        continue
                    }
                    guard target.isEnabled && target.isHittable && control.isEnabled && control.isHittable else {
                        XCTFail("Visible switch must be editable and hittable: "+id)
                        return
                    }
                    if control.value as? String == "0" { coordinate.tap() }
                    XCTAssertEqual(control.value as? String,"1",id)
                    XCTAssertEqual(target.value as? String,"1",id)
                    return
                }
                let upward = point.y > area.midY
                let overflow = upward ? match.frame.maxY - area.maxY : area.minY - match.frame.minY
                scrollContent(upward:upward,area:area,distance:overflow > 0 ? max(24,overflow+16) : nil)
            } else {
                scrollContent(upward:(attempt / 6) % 2 == 0,area:area)
            }
        }
        XCTFail("No visible switch tap point after 30 reveal attempts: "+id)
    }
    private func enterValue(_ text: String, into id: String, replacing: Bool = false) {
        let field = app.textFields.matching(identifier:id).firstMatch
        // Adjacent-field focus can reposition the keyboard and Form. Locate the
        // complete field and its unobscured viewport in the same snapshot.
        guard let row = visibleQuoteRow(id, forEditing: true) else { return }
        XCTAssertEqual(row.elementType, .textField)
        // Focusing the preceding field can finish moving the form after the
        // snapshot. Scroll the actual field clear of the keyboard before tapping.
        if !field.isHittable { reveal(field, fullyVisible: true) }
        XCTAssertTrue(field.isHittable, "The visible quote field must be hittable: " + id)
        field.tap()
        dismissBilingualKeyboardCardIfPresent()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout:5), "Show the keyboard for \(id)")
        // Targeted typing requires this field to have keyboard focus.
        if replacing, let old = field.value as? String, !old.isEmpty, old != field.placeholderValue {
            field.typeText(String(repeating:XCUIKeyboardKey.delete.rawValue,count:old.count))
            assertFieldValue(field,text:"")
        }
        if !text.isEmpty { field.typeText(text) }
        dismissBilingualKeyboardCardIfPresent()
        assertFieldValue(app.textFields.matching(identifier:id).firstMatch,text:text)
    }
    private func fill(_ text: String, into id: String, replacing: Bool = false) {
        enterValue(text,into:id,replacing:replacing)
        let title = app.launchArguments.contains("es_US") ? "Listo" : "Done"
        let done = app.otherElements["sharedQuotes.keyboardBar"].buttons[title]
        guard done.waitForExistence(timeout: 5), done.isHittable else {
            return XCTFail("Done must be reachable from \(id)")
        }
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: title, timeout: 5),
                      "End editing before reviewing \(id)")
        XCTAssertFalse(done.exists, "The quote editor must release its Done row")
        assertFieldValue(app.textFields.matching(identifier:id).firstMatch,text:text)
    }
    private func assertFieldValue(_ field: XCUIElement, text: String) {
        guard let value = field.value as? String else {
            XCTFail("The input must expose its value: \(field.identifier)")
            return
        }
        if text.isEmpty {
            XCTAssertTrue(value == "" || value == field.placeholderValue,"The input must be empty: \(field.identifier)")
        } else {
            XCTAssertEqual(value,text,"The input must retain the exact entered value: \(field.identifier)")
        }
    }
    private func dismissBilingualKeyboardCardIfPresent() {
        let title = app.staticTexts["Type español e inglés"]
        // Spanish keyboard setup can present the bilingual card asynchronously.
        // The English journey only needs to handle the card when it is visible.
        let present = app.launchArguments.contains("es_US") ? title.waitForExistence(timeout: 2) : title.exists
        guard present else {
            XCTContext.runActivity(named: "Bilingual keyboard onboarding absent") { _ in }
            return
        }
        // This is the observed iOS keyboard onboarding card, not an arbitrary
        // Continue button or a product consent dialog.
        XCTAssertTrue(app.staticTexts["Type both languages on the same keyboard. Customize in Settings."].exists)
        let next = app.buttons["Continue"]
        XCTAssertTrue(next.exists && next.isHittable)
        XCTContext.runActivity(named: "Dismiss the identified bilingual keyboard onboarding card") { _ in
            capture("Bilingual-keyboard-card-before-dismissal")
            next.tap()
            // Use the native disappearance wait for this keyboard transition.
            // Keep the exact title-absence requirement and its original deadline.
            XCTAssertTrue(title.waitForNonExistence(timeout: 5), "The identified keyboard onboarding card must dismiss")
            capture("Bilingual-keyboard-card-dismissed")
        }
    }
    // Lazy form rows can disappear between exists/isHittable/frame queries. Locate this
    // row and its viewport in the same snapshot before reading its state.
    private func visibleQuoteRow(_ id: String, forEditing: Bool = false) -> XCUIElementSnapshot? {
        var previousFieldFrame: CGRect?
        for attempt in 0..<30 {
            let snapshot: XCUIElementSnapshot
            do { snapshot = try app.snapshot() }
            catch { XCTFail("Unable to inspect the current quote review: \(error)"); return nil }
            let area = scrollableArea(snapshot: snapshot)
            var pending = snapshot.children
            var matches: [XCUIElementSnapshot] = []
            while let node = pending.popLast() {
                if node.identifier == id { matches.append(node) }
                pending.append(contentsOf: node.children)
            }
            guard matches.count <= 1 else { XCTFail("Ambiguous quote result: " + id); return nil }
            let target = matches.first
            if let target, !target.frame.isEmpty,
               target.frame.minY >= area.minY, target.frame.maxY <= area.maxY,
               target.frame.minX >= snapshot.frame.minX, target.frame.maxX <= snapshot.frame.maxX {
                // A visible cell may still be decelerating. The first tap must
                // focus the field, not just stop a moving form.
                if !forEditing || previousFieldFrame == target.frame { return target }
                previousFieldFrame = target.frame
                continue
            }
            previousFieldFrame = nil
            let up: Bool
            if let target, !target.frame.isEmpty { up = target.frame.midY > area.midY }
            else { up = (attempt / 6) % 2 == 0 }
            if forEditing {
                app.scrollForm(in: area, upward: up, besideFields: true)
            } else {
                scrollContent(upward: up, area: area)
            }
        }
        XCTFail("Could not display the complete quote row: " + id)
        return nil
    }
    private func assertVisibleLabel(_ id: String, contains text: String) {
        guard let row = visibleQuoteRow(id) else { return }
        XCTAssertTrue(row.label.contains(text), row.label)
        XCTAssertTrue(element(id).isHittable, "Quote result must be visible and hittable: " + id)
    }
    private func assertLabel(_ id: String, contains text: String) { let target = element(id); reveal(target); XCTAssertTrue(target.label.contains(text),target.label) }
    private func assertText(_ text: String) {
        let target = app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@",text)).firstMatch
        reveal(target); XCTAssertTrue(target.exists && target.isHittable,"Missing visible text: "+text)
    }
    private func reveal(_ target: XCUIElement, fullyVisible: Bool = false, searchTowardEndFirst: Bool = true) {
        for attempt in 0..<30 {
            let exists = target.exists
            let hittable = exists && target.isHittable
            if hittable && !fullyVisible { return }
            let area = scrollableArea()
            let frame = exists ? target.frame : .zero
            if hittable && frame.minY >= area.minY && frame.maxY <= area.maxY { return }
            let up: Bool
            if exists && !frame.isEmpty { up = frame.midY > area.midY }
            else { up = (attempt / 6).isMultiple(of: 2) ? searchTowardEndFirst : !searchTowardEndFirst }
            // A large drag can dismiss the keyboard and carry a nearby field
            // out of the lazy Form, triggering a long search in both directions.
            let overflow = up ? frame.maxY - area.maxY : area.minY - frame.minY
            let distance = exists && !frame.isEmpty && overflow > 0 ? max(24,overflow+16) : nil
            scrollContent(upward:up,area:area,distance:distance)
        }
        let exists = target.exists
        let hittable = exists && target.isHittable
        if fullyVisible {
            let area = scrollableArea(), frame = exists ? target.frame : .zero
            XCTAssertTrue(hittable && frame.minY >= area.minY && frame.maxY <= area.maxY,
                          "Missing fully visible UI element: "+target.debugDescription)
        } else {
            XCTAssertTrue(hittable,"Missing actionable UI element: "+target.debugDescription)
        }
    }
    private func scrollableArea(snapshot suppliedSnapshot: XCUIElementSnapshot? = nil) -> CGRect {
        // Measure bars, keyboard and the app Done control from one tree so transitions cannot replace
        // an element between separate live existence, hittability and frame queries.
        let snapshot = suppliedSnapshot ?? (try? app.snapshot())
        let bounds = snapshot?.frame ?? app.frame
        var keyboardTop = bounds.maxY
        var barBottom = bounds.minY+90
        var elements = snapshot.map { [$0] } ?? []
        while let element = elements.popLast() {
            let frame = element.frame
            if frame.height > 0 && frame.intersects(bounds) {
                if element.elementType == .keyboard {
                    keyboardTop = min(keyboardTop,frame.minY)
                    continue
                }
                if element.elementType == .navigationBar || element.identifier == "sharedQuotes.keyboardBar" {
                    barBottom = max(barBottom,frame.maxY)
                }
            }
            elements.append(contentsOf:element.children)
        }
        let top = max(bounds.minY+95,barBottom+12), bottom = min(bounds.maxY-70,keyboardTop-16)
        return CGRect(x:bounds.minX+24,y:top,width:bounds.width-48,height:max(0,bottom-top))
    }
    private func scrollContent(upward: Bool, area: CGRect, distance: CGFloat? = nil) {
        guard area.height > 0 else { return XCTFail("The keyboard covers the quote form") }
        let bounds = app.frame, high = area.minY+area.height*0.18, low = area.minY+area.height*0.82
        let travel = min(low-high,distance ?? (low-high))
        let origin = app.coordinate(withNormalizedOffset:.zero)
        let start = origin.withOffset(CGVector(dx:area.minX-bounds.minX,dy:(upward ? low:high)-bounds.minY))
        let end = origin.withOffset(CGVector(dx:area.minX-bounds.minX,dy:(upward ? low-travel:high+travel)-bounds.minY))
        start.press(forDuration:0.05,thenDragTo:end)
    }
    private func capture(_ name: String) { let attachment = XCTAttachment(screenshot:app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment) }
}
#endif
