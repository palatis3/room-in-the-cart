#if DINNER_DECISION_UI_FIXTURE
import XCTest

final class DinnerDecisionSheetUITests: XCTestCase {
    private let app = XCUIApplication()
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

    func testNamedPlanningSeatOpensRealThreeNightGroceryReview() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--ui-testing-three-dinner-seat", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.buttons["dinner.threeNightBasket"])
        XCTAssertFalse(app.buttons["membership.sample"].exists)
        for number in 1...3 {
            let night = app.staticTexts.matching(NSPredicate(format: "label =[c] %@", "Night \(number)")).firstMatch
            reveal(night)
        }
        tap(app.buttons["Review groceries and prices"])
        reveal(app.buttons["dinner.basket.search"])
        XCTAssertFalse(app.buttons["membership.sample"].exists)
        capture("Named adult · real three-night grocery review")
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
