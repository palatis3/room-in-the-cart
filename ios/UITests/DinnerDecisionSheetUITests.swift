#if DINNER_DECISION_UI_FIXTURE
import XCTest

final class DinnerDecisionSheetUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        super.setUp()
        // iOS 17 can quarantine the app for AX query logging during long UI tests.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
    }
    func testEnglishPaidGroupReplacementAndGuestCancellation() { exercise("en") }
    func testSpanishPaidGroupReplacementAndGuestCancellation() { exercise("es") }

    func testEnglishGuestPackageBoundaryCheckoutAndCancel() { guestBoundary("en") }
    func testSpanishGuestPackageBoundaryCheckoutAndCancel() { guestBoundary("es") }

    func testNamedPlannerCanDiscardUnfinishedRotationWithoutSavingIt() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.buttons["dinner.rotations"])
        let create = app.buttons["dinner.rotation.create"]
        tap(create)
        let name = app.textFields["dinner.rotation.name"]
        tap(name)
        name.typeText("Unsaved week\n")
        let save = app.buttons["dinner.rotation.save"]
        reveal(save)
        XCTAssertFalse(save.isEnabled, "A rotation needs a selected dinner.")
        let editor = app.navigationBars["Create rotation"]
        let cancel = editor.buttons["Cancel"]
        let confirmation = app.alerts["Discard these rotation changes?"]
        let keep = confirmation.buttons["Keep editing"]
        let discard = confirmation.buttons["Discard changes"]
        tap(cancel)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        XCTAssertTrue(keep.isHittable)
        XCTAssertTrue(discard.isHittable)
        keep.tap()
        XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5))
        reveal(name)
        XCTAssertEqual(name.value as? String, "Unsaved week")
        tap(cancel)
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Rotations"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Unsaved week"].exists)
        tap(create)
        reveal(name)
        XCTAssertNotEqual(name.value as? String, "Unsaved week")
        reveal(save)
        XCTAssertFalse(save.isEnabled)
    }

    private func openScheduledWeek() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-week-plans", "--ui-testing-dated-week",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.buttons["dinnerWeekEntry"])
    }

    func testRepairShowsAlternativesAndCanRestoreOriginalDates() {
        openScheduledWeek()
        tap(app.buttons["week.repair"])
        reveal(app.buttons["week.repair.option.0"])
        let alternative = app.buttons["week.repair.option.1"]
        reveal(alternative)
        capture("Repair this week · alternatives")
        alternative.tap()
        tap(app.buttons["week.repair.apply"])
        let undo = app.buttons["week.repair.undo"]
        reveal(undo)
        capture("Repair this week · changed dates")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        let restored = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Original dates restored'")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
    }

    func testMarkBusyTimeAndReviewWithoutCalendarPermission() {
        openScheduledWeek()
        tap(app.buttons["week.calendarFit"])
        let duration = app.textFields["Minutes for Roast squash"]
        reveal(duration)
        let busy = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'week.calendarFit.busy.'"))
        let target = busy.allElementsBoundByIndex.filter { $0.frame.midY > duration.frame.midY }
            .min { $0.frame.midY < $1.frame.midY }
        guard let target else { return XCTFail("Dinner needs a busy-time control") }
        // Lazy sections can change the query index as the previous day goes
        // offscreen. Reacquire this date and expose its entire switch first.
        let day = app.switches[target.identifier]
        tapBasketRow(day, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertEqual(day.value as? String, "1")
        XCTAssertTrue(app.buttons["Add another busy time"].waitForExistence(timeout: 5))
        capture("Busy nights · manual timing")
        reveal(app.buttons["week.calendarFit.connect"])
        tap(app.buttons["week.calendarFit.review"])
        let apply = app.buttons["week.calendarFit.apply"]
        reveal(apply)
        XCTAssertTrue(apply.isEnabled)
        capture("Busy nights · review without connecting calendars")
        XCTAssertFalse(app.alerts.firstMatch.exists)
    }

    func testCompareWeekAndReviewFourDinners() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-week-plans", "--ui-testing-basket-partial",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.buttons["dinner.weekPlans"])
        tap(app.buttons["weekPlans.compare"])
        let cheapest = app.buttons["weekPlans.option.0"]
        let quickest = app.buttons["weekPlans.option.1"]
        reveal(cheapest)
        XCTAssertTrue(cheapest.label.contains("Roast squash"), cheapest.label)
        reveal(quickest)
        XCTAssertTrue(quickest.label.contains("Wraps"), quickest.label)
        capture("Four nights · price and prep")
        quickest.tap()
        tap(app.buttons["weekPlans.lock.0"])
        let unlock = app.buttons.matching(NSPredicate(
            format: "identifier == 'weekPlans.lock.0' AND label CONTAINS 'Unlock'")).firstMatch
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        tap(app.buttons["weekPlans.review"])
        let apply = app.buttons["dinnerApply"]
        reveal(apply)
        XCTAssertEqual(apply.label, "Add 4 dinners")
        apply.tap()
        let saved = app.descendants(matching: .any)["dinner.schedule.saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertEqual(saved.label, "Four dinners added")
        capture("Four nights · confirmation")
    }

    func testFreeSingleNightComparisonStaysReadOnly() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-week-plans", "--ui-testing-free-week",
                               "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.buttons["dinner.weekPlans"])
        tap(app.buttons["weekPlans.compare"])
        let alternative = app.buttons["weekPlans.option.1"]
        reveal(alternative)
        XCTAssertTrue(alternative.label.contains("Tacos"), alternative.label)
        alternative.tap()
        capture("Una noche · vista previa personal")
        reveal(app.buttons["weekPlans.manual"])
        XCTAssertFalse(app.buttons["weekPlans.review"].exists)
        XCTAssertFalse(app.buttons["dinnerApply"].exists)
        tap(app.buttons["dinnerDecisionCancel"])
        XCTAssertTrue(app.buttons["dinner.weekPlans"].waitForExistence(timeout: 5))
    }

    func testNamedPlanningSeatOpensRealThreeNightGroceryReview() {
        exerciseThreeNights(spanish: false)
    }

    func testSpanishLargestTypeThreeNightReviewRetainsItsPricesAndSelectionsOnBack() {
        exerciseThreeNights(spanish: true)
    }

    private func exerciseThreeNights(spanish: Bool) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-three-dinner-seat", "-AppleLanguages",
                               spanish ? "(es-MX)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if spanish {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName",
                                    "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        tap(app.buttons["dinner.threeNightBasket"])
        XCTAssertFalse(app.buttons["membership.sample"].exists)
        func nightValues(returningFromBottom: Bool = false) -> [String] {
            (0..<3).map { index in
                let picker = app.datePickers["dinner.basket.night.\(index)"]
                revealBasketFacts(picker, towardTop: returningFromBottom && index == 0)
                // iOS 17's compact picker container can expose an empty string.
                // Its native date button carries the localized selected date.
                if let value = picker.value as? String, !value.isEmpty { return value }
                let button = picker.buttons.firstMatch
                if button.exists, let value = button.value as? String, !value.isEmpty { return value }
                let date = picker.buttons.matching(NSPredicate(format: "label MATCHES %@", ".*[0-9]{4}.*")).firstMatch
                if date.exists { return date.label }
                XCTFail("Missing selected date for night \(index + 1): " + picker.debugDescription)
                return ""
            }
        }
        let dates = nightValues()
        XCTAssertEqual(Set(dates).count, 3)
        let lunch = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Almuerzo'")).firstMatch
        reveal(lunch)
        let reserved = lunch.label
        // Expand the optional recipe controls so even the standard English
        // fixture advances from a scrolled setup page.
        let selectionTitle = spanish ? "Cambiar las recetas seleccionadas" : "Change selected recipes"
        let selectionRow = app.cells.containing(.any, identifier: selectionTitle).firstMatch
        // On iOS 17 the disclosure title and its trailing control are siblings.
        tapBasketRow(selectionRow, at: CGVector(dx: 0.94, dy: 0.5))
        let candidate = app.switches.matching(NSPredicate(format: "label CONTAINS 'Tacos'")).firstMatch
        reveal(candidate)
        XCTAssertEqual(candidate.value as? String, "1")
        let review = app.buttons["dinner.basket.review"]
        reveal(review)
        let reviewFrame = review.frame
        capture(spanish ? "Antes de revisar las compras · es-MX · AX5" : "Before opening grocery review · English")
        review.tap()
        func assertHeading(_ id: String) {
            let heading = app.staticTexts[id]
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            let bar = app.navigationBars.containing(.button, identifier: "dinnerDecisionCancel").firstMatch
            XCTAssertTrue(bar.exists)
            XCTAssertGreaterThanOrEqual(heading.frame.minY, bar.frame.maxY - 1)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(heading.frame))
            XCTAssertTrue(heading.isHittable)
        }
        assertHeading("dinner.basket.groceriesHeading")
        capture(spanish ? "Revisión de compras · es-MX · AX5" : "Grocery review · English")
        let equivalent = equivalenceDecision
        confirmSameGrocery(equivalent)
        let reviewedChoice = app.descendants(matching: equivalent.elementType)
            .matching(identifier: equivalent.identifier).firstMatch
        let search = app.buttons["dinner.basket.search"]
        reveal(search)
        let searchFrame = search.frame
        capture(spanish ? "Revisión de compras · botón de búsqueda · es-MX · AX5" : "Grocery review · search button · English")
        search.tap()
        assertHeading("dinner.basket.combinationsHeading")
        capture(spanish ? "Combinaciones de cenas · es-MX · AX5" : "Dinner combinations · English")
        for meal in ["Arroz", "Tacos", "Bean soup"] {
            let facts = app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH 'dinner.basket.meal.' AND label CONTAINS %@", meal)).firstMatch
            revealBasketFacts(facts)
            if meal == "Arroz" {
                XCTAssertTrue(facts.label.contains(spanish ? "Almuerzo · 1 porción" : "Almuerzo · 1 serving"), facts.label)
            }
        }
        let cost = app.staticTexts["dinner.basket.priceCoverage"]
        reveal(cost)
        XCTAssertEqual(cost.label, spanish ? "Todavía no hay productos con precio calculado" : "No groceries priced yet")
        tap(app.buttons["dinner.basket.backToGroceries"])
        XCTAssertTrue(search.isHittable)
        XCTAssertEqual(search.frame.midY, searchFrame.midY, accuracy: 12)
        capture(spanish ? "Regreso a las compras · es-MX · AX5" : "Back to reviewed groceries · English")
        revealBasketFacts(reviewedChoice, towardTop: true)
        XCTAssertEqual(reviewedChoice.value as? String, "1")
        tap(app.buttons["dinner.basket.backToNights"])
        XCTAssertTrue(review.isHittable)
        XCTAssertEqual(review.frame.midY, reviewFrame.midY, accuracy: 12)
        capture(spanish ? "Regreso a las noches elegidas · es-MX · AX5" : "Back to selected nights · English")
        revealBasketFacts(candidate, towardTop: true)
        XCTAssertEqual(candidate.value as? String, "1")
        revealBasketFacts(lunch, towardTop: true)
        XCTAssertEqual(lunch.label, reserved)
        XCTAssertEqual(nightValues(returningFromBottom: true), dates)
        XCTAssertFalse(app.buttons["dinnerApply"].exists)
        XCTAssertFalse(app.buttons["membership.sample"].exists)
        if !spanish {
            tap(review)
            tap(search)
            tap(app.buttons["dinner.basket.reviewDinners"])
            var ids: [String] = []
            for title in ["Arroz", "Tacos", "Bean soup"] {
                let row = app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier BEGINSWITH 'dinnerPreviewMeal-' AND label CONTAINS %@", title)).firstMatch
                revealBasketFacts(row)
                ids.append(row.identifier)
            }
            XCTAssertEqual(Set(ids).count, 3)
            let apply = app.buttons["dinnerApply"]
            reveal(apply)
            XCTAssertEqual(apply.label, "Add 3 dinners")
            apply.tap()
            let saved = app.descendants(matching: .any).matching(identifier: "dinner.schedule.saved").firstMatch
            XCTAssertTrue(saved.waitForExistence(timeout: 10))
            XCTAssertEqual(saved.label, "Three dinners added")
            for id in ids { revealBasketFacts(app.descendants(matching: .any).matching(identifier: id).firstMatch) }
            XCTAssertFalse(app.buttons["dinnerApply"].exists)
            capture("Three saved dinners and their original occurrence identities · English")
        }
    }

    func testSpanishThreeNightSubtotalSeparatesPricedPacksFromMissingBeans() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-three-dinner-seat", "--ui-testing-basket-partial",
                               "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.buttons["dinner.threeNightBasket"])
        tap(app.buttons["dinner.basket.review"])
        confirmSameGrocery(equivalenceDecision)
        tap(app.buttons["dinner.basket.search"])
        let cost = app.staticTexts["dinner.basket.priceCoverage"]
        reveal(cost)
        // Six on the list plus six for Arroz and four for Tacos need two $2.40 packs.
        XCTAssertTrue(cost.label.contains("4.80"), cost.label)
        let missing = app.staticTexts["dinner.basket.missing"]
        reveal(missing)
        XCTAssertTrue(missing.label.contains("1"), missing.label)
        capture("Subtotal de dos paquetes y un producto sin precio · es-MX")
    }

    private func revealBasketFacts(_ item: XCUIElement, towardTop: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        // Read-only row summaries don't handle taps. Check their frame against
        // the presented viewport and leave hit testing to actionable controls.
        let bar = app.navigationBars.containing(.button, identifier: "dinnerDecisionCancel").firstMatch
        let receiptBar = app.navigationBars.containing(.button, identifier: "dinner.schedule.closeReceipt").firstMatch
        let top = (bar.exists ? bar : receiptBar).frame.maxY
        let window = app.windows.firstMatch.frame
        let bottom = window.maxY - 24
        for attempt in 0..<18 {
            let frame = item.exists ? item.frame : .zero
            if !frame.isEmpty, frame.midY >= top, frame.midY <= bottom { return }
            if frame.isEmpty ? (attempt < 11) != towardTop : frame.midY > bottom { app.swipeUp() }
            else { app.swipeDown() }
        }
        XCTFail("Dinner facts did not enter the viewport: " + app.debugDescription, file: file, line: line)
    }

    private func tapBasketRow(_ row: XCUIElement, at offset: CGVector,
                              file: StaticString = #filePath, line: UInt = #line) {
        // A sliver of a tall AX5 row can be hittable while its disclosure or
        // switch center is offscreen. Position the exact point before tapping.
        reveal(row, file: file, line: line)
        let window = app.windows.firstMatch
        let bounds = window.frame
        let bar = app.navigationBars.containing(.button, identifier: "dinnerDecisionCancel").firstMatch
        let top = bar.frame.maxY + 8
        let area = CGRect(x: bounds.minX, y: top, width: bounds.width, height: bounds.maxY - 44 - top)
        let origin = window.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<6 {
            guard row.exists else { break }
            let point = row.coordinate(withNormalizedOffset: offset)
            let screenPoint = point.screenPoint
            if area.contains(screenPoint), row.isHittable {
                point.tap()
                return
            }
            let distance = min(area.height * 0.5, abs(screenPoint.y - area.midY))
            let dy = screenPoint.y > area.midY ? distance : -distance
            let center = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: area.midY - bounds.minY))
            let start = center.withOffset(CGVector(dx: 0, dy: dy / 2))
            let end = center.withOffset(CGVector(dx: 0, dy: -dy / 2))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTFail("Basket tap point did not enter the visible form: " + row.debugDescription, file: file, line: line)
    }

    private var equivalenceDecision: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'dinner.basket.combine.' AND value IN %@", ["0", "1"])).firstMatch
    }

    private func confirmSameGrocery(_ row: XCUIElement) {
        reveal(row)
        XCTAssertEqual(row.value as? String, "0", row.debugDescription)
        // The whole labeled row activates this decision. Its synthesized AX
        // representation can include a nested switch with no physical frame.
        tapBasketRow(row, at: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertEqual(row.value as? String, "1", row.debugDescription)
    }

    func testCurrentDinnerCostSeparatesServingValueFromPackagesAndCheckout() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-dinner-cost", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.buttons["dinnerPairings"])
        tap(app.buttons["dinnerScenarioReview"])
        tap(app.buttons["dinnerCurrentCost"])
        let summary = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerCost-'")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("Ingredient value per serving: $0.50"), summary.label)
        XCTAssertTrue(summary.label.contains("Packs to buy: 2"), summary.label)
        XCTAssertTrue(summary.label.contains("Pack purchase cost: $6.00"), summary.label)
        XCTAssertTrue(summary.label.contains("Laundry soap · $4.50"), summary.label)
        XCTAssertTrue(summary.label.contains("Checkout: $12.50"), summary.label)
    }

    private func guestBoundary(_ language: String) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-guest-boundary", "-AppleLanguages", "(\(language))", "-AppleLocale", language == "es" ? "es_US" : "en_US"]
        app.launch()
        openChosenDinners(language)
        let meal = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS 'Arroz'")).firstMatch
        tap(meal)
        let guests = app.buttons["dinnerGuests"]
        tap(guests)
        let servings = app.textFields["dinnerGuestServings"]
        tap(servings)
        servings.typeText(XCUIKeyboardKey.delete.rawValue + "4")
        tap(app.buttons["dinnerGuestPreview"])
        let pack = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guestPackImpact-'")).firstMatch
        reveal(pack)
        XCTAssertTrue(pack.label.contains(language == "es" ? "Paquetes enteros: 1 → 2" : "Whole packages: 1 → 2"), pack.label)
        let fee = app.staticTexts["guestFeeImpact"], total = app.staticTexts["guestCheckoutImpact"]
        reveal(fee); XCTAssertTrue(fee.label.contains("1.50") && fee.label.contains("0.00"), fee.label)
        reveal(total); XCTAssertTrue(total.label.contains("3.90") && total.label.contains("4.80"), total.label)
        capture("S16-S17-whole-pack-and-fee-" + language)
        tap(app.buttons["dinnerCancelPreview"])
        tap(guests); reveal(servings)
        XCTAssertEqual(servings.value as? String, "3")
        tap(servings); servings.typeText(XCUIKeyboardKey.delete.rawValue + "4")
        tap(app.buttons["dinnerGuestPreview"])
        tap(app.buttons["dinnerApply"])
        tap(guests); reveal(servings)
        XCTAssertEqual(servings.value as? String, "4")
        XCTAssertTrue(app.staticTexts["Almuerzo"].exists)
    }

    func testLargestTypePairingSheetReturnsToItsInitiatingControl() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(en)", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let origin = app.buttons["dinnerPairings"]
        tap(origin)
        let cancel = app.buttons["dinnerDecisionCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5) && cancel.isHittable)
        let review = app.buttons["dinnerScenarioReview"]
        XCTAssertTrue(review.exists && review.isHittable)
        capture("S15-largest-text")
        cancel.tap()
        XCTAssertTrue(origin.waitForExistence(timeout: 5) && origin.isHittable)
    }

    private func exercise(_ language: String) {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", language == "es" ? "es_US" : "en_US"]
        app.launch()
        let origin = app.buttons["dinnerPairings"]
        let cancel = app.buttons["dinnerDecisionCancel"]
        tap(origin)
        XCTAssertEqual(cancel.label, language == "es" ? "Cancelar" : "Cancel")
        tap(cancel)
        XCTAssertTrue(origin.waitForExistence(timeout: 5) && origin.isHittable)
        openChosenDinners(language)
        let meal = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS 'Arroz'")).firstMatch
        tap(meal)
        let guests = app.buttons["dinnerGuests"]
        tap(guests)
        let servings = app.textFields["dinnerGuestServings"]
        tap(servings)
        servings.typeText("2")
        tap(app.buttons["dinnerGuestPreview"])
        XCTAssertTrue(app.buttons["dinnerApply"].exists || app.navigationBars[language == "es" ? "Vista previa de cenas" : "Dinner preview"].exists)
        let ricePreview = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewMeal-' AND label CONTAINS 'Arroz'")).firstMatch
        reveal(ricePreview)
        XCTAssertTrue(ricePreview.label.contains(language == "es" ? "Porciones: 23" : "Servings: 23"),ricePreview.label)
        XCTAssertTrue(ricePreview.label.contains("Almuerzo"),ricePreview.label)
        let missingPack = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guestPackImpact-'")).firstMatch
        reveal(missingPack)
        XCTAssertTrue(missingPack.label.contains(language == "es" ? "Revisa un paquete" : "Review a package"), missingPack.label)
        let missingTotal = app.staticTexts["guestCheckoutImpact"]
        reveal(missingTotal)
        XCTAssertTrue(missingTotal.label.contains(language == "es" ? "Sin resolver" : "Unresolved"), missingTotal.label)
        capture("S16-S17-" + language)
        tap(app.buttons["dinnerCancelPreview"])
        XCTAssertTrue(guests.waitForExistence(timeout: 5) && guests.isHittable)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        // Return through the chosen-dinners destination to its Dinners root.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap(origin)
        tap(app.buttons["dinnerScenarioReview"])
        tap(app.buttons["dinnerComparePairings"])
        let replace = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerReplacement-'")).firstMatch
        // Resolve the named replacement once. Tapping the dynamic query again can
        // spend minutes looking up the same row as the preview starts to open.
        reveal(replace)
        guard let row = try? replace.snapshot(), row.isEnabled, row.label.contains("Tacos") else {
            return XCTFail("Expected an enabled preview for the Tacos replacement")
        }
        let bounds = app.frame
        let visible = bounds.intersection(row.frame)
        guard !visible.isEmpty else { return XCTFail("Replacement button is outside the screen") }
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: visible.midX - bounds.minX, dy: visible.midY - bounds.minY)).tap()
        let lunch = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewMeal-' AND label CONTAINS 'Almuerzo'")).firstMatch
        reveal(lunch)
        XCTAssertTrue(lunch.label.contains(language == "es" ? "Porciones: 1" : "Servings: 1"),lunch.label)
        let remaining = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewNeed-' AND label CONTAINS %@", language == "es" ? "Después: 5" : "After: 5")).firstMatch
        reveal(remaining)
        capture("S15-S17-" + language)
        tap(app.buttons["dinnerApply"])
        XCTAssertTrue(origin.waitForExistence(timeout: 8))
        tap(origin)
        let noNewPair = app.staticTexts["dinnerPairingEmpty"]
        reveal(noNewPair)
        XCTAssertEqual(noNewPair.label, language == "es"
                       ? "No hay una combinación nueva; estas cenas ya están seleccionadas."
                       : "No new pairing; these dinners are already selected.")
        XCTAssertFalse(app.buttons["dinnerScenarioReview"].exists)
        tap(cancel)
        openChosenDinners(language)
        let tacos = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS 'Tacos'")).firstMatch
        tap(tacos)
        XCTAssertTrue(app.staticTexts["Tacos"].waitForExistence(timeout: 4))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        tap(meal)
        let pending = app.buttons["dinnerGuests"]
        tap(pending)
        let protected = app.staticTexts["Almuerzo"]
        reveal(protected)
        XCTAssertFalse(app.textFields["dinnerGuestServings"].exists)
        capture("S15-retained-lunch-" + language)
    }

    private func openChosenDinners(_ language: String) {
        let title = language == "es"
            ? "Todas las cenas elegidas, incluidas las fechas anteriores"
            : "All chosen dinners, including earlier dates"
        tap(app.buttons[title])
        XCTAssertTrue(app.navigationBars[language == "es" ? "Todas las cenas elegidas" : "All chosen dinners"].waitForExistence(timeout: 5))
    }

    private func tap(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        reveal(item,file: file,line: line)
        item.tap()
    }
    private func reveal(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let surface = app.collectionViews.firstMatch
        for attempt in 0..<32 {
            if item.exists && item.isHittable { return }
            if attempt < 19 { surface.swipeUp() } else { surface.swipeDown() }
        }
        XCTFail("Control did not become visible: \(item)",file: file,line: line)
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
#endif
