import UIKit
import Vision
import XCTest

/// Shopper journeys use the isolated Debug workspace. Pickup recovery cases seed a placed order.
@MainActor final class FreeJourneyUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            captureSystemScreen("Free-flow-failure")
        }
        if app.state != .notRunning { app.terminate() }
    }

#if DEBUG && targetEnvironment(simulator)
    func testMembershipFreeReturnsToRecordsAtLargestText() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        tap(app.tabBars.buttons["History"])
        tap(app.buttons["settings"])
        let title = app.navigationBars["Settings"].staticTexts["Settings"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertLessThanOrEqual(title.frame.height, 44, "Use the compact navigation title at accessibility sizes.")
        tap(app.buttons["Household membership"])

        let free = app.buttons["membership.free"]
        XCTAssertTrue(free.waitForExistence(timeout: 8))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(free.frame), "Free must be visible before scrolling.")
        capture("Market Journal - Membership at largest Dynamic Type")
        let membershipBar = app.navigationBars["Household membership"]
        let account = app.buttons["membership.accountOptions"]
        if account.exists {
            let window = app.windows.firstMatch.frame
            let top = membershipBar.frame.maxY + 12
            let area = CGRect(x: window.minX + 20, y: top, width: window.width - 40,
                              height: free.frame.minY - top - 12)
            let center = CGVector(dx: 0.5, dy: 0.5)
            for _ in 0..<16 {
                let point = account.coordinate(withNormalizedOffset: center).screenPoint
                if area.contains(point), account.isHittable { break }
                scrollContent(upward: point.y > area.midY, area: area)
            }
            XCTAssertTrue(area.contains(account.coordinate(withNormalizedOffset: center).screenPoint))
            XCTAssertTrue(account.isHittable)
            account.coordinate(withNormalizedOffset: center).tap()
            let existingAccountsOnly = app.staticTexts["Email sign-in is unavailable. You can still use your private shopping tools."].exists
            let returnToMembership = app.navigationBars.buttons.matching(NSPredicate(
                format: "label == %@ OR identifier == %@", "Household membership", "BackButton"
            )).firstMatch
            tap(returnToMembership)
            if existingAccountsOnly {
                XCTAssertEqual(account.label, "Saved adult account options")
                let price = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", [
                    "membership.catalogPrice", "membership.priceGuidance", "membership.storefrontGuidance"
                ])).firstMatch
                XCTAssertTrue(price.waitForExistence(timeout: 12))
                switch price.identifier {
                case "membership.catalogPrice":
                    XCTAssertTrue(price.label.contains("per year"))
                case "membership.storefrontGuidance":
                    XCTAssertTrue(["Free planning is available in Mexico. Open your household to check your planning access.",
                                   "New annual subscriptions are unavailable on this storefront. You can keep planning for free."].contains(price.label))
                    XCTAssertFalse(app.staticTexts["membership.catalogPrice"].exists)
                    XCTAssertFalse(app.buttons["membership.subscribe"].exists)
                default:
                    XCTAssertEqual(price.identifier, "membership.priceGuidance")
                    XCTAssertTrue(price.label.contains("saved adult account"))
                    XCTAssertTrue(price.label.contains("App Store price is unavailable"))
                }
            }
        }

        XCTAssertTrue(membershipBar.exists)
        XCTAssertGreaterThan(free.frame.minY, membershipBar.frame.maxY)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(free.frame))
        XCTAssertTrue(free.isHittable, "Free must remain reachable after returning from account setup.")
        XCTAssertEqual(free.label, "Back to Settings")
        free.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(membershipBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        tap(app.buttons["settings.done"])
        let historyBar = app.navigationBars["History"]
        XCTAssertTrue(historyBar.waitForExistence(timeout: 8))
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 5))
        let returnedSettings = historyBar.buttons["settings"]
        XCTAssertTrue(returnedSettings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        returnedSettings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    func testHouseholdToolsShowWhereToStartAndReturnToSettings() {
        checkHouseholdToolsGuide(spanish: false)
    }

    func testSpanishHouseholdToolsUseTheCartAndShoppingScreenNames() {
        checkHouseholdToolsGuide(spanish: true)
    }

    private func checkHouseholdToolsGuide(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es-MX)" : "(en)",
                               "-AppleLocale", spanish ? "es_US" : "en_US"]
        app.launch()
        tap(app.tabBars.buttons[spanish ? "Historial" : "History"])
        tap(app.buttons["settings"])
        tap(app.buttons[spanish ? "Membresía del hogar" : "Household membership"])
        let free = app.buttons["membership.free"]
        XCTAssertTrue(free.waitForExistence(timeout: 8))
        let area = app.descendants(matching: .any).matching(identifier: "membership.tools.shop").firstMatch
        tapVisibleFormRow(area, above: free.frame.minY)
        let cart = app.descendants(matching: .any).matching(identifier: "membership.tool.cartReview").firstMatch
        XCTAssertTrue(cart.waitForExistence(timeout: 5))
        // Position the expanded explanation above the pinned Free action.
        // A full-page drag can scroll the row back out of the accessibility tree.
        revealFormRowCenter(cart, above: free.frame.minY)
        XCTAssertTrue(cart.label.contains(spanish ? "Ajustar el carrito" : "Trim the cart"))
        XCTAssertTrue(cart.label.contains(spanish ? "Comprar en la tienda" : "Shop in store"))
        capture(spanish ? "Herramientas del hogar - En la tienda" : "Household tools - At the store")
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        tap(free)
        XCTAssertTrue(app.navigationBars[spanish ? "Configuración" : "Settings"].waitForExistence(timeout: 8))
    }

    func testHouseholdDiscoveryReturnsToDinnersAndStaysOutOfHistoryInUSSpanish() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_US",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        let entry = app.buttons["dinner.planTogether"]
        reveal(entry)
        tap(entry)
        XCTAssertTrue(app.navigationBars["Membresía del hogar"].waitForExistence(timeout: 8))
        let seats = app.staticTexts.matching(NSPredicate(format: "identifier IN %@", ["membership.annualSeats", "membership.catalogPrice"])).firstMatch
        XCTAssertTrue(seats.waitForExistence(timeout: 8))
        XCTAssertTrue(seats.label.contains("dos"))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(seats.frame))
        let privacy = app.descendants(matching: .any).matching(identifier: "membership.pantryPrivacy").firstMatch
        XCTAssertTrue(privacy.exists)
        XCTAssertTrue(privacy.label.contains("despensa"))
        let access = app.staticTexts["membership.seatAccess"]
        XCTAssertTrue(access.exists)
        XCTAssertTrue(access.label.contains("ambos lugares de planificación"))
        XCTAssertTrue(access.label.contains("la compra y al presupuesto requiere un permiso aparte"))
        let inclusions = app.staticTexts["membership.freeInclusions"]
        XCTAssertTrue(inclusions.exists)
        XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        if app.buttons["membership.retryCatalogPrice"].exists {
            let retry = app.buttons["membership.retryCatalogPrice"]
            reveal(retry)
            tap(retry)
            XCTAssertTrue(app.navigationBars["Membresía del hogar"].exists)
            XCTAssertFalse(app.buttons["membership.subscribe"].exists)
        }
        let back = app.buttons["membership.free"]
        XCTAssertEqual(back.label, "Volver a las cenas")
        tap(back)
        XCTAssertTrue(app.navigationBars["Cenas"].waitForExistence(timeout: 8))
        tap(app.tabBars.buttons["Historial"])
        XCTAssertTrue(app.navigationBars["Historial"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["records.planTogether"].exists)

        tap(app.buttons["settings"])
        tap(app.buttons["Solicitudes del hogar"])
        tap(app.buttons["household.planTogether"])
        XCTAssertEqual(back.label, "Volver al hogar")
        tap(back)
        XCTAssertTrue(app.navigationBars["Hogar"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["household.planTogether"].exists)
    }

    func testAdultInvitationAndRestoreKeepAccountRestrictionsAndReturnInBothLanguages() {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es-MX)" : "(en)",
                                   "-AppleLocale", spanish ? "es_MX" : "en_US"]
            app.launch()
            tap(app.tabBars.buttons[spanish ? "Historial" : "History"])
            tap(app.buttons["settings"])
            tap(app.buttons[spanish ? "Membresía del hogar" : "Household membership"])
            let back = app.buttons["membership.free"]
            XCTAssertTrue(back.waitForExistence(timeout: 8))
            let account = app.buttons["membership.accountOptions"]
            XCTAssertTrue(account.waitForExistence(timeout: 8))
            let original = account.label
            for purpose in ["membership.adultInvitation", "membership.alreadyPaid"] {
                let link = app.buttons[purpose]
                reveal(link, requiredHit: CGVector(dx: 0.5, dy: 0.5))
                if purpose == "membership.alreadyPaid" {
                    XCTAssertTrue(link.label.contains(spanish ? "¿Ya tienes un plan?" : "Already have a plan?"), link.label)
                    capture("Membership for either adult " + (spanish ? "es" : "en"))
                }
                link.tap()
                let leave = app.buttons["membership.guide.back"]
                XCTAssertTrue(leave.waitForExistence(timeout: 6))
                XCTAssertTrue(leave.isHittable)
                XCTAssertTrue(app.buttons["membership.guide.help"].exists)
                XCTAssertEqual(account.label, original)
                if original == "Saved adult account options" || original == "Opciones de la cuenta de adulto guardada" {
                    XCTAssertTrue(element("membership.guide.savedOnly").exists)
                }
                XCTAssertFalse(app.buttons["membership.subscribe"].exists)
                XCTAssertFalse(app.buttons["membership.restore"].exists)
                XCTAssertFalse(app.secureTextFields["household.invite.code"].exists)
                capture(purpose + (spanish ? " es" : " en"))
                do {
                    reveal(account, requiredHit: CGVector(dx: 0.5, dy: 0.5))
                    account.tap()
                    XCTAssertTrue(leave.waitForNonExistence(timeout: 6))
                    let restore = purpose == "membership.alreadyPaid"
                    let joinGuide = element("household.adultJoinGuide")
                    let restoreGuide = element("household.adultRestoreGuide")
                    XCTAssertTrue((restore ? restoreGuide : joinGuide).waitForExistence(timeout: 6))
                    XCTAssertFalse((restore ? joinGuide : restoreGuide).exists)
                    if restore {
                        XCTAssertTrue(restoreGuide.label.contains(spanish ? "cuenta de adulto" : "adult account"))
                        capture("Return to original account " + (spanish ? "es" : "en"))
                    }
                    XCTAssertFalse(app.buttons["household.childInvitation"].exists)
                    XCTAssertFalse(app.buttons["guardian.childAuthUnavailable"].exists)
                    let navigationBack = app.navigationBars.buttons.firstMatch
                    XCTAssertTrue(navigationBack.waitForExistence(timeout: 5))
                    navigationBack.tap()
                    XCTAssertTrue(leave.waitForExistence(timeout: 6))
                    XCTAssertTrue(leave.isHittable)
                }
                leave.tap()
                XCTAssertTrue(leave.waitForNonExistence(timeout: 5))
                XCTAssertTrue(back.isHittable)
                XCTAssertEqual(account.label, original)
            }
            openMembershipSample()
            let total = element("membership.sample.subtotal")
            XCTAssertTrue(total.waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["membership.sample.membership"].exists)
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(back.waitForExistence(timeout: 6))
            XCTAssertTrue(back.isHittable)
            XCTAssertEqual(account.label, original)
            XCTAssertFalse(app.buttons["membership.subscribe"].exists)
            back.tap()
            XCTAssertTrue(app.navigationBars[spanish ? "Configuración" : "Settings"].waitForExistence(timeout: 6))
            app.terminate()
        }
    }

    private func openMembershipSample() {
        let sample = app.buttons["membership.sample"]
        let center = CGVector(dx: 0.5, dy: 0.5)
        reveal(sample, requiredHit: center)
        sample.coordinate(withNormalizedOffset: center).tap()
    }

    func testFirstTripPricesAWholeBottleThenKeepsUnknownStockVisible() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["History"])
        tap(app.buttons["settings"])
        tap(app.buttons["Household membership"])
        openMembershipSample()
        tap(app.buttons["membership.sample.firstTrip"])
        func checkSubtotal(_ digits: String) {
            let value = element("wholePack.example.subtotal")
            reveal(value)
            XCTAssertTrue((value.label + String(describing: value.value)).contains(digits))
        }
        checkSubtotal("39")
        tap(app.buttons["wholePack.example.stock"])
        tap(app.buttons["At least 15 mL confirmed and free"])
        checkSubtotal("31")
        tap(app.buttons["wholePack.example.stock"])
        tap(app.buttons["Quantity unknown"])
        checkSubtotal("31")
        assertText("Oil is unpriced in this subtotal until you confirm stock or choose to buy the bottle.")
    }

    func testSampleDinnersShowProtectedLunchAndAnIncompleteBasketInBothLanguages() {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)",
                                   "-AppleLocale", spanish ? "es_MX" : "en_US"]
            app.launch()
            tap(app.tabBars.buttons[spanish ? "Historial" : "History"])
            tap(app.buttons["settings"])
            tap(app.buttons[spanish ? "Membresía del hogar" : "Household membership"])
            openMembershipSample()
            let subtotal = element("membership.sample.subtotal")
            let annualTerms = element("membership.sample.annualTerms")
            XCTAssertTrue(subtotal.waitForExistence(timeout: 8))
            XCTAssertFalse(subtotal.frame.isEmpty)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(subtotal.frame))
            reveal(annualTerms)
            XCTAssertTrue(annualTerms.isHittable, "Membership terms must be reachable in the sample's scrolling content.")
            reveal(subtotal)
            let tacos = subtotal.label + (subtotal.value as? String ?? "")
            tap(app.buttons[spanish ? "Sopa de tortilla" : "Tortilla soup"])
            reveal(subtotal)
            XCTAssertNotEqual(subtotal.label + (subtotal.value as? String ?? ""), tacos)
            XCTAssertEqual(element("membership.sample.unpriced").value as? String, spanish ? "Falta el precio" : "Price missing")
            capture(spanish ? "Comparación de cenas de ejemplo" : "Sample dinner comparison")
            app.terminate()
        }
    }

    func testLunchHoldShowsBackingAndShortfallAfterRestartAndPartialRelease() throws {
        launch(reset: true)
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.add"])
        let name = app.textFields["pantry.foodName"]
        tap(name); name.typeText("Lunch portions")
        let count = app.textFields["pantry.amount"]
        tap(count); count.typeText("4")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        let batch = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Lunch portions")).firstMatch
        XCTAssertTrue(batch.waitForExistence(timeout: 10))
        let batchID = batch.identifier
        tap(batch)
        tap(app.buttons["pantry.reserve"])
        tap(app.buttons["Tomorrow’s lunch"])
        func enterReservation(_ value: String) {
            let field = app.textFields["pantry.reservationAmount"]
            tap(field); field.typeText(value)
            let done = app.buttons["pantry.reservationAmountDone"]
            if done.waitForExistence(timeout: 2), done.isHittable { done.tap() }
            tap(app.buttons["Review reservation"])
            tap(confirm)
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        enterReservation("2")
        let backingPrefix = "pantry.claimBacking."
        let newBacking = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", backingPrefix)).firstMatch
        reveal(newBacking)
        XCTAssertEqual(newBacking.value as? String, "2 units")
        let claimID = try XCTUnwrap(UUID(uuidString: String(newBacking.identifier.dropFirst(backingPrefix.count))))
        let backing = element(backingPrefix + claimID.uuidString)
        let release = app.buttons["Release food from this reservation"]

        restart()
        tap(app.pantryTab)
        tap(app.buttons[batchID])
        reveal(backing)
        XCTAssertEqual(backing.value as? String, "2 units")
        tap(release)
        enterReservation("1")
        reveal(backing, initiallyUpward: false)
        XCTAssertEqual(backing.value as? String, "1 unit")
        tap(app.buttons["Used up"])
        enableSwitch("pantry.acknowledgeReservations")
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        let shortfall = element("pantry.claimShortfall." + claimID.uuidString)
        reveal(shortfall, initiallyUpward: false)
        XCTAssertEqual(shortfall.value as? String, "1 unit")
        reveal(release)
        XCTAssertTrue(release.isEnabled)
    }

    private func openPopulatedPantryTonight() {
        let tonight = app.pantryToolButton("pantry.tonight")
        tapVisibleFormRow(tonight)
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testFinishPackageReviewsTwoMealsAndKeepsLunchAndHomeConsentAfterCancel() {
        avoidIOS17SnapshotLoggingCrash()
        let lotName = "Corn tortillas"
        let firstTitle = "Tortilla bowls", secondTitle = "Tortilla soup"
        func row(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "tonight.result.", title)).firstMatch
        }
        func saveFreeRecipe(_ title: String) {
            let manual = app.navigationBars["Tonight"].buttons["tonight.addRecipe"]
            XCTAssertEqual(app.buttons.matching(identifier: "tonight.addRecipe").count, 1)
            XCTAssertTrue(manual.isHittable)
            XCTAssertEqual(manual.label, "Add recipe")
            captureSystemScreen("Add another recipe from a populated Tonight library")
            manual.tap()
            XCTAssertTrue(app.navigationBars["Enter a recipe"].waitForExistence(timeout: 8))
            fill(title, into: "tonight.recipe.title")
            fill("1", into: "tonight.recipe.servings")
            fill("Tortillas", into: "tonight.recipe.ingredient")
            // Two tortillas remain after the first meal. The third needs a purchase.
            fill("3", into: "Amount (required)")
            if app.keyboards.firstMatch.exists {
                app.typeText(XCUIKeyboardKey.return.rawValue)
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            }
            XCTAssertEqual(app.textFields["Amount (required)"].value as? String, "3")
            tap(app.buttons["tonight.recipe.restrictions"])
            enableSwitch("I reviewed required appliances")
            tap(element("tonight.recipe.review"))
            tap(element("tonight.recipe.save"))
            tap(app.buttons["tonight.recipe.done"])
            XCTAssertTrue(app.navigationBars["Recipe saved"].waitForNonExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(row(title).waitForExistence(timeout: 12), app.debugDescription)
        }
        func match(_ title: String, pickerID: String? = nil) -> (recipe: String, picker: String) {
            let result = row(title)
            reveal(result)
            let id = String(result.identifier.dropFirst("tonight.result.".count))
            result.tap()
            let picker = pickerID.map(element) ?? app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "tonight.match.")).firstMatch
            reveal(picker)
            let selectedPickerID = picker.identifier
            picker.tap()
            let foodOption = app.collectionViews.cells.buttons.matching(NSPredicate(format: "label == %@", lotName)).firstMatch
            XCTAssertTrue(foodOption.waitForExistence(timeout: 8), app.debugDescription)
            tap(foodOption)
            return (id, selectedPickerID)
        }
        func checkAmount(_ identifier: String, _ expected: String, initiallyUpward: Bool = true) {
            let value = element(identifier)
            reveal(value, initiallyUpward: initiallyUpward)
            XCTAssertTrue([value.label, value.value as? String ?? ""].joined(separator: " ").contains(expected),
                          "\(identifier): \(value.debugDescription)")
        }
        let home = app.switches["adultHomeSummary.tonight"]
        launch(reset: true)
        // Keep one accepted favorite and one private recipe in the same Free library.
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        fill("Weeknight pickup", into: "ledgerShopName")
        createShopAndOpenDinnerLibrary()
        tap(app.buttons["ledgerNewTemplate"])
        fill(firstTitle, into: "ledgerDinnerTitle")
        fill("1", into: "ledgerDinnerServings", replacing: true)
        fill("Tortillas", into: "Ingredient name")
        fill("2", into: "Amount, optional")
        tap(app.buttons["dinner.mealEvidence"])
        enableSwitch("Required appliances reviewed")
        // The floating tab bar can cover the center of a still-hittable Review row.
        tapVisibleFormRow(app.buttons["ledgerReviewDinner"], marker: "FINISH_PACKAGE_LIBRARY_REVIEW")
        let saveDinner = app.buttons["ledgerSaveDinner"]
        XCTAssertTrue(saveDinner.waitForExistence(timeout: 8), app.debugDescription)
        tapVisibleFormRow(saveDinner, marker: "FINISH_PACKAGE_LIBRARY_SAVE")
        tap(app.buttons["Done"])
        restart()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        let addFood = app.buttons["pantry.add"]
        reveal(addFood, initiallyUpward: false)
        addFood.tap()
        fill(lotName, into: "pantry.foodName")
        fill("6", into: "pantry.amount")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        checkAmount("pantry.reviewLocation", "Cupboard")
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", lotName)).firstMatch
        XCTAssertTrue(lot.waitForExistence(timeout: 10), app.debugDescription)
        let lotID = lot.identifier
        tap(lot)
        tap(app.buttons["pantry.reserve"])
        tap(app.buttons["Tomorrow’s lunch"])
        let reservationAmount = app.textFields["pantry.reservationAmount"]
        tap(reservationAmount)
        reservationAmount.typeText("2")
        let reservationDone = "pantry.reservationAmountDone"
        // Typing can briefly lower and re-present the software keyboard on iOS 27.
        guard app.waitForDoneAboveKeyboard(identifier: reservationDone) else {
            return XCTFail("The reservation Done action must settle above the visible keyboard.")
        }
        app.buttons[reservationDone].tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: reservationDone))
        XCTAssertEqual(reservationAmount.value as? String, "2")
        XCTAssertFalse(app.navigationBars["Review food"].exists)
        tap(app.buttons["Review reservation"])
        checkAmount("pantry.reviewLocation", "Cupboard")
        let confirmReservation = app.buttons["pantry.confirm"]
        tap(confirmReservation)
        XCTAssertTrue(confirmReservation.waitForNonExistence(timeout: 8), app.debugDescription)
        let backing = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.claimBacking.")).firstMatch
        reveal(backing)
        XCTAssertEqual(backing.value as? String, "2 units")
        let backingID = backing.identifier
        tap(app.navigationBars.buttons.firstMatch)
        openPopulatedPantryTonight()
        tap(app.buttons["tonight.preferences"])
        enableSwitch("Limit recipes to available appliances")
        tap(app.buttons["preferences.review"])
        tap(app.buttons["preferences.save"])
        // Saving preferences reloads the chooser. Confirm the existing dinner before adding the second.
        XCTAssertTrue(app.navigationBars["Private meal preferences"].waitForNonExistence(timeout: 8))
        reveal(row(firstTitle), requiredHit: CGVector(dx: 0.5, dy: 0.5))
        saveFreeRecipe(secondTitle)
        XCTAssertTrue(row(firstTitle).waitForExistence(timeout: 10), app.debugDescription)
        let global = match(secondTitle)
        XCTAssertFalse(row(secondTitle).label.contains("Would use"), "The general Dinners tab has no selected batch.")
        optInToHomeSummary("adultHomeSummary.tonight")
        tap(app.navigationBars["Tonight"].buttons.firstMatch)
        tap(app.pantryToolsNavigationBar.buttons.firstMatch)
        tap(app.buttons[lotID])
        tap(app.buttons["pantry.batch.meals"])
        checkAmount("tonight.batch.available", "4 items", initiallyUpward: false)
        tap(app.buttons["pantryMeals.library"])
        checkAmount("tonight.batch.available", "4 items", initiallyUpward: false)
        XCTAssertFalse(home.exists, app.debugDescription)
        let first = match(firstTitle)
        let second = match(secondTitle, pickerID: global.picker)
        let firstResult = row(firstTitle)
        let headerCenter = CGVector(dx: 0.5, dy: 0.5)
        reveal(firstResult, requiredHit: headerCenter)
        XCTAssertTrue(firstResult.label.contains("Would use 2 of 4 items available"), firstResult.label)
        XCTAssertEqual(firstResult.value as? String, "Collapsed")
        firstResult.coordinate(withNormalizedOffset: headerCenter).tap()
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"), object: firstResult)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
        let follow = app.buttons["tonight.batch.followUp." + first.recipe]
        checkAmount("tonight.batch.used." + first.recipe, "2 items")
        checkAmount("tonight.batch.remaining." + first.recipe, "2 items")
        tap(follow)
        checkAmount("tonight.batch.secondRemaining." + second.recipe, "0 items")
        let secondMeal = element("tonight.batch.second." + second.recipe)
        XCTAssertTrue(secondMeal.exists, app.debugDescription)
        let fees = secondMeal.buttons["tonight.second.fees"]
        let cash = secondMeal.descendants(matching: .any).matching(identifier: "tonight.second.cash").firstMatch
        XCTAssertFalse(cash.exists, "Neither a package price nor an added charge has been reviewed")
        tap(fees)
        fill("1.25", into: "tonight.second.feeAmount")
        tap(app.buttons["Cancel"])
        XCTAssertFalse(cash.exists, "Cancel must discard the draft")
        tap(fees)
        fill("1.25", into: "tonight.second.feeAmount")
        tap(app.buttons["Use in estimate"])
        reveal(cash)
        XCTAssertTrue([cash.label, cash.value as? String ?? ""].joined(separator: " ").contains("$1.25"), cash.debugDescription)
        XCTAssertTrue(cash.label.contains("Known additional cash so far"), cash.debugDescription)
        XCTAssertTrue(secondMeal.staticTexts["Additional charges still need review."].exists)
        captureSystemScreen("Second meal – reviewed charge with package price still unknown")
        tap(app.buttons["Close second-meal suggestions"])
        tap(app.buttons["tonight.choose." + first.recipe])
        let prepare = app.buttons["Preview dinner choice"]
        XCTAssertTrue(prepare.isEnabled, app.debugDescription)
        tapVisibleFormRow(prepare, marker: "FINISH_PACKAGE_PREVIEW")
        let reviewHeading = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Review dinner choice")).firstMatch
        XCTAssertTrue(reviewHeading.waitForExistence(timeout: 10), app.debugDescription)
        // The matched-product review can put Cancel below the rows the list has loaded.
        let cancel = app.buttons["Cancel preview"]
        tapVisibleFormRow(cancel, marker: "FINISH_PACKAGE_CANCEL")
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["tonight.apply"].exists, app.debugDescription)
        restart()
        tap(app.pantryTab)
        tap(app.buttons[lotID])
        let restoredBacking = element(backingID)
        reveal(restoredBacking)
        XCTAssertEqual(restoredBacking.value as? String, "2 units")
        tap(app.buttons["pantry.batch.meals"])
        checkAmount("tonight.batch.available", "4 items", initiallyUpward: false)
        XCTAssertFalse(home.exists, app.debugDescription)
        tap(app.navigationBars["Dinners for this batch"].buttons.firstMatch)
        tap(app.navigationBars.buttons.firstMatch)
        openPopulatedPantryTonight()
        reveal(home)
        XCTAssertEqual(home.value as? String, "1")
    }

    func testPackedLunchKeepsTomorrowsBagAndChecksAfterRelaunch() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(element("dinnerStartPickup"))
        fill("Thursday groceries", into: "ledgerShopName")
        tap(element("ledgerCreateShop"))
        XCTAssertTrue(app.buttons["ledgerCreateShop"].waitForNonExistence(timeout: 10))
        func openBag() {
            // The save dismisses a sheet and replaces the Dinners root. A
            // drag during that transition can scroll past the first section.
            let route = app.buttons["dinner.packedMeals"]
            XCTAssertTrue(route.waitForExistence(timeout: 12))
            tapVisibleFormRow(route, marker: "PACKING_AGENDA")
            XCTAssertTrue(app.navigationBars["Breakfast & packed lunch"].waitForExistence(timeout: 10))
            let lunch = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "packing.lunch.me.")).firstMatch
            tapVisibleFormRow(lunch, marker: "PACKING_LUNCH")
        }
        openBag()
        fill("Pita and hummus", into: "packing.title", requireDone: true)
        fill("Pack one pita and hummus in my cold bag.", into: "packing.directions", requireDone: true)
        tap(app.buttons["packing.save"])
        let pack = app.buttons["packing.pack"]
        reveal(pack)
        XCTAssertFalse(pack.isEnabled)
        for step in ["portion", "storage", "gear"] {
            let button = app.buttons["packing." + step]
            tap(button)
            XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 8),
                          "Expected the saved check on \(step). Got \(button.debugDescription)")
        }
        XCTAssertTrue(pack.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        tap(pack)
        let morning = app.staticTexts["Come back here in the morning to confirm your bag."]
        reveal(morning)
        capture("Tomorrow's lunch is packed, with morning confirmation still pending")
        app.terminate()
        launch(reset: false)
        tap(app.tabBars.buttons["Dinners"])
        openBag()
        reveal(morning)
        XCTAssertFalse(app.buttons["packing.confirm"].exists)
        XCTAssertFalse(pack.exists)
    }

    func testUnmatchedFoodsSuggestAnOptionalFourthFoodWithoutReplacingTheOriginals() {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["three.start"])
        let names = ["Sliced bread", "Shredded cabbage", "Peas"]
        for (index, name) in names.enumerated() {
            let field = app.textFields["three.food.\(index)"]
            // After matching a form, its amount fields change the layout. Scroll the next
            // field clear of the pinned action instead of tapping a visible sliver.
            let center = CGVector(dx: 0.5, dy: 0.5)
            let pinnedAction = app.buttons["three.find"]
            reveal(field, requiredHit: center)
            if field.frame.maxY >= pinnedAction.frame.minY - 12 {
                scrollContent(upward: true, positioningDistance: scrollableArea().height * 0.4)
                reveal(field, requiredHit: center)
            }
            XCTAssertLessThan(field.frame.midY, pinnedAction.frame.minY)
            field.coordinate(withNormalizedOffset: center).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            field.typeText(name)
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        tap(app.buttons["three.find"])
        let question = app.staticTexts["three.recovery.question"]
        reveal(question)
        XCTAssertTrue(question.label.localizedCaseInsensitiveContains("eggs"))
        XCTAssertFalse(app.buttons["three.review"].exists)
        tap(app.buttons["three.recovery.skip"])
        XCTAssertTrue(question.waitForNonExistence(timeout: 5))
        tap(app.buttons["three.edit"])
        for (index, name) in names.enumerated() {
            let field = app.textFields["three.food.\(index)"]
            reveal(field)
            XCTAssertEqual(field.value as? String, name)
        }
    }

    func testTwoFoodsOfferDinnerBeforeSetupWithoutAnAmountOrAThirdFood() {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["three.start"])
        for (index, name) in ["Tomatoes", "Eggs"].enumerated() {
            let field = app.textFields["three.food.\(index)"]
            let center = CGVector(dx: 0.5, dy: 0.5)
            reveal(field, requiredHit: center)
            field.coordinate(withNormalizedOffset: center).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            field.typeText(name)
            tap(app.buttons["Done"].firstMatch)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        tap(app.buttons["three.find"])
        let first = app.staticTexts.matching(identifier: "three.preview.title").firstMatch
        reveal(first)
        XCTAssertTrue(first.label.contains("Tomato and egg scramble"))
        XCTAssertFalse(app.buttons["three.review"].exists)
        XCTAssertFalse(app.buttons["three.add"].exists)
        capture("Two names show a dinner before counting or shopping")
    }

    func testSpanishThreeFoodsKeepsUnknownAmountsOffTheListAtLargestText() {
        launch(reset: true, spanish: true, region: "MX", contentSize: .accessibilityExtraExtraExtraLarge)
        tap(app.pantryTab)
        tap(app.buttons["three.start"])
        for (index, name) in ["Huevos", "Tortillas", "Espinacas"].enumerated() {
            let field = app.textFields["three.food.\(index)"]
            let center = CGVector(dx: 0.5, dy: 0.5)
            reveal(field, requiredHit: center)
            // Keep the entire field visible before tapping at accessibility sizes.
            if field.frame.midY > app.frame.height * 0.65 {
                scrollContent(upward: true, positioningDistance: app.frame.height * 0.27)
            }
            field.coordinate(withNormalizedOffset: center).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            field.typeText(name)
            tap(app.buttons["Listo"].firstMatch)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        let find = app.buttons["three.find"]
        let center = CGVector(dx: 0.5, dy: 0.5)
        reveal(find, requiredHit: center)
        XCTAssertTrue(find.isEnabled)
        capture("Find dinners below the largest text fields")
        find.coordinate(withNormalizedOffset: center).tap()
        XCTAssertTrue(find.waitForNonExistence(timeout: 5))
        let dish = app.staticTexts.matching(identifier: "three.preview.title").firstMatch
        reveal(dish)
        XCTAssertTrue(dish.label.localizedCaseInsensitiveContains("espinacas"))
        XCTAssertFalse(app.buttons["three.review"].exists)
        capture("Discover a dish before measuring ingredients")
        reveal(app.buttons["three.checkAmount"].firstMatch)
        for name in ["Huevos", "Tortillas", "Espinacas"] {
            reveal(app.buttons.matching(identifier: "three.checkAmount").matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch)
        }
        XCTAssertFalse(app.buttons["three.review"].exists)
        capture("Check unknown amounts in Spanish at largest text")
        tap(app.buttons.matching(identifier: "three.checkAmount").matching(NSPredicate(format: "label CONTAINS %@", "Huevos")).firstMatch)
        let total = app.textFields["three.amount.0.1"]
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["three.food.1"].exists)
        capture("Check just the eggs")
        tap(total)
        total.typeText("6")
        tap(app.buttons["three.countDone"])
        XCTAssertTrue(app.buttons["three.countDone"].waitForNonExistence(timeout: 6))
        XCTAssertFalse(app.buttons["three.review"].exists)
    }

    func testThreeFoodsStartBeforeSetupAndReviewOnlyTheMissingIngredient() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["three.start"])
        reveal(app.textFields["three.food.0"])
        capture("Three foods before setup")
        for (index, name) in ["Cooked beans", "Tortillas", "Shredded cabbage"].enumerated() {
            let food = app.textFields["three.food.\(index)"]
            reveal(food)
            food.tap()
            food.typeText(name)
            tap(app.buttons["Done"].firstMatch)
            let field = app.textFields["three.amount.\(index).1"]
            reveal(field)
            field.tap()
            field.typeText(index == 1 ? "4" : "1")
            tap(app.buttons["Done"].firstMatch)
        }
        let stove = app.switches["I can use a stovetop"]
        reveal(stove)
        stove.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(stove.value as? String, "1")
        capture("Three foods and available amounts")
        tap(app.buttons["three.find"])
        XCTAssertTrue(app.staticTexts["Bean and cabbage wraps"].waitForExistence(timeout: 6))
        capture("Three foods with dinner and backup")
        tap(app.buttons["three.review"].firstMatch)
        XCTAssertTrue(app.buttons["three.add"].waitForExistence(timeout: 6))
        capture("Three foods review one grocery")
        tap(app.buttons["three.add"])
        XCTAssertTrue(app.buttons["three.add"].waitForNonExistence(timeout: 8))
        tap(app.tabBars.buttons["Shop"])
        reveal(app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Corn kernels")).firstMatch)
        capture("Three foods reached the working shopping list")
    }

    func testColdPantryLotSeparatesOneOuterPackageFromUnknownUsableContents() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.firstFood"])
        tap(app.buttons["Scan products"])
        fill("012345678905", into: "productBatch.code", requireDone: true)
        fill("Butter beans", into: "productBatch.label", requireDone: true, control: app.textViews["productBatch.label"])
        tap(app.buttons["productBatch.add"])
        let product = app.buttons["productBatch.row.0"]
        reveal(product)
        XCTAssertTrue(product.label.contains("contents unknown"), product.label)
        tap(product)
        enableSwitch("productBatch.oneUnknown")
        selectPackagePlace("pantry")
        let keep = app.buttons["productBatch.finishEditing"]
        XCTAssertEqual(keep.label, "Keep edits")
        tap(keep)
        XCTAssertTrue(product.label.contains("One package, contents unknown"), product.label)
        let confirmPackages = app.buttons["productBatch.showConfirmation"]
        XCTAssertTrue(confirmPackages.isHittable)
        confirmPackages.tap()
        let acknowledgement = app.switches["productBatch.received"]
        XCTAssertTrue(acknowledgement.isHittable)
        XCTAssertNotEqual(acknowledgement.value as? String, "1")
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        tap(app.buttons["productBatch.commit"])
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))

        restart()
        tap(app.tabBars.buttons["Pantry"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Butter beans")).firstMatch
        tap(lot)
        let summary = element("pantry.lotSummary")
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("Added as 1 package"), summary.label)
        XCTAssertTrue(summary.label.contains("Usable amount unknown"), summary.label)

        tap(app.navigationBars.buttons.firstMatch)
        tap(app.pantryToolButton("pantry.findPack"))
        let barcode = app.textFields["pack.find.code"]
        tap(barcode)
        barcode.typeText("012345678905")
        tap(app.buttons["pack.find.resolve"])
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pack.find.lot."))
        reveal(found.firstMatch)
        XCTAssertEqual(found.count, 1)
        XCTAssertTrue(found.firstMatch.label.contains("Butter beans"))
        XCTAssertFalse(app.buttons["pack.find.review"].exists, "The recorded batch already matches this barcode.")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pack.find.recent.")).firstMatch.exists,
                       "Recording a physical barcode must not invent an exact pack size.")
    }

    func testInvalidStickerDigitsKeepManualFoodFindableByNameAfterColdReturn() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.firstFood"])
        let addFoodForm = app.collectionViews.containing(.textField, identifier: "pantry.foodName")
        tap(addFoodForm.buttons["Scan products"])
        let digits = "020123400007"
        let name = "Store produce"
        fill(digits, into: "productBatch.code", requireDone: true)
        fill(name, into: "productBatch.label", requireDone: true, control: app.textViews["productBatch.label"])
        tap(app.buttons["productBatch.add"])
        tap(app.buttons["productBatch.row.0"])
        XCTAssertTrue(app.staticTexts["productBatch.codeNeedsReview"].waitForExistence(timeout: 5))
        XCTAssertEqual(element("productBatch.barcodeEvidence").value as? String, digits)
        enableSwitch("productBatch.oneUnknown")
        selectPackagePlace("fridge")
        tap(app.buttons["productBatch.finishEditing"])
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        tap(app.buttons["productBatch.commit"])
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))
        reveal(app.staticTexts["productBatch.findByName"])
        tap(app.buttons["pack.date.0"])
        XCTAssertTrue(app.navigationBars["Date or reminder"].waitForExistence(timeout: 5))
        tap(app.buttons["No visible date"])
        tap(app.buttons["Skip"])
        tap(app.buttons["productBatch.done"])
        XCTAssertTrue(app.navigationBars["My Pantry"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["pantry.foodName"].exists)

        restart()
        tap(app.tabBars.buttons["Pantry"])
        tap(app.pantryToolButton("pantry.findPack"))
        let code = app.textFields["pack.find.code"]
        tap(code)
        code.typeText(digits)
        tap(app.buttons["pack.find.resolve"])
        let message = app.staticTexts["Check the barcode digits and format, or search for the food by name."]
        reveal(message)
        XCTAssertFalse(app.textFields["pack.find.retailer"].exists)
        XCTAssertFalse(app.buttons["pack.find.review"].exists)
        let search = app.textFields["Product name"]
        tap(search)
        search.typeText(name)
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pack.find.lot.", name))
        reveal(lot.firstMatch)
        XCTAssertEqual(lot.count, 1)
    }

    func testUnknownPantryBarcodeCanBeReviewedCountedAndFoundAgain() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.apply"])
        let barcode = app.textFields["pack.find.code"]
        func openPantryLookup() {
            let find = app.pantryToolButton("pantry.findPack")
            XCTAssertTrue(find.waitForExistence(timeout: 10))
            let center = CGVector(dx: 0.5, dy: 0.5)
            reveal(find, requiredHit: center)
            let point = find.coordinate(withNormalizedOffset: center)
            XCTAssertTrue(scrollableArea(usingTabBarFrame: true).contains(point.screenPoint),
                          "The package lookup row must be visible below the navigation bar.")
            point.tap()
            XCTAssertTrue(barcode.waitForExistence(timeout: 10))
        }

        openPantryLookup()
        let resolve = app.buttons["pack.find.resolve"]
        let review = app.buttons["pack.find.review"]
        let remember = app.buttons["pack.remember"]
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pack.find.lot."))

        tap(barcode)
        barcode.typeText("012345678905")
        tap(resolve)
        tap(review)
        let evidence = element("productBatch.barcodeEvidence")
        XCTAssertTrue(evidence.waitForExistence(timeout: 8))
        XCTAssertTrue([evidence.label, evidence.value as? String ?? ""].joined().contains("012345678905"), evidence.debugDescription)
        let online = app.buttons["productBatch.lookup"]
        reveal(online)
        XCTAssertEqual(online.label, "Look up name and size online")
        XCTAssertTrue(app.staticTexts["Open Food Facts receives the barcode, the app version and your IP address. You can also enter the package details yourself."].exists)
        XCTAssertFalse(app.buttons["productBatch.cancelLookup"].exists)
        fill("Unsaved cereal", into: "productBatch.productName", requireDone: true)
        // The compact Form creates the Remember row after the editable package fields.
        for _ in 0..<8 {
            if remember.exists { break }
            scrollContent(upward: true, area: scrollableArea())
        }
        guard remember.exists else { return XCTFail("Missing pack confirmation in Review product: " + app.debugDescription) }
        XCTAssertFalse(remember.isEnabled, "A name alone cannot confirm an exact pack size.")
        let cancelLookup = app.buttons["productBatch.cancelLookupReview"]
        tap(cancelLookup)
        guard cancelLookup.waitForNonExistence(timeout: 8) else {
            return XCTFail("Cancel must close the package editor and return to the original barcode.")
        }
        tap(resolve)
        reveal(review)
        XCTAssertEqual(lots.count, 0)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Unsaved cereal")).firstMatch.exists)

        tap(review)
        let name = app.textFields["productBatch.productName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertNotEqual(name.value as? String, "Unsaved cereal")
        fill("Cereal box", into: "productBatch.productName", requireDone: true)
        fill("12", into: "productBatch.packSize", requireDone: true)
        fill("1", into: "productBatch.packCount", requireDone: true)
        tap(remember)
        selectPackagePlace("shelf")
        XCTAssertTrue(remember.wait(for: \.label, toEqual: "Correct remembered pack", timeout: 8))
        tap(app.buttons["productBatch.finishEditing"])
        enableSwitch("productBatch.received")
        verifyCancelablePackReview(named: "Cereal box, 12 units", attachment: "Scanner review - English")
        let commit = app.buttons["productBatch.commit"]
        reveal(commit)
        commit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))

        restart()
        tap(app.tabBars.buttons["Pantry"])
        openPantryLookup()
        tap(barcode)
        barcode.typeText("012345678905")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        tap(resolve)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        reveal(lots.firstMatch)
        XCTAssertEqual(lots.count, 1)
        XCTAssertTrue(lots.firstMatch.label.contains("Cereal box"), lots.firstMatch.label)
        XCTAssertTrue(lots.firstMatch.label.contains("12 units"), lots.firstMatch.label)
        XCTAssertFalse(review.exists)

        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        app.createEmptyShoppingList { tap($0) }
        let inStore = app.buttons["ledgerInStore"]
        guard inStore.waitForExistence(timeout: 10), inStore.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("Shop in store must be available on the opened pickup list.")
        }
        inStore.tap()
        tap(app.buttons["inStoreTripOptions"])
        tap(app.buttons["Buy this pack again"])
        tap(barcode)
        barcode.typeText("3017620422003")
        tap(resolve)
        reveal(app.staticTexts["No confirmed match. Search by product name or check the retailer."])
        XCTAssertFalse(review.exists, "Shopping lookup cannot start a pantry intake.")
    }

    private func verifyCancelablePackReview(named name: String, attachment: String, expectedPlace: String? = nil,
                                            file: StaticString = #filePath, line: UInt = #line) {
        let opener = app.buttons["productBatch.review"]
        let cancel = app.buttons["productBatch.cancelReview"]
        let commit = app.buttons["productBatch.commit"]
        XCTAssertTrue(opener.isHittable, file: file, line: line)
        XCTAssertTrue(opener.label.contains(name), file: file, line: line)
        let old = opener.frame
        opener.tap()
        XCTAssertTrue(element("productBatch.reviewPending").waitForExistence(timeout: 8), file: file, line: line)
        for y in [old.minY + 2, old.midY, old.maxY - 2] {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: old.midX, dy: y)).tap()
        }
        XCTAssertFalse(app.staticTexts["productBatch.saved"].exists, file: file, line: line)
        if let expectedPlace {
            let item = element("productBatch.reviewItem.0")
            XCTAssertTrue(item.waitForExistence(timeout: 5), file: file, line: line)
            XCTAssertTrue(item.label.contains(name) && item.label.contains(expectedPlace), item.label, file: file, line: line)
        }
        reveal(cancel)
        capture(attachment + " - confirmation and Cancel")
        func rect(_ frame: CGRect) -> [String: CGFloat] {
            ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
        }
        let geometry: [String: Any] = [
            "viewport": rect(app.frame), "openerBeforeReview": rect(old), "cancel": rect(cancel.frame),
            "commit": commit.exists ? rect(commit.frame) : [:],
            "pending": rect(element("productBatch.reviewPending").frame),
            "repeatedTaps": [old.minY + 2, old.midY, old.maxY - 2].map { ["x": old.midX, "y": $0] }
        ]
        if let data = try? JSONSerialization.data(withJSONObject: geometry, options: [.prettyPrinted, .sortedKeys]) {
            let item = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
            item.name = attachment + " - geometry.json"
            item.lifetime = .keepAlways
            add(item)
        }
        XCTAssertFalse(app.keyboards.firstMatch.exists, file: file, line: line)
        XCTAssertGreaterThanOrEqual(cancel.frame.height, 44, file: file, line: line)
        XCTAssertFalse(old.intersects(cancel.frame), file: file, line: line)
        cancel.tap()
        XCTAssertTrue(opener.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(opener.label.contains(name), file: file, line: line)
        XCTAssertFalse(commit.exists, file: file, line: line)
        capture(attachment + " - named review restored")
        opener.tap()
        XCTAssertTrue(element("productBatch.reviewPending").waitForExistence(timeout: 8), file: file, line: line)
        reveal(commit)
        XCTAssertTrue(commit.isHittable, file: file, line: line)
    }

    func testLivePackageResultCanScanAgainAndReviewTheDuplicateWithoutChangingStock() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--test-package-camera",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        let scan = app.buttons["productBatch.live"]
        tap(scan)
        let read = app.buttons["productBatch.fixtureRead"]
        tap(read)
        let result = element("productBatch.cameraResult")
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(result.label.contains("4006381333931"), result.label)
        let review = app.buttons["productBatch.cameraReview"]
        XCTAssertEqual(review.label, "Review package details")
        capture("Package camera - local result")
        tap(app.buttons["productBatch.cameraNext"])
        tap(read)
        XCTAssertTrue(result.waitForExistence(timeout: 8))
        XCTAssertTrue(result.label.contains("Already in this batch"), result.label)
        XCTAssertEqual(review.label, "Edit package count")
        capture("Package camera - repeated barcode")
        tap(review)
        let done = app.buttons["productBatch.finishEditing"]
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        tap(done)
        XCTAssertFalse(app.buttons["productBatch.row.1"].exists)
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
        tap(scan)
        tap(app.buttons["productBatch.cameraTypeBarcode"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["productBatch.code"].exists)
    }

    func testCameraRejectsOnlyNewReadAndReturnsToViewfinder() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--test-package-camera",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["productBatch.live"])
        let read = app.buttons["productBatch.fixtureRead"]
        tap(read)
        tap(app.buttons["productBatch.cameraReject"])
        XCTAssertTrue(read.waitForExistence(timeout: 8))
        tap(read)
        XCTAssertTrue(app.buttons["productBatch.cameraReject"].waitForExistence(timeout: 8))
        tap(app.buttons["productBatch.cameraNext"])
        tap(read)
        XCTAssertTrue(element("productBatch.cameraResult").label.contains("Already in this batch"))
        XCTAssertFalse(app.buttons["productBatch.cameraReject"].exists)
    }

    func testShelfScanKeepsSecondLocationAndOpensExactSavedBatch() throws {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.shelfCount"))
        tap(app.buttons["pantry.shelf.location"])
        tap(app.buttons["Fridge"])
        tap(app.buttons["Start shelf count"])
        tap(app.buttons["Add a found item"])
        tap(app.buttons["Scan products"])
        XCTAssertEqual(element("productBatch.shelf").label, "Counting in Fridge")
        let code = app.textFields["productBatch.code"]
        addTypedProduct("(01)04006381333931(10)A12(17)261202", using: code)
        tap(app.buttons["productBatch.row.0"])
        fill("Oat milk", into: "productBatch.productName", requireDone: true,
             control: app.textFields["productBatch.productName"])
        enableSwitch("productBatch.oneUnknown")
        closeReviewedProduct()
        addTypedProduct("(01)04006381333931(10)A19(17)261206", using: code)
        tap(app.buttons["productBatch.separateRepeated"])
        let keyboardDone = app.buttons["productBatch.editorDone"]
        if keyboardDone.waitForExistence(timeout: 2), keyboardDone.isHittable { keyboardDone.tap() }
        enableSwitch("productBatch.oneUnknown")
        selectPackagePlace("freezer")
        closeReviewedProduct()
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        tap(app.buttons["productBatch.commit"])
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 12))
        let freezer = app.buttons["productBatch.openLot.1"]
        reveal(freezer)
        XCTAssertTrue(freezer.label.contains("A19") && freezer.label.contains("Freezer") && freezer.label.contains("261206"), freezer.label)
        capture("Kitchen 4 - saved physical lots")
        tap(freezer)
        let lotBar = app.navigationBars["Oat milk"]
        XCTAssertTrue(lotBar.waitForExistence(timeout: 8),
                      "Opening the second saved batch must show its detail.")
        let amount = element("pantry.lotSummary")
        reveal(amount)
        XCTAssertTrue(amount.label.contains("Oat milk"), amount.label)
        let observation = element("pantry.observationDate")
        reveal(observation)
        XCTAssertFalse(observation.label.isEmpty)
        let placement = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Added to Freezer")).firstMatch
        XCTAssertTrue(placement.waitForExistence(timeout: 8), observation.debugDescription)
        let locationPrefix = "pantry.lotLocation."
        let location = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", locationPrefix)).firstMatch
        reveal(location)
        let freezerLotID = try XCTUnwrap(UUID(uuidString: String(location.identifier.dropFirst(locationPrefix.count))))
        let finishShelf = app.buttons["Finish shelf count"]
        let usedSome = app.buttons["pantry.voiceUsedSome"]
        reveal(usedSome)
        XCTAssertTrue(usedSome.isEnabled && usedSome.isHittable, usedSome.debugDescription)
        XCTAssertFalse(finishShelf.exists && finishShelf.isHittable, "The covered shelf must not receive taps through the batch detail.")
        usedSome.tap()
        tap(app.buttons["pantry.recordOneUse"])
        // Recording a use changes the row height. Keep its activation point
        // below the batch's navigation bar after the list settles.
        tapVisibleFormRow(app.buttons["pantry.usageHistory"], marker: "BATCH_HISTORY_TAP")
        let count = element("pantry.usageCount")
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(count.label.hasSuffix(", 1") || count.value as? String == "1", count.debugDescription)
        XCTAssertFalse(element("pantry.usageEvent.1").exists)
        tap(app.navigationBars["Usage history"].buttons.element(boundBy: 0))
        XCTAssertTrue(lotBar.waitForExistence(timeout: 8))
        reveal(location)
        XCTAssertEqual(location.identifier, locationPrefix + freezerLotID.uuidString)
        let recount = app.buttons["pantry.recount"]
        reveal(recount)
        XCTAssertEqual(recount.label, "Record how much is left")
        // A found-item editor is still underneath this scan. Only the
        // freezer batch may own the recount or dismiss its review.
        recount.tap()
        tap(app.buttons["pantry.addOne"])
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.cancelReview"])
        let proposed = app.textFields["pantry.amount"]
        XCTAssertTrue(proposed.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(proposed.value as? String, "1")
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        XCTAssertTrue(lotBar.waitForExistence(timeout: 10))
        reveal(location, initiallyUpward: false)
        XCTAssertEqual(location.identifier, locationPrefix + freezerLotID.uuidString)
        reveal(amount, initiallyUpward: false)
        XCTAssertTrue(amount.label.contains("1 unit"), amount.debugDescription)
        tap(lotBar.buttons.element(boundBy: 0))
        XCTAssertTrue(app.navigationBars["Scan products"].waitForExistence(timeout: 8))
        let fridge = app.buttons["productBatch.openLot.0"]
        reveal(fridge)
        XCTAssertTrue(fridge.label.contains("A12") && fridge.label.contains("Fridge") && fridge.label.contains("261202"), fridge.label)
        tap(app.buttons["productBatch.done"])
        reveal(finishShelf)
        XCTAssertTrue(finishShelf.isEnabled && finishShelf.isHittable, "The original shelf must be actionable again when the scan closes.")
        let reviewed = app.buttons["pantry.shelf.reviewedBatches"]
        reveal(reviewed)
        XCTAssertEqual(reviewed.label, "Reviewed batches")
        XCTAssertEqual(reviewed.value as? String, "Collapsed")
        XCTAssertGreaterThanOrEqual(reviewed.frame.height, 44)
        XCTAssertGreaterThanOrEqual(reviewed.frame.width, 44)
        reviewed.tap()
        XCTAssertEqual(reviewed.value as? String, "Expanded")
        XCTAssertTrue(app.staticTexts["Oat milk"].waitForExistence(timeout: 8))
        restart()
        tap(app.pantryTab)
        tap(app.pantryToolButton("pantry.findPack"))
        let barcode = app.textFields["pack.find.code"]
        tap(barcode)
        barcode.typeText("(01)04006381333931(10)A19")
        tap(app.buttons["pack.find.resolve"])
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pack.find.lot."))
        reveal(found.firstMatch)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found.firstMatch.identifier, "pack.find.lot." + freezerLotID.uuidString,
                       "The GS1 lot must reopen the same physical batch after relaunch.")
        XCTAssertTrue(found.firstMatch.label.contains("Freezer") && found.firstMatch.label.contains("A19"))
        tap(found.firstMatch)
        tap(app.buttons["pantry.usageHistory"])
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(count.label.hasSuffix(", 1") || count.value as? String == "1", count.debugDescription)
        XCTAssertFalse(element("pantry.usageEvent.1").exists)

    }

    func testSameBarcodeWithDifferentLotGoesToSeparatePackageReview() {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        let field = app.textFields["productBatch.code"]
        addTypedProduct("(01)04006381333931(10)LOTA(17)270401", using: field)
        addTypedProduct("(01)04006381333931(10)LOTB(17)270501", using: field)
        let message = app.staticTexts["productBatch.inputStatus"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        XCTAssertEqual(message.label, "The lot or date differs. Review this package separately.")
        XCTAssertFalse(app.buttons["productBatch.countOneMore"].exists)
        capture("Same trade item with a different lot and date - separate review")
        tap(app.buttons["productBatch.separateRepeated"])
        let done = app.buttons["productBatch.editorDone"]
        if done.waitForExistence(timeout: 3), done.isHittable { done.tap() }
        let barcode = element("productBatch.barcodeEvidence")
        reveal(barcode)
        XCTAssertTrue([barcode.label, barcode.value as? String ?? ""].joined().contains("LOTB"), barcode.debugDescription)
        tap(app.buttons["productBatch.finishEditing"])
        reveal(app.buttons["productBatch.row.1"])
        XCTAssertTrue(app.buttons["productBatch.row.0"].exists)
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
    }

    func testKnownRepeatPackageCountsOnceAndCanUndoOnSameScreen() {
        verifyRepeatCount(spanish: false)
    }

    func testSpanishLargestTypeRepeatPackageNamesCountAndUndo() {
        verifyRepeatCount(spanish: true)
    }

    private func verifyRepeatCount(spanish: Bool) {
        let name = spanish ? "Avena" : "Rolled oats"
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--test-package-camera",
                               "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        if spanish { app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue] }
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        addTypedProduct("4006381333931", using: app.textFields["productBatch.code"])
        tap(app.buttons["productBatch.latestReview"])
        fill(name, into: "productBatch.productName", requireDone: true, control: app.textFields["productBatch.productName"])
        fill("300", into: "productBatch.packSize", requireDone: true, control: app.textFields["productBatch.packSize"])
        fill("1", into: "productBatch.packCount", requireDone: true, control: app.textFields["productBatch.packCount"])
        selectPackagePlace("pantry")
        tap(app.buttons["productBatch.finishEditing"])
        tap(app.buttons["productBatch.live"])
        tap(app.buttons["productBatch.fixtureRead"])

        let status = element("productBatch.cameraResult")
        let increment = app.buttons["productBatch.cameraCountOneMore"]
        let undo = app.buttons["productBatch.cameraUndoOneMore"]
        let one = spanish ? "1 paquete en este borrador" : "1 package in this draft"
        let two = spanish ? "2 paquetes en este borrador" : "2 packages in this draft"
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertTrue(status.label.contains(name) && status.label.contains("300") && status.label.contains(one), status.label)
        XCTAssertEqual(increment.label, spanish ? "Contar un paquete más" : "Count one more package")
        XCTAssertEqual(undo.label, spanish ? "Deshacer el último paquete" : "Undo last package")
        XCTAssertEqual(app.buttons["productBatch.cameraSeparate"].label, spanish ? "Separar por lote o fecha" : "Separate batch or date")
        XCTAssertFalse(undo.isEnabled)
        reveal(increment)
        XCTAssertGreaterThanOrEqual(increment.frame.height, 44)
        let before = increment.frame
        increment.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        XCTAssertTrue(increment.wait(for: \.isEnabled, toEqual: false, timeout: 5))
        XCTAssertTrue(status.label.contains(two), status.label)
        XCTAssertEqual(increment.frame.midY, before.midY, accuracy: 2)
        XCTAssertTrue(undo.isEnabled)
        capture(spanish ? "Recuento y deshacer - es-MX AX5" : "Two packages in the draft - on-camera Undo")
        tap(undo)
        XCTAssertTrue(status.label.contains(one), status.label)
        XCTAssertFalse(undo.isEnabled)
        tap(increment)
        XCTAssertTrue(status.label.contains(two), status.label)
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
        app.terminate()

        launch(reset: false, spanish: spanish, region: spanish ? "MX" : "US",
               contentSize: spanish ? .accessibilityExtraExtraExtraLarge : nil)
        tap(app.pantryTab)
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        XCTAssertEqual(lots.count, 0)
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["productBatch.resume"])
        let resumed = element("productBatch.inputStatus")
        reveal(resumed)
        XCTAssertTrue(resumed.label.contains(two), resumed.label)
        let resumedUndo = app.buttons["productBatch.undoOneMore"]
        XCTAssertTrue(resumedUndo.isEnabled)
        if spanish {
            tap(resumedUndo)
            XCTAssertTrue(resumed.label.contains(one), resumed.label)
        } else {
            enableSwitch("productBatch.received")
            tap(app.buttons["productBatch.review"])
            tap(app.buttons["productBatch.commit"])
            XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))
            restart()
            tap(app.pantryTab)
            let oats = lots.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            reveal(oats)
            XCTAssertTrue(oats.label.components(separatedBy: "Batch ").first?.contains("600 units") == true, oats.label)
        }
    }

    func testMexicanSpanishPantryReviewCancelKeepsUnknownContentsUnrecorded() {
        launch(reset: true, spanish: true, region: "MX", contentSize: .accessibilityExtraExtraExtraLarge)
        tap(app.tabBars.buttons["Despensa"])
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        capture("Scanner intake - es-MX AX5 - package source")
        addTypedProduct("Avena", using: app.textViews["productBatch.label"])
        let latest = app.buttons["productBatch.latestReview"]
        reveal(latest)
        XCTAssertEqual(latest.label, "Revisar los datos del paquete")
        XCTAssertGreaterThanOrEqual(latest.frame.height, 44)
        let scanNext = app.buttons["productBatch.live"]
        XCTAssertEqual(scanNext.label, "Escanear el siguiente código")
        capture("Scanner intake - es-MX AX5 - latest product")
        reveal(scanNext, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue(scanNext.isHittable)
        XCTAssertGreaterThanOrEqual(scanNext.frame.height, 44)
        tap(latest)
        enableSwitch("productBatch.oneUnknown")
        tap(app.buttons["productBatch.finishEditing"])
        let place = app.buttons["productBatch.missingPlace.0"]
        // At AX5 the pinned review bar can cover all but a sliver of this
        // row. XCTest can report it as hittable and tap the bar instead.
        guard revealFormRowCenter(place, above: nil) != nil else { return }
        XCTAssertEqual(place.label, "Lugar para Avena")
        XCTAssertFalse(app.switches["productBatch.received"].exists)
        XCTAssertFalse(app.buttons["productBatch.review"].isEnabled)
        capture("Scanner review - es-MX AX5 - choose a place for the named package")
        tapVisibleFormRow(place, marker: "OPEN_PACKAGE_PLACE")
        let shelf = app.buttons["pantry.place.shelf"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 5))
        tap(app.navigationBars["Lugar de almacenamiento"].buttons["Cancelar"])
        XCTAssertTrue(shelf.waitForNonExistence(timeout: 5))
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        XCTAssertFalse(app.switches["productBatch.received"].exists)
        tapVisibleFormRow(place, marker: "REOPEN_PACKAGE_PLACE")
        XCTAssertTrue(shelf.waitForExistence(timeout: 5))
        tap(shelf)
        XCTAssertTrue(shelf.waitForNonExistence(timeout: 5))
        XCTAssertTrue(place.waitForNonExistence(timeout: 5))
        tap(app.buttons["productBatch.showConfirmation"])
        let received = app.switches["productBatch.received"]
        XCTAssertEqual(received.value as? String, "0", "Opening confirmation must leave the decision to the shopper.")
        enableSwitch("productBatch.received", position: { self.reveal($0, requiredHit: CGVector(dx: 0.92, dy: 0.5)) })
        verifyCancelablePackReview(named: "Avena", attachment: "Scanner review - es-MX AX5", expectedPlace: "Repisa")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
        if app.buttons["productBatch.review"].exists {
            XCTAssertFalse(app.buttons["productBatch.review"].isEnabled)
        }
        app.terminate()
        launch(reset: false, spanish: true, region: "MX")
        tap(app.tabBars.buttons["Despensa"])
        tap(app.pantryToolButton("pantry.findPack"))
        let search = app.textFields["pack.find.name"]
        tap(search)
        search.typeText("Avena")
        XCTAssertTrue(app.staticTexts["pack.find.noBatches"].waitForExistence(timeout: 5))
    }

    func testConfirmedPackAtHomeFindsOnlyItsTwoPhysicalBatchesAfterRelaunch() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tapVisibleFormRow(app.buttons["pantry.setup.apply"])
        XCTAssertTrue(app.pantryToolsNavigationBar.waitForExistence(timeout: 20))
        tap(app.buttons["pantry.productBatch"])
        let code = app.textFields["productBatch.code"]
        addTypedProduct("012345000058", using: code)
        tap(app.buttons["productBatch.row.0"])
        fill("Small bean can", into: "productBatch.productName", requireDone: true, control: app.textFields["productBatch.productName"])
        fill("1", into: "productBatch.packSize", requireDone: true, control: app.textFields["productBatch.packSize"])
        fill("2", into: "productBatch.packCount", requireDone: true, control: app.textFields["productBatch.packCount"])
        let remember = app.buttons["pack.remember"]
        reveal(remember)
        XCTAssertEqual(remember.label, "Remember this exact pack")
        tap(remember)
        XCTAssertTrue(remember.wait(for: \.label, toEqual: "Correct remembered pack", timeout: 8), app.debugDescription)
        selectPackagePlace("cupboard")
        closeReviewedProduct()
        tap(app.buttons["pack.separate.0"])
        closeReviewedProduct()
        let source = app.buttons["pack.source"]
        let sourceValue = CGVector(dx: 0.8, dy: 0.5)
        reveal(source, initiallyUpward: false, requiredHit: sourceValue)
        source.coordinate(withNormalizedOffset: sourceValue).tap()
        let countedAtHome = app.buttons["Counted at home"]
        XCTAssertTrue(countedAtHome.waitForExistence(timeout: 5))
        countedAtHome.tap()
        XCTAssertFalse(app.textFields["productBatch.merchant"].exists)
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        tap(app.buttons["productBatch.commit"])
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["pack.date.0"].exists)
        XCTAssertTrue(app.buttons["pack.date.1"].exists)
        restart()
        tap(app.tabBars.buttons["Pantry"])
        tap(app.pantryToolButton("pantry.findPack"))
        let barcode = app.textFields["pack.find.code"]
        tap(barcode); barcode.typeText("0012345000058")
        tap(app.buttons["pack.find.resolve"])
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pack.find.lot."))
        reveal(lots.firstMatch)
        XCTAssertEqual(lots.count, 2)
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
    }

    func testProductBatchManualBarcodeRepeatNeedsTwoPackagesAndConfirmedFoodSurvivesRelaunch() {
        launch(reset: true, privateRecovery: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        let wraps = lots.matching(NSPredicate(format: "label BEGINSWITH %@", "Wraps"))
        reveal(wraps.firstMatch)
        XCTAssertEqual(wraps.count, 1)
        let originalWrapsID = wraps.firstMatch.identifier
        let originalWrapsLabel = wraps.firstMatch.label
        XCTAssertTrue(originalWrapsLabel.components(separatedBy: "Batch ").first?.contains("6 units") == true,
                      originalWrapsLabel)
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["pack.source"])
        tap(app.buttons["Received purchase"])
        let code = app.textFields["productBatch.code"]
        addTypedProduct("LOCAL-OATS", using: code)
        let firstResult = element("productBatch.latestProduct")
        reveal(firstResult)
        XCTAssertTrue(firstResult.label.contains("LOCAL-OATS"), firstResult.label)
        XCTAssertEqual(app.buttons["productBatch.live"].label, "Scan next barcode")
        XCTAssertFalse(app.buttons["productBatch.commit"].exists)
        addTypedProduct("LOCAL-OATS", using: code)
        let duplicate = app.staticTexts["productBatch.inputStatus"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5))
        XCTAssertTrue(duplicate.label.contains("Already in this batch"))
        XCTAssertFalse(app.buttons["productBatch.row.1"].exists)
        let editCount = app.buttons["productBatch.editRepeated"]
        reveal(editCount)
        XCTAssertEqual(editCount.label, "Edit package count")
        capture("Scanner intake - repeated barcode")
        tap(editCount)
        let editorDone = app.buttons["productBatch.editorDone"]
        if editorDone.waitForExistence(timeout: 3), editorDone.isHittable { editorDone.tap() }
        fill("Rolled oats", into: "productBatch.productName", requireDone: true, control: app.textFields["productBatch.productName"])
        fill("1", into: "productBatch.packSize", requireDone: true, control: app.textFields["productBatch.packSize"])
        fill("2", into: "productBatch.packCount", requireDone: true, control: app.textFields["productBatch.packCount"])
        tap(app.buttons["productBatch.stockAction"])
        tap(app.buttons["Add a separate physical batch"])
        selectPackagePlace("cupboard")
        closeReviewedProduct()

        let label = app.textViews["productBatch.label"]
        addTypedProduct("Wraps", using: label)
        let latestWraps = element("productBatch.latestProduct")
        reveal(latestWraps)
        XCTAssertTrue(latestWraps.label.contains("Wraps"), latestWraps.label)
        tap(app.buttons["productBatch.latestReview"])
        fill("8", into: "productBatch.packSize", requireDone: true, control: app.textFields["productBatch.packSize"])
        fill("1", into: "productBatch.packCount", requireDone: true, control: app.textFields["productBatch.packCount"])
        fill("6", into: "productBatch.usable", requireDone: true, control: app.textFields["productBatch.usable"])
        tap(app.buttons["productBatch.stockAction"])
        let deliveredWraps = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Link delivery: Wraps")).firstMatch
        XCTAssertTrue(deliveredWraps.waitForExistence(timeout: 5))
        XCTAssertTrue(deliveredWraps.label.contains("8 units"), deliveredWraps.label)
        tap(deliveredWraps)
        closeReviewedProduct()
        let store = app.textFields["productBatch.merchant"]
        tap(store); store.typeText("Market")
        tap(app.buttons["productBatch.keyboardDone"])
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        XCTAssertTrue(app.buttons["productBatch.commit"].waitForExistence(timeout: 8))
        let linkReview = app.descendants(matching: .any).matching(NSPredicate(format:
            "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Link evidence to the delivered batch", "Received 8 units", "Usable 6 units")).firstMatch
        reveal(linkReview)
        tap(app.buttons["productBatch.cancelReview"])
        let oatsDraft = app.buttons["productBatch.row.0"]
        reveal(oatsDraft)
        XCTAssertTrue(oatsDraft.label.contains("Rolled oats"), oatsDraft.label)
        XCTAssertTrue(oatsDraft.label.contains("2 units"), oatsDraft.label)
        tap(app.buttons["productBatch.review"])
        tap(app.buttons["productBatch.commit"])
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        tap(app.pantryTab)
        let oats = lots.matching(NSPredicate(format: "label BEGINSWITH %@", "Rolled oats"))
        reveal(oats.firstMatch)
        XCTAssertEqual(oats.count, 1)
        XCTAssertTrue(oats.firstMatch.label.components(separatedBy: "Batch ").first?.contains("2 units") == true,
                      oats.firstMatch.label)
        reveal(wraps.firstMatch)
        XCTAssertEqual(wraps.count, 1)
        XCTAssertEqual(wraps.firstMatch.identifier, originalWrapsID)
        XCTAssertEqual(wraps.firstMatch.label, originalWrapsLabel)
        capture("Two new oats packages and the original six usable wraps after relaunch")
    }

#if NATIVE_PRODUCT_BATCH_PHOTOS
    // The qualification device is seeded with the three dated images from scripts/fixtures/pantry_product_photos.swift.
    func testSelectedPhotosAndBarcodeAreEditedTogetherAndOnlyConfirmedPackagesPersist() {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["pack.source"])
        tap(app.buttons["Received purchase"])
        enableSwitch("productBatch.photoConsent")

        func choose(day: Int) {
            tap(app.buttons["productBatch.photo"])
            let asset = app.images.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS[c] %@",
                "PXGGridLayout-Info", "March " + String(day))).firstMatch
            XCTAssertTrue(asset.waitForExistence(timeout: 30), app.debugDescription)
            asset.tap()
            XCTAssertTrue(asset.waitForNonExistence(timeout: 12))
        }

        func edit(_ ordinal: Int, from label: String, name: String, size: String, count: String, skip: Bool = false) {
            let item = app.buttons["productBatch.row." + String(ordinal)]
            // The current scan sits at the top. Earlier product rows can
            // still be outside the lazy form until the shopper scrolls.
            reveal(item)
            XCTAssertTrue(item.label.localizedCaseInsensitiveContains(label), item.label)
            tap(item)
            fill(name, into: "productBatch.productName", replacing: true, control: app.textFields["productBatch.productName"])
            fill(size, into: "productBatch.packSize", replacing: true, control: app.textFields["productBatch.packSize"])
            fill(count, into: "productBatch.packCount", control: app.textFields["productBatch.packCount"])
            if !skip { selectPackagePlace("pantry") }
            if skip {
                let toggle = app.switches["productBatch.include"]
                reveal(toggle, initiallyUpward: false)
                toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
                XCTAssertEqual(toggle.value as? String, "0")
            }
            closeReviewedProduct()
        }

        choose(day: 10)
        edit(0, from: "LENTILS", name: "Green lentils", size: "400", count: "1")
        choose(day: 11)
        edit(1, from: "RICE", name: "Brown rice", size: "2", count: "1", skip: true)
        choose(day: 12)
        let third = app.buttons["productBatch.row.2"]
        tap(third)
        let evidence = element("productBatch.barcodeEvidence")
        XCTAssertTrue(evidence.waitForExistence(timeout: 5))
        XCTAssertEqual(evidence.value as? String, "3017620422003")
        closeReviewedProduct()
        choose(day: 12)
        let duplicate = element("productBatch.inputStatus")
        XCTAssertTrue(duplicate.waitForExistence(timeout: 12))
        XCTAssertTrue(duplicate.label.contains("Already in this batch"), duplicate.label)
        reveal(third)
        XCTAssertFalse(app.buttons["productBatch.row.3"].exists)
        edit(2, from: "JAR", name: "Reviewed bean jar", size: "375", count: "2")
        fill("Market", into: "productBatch.merchant", control: app.textFields["productBatch.merchant"])
        enableSwitch("productBatch.received")
        tap(app.buttons["productBatch.review"])
        let commit = app.buttons["productBatch.commit"]
        reveal(commit)
        capture("Two photos and repeated barcode after edited batch review")
        tap(commit)
        XCTAssertTrue(app.staticTexts["productBatch.saved"].waitForExistence(timeout: 8))
        restart()
        tap(app.pantryTab)
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        for (name, quantity) in [("Green lentils", "400"), ("Reviewed bean jar", "750")] {
            let lot = lots.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            reveal(lot)
            XCTAssertTrue(lot.label.contains(quantity), lot.label)
        }
        XCTAssertFalse(lots.matching(NSPredicate(format: "label CONTAINS %@", "Brown rice")).firstMatch.exists)
        capture("Confirmed private food after relaunch")
    }
#endif

    func testFirstPantryReceiptCanCloseWithoutSavingFood() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        XCTAssertTrue(app.buttons["pantry.setup.firstFood"].waitForExistence(timeout: 8))
        tap(app.buttons["pantry.setup.receipt"])
        let receipt = app.navigationBars["Add a receipt"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["pantry.foodName"].exists)
        capture("Market Journal - Receipt first use")
        tap(receipt.buttons["Close"])
        XCTAssertTrue(app.buttons["pantry.add"].waitForExistence(timeout: 8))
        reveal(app.staticTexts["No food recorded here."])
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot.")).count, 0)

        app.terminate()
        launch(reset: false)
        tap(app.tabBars.buttons["Pantry"])
        reveal(app.staticTexts["No food recorded here."])
        XCTAssertFalse(receipt.exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot.")).count, 0)
    }

    func testSpanishReceiptPrintedUnitHintWrapsAtExtraLarge() {
        launch(reset: true, spanish: true, contentSize: .extraLarge)
        tap(app.tabBars.buttons["Despensa"])
        tap(app.buttons["pantry.setup.receipt"])
        let screenshot = app.buttons["receipt.chooseScreenshot"]
        XCTAssertTrue(screenshot.waitForExistence(timeout: 8))
        XCTAssertEqual(screenshot.label, "Elegir foto o captura de pantalla")
        XCTAssertTrue(screenshot.isHittable)
        XCTAssertFalse(app.buttons["receipt.draft.resume"].exists)
        let openFile = app.buttons["receipt.document"]
        reveal(openFile)
        XCTAssertTrue(openFile.label.hasPrefix("Abrir archivo"), openFile.label)
        XCTAssertTrue(openFile.label.contains("Elige un PDF, una imagen o un archivo de texto en Archivos."), openFile.label)
        receiptTap(openFile)
        XCTAssertTrue(app.navigationBars["Abrir archivo"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["receipt.document.close"])
        receiptTap(app.buttons["receipt.scan"])
        let wording = app.textViews["scan.sourceEditor"]
        let currencyExample = app.staticTexts["scan.receipt.currencyExample"]
        reveal(currencyExample)
        XCTAssertTrue(currencyExample.label.contains("Frijoles negros MXN 24.00"), currencyExample.label)
        receiptTap(wording, initiallyUpward: false)
        wording.typeText("Maiz seco 2 paquetes $4.82")
        receiptTap(app.buttons["scan.sourceDone"])
        receiptTap(app.buttons["Revisar líneas impresas"])

        let amountExample = app.staticTexts["scan.receipt.printedAmountExample"]
        reveal(amountExample)
        XCTAssertTrue(amountExample.label.contains("MXN 24.00"), amountExample.label)
        let quantity = app.textFields["Cantidad impresa (opcional)"]
        let input = CGVector(dx: 0.5, dy: 0.7)
        reveal(quantity, requiredHit: input)
        quantity.coordinate(withNormalizedOffset: input).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let expectedQuantity = "2 paquetes"
        app.typeText(expectedQuantity)
        let completeQuantity = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expectedQuantity), object: quantity)
        XCTAssertEqual(XCTWaiter.wait(for: [completeQuantity], timeout: 3), .completed,
                       "The printed quantity must contain the complete entry.")
        receiptTap(app.buttons["scan.sourceDone"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        let hint = app.staticTexts["scan.receipt.printedQuantityHint"]
        reveal(hint, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertEqual(hint.label, "Escribe «2 unidades» para contar alimentos individuales o una medida como «500 g». Si solo sabes cuántos envases hay, deja el campo vacío.")
        let frame = hint.frame
        let font = UIFont.preferredFont(forTextStyle: .subheadline,
                                       compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraLarge))
        let required = (hint.label as NSString).boundingRect(
            with: CGSize(width: frame.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
        capture("Spanish receipt unit guide at Extra Large")
        XCTAssertGreaterThanOrEqual(frame.height + 2, required.height, "The visible hint must contain the entire unit example")
    }

    func testLargestTypePantryLocationUsesFullWidthAndAmountRowCenterAcceptsInput() {
        launch(reset: true, region: "CA", contentSize: .accessibilityExtraExtraExtraLarge)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.firstFood"])
        fill("Sandwich bread", into: "pantry.foodName", useVisibleCenter: true)
        let location = app.buttons["pantry.foodLocation"]
        reveal(location)
        XCTAssertEqual(location.label, "Storage place")
        XCTAssertEqual(location.value as? String, "Choose a place")
        // On the 375-point SE the compressed two-column control was 271.5 points tall.
        XCTAssertLessThan(location.frame.height, 250)
        app.choosePantryPlace("freezer")
        XCTAssertEqual(location.value as? String, "Freezer")
        fill("2", into: "pantry.amount", useVisibleCenter: true, initiallyUpward: false)
        XCTAssertEqual(app.textFields["pantry.amount"].value as? String, "2")
        tap(app.buttons["pantry.review"])

        let readout = element("pantry.reviewLocation")
        reveal(readout)
        let description = readout.label + " " + (readout.value as? String ?? "")
        XCTAssertTrue(description.contains("Storage place"))
        XCTAssertTrue(description.contains("Freezer"))
        XCTAssertLessThan(readout.frame.height, 250)
        capture("AX5 pantry reviewed location")
    }

    func testPantrySearchPreservesTheQueryAcrossLocationsAndOpensTheExactBatch() {
        launch(reset: true)
        tap(app.pantryTab)
        let first = app.buttons["pantry.setup.firstFood"]
        XCTAssertTrue(first.waitForExistence(timeout: 12))
        capture("Pantry first visit")
        for (index, item) in ["Green beans", "Brown rice"].enumerated() {
            tap(index == 0 ? first : app.buttons["pantry.add"])
            let food = app.textFields["pantry.foodName"]
            XCTAssertTrue(food.wait(for: \.isHittable, toEqual: true, timeout: 12))
            fill(item, into: "pantry.foodName", control: food)
            if index == 0 {
                let addOne = app.buttons["pantry.addOne"]
                tap(addOne)
                tap(addOne)
                XCTAssertEqual(app.textFields["pantry.amount"].value as? String, "2")
            }
            app.choosePantryPlace(index == 0 ? "fridge" : "cupboard")
            if index == 0 { capture("Pantry food entry") }
            tap(app.buttons["pantry.review"])
            let confirm = app.buttons["pantry.confirm"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 8))
            if index == 0 { capture("Pantry food review") }
            tap(confirm)
            XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        }

        let search = app.textFields["pantry.search"]
        reveal(search, initiallyUpward: false)
        capture("Pantry two locations")
        tap(app.buttons["pantry.locationFilter"])
        tap(app.buttons["Fridge"])
        tap(search)
        search.typeText("rice\n")
        let widen = app.buttons["pantry.search.allLocations"]
        XCTAssertTrue(widen.waitForExistence(timeout: 8))
        let count = app.staticTexts["pantry.resultCount"]
        XCTAssertEqual(count.label, "0 batches")
        capture("Pantry expand search")
        tap(widen)
        XCTAssertEqual(search.value as? String, "rice")
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        let rice = lots.matching(NSPredicate(format: "label CONTAINS %@", "Brown rice")).firstMatch
        XCTAssertTrue(rice.waitForExistence(timeout: 8))
        XCTAssertEqual(lots.count, 1)
        XCTAssertEqual(count.label, "1 batch")
        XCTAssertTrue(rice.label.localizedCaseInsensitiveContains("amount unknown"))
        capture("Pantry search result")
        tap(rice)
        let detail = app.navigationBars["Brown rice"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        capture("Pantry batch details")
        tap(detail.buttons.firstMatch)
        tap(app.buttons["pantry.search.clear"])
        XCTAssertTrue(lots.matching(NSPredicate(format: "label CONTAINS %@", "Green beans")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["pantry.locationFilter"].value as? String, "All locations")
    }

    func testPrivatePantryFromEmptyShopSavesFoodAndReopensAfterRelaunch() throws {
        launch(reset: true)
        tap(app.tabBars.buttons["Shop"])
        var pantry: XCUIElement { app.shopToolButton("shop.myPantry") }
        XCTAssertTrue(pantry.waitForExistence(timeout: 12), "Pantry entry is missing from the empty Shop")
        pantry.tap()
        tap(app.buttons["pantry.setup.firstFood"])
        let name = app.textFields["pantry.foodName"]
        tap(name); name.typeText("Dry lentils")
        let amount = app.textFields["pantry.amount"]
        tap(amount); amount.typeText("2")
        if app.keyboards.buttons["Done"].exists { app.keyboards.buttons["Done"].tap() }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Dry lentils")).firstMatch
        XCTAssertTrue(lot.waitForExistence(timeout: 10))
        let savedLot = app.buttons[lot.identifier]
        tap(lot)
        let detail = app.navigationBars["Dry lentils"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8), "The saved lot must open from the Shop pantry")
        tap(app.buttons["pantry.unmeasuredCount"])
        tap(app.buttons["Some left"])
        let confirm = app.buttons["pantry.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8), "Changing a lot requires an explicit review")
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        tap(detail.buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["My Pantry"].waitForExistence(timeout: 8))
        reveal(savedLot)
        XCTAssertTrue(savedLot.label.contains("Some left — amount unknown"))
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(pantry.waitForExistence(timeout: 12), "Pantry entry is missing after relaunch")
        pantry.tap()
        XCTAssertTrue(app.navigationBars["My Pantry"].waitForExistence(timeout: 8))
        reveal(savedLot)
        XCTAssertTrue(savedLot.label.contains("Some left — amount unknown"))
        XCTAssertFalse(app.buttons["pantry.setup.apply"].exists)
        capture("Restored pantry lot with unmeasured amount")
    }

    func testPrivateLotPrintedWordingCanBeReviewedReopenedInSpanishAndRemoved() throws {
        func detailRow(_ title: String, showing value: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "(label BEGINSWITH %@ AND label CONTAINS %@) OR (label == %@ AND value CONTAINS %@)",
                                                  title + ", ", value, title, value)).firstMatch
        }

        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        let firstFood = app.buttons["pantry.setup.firstFood"]
        XCTAssertTrue(firstFood.waitForExistence(timeout: 10))
        tapVisibleFormRow(firstFood, marker: "ADD_LOT_FOR_PRINTED_DATE")
        fill("Green lentils", into: "pantry.foodName")
        fill("2", into: "pantry.amount")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Green lentils")).firstMatch
        tap(lot)
        tap(app.buttons["pantry.packageDate"])
        reveal(app.buttons["Choose a label photo"])
        reveal(app.buttons["Photograph the printed date"])
        let wording = "BEST BEFORE 03/04"
        fill(wording, into: "packageDate.wording", initiallyUpward: false)
        let fullDate = app.switches["packageDate.hasDay"]
        XCTAssertEqual(fullDate.value as? String, "0")
        let printedSuggestion = app.buttons["packageDate.choosePrintedDay"]
        XCTAssertFalse(printedSuggestion.exists, "An ambiguous stamp has no complete date to suggest")
        tap(app.buttons["packageDate.save"])
        let detail = app.navigationBars["Green lentils"]
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        reveal(detailRow("Original printed wording", showing: wording))

        tap(app.buttons["pantry.packageDate"])
        XCTAssertEqual(editableElement("packageDate.wording").value as? String, wording)
        reveal(fullDate)
        XCTAssertEqual(fullDate.value as? String, "0", "Saving the wording alone must leave the calendar date unset")
        tap(app.buttons["March 4"])
        let confirmYear = app.buttons["packageDate.confirmYear"]
        XCTAssertFalse(confirmYear.exists)
        fill("2028", into: "packageDate.year")
        tap(confirmYear)
        XCTAssertEqual(fullDate.value as? String, "1")
        tap(app.buttons["packageDate.save"])
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        reveal(detailRow("Printed package date", showing: "March 4, 2028"))

        app.terminate()
        launch(reset: false, spanish: true)
        tap(app.tabBars.buttons["Despensa"])
        tap(lot)
        let spanishWording = detailRow("Texto impreso original", showing: wording)
        let day = try XCTUnwrap(DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt,
                                               year: 2028, month: 3, day: 4).date)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_US")
        formatter.timeZone = .gmt
        formatter.dateStyle = .full
        let spanishDate = detailRow("Fecha impresa en el envase", showing: formatter.string(from: day))
        reveal(spanishWording)
        reveal(spanishDate)
        tap(app.buttons["pantry.packageDate"])
        XCTAssertTrue(app.navigationBars["Fecha del envase"].waitForExistence(timeout: 8))
        XCTAssertEqual(editableElement("packageDate.wording").value as? String, wording)
        reveal(fullDate)
        XCTAssertEqual(fullDate.value as? String, "1")
        let pantryTab = app.tabBars.buttons["Despensa"]
        XCTAssertTrue(pantryTab.isSelected)
        tapVisibleFormRow(app.buttons["packageDate.remove"], marker: "REMOVE_PRINTED_LABEL")
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(pantryTab.isSelected)
        reveal(app.buttons["pantry.packageDate"])
        XCTAssertFalse(spanishWording.exists)
        XCTAssertFalse(spanishDate.exists)
        tap(app.buttons["pantry.packageDate"])
        XCTAssertFalse(app.buttons["packageDate.remove"].exists)
        reveal(fullDate)
        XCTAssertEqual(fullDate.value as? String, "0")
        let wordingField = editableElement("packageDate.wording")
        let firstWording = "Consumo preferente 16 de diciembre de 2028"
        let finalWording = "Consumo preferente 15 de diciembre de 2028"
        let firstDay = try XCTUnwrap(DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt,
                                                    year: 2028, month: 12, day: 16).date)
        let december = try XCTUnwrap(DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .gmt,
                                                    year: 2028, month: 12, day: 15).date)
        func chooseWhileTyping(_ day: Date) {
            let id = "packageDate.chooseWhileTyping"
            let suggestion = app.buttons[id]
            let done = app.buttons["packageDate.done"]
            guard suggestion.wait(for: \.isHittable, toEqual: true, timeout: 8) else {
                return XCTFail("New wording must require explicit confirmation of its date in the focused editor.")
            }
            XCTAssertTrue(suggestion.label.contains(formatter.string(from: day)), suggestion.label)
            if fullDate.exists { XCTAssertEqual(fullDate.value as? String, "0") }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists && keyboard.frame.intersects(app.frame) {
                XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: id))
            }
            XCTAssertTrue(done.isHittable && app.frame.contains(suggestion.frame))
            XCTAssertFalse(suggestion.frame.intersects(done.frame))
            if day == firstDay { capture("Spanish printed date available while typing") }
            suggestion.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "packageDate.done"))
            XCTAssertFalse(suggestion.exists)
            XCTAssertFalse(printedSuggestion.exists)
            reveal(fullDate)
            XCTAssertEqual(fullDate.value as? String, "1")
        }
        reveal(wordingField, initiallyUpward: false)
        wordingField.tap()
        wordingField.typeText(firstWording)
        XCTAssertEqual(wordingField.value as? String, firstWording)
        chooseWhileTyping(firstDay)
        reveal(wordingField, initiallyUpward: false)
        replaceSelectedText(in: wordingField, from: firstWording, with: finalWording)
        chooseWhileTyping(december)
        tap(app.buttons["packageDate.save"])
        reveal(detailRow("Fecha impresa en el envase", showing: formatter.string(from: december)))
        reveal(detailRow("Texto impreso original", showing: finalWording))
    }

    func testPantryManualCheckDateRemainsAvailableWhenDigestPermissionIsDenied() {
        launch(reset: true)
        tap(app.pantryTab)
        XCTAssertFalse(app.buttons["pantry.digest"].exists)
        capture("Kitchen journal - first pantry")
        tap(app.buttons["pantry.setup.firstFood"])
        tap(app.textFields["pantry.foodName"])
        app.textFields["pantry.foodName"].typeText("Green lentils")
        tap(app.textFields["pantry.amount"])
        app.textFields["pantry.amount"].typeText("2")
        if app.keyboards.buttons["Done"].exists { app.keyboards.buttons["Done"].tap() }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        let edit = app.buttons["pantry.cancelReview"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertEqual(edit.label, "Edit entry")
        tap(edit)
        let name = app.textFields["pantry.foodName"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Green lentils")
        XCTAssertEqual(app.textFields["pantry.amount"].value as? String, "2")
        XCTAssertFalse(app.buttons["pantry.confirm"].exists)
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Green lentils")).firstMatch
        reveal(lot)
        XCTAssertFalse(app.buttons["pantry.digest"].exists)
        XCTAssertFalse(app.buttons["pantry.findPack"].exists)
        capture("Kitchen journal - pantry without a check date")
        tap(lot)
        tap(app.buttons["pantry.digest.checkDate"])
        let savedToday = Date()
        tap(app.buttons["pantry.digest.saveDate"])
        XCTAssertTrue(app.staticTexts["Check date saved."].waitForExistence(timeout: 10))
        app.terminate()
        launch(reset: false)
        tap(app.pantryTab)
        let check = app.buttons["pantry.digest"]
        XCTAssertTrue(check.waitForExistence(timeout: 10))
        XCTAssertTrue(check.label.contains("Your check date"), check.label)
        XCTAssertTrue(check.isHittable)
        XCTAssertTrue(app.buttons["pantry.recheck"].isHittable)
        XCTAssertTrue(lot.isHittable, "Show the first inventory row alongside the reviewed date.")
        let add = app.buttons["pantry.add"]
        XCTAssertTrue(add.isHittable)
        XCTAssertGreaterThan(add.frame.minY, lot.frame.maxY, "Keep the primary action clear of the visible food.")
        capture("Kitchen journal - pantry with personal check date")
        let lotID = lot.identifier.replacingOccurrences(of: "pantry.lot.", with: "")
        tap(check)
        let item = app.buttons["pantry.digest.day." + lotID]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        if Calendar.current.isDateInToday(savedToday) {
            XCTAssertTrue(item.label.contains("Check today"), item.label)
        }
        XCTAssertTrue(item.label.contains("Your check date"), item.label)
        let dinners = app.buttons["pantry.digest.selectedBatchMeals"]
        XCTAssertTrue(dinners.waitForExistence(timeout: 10))
        XCTAssertTrue(dinners.label.contains("Find dinners with Green lentils"), dinners.label)
        XCTAssertTrue(dinners.label.contains("Your check date"), dinners.label)
        let enable = app.buttons["pantry.digest.enable"]
        // iOS 17 exposes the native disclosure separately from its Button elements.
        let details = element("Schedule details")
        XCTAssertTrue(enable.isHittable)
        let zone = element("pantry.digest.savedZone")
        XCTAssertFalse(zone.exists)
        capture("Kitchen 2 - use soon with this batch")
        tap(dinners)
        let contextualAmount = element("tonight.batch.available")
        XCTAssertTrue(contextualAmount.waitForExistence(timeout: 10))
        XCTAssertTrue((contextualAmount.label + " " + (contextualAmount.value as? String ?? "")).contains("Green lentils"))
        tap(app.navigationBars["Dinners for this batch"].buttons.firstMatch)
        XCTAssertTrue(dinners.waitForExistence(timeout: 8))
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        tap(details)
        reveal(zone)
        let expectedZone = TimeZone.current.localizedName(for: .generic, locale: Locale(identifier: "en_US")) ?? TimeZone.current.identifier
        XCTAssertEqual(zone.value as? String, expectedZone)
        tap(details)
        XCTAssertFalse(zone.exists)
        tap(enable)
        XCTAssertTrue(app.staticTexts["Notifications are unavailable. Your check dates are still here."].waitForExistence(timeout: 10))
        XCTAssertTrue(item.exists)
        capture("Private manual food check retained after notifications denied")
        tap(app.buttons["pantry.digest.tonight"])
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["tonight.addRecipe"].waitForExistence(timeout: 8))
        tap(app.navigationBars["Tonight"].buttons.firstMatch)
        XCTAssertTrue(app.navigationBars["Use soon"].waitForExistence(timeout: 8))
        XCTAssertTrue(item.waitForExistence(timeout: 8))
        tap(item)
        tap(app.buttons["pantry.digest.batchMeals"])
        let available = element("tonight.batch.available")
        XCTAssertTrue(available.waitForExistence(timeout: 10), app.debugDescription)
        let summary = [available.label, available.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(summary.contains("Green lentils") && summary.contains("2 items"), summary)
    }

    func testDatedPantryDinnerEntryAtLargestSpanishTextSize() {
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.firstFood"])
        let name = app.textFields["pantry.foodName"]
        tap(name)
        name.typeText("Lentejas\n")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot.")).firstMatch
        tap(lot)
        tap(app.buttons["pantry.digest.checkDate"])
        tap(app.buttons["pantry.digest.saveDate"])
        XCTAssertTrue(app.staticTexts["Check date saved."].waitForExistence(timeout: 8))

        app.terminate()
        launch(reset: false, spanish: true, region: "MX", contentSize: .accessibilityExtraExtraExtraLarge)
        tap(app.pantryTab)
        let date = app.buttons["pantry.digest"]
        reveal(date)
        let entry = app.buttons["pantry.discoverMeals"]
        let title = "¿Qué puedo preparar?"
        let heading = app.descendants(matching: .any).matching(identifier: "pantryMeals.heading").firstMatch
        // Tap just inside each edge of the real control, including the wrapped label's last line.
        let edges: [CGVector] = [.init(dx: 0.5, dy: 0), .init(dx: 0.5, dy: 1),
                                 .init(dx: 0, dy: 0.5), .init(dx: 1, dy: 0.5)]
        for (index, edge) in edges.enumerated() {
            reveal(entry, requiredHit: .init(dx: 0.5, dy: edge.dy))
            let frame = entry.frame
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThanOrEqual(frame.width, 44)
            XCTAssertTrue(entry.label.contains(title), entry.label)
            XCTAssertFalse(app.navigationBars.buttons["pantry.discoverMeals"].exists)
            if index == 0 { capture("Acceso a cenas desde la despensa con fecha y texto ampliado") }
            let point = entry.coordinate(withNormalizedOffset: edge).withOffset(
                .init(dx: (0.5 - edge.dx) * 8, dy: (0.5 - edge.dy) * 8))
            point.tap()
            XCTAssertTrue(heading.waitForExistence(timeout: 8), "Open the dinner list directly from edge \(edge).")
            if index + 1 < edges.count { tap(app.navigationBars[title].buttons.firstMatch) }
        }
    }

    private func optInToHomeSummary(_ identifier: String) {
        let setting = app.switches[identifier]
        let knob = CGVector(dx: 0.92, dy: 0.5)
        reveal(setting, initiallyUpward: false, requiredHit: knob)
        // A lazy switch can already be hittable while its list is still moving under the navigation bar.
        var previous: CGRect?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard setting.exists, setting.isEnabled, setting.isHittable,
                  let frame = try? setting.snapshot().frame, !frame.isEmpty,
                  self.scrollableArea().contains(setting.coordinate(withNormalizedOffset: knob).screenPoint) else {
                previous = nil
                return false
            }
            defer { previous = frame }
            return previous == frame
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 4), .completed, setting.debugDescription)
        XCTAssertEqual(setting.value as? String, "0")
        setting.coordinate(withNormalizedOffset: knob).tap()
        XCTAssertEqual(setting.value as? String, "1")
    }

    #if ADULT_WIDGET_LIVE_ACCEPTANCE
    /// Uses the real widget group and SpringBoard. Run on a freshly created dedicated simulator.
    func testOptedInUseSoonHomeWidgetReopensTheAuthorizedPantryAfterTermination() {
        launchAndAddWidgetLentils()
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "pantry.lot.", "Widget lentils")).firstMatch
        tap(lot)
        tap(app.buttons["pantry.digest.checkDate"])
        tap(app.buttons["pantry.digest.saveDate"])
        XCTAssertTrue(app.staticTexts["Check date saved."].waitForExistence(timeout: 15))
        app.terminate()
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.digest"])
        optInToHomeSummary("adultHomeSummary.useSoon")
        placeWidgetAndColdTap(widgetTitle: "Use soon", expectedCount: "Batches to check today or earlier: 1")
        let reviewed = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Widget lentils")).firstMatch
        XCTAssertTrue(reviewed.waitForExistence(timeout: 30))
        XCTAssertTrue(app.navigationBars["Use soon"].exists)
    }

    func testOptedInTonightHomeWidgetShowsReviewedMealAndReopensItsPrivateWorkspace() {
        launchAndAddWidgetLentils()
        openPopulatedPantryTonight()
        tap(app.buttons["About pantry matches"])
        tap(app.buttons["tonight.preferences"])
        enableSwitch("Limit recipes to available appliances")
        tap(app.buttons["preferences.review"])
        tap(app.buttons["preferences.save"])
        XCTAssertTrue(app.buttons["tonight.preferences"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        tap(app.buttons["tonight.addRecipe"])
        let title = "Lentil supper"
        fill(title, into: "tonight.recipe.title")
        fill("1", into: "tonight.recipe.servings")
        fill("Lentils", into: "tonight.recipe.ingredient")
        fill("1", into: "Amount (required)")
        tap(app.buttons["tonight.recipe.restrictions"])
        enableSwitch("I reviewed required appliances") {
            self.reveal($0, requiredHit: CGVector(dx: 0.92, dy: 0.5))
        }
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["tonight.recipe.done"])
        XCTAssertTrue(app.navigationBars["Recipe saved"].waitForNonExistence(timeout: 15), app.debugDescription)
        let result = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tonight.result.")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), app.debugDescription)
        tap(result)
        tap(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "tonight.match.")).firstMatch)
        tap(app.buttons["Widget lentils"])
        let covered = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@",
            "Ingredients covered")).firstMatch
        reveal(covered)
        optInToHomeSummary("adultHomeSummary.tonight")
        placeWidgetAndColdTap(widgetTitle: "Tonight", expectedCount: "Reviewed meal options: 1", reviewedTitle: title)
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 30))
        XCTAssertTrue(result.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(result.label.contains(title), result.debugDescription)
    }

    private func launchAndAddWidgetLentils() {
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.add"])
        tap(app.textFields["pantry.foodName"])
        app.textFields["pantry.foodName"].typeText("Widget lentils")
        tap(app.textFields["pantry.amount"])
        app.textFields["pantry.amount"].typeText("2")
        if app.keyboards.buttons["Done"].exists { app.keyboards.buttons["Done"].tap() }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
    }

    private func placeWidgetAndColdTap(widgetTitle: String, expectedCount: String, reviewedTitle: String? = nil) {
        XCUIDevice.shared.press(.home)
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.78)).press(forDuration: 1.6)
        let addButton = board.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Add Widget")).firstMatch
        let edit = board.buttons["Edit"]
        if edit.exists { edit.tap() }
        XCTAssertTrue(addButton.waitForExistence(timeout: 8), board.debugDescription)
        addButton.tap()
        let search = board.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), board.debugDescription)
        search.tap()
        let appName = "Room in the Cart"
        search.typeText(appName)
        // The Home Screen app icon stays exposed behind the gallery search results.
        let results = board.collectionViews["add-sheet-collection-view"]
        let rows = results.exists ? results.cells : board.cells
        let namedRow = rows.matching(NSPredicate(format: "label == %@", appName)).firstMatch
        let appResult = namedRow.waitForExistence(timeout: 5) ? namedRow : rows.containing(.staticText, identifier: appName).firstMatch
        XCTAssertTrue(appResult.wait(for: \.isHittable, toEqual: true, timeout: 8), board.debugDescription)
        appResult.tap()

        let appGallery = board.scrollViews.containing(NSPredicate(format: "label == %@", appName)).firstMatch
        let card = board.buttons[appName + ", " + widgetTitle]
        // Some gallery layouts expose the app heading and widget title as separate elements.
        let titleInGallery = appGallery.staticTexts[widgetTitle]
        func showsWidget() -> Bool {
            (card.exists && card.isHittable) || (titleInGallery.exists && titleInGallery.isHittable)
        }
        for _ in 0..<5 {
            if showsWidget() { break }
            if appGallery.exists { appGallery.swipeLeft() } else { board.swipeLeft() }
        }
        XCTAssertTrue(showsWidget(), board.debugDescription)
        // SpringBoard keeps the Home Screen add button mounted behind the gallery.
        let galleryAdd = board.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Add Widget"))
            .allElementsBoundByIndex.first(where: \.isHittable)
        XCTAssertNotNil(galleryAdd, board.debugDescription)
        galleryAdd?.tap()
        let done = board.buttons["Done"]
        if done.waitForExistence(timeout: 8) { done.tap() }
        let entry = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@",
            expectedCount)).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 35), board.debugDescription)
        if let reviewedTitle {
            let meal = board.staticTexts[reviewedTitle]
            XCTAssertTrue(meal.waitForExistence(timeout: 10), board.debugDescription)
        }
        let screenshot = XCTAttachment(screenshot: board.screenshot())
        screenshot.name = "Opted-in " + widgetTitle + " Home Screen summary"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.terminate()
        entry.tap()
    }
    #endif

    #if PANTRY_DIGEST_LIVE_ACCEPTANCE
    /// Run only on a fresh, dedicated simulator. The ordinary app asks iOS for notification consent.
    func testSystemDeliversPrivatePantryDigestAndReopensCurrentCheckList() {
        let lotName = "Digest lentils " + String(UUID().uuidString.prefix(6))
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        let setup = app.buttons["pantry.setup.apply"]
        if setup.waitForExistence(timeout: 3) { app.completePantrySetupOnShelf() }
        tap(app.buttons["pantry.add"])
        tap(app.textFields["pantry.foodName"])
        app.textFields["pantry.foodName"].typeText(lotName)
        tap(app.textFields["pantry.amount"])
        app.textFields["pantry.amount"].typeText("2")
        if app.keyboards.buttons["Done"].exists { app.keyboards.buttons["Done"].tap() }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", lotName)).firstMatch
        tap(lot)
        tap(app.buttons["pantry.digest.checkDate"])
        tap(app.buttons["pantry.digest.saveDate"])
        XCTAssertTrue(app.staticTexts["Check date saved."].waitForExistence(timeout: 8))
        for _ in 0..<2 { app.navigationBars.buttons.firstMatch.tap() }
        tap(app.buttons["pantry.digest"])
        tap(element("pantry.digest.time"))
        let picker = app.pickerWheels
        XCTAssertTrue(picker.firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        let fire = Date().addingTimeInterval(150)
        let parts = Calendar.current.dateComponents([.hour,.minute], from: fire)
        let hour = parts.hour ?? 0, minute = parts.minute ?? 0
        picker.element(boundBy: 0).adjust(toPickerWheelValue: String(hour % 12 == 0 ? 12 : hour % 12))
        picker.element(boundBy: 1).adjust(toPickerWheelValue: String(format: "%02d", minute))
        if picker.count == 3 { picker.element(boundBy: 2).adjust(toPickerWheelValue: hour < 12 ? "AM" : "PM") }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.16)).tap()
        tap(app.buttons["pantry.digest.enable"])
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = board.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        let on = app.staticTexts["Daily notifications are on."]
        if !on.waitForExistence(timeout: 8) { tap(app.buttons["pantry.digest.enable"]) }
        XCTAssertTrue(on.waitForExistence(timeout: 8))
        capture("Pantry digest enabled by explicit OS consent")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["My Pantry"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.navigationBars["Use soon"].exists)
        XCUIDevice.shared.press(.home)
        let text = "Open My Pantry to review the foods you chose to check."
        let notification = board.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(notification.waitForExistence(timeout: 165), board.debugDescription)
        XCTAssertFalse(notification.label.contains("lentils"))
        captureSystemScreen("iOS delivered a redacted Pantry notification")
        notification.tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 12))
        XCTAssertTrue(app.navigationBars["Use soon"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", lotName)).firstMatch.exists)
        capture("Notification opens the current authorized food checks")
    }
    #endif

    func testOptionalFoodKeeperMatchingKeepsTheSignedOutManualGuideAvailable() {
        launch(reset: true)
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.add"])
        fill("Canned chicken", into: "pantry.foodName")
        fill("2", into: "pantry.amount")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Canned chicken")).firstMatch
        tap(lot)
        tap(app.buttons["pantry.foodKeeper"])
        tap(app.buttons["foodKeeper.assistance"])
        XCTAssertTrue(element("foodKeeper.assistance.signedOut").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["foodKeeper.assistance.send"].exists)
        tap(app.navigationBars["Match a food label"].buttons.firstMatch)
        tap(app.buttons["foodKeeper.product.142"])
        XCTAssertTrue(app.navigationBars.firstMatch.exists)
        XCTAssertTrue(app.staticTexts["Batch storage"].exists)
        XCTAssertFalse(element("pantry.foodKeeper.range").exists)
    }

    func testEnglishPantryLotKeepsReviewedFoodKeeperRangeUntilStorageChanges() throws {
        try verifyLotFoodKeeper(spanish: false)
    }

    func testSpanishPantryLotKeepsReviewedFoodKeeperRangeUntilStorageChanges() throws {
        try verifyLotFoodKeeper(spanish: true)
    }

    private func verifyLotFoodKeeper(spanish: Bool) throws {
        func openCannedChickenGuide() {
            tapVisibleFormRow(app.buttons["pantry.foodKeeper"], marker: "FOOD_KEEPER_GUIDE_TAP")
            let title = spanish ? "Guía de conservación de alimentos" : "Food storage guide"
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8), app.debugDescription)
            tap(app.buttons["foodKeeper.product.142"])
        }
        let name = spanish ? "Pollo enlatado" : "Canned chicken"
        launch(reset: true, spanish: spanish)
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.add"])
        tap(app.textFields["pantry.foodName"])
        app.textFields["pantry.foodName"].typeText(name)
        tap(app.textFields["pantry.amount"])
        app.textFields["pantry.amount"].typeText("2")
        for done in ["Done", "Listo"] where app.keyboards.buttons[done].exists { app.keyboards.buttons[done].tap() }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", name)).firstMatch
        tap(row)
        tap(app.buttons["pantry.move.fridge"])
        tap(app.buttons["pantry.confirm"])
        tap(app.buttons["pantry.opened"])
        let confirmOpened = app.buttons["pantry.confirm"]
        tap(confirmOpened)
        XCTAssertTrue(confirmOpened.waitForNonExistence(timeout: 8), app.debugDescription)
        openCannedChickenGuide()
        let unknown = spanish ? "No hay recomendaciones correspondientes a esta condición de almacenamiento." : "No matching guidance for this storage condition."
        XCTAssertTrue(app.staticTexts[unknown].firstMatch.waitForExistence(timeout: 8))
        tap(app.buttons["foodKeeper.review.refrigerate_after_opening"])
        XCTAssertFalse(app.buttons["foodKeeper.saveRange"].exists)
        let confirm = app.switches["foodKeeper.confirmStorage"]
        reveal(confirm)
        confirm.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        tap(app.buttons["foodKeeper.saveRange"])
        let status = app.staticTexts["foodKeeper.savedStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        XCTAssertEqual(status.label, spanish ? "Se guardó el intervalo de calidad." : "Quality range saved.")
        app.terminate()
        launch(reset: false, spanish: spanish)
        tap(app.pantryTab)
        tap(row)
        let source = element("pantry.foodKeeper.source")
        reveal(source)
        XCTAssertTrue(source.label.contains("v128 · #142"))
        let openingLabel = spanish ? "Fecha de apertura" : "Date opened"
        let opened = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR label BEGINSWITH %@", openingLabel, openingLabel + ",")).firstMatch
        reveal(opened)
        let dateText = [opened.label, opened.value as? String ?? ""].joined(separator: " ")
        let isoDay = try XCTUnwrap(dateText.range(of: #"[0-9]{4}-[0-9]{2}-[0-9]{2}"#, options: .regularExpression), dateText)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let start = try XCTUnwrap(formatter.date(from: String(dateText[isoDay])))
        let expectedDays = try [3, 4].map { days in
            formatter.string(from: try XCTUnwrap(calendar.date(byAdding: .day, value: days, to: start)))
        }
        let savedRange = element("pantry.foodKeeper.range")
        reveal(savedRange)
        let rangeText = [savedRange.label, savedRange.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(rangeText.contains(expectedDays.joined(separator: " – ")), rangeText)
        capture(spanish ? "Intervalo de calidad guardado en el lote" : "Saved USDA range on the ordinary lot after relaunch")
        tapVisibleFormRow(app.buttons["pantry.foodKeeper"])
        let chooseAnother = app.buttons["foodKeeper.chooseAnother"]
        XCTAssertTrue(chooseAnother.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["foodKeeper.review.refrigerate_after_opening"].exists)
        tap(chooseAnother)
        let guideBar = app.navigationBars[spanish ? "Guía de conservación de alimentos" : "Food storage guide"]
        XCTAssertTrue(guideBar.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["foodKeeper.product.142"].waitForExistence(timeout: 8))
        tap(guideBar.buttons.firstMatch)
        tap(app.buttons["pantry.move.freezer"])
        let commit = app.buttons["pantry.confirm"]
        tap(commit)
        XCTAssertTrue(commit.waitForNonExistence(timeout: 8))
        let staleRange = element("pantry.foodKeeper.needsReview")
        // The move action is below the saved range. Return to that section after the review sheet closes.
        reveal(staleRange, initiallyUpward: false)
        XCTAssertTrue(staleRange.label.contains(spanish ? "Vuelve a revisar" : "Review its current storage"))
        XCTAssertFalse(element("pantry.foodKeeper.range").exists)
        openCannedChickenGuide()
        XCTAssertTrue(app.staticTexts[unknown].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "foodKeeper.review.")).firstMatch.exists)
        app.terminate()
    }

    func testOfflineFoodKeeperSearchAndReviewedQualityRangeInEnglishAndSpanish() {
        for spanish in [false, true] {
            launch(reset: true, spanish: spanish)
            shopRoot()
            tap(app.buttons["settings"])
            XCTAssertTrue(app.navigationBars[spanish ? "Configuración" : "Settings"].waitForExistence(timeout: 8))
            tapVisibleFormRow(app.buttons["settings.help"], marker: "FOOD_KEEPER_HELP")
            XCTAssertTrue(app.navigationBars[spanish ? "Ayuda" : "Help"].waitForExistence(timeout: 8))
            tapVisibleFormRow(app.buttons["help.foodKeeper"], marker: "FOOD_KEEPER_GUIDE")
            XCTAssertTrue(app.navigationBars[spanish ? "Guía de conservación de alimentos" : "Food storage guide"].waitForExistence(timeout: 8))
            let search = app.searchFields.firstMatch
            if !search.waitForExistence(timeout: 3) { app.swipeDown() }
            tap(search)
            search.typeText(spanish ? "pollo enlatado" : "canned chicken")
            let food = app.buttons["foodKeeper.product.142"]
            XCTAssertTrue(food.waitForExistence(timeout: 8))
            tap(food)
            let missing = spanish ? "No hay recomendaciones correspondientes a esta condición de almacenamiento." : "No matching guidance for this storage condition."
            XCTAssertTrue(app.staticTexts[missing].firstMatch.waitForExistence(timeout: 8))
            let period = spanish ? "3 - 4 Días" : "3 - 4 Days"
            reveal(app.staticTexts[period])
            capture(spanish ? "FoodKeeper pollo refrigerado después de abrir" : "FoodKeeper refrigerated canned chicken after opening")
            tap(app.buttons[spanish ? "Revisar un intervalo de fechas" : "Review a date range"])
            let range = element("foodKeeper.rangeStart")
            XCTAssertFalse(range.exists)
            let confirmation = app.switches["foodKeeper.confirmStorage"]
            reveal(confirmation)
            confirmation.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertTrue(range.waitForExistence(timeout: 8))
            XCTAssertTrue(element("foodKeeper.rangeEnd").exists)
            capture(spanish ? "FoodKeeper intervalo de calidad confirmado" : "FoodKeeper confirmed quality range")
            app.terminate()
        }
    }

    func testEmptyItemPricesExplainReceiptTotalsAndClearThePaidFilter() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        tap(app.buttons["records.privatePrices"])
        tap(app.buttons["pantry.setup.firstPrice"])
        XCTAssertTrue(app.buttons["Manually confirmed paid price"].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons["Cancel"])
        let empty = app.descendants(matching: .any)["prices.empty"]
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        XCTAssertTrue(empty.label.contains("receipt total"), empty.label)
        let paid = app.switches["prices.onlyPaid"]
        reveal(paid)
        paid.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        tap(app.buttons["prices.clearPaidFilter"])
        XCTAssertEqual(paid.value as? String, "0")
        tap(app.buttons["prices.reviewedPurchases"])
        XCTAssertTrue(app.staticTexts["No reviewed purchases yet."].waitForExistence(timeout: 8))
        tap(app.navigationBars.buttons.firstMatch)
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        XCTAssertEqual(paid.value as? String, "0")
    }

    func testPrivateRecordsReopenManualPaidAndShelfPricesWithoutCreatingFood() throws {
        launch(reset: true)
        func openHistory() {
            tap(app.tabBars.buttons["History"])
            tap(app.buttons["records.privatePrices"])
        }
        openHistory()
        tap(app.buttons["pantry.setup.firstPrice"])
        let addPrice = app.buttons["prices.add"]

        func record(_ name: String, source: String, amount: String, first: Bool = false) {
            if !first { tap(addPrice) }
            let choice = app.buttons[source]
            XCTAssertTrue(choice.waitForExistence(timeout: 8))
            tap(choice)
            let done = app.buttons["prices.done"]
            for (field, text) in [("prices.name", name), ("prices.variant", "Unsalted"),
                                  ("prices.store", "South Market"), ("prices.total", amount), ("prices.quantity", "2")] {
                let input = app.textFields[field]
                tapVisibleFormRow(input, marker: "PRIVATE_PRICE_FIELD", above: field == "prices.name" ? nil : done.frame.minY)
                input.typeText(text)
                XCTAssertEqual(input.value as? String, text)
                XCTAssertTrue(done.waitForExistence(timeout: 4))
            }
            XCTAssertTrue(done.isHittable)
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout: 4))
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "prices.done", timeout: 4))
            tap(app.buttons["prices.review"])
            tap(app.buttons["prices.confirm"])
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.waitForExistence(timeout: 8))
        }
        record("Paid cashews", source: "Manually confirmed paid price", amount: "5.60", first: true)
        record("Shelf cashews", source: "Shelf observation", amount: "5.00")
        record("Quoted cashews", source: "Checkout quote", amount: "6.00")
        app.terminate()
        launch(reset: false)
        openHistory()
        let paid = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Paid cashews")).firstMatch
        let shelf = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Shelf cashews")).firstMatch
        XCTAssertTrue(paid.waitForExistence(timeout: 8))
        XCTAssertTrue(shelf.exists)
        let filter = app.switches["prices.onlyPaid"]
        reveal(filter)
        filter.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(shelf.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Quoted cashews")).firstMatch.exists)
        tap(paid)
        XCTAssertTrue(app.staticTexts["Manually confirmed paid price"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["prices.sourceNote"].exists, "A default source should be shown once in price detail.")
        let coverage = app.staticTexts["prices.comparisonCoverage"]
        reveal(coverage)
        XCTAssertEqual(coverage.label, "Checked all 3 price records in this pantry.")
        XCTAssertFalse(app.buttons["prices.moreComparable"].exists)
        tap(app.pantryTab)
        XCTAssertTrue(app.buttons["pantry.add"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'pantry.lot.'")).count, 0)
    }

    private func expandReceiptDetails(toReveal line: XCUIElement) {
        let details = app.buttons["receipt.document.details.1"]
        tapReceiptFormCenter(details)
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"), object: details)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed)
        reveal(line)
    }

    private func enterMissingReceiptStore(_ value: String) {
        tapReceiptFormCenter(app.buttons["receipt.document.storeIssue"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText(value)
        XCTAssertEqual(app.textFields["receipt.document.store"].value as? String, value)
    }

    func testSystemFilesReceiptReviewsSelectedPDFLinesBeforeStock() throws {
        let exportID = UUID().uuidString
        let exportName = "Room Market Fixture Receipt " + exportID
        app.launchEnvironment["RITC_RECEIPT_EXPORT_ID"] = exportID
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let export = app.buttons["Export sample receipt PDF"]
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        export.tap()
        let save = app.buttons["Save"].firstMatch
        let move = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"].buttons["Move"]
        let exporterReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (save.exists && save.isHittable) || (move.exists && move.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [exporterReady], timeout: 25), .completed, app.debugDescription)
        let action = save.exists && save.isHittable ? save : move
        action.tap()
        if app.buttons["Replace"].waitForExistence(timeout: 2) { app.buttons["Replace"].tap() }
        XCTAssertTrue(app.staticTexts["fixture.receipt.exported"].waitForExistence(timeout: 10), app.debugDescription)
        app.terminate()
        launch(reset: true)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.receipt"])
        let openFile = app.buttons["receipt.document"]
        reveal(openFile)
        XCTAssertTrue(openFile.label.hasPrefix("Open receipt file"), openFile.label)
        XCTAssertTrue(openFile.label.contains("Choose a PDF, image or text file from Files."), openFile.label)
        receiptTap(openFile)
        tap(app.buttons["Choose a receipt from Files"])
        let browse = app.buttons["Browse"].firstMatch
        XCTAssertTrue(browse.waitForExistence(timeout: 12), app.debugDescription)
        browse.tap()
        let nameMatch = NSPredicate(format: "label BEGINSWITH[c] %@", exportName)
        let file = app.cells.matching(nameMatch).firstMatch
        if !file.waitForExistence(timeout: 2) {
            let local = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "On My iPhone")).firstMatch
            if local.waitForExistence(timeout: 2), local.isHittable { local.tap() }
        }
        if !file.waitForExistence(timeout: 2) {
            let search = app.searchFields.firstMatch
            XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
            search.tap(); search.typeText(exportName + "\n")
        }
        XCTAssertTrue(file.waitForExistence(timeout: 15), app.debugDescription)
        file.tap()
        let choose = app.buttons["Open"]
        if choose.waitForExistence(timeout: 2), choose.isHittable { choose.tap() }
        let oats = app.switches["receipt.document.line.1.1"], fee = app.switches["receipt.document.line.1.2"]
        XCTAssertTrue(oats.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(oats.label.contains("OATS"))
        XCTAssertFalse(element("receipt.document.ocrGuidance.1").exists)
        expandReceiptDetails(toReveal: fee)
        XCTAssertTrue(fee.label.contains("SERVICE FEE"))
        XCTAssertEqual(fee.value as? String, "0")
        let inspectOats = app.buttons["receipt.document.inspect.1.1"]
        tap(inspectOats)
        XCTAssertTrue(app.staticTexts["Selected printed line"].waitForExistence(timeout: 5))
        let textOnly = app.textFields["receipt.reading.edit"]
        reveal(textOnly)
        // PDFKit can preserve leading layout space. The editor must match the
        // printed evidence exactly, including the whitespace the reader retained.
        let printedOats = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", #"\s*OATS\s*"#)).firstMatch
        XCTAssertTrue(printedOats.exists)
        XCTAssertEqual(textOnly.value as? String, printedOats.label)
        XCTAssertFalse(element("receipt.reading.sourceRegion").exists, "A text PDF has no OCR box to highlight")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "SERVICE FEE")).firstMatch.exists)
        tap(app.buttons["Done"])
        XCTAssertEqual(oats.value as? String, "0")
        XCTAssertEqual(fee.value as? String, "0")
        enableSwitch("receipt.document.line.1.1")
        let correctStore = app.buttons["receipt.document.storeIssue"]
        enterMissingReceiptStore("Room Market")
        capture("Market Journal - Correcting the original PDF receipt")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        XCTAssertFalse(correctStore.exists)
        XCTAssertFalse(app.switches["I checked these printed lines and physically received food from this purchase."].exists)
        tap(app.buttons["receipt.document.accept"])
        let purchaseDate = app.switches["I checked the purchase date."]
        XCTAssertTrue(purchaseDate.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(purchaseDate.value as? String, "0")
        // Printed wording and the editable line name can both read OATS.
        reveal(app.staticTexts.matching(identifier: "OATS").firstMatch)
        reveal(app.buttons["receipt.action.0"])
        let review = app.buttons["receipt.review"]
        reveal(review)
        XCTAssertFalse(review.isEnabled)
        XCTAssertFalse(app.buttons["receipt.action.1"].exists)
        XCTAssertFalse(app.buttons["receipt.commit"].exists)

        receiptTap(app.buttons["receipt.putAway.0"], initiallyUpward: false)
        let foodName = editableElement("receipt.name.0")
        reveal(foodName)
        let shortHeight = foodName.frame.height
        let longName = "Rolled oats with toasted almonds, sunflower seeds, pumpkin seeds, dried apricots, raisins and cinnamon"
        enterReceiptField(longName, id: "receipt.name.0", replacing: true)
        reveal(foodName)
        XCTAssertGreaterThan(foodName.frame.height, shortHeight)
        let received = app.textFields["receipt.received.0"]
        reveal(received)
        XCTAssertEqual(received.value as? String ?? "", "")
        let usable = app.textFields["receipt.usable.0"]
        reveal(usable)
        XCTAssertEqual(usable.value as? String ?? "", "")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
    }

    func testShelfPhotoSurvivesCanceledReplacementAndReopensFromTheShoppingList() throws {
        func saveSelectedPhoto() {
            XCTAssertTrue(app.images["Selected shelf photo"].waitForExistence(timeout: 15), app.debugDescription)
            // The preview can push both the date and Save below the visible form.
            let dateControl = app.descendants(matching: .any).matching(
                NSPredicate(format: "label IN %@", ["Set date taken", "Date taken"])).firstMatch
            reveal(dateControl)
            if dateControl.label == "Set date taken" { tap(dateControl) }
            let save = app.buttons["shelfPhotos.save"]
            reveal(save)
            XCTAssertTrue(save.isEnabled, app.debugDescription)
            save.tap()
            XCTAssertTrue(save.waitForNonExistence(timeout: 8), app.debugDescription)
        }

        func addSamplePhoto(toReplaceOriginal: Bool = false) {
            app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
            if toReplaceOriginal { app.launchArguments.append("--checkout-crop-photo") }
            app.launch()
            SimulatorPhotosFixture(app: app).saveSourcePhoto()
            app.terminate()
        }

        func inspectPhoto(dated date: String, evidence: String) {
            tap(app.buttons["shelfPhotos.inspect"])
            let bar = app.navigationBars[date]
            XCTAssertTrue(bar.waitForExistence(timeout: 8), app.debugDescription)
            capture(evidence)
            tap(bar.buttons["Done"])
        }

        addSamplePhoto()
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("shelfPhotos.open"))
        tap(app.buttons["shelfPhotos.location.fridge"])
        tap(app.buttons["shelfPhotos.edit"])
        tap(element("shelfPhotos.choose"))
        try SimulatorPhotosFixture(app: app).chooseNewestSourcePhoto()
        saveSelectedPhoto()
        let stamp = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Taken ")).firstMatch
        reveal(stamp)
        let captured = stamp.label
        inspectPhoto(dated: captured, evidence: "Original dated shelf photo")
        tap(app.buttons["shelfPhotos.edit"])
        tap(element("shelfPhotos.choose"))
        try SimulatorPhotosFixture(app: app).cancelSelection()
        tap(app.buttons["Cancel"])
        reveal(stamp)
        XCTAssertEqual(stamp.label, captured)

        app.terminate()
        addSamplePhoto(toReplaceOriginal: true)
        launch(reset: false)
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        app.createEmptyShoppingList { tap($0) }
        tap(app.buttons["ledgerInStore"])
        tap(app.buttons["inStoreTripOptions"])
        tap(app.buttons["shelfPhotos.open"])
        tap(app.buttons["shelfPhotos.location.fridge"])
        reveal(stamp)
        XCTAssertEqual(stamp.label, captured)
        inspectPhoto(dated: captured, evidence: "Original shelf photo reopened from Shop after cancel")
        tap(app.buttons["shelfPhotos.edit"])
        tap(element("shelfPhotos.choose"))
        try SimulatorPhotosFixture(app: app).chooseNewestSourcePhoto()
        saveSelectedPhoto()
        reveal(stamp)
        let replacementDate = stamp.label
        inspectPhoto(dated: replacementDate, evidence: "Replacement dated shelf photo")
        tap(app.buttons["shelfPhotos.delete"])
        let deletion = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                       "Delete photo", "shelfPhotos.delete")).firstMatch
        XCTAssertTrue(deletion.waitForExistence(timeout: 8), app.debugDescription)
        deletion.tap()
        XCTAssertTrue(app.staticTexts["No photo saved"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["shelfPhotos.inspect"].exists)
    }

    func testReviewedCheckoutCropClearsSubtotalAndKeepsOriginalWithEditedTotal() throws {
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "--checkout-crop-photo", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        SimulatorPhotosFixture(app: app).saveSourcePhoto()
        app.terminate()
        app.launchArguments = ["--ui-testing", "--meal-language-fixture", "--checkout-crop-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let details = app.buttons["fixture.checkout.details"]
        XCTAssertTrue(details.waitForExistence(timeout: 20), app.debugDescription)
        tap(details)
        tapVisibleFormRow(app.buttons["priceImage.readCheckout"], marker: "OPEN_CHECKOUT_IMAGE")
        let chooser = element("priceImage.choose")
        XCTAssertTrue(chooser.waitForExistence(timeout: 8), app.debugDescription)
        chooser.tap()
        try SimulatorPhotosFixture(app: app).chooseNewestSourcePhoto()
        let subtotal = app.textFields["priceImage.amount.subtotal"]
        XCTAssertTrue(subtotal.waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertEqual(subtotal.value as? String, "12.5")
        tap(app.buttons["capture.assistedImageLine"])
        tap(app.buttons["Subtotal $12.50"])
        tap(app.buttons["Crop the selected source image"])
        let edge = app.sliders["Left edge"]
        reveal(edge)
        edge.adjust(toNormalizedSliderPosition: 0.21)
        let previewCrop = app.buttons["receipt.assistance.previewCrop"]
        XCTAssertTrue(previewCrop.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.frame.contains(previewCrop.frame))
        capture("Checkout crop keeps local preview within reach")
        tap(previewCrop)
        let localReading = app.buttons["Use this local text instead of sharing the crop"]
        reveal(localReading)
        XCTAssertFalse(app.buttons["assistance.useWording"].exists)
        tap(app.buttons["receipt.assistance.send"])
        tap(app.buttons["assistance.useWording"])
        tap(app.buttons["capture.doneChoosingLine"])
        let cleared = app.buttons["priceImage.line.subtotal"]
        reveal(cleared)
        XCTAssertTrue(cleared.label.contains("Not shown") || (cleared.value as? String) == "Not shown", cleared.debugDescription)
        XCTAssertFalse(subtotal.exists)
        let total = app.buttons["priceImage.line.total"]
        tap(total)
        tap(app.buttons["total $12.50"])
        let amount = app.textFields["priceImage.amount.total"]
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "12.5")
        tap(amount)
        amount.typeText("9")
        XCTAssertEqual(amount.value as? String, "12.59")
        tap(app.buttons["priceImage.done"])
        tap(app.buttons["priceImage.reviewCheckout"])
        tap(app.buttons["ledgerReviewFacts"])
        assertText("Retailer preview: $12.59")
        assertText("Subtotal $12.50")
        let reading = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR value == %@ OR (label CONTAINS %@ AND label CONTAINS %@)",
            "total $12.50", "total $12.50", "Reviewed online image reading", "total $12.50")).firstMatch
        reveal(reading)
        capture("Checkout review preserves original OCR, accepted crop and shopper amount")
    }

    private func openReceiptScreenshotFromPhotos(spanish: Bool = false, contentSize: UIContentSizeCategory? = nil) throws {
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        SimulatorPhotosFixture(app: app).saveSourcePhoto()
        app.terminate()
        launch(reset: true, spanish: spanish, region: spanish ? "MX" : "US", contentSize: contentSize)
        tap(app.pantryTab)
        openReceiptAfterPantrySetup()
        let screenshot = app.buttons["receipt.chooseScreenshot"]
        XCTAssertTrue(screenshot.waitForExistence(timeout: 5) && screenshot.isHittable, app.debugDescription)
        screenshot.tap()
        try SimulatorPhotosFixture(app: app).chooseNewestSourcePhoto(
            dismissPrivacyBanner: contentSize?.isAccessibilityCategory == true)
        // Dismissing Photos starts the on-device read. Wait for its result
        // before looking for controls in the subsequent, lazily rendered form.
        let review = app.staticTexts["receipt.unsavedReviewNotice"]
        let failure = app.staticTexts["receipt.sections.error"]
        let prepared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            review.exists || failure.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [prepared], timeout: 90), .completed, app.debugDescription)
        XCTAssertTrue(review.exists, failure.exists ? failure.label : app.debugDescription)
    }

    func testFeeOnlyScreenshotCanBeSavedWithoutConfirmingReceivedFood() throws {
        try openReceiptScreenshotFromPhotos()
        let fee = app.switches["receipt.document.line.1.2"]
        XCTAssertTrue(app.staticTexts["receipt.unsavedReviewNotice"].waitForExistence(timeout: 25))
        expandReceiptDetails(toReveal: fee)
        XCTAssertTrue(fee.label.uppercased().contains("SERVICE FEE"))
        enableSwitch("receipt.document.line.1.2")
        enterMissingReceiptStore("Room Market")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        XCTAssertFalse(app.switches["I checked these printed lines and physically received food from this purchase."].exists)
        let sourceReview = app.buttons["receipt.document.accept"]
        reveal(sourceReview)
        XCTAssertEqual(sourceReview.label, "Use selected receipt lines")
        tap(sourceReview)
        checkReceiptSwitch("I checked the purchase date.")
        receiptTap(app.buttons["receipt.action.1"])
        receiptTap(app.buttons["Fee, adjustment or return"])
        XCTAssertFalse(app.textFields["receipt.received.1"].exists)
        let preview = app.buttons["receipt.review"]
        reveal(preview)
        XCTAssertEqual(preview.label, "Preview receipt changes")
        receiptTap(preview)
        let save = app.buttons["receipt.commit"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertEqual(save.label, "Save receipt decisions")
        receiptTap(save)
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "pantry.lot.", "SERVICE FEE"))
        XCTAssertEqual(lots.count, 0)
    }

    func testReceiptReadingCorrectionKeepsOriginalAndSelection() throws {
        try openReceiptScreenshotFromPhotos()
        let inspect = app.buttons["receipt.document.inspect.1.1"]
        reveal(element("receipt.document.ocrGuidance.1"))
        reveal(inspect)
        let original = inspect.label
        XCTAssertTrue(original.uppercased().contains("OATS"), original)
        tapReceiptFormCenter(inspect)
        let region = element("receipt.reading.sourceRegion")
        reveal(region)
        XCTAssertTrue((region.value as? String)?.uppercased().contains("OATS") == true, region.debugDescription)
        capture("Receipt correction with original image region")
        let contrast = app.switches["Increase print contrast"]
        reveal(contrast)
        contrast.tap()
        let field = app.textFields["receipt.reading.edit"]
        let endOfField = CGVector(dx: 0.90, dy: 0.67)
        reveal(field, requiredHit: endOfField)
        let printed = try XCTUnwrap(field.value as? String)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        field.coordinate(withNormalizedOffset: endOfField).tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let suffix = " GBP 1.20"
        app.typeText(suffix)
        XCTAssertEqual(field.value as? String, printed + suffix)
        XCTAssertTrue(keyboard.exists, "The first edit must leave the wording field ready for more typing.")
        let apply = app.buttons["receipt.reading.apply"]
        XCTAssertEqual(apply.label, "Done", "The visible confirmation must be available by its spoken name.")
        tap(apply)
        XCTAssertTrue(inspect.waitForExistence(timeout: 5))
        XCTAssertEqual(inspect.label, original)
        XCTAssertEqual(app.switches["receipt.document.line.1.1"].value as? String, "0")
        tap(inspect)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, printed + suffix)
        let restore = app.buttons["Restore original wording"]
        tap(restore)
        XCTAssertEqual(field.value as? String, printed)
        tap(app.navigationBars.buttons["Cancel"])
        tap(inspect)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, printed + suffix)
        tap(restore)
        tap(apply)
        XCTAssertTrue(inspect.waitForExistence(timeout: 5))
        XCTAssertEqual(inspect.label, original)
        XCTAssertEqual(app.switches["receipt.document.line.1.1"].value as? String, "0")
        tap(inspect)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, printed)
    }

    func testSpanishLargestTypeReceiptCorrectionShowsOriginalRegionAndWording() throws {
        try openReceiptScreenshotFromPhotos(spanish: true, contentSize: .accessibilityExtraExtraExtraLarge)
        let notice = app.staticTexts["receipt.unsavedReviewNotice"]
        reveal(notice)
        XCTAssertTrue(notice.label.contains("antes de salir de la app o bloquear este iPhone"))
        reveal(element("receipt.document.ocrGuidance.1"))
        tapReceiptFormCenter(app.buttons["receipt.document.inspect.1.1"])
        let region = element("receipt.reading.sourceRegion")
        reveal(region, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue((region.value as? String)?.uppercased().contains("OATS") == true, region.debugDescription)
        capture("Región original del recibo en español con texto máximo")
        let field = app.textFields["receipt.reading.edit"]
        reveal(field, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertTrue((field.value as? String)?.uppercased().contains("OATS") == true)
    }

    func testSpanishInterruptedPhotoReviewReturnsToPantryAndRequiresReselection() throws {
        try openReceiptScreenshotFromPhotos(spanish: true)
        let notice = app.staticTexts["receipt.unsavedReviewNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 25))
        XCTAssertEqual(notice.label, "Guarda un borrador antes de salir de la app o bloquear este iPhone. Retoma el texto guardado desde Despensa o Historial de recibos.")
        let store = app.textFields["receipt.document.store"]
        receiptTap(store)
        app.typeText("Mercado Familiar")
        XCTAssertEqual(store.value as? String, "Mercado Familiar")
        XCUIDevice.shared.press(.home)
        app.activate()
        let start = app.buttons["pantry.receipt"]
        XCTAssertTrue(start.waitForExistence(timeout: 12))
        receiptTap(start)
        let choose = app.buttons["receipt.chooseScreenshot"]
        XCTAssertTrue(choose.waitForExistence(timeout: 8))
        XCTAssertFalse(notice.exists)
        XCTAssertFalse(store.exists)
        XCTAssertFalse(app.buttons["receipt.draft.resume"].exists)
        choose.tap()
        try SimulatorPhotosFixture(app: app).chooseNewestSourcePhoto()
        XCTAssertTrue(notice.waitForExistence(timeout: 25))
        XCTAssertNotEqual(store.value as? String, "Mercado Familiar")
        let unselected = app.switches["receipt.document.line.1.1"]
        reveal(unselected)
        XCTAssertEqual(unselected.value as? String, "0")
    }

    func testReceiptExitSavesSelectedLinesAndReturnsToPrivatePantry() throws {
        try openReceiptScreenshotFromPhotos()
        enterMissingReceiptStore("Harbor Market")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        enableSwitch("receipt.document.line.1.1")
        let close = app.buttons["receipt.document.close"]
        receiptTap(close)
        let leave = app.alerts["Leave receipt review?"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        capture("Explicit choices before leaving a private receipt")
        tapReceiptAlertAction("receipt.exit.keepEditing", named: "Keep editing", in: leave)
        XCTAssertEqual(app.switches["receipt.document.line.1.1"].value as? String, "1")
        receiptTap(close)
        tapReceiptAlertAction("receipt.exit.save", named: "Save draft and close", in: leave)
        let resume = app.buttons["pantry.receipt.resume"]
        reveal(resume)
        XCTAssertTrue(resume.label.contains("Select printed lines"), resume.label)
        XCTAssertTrue(resume.label.contains("2 lines saved in draft · 1 selected for review"), resume.label)
        XCTAssertTrue(resume.label.contains("Harbor Market"), resume.label)
        capture("Private saved receipt stage and selected progress")
        receiptTap(resume)
        let store = app.textFields["receipt.document.store"]
        reveal(store)
        XCTAssertEqual(store.value as? String, "Harbor Market")
        let oats = app.switches["receipt.document.line.1.1"]
        reveal(oats)
        XCTAssertEqual(oats.value as? String, "1")
        oats.tap()
        receiptTap(close)
        tapReceiptAlertAction("receipt.exit.discard", named: "Discard unsaved changes", in: leave)
        reveal(resume)
        XCTAssertTrue(resume.label.contains("2 lines saved in draft · 1 selected for review"), "Discarding edits must retain the previously saved revision")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
    }

    private func launchSpanishUnclearReceipt(contentSize: UIContentSizeCategory? = nil) {
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "--unclear-lines-fixture",
                               "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        if let contentSize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize.rawValue]
        }
        app.launch()
    }

    func testSpanishLargestTypeUnclearReceiptQueueShowsActionsAndReturnsToAllLines() {
        launchSpanishUnclearReceipt(contentSize: .accessibilityExtraExtraExtraLarge)
        let start = app.buttons["receipt.unclear.start"]
        tapReceiptFormCenter(start)
        let progress = app.staticTexts["receipt.unclear.progress"]
        reveal(progress)
        let firstPosition = progress.label
        XCTAssertEqual(firstPosition, "Renglón dudoso 1 de 4")
        capture("ES-MX AX5 source position in unclear receipt queue")
        let primary = app.buttons["receipt.unclear.apply"]
        let skip = app.buttons["receipt.unclear.skip"]
        reveal(primary, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertEqual(primary.label, "Aplicar el texto y continuar")
        let decision = primary.value as? String ?? ""
        XCTAssertTrue(decision.contains("OATS"), decision)
        XCTAssertTrue(decision.contains(firstPosition), decision)
        XCTAssertFalse(app.buttons["receipt.original.locate"].exists)
        XCTAssertGreaterThanOrEqual(primary.frame.height, 44)
        capture("ES-MX AX5 apply wording and advance")
        tapReceiptFormCenter(primary)
        reveal(progress)
        XCTAssertEqual(progress.label, "Renglón dudoso 2 de 4")
        reveal(skip, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertEqual(skip.label, "Omitir sin cambios")
        XCTAssertGreaterThanOrEqual(skip.frame.height, 44)
        capture("ES-MX AX5 skip without changing a receipt line")
        tapReceiptFormCenter(skip)
        reveal(progress)
        XCTAssertEqual(progress.label, "Renglón dudoso 3 de 4")
        tap(app.buttons["receipt.unclear.all"])
        reveal(start, initiallyUpward: false)
        let oats = app.switches["receipt.document.line.1.1"]
        reveal(oats)
        XCTAssertEqual(oats.value as? String, "1")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
    }

    func testSpanishUnclearQueueSkipsPriorEditAndKeepsWholeReceiptAvailable() {
        launchSpanishUnclearReceipt()
        let start = app.buttons["receipt.unclear.start"]
        tapReceiptFormCenter(start)
        let field = app.textFields["receipt.reading.edit"]
        let progress = app.staticTexts["receipt.unclear.progress"]
        XCTAssertEqual(progress.label, "Renglón dudoso 1 de 4")
        reveal(field)
        XCTAssertEqual(field.value as? String, "Rolled oats")
        func appendWording(_ suffix: String) {
            let end = CGVector(dx: 0.9, dy: 0.67)
            reveal(field, requiredHit: end)
            field.coordinate(withNormalizedOffset: end).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            app.typeText(suffix + "\n")
        }
        appendWording(" discarded")
        tapReceiptFormCenter(app.buttons["receipt.unclear.skip"])
        XCTAssertEqual(progress.label, "Renglón dudoso 2 de 4")
        reveal(field)
        XCTAssertEqual(field.value as? String, "SERVICE FEE")
        tapReceiptFormCenter(app.buttons["receipt.unclear.skip"])
        XCTAssertEqual(progress.label, "Renglón dudoso 3 de 4")
        reveal(field)
        XCTAssertEqual(field.value as? String, "OATS")
        appendWording(" integral")
        XCTAssertEqual(field.value as? String, "OATS integral")
        tapReceiptFormCenter(app.buttons["receipt.unclear.apply"])
        XCTAssertEqual(progress.label, "Renglón dudoso 4 de 4")
        reveal(field)
        XCTAssertEqual(field.value as? String, "$3.00")
        tapReceiptFormCenter(app.buttons["receipt.unclear.skip"])
        reveal(start, initiallyUpward: false)
        let selected = app.switches["receipt.document.line.1.1"]
        reveal(selected)
        XCTAssertEqual(selected.value as? String, "1")
        tapReceiptFormCenter(app.buttons["receipt.document.inspect.1.1"])
        reveal(field)
        XCTAssertEqual(field.value as? String, "Rolled oats")
        tap(app.buttons["receipt.reading.apply"])
        let secondOats = app.switches["receipt.document.line.2.1"]
        reveal(secondOats)
        XCTAssertEqual(secondOats.value as? String, "0")
        reveal(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "OATS integral")).firstMatch)
        tapReceiptFormCenter(app.buttons["receipt.document.inspect.1.3"], initiallyUpward: false)
        reveal(field)
        XCTAssertEqual(field.value as? String, "APPIES")
        XCTAssertFalse(progress.exists)
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
    }

    func testPantryResumeFirstStockKeepsResultAndOpensExactSavedReceipt() throws {
        try openReceiptScreenshotFromPhotos()
        enterMissingReceiptStore("Moonbeam Grocery")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        enableSwitch("receipt.document.line.1.1")
        tapReceiptFormCenter(app.buttons["receipt.draft.save"], initiallyUpward: false)
        waitForReceiptDraftSave(spanish: false)
        XCUIDevice.shared.press(.home)
        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.buttons["pantry.receipt.resume"])
        let editor = app.navigationBars["Check receipt items"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let chooser = app.buttons["receipt.original.choosePhoto"]
        let photos = SimulatorPhotosFixture(app: app)
        capture("Resumed receipt with editable text and temporary original chooser")
        tapReceiptFormCenter(chooser)
        try photos.cancelSelection()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(app.textFields["receipt.document.store"].value as? String, "Moonbeam Grocery")
        XCTAssertFalse(element("receipt.original.verified").exists)
        tapReceiptFormCenter(chooser)
        try photos.chooseNewestSourcePhoto()
        XCTAssertTrue(element("receipt.original.verified").waitForExistence(timeout: 10))
        let selected = app.switches["receipt.document.line.1.1"]
        reveal(selected)
        XCTAssertEqual(selected.value as? String, "1")
        receiptTap(app.buttons["receipt.document.accept"])
        enableSwitch("receipt.purchaseDateConfirmation")
        receiptTap(app.buttons["receipt.putAway.0"])
        enterReceiptField("1", id: "receipt.received.0")
        enterReceiptField("1", id: "receipt.usable.0")
        selectReceiptPlace("cupboard")
        receiptTap(app.buttons["receipt.review"])
        receiptTap(app.buttons["receipt.commit"])
        let link = app.buttons["receipt.openCommitted"]
        reveal(link)
        XCTAssertTrue(link.isHittable)
        capture("Committed receipt visible after first pantry stock from resumed draft")
        receiptTap(link)
        XCTAssertTrue(app.navigationBars["Receipt decisions"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Moonbeam Grocery")).firstMatch.exists)
        capture("Exact saved purchase reached from receipt completion")
        app.navigationBars["Receipt decisions"].buttons["Done"].tap()
        receiptTap(link)
        XCTAssertTrue(app.navigationBars["Receipt decisions"].waitForExistence(timeout: 8))
    }

    func testPrivateReceiptLineDraftSurvivesRelaunchAndCanBeDiscarded() throws {
        try openReceiptScreenshotFromPhotos()
        let store = app.textFields["receipt.document.store"]
        XCTAssertTrue(store.waitForExistence(timeout: 25))
        fill("Park Market", into: "receipt.document.store", control: store)
        enableSwitch("receipt.document.line.1.1")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            receiptTap(app.buttons["receipt.document.keyboardDone"])
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        let pause = app.buttons["receipt.draft.pause"]
        reveal(pause)
        let form = app.collectionViews.containing(.button, identifier: "receipt.draft.pause").firstMatch
        let center = pause.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        guard form.exists, form.frame.intersection(app.frame).contains(center.screenPoint) else {
            return XCTFail("Pause must be visible in the foreground receipt form")
        }
        center.tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout: 8))
        let homeResume = app.buttons["pantry.receipt.resume"]
        reveal(homeResume)
        XCTAssertTrue(homeResume.label.contains("Park Market"))
        XCUIDevice.shared.press(.home)
        app.terminate()
        launch(reset: false)
        receiptTap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        let resume = app.buttons["receipt.history.start.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        XCTAssertTrue(resume.label.contains("Park Market"))
        XCTAssertTrue(resume.label.contains("2 lines saved in draft · 1 selected for review"), resume.label)
        capture("Protected two-line receipt draft in Receipt history")
        receiptTap(resume)
        XCTAssertTrue(store.waitForExistence(timeout: 8))
        XCTAssertEqual(store.value as? String, "Park Market")
        let restored = app.staticTexts["receipt.draft.savedProgress"]
        reveal(restored, initiallyUpward: false)
        XCTAssertEqual(restored.label, "2 lines saved in draft · 1 selected for review")
        XCTAssertTrue(app.staticTexts["receipt.draft.originalUnavailable"].exists)
        let oats = app.switches["receipt.document.line.1.1"]
        let fee = app.switches["receipt.document.line.1.2"]
        reveal(oats)
        XCTAssertEqual(oats.value as? String, "1")
        receiptTap(app.buttons["receipt.document.details.1"])
        reveal(fee)
        XCTAssertEqual(fee.value as? String, "0")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        receiptTap(app.buttons["receipt.document.close"])
        let discard = app.buttons["receipt.draft.discard"]
        receiptTap(discard)
        let title = app.staticTexts["Permanently discard the saved receipt draft?"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        tapReceiptAlertAction("receipt.draft.confirmDiscard", named: "Discard saved draft", in: app)
        XCTAssertTrue(app.buttons["receipt.draft.resume"].waitForNonExistence(timeout: 8))
    }

    func testEnglishFirstDraftAtFinalPutawayReopensBeforeConfirmation() throws {
        try checkDraftAtFinalConfirmation(spanish: false, saveAtLineSelection: false)
    }

    func testSpanishSavedPutawayDraftReopensForReviewBeforeConfirmation() throws {
        try checkDraftAtFinalConfirmation(spanish: true, saveAtLineSelection: true)
    }

    func testSpanishSaveAndCloseAtPutawayReopensBeforeStockConfirmation() throws {
        try checkDraftAtFinalConfirmation(spanish: true, saveAtLineSelection: true, saveWhenClosing: true)
    }

    private func checkDraftAtFinalConfirmation(spanish: Bool, saveAtLineSelection: Bool, saveWhenClosing: Bool = false) throws {
        try openReceiptScreenshotFromPhotos(spanish: spanish)
        enterMissingReceiptStore("Mercado Familiar")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        tapReceiptFormCenter(app.buttons["receipt.document.details.1"])
        enableSwitch("receipt.document.line.1.2")
        if saveAtLineSelection {
            tapReceiptFormCenter(app.buttons["receipt.draft.save"], initiallyUpward: false)
            waitForReceiptDraftSave(spanish: spanish)
        }
        receiptTap(app.buttons["receipt.document.accept"])
        let reference = app.textFields["receipt.transactionReference"]
        enterReceiptField("FAMILIA27", id: "receipt.transactionReference")
        enableSwitch("receipt.purchaseDateConfirmation")
        receiptTap(app.buttons["receipt.action.1"])
        receiptTap(app.buttons[spanish ? "Cargo, ajuste o devolución" : "Fee, adjustment or return"])
        receiptTap(app.buttons["receipt.review"])
        let commit = app.buttons["receipt.commit"]
        reveal(commit)
        let save = app.buttons["receipt.draft.save"]
        reveal(save)
        // XCTest reports a partly occluded button as hittable. Scroll the receipt itself
        // until the complete draft action clears the pinned stock confirmation.
        for _ in 0..<3 where save.frame.maxY > commit.frame.minY {
            let area = scrollableArea()
            let content = CGRect(x: area.minX, y: area.minY, width: area.width,
                                 height: min(area.maxY, commit.frame.minY) - area.minY)
            scrollContent(upward: true, area: content, positioningDistance: max(80, save.frame.maxY - commit.frame.minY + 20))
        }
        let status = app.staticTexts[saveAtLineSelection ? "receipt.draft.saved" : "receipt.unsavedReviewNotice"]
        XCTAssertEqual(status.label, saveAtLineSelection
            ? "Al salir, solo se conserva el último borrador guardado. Actualízalo para conservar estos cambios."
            : "Save a draft before leaving the app or locking this iPhone. Resume the saved text from Pantry or Receipt history.")
        XCTAssertEqual(save.label, saveAtLineSelection ? "Actualizar el borrador guardado" : "Save draft on this iPhone")
        XCTAssertTrue(commit.isHittable && save.isHittable, "Both choices must be reachable before any stock is saved.")
        XCTAssertGreaterThanOrEqual(save.frame.minY, status.frame.maxY - 1)
        XCTAssertLessThanOrEqual(save.frame.maxY, commit.frame.minY + 1, "The pinned confirmation must leave the draft choice unobstructed.")
        if saveWhenClosing {
            receiptTap(app.navigationBars.buttons[spanish ? "Cerrar" : "Close"])
            let leave = app.alerts[spanish ? "¿Salir de la revisión del recibo?" : "Leave receipt review?"]
            tapReceiptAlertAction("receipt.exit.save", named: spanish ? "Guardar el borrador y cerrar" : "Save draft and close", in: leave)
            let resume = app.buttons["pantry.receipt.resume"]
            reveal(resume)
            XCTAssertTrue(resume.label.contains(spanish ? "Revisar qué guardar en la despensa" : "Review what goes in Pantry"), resume.label)
            XCTAssertFalse(commit.exists)
        } else {
            tapReceiptFormCenter(save)
            waitForReceiptDraftSave(spanish: spanish)
            XCUIDevice.shared.press(.home)
        }
        app.terminate()
        launch(reset: false, spanish: spanish)
        reopenPrivateReceiptEntry()
        receiptTap(app.buttons["receipt.draft.resume"])
        reveal(reference)
        XCTAssertEqual(reference.value as? String, "FAMILIA27")
        if !spanish {
            receiptTap(app.navigationBars.buttons["Close"])
            XCTAssertTrue(app.buttons["pantry.receipt"].waitForExistence(timeout: 8))
            XCTAssertFalse(app.alerts["Leave receipt review?"].exists)
            reopenPrivateReceiptEntry()
            receiptTap(app.buttons["receipt.draft.resume"])
            reveal(reference)
            XCTAssertEqual(reference.value as? String, "FAMILIA27")
        }
        let resumedStore = app.textFields["receipt.store"]
        reveal(resumedStore, initiallyUpward: false)
        XCTAssertEqual(resumedStore.value as? String, "Mercado Familiar")
        let dateConfirmation = app.switches["receipt.purchaseDateConfirmation"]
        reveal(dateConfirmation)
        XCTAssertEqual(dateConfirmation.value as? String, "0")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        enableSwitch("receipt.purchaseDateConfirmation")
        receiptTap(app.buttons["receipt.review"])
        let confirm = app.buttons["receipt.commit"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        receiptTap(confirm)
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons[spanish ? "Listo" : "Done"])
        reopenPrivateReceiptEntry()
        XCTAssertTrue(app.buttons["receipt.chooseScreenshot"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["receipt.draft.resume"].exists)
    }

    private func reopenPrivateReceiptEntry() {
        let start = app.buttons["pantry.receipt"]
        if !start.waitForExistence(timeout: 2) {
            receiptTap(app.pantryTab)
        }
        receiptTap(start)
    }

    private func waitForReceiptDraftSave(spanish: Bool) {
        let status = app.staticTexts["receipt.draft.saved"]
        let text = spanish ? "Borrador guardado en este iPhone." : "Draft saved on this iPhone."
        reveal(status, initiallyUpward: false)
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", text), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed)
    }

    func testSystemPhotosReceiptKeepsRecognizedLinesUnselected() throws {
        try openReceiptScreenshotFromPhotos()
        let notice = app.staticTexts["receipt.unsavedReviewNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 25))
        XCTAssertEqual(notice.label, "Save a draft before leaving the app or locking this iPhone. Resume the saved text from Pantry or Receipt history.")
        let oats = app.switches["receipt.document.line.1.1"]
        // The first printed line follows the source fields and OCR notice
        // in a lazy form. Scroll from that notice before inspecting the switch.
        reveal(element("receipt.document.ocrGuidance.1"))
        reveal(oats)
        XCTAssertTrue(oats.label.uppercased().contains("OATS"))
        XCTAssertEqual(oats.value as? String, "0")
        let fee = app.switches["receipt.document.line.1.2"]
        XCTAssertFalse(fee.exists)
        expandReceiptDetails(toReveal: fee)
        XCTAssertTrue(fee.label.uppercased().contains("SERVICE FEE"), fee.debugDescription)
        XCTAssertEqual(fee.value as? String, "0")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)

        receiptTap(app.buttons["receipt.document.inspect.1.1"], initiallyUpward: false)
        XCTAssertTrue(app.staticTexts["Selected printed line"].waitForExistence(timeout: 5))
        let locator = app.buttons["receipt.original.locate"]
        receiptTap(locator)
        let located = element("receipt.original.canvas")
        XCTAssertTrue(located.waitForExistence(timeout: 5))
        XCTAssertTrue(located.label.contains("Page 1, line 1"), located.label)
        XCTAssertTrue(located.label.uppercased().contains("OATS"), located.label)
        tap(app.buttons["receipt.reading.done"])
        XCTAssertTrue(locator.waitForExistence(timeout: 5))
        let originalPage = app.buttons["receipt.original.open"]
        tap(originalPage)
        let canvas = element("receipt.original.canvas")
        let fit = app.buttons["receipt.original.fit"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 5))
        XCTAssertEqual(canvas.value as? String, "100%")
        tap(app.buttons["receipt.original.zoomIn"])
        let doubled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "200%"), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [doubled], timeout: 5), .completed)
        canvas.pinch(withScale: 1.6, velocity: 1)
        XCTAssertNotEqual(canvas.value as? String, "200%")
        XCTAssertTrue(fit.isEnabled)
        tap(fit)
        let fitted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "100%"), object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [fitted], timeout: 5), .completed)
        tap(app.buttons["receipt.reading.done"])
        // Returning restores the opener near the bottom of the inspector. On
        // iOS 17 the form's offscreen first section can be absent from its AX tree.
        XCTAssertTrue(originalPage.waitForExistence(timeout: 5))
        XCTAssertTrue(originalPage.isHittable)
        XCTAssertFalse(canvas.exists)
        tap(app.buttons["receipt.reading.apply"])
        reveal(oats, initiallyUpward: false)
        XCTAssertEqual(oats.value as? String, "0")
        reveal(fee)
        XCTAssertEqual(fee.value as? String, "0")
        enableSwitch("receipt.document.line.1.1")
        let storeIssue = app.buttons["receipt.document.storeIssue"]
        let accept = app.buttons["receipt.document.accept"]
        reveal(storeIssue)
        XCTAssertTrue(storeIssue.isHittable)
        // The issue row can become visible while the lazy Form still excludes
        // the disabled button directly below it from the accessibility tree.
        for _ in 0..<4 {
            if accept.exists { break }
            scrollContent(upward: true)
        }
        guard accept.waitForExistence(timeout: 5) else {
            return XCTFail("Expected the blocked review action after scrolling to the end of the printed lines")
        }
        XCTAssertFalse(accept.isEnabled)
        XCTAssertEqual(accept.label, "Use selected receipt lines")
        receiptTap(storeIssue, initiallyUpward: false)
        let store = app.textFields["receipt.document.store"]
        XCTAssertTrue(store.waitForExistence(timeout: 5))
        XCTAssertEqual(store.label, "Store or receipt name (required)")
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
            return XCTFail("The store issue should open the keyboard without another field tap")
        }
        let typingTip = app.staticTexts["Speed up your typing by sliding your finger across the letters to compose a word."]
        if typingTip.exists { app.buttons["Continue"].tap() }
        app.typeText("Room Market")
        XCTAssertEqual(store.value as? String, "Room Market")
        receiptTap(app.buttons["receipt.document.keyboardDone"])
        XCTAssertFalse(app.switches["I checked these printed lines and physically received food from this purchase."].exists)
        receiptTap(accept)

        let date = app.switches["receipt.purchaseDateConfirmation"]
        XCTAssertTrue(date.waitForExistence(timeout: 10), "The selected image should hand its lines to the receipt editor.")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        let purchaseDay = try confirmPreviousMonthPurchaseDate()
        receiptTap(app.buttons["receipt.action.0"])
        receiptTap(app.buttons["Put this food away"])
        enterReceiptField("Rolled oats", id: "receipt.name.0", replacing: true)
        enterReceiptField("3", id: "receipt.received.0")
        enterReceiptField("2", id: "receipt.usable.0")
        selectReceiptPlace("cupboard")
        receiptTap(app.buttons["receipt.review"])
        let change = app.descendants(matching: .any).matching(NSPredicate(format:
            "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@", "Rolled oats", "Add 2", "Received 3")).firstMatch
        reveal(change)
        XCTAssertTrue(change.exists, app.debugDescription)
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        let stock = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        let oatsLot = stock.matching(NSPredicate(format: "label CONTAINS %@", "Rolled oats")).firstMatch
        XCTAssertTrue(oatsLot.waitForExistence(timeout: 8))
        XCTAssertFalse(stock.matching(NSPredicate(format: "label CONTAINS[c] %@", "SERVICE FEE")).firstMatch.exists)

        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.pantryToolButton("pantry.receiptHistory"))
        assertText("Room Market · " + purchaseDay)
    }

    func testLargestTypeCanChoosePreviousReceiptMonthAfterScrolling() throws {
        openMixedTypedReceipt("Oats 3 count USD 4.20", contentSize: .accessibilityExtraExtraExtraLarge)
        let selected = app.buttons["receipt.purchaseDate"]
        let confirmed = app.switches["receipt.purchaseDateConfirmation"]
        reveal(selected, initiallyUpward: false)
        let original = selected.label
        _ = try choosePreviousMonthPurchaseDate()
        tap(app.buttons["receipt.purchaseDate.cancel"])
        XCTAssertEqual(selected.label, original)
        XCTAssertEqual(confirmed.value as? String, "1")
        receiptTap(selected)
        tap(app.buttons["receipt.purchaseDate.done"])
        XCTAssertEqual(selected.label, original)
        XCTAssertEqual(confirmed.value as? String, "1")

        let day = try confirmPreviousMonthPurchaseDate()
        reveal(selected, initiallyUpward: false)
        XCTAssertTrue(selected.label.contains(day), selected.label)
    }

    private func choosePreviousMonthPurchaseDate() throws -> String {
        let calendar = Calendar.current
        let firstOfMonth = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date())?.start)
        let purchaseDay = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: firstOfMonth))
        let spoken = DateFormatter()
        spoken.locale = Locale(identifier: "en_US")
        spoken.calendar = calendar
        spoken.dateFormat = "EEEE, MMMM d"
        receiptTap(app.buttons["receipt.purchaseDate"])
        let picker = app.datePickers["receipt.purchaseDate.calendar"]
        let previous = picker.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                          "DatePicker.PreviousMonth", "Previous Month")).firstMatch
        receiptTap(previous)
        let dayButton = picker.buttons[spoken.string(from: purchaseDay)]
        XCTAssertTrue(dayButton.waitForExistence(timeout: 5), "The previous month should open.")
        // Moving the calendar must preserve the month the shopper is browsing.
        scrollContent(upward: true)
        XCTAssertTrue(dayButton.waitForExistence(timeout: 5), "Scrolling must preserve the displayed month.")
        receiptTap(dayButton)
        spoken.dateFormat = "MMMM d, yyyy"
        return spoken.string(from: purchaseDay)
    }

    private func confirmPreviousMonthPurchaseDate() throws -> String {
        let date = app.switches["receipt.purchaseDateConfirmation"]
        let day = try choosePreviousMonthPurchaseDate()
        tap(app.buttons["receipt.purchaseDate.done"])
        XCTAssertTrue(date.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let confirmation = date.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertTrue(scrollableArea().contains(confirmation.screenPoint), "Date confirmation must remain reachable without another scroll.")
        XCTAssertEqual(date.value as? String, "0", "Changing the purchase date requires explicit confirmation.")
        confirmation.tap()
        XCTAssertEqual(date.value as? String, "1")
        return day
    }

    private func openShareExtension(from source: String, preferAppsList: Bool = false) {
        let share = app.buttons[source]
        XCTAssertTrue(share.waitForExistence(timeout: 12)); share.tap()
        let name = "Room in the Cart"
        let service = XCUIApplication(bundleIdentifier: "com.apple.SharingUIService")
        let shortcut = NSPredicate(format: "identifier == %@ AND label == %@", "shareCell", name)
        var activity: XCUIElement?
        var opensAppsList = false
        // iOS exposes shareCell entries with no activation point while the
        // activity sheet is moving. Requesting isHittable then can fail the
        // test itself. Only probe it once the cell has settled on screen.
        func presented(_ cell: XCUIElement) -> Bool {
            guard cell.exists, let frame = try? cell.snapshot().frame else { return false }
            return !frame.isEmpty && self.app.frame.contains(frame)
        }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            for scope in [self.app!, service] where scope.state != .notRunning {
                let more = scope.cells["More"].firstMatch
                // Exercise the Apps list even when iOS has already promoted the
                // extension into the grid. The text-file case prefers the shortcut.
                if preferAppsList, presented(more) {
                    activity = more
                    opensAppsList = true
                    return true
                }
                let destination = scope.cells.matching(shortcut).firstMatch
                if presented(destination) {
                    activity = destination
                    return true
                }
                if presented(more) {
                    activity = more
                    opensAppsList = true
                    return true
                }
            }
            return false
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 90) == .completed, let activity else {
            return XCTFail("The system share sheet did not load its destinations. " + self.app.debugDescription)
        }
        tapSettledShareControl(activity)
        if !opensAppsList { return }
        // When the extension registers late, the grid can gain its own matching
        // shareCell behind More. Only the foreground Apps table can be tapped.
        let apps = app.tables.cells
        let namedCells = apps.matching(NSPredicate(format: "label == %@", name))
        // Some iOS versions label only the child, with a separate activityTitleLabel identifier.
        let titledCells = apps.containing(NSPredicate(format: "elementType == %d AND label == %@",
                                                      XCUIElement.ElementType.staticText.rawValue, name))
        let listed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            namedCells.firstMatch.exists || titledCells.firstMatch.exists
        }, object: nil)
        guard XCTWaiter.wait(for: [listed], timeout: 10) == .completed else {
            return XCTFail("Share destination missing from Apps. " + self.app.debugDescription)
        }
        let destinations = namedCells.firstMatch.exists ? namedCells : titledCells
        guard destinations.count == 1 else {
            return XCTFail("Apps lists multiple Room in the Cart destinations. Run with only the tested app variant installed.")
        }
        tapSettledShareControl(destinations.firstMatch)
    }

    private func tapSettledShareControl(_ control: XCUIElement) {
        // Both the system activity grid and the extension expose controls during presentation.
        var previousFrame: CGRect?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard control.exists, let frame = try? control.snapshot().frame,
                  !frame.isEmpty, self.app.frame.contains(frame) else {
                previousFrame = nil
                return false
            }
            defer { previousFrame = frame }
            return previousFrame == frame && control.isEnabled && control.isHittable
        }, object: nil)
        guard XCTWaiter.wait(for: [settled], timeout: 15) == .completed else {
            return XCTFail("The foreground share control did not settle. " + app.debugDescription)
        }
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testSystemShareSheetCanReviewAPlainTextFileAsAShoppingList() {
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "--shopping-list-text-file",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openShareExtension(from: "Share sample grocery text file")
        let list = app.buttons["Use the selected text as a shopping list"]
        XCTAssertTrue(app.buttons["Save receipt file for review"].waitForExistence(timeout: 12), app.debugDescription)
        tapSettledShareControl(list)
        let editor = app.textViews["Review text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(editor.value as? String, "2 cajas de arroz\nCafé")
        let draftRoute = app.staticTexts["Open Shop, then Shared grocery drafts, within seven days. Choose a shopping list and review the text before adding groceries."]
        XCTAssertTrue(draftRoute.exists)
        XCTAssertTrue(app.buttons["Save for review"].exists)
        XCTAssertFalse(app.buttons["Save receipt file for review"].exists)
        captureSystemScreen("Market Journal - Private text review in the iOS share extension")
        tapSettledShareControl(app.buttons["Cancel"])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 12))
    }

    func testSystemShareSheetStagesReceiptForExplicitPrivateReview() throws {
        app.launchArguments = ["--ui-testing", "--receipt-file-source-fixture", "--receipt-share-test-sender", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let marker = app.staticTexts["fixture.receipt.shareToken"]
        XCTAssertTrue(marker.waitForExistence(timeout: 12), app.debugDescription)
        let token = marker.label
        XCTAssertEqual(token.count, 64)
        openShareExtension(from: "Share sample receipt PDF", preferAppsList: true)
        let stage = app.buttons["Save receipt file for review"]
        tapSettledShareControl(stage)
        XCTAssertTrue(app.staticTexts["share.review.ready"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(app.staticTexts["share.review.ready"].label, "Receipt ready to review")
        tapSettledShareControl(app.buttons["Done"])
        XCTAssertTrue(stage.waitForNonExistence(timeout: 12), app.debugDescription)
        app.terminate()
        launch(reset: true, sharedReceiptToken: token)
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.receipt"])
        let waiting = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.sharedWaiting.")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 12), app.debugDescription)
        tap(waiting)
        let open = app.buttons["Open shared receipt"].firstMatch
        let oats = app.switches["receipt.document.line.1.1"]
        XCTAssertTrue(oats.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(oats.label.contains("OATS"))
        XCTAssertEqual(oats.value as? String, "0")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        tap(app.buttons["receipt.document.close"]); tap(app.buttons["receipt.document"])
        tap(app.buttons["Discard shared receipt"].firstMatch)
        tap(app.alerts.buttons["Discard"])
        XCTAssertTrue(open.waitForNonExistence(timeout: 8))
    }

    private func openReceiptAfterPantrySetup() {
        receiptTap(app.buttons["pantry.setup.receipt"])
        XCTAssertTrue(app.buttons["receipt.sections"].waitForExistence(timeout: 8))
    }

    // A partially clipped row can report hittable beneath a sheet navigation bar.
    // Position the exact center in the content, then tap that same point once.
    private func tapReceiptFormCenter(_ control: XCUIElement, initiallyUpward: Bool = true) {
        let center = CGVector(dx: 0.5, dy: 0.5)
        reveal(control, initiallyUpward: initiallyUpward, requiredHit: center)
        let point = control.coordinate(withNormalizedOffset: center)
        guard scrollableArea().contains(point.screenPoint) else {
            return XCTFail("Receipt control center is outside its visible form: " + control.debugDescription)
        }
        point.tap()
    }

    private func tapReceiptAlertAction(_ id: String, named label: String, in container: XCUIElement) {
        // iOS can expose one native alert action as a button wrapping an
        // identically named button. Tap the inner action when it exists.
        let action = container.buttons.matching(identifier: id).firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), container.debugDescription)
        let inner = action.children(matching: .button).matching(identifier: id).firstMatch
        let target = inner.exists ? inner : action
        XCTAssertEqual(target.label, label)
        XCTAssertTrue(target.isHittable, target.debugDescription)
        target.tap()
    }

    private func receiptTap(_ control: XCUIElement, initiallyUpward: Bool = true) {
        reveal(control, initiallyUpward: initiallyUpward)
        control.tap()
    }

    private func selectReceiptPlace(_ option: String, ordinal: Int = 0) {
        receiptTap(app.buttons["receipt.storage.\(ordinal)"])
        let choice = app.buttons["pantry.place." + option]
        receiptTap(choice)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
    }

    private func enterReceiptField(_ text: String, id: String, replacing: Bool = false) {
        let field = editableElement(id)
        // iOS 17 exposes the field and its caption as one row. The editable value sits below the caption.
        let input = CGVector(dx: 0.5, dy: 0.7)
        reveal(field, requiredHit: input)
        field.coordinate(withNormalizedOffset: input).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Expected the keyboard for \(id)")
        if replacing, let previous = field.value as? String, !previous.isEmpty {
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count))
        }
        app.typeText(text)
        XCTAssertEqual(field.value as? String, text)
        receiptTap(app.buttons["receipt.keyboardDone"])
    }
    private func checkReceiptSwitch(_ title: String) {
        enableSwitch(title, position: { [self] toggle in
            reveal(toggle, requiredHit: CGVector(dx: 0.92, dy: 0.5))
        })
    }

    private func reviewManualOatsAtMarket(checkAssistance: Bool = false, storage: String? = nil, paidPrintedTotal: Bool = false, usableAmount: String = "2", correctedName: String? = nil, transactionReference: String? = nil) {
        receiptTap(app.buttons["receipt.scan"])
        let wording = app.textViews["scan.sourceEditor"]
        XCTAssertTrue(wording.waitForExistence(timeout: 8))
        XCTAssertTrue(wording.isHittable, app.debugDescription)
        XCTAssertTrue(scrollableArea().contains(CGPoint(x: wording.frame.midX, y: wording.frame.midY)), app.debugDescription)
        wording.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        wording.typeText("Oats 3 count USD 4.20")
        if app.buttons["scan.sourceDone"].exists { app.buttons["scan.sourceDone"].tap() }
        let label = app.textFields["scan.receipt.store"]
        receiptTap(label)
        label.typeText("Market")
        if app.buttons["scan.sourceDone"].exists { app.buttons["scan.sourceDone"].tap() }
        let printed = app.buttons["Review printed lines"]
        XCTAssertTrue(printed.waitForExistence(timeout: 8))
        printed.tap()
        let printedCheck = app.switches["I checked the printed lines."]
        let labelSide = CGVector(dx: 0.25, dy: 0.5)
        reveal(printedCheck, requiredHit: labelSide)
        XCTAssertEqual(printedCheck.value as? String, "0")
        printedCheck.coordinate(withNormalizedOffset: labelSide).tap()
        let reviewDetails = app.buttons["scan.receipt.review"]
        reveal(reviewDetails)
        XCTAssertEqual(reviewDetails.label, "Review receipt details")
        tapReceiptFormCenter(reviewDetails)
        let reference = app.textFields["receipt.transactionReference"]
        reveal(reference)
        XCTAssertEqual(reference.label, "Transaction reference (optional)")
        XCTAssertGreaterThanOrEqual(reference.frame.height, 44)
        if let transactionReference { enterReceiptField(transactionReference, id: "receipt.transactionReference") }
        if checkAssistance {
            receiptTap(app.buttons["receipt.assistance.0"])
            let offline = app.staticTexts["For optional online help, open an authorized adult account. You can keep editing the receipt here."]
            XCTAssertTrue(offline.waitForExistence(timeout: 8))
            XCTAssertFalse(app.buttons["receipt.assistance.send"].exists)
            receiptTap(app.navigationBars["Help with this line"].buttons["Close"])
            // Returning from line help can leave the switch above the visible rows.
            // Use the shopper's shortcut instead of dragging past the end of the list.
            let checkDate = app.buttons["receipt.purchaseDateIssue"]
            if checkDate.exists && checkDate.isHittable { checkDate.tap() }
        }
        checkReceiptSwitch("I checked the purchase date.")
        receiptTap(app.buttons["receipt.action.0"])
        receiptTap(app.buttons["Put this food away"])
        if let correctedName { enterReceiptField(correctedName, id: "receipt.name.0", replacing: true) }
        let received = app.textFields["receipt.received.0"]
        receiptTap(app.buttons["receipt.printedQuantity.0"])
        XCTAssertEqual(received.value as? String, "3")
        XCTAssertGreaterThanOrEqual(received.frame.height, 44)
        enterReceiptField(usableAmount, id: "receipt.usable.0")
        let destination = app.buttons["receipt.storage.0"]
        reveal(destination)
        XCTAssertEqual(destination.label, "Destination in My Pantry")
        if storage != nil { XCTAssertEqual(destination.value as? String, "Choose a place") }
        let chosen = storage ?? "Cupboard"
        selectReceiptPlace(chosen.lowercased())
        XCTAssertEqual(destination.value as? String, chosen)
        XCTAssertEqual(received.value as? String, "3")
        let printedPrice = app.buttons["receipt.printedPrice.0"]
        reveal(printedPrice)
        XCTAssertEqual(printedPrice.label, "I paid this line total in USD")
        if paidPrintedTotal { printedPrice.tap() }
        receiptTap(app.buttons["receipt.review"])
    }

    private func openMixedTypedReceipt(_ lines: String, contentSize: UIContentSizeCategory? = nil) {
        launch(reset: true, contentSize: contentSize)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        receiptTap(app.buttons["receipt.scan"])
        let wording = app.textViews["scan.sourceEditor"]
        receiptTap(wording)
        wording.typeText(lines)
        let doneID = "scan.sourceDone"
        let done = app.buttons[doneID]
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        let label = app.textFields["scan.receipt.store"]
        receiptTap(label)
        label.typeText("Market")
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        tapReceiptFormCenter(app.buttons["Review printed lines"])
        XCTAssertTrue(element("scan.receipt.printedHeading").waitForExistence(timeout: 8))
        let checked = app.switches["I checked the printed lines."]
        let missingCheck = app.buttons["scan.receipt.review"]
        reveal(missingCheck)
        XCTAssertEqual(missingCheck.label, "Check printed lines to continue")
        tapReceiptFormCenter(missingCheck)
        let revealedCheck = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            checked.exists && checked.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [revealedCheck], timeout: 5), .completed,
                       "The action must reveal the outstanding acknowledgement.")
        XCTAssertFalse(app.textFields["receipt.transactionReference"].exists)
        let labelSide = CGVector(dx: 0.25, dy: 0.5)
        reveal(checked, requiredHit: labelSide)
        XCTAssertEqual(checked.value as? String, "0")
        checked.coordinate(withNormalizedOffset: labelSide).tap()
        let review = app.buttons["scan.receipt.review"]
        reveal(review)
        // Review is gated by this acknowledgment. Observe that action after the
        // label tap, including when the toggle scrolls out of the form's AX tree.
        XCTAssertTrue(review.isEnabled, "One label-side tap must allow review of the printed lines.")
        review.tap()

        checkReceiptSwitch("I checked the purchase date.")
    }

    func testLargestTypeKeepsMultilineReceiptAboveDoneAndOpensOriginalLines() {
        launch(reset: true, contentSize: .accessibilityExtraExtraExtraLarge)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        receiptTap(app.buttons["receipt.scan"])
        let source = app.textViews["scan.sourceEditor"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        let done = app.buttons["scan.sourceDone"]
        if done.exists && done.isHittable { done.tap() }
        let hint = app.staticTexts["scan.receipt.sourceHint"]
        reveal(hint, initiallyUpward: false)
        XCTAssertEqual(hint.label, "Enter one printed line per row.")
        receiptTap(source)
        let lines = "Eggs USD 4.20\nLunch sandwich USD 6.50"
        source.typeText(lines)
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "scan.sourceDone"))
        XCTAssertEqual(source.value as? String, lines)
        XCTAssertLessThanOrEqual(source.frame.maxY, done.frame.minY + 1)
        XCTAssertGreaterThanOrEqual(source.frame.minY, app.navigationBars["Receipt text"].frame.maxY - 1)
        capture("AX5 second receipt line above Done")
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "scan.sourceDone"))
        let store = app.textFields["scan.receipt.store"]
        let name = "Sunday Market"
        receiptTap(store)
        store.typeText(name)
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: "scan.sourceDone"))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "scan.sourceDone"))
        reveal(store, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        XCTAssertEqual(store.value as? String, name)
        XCTAssertFalse(app.staticTexts[name].exists, "VoiceOver should read the store only once.")
        capture("AX5 full receipt name after Done")
        tapReceiptFormCenter(app.buttons["Review printed lines"])
        let originals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "scan.receipt.inspect.")).firstMatch
        reveal(originals)
        XCTAssertEqual(originals.label, "Original lines")
        XCTAssertGreaterThanOrEqual(originals.frame.height, 44)
        tapReceiptFormCenter(originals)
        XCTAssertTrue(app.navigationBars["Printed line"].waitForExistence(timeout: 8))
    }

    func testLargestTypeReceiptActionShowsNameAndSelectedTreatmentAtFullWidth() throws {
        openMixedTypedReceipt("Oats 3 count USD 4.20", contentSize: .accessibilityExtraExtraExtraLarge)
        let action = app.buttons["receipt.action.0"]
        reveal(action)
        XCTAssertEqual(action.label, "Receipt line action")
        XCTAssertEqual(action.value as? String, "Skip this line")
        func chooseTreatment(_ name: String) {
            tapReceiptFormCenter(action)
            let option = app.buttons[name]
            // A form swipe while the native menu is appearing can dismiss it.
            guard option.waitForExistence(timeout: 5) else { return XCTFail("Missing receipt treatment: " + name) }
            option.tap()
        }
        chooseTreatment("Put this food away")
        reveal(action)
        XCTAssertEqual(action.label, "Receipt line action")
        XCTAssertEqual(action.value as? String, "Put this food away")
        XCTAssertGreaterThanOrEqual(action.frame.width, app.frame.width - 80)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        // Verify the visible words that used to break apart. Dynamic Type can
        // legitimately use more lines on another OS or with a different font.
        let content = scrollableArea()
        for _ in 0..<5 {
            let frame = action.frame
            if frame.minY >= content.minY && frame.maxY <= content.maxY { break }
            let offset = frame.midY - content.midY
            scrollContent(upward: offset > 0, area: content, positioningDistance: abs(offset))
        }
        let screenshot = action.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "AX5 receipt action with the selected treatment"
        attachment.lifetime = .keepAlways
        add(attachment)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(screenshot.image.cgImage)).perform([request])
        let words = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ").lowercased().split(whereSeparator: { !$0.isLetter })
        for word in ["receipt", "line", "action", "put", "this", "food", "away"] {
            XCTAssertTrue(words.contains(Substring(word)), "Missing complete visible word: \(word). Read: \(words)")
        }
        chooseTreatment("Ate this")
        XCTAssertEqual(action.value as? String, "Ate this")
        XCTAssertFalse(app.textFields["receipt.received.0"].exists)
    }

    func testReviewReopensKeptPortionAndFocusesItsMissingAmount() {
        openMixedTypedReceipt("Jars 2 ct USD 4.00\nWrap 1 ct USD 5.50\nDate: 2024-11-17")
        let details = app.buttons["receipt.details.1"]
        receiptTap(details)
        receiptTap(app.buttons["receipt.action.1"])
        receiptTap(app.buttons["Kept some"])
        receiptTap(app.buttons["receipt.printedQuantity.1"])
        receiptTap(details, initiallyUpward: false)
        receiptTap(app.buttons["receipt.review"])
        let error = app.staticTexts["receipt.error.usable.1"]
        XCTAssertTrue(error.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(error.label.contains("Wrap"))
        let usable = app.textFields["receipt.usable.1"]
        let done = app.buttons["receipt.keyboardDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(usable.isHittable)
        // Typing without tapping the field verifies the correction moved input focus to Wrap.
        usable.typeText("1/2")
        XCTAssertEqual(usable.value as? String, "1/2")
        receiptTap(done)
        reveal(usable, requiredHit: CGVector(dx: 0.5, dy: 0.5))
        capture("Market Journal - Editable received and usable amounts")
        selectReceiptPlace("cupboard", ordinal: 1)
        receiptTap(app.buttons["receipt.review"])
        let heading = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Market", "November 17, 2024")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Wrap", "Received 1 unit")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(row.label.contains("Add 1/2 unit to Cupboard"), row.label)
        reveal(row)
        capture("Market Journal - Actual received and corrected usable amount before saving")
        receiptTap(app.buttons["receipt.commit"])
        let saved = app.staticTexts["receipt.status"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertEqual(saved.label, "Reviewed receipt lines saved.")
    }

    func testPutAwayOneGroceryFromLunchReceipt() {
        openMixedTypedReceipt("Jars 2 ct USD 4.00\nSandwich 1 ct USD 5.50")
        enterReceiptField("9.50", id: "receipt.total")
        let review = app.buttons["receipt.review"]
        reveal(review)
        XCTAssertFalse(review.isEnabled)
        receiptTap(app.buttons["receipt.intact.0"], initiallyUpward: false)
        selectReceiptPlace("cupboard")
        receiptTap(app.buttons["receipt.details.1"])
        receiptTap(app.buttons["receipt.action.1"])
        receiptTap(app.buttons["Ate this"])
        receiptTap(review)
        let confirm = app.buttons["receipt.commit"]
        reveal(confirm)
        XCTAssertEqual(confirm.label, "Put away food from 1 line")
        let kept = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.preview.stock.")).firstMatch
        reveal(kept, initiallyUpward: false)
        XCTAssertTrue(kept.label.contains("Jars"), kept.label)
        XCTAssertTrue(kept.label.contains("Add 2 units to Cupboard"), kept.label)
        XCTAssertFalse(kept.label.contains("Received 2 units"), kept.label)
        XCTAssertTrue(kept.label.contains("Line price unconfirmed"), kept.label)
        XCTAssertTrue(kept.label.contains("Jars 2 ct USD 4.00"), kept.label)
        let other = app.buttons["receipt.preview.otherLines"]
        reveal(other)
        XCTAssertEqual(other.value as? String, "Collapsed")
        XCTAssertTrue(other.label.contains("1"))
        capture("Kept food on a mixed receipt")
        tapReceiptFormCenter(other)
        let lunch = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Sandwich", "Ate this")).firstMatch
        reveal(lunch)
        XCTAssertTrue(lunch.label.contains("No stock added"), lunch.label)
        receiptTap(confirm)
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        let openLot = app.buttons["receipt.openLot.0"]
        reveal(openLot)
        XCTAssertTrue(openLot.label.contains("Jars") && openLot.label.contains("Cupboard"), openLot.label)
        XCTAssertFalse(app.buttons["receipt.openLot.1"].exists)
        let savedRowLabel = openLot.label
        receiptTap(openLot)
        let summary = element("pantry.lotSummary")
        reveal(summary)
        XCTAssertTrue(summary.label.contains("Jars"), summary.debugDescription)
        receiptTap(app.buttons["pantry.voiceUsedSome"])
        XCTAssertTrue(app.buttons["pantry.recordOneUse"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["pantry.voiceCancel"])
        XCTAssertTrue(app.buttons["pantry.usageHistory"].waitForExistence(timeout: 8))

        // The receipt and its pushed batch share a pantry model. Editing a
        // recount must stay in this batch and leave the receipt on the stack.
        func proposedSummary(_ wording: String) -> XCUIElement {
            // The batch underneath still exposes its saved amount until Confirm.
            app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                "pantry.lotSummary", "Jars, " + wording)).firstMatch
        }
        receiptTap(app.buttons["pantry.recount"])
        let amount = app.textFields["pantry.amount"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "2")
        receiptTap(app.buttons["pantry.addOne"])
        receiptTap(app.buttons["pantry.review"])
        let edit = app.buttons["pantry.cancelReview"]
        XCTAssertTrue(edit.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(edit.label, "Edit entry")
        XCTAssertTrue(proposedSummary("3 units").wait(for: \.isHittable, toEqual: true, timeout: 8))
        receiptTap(edit)
        XCTAssertTrue(amount.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(amount.value as? String, "3", "Edit must preserve the proposed amount.")
        receiptTap(app.buttons["pantry.subtractOne"])
        receiptTap(app.buttons["pantry.subtractOne"])
        receiptTap(app.buttons["pantry.review"])
        let save = app.buttons["pantry.confirm"]
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(proposedSummary("1 unit").wait(for: \.isHittable, toEqual: true, timeout: 8))
        receiptTap(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Jars"].waitForExistence(timeout: 10), app.debugDescription)
        reveal(summary, initiallyUpward: false)
        XCTAssertTrue(summary.label.contains("Jars") && summary.label.contains("1 unit"), summary.debugDescription)

        receiptTap(app.navigationBars.buttons.firstMatch)
        reveal(openLot)
        XCTAssertEqual(openLot.label, savedRowLabel, "Back must return to the same committed receipt line.")
        receiptTap(app.buttons["Done"])
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))
        XCTAssertTrue(lots.matching(NSPredicate(format: "label CONTAINS %@", "Jars")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(lots.matching(NSPredicate(format: "label CONTAINS %@", "Sandwich")).firstMatch.exists)
    }

    func testConflictingReceiptPriceIsVisibleAtPreviewAndLeavesOriginalStockAlone() {
        launch(reset: true)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        reviewManualOatsAtMarket(transactionReference: "MARKET-17")
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])

        reopenPrivateReceiptEntry()
        reviewManualOatsAtMarket(paidPrintedTotal: true, transactionReference: "MARKET-17")
        let notice = app.staticTexts["receipt.status"]
        let receiptBar = app.navigationBars["Check receipt items"]
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard notice.exists, notice.isHittable, receiptBar.exists else { return false }
            let frame = notice.frame
            return frame.minY >= receiptBar.frame.maxY && frame.maxY <= self.app.frame.maxY - 12
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 8), .completed, app.debugDescription)
        XCTAssertEqual(notice.label, "This receipt line already has different confirmed evidence. Open Receipt history to review it.")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        capture("Conflicting paid evidence at the receipt preview action")

        receiptTap(app.buttons["receipt.preview.history"])
        let historyBar = app.navigationBars["Receipt history"]
        XCTAssertTrue(historyBar.waitForExistence(timeout: 8))
        assertText("Paid price unknown")
        assertText("Receipt revision 1")
        XCTAssertFalse(app.buttons["Correct this paid total"].exists)
        XCTAssertFalse(app.buttons["receipt.history.start"].exists)
        receiptTap(historyBar.buttons["Done"])
        XCTAssertTrue(receiptBar.waitForExistence(timeout: 8))
        let proposedPrice = app.textFields["Confirmed paid line total in USD, optional"]
        reveal(proposedPrice, initiallyUpward: false)
        XCTAssertEqual(proposedPrice.value as? String, "4.20")
        XCTAssertFalse(app.buttons["receipt.commit"].exists)

        receiptTap(receiptBar.buttons["Close"])
        let leave = app.alerts["Leave receipt review?"]
        tapReceiptAlertAction("receipt.exit.discard", named: "Discard draft", in: leave)
        XCTAssertTrue(leave.waitForNonExistence(timeout: 5))
        XCTAssertTrue(receiptBar.waitForNonExistence(timeout: 5))
        let oats = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "pantry.lot.", "Oats"))
        XCTAssertTrue(oats.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(oats.count, 1)
        XCTAssertTrue(oats.firstMatch.label.contains("2 units"), oats.firstMatch.label)
        reopenPrivateReceiptEntry()
        XCTAssertTrue(app.buttons["receipt.chooseScreenshot"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["receipt.draft.resume"].exists, "Discarding the conflicting review must not create a private draft.")
    }

    func testRescanReviewRequiresChoosingTheOriginalBeforeSaving() {
        launch(reset: true)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        reviewManualOatsAtMarket(usableAmount: "1")
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.buttons["pantry.receipt"])
        reviewManualOatsAtMarket(usableAmount: "1")
        let original = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.rescan.candidate.")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["receipt.commit"].exists)
        XCTAssertTrue(app.buttons["receipt.rescan.separate"].exists)
        receiptTap(original)
        let usable = app.staticTexts["receipt.rescan.usable.0"]
        reveal(usable)
        XCTAssertEqual(usable.label, "Usable 1 unit")
        receiptTap(app.buttons["receipt.rescan.original"])
        XCTAssertTrue(app.buttons["receipt.commit"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Previously saved on this receipt.")).firstMatch.exists)
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Oats"))
        XCTAssertTrue(lots.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(lots.count, 1)
    }

    func testPesoReceiptReopensWithConfirmedLinePrice() {
        let printed = "Oats 3 count MXN 42.75"
        openMixedTypedReceipt(printed)
        let picker = app.groceryCurrencyPicker("receipt.currency")
        reveal(picker)
        assertGroceryCurrency("MXN", in: picker)
        tapVisibleFormRow(picker, marker: "RECEIPT_CURRENCY_TAP")
        app.selectGroceryCurrency(code: "USD", label: "US dollars (USD)")

        receiptTap(app.buttons["receipt.action.0"])
        receiptTap(app.buttons["Put this food away"])
        receiptTap(app.buttons["receipt.printedQuantity.0"])
        enterReceiptField("3", id: "receipt.usable.0")
        selectReceiptPlace("cupboard")
        let confirmPrice = app.buttons["receipt.printedPrice.0"]
        assertText("The printed currency differs from USD.")
        XCTAssertFalse(confirmPrice.exists)

        tapVisibleFormRow(picker, marker: "RECEIPT_CURRENCY_TAP")
        app.selectGroceryCurrency(code: "MXN", label: "Mexican pesos (MXN)")
        reveal(confirmPrice)
        XCTAssertEqual(confirmPrice.label, "I paid this line total in MXN")
        receiptTap(confirmPrice)
        receiptTap(app.buttons["receipt.review"])
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])

        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.pantryToolButton("pantry.receiptHistory"))
        assertText(printed)
        let paid = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                                        "Paid line total", "MXN", "42.75")).firstMatch
        reveal(paid)
    }

    func testReceiptPaidTotalCanBeMarkedUnknownWithoutBecomingFree() {
        launch(reset: true)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        reviewManualOatsAtMarket(paidPrintedTotal: true)
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        receiptTap(app.pantryToolButton("pantry.receiptHistory"))
        let edit = app.buttons["Correct this paid total"].firstMatch
        reveal(edit)
        let editValue = (edit.value as? String) ?? ""
        XCTAssertTrue(editValue.contains("Oats") && editValue.contains("Market") && editValue.contains("Receipt revision 1"), editValue)
        receiptTap(edit)
        let markUnknown = app.buttons["Mark paid total as unknown"]
        receiptTap(markUnknown)
        app.alerts.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["Paid line total $4.20"].exists)
        receiptTap(markUnknown)
        app.alerts.buttons["Mark as unknown"].tap()
        XCTAssertTrue(app.staticTexts["Price correction saved."].waitForExistence(timeout: 8))

        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.pantryToolButton("pantry.receiptHistory"))
        receiptTap(edit)
        XCTAssertTrue(app.navigationBars["Correct paid price"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Paid price unknown"].exists)
        XCTAssertTrue(app.staticTexts["Receipt revision 2"].exists)
        XCTAssertFalse(markUnknown.exists)
        let price = app.textFields["Corrected paid line total in USD"]
        receiptTap(price)
        price.typeText("0")
        receiptTap(app.buttons["receipt.correctionKeyboardDone"])
        receiptTap(app.buttons["Save price correction"])
        XCTAssertTrue(app.staticTexts["Price correction saved."].waitForExistence(timeout: 8))
        receiptTap(edit)
        XCTAssertTrue(app.staticTexts["Paid line total $0.00"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Receipt revision 3"].exists)
        XCTAssertTrue(markUnknown.exists)
    }

    func testFirstSavedReceiptInvalidatesEmptyHistoryBeforeClosing() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        receiptTap(app.buttons["pantry.setup.apply"])
        let start = app.buttons["receipt.history.start"]
        let empty = app.staticTexts["No confirmed receipt lines yet."]
        let editor = app.navigationBars["Add a receipt"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8), "First-time history opens receipt capture directly")
        receiptTap(editor.buttons["Close"])
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        XCTAssertTrue(start.isHittable && empty.exists, "Cancel must return to the genuine empty history")
        XCTAssertTrue(element("receipt.history.deliveryGuide").label.contains("My delivery receipts"))

        receiptTap(start)
        reviewManualOatsAtMarket()
        receiptTap(app.buttons["receipt.commit"])
        let saved = app.staticTexts["receipt.status"]
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertEqual(saved.label, "Reviewed receipt lines saved.")
        XCTAssertTrue(app.navigationBars["Receipt saved"].exists, "Inspect the history behind the still-open confirmation")
        XCTAssertFalse(empty.exists, "The first-use message must disappear before the possible slide back to history")
        capture("First receipt saved before history dismissal")
        receiptTap(app.buttons["Done"])

        XCTAssertTrue(app.buttons["receipt.putawayHistory"].waitForExistence(timeout: 8))
        XCTAssertTrue(start.isHittable, "Another receipt can be added from populated history")
        XCTAssertFalse(empty.exists)
        reveal(element("receipt.history.confirmedLines"))
        reveal(app.staticTexts["Oats 3 count USD 4.20"])
        reveal(app.staticTexts["Usable 2 units"])
        capture("First confirmed receipt in history")
    }

    func testDatedReceiptRestocksOnlyAfterReviewAndRecognizesTheSavedShoppingNeed() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        receiptTap(app.buttons["pantry.setup.apply"])
        reviewManualOatsAtMarket(correctedName: "Rolled oats")
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        receiptTap(app.buttons["receipt.putawayHistory"])
        receiptTap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Market")).firstMatch)

        let open = app.buttons["receipt.restock.open"]
        let review = app.buttons["receipt.restock.review"]
        let apply = app.buttons["receipt.restock.apply"]
        receiptTap(open)
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertFalse(review.isEnabled)
        checkReceiptSwitch("receipt.restock.food.0")
        receiptTap(review)
        XCTAssertTrue(apply.waitForExistence(timeout: 8))
        receiptTap(app.navigationBars["Shop again"].buttons["Cancel"])

        receiptTap(open)
        checkReceiptSwitch("receipt.restock.food.0")
        receiptTap(review)
        receiptTap(apply)
        XCTAssertTrue(app.navigationBars["Shop again"].buttons["Done"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["receipt.restock.destination"].label, "Open Shopping list")
        receiptTap(app.navigationBars["Shop again"].buttons["Done"])
        receiptTap(open)
        checkReceiptSwitch("receipt.restock.food.0")
        receiptTap(review)
        XCTAssertTrue(app.staticTexts["No new items to add."].waitForExistence(timeout: 8))
        XCTAssertFalse(apply.exists)
        receiptTap(app.buttons["receipt.restock.destination"])
        app.assertSelectedShoppingList(named: "Shopping list")
        XCTAssertTrue(app.tabBars.buttons["Shop"].isSelected)
        XCTAssertTrue(app.buttons["Check Rolled oats"].waitForExistence(timeout: 8))
    }

    func testSpanishReviewedReceiptCopyPreviewsOnlyChosenDetailsAndCancels() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        receiptTap(app.buttons["pantry.setup.apply"])
        XCTAssertTrue(app.navigationBars["Add a receipt"].waitForExistence(timeout: 8))
        reviewManualOatsAtMarket(paidPrintedTotal: true, correctedName: "Rolled oats")
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))

        app.terminate()
        launch(reset: false, spanish: true)
        tap(app.tabBars.buttons["Historial"])
        receiptTap(app.buttons["records.recovery"])
        receiptTap(app.buttons["records.reviewedReceiptCopy"])
        receiptTap(app.buttons["receipt.putawayHistory"])
        receiptTap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Market")).firstMatch)
        let choose = app.buttons["receipt.copy.choose"]
        receiptTap(choose)
        let preview = app.buttons["receipt.copy.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertFalse(preview.isEnabled)
        let name = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.copy.name.")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        checkReceiptSwitch(name.identifier)
        receiptTap(preview)
        let copy = app.staticTexts["receipt.copy.text"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertEqual(copy.label, "Rolled oats")
        receiptTap(app.buttons["receipt.copy.cancel"])
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        receiptTap(choose)
        XCTAssertFalse(preview.isEnabled)

        checkReceiptSwitch("receipt.copy.store")
        checkReceiptSwitch(name.identifier)
        let amount = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.copy.amount.")).firstMatch
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        let paid = amount.label
        checkReceiptSwitch(amount.identifier)
        receiptTap(preview)
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        let selectedText = ["Market", "Rolled oats", paid].joined(separator: "\n")
        XCTAssertEqual(copy.label, selectedText)
        receiptTap(app.buttons["receipt.copy.share"])
        guard let close = readySystemShareClose(in: app, requireStableFrame: true) else { return }
        close.tap()
        XCTAssertTrue(copy.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertEqual(copy.label, selectedText)
        receiptTap(app.buttons["receipt.copy.cancel"])
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
    }

    func testReceiptCameraRefusalKeepsPrivateReceiptAndTypedEntry() {
        app.resetAuthorizationStatus(for: .camera)
        defer { app.resetAuthorizationStatus(for: .camera) }
        launch(reset: true)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        receiptTap(app.buttons["receipt.takePhoto"])
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.matching(NSPredicate(format: "label CONTAINS[c] 'camera'")).firstMatch
        // Simulators without a camera go directly to the alternative input choices.
        if prompt.waitForExistence(timeout: 5) {
            let deny = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(deny.isHittable)
            deny.tap()
        }
        let message = app.staticTexts["receipt.sections.error"]
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        XCTAssertEqual(message.label, "The camera is unavailable. Choose a photo or type the lines instead.")
        XCTAssertTrue(app.buttons["receipt.cameraRecovery.photo"].isHittable)
        receiptTap(app.buttons["receipt.cameraRecovery.type"])
        XCTAssertTrue(app.textViews["scan.sourceEditor"].waitForExistence(timeout: 8))
        receiptTap(app.navigationBars["Receipt text"].buttons["scan.cancel"])
        XCTAssertTrue(message.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["receipt.cameraRecovery.photo"].isHittable)
    }

    func testHistoryRecognizesPrintedAmountWithoutInventingQuantityOrPayment() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        receiptTap(app.buttons["pantry.setup.apply"])
        receiptTap(app.buttons["receipt.scan"])
        let source = app.textViews["scan.sourceEditor"]
        receiptTap(source)
        source.typeText("Blueberries USD 3.25\nYogurt USD 4.80")
        receiptTap(app.buttons["scan.sourceDone"])
        let count = element("scan.receipt.lineCount")
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.contains("2"), count.label)
        capture("History — Two printed lines on receipt paper")
        let store = app.textFields["scan.receipt.store"]
        receiptTap(store)
        store.typeText("Meadow Market")
        receiptTap(app.buttons["scan.sourceDone"])
        receiptTap(app.buttons["Review printed lines"])
        let help = element("scan.receipt.draftHelp")
        XCTAssertTrue(help.waitForExistence(timeout: 8))
        let hint = app.staticTexts.matching(identifier: "scan.receipt.printedAmountReading").firstMatch
        reveal(hint)
        XCTAssertTrue(hint.label.contains("USD 3.25"), hint.label)
        XCTAssertEqual(app.textFields["Printed quantity (optional)"].firstMatch.value as? String ?? "", "")
        XCTAssertEqual(app.textFields["Printed amount (optional)"].firstMatch.value as? String ?? "", "")
        capture("History — Printed amount suggestion before confirmation")
        let reviewed = app.switches["I checked the printed lines."]
        reveal(reviewed)
        XCTAssertEqual(reviewed.value as? String, "0")
    }

    func testCancelingManualReceiptProtectsUnsavedPrintedLines() {
        launch(reset: true)
        tap(app.tabBars.buttons["History"])
        receiptTap(app.buttons["records.privateReceipts"])
        receiptTap(app.buttons["pantry.setup.apply"])
        XCTAssertTrue(app.navigationBars["Add a receipt"].waitForExistence(timeout: 8))
        let scan = app.buttons["receipt.scan"]
        XCTAssertTrue(app.buttons["receipt.chooseScreenshot"].exists)
        receiptTap(scan)
        XCTAssertTrue(app.navigationBars["Receipt text"].waitForExistence(timeout: 8))
        let cancel = app.navigationBars.buttons["scan.cancel"]
        let alert = app.alerts["Discard this receipt draft?"]
        let store = app.textFields["scan.receipt.store"]
        receiptTap(store)
        store.typeText("Harbor Mock Market")
        receiptTap(app.buttons["scan.sourceDone"])
        cancel.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Keep editing"].tap()
        XCTAssertEqual(store.value as? String, "Harbor Mock Market")

        let source = app.textViews["scan.sourceEditor"]
        let lines = "2x Canned lentils 3.20\nPlain yogurt 2.40\nHot lunch 5.00\nService fee 0.45"
        tapReceiptFormCenter(source, initiallyUpward: false)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        source.typeText(lines)
        receiptTap(app.buttons["scan.sourceDone"])
        receiptTap(app.buttons["Review printed lines"])
        let quantity = app.textFields["Printed quantity (optional)"].firstMatch
        receiptTap(quantity)
        quantity.typeText("2 cans")
        receiptTap(app.buttons["scan.sourceDone"])
        let editSource = app.buttons["scan.receipt.editSource"]
        receiptTap(editSource, initiallyUpward: false)
        let replacement = app.textViews["scan.receipt.replacementText"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 5))
        receiptTap(replacement)
        replacement.typeText(" additional text")
        receiptTap(app.navigationBars["Edit source text"].buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Review printed lines"].waitForExistence(timeout: 5))
        // iOS may restore focus to the edited quantity and scroll the lazy source row offscreen.
        if app.keyboards.firstMatch.exists { receiptTap(app.buttons["scan.sourceDone"]) }
        reveal(editSource, initiallyUpward: false)
        XCTAssertFalse(source.isEnabled)
        XCTAssertEqual(source.value as? String, lines)
        let paste = app.buttons["Paste receipt text"]
        func pasteReceipt(_ text: String) {
            UIPasteboard.general.setItems([["public.utf8-plain-text": Data(text.utf8)]], options: [.localOnly: true])
            revealScrollableContent(paste, initiallyUpward: false, entireRow: true)
            XCTAssertTrue(paste.isEnabled)
            paste.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).tap()
        }
        pasteReceipt(lines)
        XCTAssertTrue(app.staticTexts["scan.receipt.pasteNotice"].waitForExistence(timeout: 8))
        pasteReceipt("Replacement cereal 2.00")
        let replace = app.alerts["Replace receipt text?"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.buttons["Keep current text"].tap()
        XCTAssertTrue(app.navigationBars["Review printed lines"].exists)
        reveal(quantity)
        XCTAssertEqual(quantity.value as? String, "2 cans")
        cancel.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Keep editing"].tap()
        XCTAssertEqual(quantity.value as? String, "2 cans")
        reveal(store, initiallyUpward: false)
        XCTAssertEqual(store.value as? String, "Harbor Mock Market")
        reveal(source, initiallyUpward: false)
        XCTAssertEqual(source.value as? String, lines)

        cancel.tap()
        alert.buttons["Discard draft"].tap()
        XCTAssertTrue(scan.waitForExistence(timeout: 5))
        receiptTap(scan)
        XCTAssertTrue(source.waitForExistence(timeout: 5))
        XCTAssertEqual(source.value as? String ?? "", "")
        reveal(store)
        XCTAssertEqual(store.value as? String ?? "", "")
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        receiptTap(app.navigationBars["Add a receipt"].buttons["Close"])
        XCTAssertTrue(app.staticTexts["No confirmed receipt lines yet."].waitForExistence(timeout: 8))
    }

    func testManualReceiptNeedsPhysicalConfirmationBeforeSavingFood() throws {
        launch(reset: true)
        receiptTap(app.pantryTab)
        openReceiptAfterPantrySetup()
        let camera = app.buttons["receipt.takePhoto"]
        let screenshot = app.buttons["receipt.chooseScreenshot"]
        XCTAssertTrue(camera.waitForExistence(timeout: 5) && camera.isHittable)
        XCTAssertTrue(screenshot.exists && screenshot.isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(camera.frame))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(screenshot.frame))
        receiptTap(app.buttons["receipt.sections"])
        XCTAssertTrue(app.navigationBars["Scan receipt sections"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Photograph next section"].isHittable)
        XCTAssertTrue(app.buttons["Choose next section from Photos"].isHittable)
        XCTAssertFalse(app.buttons["receipt.sections.review"].exists)
        receiptTap(app.buttons["Cancel"])
        reviewManualOatsAtMarket(checkAssistance: true, storage: "Fridge")
        XCTAssertTrue(app.buttons["receipt.commit"].waitForExistence(timeout: 8))
        receiptTap(app.buttons["receipt.commit"])
        XCTAssertTrue(app.staticTexts["receipt.status"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["receipt.status"].label, "Reviewed receipt lines saved.")
        let guide = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "receipt.storageGuide.")).firstMatch
        reveal(guide)
        XCTAssertTrue(guide.label.contains("Oats"))
        XCTAssertTrue(guide.label.contains("Fridge") || (guide.value as? String) == "Fridge")
        guide.tap()
        let guideBar = app.navigationBars["Food storage guide"]
        XCTAssertTrue(guideBar.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["foodKeeper.product.585"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["foodKeeper.saveRange"].exists)
        receiptTap(guideBar.buttons.firstMatch)
        receiptTap(app.buttons["Done"])
        let lot = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "pantry.lot.", "Oats")).firstMatch
        XCTAssertTrue(lot.waitForExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        receiptTap(app.pantryTab)
        receiptTap(app.pantryToolButton("pantry.receiptHistory"))
        XCTAssertTrue(app.staticTexts["Oats"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Paid price unknown"].exists)
        receiptTap(app.buttons["Remember this product spelling"])
        let printedWording = app.textFields["Product wording from the printed line"]
        receiptTap(printedWording)
        printedWording.typeText("Oats")
        if app.buttons["receipt.alias.keyboardDone"].exists { app.buttons["receipt.alias.keyboardDone"].tap() }
        receiptTap(app.buttons["Save receipt spelling"])
        XCTAssertTrue(printedWording.waitForNonExistence(timeout: 8))
        receiptTap(app.buttons["Done"])
        let spellings = app.pantryToolButton("pantry.savedSpellings")
        reveal(spellings)
        XCTAssertTrue(spellings.label.contains("Saved receipt spellings"), spellings.label)
        spellings.tap()
        XCTAssertTrue(app.staticTexts["Oats"].firstMatch.waitForExistence(timeout: 8))
        receiptTap(app.buttons["Reset all my receipt spellings"])
        receiptTap(app.alerts.buttons["Forget"])
        XCTAssertTrue(app.staticTexts["No saved receipt spellings."].waitForExistence(timeout: 8))
    }

    /// F02: ordinary Dinners removal, with an independently checked SQLite history.
    func testPrivateMealPreferencesReviewAndRelaunchWithoutStartingPickup() {
        launch(reset: true)
        func open() {
            tap(app.tabBars.buttons["Dinners"])
            tap(element("dinner.mealPreferences"))
        }
        open()
        let field = app.textViews["preferences.exclusions"]
        XCTAssertEqual(field.label, "Excluded ingredients, one per line")
        tap(field); field.typeText("peanut")
        let done = app.buttons["preferences.keyboardDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "preferences.keyboardDone"))
        let minutes = app.textFields["preferences.availableMinutes"]
        reveal(minutes)
        XCTAssertEqual(minutes.label, "Available cooking time in minutes, if limited")
        tap(minutes); minutes.typeText("20")
        tap(done)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "preferences.keyboardDone"))
        let required = app.switches["preferences.requireMinutes"]
        enableSwitch("preferences.requireMinutes")
        tap(element("preferences.review"))
        tap(element("preferences.save"))
        XCTAssertTrue(app.buttons["dinnerStartPickup"].waitForExistence(timeout: 8))
        app.terminate()
        launch(reset: false)
        open()
        reveal(field)
        XCTAssertEqual(field.value as? String, "peanut")
        reveal(minutes)
        XCTAssertEqual(minutes.value as? String, "20")
        reveal(required)
        XCTAssertEqual(required.value as? String, "1")
    }

    func testRemovingOneDinnerPreservesOtherMealManualGroceriesAndProtectedLunchAfterRestart() throws {
        launch(reset: true, sourceRemoval: true)
        func closeEarlierSheet() {
            guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17 else { return }
            let detail = app.navigationBars["Chosen dinner"]
            if detail.exists {
                tap(detail.buttons.firstMatch)
                XCTAssertTrue(detail.waitForNonExistence(timeout: 8))
            }
            let earlier = app.navigationBars["All chosen dinners"]
            if earlier.exists {
                tap(earlier.buttons["Close"])
                XCTAssertTrue(earlier.waitForNonExistence(timeout: 8))
            }
        }
        func openAllDinners() {
            closeEarlierSheet()
            tap(app.tabBars.buttons["Dinners"])
            dinnerRoot()
            tap(app.buttons["All chosen dinners, including earlier dates"])
            XCTAssertTrue(app.navigationBars["All chosen dinners"].waitForExistence(timeout: 8))
        }
        func meal(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "dinnerOccurrence-", title)).firstMatch
        }
        openAllDinners()
        let removed = meal("Tuesday tacos"), survivor = meal("Wednesday quesadillas")
        reveal(removed); let removedID = removed.identifier
        reveal(survivor); let survivorID = survivor.identifier
        XCTAssertNotEqual(removedID, survivorID)
        let removedUUID = try XCTUnwrap(UUID(uuidString: String(removedID.dropFirst("dinnerOccurrence-".count))))
        let survivorUUID = try XCTUnwrap(UUID(uuidString: String(survivorID.dropFirst("dinnerOccurrence-".count))))
        tap(removed)
        let remove = app.buttons["Preview removing this dinner"]
        tap(remove)
        let projected = app.staticTexts.matching(NSPredicate(format: "identifier == %@", "dinnerPreviewMeal-" + removedUUID.uuidString)).firstMatch
        reveal(projected)
        XCTAssertTrue(projected.label.contains("Tuesday tacos"))
        XCTAssertTrue(projected.label.contains("Remove chosen dinner"))
        capture("F02-removal-preview-before-cancel")
        tap(app.buttons["dinnerCancelPreview"])
        XCTAssertTrue(app.navigationBars["Chosen dinner"].waitForExistence(timeout: 5))
        openAllDinners()
        reveal(meal("Tuesday tacos")); XCTAssertEqual(meal("Tuesday tacos").identifier, removedID)
        reveal(meal("Wednesday quesadillas")); XCTAssertEqual(meal("Wednesday quesadillas").identifier, survivorID)
        capture("F02-cancel-retains-both-dinners")
        tap(meal("Tuesday tacos")); tap(remove)
        reveal(projected); XCTAssertTrue(projected.label.contains("Remove chosen dinner"))
        let apply = app.buttons["dinnerApply"]
        reveal(apply); XCTAssertTrue(apply.isEnabled); apply.tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 8))
        let done = app.buttons["dinner.removed.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        tap(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 8))
        openAllDinners()
        reveal(meal("Wednesday quesadillas")); XCTAssertEqual(meal("Wednesday quesadillas").identifier, survivorID)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == %@", removedID)).firstMatch.exists)
        closeEarlierSheet()
        openShoppingList()
        let wraps = app.fullListGrocery(labeled: "Inspect Wraps")
        reveal(wraps); let lineID = wraps.identifier
        let lineUUID = try XCTUnwrap(UUID(uuidString: String(lineID.dropFirst("ledgerInspect-".count))))
        tap(wraps)
        let total = element("ledgerIngredientTotal")
        reveal(total); XCTAssertEqual(total.label, "12 items")
        assertText("Manually added")
        assertText("Wednesday quesadillas"); assertText("Protected: Lunch")
        capture("F02-surviving-grocery-sources")
        restart()
        openAllDinners()
        reveal(meal("Wednesday quesadillas")); XCTAssertEqual(meal("Wednesday quesadillas").identifier, survivorID)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier == %@", removedID)).firstMatch.exists)
        closeEarlierSheet()
        openShoppingList()
        let restored = app.collectionViews.buttons[lineID]
        reveal(restored); XCTAssertEqual(restored.label, "Inspect Wraps"); tap(restored)
        reveal(total); XCTAssertEqual(total.label, "12 items")
        assertText("Manually added")
        assertText("Wednesday quesadillas"); assertText("Protected: Lunch")
        capture("F02-relaunched-surviving-sources")
        // Companion check_source_removal_store.py binds these UI IDs to both
        // immutable saved snapshots. A native pass alone is not the full proof.
        let binding: [String: Any] = ["schema": 1, "sequenceFinished": true,
            "removedOccurrenceID": removedUUID.uuidString, "survivingOccurrenceID": survivorUUID.uuidString,
            "manualLineID": lineUUID.uuidString]
        let receipt = XCTAttachment(data: try JSONSerialization.data(withJSONObject: binding, options: [.sortedKeys]),
                                    uniformTypeIdentifier: "public.json")
        receipt.name = "F02-source-removal-persistence-binding"; receipt.lifetime = .keepAlways; add(receipt)
    }

    func testIngredientContributionActionsHaveSeparateAccessibleTargets() {
        launch(reset: true, sourceRemoval: true)
        openShoppingList()
        tap(app.fullListGrocery(labeled: "Inspect Wraps"))
        XCTAssertFalse(app.buttons["ledgerEditQuantityAndNotes"].exists, "Multiple sources require choosing the specific contribution")
        let edit = app.buttons["Edit quantity and notes for Wednesday quesadillas"]
        reveal(edit)
        let geometry = XCTAttachment(string: "Edit target: \(edit.frame)")
        geometry.name = "ingredient-contribution-action-geometry"
        geometry.lifetime = .keepAlways
        add(geometry)
        capture("ingredient-contribution-actions")
        // CoreGraphics subtraction can report 43.99999999999994 for a 44-point frame.
        let coordinateTolerance: CGFloat = 1e-9
        XCTAssertGreaterThanOrEqual(edit.frame.height + coordinateTolerance, 44, "A contribution action needs a 44-point tap target")
        edit.tap()
        XCTAssertTrue(app.navigationBars["Quantity and notes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Link existing quantity"].exists)
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Inspect ingredient"].waitForExistence(timeout: 5))
        let row = app.cells.containing(.button, identifier: "Edit quantity and notes for Wednesday quesadillas").firstMatch
        let link = row.buttons["Link within an existing amount"]
        reveal(link)
        XCTAssertGreaterThanOrEqual(link.frame.height + coordinateTolerance, 44, "Linking needs its own 44-point tap target")
        link.tap()
        XCTAssertTrue(app.navigationBars["Link existing quantity"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["Quantity and notes"].exists)
        tap(app.buttons["Cancel"])
        capture("ingredient-contribution-actions-after-cancelling")
    }

    func testReceiptUsableCorrectionShowsProtectedMealEffectsBeforeSaving() {
        launch(reset: true, privateRecovery: true)
        func arrivals() {
            shopRoot()
            tap(app.shopToolButton("Pickup, repairs and handoffs"))
            tap(app.buttons["Record what came home"])
            XCTAssertTrue(app.navigationBars["What came home"].waitForExistence(timeout: 8))
        }
        arrivals()
        tap(app.buttons["Correct usable amount"])
        XCTAssertTrue(app.navigationBars["Usable food"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Usable: 6 units"].waitForExistence(timeout: 5))
        fill("7", into: "Correct confirmed usable amount")
        enableSwitch("I checked the identity, units and meal constraints")
        tap(app.buttons["Preview corrected usable amount"])
        func checkMeal(_ name: String, before: String, after: String) {
            let row = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "receiptCorrection.meal.", name)).firstMatch
            reveal(row)
            XCTAssertTrue(row.label.contains(before), row.label)
            XCTAssertTrue(row.label.contains(after), row.label)
        }
        checkMeal("Lunch", before: "Before this change: Allocated: 2 units", after: "After this change: Allocated: 2 units")
        checkMeal("Tuesday tacos", before: "Before this change: Allocated: 4 units", after: "After this change: Allocated: 5 units")
        checkMeal("Wednesday quesadillas", before: "Before this change: Allocated: 0 units", after: "After this change: Allocated: 0 units")
        capture("S08-corrected-receipt-dependent-meals")
        tap(app.buttons["Save correction and recheck meals"])
        XCTAssertTrue(app.navigationBars["What came home"].waitForExistence(timeout: 8))
        restart()
        arrivals()
        assertText("Usable: 7 units")
        XCTAssertEqual(app.buttons.matching(identifier: "Correct usable amount").count, 1)
    }

    private func createReplacementFromPrivatePickup(replaceDraftIngredient: Bool = false) {
        launch(reset: true, privateRecovery: true)
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Repair a meal"])
        tap(element("pickup.mealRecovery"))
        let replace = app.buttons["Replace Wednesday quesadillas"]
        reveal(replace)
        let mealID = String(replace.identifier.dropFirst("mealRecovery.target.".count))
        tap(replace)
        let title = app.textFields["mealRecovery.title"]
        let notes = editableElement("mealRecovery.notes")
        tapVisibleFormRow(title)
        title.typeText("Wednesday bean bowls" + XCUIKeyboardKey.return.rawValue)
        notes.typeText("Heat the beans for dinner")
        XCTAssertEqual(notes.value as? String, "Heat the beans for dinner")
        let done = app.navigationBars["Replace a whole dinner"].buttons["Done"]
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))

        let name = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "mealRecovery.", ".name")).firstMatch
        reveal(name)
        if replaceDraftIngredient {
            let removedFieldID = name.identifier
            tap(app.buttons["Remove ingredient"])
            XCTAssertFalse(app.textFields[removedFieldID].exists)
            tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add ingredient ·")).firstMatch)
            reveal(name, initiallyUpward: false)
            XCTAssertNotEqual(name.identifier, removedFieldID, "A replacement draft row must have its own identity")
            capture("Manual-recovery-removed-row-replaced-with-new-ingredient")
        }
        let ingredientID = String(name.identifier.dropLast(".name".count))
        let nameID = ingredientID + ".name", amountID = ingredientID + ".amount"
        fill("Beans", into: nameID, useVisibleCenter: true, control: app.textFields[nameID])
        choose("Reviewed matching food", value: "Beans")
        let amount = app.textFields[amountID]
        tapVisibleFormRow(amount)
        amount.typeText("4")
        XCTAssertEqual(amount.value as? String, "4")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        enableSwitch("I reviewed every food identity, usable unit and inherited exclusion") {
            self.reveal($0, requiredHit: CGVector(dx: 0.92, dy: 0.5))
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let preview = element("mealRecovery.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 5) && preview.isHittable && preview.isEnabled)
        XCTAssertLessThanOrEqual(preview.frame.maxY, app.tabBars.buttons["Shop"].frame.minY,
            "The recovery action must stay above the floating tab bar.")
        preview.tap()
        let changed = element("mealRecovery.previewMeal." + mealID)
        reveal(changed, initiallyUpward: false)
        XCTAssertTrue(changed.label.contains("Wednesday bean bowls") && changed.label.contains("Still short: 0"), changed.label)
        let tuesday = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "mealRecovery.previewMeal.", "Tuesday tacos")).firstMatch
        reveal(tuesday, initiallyUpward: false)
        XCTAssertTrue(tuesday.label.contains("Still short: 2"), tuesday.label)
        let protected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Protected · unchanged")).firstMatch
        reveal(protected)
        capture("Manual-recovery-preview")
        enableSwitch("I reviewed the replacement and every other meal’s remaining shortage")
        XCTAssertFalse(element("mealRecovery.apply").isEnabled)
        enableSwitch("I accept that unresolved food or timing remains open")
        tap(element("mealRecovery.apply"))
        XCTAssertTrue(element("mealRecovery.saved").waitForExistence(timeout: 8))
        capture("Manual-recovery-saved")
    }

    func testPlacedDinnerSwapUndoReviewsOriginalAndRestoresOnlyThatDinnerAfterRelaunch() {
        createReplacementFromPrivatePickup()
        func openDinners() {
            tap(app.tabBars.buttons["Dinners"])
            dinnerRoot()
            tap(app.buttons["All chosen dinners, including earlier dates"])
        }
        restart()
        openDinners()
        let swapped = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS %@", "Wednesday bean bowls")).firstMatch
        reveal(swapped)
        let occurrence = swapped.identifier
        tap(swapped)
        let undo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mealRecovery.undo.'")).firstMatch
        tap(undo)
        let restored = element("mealRecovery.restoredTitle")
        XCTAssertTrue(restored.waitForExistence(timeout: 8))
        XCTAssertEqual(restored.label, "Wednesday quesadillas")
        let confirm = element("mealRecovery.confirmUndo")
        reveal(confirm)
        XCTAssertFalse(confirm.isEnabled)
        let repeatLabel = "I agree if this replacement repeats an accepted meal"
        if app.switches[repeatLabel].exists { enableSwitch(repeatLabel) }
        enableSwitch("I accept that unresolved food or timing remains open")
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        restart()
        openDinners()
        let saved = app.buttons[occurrence]
        reveal(saved)
        XCTAssertTrue(saved.label.contains("Wednesday quesadillas"), saved.label)
        let tuesday = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS %@", "Tuesday tacos")).firstMatch
        reveal(tuesday)
        XCTAssertTrue(tuesday.exists)
    }

    func testCarryRecoveredDinnerFoodToAnotherNightAndReopenTheDatedTarget() {
        createReplacementFromPrivatePickup()
        tap(app.tabBars.buttons["Dinners"])
        dinnerRoot()
        tap(app.buttons["All chosen dinners, including earlier dates"])
        let dinner = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS %@", "Wednesday bean bowls")).firstMatch
        reveal(dinner)
        let originalID = dinner.identifier
        tap(dinner)
        tap(element("awayCarryover.open"))
        tap(element("awayCarryover.need"))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Wednesday bean bowls ·")).firstMatch)
        tap(element("awayCarryover.supply"))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Beans")).firstMatch)
        for (id, amount) in [("awayCarryover.counted", "4"), ("awayCarryover.reserved", "1 1/2"),
                             ("awayCarryover.servings", "2")] {
            fill(amount, into: id, requireDone: true, useVisibleCenter: true)
            XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "awayCarryover.keyboardDone"))
            XCTAssertEqual(app.textFields[id].value as? String, amount)
        }
        capture("Dinner carryover amounts before confirmation")
        let checked = app.buttons["awayCarryover.checked"]
        tap(checked)
        XCTAssertTrue(checked.isSelected)
        tap(element("awayCarryover.review"))
        let source = app.staticTexts["Physical source: Beans"]
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        // Wait for the new review to settle, then scroll to its approval control.
        // A disabled button can briefly leave the lazy Form’s accessibility tree.
        let approval = app.buttons["awayCarryover.approve"]
        reveal(approval)
        let apply = app.buttons["awayCarryover.apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 5))
        XCTAssertFalse(apply.isEnabled)
        XCTAssertFalse(approval.isSelected)
        tap(approval)
        XCTAssertTrue(approval.isSelected)
        tap(apply)
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "awayCarryover.saved.")).firstMatch
        reveal(saved)
        tap(saved)
        let target = app.navigationBars["Dated physical carryover"]
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        restart()
        tap(app.tabBars.buttons["Dinners"])
        dinnerRoot()
        tap(app.buttons["All chosen dinners, including earlier dates"])
        let matches = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS %@", "Wednesday bean bowls"))
        XCTAssertEqual(matches.count, 2)
        tap(matches.matching(NSPredicate(format: "identifier != %@", originalID)).firstMatch)
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        let reserved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Reserved quantity: 3/2")).firstMatch
        reveal(reserved)
        XCTAssertTrue(reserved.exists)
    }

    func testCreateReplacementFromPrivatePickupAndReopenForCook() throws {
        createReplacementFromPrivatePickup(replaceDraftIngredient: true)
        restart()
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Tell the cook"])
        tap(app.buttons["Prepare complete dated instruction"])
        let instruction = app.textViews["Editable cook instruction"]
        reveal(instruction)
        let copy = try XCTUnwrap(instruction.value as? String)
        for expected in ["Wednesday bean bowls", "Heat the beans for dinner", "Tuesday tacos", "Lunch", "garlic"] {
            XCTAssertTrue(copy.localizedCaseInsensitiveContains(expected), expected)
        }
        XCTAssertFalse(copy.contains("Wednesday quesadillas"))
        tap(app.buttons["Save dated copy"])
        let share = app.buttons["Share saved dated copy"]
        reveal(share)
        XCTAssertTrue(share.isEnabled)
        restart()
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Tell the cook"])
        let reopenedInstruction = app.textViews["Editable cook instruction"]
        func reviewSavedInstruction() {
            // Changing the recipient language creates a new draft. Its pinned
            // Save button can cover part of the saved-copy action below it.
            let saveDraft = app.buttons["Save dated copy"]
            tapVisibleFormRow(app.buttons["Review this saved copy"],
                              above: saveDraft.exists ? saveDraft.frame.minY : nil)
            XCTAssertTrue(saveDraft.waitForNonExistence(timeout: 5))
            reveal(reopenedInstruction, initiallyUpward: false)
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", copy),
                                                     object: reopenedInstruction)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
            XCTAssertEqual(reopenedInstruction.value as? String, copy)
        }
        reviewSavedInstruction()

        let language = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Recipient language")).firstMatch
        reveal(language, initiallyUpward: false)
        language.tap()
        tap(app.buttons["Español (EE. UU.)"])
        reveal(reopenedInstruction)
        let spanish = try XCTUnwrap(reopenedInstruction.value as? String)
        XCTAssertTrue(spanish.hasPrefix("Instrucciones para cocinar"), spanish)
        XCTAssertTrue(spanish.contains("Wednesday bean bowls"))
        // The recipient's preview and its readback timestamp must agree even with an English interface.
        let datedLine = try XCTUnwrap(spanish.components(separatedBy: "\n\n").dropFirst().first)
        let sourceDate = try XCTUnwrap(datedLine.components(separatedBy: " · ").first)
        let recipientLocale = Locale(identifier: "es-US")
        let dateParser = DateFormatter()
        dateParser.locale = recipientLocale
        dateParser.dateStyle = .full
        dateParser.timeStyle = .short
        let preparedAt = try XCTUnwrap(dateParser.date(from: sourceDate), sourceDate)
        let readbackDate = preparedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: recipientLocale))
        reveal(app.staticTexts["Current dated cook instruction"])
        XCTAssertTrue(app.staticTexts[readbackDate].waitForExistence(timeout: 5), "Expected Spanish readback date: \(readbackDate)")
        capture("Cook readback follows the recipient language")
        reviewSavedInstruction()
    }

#endif

#if DEBUG && NATIVE_MICROPHONE_PERMISSION_PROBE
    // Requires a fresh simulator with both app permissions undetermined.
    func testNativeMicrophoneRefusalLeavesTypedCaptureReviewable() throws {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func permissionAlert(containing wording: String) -> XCUIElement? {
            let matches = NSPredicate(format: "label CONTAINS[c] %@", wording)
            for _ in 0..<30 {
                for owner in [app!, springboard] {
                    let alert = owner.alerts.firstMatch
                    if alert.exists && (alert.label.localizedCaseInsensitiveContains(wording)
                                        || alert.staticTexts.matching(matches).firstMatch.exists) {
                        return alert
                    }
                }
                Thread.sleep(forTimeInterval: 0.2)
            }
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = "Missing native prompt: \(wording)"
            evidence.lifetime = .keepAlways
            add(evidence)
            return nil
        }
        func capturePermissionAlert(_ name: String) {
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = name
            evidence.lifetime = .keepAlways
            add(evidence)
        }

        launch(reset: true)
        openShoppingList()
        app.createEmptyShoppingList { tap($0) }
        app.renameSelectedPickup("Fictional microphone pickup")
        tap(element("ledgerImport"))
        fill("2 Wraps", into: "ledgerImportText")
        tap(element("ledger.capture"))
        let captureSheet = app.navigationBars["Capture a list"]
        XCTAssertTrue(captureSheet.waitForExistence(timeout: 8))
        let editor = app.textViews["capture.editor"]
        reveal(editor)
        XCTAssertEqual(editor.value as? String, "2 Wraps")

        tap(element("capture.startSpeech"))
        let speech = try XCTUnwrap(permissionAlert(containing: "speech recognition"), "Native Speech Recognition prompt did not appear")
        let allow = speech.buttons["Allow"]
        XCTAssertTrue(allow.exists && allow.isHittable)
        capturePermissionAlert("B09-native-speech-authorization")
        allow.tap()

        let microphone = try XCTUnwrap(permissionAlert(containing: "microphone"), "Native microphone prompt did not appear after allowing Speech Recognition")
        let refuse = microphone.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
        XCTAssertTrue(refuse.exists && refuse.isHittable)
        capturePermissionAlert("B09-native-microphone-authorization")
        refuse.tap()

        let failure = app.staticTexts["capture.error"]
        reveal(failure)
        XCTAssertTrue(failure.label.contains("permission was not granted"), failure.label)
        XCTAssertFalse(element("capture.stopSpeech").exists)
        XCTAssertFalse(element("capture.useText").exists)
        tap(element("capture.typeItem"))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "2 Wraps")
        tap(element("capture.sourceDone"))
        capture("B09-microphone-refusal-preserves-typed-draft")

        enableSwitch("I checked the wording, amounts, units and exclusions.")
        tap(element("capture.reviewFields"))
        assertText("Actual destination: Fictional microphone pickup")
        assertText("2 Wraps")
        let amount = app.textFields["Total amount, unknown if blank"]
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "2")
        fill("3", into: "Total amount, unknown if blank", replacing: true)
        let reviewed = app.switches["I reviewed this item, amounts, packs, purpose, destination and exclusions, including any unknowns."]
        revealScrollableContent(reviewed, entireRow: true)
        let nativeSwitch = reviewed.switches.firstMatch
        (nativeSwitch.exists ? nativeSwitch : reviewed).tap()
        XCTAssertEqual(reviewed.value as? String, "1")
        tap(element("capture.continue"))
        XCTAssertTrue(captureSheet.waitForNonExistence(timeout: 10))
        tap(element("ledgerCommitImport"))
        restart()
        openShoppingList()
        let savedWraps = app.fullListGrocery(labeled: "Inspect Wraps")
        reveal(savedWraps)
        XCTAssertEqual(savedWraps.value as? String, "3 items")
        capture("B09-typed-amount-reopened-after-microphone-refusal")
    }

#endif

    func testCameraRefusalReturnsToTypedDraft() {
        app.resetAuthorizationStatus(for: .camera)
        defer { app.resetAuthorizationStatus(for: .camera) }
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        fill("2 Wraps", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        tap(element("ledgerCommitImport"))
        openShoppingList()
        tap(app.fullListGrocery(labeled: "Inspect Wraps"))
        tap(element("ledger.scanReferences"))
        tap(app.buttons["Scan a code and match it manually"])
        fill("Wraps", into: "scan.sourceEditor", requireDone: true)
        let consent = app.switches["scan.localConsent"]
        revealScrollableContent(consent, initiallyUpward: false, entireRow: true)
        enableSwitch("scan.localConsent")
        XCTAssertEqual(consent.value as? String, "1")
        let camera = element("scan.camera")
        revealScrollableContent(camera, initiallyUpward: false, entireRow: true)
        XCTAssertTrue(camera.isEnabled)
        camera.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.matching(NSPredicate(format: "label CONTAINS[c] 'camera'")).firstMatch
        if prompt.waitForExistence(timeout: 5) {
            let deny = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(deny.isHittable)
            deny.tap()
            reveal(app.staticTexts["Camera permission was not granted. Type, paste or choose a photo instead."])
        }
        tap(element("scan.typeItem"))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.textViews["scan.sourceEditor"].value as? String, "Wraps")
        app.typeText(" pack")
        XCTAssertEqual(app.textViews["scan.sourceEditor"].value as? String, "Wraps pack")
    }

    private func assertNaturalListPickup(_ name: String) {
        // The review is visible behind the departing capture sheet before it
        // accepts touches. Scrolling to reveal its first row can dismiss it.
        XCTAssertTrue(app.navigationBars["Capture a list"].waitForNonExistence(timeout: 10))
        let destination = app.staticTexts["Pickup for all items: \(name)"]
        XCTAssertTrue(destination.wait(for: \.isHittable, toEqual: true, timeout: 10),
                      "The review must show the exact selected pickup without scrolling.")
    }

    func testFirstNaturalListRestoresPendingPreviewAndCommitsOnlyItsProvisionalPickup() {
        launch(reset: true)
        shopRoot()
        let firstList = element("shop.addFirstList")
        tap(firstList)
        let wording = "Two milks, bread and cereal for next week"
        fill(wording, into: "ledgerImportText")
        tap(element("ledger.capture"))
        enableSwitch("capture.naturalMode")
        tap(element("capture.reviewFields"))
        assertText("Timing in your wording: for next week")
        tap(element("capture.batchPickup"))
        tap(app.buttons["Shopping list (Current pickup)"])
        tap(element("capture.continue"))
        assertNaturalListPickup("Shopping list")
        tap(app.buttons["Close"])
        XCTAssertTrue(firstList.waitForExistence(timeout: 10))
        restart()
        shopRoot()
        tap(firstList)
        assertText(wording)
        tap(element("ledgerCommitImport"))
        app.assertSelectedShoppingList(named: "Shopping list")
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect milks").wait(for: \.isHittable, toEqual: true, timeout: 8))
        for item in ["bread", "cereal"] {
            reveal(app.fullListGrocery(labeled: "Inspect " + item))
        }
        tap(element("ledgerUndoImport"))
        XCTAssertTrue(element("ledgerUndoImport").waitForNonExistence(timeout: 10))
    }

    func testPesoPickupCapSurvivesColdRelaunch() {
        launch(reset: true, region: "MX")
        openShoppingList()
        tap(element("shop.createEmptyList"))
        let picker = app.groceryCurrencyPicker("ledgerShopCurrency")
        reveal(picker)
        assertGroceryCurrency("MXN", in: picker)
        fill("Mercado", into: "ledgerShopName", replacing: true)
        tap(app.buttons["ledgerCreateShop"])

        let facts = app.buttons["ledgerFacts"]
        tap(facts)
        let cap = app.textFields["ledgerCap"]
        reveal(cap)
        XCTAssertTrue((cap.placeholderValue ?? "").contains("MXN") || cap.label.contains("MXN"), cap.debugDescription)
        tap(cap)
        cap.typeText("325.50")
        tap(app.buttons["ledgerFactsKeyboardDone"])
        tap(app.buttons["ledgerReviewFacts"])
        tap(app.buttons["ledgerCommitFacts"])
        XCTAssertTrue(app.buttons["ledgerCommitFacts"].waitForNonExistence(timeout: 8))

        app.terminate()
        launch(reset: false)
        openShoppingList()
        reveal(facts)
        XCTAssertTrue(facts.label.contains("MXN") && facts.label.contains("325.50"), facts.debugDescription)
        tap(facts)
        reveal(cap)
        XCTAssertTrue((cap.placeholderValue ?? "").contains("MXN") || cap.label.contains("MXN"), cap.debugDescription)
        XCTAssertEqual(cap.value as? String, "325.5")
    }

    func testNaturalListReviewsTimingThenAddsOnlyToChosenPickup() {
        launch(reset: true)
        openShoppingList()
        app.createEmptyShoppingList { tap($0) }
        app.renameSelectedPickup("Next week groceries")
        startAnotherPickupFromList()
        // Create closes the name sheet and keyboard together.
        let name = editableElement("ledgerShopName")
        tap(name)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        name.typeText("Friday groceries")
        let entered = expectation(for: NSPredicate(format: "value == %@", "Friday groceries"), evaluatedWith: name)
        wait(for: [entered], timeout: 8)
        tap(element("ledgerCreateShop"))
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        tap(element("ledgerImport"))
        fill("Two milks, bread and cereal for next week", into: "ledgerImportText")
        tap(element("ledger.capture"))
        enableSwitch("capture.naturalMode")
        tap(element("capture.reviewFields"))
        assertText("Timing in your wording: for next week")
        XCTAssertFalse(app.textFields["Total amount, unknown if blank"].exists)
        capture("Natural-list-compact-review-and-unresolved-timing")
        let proceed = element("capture.continue")
        reveal(proceed)
        XCTAssertFalse(proceed.isEnabled)
        tapVisibleFormRow(app.buttons["capture.batchPickup"], marker: "NATURAL_LIST_PICKUP")
        let nextWeek = app.buttons["Next week groceries"]
        guard nextWeek.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("The pickup menu must offer Next week groceries")
        }
        nextWeek.tap()
        tap(proceed)
        assertNaturalListPickup("Next week groceries")
        tap(element("ledgerCommitImport"))
        app.assertSelectedShoppingList(named: "Friday groceries")
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect cereal").exists)
        tap(app.buttons["ledgerShopPicker"])
        tap(app.buttons["Next week groceries"])
        app.assertSelectedShoppingList(named: "Next week groceries")
        XCTAssertTrue(app.fullListGrocery(labeled: "Inspect milks").wait(for: \.isHittable, toEqual: true, timeout: 8))
        for item in ["bread", "cereal"] {
            reveal(app.fullListGrocery(labeled: "Inspect " + item))
        }
    }


    func testCancellingSystemShareKeepsTheFrozenPickupUnplaced() throws {
        try exerciseRetailerShareCancellation()

        let picker = app.buttons["pickup.retailerRecipientLanguage"]
        let preview = app.staticTexts["pickup.datedRetailerPreview"]
        func chooseRecipientLanguage(_ language: String) {
            revealScrollableContent(picker, initiallyUpward: false, entireRow: true)
            // The menu's current value is the trailing control in this Form row.
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            let option = app.buttons[language]
            XCTAssertTrue(option.waitForExistence(timeout: 5), "The recipient language menu must offer \(language)")
            option.tap()
        }
        reveal(preview, initiallyUpward: false)
        let english = preview.label
        chooseRecipientLanguage("Español (EE. UU.)")
        XCTAssertTrue(preview.label.hasPrefix("Compra revisada"))
        XCTAssertTrue(preview.label.contains("Wraps — 2 unidades"))
        let spanish = preview.label
        tap(app.buttons["Print dated list"])
        dismissSystemPrintSheet()
        XCTAssertEqual(preview.label, spanish)
        tap(app.buttons["Copy dated list"])
        capture("Retailer-English-interface-Spanish-copy")

        app.terminate()
        launch(reset: false, spanish: true)
        shopRoot()
        tap(app.shopToolButton("Recogida, ajustes y entregas"))
        tap(app.collectionViews.buttons["Preparar envío a la tienda"])
        reveal(preview)
        XCTAssertEqual(preview.label, spanish)
        chooseRecipientLanguage("Inglés (EE. UU.)")
        XCTAssertEqual(preview.label, english)
        tap(app.buttons["Copiar lista con fecha"])
        capture("Retailer-Spanish-interface-English-copy")
    }

    func testCancellingSystemShareWithReduceMotionKeepsTheFrozenPickupUnplaced() async throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let control = try Self.reduceMotionSwitch(in: settings)
        let original = try Self.switchValue(control)
        addTeardownBlock { [weak self] in
            // Restoring the system setting opens Settings before tearDownWithError.
            // Preserve the failed app screen while it is still on display.
            if let self {
                await MainActor.run {
                    if (self.testRun?.failureCount ?? 0) > 0 {
                        self.captureSystemScreen("Reduce-Motion-failure-before-settings-restoration")
                    }
                }
            }
            try await FreeJourneyUITests.restoreReduceMotion(original)
        }
        try await Self.setReduceMotion(true, using: control, in: settings)
        captureSystemScreen("System Settings - Reduce Motion enabled")

        avoidIOS17SnapshotLoggingCrash()
        try exerciseRetailerShareCancellation()
        XCTAssertTrue(UIAccessibility.isReduceMotionEnabled, "Reduce Motion must stay enabled through relaunch")
    }

    private func exerciseRetailerShareCancellation() throws {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        fill("2 Wraps", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        tap(element("ledgerCommitImport"))
        shopRoot()
        tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"])
        let apply = app.buttons["checkoutReview.save"]
        reveal(apply)
        if apply.frame.midY > scrollableArea().maxY { scrollContent(upward: true) }
        tap(apply)
        tap(app.buttons["Review whole checkout"])
        // Keep the checkout keyboard open while moving between the four adjacent fields.
        for (name, value) in [("Store", "Test market"), ("Branch", "Main branch"),
                              ("Pickup or delivery slot", "Tuesday 5 PM"), ("Source of these prices", "Test checkout")] {
            let field = app.textFields[name]
            tapVisibleFormRow(field, marker: "SHARE_CHECKOUT_FIELD")
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), name)
            let current = try field.snapshot()
            if let old = current.value as? String, !old.isEmpty, old != current.placeholderValue {
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            app.typeText(value)
            XCTAssertEqual(try field.snapshot().value as? String, value, name)
        }
        tap(app.buttons["pickup.checkout.keyboardDone"])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone"),
                      "Checkout fields must be committed before reviewing the retailer total")
        enableSwitch("Retailer total already includes all charges", diagnosticName: "Checkout-inclusive-switch")
        fill("3.00", into: "Inclusive total", requireDone: true)
        tap(app.buttons["Save and evaluate checkout"])
        back(to: "Prepare retailer handoff")
        tap(app.buttons["Prepare retailer handoff"])
        tap(app.buttons["Freeze reviewed basket"])
        let snapshot = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Wraps — 2 units")).firstMatch
        reveal(snapshot)
        XCTAssertTrue(snapshot.exists && snapshot.isHittable, "Show the exact frozen snapshot before opening Share")
        let frozenText = snapshot.label
        tap(app.buttons["Share dated list"])
        guard let close = readySystemShareClose(in: app) else { return }
        captureSystemScreen("Retailer-share-sheet-ready-to-cancel")
        func waitForShareDismissal(timeout: TimeInterval) -> Bool {
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !close.exists || !close.isHittable
            }, object: nil)
            return XCTWaiter.wait(for: [dismissed], timeout: timeout) == .completed
        }
        close.tap()
        // Remote accessibility elements can remain after the sheet moves offscreen.
        // Dismissal and the underlying snapshot becoming queryable are separate waits;
        // a slow snapshot query must not require an already-dismissed Close button.
        if !waitForShareDismissal(timeout: 4) {
            if close.exists && close.isHittable { close.tap() }
            XCTAssertTrue(waitForShareDismissal(timeout: 8),
                          "The share sheet did not dismiss after Close.")
        }
        XCTAssertTrue(snapshot.waitForExistence(timeout: 8), "Return to the frozen snapshot after Close")
        XCTAssertTrue(snapshot.isHittable, "Show the frozen snapshot after Close")
        XCTAssertEqual(snapshot.label, frozenText, "Cancellation must preserve the exact frozen snapshot")
        let cancelled = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Share cancelled")).firstMatch
        reveal(cancelled)
        _ = try XCTUnwrap(cancelled.exists && cancelled.isHittable && (!close.exists || !close.isHittable) ? cancelled : nil,
                          "Show the saved Share cancelled history before relaunching.")
        restart()
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        XCTAssertTrue(app.navigationBars["Pickup"].waitForExistence(timeout: 8))
        assertText("Frozen · placement unconfirmed")
        tap(app.collectionViews.buttons["Prepare retailer handoff"])
        reveal(snapshot)
        XCTAssertEqual(snapshot.label, frozenText, "Cancellation must preserve the exact frozen snapshot")
        assertText("Share cancelled")
        capture("Retailer-share-cancelled-unplaced-after-relaunch")
    }

    private static func reduceMotionSwitch(in settings: XCUIApplication) throws -> XCUIElement {
        settings.activate()
        let control = settings.switches["Reduce Motion"]
        if !control.waitForExistence(timeout: 3) {
            let motion = settings.staticTexts["Motion"]
            if !motion.exists {
                let accessibility = settings.staticTexts["Accessibility"]
                for _ in 0..<6 {
                    if accessibility.exists && accessibility.isHittable { break }
                    settings.swipeUp()
                }
                try XCTUnwrap(accessibility.exists && accessibility.isHittable ? accessibility : nil,
                              "Find the native Accessibility settings").tap()
            }
            try XCTUnwrap(motion.waitForExistence(timeout: 8) && motion.isHittable ? motion : nil,
                          "Find the native Motion settings").tap()
        }
        return try XCTUnwrap(control.waitForExistence(timeout: 8) ? control : nil, "Find the native Reduce Motion switch")
    }

    private static func switchValue(_ control: XCUIElement) throws -> Bool {
        let value = control.value as? String ?? ""
        return try XCTUnwrap(["0": false, "1": true][value],
                             "Read the native Reduce Motion switch")
    }

    private static func setReduceMotion(_ enabled: Bool, using control: XCUIElement, in settings: XCUIApplication) async throws {
        if try switchValue(control) != enabled {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        // A Settings snapshot taken after the tap can describe its root screen.
        // Verify the system preference, then read the switch on the Motion screen.
        try await requireRunnerReduceMotion(enabled)
        let current = try reduceMotionSwitch(in: settings)
        let targetValue = enabled ? "1" : "0"
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", targetValue), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed, "Confirm native Reduce Motion switch state")
    }

    private static func requireRunnerReduceMotion(_ enabled: Bool) async throws {
        for _ in 0..<30 {
            if UIAccessibility.isReduceMotionEnabled == enabled { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(UIAccessibility.isReduceMotionEnabled, enabled, "Read the current OS preference from the XCTest runner")
    }

    private static func restoreReduceMotion(_ original: Bool) async throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        let control = try reduceMotionSwitch(in: settings)
        try await setReduceMotion(original, using: control, in: settings)
    }

    func testFeedbackRemovalKeepsOptOutReachableOnTheClosedPickup() {
        launch(reset: true, privateRecovery: true)
        tap(app.buttons["settings"])
        enableSwitch("Offer optional feedback after a pickup")
        tap(app.buttons["Done"])
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Close the pickup"])
        tapVisibleFormRow(app.buttons["Close this pickup"], marker: "PICKUP_CLOSE")
        verifyFeedbackRemovalAndOptOut()

        restart()
        shopRoot()
        tap(app.buttons["settings"])
        let consent = app.switches["Offer optional feedback after a pickup"]
        reveal(consent)
        XCTAssertEqual(consent.value as? String, "0")
    }

    private func verifyFeedbackRemovalAndOptOut() {
        tap(app.buttons["Record how this pickup turned out"])
        choose("What happened?", value: "I kept my plan")
        choose("Usual workflow", value: "My usual list or notes")
        choose("Compared with your usual workflow", value: "Same result")
        tap(app.buttons["Save my response"])
        assertText("I kept my plan")
        assertText("This pickup counts as zero additional benefit")
        let removeResponse = app.buttons["Remove this response"]
        let feedbackOffer = app.buttons["Record how this pickup turned out"]
        let stopFeedback = app.buttons["Stop offering feedback"]
        tap(removeResponse)
        XCTAssertTrue(removeResponse.waitForNonExistence(timeout: 8))
        // After saving the removal, the feedback section keeps the shopper at the next choices.
        let offerReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"), object: stopFeedback)
        XCTAssertEqual(XCTWaiter.wait(for: [offerReady], timeout: 10), .completed)
        XCTAssertTrue(feedbackOffer.exists)
        capture("Free-removed-response-offer-still-in-view")
        stopFeedback.tap()
        XCTAssertTrue(feedbackOffer.waitForNonExistence(timeout: 8))
    }

    func testFreeDinnerProtectedLunchShortFillRepairSettlementAndNextShop() throws {
        avoidIOS17SnapshotLoggingCrash()
        func applyLibraryDinner() {
            let apply = app.buttons["dinnerApply"]
            tap(apply)
            XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
            // Applying saves asynchronously and dismisses a sheet. Wait for the
            // library's Back control before inspecting its navigation stack.
            let back = app.navigationBars["Dinner library"].buttons.firstMatch
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND hittable == true"), object: back)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed,
                           "Applying the dinner must return to the usable library")
        }
        func verifyChosenDinnerInWeek(expectedShopTitle: String? = nil) {
            // Return to the destination we are opening, without first revealing the library.
            returnToVisibleAnchor(app.buttons["dinnerWeekEntry"], rootTitles: ["Dinners", "Cenas"])
            openMealWeek()
            if let expectedShopTitle {
                // The shop heading precedes the week and unscheduled dinners.
                // Verify the restored title before scrolling down to the meal.
                reveal(app.staticTexts.matching(NSPredicate(format: "label == %@", expectedShopTitle)).firstMatch,
                       initiallyUpward: false)
            }
            let occurrence = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                               "dinnerOccurrence-", "Wrap dinner")).firstMatch
            reveal(occurrence)
        }
        func reviewedField(named name: String, in screen: any XCUIElementSnapshot) -> (any XCUIElementSnapshot)? {
            var pending = [screen]
            while let node = pending.popLast() {
                if node.elementType == .textField || node.elementType == .textView,
                   node.identifier == name || node.label == name || node.placeholderValue == name {
                    return node
                }
                pending.append(contentsOf: node.children.reversed())
            }
            return nil
        }
        func focusReviewedField(_ name: String) throws -> (identity: String, snapshot: any XCUIElementSnapshot)? {
            for attempt in 0...24 {
                let screen = try app.snapshot()
                let field = reviewedField(named: name, in: screen)
                let area = scrollableArea(from: screen)
                let viewport = area.insetBy(dx: 0, dy: 12)
                let frame = field?.frame ?? .zero
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if let field, !frame.isEmpty, viewport.contains(center) {
                    let identity = field.identifier.isEmpty ? name : field.identifier
                    if app.descendants(matching: field.elementType).matching(identifier: identity).firstMatch.isHittable {
                        // Resolve the native field once. Element-relative taps and typing
                        // each resolve it again while the keyboard changes the form.
                        let origin = app.coordinate(withNormalizedOffset: .zero)
                        origin.withOffset(CGVector(dx: center.x - screen.frame.minX, dy: center.y - screen.frame.minY)).tap()
                        return (identity, field)
                    }
                }
                if attempt < 24 {
                    // A fling can carry a located field from behind the keyboard
                    // to behind the navigation bar. Release a measured drag at rest.
                    let distance = !frame.isEmpty && !viewport.contains(center)
                        ? abs(center.y - area.midY) : nil
                    scrollContent(upward: frame.isEmpty ? attempt < 12 : center.y > area.midY,
                                  area: area, bounds: screen.frame, positioningDistance: distance)
                }
            }
            XCTFail("No visible center for reviewed field: \(name)")
            return nil
        }
        func fillReviewedFields(_ fields: [(String, String)], doneIdentifier: String = "Done", doneContainer: XCUIElement? = nil) throws {
            for (name, value) in fields {
                guard let focused = try focusReviewedField(name) else { return }
                let identity = focused.identity
                if ["Ingredient name", "Amount, optional", "Ingredient exclusions, one per line"].contains(name) {
                    XCTAssertTrue(identity.hasPrefix("ingredient."), "Retain the concrete ingredient field")
                }
                app.typeText(value)
                let done = (doneContainer ?? app).buttons.matching(identifier: doneIdentifier).firstMatch
                guard done.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
                    XCTFail("Done must be reachable from \(name)")
                    return
                }
                if doneIdentifier == "ledger.pack.keyboardDone" || doneIdentifier == "pickup.settlement.doneTyping" {
                    guard app.waitForDoneAboveKeyboard(identifier: doneIdentifier) else {
                        XCTFail("The Done button did not settle above the keyboard for \(name)")
                        return
                    }
                    // These controls disappear as soon as the field resigns focus. Tap the
                    // verified visible center so XCTest needn't resolve a disappearing button.
                    let bounds = app.frame
                    let frame = done.frame
                    let point = CGVector(dx: frame.midX - bounds.minX, dy: frame.midY - bounds.minY)
                    app.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
                } else {
                    done.tap()
                }
                let ready = app.waitForKeyboardDismissal(doneIdentifier: doneIdentifier, timeout: 10) { screen in
                    reviewedField(named: identity, in: screen)?.value as? String == value
                }
                XCTAssertTrue(ready, "Done must dismiss the keyboard and preserve the exact value '\(value)' for \(name)")
            }
        }

        launch(reset: true)
        tap(app.buttons["settings"])
        let consent = app.switches["Offer optional feedback after a pickup"]
        reveal(consent)
        XCTAssertEqual(consent.value as? String, "0")
        enableSwitch("Offer optional feedback after a pickup")
        tap(app.buttons["Done"])
        openShoppingList()
        app.createEmptyShoppingList { tap($0) }
        XCTAssertTrue(app.buttons["ledgerImport"].waitForExistence(timeout: 10))
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerLibrary"])
        tap(app.buttons["ledgerNewTemplate"])
        let dinnerDoneBar = app.otherElements["dinnerFocusedKeyboardDoneBar"]
        try fillReviewedFields([
            ("ledgerDinnerTitle", "Wrap dinner"), ("ledgerDinnerServings", "6"),
            ("Ingredient name", "Wraps"), ("Amount, optional", "6"),
            ("Ingredient exclusions, one per line", "No sesame"),
        ], doneContainer: dinnerDoneBar)
        tap(app.buttons["Add serving group"])
        try fillReviewedFields([("Group name", "Lunch"), ("Group servings", "2")], doneContainer: dinnerDoneBar)
        enableSwitch("Protected group")
        tap(app.buttons["ledgerReviewDinner"])
        assertText("Lunch")
        tap(app.buttons["ledgerSaveDinner"])
        tap(app.buttons["Done"])
        tap(app.buttons["ledgerChooseTemplate"])
        applyLibraryDinner()
        verifyChosenDinnerInWeek()
        assertText("Unscheduled")
        capture("Free-dinner-and-protected-lunch")
        restart()
        tap(app.tabBars.buttons["Dinners"])
        verifyChosenDinnerInWeek()
        assertText("Unscheduled")

        openShoppingList()
        tap(app.fullListGrocery(labeled: "Inspect Wraps"))
        tap(app.buttons["ledgerPackChoice"])
        enableSwitch("ledgerCompareAnotherPack")
        try fillReviewedFields([
            ("First pack label", "Four wraps"), ("First pack usable amount", "4"),
            ("First pack price, USD", "2"), ("Second pack label", "Three wraps"),
            ("Second pack usable amount", "3"), ("Second pack price, USD", "1.50"),
            ("Where you checked these packs and prices", "Retailer shelf checked today"),
        ], doneIdentifier: "ledger.pack.keyboardDone")
        tap(app.buttons["ledgerReviewPacks"])
        assertText("Item-only comparison")
        assertText("3.00")
        tap(app.buttons["ledgerChoosePack-b"])
        assertText("Pack choice saved for checkout review.")
        capture("Free-whole-packs-saved-for-checkout-review")
        tap(app.buttons["ledgerPackDone"])
        shopRoot()
        tap(app.shopToolButton("Review checkout"))
        tap(app.buttons["checkoutReview.prepare"])
        assertText("Lunch")
        tap(app.buttons["checkoutReview.save"])
        tap(app.buttons["Review whole checkout"])
        // The saved pack price belongs to the earlier retailer terms. Enter
        // the new terms before reviewing and replacing their pricing evidence.
        for (name, value) in [("Store", "Family market"), ("Branch", "Main branch"),
                              ("Pickup or delivery slot", "Tuesday 5 PM")] {
            // The hosted failure spent 54 seconds entering these three fields,
            // including repeated lookups across keyboard changes. Retain the field's
            // identity and prior value, then type into that verified focus.
            guard let focused = try focusReviewedField(name) else { return }
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.exists || keyboard.waitForExistence(timeout: 5), "Show the keyboard for \(name)")
            if let old = focused.snapshot.value as? String, !old.isEmpty, old != focused.snapshot.placeholderValue {
                app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            app.typeText(value)
            XCTAssertEqual(reviewedField(named: focused.identity, in: try app.snapshot())?.value as? String, value, name)
        }
        tap(app.buttons["pickup.checkout.keyboardDone"])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone", timeout: 5),
                      "Done must leave the checkout unobscured and remove its input bar")
        assertText("Pricing details to preserve")
        assertText("Wraps")
        assertText("$3.00")
        assertText("These prices belong to different checkout terms. Review them and enter fresh evidence.")
        let saveCheckout = app.buttons["Save and evaluate checkout"]
        reveal(saveCheckout)
        XCTAssertFalse(saveCheckout.isEnabled, "Changed retailer terms require reviewed replacement pricing")
        tap(app.buttons["Replace pricing after review"])
        tap(app.buttons["Start replacement pricing"])
        let source = app.textFields["Source of these prices"]
        reveal(source, initiallyUpward: false)
        XCTAssertEqual(source.value as? String, source.placeholderValue, "Replacement pricing starts with a blank source")
        guard let focusedSource = try focusReviewedField("Source of these prices") else { return }
        let sourceKeyboard = app.keyboards.firstMatch
        XCTAssertTrue(sourceKeyboard.exists || sourceKeyboard.waitForExistence(timeout: 5), "Show the keyboard for Source of these prices")
        app.typeText("Retailer preview reviewed by shopper")
        XCTAssertEqual(reviewedField(named: focusedSource.identity, in: try app.snapshot())?.value as? String,
                       "Retailer preview reviewed by shopper", "Source of these prices")
        tap(app.buttons["pickup.checkout.keyboardDone"])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone"),
                      "Done must leave the checkout unobscured and remove its input bar")
        XCTAssertEqual(source.value as? String, "Retailer preview reviewed by shopper")
        enableSwitch("Retailer total already includes all charges")
        let total = app.textFields["Inclusive total"]
        try fillReviewedFields([("Inclusive total", "3.00")], doneIdentifier: "pickup.checkout.keyboardDone")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "pickup.checkout.keyboardDone", timeout: 10))
        XCTAssertEqual(try total.snapshot().value as? String, "3.00")
        func tapCheckoutAction(_ button: XCUIElement) throws {
            reveal(button)
            let snapshot = try button.snapshot()
            let bounds = app.frame
            let frame = snapshot.frame
            let center = CGPoint(x: frame.midX, y: frame.midY)
            XCTAssertTrue(snapshot.isEnabled && button.isHittable)
            guard scrollableArea().contains(center) else {
                tapVisibleFormRow(button, marker: "CHECKOUT_REVIEW_TAP")
                return
            }
            // Tap the verified screen position so XCTest need not resolve the form button again across the sheet transition.
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: center.x - bounds.minX, dy: center.y - bounds.minY)).tap()
        }
        try tapCheckoutAction(saveCheckout)
        let checkoutReview = app.navigationBars["Review checkout changes"]
        XCTAssertTrue(checkoutReview.waitForExistence(timeout: 5))
        assertText("Proposed checkout quote")
        assertText("Family market · Main branch")
        assertText("Pickup · Tuesday 5 PM")
        assertText("Retailer preview reviewed by shopper")
        assertText("$3.00")
        let saveReviewed = app.buttons["Save reviewed checkout"]
        try tapCheckoutAction(saveReviewed)
        XCTAssertTrue(checkoutReview.waitForNonExistence(timeout: 8))
        // These are the checkout heading and the exact total shown after the sheet closes.
        reveal(app.staticTexts.matching(identifier: "Saved checkout result").firstMatch)
        reveal(app.staticTexts.matching(identifier: "$3.00").firstMatch)
        back(to: "Prepare retailer handoff")
        tap(app.buttons["Prepare retailer handoff"])
        tap(app.buttons["Freeze reviewed basket"])
        tap(app.buttons["Copy dated list"])
        capture("Free-frozen-placement-unconfirmed")
        restart()
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        assertText("Frozen · placement unconfirmed")
        tap(app.collectionViews.buttons["Prepare retailer handoff"])
        let placeOrder = app.buttons["I placed this order"]
        reveal(placeOrder)
        // A sliver above the floating tab bar can report hittable. Bring the
        // complete control into the content area before the single native tap.
        for _ in 0..<12 {
            let area = scrollableArea(), frame = placeOrder.frame
            if placeOrder.isHittable && frame.minY >= area.minY && frame.maxY <= area.maxY { break }
            scrollContent(upward: frame.midY > area.midY, area: area)
        }
        let placementArea = scrollableArea(), placementFrame = placeOrder.frame
        XCTAssertTrue(placeOrder.isHittable && placeOrder.isEnabled)
        XCTAssertGreaterThanOrEqual(placementFrame.minY, placementArea.minY)
        XCTAssertLessThanOrEqual(placementFrame.maxY, placementArea.maxY)
        XCTAssertGreaterThanOrEqual(placementFrame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(placementFrame.maxX, app.frame.maxX)
        capture("Free-order-report-control-fully-visible")
        placeOrder.tap()
        // Return only from this destination. Never keep popping because an
        // asynchronously created arrival action is not in the hierarchy yet.
        let handoff = app.navigationBars["Retailer handoff"]
        if handoff.exists { handoff.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(app.navigationBars["Pickup"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Placement reported · original order locked"].waitForExistence(timeout: 10))
        tap(app.buttons["Record what came home"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Original order line")).firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Wraps · ")).firstMatch)
        choose("What happened", value: "Partial fill")
        try fillReviewedFields([
            ("Physical amount received", "4"), ("Confirmed usable amount (optional)", "4"),
        ], doneIdentifier: "arrival.keyboardDone")
        enableSwitch("I checked the identity, units and meal constraints")
        tap(app.buttons["Save observed arrival"])
        let savedArrival = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Correct usable amount")).firstMatch
        reveal(savedArrival)
        XCTAssertTrue(savedArrival.exists)
        capture("Free-observed-short-fill")
        tap(app.buttons["Review protected portions and repair meals"])
        assertText("Lunch")
        assertText("Still short")
        choose("Reviewed matching food need", value: "Wraps")
        try fillReviewedFields([
            ("Actual food or freezer batch", "Two checked freezer wraps"), ("Confirmed usable amount", "2"),
        ])
        enableSwitch("I reviewed identity, exclusions and usable quantity")
        tap(app.buttons["Confirm this separate stock lot"])
        choose("Affected meal need", value: "Wrap dinner")
        let repair = "Set aside two lunch wraps first. Use the two checked freezer wraps for dinner. Keep sesame excluded."
        try fillReviewedFields([("Exact food, portions, exclusions and instructions", repair)])
        tap(app.buttons["Save reviewed repair instructions"])
        reveal(app.staticTexts.matching(NSPredicate(format: "label == %@", repair)).firstMatch)
        let previewCook = app.buttons["Preview a dated cook instruction"]
        reveal(previewCook)
        XCTAssertTrue(previewCook.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        tap(previewCook)
        tap(app.buttons["Prepare complete dated instruction"])
        let instruction = app.textViews["Editable cook instruction"]
        reveal(instruction)
        let reviewedInstruction = try XCTUnwrap(instruction.value as? String)
        XCTAssertTrue(reviewedInstruction.contains("set aside first"))
        XCTAssertTrue(reviewedInstruction.contains("No sesame"))
        XCTAssertTrue(reviewedInstruction.contains("Set aside two lunch wraps first"))
        // A partially exposed button under the tab bar can report as hittable.
        // Require a visible center and a completed save before killing the app.
        tapVisibleFormRow(app.buttons["Save dated copy"], marker: "COOK_SAVE_COPY")
        let savedCopy = app.buttons["Share saved dated copy"]
        XCTAssertTrue(savedCopy.waitForExistence(timeout: 10))
        reveal(savedCopy)
        XCTAssertFalse(app.buttons["Save dated copy"].exists)
        capture("Free-complete-cook-note")
        restart()
        shopRoot()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Tell the cook"])
        // The history row names the dated revision. Open it to check the
        // complete saved copy, including protected lunch and exclusions.
        tap(app.buttons["Review this saved copy"])
        let reopened = app.textViews["Editable cook instruction"]
        reveal(reopened, initiallyUpward: false)
        XCTAssertEqual(reopened.value as? String, reviewedInstruction)
        capture("Free-reopened-cook-note")
        back(to: "Close the pickup")
        tap(app.buttons["Close the pickup"])
        try fillReviewedFields([("Amount (USD)", "2.00")], doneIdentifier: "pickup.settlement.doneTyping")
        tap(app.buttons["Save financial evidence"])
        let missingReceipt = app.alerts["Evidence not saved"]
        XCTAssertTrue(missingReceipt.waitForExistence(timeout: 5))
        XCTAssertTrue(missingReceipt.staticTexts["Enter a valid amount and evidence ID. Credits must link to an original posted charge."].exists)
        missingReceipt.buttons["Done"].tap()
        let recordType = app.buttons["pickup.settlement.kind"]
        let originalType = recordType.value as? String
        tap(recordType)
        tap(app.buttons["Payment hold"])
        let changeAlert = app.alerts["Replace this evidence draft?"]
        XCTAssertTrue(changeAlert.waitForExistence(timeout: 5))
        XCTAssertTrue(changeAlert.buttons["Start fresh evidence"].exists)
        let cancelChange = changeAlert.buttons["Cancel"]
        XCTAssertTrue(cancelChange.isHittable)
        cancelChange.tap()
        XCTAssertTrue(changeAlert.waitForNonExistence(timeout: 5))
        XCTAssertEqual(recordType.value as? String, originalType)
        XCTAssertEqual(app.textFields["Amount (USD)"].value as? String, "2.00")
        try fillReviewedFields([("Unique receipt or transaction evidence ID", "net-receipt-2")],
                               doneIdentifier: "pickup.settlement.doneTyping")
        tap(app.buttons["Save financial evidence"])
        assertText("2.00")
        XCTAssertFalse(app.buttons["Record how this pickup turned out"].exists)
        tapVisibleFormRow(app.buttons["Close this pickup"], marker: "PICKUP_CLOSE")
        verifyFeedbackRemovalAndOptOut()
        capture("Free-settlement-keeps-food-separate")
        tap(app.buttons["Review next shop"])
        tap(app.buttons["Create fresh next-shop draft"])
        tap(app.buttons["pickupOpenCreatedNextList"])
        assertText("Store not set")
        assertText("Date not set")
        tap(app.tabBars.buttons["Dinners"])
        dinnerRoot()
        tap(app.buttons["dinnerLibrary"])
        tap(app.buttons["ledgerChooseTemplate"])
        applyLibraryDinner()
        verifyChosenDinnerInWeek()
        capture("Free-one-dinner-reused-for-next-shop")
        restart()
        tap(app.tabBars.buttons["Dinners"])
        verifyChosenDinnerInWeek(expectedShopTitle: "Next shop")
        tap(app.tabBars.buttons["History"])
        tap(app.buttons["Saved pickup decisions on this iPhone"])
        assertText("Set aside two lunch wraps first")
        assertText("Meal outcome unconfirmed")
        capture("Free-saved-repair-decision-without-inferred-outcome")
    }

    /// S14.01: the source URL is evidence, not a prerequisite for local planning.
    /// Uses ordinary UI and an empty isolated workspace; no seeded dinner fixture.
    func testUnavailableRecipeSourceLeavesServingsAndPortionAllocationEditableAfterRestart() {
        let decisionCancel = app.buttons["dinnerDecisionCancel"]
        let title = "Unavailable-source lentil wraps"
        let source = "https://vanished-recipe.invalid/lentil-wraps"
        let notes = "Warm the wraps and serve the lentils separately."
        func field(_ name: String) -> XCUIElement {
            if #available(iOS 27, *) {
                return app.textFields.matching(identifier: name).firstMatch
            }
            // Older SwiftUI versions expose vertical TextFields as TextViews.
            let types: [XCUIElement.ElementType] = [.textField, .textView]
            return app.descendants(matching: .any).matching(identifier: name)
                .matching(NSPredicate(format: "elementType IN %@", types.map { $0.rawValue })).firstMatch
        }
        func assertField(_ name: String, _ expected: String) {
            let target = field(name)
            reveal(target)
            do {
                // All input has finished or the saved editor is open. Read the actual
                // field once so a slow accessibility query cannot outlive a predicate timer.
                let snapshot = try target.snapshot()
                let value = snapshot.value as? String
                if value != expected {
                    let facts = [
                        "Field: \(name); expected: \(expected)",
                        "Value: \(String(reflecting: snapshot.value)); placeholder: \(String(reflecting: snapshot.placeholderValue))",
                        "Label: \(snapshot.label); identifier: \(snapshot.identifier)",
                        "Enabled: \(snapshot.isEnabled); frame: \(snapshot.frame)"
                    ]
                    let attachment = XCTAttachment(string: facts.joined(separator: "\n"))
                    attachment.name = "S14-failed-field-value-boundary"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                XCTAssertEqual(value, expected, "Persisted or entered value for \(name)")
            } catch {
                XCTFail("Could not read \(name): \(error)")
            }
        }
        func enter(_ value: String, _ name: String, replacing: Bool = false) {
            let target = field(name)
            reveal(target)
            if #unavailable(iOS 27), target.elementType == .textView {
                target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                target.tap()
            }
            if replacing, let old = target.value as? String, old != target.placeholderValue {
                target.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count))
            }
            target.typeText(value)
            let doneBar = app.otherElements["dinnerFocusedKeyboardDoneBar"]
            let done = doneBar.exists ? doneBar.buttons["Done"] : app.buttons["Done"]
            if done.exists && done.isHittable {
                // Synthesized typing briefly hides the keyboard. Its Return key can
                // occupy the former position of Done as the keyboard slides back.
                let identifier = done.identifier
                guard app.waitForDoneAboveKeyboard(identifier: identifier) else {
                    XCTFail("The Done button (\(identifier)) did not settle above the keyboard for \(name).")
                    return
                }
                done.tap()
            }
            assertField(name, value)
        }
        func openLibrary() {
            tapVisibleFormRow(app.buttons["dinnerLibrary"], marker: "RECIPE_SOURCE_LIBRARY")
            XCTAssertTrue(app.navigationBars["Dinner library"].waitForExistence(timeout: 8), app.debugDescription)
        }
        func openChosen(expectedID: String? = nil) -> String {
            tap(app.buttons["All chosen dinners, including earlier dates"])
            XCTAssertTrue(app.navigationBars["All chosen dinners"].waitForExistence(timeout: 8))
            let matches = app.buttons.matching(NSPredicate(format:
                "identifier BEGINSWITH 'dinnerOccurrence-' AND label CONTAINS %@", title))
            let occurrence = matches.firstMatch
            reveal(occurrence)
            XCTAssertEqual(matches.count, 1, "Editing must not duplicate the chosen dinner")
            let identifier = occurrence.identifier
            if let expectedID { XCTAssertEqual(identifier, expectedID) }
            tap(occurrence)
            XCTAssertTrue(app.navigationBars["Chosen dinner"].waitForExistence(timeout: 8))
            return identifier
        }
        func openBindings() {
            tapVisibleFormRow(app.buttons["dinnerGuests"], marker: "RECIPE_SOURCE_GUESTS")
            XCTAssertTrue(app.navigationBars["Guests and protected portions"].waitForExistence(timeout: 8))
        }
        func saveBindings() {
            let save = app.buttons["Save reviewed ingredient bindings"]
            tap(save)
            let idle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: save)
            XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 8), .completed)
            XCTAssertFalse(element("dinnerError").exists)
            tap(decisionCancel)
            XCTAssertTrue(decisionCancel.waitForNonExistence(timeout: 8))
        }

        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        enter("Unavailable-source pickup", "ledgerShopName")
        let create = app.buttons["ledgerCreateShop"]
        tap(create)
        XCTAssertTrue(create.waitForNonExistence(timeout: 10), "Saving the list must dismiss its sheet.")
        openLibrary()
        tap(app.buttons["ledgerNewTemplate"])
        enter(title, "ledgerDinnerTitle")
        enter("3", "ledgerDinnerServings")
        tap(app.buttons["dinner.recipeDetails"])
        enter(notes, "Notes")
        enter(source, "Source URL, optional")
        enter("Wraps", "Ingredient name")
        enter("6", "Amount, optional")
        tap(app.buttons["Add serving group"])
        enter("Dinner", "Group name")
        enter("3", "Group servings")
        capture("S14-unavailable-source-remains-editable")
        tap(app.buttons["ledgerReviewDinner"])
        tap(app.buttons["ledgerSaveDinner"])
        tap(app.buttons["Done"])
        tap(app.buttons["ledgerChooseTemplate"])
        XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 8))
        let previewMeals = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerPreviewMeal-"))
        let previewNeeds = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerPreviewNeed-"))
        XCTAssertEqual(previewMeals.firstMatch.label, "\(title), Servings: 3, Unscheduled")
        XCTAssertEqual(previewNeeds.firstMatch.label, "Wraps, New need, After: 6 units")
        let apply = app.buttons["dinnerApply"]
        XCTAssertTrue(apply.isEnabled)
        tap(apply)
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        dinnerRoot()
        let occurrenceID = openChosen()
        assertText("Servings: 3")
        openBindings()
        enter("6", "Current amount for this group")
        saveBindings()
        openBindings()
        assertField("Current amount for this group", "6")
        tap(decisionCancel)
        XCTAssertTrue(decisionCancel.waitForNonExistence(timeout: 8))

        tap(app.buttons["Edit quantities manually"])
        XCTAssertTrue(app.navigationBars["Manual quantities"].waitForExistence(timeout: 8))
        enter("4", "Total servings", replacing: true)
        enter("4", "Group servings", replacing: true)
        enter("8", "Amount, optional", replacing: true)
        tap(app.buttons["Review"])
        XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 8))
        tap(apply)
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        XCTAssertFalse(element("dinnerError").exists)
        app.navigationBars["Manual quantities"].buttons.firstMatch.tap()
        assertText("Servings: 4")
        openBindings()
        // Manual amount changes intentionally discard stale bindings. Review the
        // new allocation explicitly; never assume the previous amount was scaled.
        enter("8", "Current amount for this group", replacing: true)
        saveBindings()
        openBindings()
        assertField("Current amount for this group", "8")
        capture("S14-edited-serving-allocation-before-restart")
        tap(decisionCancel)
        XCTAssertTrue(decisionCancel.waitForNonExistence(timeout: 8))

        restart()
        tap(app.tabBars.buttons["Dinners"])
        _ = openChosen(expectedID: occurrenceID)
        assertText("Servings: 4")
        assertText(notes)
        openBindings()
        assertField("Current amount for this group", "8")
        capture("S14-allocation-persisted-after-restart")
        tap(decisionCancel)
        XCTAssertTrue(decisionCancel.waitForNonExistence(timeout: 8))
        tap(app.buttons["Edit quantities manually"])
        assertField("Total servings", "4")
        assertField("Group name", "Dinner")
        assertField("Group servings", "4")
        assertField("Amount, optional", "8")
        capture("S14-weekly-amounts-persisted-after-restart")

        // Inspect the original reusable dinner without saving a new version.
        // Weekly edits must not rewrite its original servings, recipe or source.
        // The library row can be below the fold at the root. Follow the actual
        // back controls and verify each destination before looking for that row.
        for (source, destination) in [("Manual quantities", "Chosen dinner"),
                                      ("Chosen dinner", "All chosen dinners"),
                                      ("All chosen dinners", "Dinners")] {
            let sourceBar = app.navigationBars[source]
            let labeledBack = sourceBar.buttons[destination]
            let backButton = labeledBack.exists ? labeledBack : sourceBar.buttons["BackButton"]
            XCTAssertTrue(backButton.waitForExistence(timeout: 8) && backButton.isHittable)
            backButton.tap()
            XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 8))
        }
        openLibrary()
        tap(app.buttons["Review as a new dinner version"])
        assertField("ledgerDinnerTitle", title)
        assertField("ledgerDinnerServings", "3")
        tap(app.buttons["dinner.recipeDetails"])
        assertField("Notes", notes)
        assertField("Source URL, optional", source)
        assertField("Ingredient name", "Wraps")
        assertField("Amount, optional", "6")
        assertField("Group name", "Dinner")
        assertField("Group servings", "3")
        capture("S14-original-recipe-and-source-preserved")
    }

    func testPairingEnumerationUsesTheChosenScheduleAndDoesNotOfferItAgain() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        fill("Dinner plan", into: "ledgerShopName")
        createShopAndOpenDinnerLibrary()
        tap(app.buttons["ledgerNewTemplate"])
        fill("Pepper rice", into: "ledgerDinnerTitle"); fill("3", into: "ledgerDinnerServings")
        // Enter adjacent ingredient fields before dismissing the keyboard.
        let ingredient = editableElement("Ingredient name")
        tapVisibleFormRow(ingredient)
        ingredient.typeText("Peppers")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let amount = editableElement("Amount, optional")
        let accessory = app.otherElements["SystemInputAssistantView"].firstMatch
        tapVisibleFormRow(amount, above: accessory.exists ? min(accessory.frame.minY, keyboard.frame.minY) : keyboard.frame.minY)
        amount.typeText("1 1/2")
        XCTAssertEqual(amount.value as? String, "1 1/2")
        let done = app.buttons["Done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "Done"))
        tap(element("ledgerReviewDinner")); tap(element("ledgerSaveDinner")); tap(app.buttons["Done"])
        tap(element("ledgerChooseTemplate"))
        let need = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'dinnerPreviewNeed-'")).firstMatch
        XCTAssertTrue(need.waitForExistence(timeout: 8))
        XCTAssertEqual(need.label, "Peppers, New need, After: 3/2 units")
        let apply = app.buttons["dinnerApply"]
        tap(apply)
        // Apply saves asynchronously before dismissing its decision sheet.
        // Return through the library only after that sheet has closed.
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        dinnerRoot()
        tap(app.buttons["dinnerPairings"])
        tap(app.buttons["Load chosen dinners and protected serving groups"])
        tap(app.buttons["Find accepted dinners not chosen for this pickup"])
        assertText("No new pairing; these dinners are already selected.")
        capture("P02-accepted-library-current-schedule")
    }

    func testFreePickupRepairKeepsTheNeedOpenWhenAcceptedFallbackToolsAreUnavailable() {
        launch(reset: true)
        shopRoot()
        tap(app.shopToolButton("urgentRepairShortcut"))
        enterNeed(food: "Peppers", meal: "Wednesday rice", required: "4", available: "1")
        enableSwitch("I checked this food’s identity and usable amount", diagnosticName: "free-repair-confirmation")
        tap(app.buttons["Save and review meal options"])
        tap(app.buttons["Recover with an accepted dinner"])
        assertText("This assisted tool requires paid access.")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        assertText("Free manual meal repair")
        // The need sits above the manual-repair section when returning from the paid option.
        reveal(app.staticTexts["Open meal need"], initiallyUpward: false)
        choose("Affected meal need", value: "Wednesday rice")
        fill("Use the remaining peppers in rice.", into: "Exact food, portions, exclusions and instructions")
        let trip = "I agree to an extra top-up trip for this repair"
        let repeated = "I agree to repeat a meal for this repair"
        enableSwitch(trip)
        enableSwitch(repeated)
        fill("20", into: "Remaining elapsed preparation minutes (optional)")
        for label in [trip, repeated] {
            let control = app.switches[label]
            reveal(control)
            XCTAssertEqual(control.value as? String, "0")
        }
        enableSwitch(repeated)
        tap(app.buttons["Save reviewed repair instructions"])
        assertText("Use the remaining peppers in rice.")
        let nextRepeat = app.switches[repeated]
        reveal(nextRepeat, initiallyUpward: false)
        XCTAssertEqual(nextRepeat.value as? String, "0")
    }

    func testFreeCookCorrectionAndExplicitRecipientAcknowledgment() {
        launch(reset: true)
        shopRoot()
        tap(app.shopToolButton("urgentRepairShortcut"))
        enterNeed(food: "Beans", meal: "Soup", required: "4", available: "1")
        enableSwitch("I checked this food’s identity and usable amount")
        tap(app.buttons["Save and review meal options"])
        tap(app.buttons["Preview a dated cook instruction"])
        enableSwitch("Include private budget in this copy")
        tap(app.buttons["Prepare complete dated instruction"])
        tap(app.buttons["Save dated copy"])
        let share = app.buttons["Share saved dated copy"]
        reveal(share)
        XCTAssertFalse(share.isEnabled)
        let printCopy = app.buttons["Print saved cook instruction"]
        tap(printCopy)
        let privatePrint = app.buttons["Print this private copy"]
        XCTAssertTrue(privatePrint.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(privatePrint.waitForNonExistence(timeout: 5))
        tap(printCopy)
        tap(privatePrint)
        dismissSystemPrintSheet()
        tap(printCopy)
        XCTAssertTrue(privatePrint.waitForExistence(timeout: 5))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertFalse(share.isEnabled)
        let confirmCorrection = "Include the saved custom or private wording in this correction"
        enableSwitch(confirmCorrection)
        tap(app.buttons["Review correction"])
        assertText("Complete current instruction")
        tap(app.buttons["Copy reviewed correction"])
        assertText("Copied. Mark the version sent only after sending it.")
        let confirmation = app.switches[confirmCorrection]
        reveal(confirmation, initiallyUpward: false)
        XCTAssertEqual(confirmation.value as? String, "0")
        XCTAssertFalse(app.buttons["Review correction"].isEnabled)
        fill("Ana", into: "handoffRecipient", useVisibleCenter: true)
        tap(app.buttons["I sent this version to this recipient"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Recording a sent copy must finish recipient entry")
        assertText("Acknowledgment unknown")
        tap(app.buttons["The recipient acknowledged this version"])
        assertText("Recipient acknowledgment reported")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Keep the recorded acknowledgment unobscured")
        capture("P06-Free-cook-acknowledged-version")
    }

    func testNextShopCanCancelThenOpenOneFreshShoppingList() {
        launch(reset: true)
        shopRoot()
        tap(app.shopToolButton("urgentRepairShortcut"))
        tap(app.textFields["Ingredient"])
        for (label, value) in [("Ingredient", "Rice"), ("Meal or purpose", "Dinner"),
                               ("Amount the meal needs", "3"), ("Amount you can use now", "1")] {
            let field = app.textFields[label]
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value)
            app.typeText("\n")
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        enableSwitch("I checked this food’s identity and usable amount")
        tap(app.buttons["Save and review meal options"])
        assertText("Open meal need")
        restart()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Start the next shop"])
        let shortfall = app.staticTexts["Dinner: Rice · 2 units"]
        XCTAssertTrue(shortfall.waitForExistence(timeout: 5), "Preview only the two units still needed after using one at home")
        XCTAssertFalse(app.staticTexts["Dinner: Rice · 3 units"].exists)
        XCTAssertFalse(app.staticTexts["Open meal need"].exists)
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Pickup"].exists)
        tap(app.buttons["Start the next shop"])
        tap(app.buttons["Create fresh next-shop draft"])
        tap(element("pickupOpenCreatedNextList"))
        assertText("Store not set")
        capture("Next-shop-reviewed-draft-opened")
        tap(app.tabBars.buttons["History"])
        XCTAssertTrue(app.tabBars.buttons["History"].isSelected)
    }

    private func enterNeed(food: String, meal: String, required: String, available: String) {
        let inputs = [("Ingredient", food), ("Meal or purpose", meal),
                      ("Amount the meal needs", required), ("Amount you can use now", available)]
        tap(app.textFields["Ingredient"])
        for (index, input) in inputs.enumerated() {
            let (label, value) = input
            let field = app.textFields[label]
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, "Review the entered value for \(label)")
            if index < inputs.count - 1 { app.typeText("\n") }
        }
        let done = app.buttons.matching(NSPredicate(format: "identifier == %@", "Done")).firstMatch
        tap(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "End amount entry before confirming the need")
    }

    func testCorrectFreezerBatchAndReadReservationsAfterRestart() {
        launch(reset: true)
        shopRoot()
        tap(app.shopToolButton("urgentRepairShortcut"))
        enterNeed(food: "Wraps", meal: "Dinner", required: "4", available: "0")
        enableSwitch("I checked this food’s identity and usable amount")
        tap(app.buttons["Save and review meal options"])
        choose("Reviewed matching food need", value: "Wraps")
        fill("Opened freezer wraps", into: "Actual food or freezer batch")
        let amount = app.textFields["Confirmed usable amount"]
        tap(amount)
        // Use the visible decimal pad. During synthesized text entry the Done bar
        // moved to the same screen position as the pad's delete key.
        let keyboard = app.keyboards.firstMatch
        let three = keyboard.keys["3"]
        XCTAssertTrue(three.waitForExistence(timeout: 5) && three.isHittable)
        three.tap()
        XCTAssertEqual(amount.value as? String, "3")
        let done = app.buttons["Done"]
        XCTAssertTrue(done.isHittable)
        XCTAssertLessThanOrEqual(done.frame.maxY, keyboard.frame.minY)
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "Done"))
        XCTAssertEqual(amount.value as? String, "3")
        enableSwitch("Use this batch first")
        enableSwitch("I reviewed identity, exclusions and usable quantity")
        tap(app.buttons["Confirm this separate stock lot"])
        let batch = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "stockBatch-")).firstMatch
        tap(batch)
        assertText("Dinner · 3")
        fill("1", into: "Confirmed usable amount")
        enableSwitch("I reviewed identity, exclusions and usable quantity")
        tap(element("stockReview.preview"))
        enableSwitch("stockReview.effectsChecked")
        let batchDetails = app.navigationBars["Batch details"]
        XCTAssertTrue(batchDetails.exists)
        tap(element("stockReview.apply"))
        XCTAssertTrue(batchDetails.waitForNonExistence(timeout: 10), "The reviewed correction must finish saving")
        XCTAssertTrue(app.navigationBars["Repair the meal"].waitForExistence(timeout: 8))
        assertText("Allocated: 1 · Still short: 3")
        restart()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Repair a meal"])
        assertText("Still short: 3")
        tap(batch)
        assertText("Dinner · 1")
        assertText("Unreserved: 0")
        capture("E06-corrected-freezer-reservations-after-restart")
    }

    func testUrgentRepairWithoutAnOrderPersistsAcrossRestart() throws {
        launch(reset: true)
        shopRoot()
        tap(app.shopToolButton("urgentRepairShortcut"))
        enterNeed(food: "Tortillas", meal: "Wednesday supper", required: "6", available: "2")
        enableSwitch("I checked this food’s identity and usable amount")
        let available = app.textFields["Amount you can use now"]
        tap(available)
        XCTAssertEqual(available.value as? String, "2")
        available.typeText(XCUIKeyboardKey.delete.rawValue + "3\n")
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "Done"))
        XCTAssertEqual(available.value as? String, "3")
        XCTAssertFalse(app.buttons["Save and review meal options"].isEnabled)
        enableSwitch("I checked this food’s identity and usable amount")
        tap(app.buttons["Save and review meal options"])
        assertText("Open meal need")
        assertText("Wednesday supper")
        capture("Free-urgent-need-before-shopping")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        enterNeed(food: "Beans", meal: "Thursday lunch", required: "4", available: "1")
        let save = app.buttons["Save and review meal options"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled, "The second need requires its own confirmation")
        enableSwitch("I checked this food’s identity and usable amount")
        tap(save)
        assertText("Thursday lunch")
        restart()
        tap(app.shopToolButton("Pickup, repairs and handoffs"))
        tap(app.buttons["Repair a meal"])
        assertText("Open meal need")
        assertText("Wednesday supper")
        assertText("Tortillas")
        assertText("Required: 6")
        assertText("Initially observed available: 3 units")
        assertText("Allocated: 3 · Still short: 3 units")
        capture("Free-urgent-Wednesday-after-restart")
        assertText("Thursday lunch")
        assertText("Beans")
        assertText("Required: 4")
        assertText("Initially observed available: 1 unit")
        assertText("Allocated: 1 · Still short: 3 units")
        capture("Free-urgent-Thursday-after-restart")
    }

    func testRepairGrocerySentenceInEnglish() {
        reviewRepairedGrocerySentence(spanish: false)
    }

    func testRepairGrocerySentenceInMexicanSpanish() {
        reviewRepairedGrocerySentence(spanish: true)
    }

    private func reviewRepairedGrocerySentence(spanish: Bool) {
        launch(reset: true, spanish: spanish, region: spanish ? "MX" : "US")
        tap(app.tabBars.buttons[spanish ? "Compras" : "Shop"])
        tap(app.buttons["shop.addFirstList"])
        let original = spanish ? "tortillas, 2 leches y frijoles" : "tortillas, 2 milks and beans"
        let corrected = spanish ? "tortillas\n1 leche\nfrijoles" : "tortillas\n1 milk\nbeans"
        fill(original, into: "ledgerImportText")
        tap(app.buttons["ledgerReviewImport"])
        let commit = app.buttons["ledgerCommitImport"]
        XCTAssertTrue(commit.waitForExistence(timeout: 8))
        XCTAssertFalse(commit.isEnabled)
        let repair = app.buttons["ledgerImportRepairSource"]
        let singleRow = app.staticTexts["ledgerImportOriginal-1"]
        reveal(singleRow)
        XCTAssertTrue(singleRow.label.contains(original))
        XCTAssertTrue(repair.isHittable)
        XCTAssertEqual(repair.label, spanish ? "Editar texto original" : "Edit original text")
        capture(spanish ? "Grocery repair - original sentence - es-MX" : "Grocery repair - original sentence - en-US")
        tap(repair)
        let field = app.textViews["ledgerImportText"]
        tap(field)
        XCTAssertEqual(field.value as? String, original)
        // These fixtures are one paragraph. Select it with the native touch
        // gesture so the test works with a software keyboard in either locale.
        guard app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
            return XCTFail("The original list must have keyboard focus.")
        }
        field.tap(withNumberOfTaps: 3, numberOfTouches: 1)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        guard (field.value as? String ?? "").isEmpty else {
            return XCTFail("The original sentence must be cleared before entering its correction.")
        }
        field.typeText(corrected)
        XCTAssertEqual(field.value as? String, corrected)
        tap(app.buttons["ledgerReviewImport"])
        XCTAssertFalse(commit.isEnabled)
        let include = app.buttons["ledgerImportInclude-1"]
        let heading = app.staticTexts["ledgerImportReviewHeading"]
        XCTAssertTrue(heading.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "A rewritten review must start at its heading without scrolling.")
        let navigation = app.navigationBars.firstMatch
        XCTAssertGreaterThanOrEqual(heading.frame.minY, navigation.frame.maxY - 1)
        XCTAssertTrue(include.isHittable && include.frame.midY < commit.frame.minY,
                      "The first corrected grocery must be reachable immediately.")
        XCTAssertFalse(app.buttons["ledgerImportResolution-1"].exists)
        let pending = app.buttons["ledgerImportEdit-1"].value as? String
        XCTAssertTrue(pending?.contains(spanish ? "Aún sin incluir" : "Not yet included") == true)
        capture(spanish ? "Grocery repair - review entry - es-MX" : "Grocery repair - review entry - en-US")
        include.tap()
        XCTAssertFalse(commit.isEnabled)
        let group = app.buttons["ledgerImportIncludeGroup"]
        reveal(group)
        XCTAssertEqual(group.label, spanish ? "Incluir estos 2 productos" : "Include these 2 groceries")
        let groupHeading = app.staticTexts["ledgerImportGroupHeading"]
        XCTAssertTrue(groupHeading.label.localizedCaseInsensitiveContains(spanish ? "Para incluir en" : "Ready to include in"))
        capture(spanish ? "Grocery repair - individual and group inclusion - es-MX" : "Grocery repair - individual and group inclusion - en-US")
        tap(group)
        XCTAssertTrue(commit.isEnabled)
        let disclosure = app.buttons["ledgerOriginalDisclosure"]
        reveal(disclosure)
        XCTAssertEqual(disclosure.label, spanish ? "Ver lista original" : "Show original list")
        XCTAssertEqual(disclosure.value as? String, spanish ? "Contraído" : "Collapsed")
        XCTAssertGreaterThanOrEqual(disclosure.frame.height, 44)
        XCTAssertGreaterThan(disclosure.frame.width, app.frame.width * 0.5)
        disclosure.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertEqual(disclosure.value as? String, spanish ? "Expandido" : "Expanded")
        reveal(app.staticTexts[original])
        let firstSkip = app.buttons["ledgerImportSkip-1"]
        reveal(firstSkip, initiallyUpward: false)
        firstSkip.tap()
        let summary = app.buttons["ledgerImportSummary"]
        XCTAssertTrue((summary.value as? String)?.contains(spanish ? "Incluidos: 2" : "Selected: 2") == true)
        tap(commit)
        XCTAssertTrue(commit.waitForNonExistence(timeout: 8))
    }

    func testStagedListCanReturnToOriginalAndMergeADuplicateAfterRestart() throws {
        launch(reset: true)
        shopRoot()
        let pickup = element("openPickupList")
        XCTAssertTrue(pickup.waitForExistence(timeout: 10))
        XCTAssertTrue(pickup.label.contains("Open shopping list"), pickup.label)
        tap(pickup)
        tap(element("ledgerImport"))
        fill("2 wraps", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        tap(app.buttons["Edit original text"])
        XCTAssertEqual(element("ledgerImportText").value as? String, "2 wraps")
        tap(element("ledgerReviewImport"))
        tap(element("ledgerCommitImport"))
        XCTAssertTrue(app.textFields["ledgerSearch"].waitForExistence(timeout: 10))
        let line = app.fullListGrocery(labeled: "Inspect wraps")
        XCTAssertTrue(line.wait(for: \.isHittable, toEqual: true, timeout: 8), "The first reviewed grocery must be actionable when the import sheet closes.")
        let id = line.identifier
        shopRoot()
        XCTAssertEqual(app.buttons.matching(identifier: "openPickupList").count, 1)
        XCTAssertTrue(pickup.label.contains("Open shopping list"), pickup.label)
        XCTAssertTrue(pickup.label.contains("1 to buy"), pickup.label)
        tap(pickup)
        reveal(element(id))
        restart()
        openShoppingList()
        reveal(element(id))
        XCTAssertEqual(element(id).value as? String, "2 items")
        tap(element("ledgerImport"))
        fill("2 wraps", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        XCTAssertFalse(element("ledgerCommitImport").isEnabled)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "How to add this line")).firstMatch)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Merge same need")).firstMatch)
        tap(element("ledgerCommitImport"))
        XCTAssertTrue(element(id).wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(app.collectionViews.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-")).count, 1)
        tap(element(id.replacingOccurrences(of: "ledgerInspect-", with: "ledgerCheck-")))
        tap(app.buttons["Recently checked, Handled and Trash"])
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reopen ")).firstMatch)
        XCTAssertTrue(app.navigationBars["List history"].exists)
        tap(app.buttons["Done"])
        app.revealRestoredGrocery(element(id))
        tap(element(id))
        tap(app.buttons["Mark handled by someone"])
        fill("Sam", into: "ledgerHandledBy")
        tap(app.buttons["Mark handled"])
        // Saving dismisses the handling sheet asynchronously. Wait for the
        // ingredient detail's own Back control before returning to the list.
        let back = app.navigationBars["Item details"].buttons.firstMatch
        let backReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: back)
        XCTAssertEqual(XCTWaiter.wait(for: [backReady], timeout: 10), .completed)
        back.tap()
        tap(element("ledgerHistory"))
        assertText("Handled by Sam")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Reopen ")).firstMatch)
        tap(app.buttons["Done"])
        app.revealRestoredGrocery(element(id))
        tap(element(id))
        tap(app.buttons["Review removing this item"])
        tap(app.buttons["Move item to Trash"])
        restart()
        openShoppingList()
        XCTAssertFalse(element(id).exists)
        tap(element("ledgerHistory"))
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Restore ")).firstMatch)
        tap(app.buttons["Done"])
        app.revealRestoredGrocery(element(id))
    }

    func testDuplicateImportChoicesFollowReviewedAmountsAndCheckedLines() {
        let commit = element("ledgerCommitImport")
        let separate = app.buttons["Add as a separate line"]
        let mergeSaved = app.buttons["Merge same need: Item 1: wraps"]
        let addSaved = app.buttons["Add amount to: Item 1: wraps"]
        let mergePreview = app.buttons["Merge same need: Preview line 1: wraps"]
        let addPreview = app.buttons["Add amount to: Preview line 1: wraps"]
        func stage(_ text: String) {
            tap(element("ledgerImport"))
            fill(text, into: "ledgerImportText")
            tap(element("ledgerReviewImport"))
            XCTAssertTrue(commit.waitForExistence(timeout: 8))
        }
        func revealPreviewControl(_ control: XCUIElement, upward: Bool) {
            let form = app.collectionViews["ledgerImportForm"]
            let summary = app.buttons["ledgerImportSummary"]
            for _ in 0..<8 {
                let top = app.navigationBars["Add groceries"].frame.maxY + 8
                let commitTop = commit.frame.minY
                let bottom = (summary.exists ? min(commitTop, summary.frame.minY) : commitTop) - 8
                guard bottom > top else { continue }
                let margin = CGRect(x: form.frame.maxX - 24, y: top, width: 24, height: bottom - top)
                var offset = margin.height * (upward ? 0.4 : -0.4)
                if control.exists {
                    let center = control.frame.midY
                    if (top..<bottom).contains(center) && control.isHittable { return }
                    offset = center - margin.midY
                }
                scrollContent(upward: offset > 0, area: margin, positioningDistance: abs(offset))
            }
            XCTFail("Review control did not reach the visible area between the navigation bar and review actions: " + control.debugDescription)
        }
        func openChoices(_ number: Int) {
            let picker = app.buttons["ledgerImportResolution-\(number)"]
            revealPreviewControl(picker, upward: true)
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(separate.waitForExistence(timeout: 5), app.debugDescription)
        }
        launch(reset: true)
        openShoppingList()
        stage("2 wraps")
        tap(commit)
        let first = app.fullListGrocery(labeled: "Inspect wraps")
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8), "The first reviewed grocery must be actionable when the import sheet closes.")
        let checkFirst = first.identifier.replacingOccurrences(of: "ledgerInspect-", with: "ledgerCheck-")

        stage("3 wraps\n3 wraps")
        openChoices(1)
        XCTAssertTrue(addSaved.exists)
        XCTAssertFalse(mergeSaved.exists)
        separate.tap()
        openChoices(2)
        XCTAssertTrue(addSaved.exists && addPreview.exists)
        XCTAssertFalse(mergeSaved.exists)
        tap(mergePreview)
        XCTAssertTrue(commit.isEnabled)
        let editEarlier = element("ledgerImportEdit-1")
        revealPreviewControl(editEarlier, upward: false)
        tap(editEarlier)
        fill("4 1/2", into: "ledgerImportAmount-1", replacing: true)
        tap(app.buttons["ledgerImportApplyLine"])
        XCTAssertFalse(commit.isEnabled, "Changing the earlier supply must invalidate the later same-need choice")
        openChoices(2)
        XCTAssertFalse(mergePreview.exists || mergeSaved.exists)
        tap(addPreview)
        XCTAssertTrue(commit.isEnabled, "The earlier explicit separate choice must survive its amount edit")
        tap(commit)
        let count = app.staticTexts["ledger.outstandingCount"]
        XCTAssertTrue(count.wait(for: \.label, toEqual: "2 to buy", timeout: 8))
        let list = app.collectionViews.firstMatch
        let originalCheck = list.buttons[checkFirst]
        XCTAssertTrue(originalCheck.waitForExistence(timeout: 8))

        // The import returns to the second wraps line. The pinned section heading can
        // cover the first checkbox even while XCTest reports it as hittable.
        let viewport = list.frame.intersection(app.frame)
        let middle = viewport.insetBy(dx: 0, dy: viewport.height / 5)
        for _ in 0..<8 {
            if originalCheck.isHittable && middle.contains(originalCheck.frame) { break }
            let offset = originalCheck.frame.midY - middle.midY
            scrollContent(upward: offset > 0, area: viewport, positioningDistance: abs(offset))
        }
        XCTAssertTrue(originalCheck.isHittable && middle.contains(originalCheck.frame),
                      "The original wraps checkbox must be fully visible below the pinned heading.")
        originalCheck.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(count.wait(for: \.label, toEqual: "1 to buy", timeout: 8),
                      "Checking the original 2 wraps must leave the separate 15/2 wraps to buy.")

        stage("2 wraps")
        openChoices(1)
        XCTAssertTrue(mergeSaved.exists, "An exact original need can be identified after check-off")
        XCTAssertFalse(addSaved.exists, "A checked line cannot receive a new purchase need")
        XCTAssertTrue(app.buttons["Add amount to: Item 2: wraps"].exists)
        XCTAssertFalse(app.buttons["Merge same need: Item 2: wraps"].exists)
        tap(mergeSaved)
        tap(commit)
        restart()
        openShoppingList()
        let active = app.collectionViews.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-"))
        XCTAssertEqual(active.count, 1, "Reviewing the duplicate must leave the original purchase checked")
        tap(app.fullListGrocery(labeled: "Inspect wraps"))
        let total = element("ledgerIngredientTotal")
        XCTAssertTrue(total.waitForExistence(timeout: 8))
        XCTAssertEqual(total.label, "15/2 items")
    }

    func testCancelledImportAndIngredientReturnPreserveLongFilteredListContext() {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        let lines = Array("abcdefghijklmnopqrstuvwx").enumerated().flatMap { index, letter in
            var rows = ["2 Wrap \(letter)"]
            if index.isMultiple(of: 4) { rows.append("1 Soap \(letter)") }
            return rows
        }.joined(separator: "\n")
        fill(lines, into: "ledgerImportText", requireDone: true)
        tap(element("ledgerReviewImport"))
        let commit = element("ledgerCommitImport")
        for _ in 0..<40 {
            if commit.exists && commit.isHittable { break }
            app.collectionViews.firstMatch.swipeUp(velocity: 6_000)
        }
        tap(commit)
        XCTAssertTrue(commit.waitForNonExistence(timeout: 10))

        let search = app.textFields["ledgerSearch"]
        let clearSearch = app.buttons["ledgerClearSearch"]
        func submitSearch(_ text: String, replacing: Bool = false) {
            if replacing {
                // Clear already returns focus to search. Tapping it again can race the keyboard.
                tap(clearSearch)
                XCTAssertTrue(clearSearch.waitForNonExistence(timeout: 5))
            } else {
                tap(search)
            }
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            // Each key changes the visible results. Let the live filter render the
            // final prefix before Return dismisses the keyboard and scrolls the list.
            var query = ""
            for character in text {
                query.append(character)
                search.typeText(String(character))
                XCTAssertEqual(search.value as? String, query)
            }
            search.typeText("\n")
            XCTAssertEqual(search.value as? String, text)
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        reveal(app.buttons["ledgerHistory"])
        let first = app.fullListGrocery(labeled: "Inspect Wrap a")
        XCTAssertFalse(first.exists && first.isHittable)
        submitSearch("Wrap a")
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.collectionViews.firstMatch.frame.contains(first.frame),
                      "Submitting from Pickup details must put the matching grocery inside the list viewport.")
        submitSearch("Wrap", replacing: true)
        let row = app.fullListGrocery(labeled: "Inspect Wrap n")
        XCTAssertFalse(row.exists && row.isHittable, "The anchor must start beyond the filtered viewport")
        reveal(row)
        let rowID = row.identifier
        let retainedRow = app.buttons[rowID]
        let originalY = row.frame.minY
        XCTAssertTrue(rowID.hasPrefix("ledgerInspect-"))
        capture("long-filtered-list-before-leaving")

        // Cancelling an ordinary import preview must not insert its new line
        // or reset the list behind the sheet. System share has separate proof.
        tap(element("ledgerImport"))
        fill("1 Wrap cancelled", into: "ledgerImportText", requireDone: true)
        tap(element("ledgerReviewImport"))
        tap(app.navigationBars["Add groceries"].buttons["Cancel"])
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "Wrap")
        XCTAssertTrue(retainedRow.isHittable)
        XCTAssertEqual(retainedRow.frame.minY, originalY, accuracy: 4)
        XCTAssertFalse(app.fullListGrocery(labeled: "Inspect Wrap cancelled").exists)

        tap(retainedRow)
        XCTAssertTrue(app.navigationBars["Item details"].waitForExistence(timeout: 8))
        XCTAssertEqual(element("ledgerIngredientTotal").label, "2 items")
        tap(app.navigationBars["Item details"].buttons.element(boundBy: 0))
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertEqual(search.value as? String, "Wrap")
        XCTAssertTrue(retainedRow.isHittable)
        XCTAssertEqual(retainedRow.frame.minY, originalY, accuracy: 4)
        capture("long-filtered-list-after-import-cancel-and-detail-return")

        // Search the complete list for the cancelled row; absence from a lazy
        // offscreen accessibility tree alone would not prove cancellation.
        submitSearch("cancelled", replacing: true)
        let empty = app.staticTexts["No active items match your search."]
        XCTAssertTrue(empty.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(app.collectionViews.firstMatch.frame.contains(empty.frame))
    }

    func testCheckingAcrossAislesKeepsNextCheckboxUnderThumb() {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        fill("Apples\nMilk\nBread", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        tap(element("ledgerCommitImport"))

        chooseListOption("List order and aisles")
        choose("List order", value: "Group by aisle")
        tap(element("saveListOrder"))
        // Saving dismisses the order editor asynchronously. A drag while the
        // sheet is leaving scrolls past the already-visible in-store button.
        XCTAssertTrue(app.navigationBars["List order and aisles"].waitForNonExistence(timeout: 8))
        let inStore = app.buttons["ledgerInStore"]
        XCTAssertTrue(inStore.wait(for: \.isHittable, toEqual: true, timeout: 8))
        inStore.tap()

        let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "inStoreCheck-"))
        let apples = check.matching(NSPredicate(format: "label == %@", "Check Apples")).firstMatch
        let milk = check.matching(NSPredicate(format: "label == %@", "Check Milk")).firstMatch
        XCTAssertTrue(apples.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let thumb = CGPoint(x: apples.frame.midX, y: apples.frame.midY)
        XCTAssertFalse(milk.exists && milk.frame.contains(thumb))
        apples.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(apples.waitForNonExistence(timeout: 8))
        let underThumb = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            milk.exists && milk.isHittable && milk.frame.width >= 44 && milk.frame.height >= 44 && milk.frame.contains(thumb)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [underThumb], timeout: 8), .completed)
    }

    private func chooseListOption(_ label: String) {
        // The menu can exist underneath the saving sheet. Wait for a saved
        // grocery to be actionable before sending the single menu tap.
        XCTAssertTrue(element("ledgerCommitImport").waitForNonExistence(timeout: 8))
        let firstGrocery = app.collectionViews.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-")
        ).firstMatch
        XCTAssertTrue(firstGrocery.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let menu = app.buttons.matching(identifier: "ledgerListOptions").firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        // iOS 17 can expose a nested Menu button with no computed XCTest hit point.
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let option = app.buttons[label]
        XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 8))
        option.tap()
    }

    func testManualListOrderSurvivesRestartAndOpensLargePrint() throws {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport")); fill("Apples\nMilk", into: "ledgerImportText")
        tap(element("ledgerReviewImport")); tap(element("ledgerCommitImport"))
        chooseListOption("List order and aisles")
        choose("List order", value: "Manual item order")
        tap(app.buttons["Move Milk up"]); tap(element("saveListOrder"))
        // The editor dismisses only after the asynchronous write succeeds.
        // Terminating it on tap can interrupt the save this test is verifying.
        XCTAssertTrue(app.navigationBars["List order and aisles"].waitForNonExistence(timeout: 10))
        func assertMilkFirst(file: StaticString = #filePath, line: UInt = #line) {
            let items = app.collectionViews.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerInspect-"))
            XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 10), file: file, line: line)
            XCTAssertTrue(items.firstMatch.label.contains("Milk"), file: file, line: line)
        }
        assertMilkFirst()
        restart(); openShoppingList()
        assertMilkFirst()
        chooseListOption("Large-print list")
        XCTAssertTrue(element("printShoppingList").waitForExistence(timeout: 8))
        XCTAssertTrue(element("printShoppingList").isEnabled)
        assertText("Milk"); assertText("Apples")
        capture("Large-print-shopping-list")
        tap(element("printShoppingList"))
        dismissSystemPrintSheet()
        let largePrint = app.navigationBars["Large-print list"]
        tap(largePrint.buttons["Done"])
        XCTAssertTrue(largePrint.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(element("ledgerListOptions").exists)
    }

    func testFirstPickupCanStartFromDinnersAndReviewAnEditablePattern() throws {
        try reviewAndApprovePattern(spanish: false)
    }

    func testMealWeekReservationDraftCannotFollowAnotherPickup() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@", "dinnerStartPickup")).firstMatch)
        fill("Original reservation pickup", into: "ledgerShopName"); tap(element("ledgerCreateShop"))
        openMealWeek(); tapVisibleFormRow(app.buttons["Protect a lunch or side"])
        for (label, value) in [("Food name", "Fictional original lunch"), ("Protected amount", "2"),
                               ("Purpose, such as lunch", "Original pickup only")] {
            let field = app.textFields[label]
            if label == "Food name" {
                tap(field)
            } else {
                let next = app.buttons["dinnerReservationKeyboardNext"]
                XCTAssertTrue(next.wait(for: \.isHittable, toEqual: true, timeout: 5))
                next.tap()
                XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 5))
            }
            field.typeText(value)
            XCTAssertEqual(field.value as? String, value, label)
        }
        let done = app.buttons["dinnerReservationKeyboardDone"]
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "dinnerReservationKeyboardDone"))
        openShoppingList(); startAnotherPickupFromList()
        fill("Different reservation pickup", into: "ledgerShopName"); tap(element("ledgerCreateShop"))
        tap(app.tabBars.buttons["Dinners"])
        capture("S25-open-reservation-after-pickup-switch")
        XCTAssertTrue(app.staticTexts["Pickup selection changed"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Review protected need"].exists)
        XCTAssertFalse(app.textFields["Food name"].exists)
        dinnerRoot(); openMealWeek(); tapVisibleFormRow(app.buttons["Protect a lunch or side"])
        let name = app.textFields["Food name"]
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertNotEqual(name.value as? String, "Fictional original lunch")
        capture("S25-fresh-reservation-for-new-pickup")
    }

    func testMealWeekKeepsOriginalPickupWhenShopSelectionChanges() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"]); tap(element("dinnerStartPickup"))
        fill("First fictional pickup", into: "ledgerShopName"); tap(element("ledgerCreateShop"))
        openMealWeek()
        tap(element("dinnerWeekDisplay").buttons["Grid"])
        openShoppingList()
        startAnotherPickupFromList()
        fill("Second fictional pickup", into: "ledgerShopName"); tap(element("ledgerCreateShop"))
        tap(app.tabBars.buttons["Dinners"])
        XCTAssertTrue(app.navigationBars["This week"].waitForExistence(timeout: 8))
        assertText("Pickup selection changed")
        XCTAssertFalse(element("dinnerWeekDisplay").exists)
        capture("S25-pickup-selection-change-keeps-original-week-scope")
        app.navigationBars["This week"].buttons.firstMatch.tap()
        openMealWeek()
        assertText("Second fictional pickup")
        XCTAssertTrue(element("dinnerWeekDisplay").exists)
    }

    func testMealWeekGridAtLargestTextKeepsSeparateDatedActions() throws {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(element("dinnerStartPickup"))
        let title = "Compras de la semana para la familia y los invitados"
        fill(title, into: "ledgerShopName")
        let create = element("ledgerCreateShop")
        tap(create)
        XCTAssertTrue(create.waitForNonExistence(timeout: 10))
        app.terminate()
        launch(reset: false, spanish: true, region: "MX", contentSize: .accessibilityExtraExtraExtraLarge)
        tap(app.tabBars.buttons["Cenas"])
        let source = element("dinner.tonight.list")
        XCTAssertTrue(source.waitForExistence(timeout: 8))
        XCTAssertTrue(source.label.contains(title), source.label)
        XCTAssertGreaterThan(source.frame.width, app.frame.width * 0.5, "The list name must render beside or below the date, even at AX5.")
        openMealWeek(title: "Esta semana")
        assertText(title)
        for id in ["dinner.weekPrevious", "dinner.weekNext"] {
            let arrow = app.buttons[id]
            XCTAssertGreaterThanOrEqual(arrow.frame.width, 44)
            XCTAssertGreaterThanOrEqual(arrow.frame.minX, app.frame.minX + 16)
            XCTAssertLessThanOrEqual(arrow.frame.maxX, app.frame.maxX - 16)
        }
        let grid = element("dinnerWeekDisplay").buttons["Cuadrícula"]
        tap(grid)
        XCTAssertTrue(grid.isSelected)
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerDayAdd-")).firstMatch
        reveal(first)
        let dayID = first.identifier
        let parts = dayID.dropFirst("dinnerDayAdd-".count).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return XCTFail("Expected a dated action, found " + dayID) }
        let note = app.buttons["dinnerDayNote-\(parts[0])-\(parts[1])-\(parts[2])"]
        let add = app.buttons[dayID]
        reveal(note)
        XCTAssertTrue(add.isHittable && note.isHittable)
        for action in [add, note] {
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertGreaterThan(action.frame.width, app.frame.width * 0.65)
            XCTAssertTrue(action.label.contains(String(parts[0])), action.label)
        }
        XCTAssertLessThanOrEqual(add.frame.maxY, note.frame.minY)
        XCTAssertTrue(add.label.contains("Planear una cena"), add.label)
        XCTAssertTrue(note.label.contains("Agregar una nota"), note.label)
        capture("es-MX-AX5-grid-first-day")
        tapVisibleFormRow(note)
        let noteBar = app.navigationBars["Nota del día"]
        XCTAssertTrue(noteBar.waitForExistence(timeout: 8))
        tap(noteBar.buttons.firstMatch)
        XCTAssertTrue(noteBar.waitForNonExistence(timeout: 8))
        // At AX5, dragging down the middle can start on the date picker or
        // grid selector. Stay beside the controls on the way back to the header.
        let nextWeek = app.buttons["dinner.weekNext"]
        for _ in 0..<8 {
            let area = scrollableArea(usingTabBarFrame: true)
            if nextWeek.exists && nextWeek.isHittable {
                let frame = nextWeek.frame
                if area.contains(CGPoint(x: frame.midX, y: frame.midY)) { break }
            }
            app.scrollForm(in: area, upward: false, besideFields: true)
        }
        // Scrolling can unmount the day row even if the week never changed.
        // Verify the range in both directions.
        let range = element("dinner.weekRange")
        let originalRange = range.label
        XCTAssertFalse(originalRange.isEmpty)
        tapVisibleFormRow(nextWeek)
        XCTAssertTrue(app.buttons["dinner.weekToday"].waitForExistence(timeout: 5))
        XCTAssertNotEqual(range.label, originalRange)
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
        tapVisibleFormRow(app.buttons["dinner.weekPrevious"])
        XCTAssertTrue(range.wait(for: \.label, toEqual: originalRange, timeout: 5))
        XCTAssertTrue(grid.isSelected)
        let shortcut = app.buttons["dinner.jumpDay." + dayID.dropFirst("dinnerDayAdd-".count)]
        reveal(shortcut)
        shortcut.tap()
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 5))
        tapVisibleFormRow(add)
        XCTAssertTrue(element("ledgerDinnerTitle").waitForExistence(timeout: 8))
        XCTAssertTrue(element("ledgerDinnerServings").exists)
    }

    func testEnglishMealWeekListAndGridShowDatedProtectedLunch() { verifyDatedMealWeek(spanish: false) }
    func testSpanishMealWeekListAndGridShowDatedProtectedLunch() { verifyDatedMealWeek(spanish: true) }
    func testFreeSingleDinnerSwapReopensItsReplacementAndRestoresTheOriginalOnUndo() {
        avoidIOS17SnapshotLoggingCrash()
        func reopenDinners() {
            app.terminate()
            launch(reset: false)
            let tab = app.tabBars.buttons["Dinners"]
            XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
            tab.tap()
        }
        func fillDinner(_ title: String, ingredient: String) {
            fill(title, into: "ledgerDinnerTitle")
            fill("2", into: "ledgerDinnerServings", replacing: true)
            fill(ingredient, into: "Ingredient name")
            fill("2", into: "Amount, optional")
        }
        func occurrence(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "dinnerOccurrence-", title)).firstMatch
        }
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinnerStartPickup"])
        fill("Midweek pickup", into: "ledgerShopName")
        createShopAndOpenDinnerLibrary()
        tap(app.buttons["ledgerNewTemplate"])
        fillDinner("Rice bowls", ingredient: "Rice")
        tapVisibleFormRow(app.buttons["ledgerReviewDinner"], marker: "SWAP_LIBRARY_REVIEW")
        tap(app.buttons["ledgerSaveDinner"])
        XCTAssertTrue(app.staticTexts["dinner.firstSaveConfirmation"].waitForExistence(timeout: 8),
                      "The private Dinners library must carry first-save access through both navigation links.")
        tap(app.buttons["Done"])
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.favorite.shop.")).firstMatch.waitForExistence(timeout: 8))
        reopenDinners()
        tap(app.buttons["dinner.threeNightBasket"])
        tap(app.buttons["dinner.basket.manual"])
        fillDinner("Tuesday tacos", ingredient: "Tortillas")
        enableSwitch("Assign a date")
        openManualDinnerPreview()
        tap(app.buttons["dinnerCancelPreview"])
        let name = app.textFields["ledgerDinnerTitle"]
        XCTAssertTrue(name.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(name.value as? String, "Tuesday tacos")
        XCTAssertEqual(app.textFields["ledgerDinnerServings"].value as? String, "2")
        openManualDinnerPreview()
        tapVisibleFormRow(app.buttons["dinnerApply"], marker: "SINGLE_SWAP_CREATE_APPLY")
        XCTAssertTrue(app.buttons["dinnerApply"].waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Dinners"].waitForExistence(timeout: 8), app.debugDescription)
        reopenDinners()
        let allDinners = app.buttons["All chosen dinners, including earlier dates"]
        tap(allDinners)
        let original = occurrence("Tuesday tacos")
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        let originalID = original.identifier
        tap(original)
        tap(app.buttons["dinner.swap"])
        let option = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "swap.option.", "Rice bowls")).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(option.isEnabled, app.debugDescription)
        tap(option)
        tap(app.buttons["swap.preview"])
        let apply = app.buttons["dinnerApply"]
        XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 12), app.debugDescription)
        reveal(apply)
        XCTAssertTrue(apply.isEnabled, app.debugDescription)
        tapVisibleFormRow(apply, marker: "SINGLE_SWAP_APPLY")
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10), app.debugDescription)
        reopenDinners()
        tap(allDinners)
        let replacement = occurrence("Rice bowls")
        XCTAssertTrue(replacement.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertNotEqual(replacement.identifier, originalID)
        XCTAssertFalse(original.exists, app.debugDescription)
        tap(replacement)
        tap(app.buttons["swap.undo.review"])
        let undo = app.buttons["swap.undo.confirm"]
        tap(undo)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10), app.debugDescription)
        reopenDinners()
        tap(allDinners)
        XCTAssertTrue(original.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(original.identifier, originalID)
        XCTAssertFalse(replacement.exists, app.debugDescription)
    }

    func testFreeRepeatLastWeekPreviewsAndAddsOneNewDatedDinner() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(element("dinnerStartPickup"))
        fill("Weekly groceries", into: "ledgerShopName")
        let createPickup = app.buttons["ledgerCreateShop"]
        tap(createPickup)
        XCTAssertTrue(createPickup.waitForNonExistence(timeout: 10), "Saving the pickup must dismiss its sheet.")
        tap(app.buttons["dinner.rotations"])
        tap(app.buttons["dinner.rotation.manual"])
        fill("Rice supper", into: "ledgerDinnerTitle")
        fill("2", into: "ledgerDinnerServings", replacing: true)
        fill("Rice", into: "Ingredient name")
        fill("1", into: "Amount, optional")
        enableSwitch("Assign a date")
        openManualDinnerPreview()
        tap(app.buttons["dinnerCancelPreview"])
        let title = app.textFields["ledgerDinnerTitle"]
        reveal(title, initiallyUpward: false)
        XCTAssertEqual(title.value as? String, "Rice supper")
        let saved = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "dinner.manual.saved", "Dinner changes saved.")).firstMatch
        XCTAssertFalse(saved.exists)
        openManualDinnerPreview()
        let reviewedMeal = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerPreviewMeal-")).firstMatch
        reveal(reviewedMeal)
        let reviewedFacts = reviewedMeal.label
        let applyDinner = app.buttons["dinnerApply"]
        tapVisibleFormRow(applyDinner, marker: "REPEAT_WEEK_CREATE_APPLY")
        XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)
        let receiptHeader = saved.frame
        XCTAssertFalse(receiptHeader.isEmpty)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(receiptHeader))
        XCTAssertTrue(app.staticTexts["Rice supper"].exists)
        XCTAssertTrue(app.staticTexts["Servings: 2"].exists)
        let savedDay = app.staticTexts["dinner.manual.savedDate"].label
        XCTAssertFalse(savedDay.isEmpty)
        XCTAssertNotEqual(savedDay, "Unscheduled")
        XCTAssertTrue(reviewedFacts.contains(savedDay), reviewedFacts)
        XCTAssertFalse(app.buttons["ledgerReviewDinner"].exists)
        XCTAssertFalse(title.exists)
        tap(app.buttons["dinner.manual.done"])
        let rotations = app.navigationBars["Rotations"]
        XCTAssertTrue(rotations.waitForExistence(timeout: 8))
        tap(rotations.buttons.firstMatch)
        let dinnersHome = app.navigationBars["Dinners"]
        XCTAssertTrue(dinnersHome.waitForExistence(timeout: 8))
        let tonight = app.buttons["Rice supper, Servings: 2"]
        revealScrollableContent(tonight, initiallyUpward: false, entireRow: true)
        // The Tonight card can pass under the navigation bar as the list settles.
        var previousFrame = CGRect.null
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard tonight.exists, tonight.isHittable else { return false }
            let frame = tonight.frame
            defer { previousFrame = frame }
            return frame == previousFrame && frame.minY >= dinnersHome.frame.maxY
                && frame.maxY <= self.app.tabBars.firstMatch.frame.minY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed)
        tonight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.navigationBars["Chosen dinner"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Rice supper"].exists)
        XCTAssertFalse(title.exists)
        app.terminate()
        launch(reset: false)
        let dinners = app.tabBars.buttons["Dinners"]
        XCTAssertTrue(dinners.waitForExistence(timeout: 12), app.debugDescription)
        dinners.tap()
        tap(app.buttons["dinner.repeatWeek"])
        let nextWeek = app.buttons["repeatWeek.next"]
        XCTAssertTrue(nextWeek.waitForExistence(timeout: 10), app.debugDescription)
        tap(nextWeek)
        let included = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "repeatWeek.meal.")).firstMatch
        XCTAssertTrue(included.waitForExistence(timeout: 10), app.debugDescription)
        reveal(included)
        XCTAssertTrue(included.label.contains("Rice supper"), included.debugDescription)
        XCTAssertEqual(included.value as? String, "1")
        let togglePoint = CGVector(dx: 0.92, dy: 0.5)
        reveal(included, requiredHit: togglePoint)
        included.coordinate(withNormalizedOffset: togglePoint).tap()
        XCTAssertEqual(included.value as? String, "0")
        let repeatBar = app.navigationBars.containing(.button, identifier: "dinnerDecisionCancel").firstMatch
        let cancelRepeat = repeatBar.buttons["dinnerDecisionCancel"]
        let drag = repeatBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        drag.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(cancelRepeat.isHittable, "The swipe must preserve the edited week.")
        tap(cancelRepeat)
        let keepEditing = app.alerts["Discard changes to this week?"].buttons["Keep editing"]
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        keepEditing.tap()
        XCTAssertTrue(keepEditing.waitForNonExistence(timeout: 5))
        reveal(included, requiredHit: togglePoint)
        XCTAssertEqual(included.value as? String, "0")
        included.coordinate(withNormalizedOffset: togglePoint).tap()
        XCTAssertEqual(included.value as? String, "1")
        tap(cancelRepeat)
        XCTAssertTrue(repeatBar.waitForNonExistence(timeout: 5), "Restoring the original selection should allow immediate dismissal.")
        tap(app.buttons["dinner.repeatWeek"])
        tap(nextWeek)
        XCTAssertTrue(included.waitForExistence(timeout: 10))
        XCTAssertEqual(included.value as? String, "1")
        tap(element("repeatWeek.preview"))
        let apply = app.buttons["dinnerApply"]
        XCTAssertTrue(app.navigationBars["Dinner preview"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(apply.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(apply.isEnabled, app.debugDescription)
        tapVisibleFormRow(apply, marker: "REPEAT_WEEK_APPLY")
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10), app.debugDescription)
        app.terminate()
        launch(reset: false)
        XCTAssertTrue(dinners.waitForExistence(timeout: 12), app.debugDescription)
        dinners.tap()
        let allDinners = app.buttons["All chosen dinners, including earlier dates"]
        reveal(allDinners)
        XCTAssertTrue(allDinners.isHittable, app.debugDescription)
        allDinners.tap()
        let meals = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "dinnerOccurrence-", "Rice supper"))
        XCTAssertEqual(meals.count, 2, app.debugDescription)
        XCTAssertNotEqual(meals.element(boundBy: 0).identifier, meals.element(boundBy: 1).identifier, app.debugDescription)
        XCTAssertNotEqual(meals.element(boundBy: 0).label, meals.element(boundBy: 1).label, app.debugDescription)
    }

    func testDinnerMoveAcrossDisplayedWeeksKeepsLunchAndOccurrence() { verifyDatedMealWeek(spanish: false, moveAcrossWeek: true) }

    private func verifyDatedMealWeek(spanish: Bool, moveAcrossWeek: Bool = false) {
        func copy(_ english: String, _ translation: String) -> String { spanish ? translation : english }
        avoidIOS17SnapshotLoggingCrash()
        let dinner = copy("Roasted veggie tacos", "Tacos de verduras asadas")
        let food = copy("Flour tortillas", "Tortillas de harina")
        let purpose = copy("School lunch", "Almuerzo escolar")
        let tab = copy("Dinners", "Cenas")
        let assignDate = copy("Assign a date", "Asignar fecha")
        let weekTitle = copy("This week", "Esta semana")
        let locale = Locale(identifier: spanish ? "es_US" : "en_US")
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let originalDay = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))!
        let dateFormatter = DateFormatter()
        dateFormatter.locale = locale
        dateFormatter.calendar = calendar
        dateFormatter.timeZone = calendar.timeZone
        dateFormatter.dateStyle = .full
        let dayParts = calendar.dateComponents([.year, .month, .day], from: originalDay)
        let dayNoteID = "dinnerDayNote-\(dayParts.year!)-\(dayParts.month!)-\(dayParts.day!)"
        let weekPicker = element("dinnerWeekStart")
        func returnFrom(_ screen: String, to destination: String) {
            let bar = app.navigationBars[screen]
            let back = bar.buttons.firstMatch
            let backReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: back)
            XCTAssertEqual(XCTWaiter.wait(for: [backReady], timeout: 10), .completed, app.debugDescription)
            back.tap()
            XCTAssertTrue(bar.waitForNonExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.navigationBars[destination].waitForExistence(timeout: 10), app.debugDescription)
        }
        func applyFrom(_ editor: String, returningTo destination: String) {
            let apply = app.buttons["dinnerApply"]
            tapVisibleFormRow(apply)
            XCTAssertTrue(apply.waitForNonExistence(timeout: 10), app.debugDescription)
            returnFrom(editor, to: destination)
        }
        launch(reset: true, spanish: spanish)
        tap(app.tabBars.buttons[tab]); tap(element("dinnerStartPickup"))
        fill(copy("Family grocery pickup", "Compra familiar"), into: "ledgerShopName")
        let create = element("ledgerCreateShop")
        tap(create)
        XCTAssertTrue(create.waitForNonExistence(timeout: 10), "Finish creating the shopping list before planning.")
        // The setup action lives near the footer. The new list preserves that
        // scroll position, while Plan a dinner lives above it in the agenda.
        let manual = element("dinnerManual")
        let center = CGVector(dx: 0.5, dy: 0.5)
        reveal(manual, initiallyUpward: false, requiredHit: center)
        tapVisibleFormRow(manual, marker: "WEEK_MANUAL_DINNER")
        XCTAssertTrue(element("ledgerDinnerTitle").waitForExistence(timeout: 10), "Open the dinner editor before entering the title.")
        let ingredient = copy("Corn tortillas", "Tortillas")
        let ingredientField = copy("Ingredient name", "Nombre del ingrediente")
        let amountField = copy("Amount, optional", "Cantidad, opcional")
        if moveAcrossWeek {
            // Finish each field before scrolling the lazy form to the next one;
            // a prior field's keyboard can otherwise intercept its entry tap.
            let fields = [("ledgerDinnerTitle", dinner), ("ledgerDinnerServings", "4"),
                          (ingredientField, ingredient), (amountField, "8")]
            for (identifier, value) in fields {
                // A vertically expanding ingredient name is a TextView on iOS 17.
                let original = editableElement(identifier)
                reveal(original)
                let stableID = original.identifier
                let field = stableID.isEmpty ? original : editableElement(stableID)
                fill(value, into: identifier, requireDone: true, useVisibleCenter: true, control: field)
                XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: copy("Done", "Listo")),
                              "Finish manual dinner entry before moving to the next field")
                XCTAssertEqual(field.value as? String, value, "Manual dinner field: \(identifier)")
            }
        } else {
            fill(dinner, into: "ledgerDinnerTitle")
            fill("4", into: "ledgerDinnerServings", replacing: true)
            fill(ingredient, into: ingredientField)
            fill("8", into: amountField)
            enableSwitch(assignDate)
            app.chooseCalendarDay(originalDay, from: Date(), in: app.datePickers.firstMatch, formatter: dateFormatter, tap: tap)
        }
        openManualDinnerPreview(spanish: spanish)
        let applyManual = app.buttons["dinnerApply"]
        tapVisibleFormRow(applyManual)
        XCTAssertTrue(applyManual.waitForNonExistence(timeout: 10), app.debugDescription)
        if #available(iOS 18, *) {
            let saved = element("dinner.manual.saved")
            XCTAssertTrue(saved.waitForExistence(timeout: 10) && saved.isHittable, app.debugDescription)
            XCTAssertTrue(app.staticTexts[dinner].exists)
            XCTAssertFalse(app.buttons["ledgerReviewDinner"].exists)
            tap(app.buttons["dinner.manual.done"])
            XCTAssertTrue(saved.waitForNonExistence(timeout: 8), app.debugDescription)
        }
        XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 10), app.debugDescription)
        openMealWeek(title: weekTitle)
        app.chooseCalendarDay(originalDay, from: Date(), in: weekPicker, formatter: dateFormatter, tap: tap)
        if moveAcrossWeek {
            assertText("Unscheduled")
            let meal = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerOccurrence-")).firstMatch
            tapVisibleFormRow(meal)
            enableSwitch(assignDate)
            app.chooseCalendarDay(originalDay, from: Date(), in: element("dinnerMoveDate"), formatter: dateFormatter, tap: tap)
            tap(element("dinnerMoveReview"))
            assertText("Before: Unscheduled")
            assertText("After: " + dateFormatter.string(from: originalDay))
            applyFrom("Chosen dinner", returningTo: weekTitle)
        }

        if spanish {
            tapVisibleFormRow(element(dayNoteID))
            tapVisibleFormRow(app.buttons["dinner.day.protectLunch"])
        } else {
            tapVisibleFormRow(app.buttons["Protect a lunch or side"])
        }
        XCTAssertTrue(app.navigationBars[copy("Protect food", "Proteger alimentos")].waitForExistence(timeout: 8))
        fill(food, into: copy("Food name", "Nombre del alimento"), requireDone: true)
        fill("2", into: copy("Protected amount", "Cantidad protegida"), requireDone: true)
        fill(purpose, into: copy("Purpose, such as lunch", "Finalidad, por ejemplo almuerzo"), requireDone: true)
        if !spanish {
            enableSwitch(assignDate)
            app.chooseCalendarDay(originalDay, from: Date(), in: app.datePickers.firstMatch, formatter: dateFormatter, tap: tap)
        }
        tap(app.buttons[copy("Review protected need", "Revisar necesidad protegida")])
        let reviewed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerPreviewNeed-")).firstMatch
        reveal(reviewed)
        XCTAssertTrue(reviewed.label.contains(copy("Purpose: ", "Finalidad: ") + purpose), reviewed.label)
        XCTAssertTrue(reviewed.label.contains(dateFormatter.string(from: originalDay)), reviewed.label)
        let lunchParent = spanish ? copy("Day note", "Nota del día") : weekTitle
        applyFrom(copy("Protect food", "Proteger alimentos"), returningTo: lunchParent)
        if spanish { returnFrom(lunchParent, to: weekTitle) }

        let chosen = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerOccurrence-")).firstMatch
        let protected = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerProtected-")).firstMatch
        let display = element("dinnerWeekDisplay")
        // The reservation tool follows the agenda. Revisit the dated dinner above it.
        reveal(protected, initiallyUpward: false)
        let dinnerID = chosen.identifier, lunchID = protected.identifier
        XCTAssertTrue(dinnerID.hasPrefix("dinnerOccurrence-") && lunchID.hasPrefix("dinnerProtected-"))
        for mode in [copy("List", "Lista"), copy("Grid", "Cuadrícula")] {
            let control = display.buttons[mode]
            tap(control)
            XCTAssertTrue(control.isSelected)
            reveal(protected)
            if !chosen.isHittable { reveal(chosen) }
            XCTAssertTrue(chosen.isHittable && protected.isHittable, "Meal and lunch should both be visible")
            XCTAssertEqual(chosen.identifier, dinnerID)
            XCTAssertEqual(protected.identifier, lunchID)
            XCTAssertTrue(chosen.label.contains(dinner), chosen.label)
            let occupiedDay = String(format: "dinnerDayAdd-%04d-%02d-%02d", dayParts.year!, dayParts.month!, dayParts.day!)
            let addAnother = app.buttons[occupiedDay]
            XCTAssertTrue(addAnother.label.contains(copy("Add another dinner", "Agregar otra cena")), addAnother.label)
            XCTAssertTrue(addAnother.label.contains(dateFormatter.string(from: originalDay)), addAnother.label)
            XCTAssertTrue(protected.label.contains(food) && protected.label.contains(purpose), protected.label)
            XCTAssertTrue(protected.label.contains(copy("2 units", "2 unidades")), protected.label)
            capture((spanish ? "es-US" : "en-US") + "-meal-week-" + mode)
        }
        // Native Back and each tab's navigation stack retain the week context.
        tap(app.tabBars.buttons[copy("Shop", "Compras")])
        tap(app.tabBars.buttons[tab])
        XCTAssertTrue(app.navigationBars[weekTitle].waitForExistence(timeout: 8))
        XCTAssertTrue(display.buttons[copy("Grid", "Cuadrícula")].isSelected)
        app.navigationBars[weekTitle].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 8))
        XCTAssertTrue(element("dinnerWeekEntry").isHittable)
        XCTAssertFalse(element("dinnerWeekDisplay").exists)
        capture((spanish ? "es-US" : "en-US") + "-Dinners-stable-return")
        openMealWeek(title: weekTitle)
        XCTAssertTrue(display.buttons[copy("Grid", "Cuadrícula")].isSelected)
        tapVisibleFormRow(element(dinnerID))
        XCTAssertTrue(app.navigationBars[copy("Chosen dinner", "Cena elegida")].waitForExistence(timeout: 8), app.debugDescription)
        assertText(dateFormatter.string(from: originalDay))
        app.navigationBars[copy("Chosen dinner", "Cena elegida")].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars[weekTitle].waitForExistence(timeout: 8))
        tapVisibleFormRow(element(dayNoteID))
        let noteTitle = copy("Day note", "Nota del día")
        XCTAssertTrue(app.navigationBars[noteTitle].waitForExistence(timeout: 8))
        assertText(dateFormatter.string(from: originalDay))
        capture((spanish ? "es-US" : "en-US") + "-exact-day-note-from-grid")
        app.navigationBars[noteTitle].buttons.firstMatch.tap()
        let savedLunch = element(lunchID)
        let savedDinner = element(dinnerID)
        reveal(savedLunch)
        app.terminate(); launch(reset: false, spanish: spanish)
        tap(app.tabBars.buttons[tab]); dinnerRoot(); openMealWeek(title: weekTitle)
        // A fresh week starts today. Reselect the saved day before checking persistence.
        XCTAssertTrue(display.waitForExistence(timeout: 8))
        XCTAssertFalse(element(dayNoteID).exists)
        XCTAssertFalse(savedLunch.exists)
        XCTAssertFalse(savedDinner.exists)
        app.chooseCalendarDay(originalDay, from: Date(), in: weekPicker, formatter: dateFormatter, tap: tap)
        reveal(savedLunch); reveal(savedDinner)
        XCTAssertTrue(savedDinner.label.contains(dinner), savedDinner.label)
        XCTAssertTrue(savedLunch.label.contains(food) && savedLunch.label.contains(purpose), savedLunch.label)
        XCTAssertTrue(savedLunch.label.contains(copy("2 units", "2 unidades")), savedLunch.label)
        capture((spanish ? "es-US" : "en-US") + "-meal-week-original-date-after-relaunch")
        if moveAcrossWeek {
            moveMealToLaterWeek(dinnerID: dinnerID, lunchID: lunchID, originalDay: originalDay, dateFormatter: dateFormatter)
        }
    }

    private func moveMealToLaterWeek(dinnerID: String, lunchID: String, originalDay: Date, dateFormatter: DateFormatter) {
        let movedReview = element("dinnerMoveReview")
        let apply = element("dinnerApply")
        let calendar = dateFormatter.calendar!
        let month = calendar.dateInterval(of: .month, for: originalDay)!.start
        let futureMonth = calendar.date(byAdding: .month, value: 2, to: month)!
        let moved = calendar.date(byAdding: .day, value: 14, to: futureMonth)!
        tapVisibleFormRow(element(dinnerID))
        app.chooseCalendarDay(moved, from: originalDay, in: element("dinnerMoveDate"), formatter: dateFormatter, tap: tap)
        tap(movedReview)
        assertText("Before: " + dateFormatter.string(from: originalDay))
        assertText("After: " + dateFormatter.string(from: moved))
        assertText("Grocery quantities and separate protected reservations stay as saved.")
        tap(element("dinnerCancelPreview"))
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        assertText(dateFormatter.string(from: originalDay))
        tap(movedReview)
        assertText("After: " + dateFormatter.string(from: moved))
        tap(apply)
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        assertText(dateFormatter.string(from: moved))
        app.terminate(); launch(reset: false)
        tap(app.tabBars.buttons["Dinners"]); dinnerRoot(); openMealWeek()
        let weekPicker = element("dinnerWeekStart")
        app.chooseCalendarDay(originalDay, from: Date(), in: weekPicker, formatter: dateFormatter, tap: tap)
        reveal(element(lunchID))
        XCTAssertFalse(element(dinnerID).exists)
        capture("Meal-week-original-lunch-after-move")
        app.chooseCalendarDay(moved, from: originalDay, in: weekPicker, formatter: dateFormatter, tap: tap)
        reveal(element(dinnerID))
        XCTAssertFalse(element(lunchID).exists)
        capture("Meal-week-same-dinner-on-new-date")
        let selectedWeek = element("dinnerWeekStart").buttons.firstMatch.label
        XCTAssertFalse(selectedWeek.isEmpty)
        app.navigationBars["This week"].buttons.firstMatch.tap()
        openMealWeek()
        XCTAssertEqual(element("dinnerWeekStart").buttons.firstMatch.label, selectedWeek)
        reveal(element(dinnerID))
        XCTAssertFalse(element(lunchID).exists)
    }

    private func openManualDinnerPreview(spanish: Bool = false) {
        tapVisibleFormRow(app.buttons["ledgerReviewDinner"], marker: "MANUAL_DINNER_REVIEW")
        let preview = app.navigationBars[spanish ? "Vista previa de cenas" : "Dinner preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
    }

    private func openMealWeek(title: String = "This week") {
        tapVisibleFormRow(app.buttons["dinnerWeekEntry"])
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars[title].buttons.firstMatch.isHittable, "The pushed week must have a native Back control")
    }

    private func addTypedProduct(_ value: String, using field: XCUIElement) {
        tapVisibleFormRow(field, marker: "PRODUCT_INPUT_TAP")
        field.typeText(value)
        XCTAssertEqual(field.value as? String, value)
        let doneID = "productBatch.keyboardDone"
        guard app.waitForDoneAboveKeyboard(identifier: doneID) else {
            XCTFail("The product scan Done button did not settle above the keyboard.")
            return
        }
        app.buttons[doneID].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        XCTAssertEqual(field.value as? String, value)
        tap(app.buttons["productBatch.add"])
    }

    private func createShopAndOpenDinnerLibrary() {
        let create = app.buttons["ledgerCreateShop"]
        tap(create)
        XCTAssertTrue(create.waitForNonExistence(timeout: 10), "Saving the list must dismiss its sheet.")
        tapVisibleFormRow(app.buttons["dinnerLibrary"], marker: "AFTER_CREATE_DINNER_LIBRARY")
        XCTAssertTrue(app.navigationBars["Dinner library"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func tapVisibleFormRow(_ row: XCUIElement, marker: String = "S25_ROW_TAP", expectedEnabled: Bool = true,
                                   above pinnedTop: CGFloat? = nil) {
        guard let (frame, area) = revealFormRowCenter(row, above: pinnedTop) else { return }
        XCTAssertEqual(row.isEnabled, expectedEnabled, "Unexpected enabled state for \(row.identifier)")
        print("\(marker) id=\(row.identifier) label=\(row.label) type=\(row.elementType) enabled=\(row.isEnabled) frame=\(frame) area=\(area)")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    @discardableResult
    private func revealFormRowCenter(_ row: XCUIElement, above pinnedTop: CGFloat?) -> (CGRect, CGRect)? {
        // XCUI's default activation point can lie above the scrolled content.
        // Use the visible row center, clear of navigation and tab bars.
        for attempt in 0...24 {
            var viewport = scrollableArea(usingTabBarFrame: true)
            if let pinnedTop { viewport.size.height = min(viewport.maxY, pinnedTop) - viewport.minY }
            let area = viewport.insetBy(dx: 0, dy: 12)
            let exists = row.exists
            let frame = exists ? row.frame : .zero
            if exists && row.isHittable && area.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                return (frame, area)
            }
            // Observe the result of the final allowed drag before failing.
            // There are still at most 24 gestures, not 25.
            if attempt == 24 { break }
            // Position a located row with a held drag. A fling can coast across the
            // keyboard-sized viewport and put its center beyond the opposite edge.
            let hasFrame = exists && !frame.isEmpty
            let distance = hasFrame && !area.contains(CGPoint(x: frame.midX, y: frame.midY))
                ? abs(frame.midY - area.midY) : nil
            scrollContent(upward: hasFrame ? frame.midY > area.midY : attempt < 12,
                          area: area, positioningDistance: distance)
        }
        XCTFail("No visible center for form row: \(row.debugDescription)")
        return nil
    }



    func testListCaptureOpensWithTypedDraftAndReopensAfterCancel() {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        fill("2 Wraps", into: "ledgerImportText")

        let review = app.navigationBars["Capture a list"]
        let editor = app.textViews["capture.editor"]
        UIPasteboard.general.setItems([["public.utf8-plain-text": Data("3 beans".utf8)]], options: [.localOnly: true])
        for attempt in 0..<2 {
            tap(element("ledger.capture"))
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            reveal(editor)
            XCTAssertEqual(editor.value as? String, "2 Wraps")
            if attempt == 0 {
                tap(element("capture.onlineVoice"))
                assertText("Online transcription is unavailable. Return to your list to dictate on this iPhone or type.")
                let online = app.navigationBars["Optional online transcription"]
                tap(online.buttons["Cancel"])
                reveal(editor)
                XCTAssertEqual(editor.value as? String, "2 Wraps")
                let paste = app.buttons["Paste selected text for review"]
                // A sliver of the native Paste control can be hittable below the sheet's visible content.
                revealScrollableContent(paste, entireRow: true)
                XCTAssertTrue(paste.isEnabled)
                // On iOS 17 the accessibility frame spans the row around the leading paste control.
                paste.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)).tap()
                let accept = app.buttons["capture.useText"]
                reveal(accept, initiallyUpward: false)
                XCTAssertEqual(editor.value as? String, "2 Wraps")
                accept.tap()
                reveal(editor)
                XCTAssertEqual(editor.value as? String, "3 beans")
            }
            tap(review.buttons["Cancel"])
            XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        }
        XCTAssertEqual(app.textViews["ledgerImportText"].value as? String, "2 Wraps")
    }

    func testRecipeCaptureOpensOnFirstAttemptAndReopensAfterCancel() {
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(element("dinnerStartPickup"))
        fill("Recipe review pickup", into: "ledgerShopName")
        tap(element("ledgerCreateShop"))
        tap(element("dinner.scanRecipe"))

        let start = element("dinner.beginRecipeReview")
        let review = app.navigationBars["Photo and scan review"]
        for attempt in 0..<2 {
            tap(start)
            XCTAssertTrue(review.waitForExistence(timeout: 8))
            let picker = app.buttons["Choose one photo for review"]
            reveal(picker)
            XCTAssertFalse(picker.isEnabled)
            if attempt == 0 {
                enableSwitch("Allow on-device photo processing for this review")
                XCTAssertTrue(picker.isEnabled)
            } else {
                fill("Guiso\nRinde: 2 1/2 porciones\nIngredientes\n2 papas\nPreparación\nServings: 1",
                     into: "scan.sourceEditor", requireDone: true)
                tap(app.buttons["Review recipe fields"])
                let servings = app.textFields["Reviewed servings"]
                reveal(servings, initiallyUpward: false)
                XCTAssertEqual(servings.value as? String, "2 1/2")
                fill("3", into: "Reviewed servings", replacing: true, requireDone: true, useVisibleCenter: true, control: servings)
                XCTAssertEqual(servings.value as? String, "3")
                let notes = app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", "Servings: 1")).firstMatch
                reveal(notes)
                XCTAssertTrue(notes.exists)
            }
            tap(app.buttons["Cancel"])
            XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        }
    }

    func testRecipeCameraRefusalKeepsTheOriginalTypedRecipe() {
        app.resetAuthorizationStatus(for: .camera)
        defer { app.resetAuthorizationStatus(for: .camera) }
        launch(reset: true)
        tap(app.tabBars.buttons["Dinners"])
        tap(element("dinnerStartPickup"))
        fill("Recipe review pickup", into: "ledgerShopName")
        tap(element("ledgerCreateShop"))
        tap(element("dinner.scanRecipe"))
        tap(element("dinner.beginRecipeReview"))

        let consent = app.switches["scan.localConsent"]
        revealScrollableContent(consent, entireRow: true)
        enableSwitch("scan.localConsent")
        XCTAssertEqual(consent.value as? String, "1")
        let wording = "Bean salad\nServes 2\nIngredients\n2 cups beans"
        fill(wording, into: "scan.sourceEditor", requireDone: true)
        let camera = element("scan.camera")
        revealScrollableContent(camera, initiallyUpward: false, entireRow: true)
        XCTAssertTrue(camera.isEnabled)
        camera.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.matching(NSPredicate(format: "label CONTAINS[c] 'camera'")).firstMatch
        if prompt.waitForExistence(timeout: 5) {
            let deny = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(deny.isHittable)
            deny.tap()
        }

        tap(element("scan.typeItem"))
        let editor = app.textViews["scan.sourceEditor"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, wording)
        app.typeText(" and lime")
        XCTAssertTrue((editor.value as? String)?.contains(" and lime") == true)
    }

    func testTypedBarcodeNeedsACodeAndFreshMatchConfirmation() {
        launch(reset: true)
        openShoppingList()
        tap(element("ledgerImport"))
        fill("2 Wraps", into: "ledgerImportText")
        tap(element("ledgerReviewImport"))
        tap(element("ledgerCommitImport"))
        openShoppingList()
        tap(app.fullListGrocery(labeled: "Inspect Wraps"))
        tap(element("ledger.scanReferences"))
        tap(app.buttons["Scan a code and match it manually"])

        let matched = "I matched this source to the displayed product myself."
        let reviewed = "I reviewed the source and want to keep this reference."
        let save = app.buttons["scan.reference.review"]
        enableSwitch(matched)
        enableSwitch(reviewed)
        reveal(save)
        XCTAssertFalse(save.isEnabled)

        fill("SUPPLIER-TEST-2", into: "scan.manualCode", requireDone: true)
        reveal(save)
        XCTAssertFalse(save.isEnabled)
        enableSwitch(matched)
        enableSwitch(reviewed)
        tap(save)
        assertText("Manually matched code: SUPPLIER-TEST-2")
    }

    func testSpanishDinnerIdeaReviewsPacksAndLeavesListEmptyAfterApproval() throws {
        try reviewAndApprovePattern(spanish: true)
    }
    private func reviewAndApprovePattern(spanish: Bool) throws {
        func copy(_ english: String, _ translation: String) -> String { spanish ? translation : english }
        func assertReviewedText(_ text: String, initiallyUpward: Bool = true) {
            // Match the label on the text itself; containing searches its
            // descendants and can stall while the review's lazy rows scroll.
            let target = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
            revealScrollableContent(target, initiallyUpward: initiallyUpward)
        }
        let editReview = app.navigationBars[copy("Dinner idea", "Idea para cenar")].buttons["dinnerReviewEdit"]
        func openReview() {
            tapVisibleFormRow(app.buttons["ledgerReviewDinner"], marker: "DINNER_REVIEW_TAP")
            XCTAssertTrue(editReview.waitForExistence(timeout: 8), "Review should open with an Edit action.")
        }
        launch(reset: true, spanish: spanish)
        tap(app.tabBars.buttons[copy("Dinners", "Cenas")])
        tap(app.buttons["dinner.recipeFiles"])
        XCTAssertTrue(app.buttons["records.addManualRecipe"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["records.chooseRecipeFile"].exists)
        tap(app.navigationBars[copy("Import and use recipes", "Importar y usar recetas")].buttons.firstMatch)
        tap(element("dinnerStartPickup"))
        fill(copy("First dinner pickup", "Primera compra para la cena"), into: "ledgerShopName")
        tap(element("ledgerCreateShop"))
        tap(app.buttons[copy("Review a dinner idea", "Revisar una idea para cenar")])
        choose(copy("Starting meal", "Comida que usarás como base"), value: copy("Bean and cabbage wraps", "Tortillas rellenas de frijoles y repollo"))
        tap(app.buttons[copy("Prepare editable idea", "Preparar idea editable")])
        tap(app.buttons[copy("Review prepared idea", "Revisar idea preparada")])
        let amountLabel = copy("Amount, optional", "Cantidad, opcional")
        let amount = app.textFields.matching(NSPredicate(format: "label == %@", amountLabel)).firstMatch
        reveal(amount)
        // Lazy ingredient rows share a localized Amount label. Retain the same
        // ingredient identity across scrolling and the review/edit transition.
        let amountID = amount.identifier
        XCTAssertTrue(amountID.hasPrefix("ingredient.") && amountID.hasSuffix(".amount"))
        let originalAmount = amount.value as? String ?? ""
        XCTAssertFalse(originalAmount.isEmpty || originalAmount == amount.placeholderValue)
        // An unknown ingredient quantity is reviewable, but the domain forbids acceptance.
        fill(" ", into: amountID, replacing: true, requireDone: true, useVisibleCenter: true, expectedPriorValue: originalAmount,
             focusedDoneEvidence: (copy("Dinner idea", "Idea para cenar"), copy("Done", "Listo"), "Dinner-idea-Done-cleared-amount", copy("Dinner ideas", "Ideas para cenar"), .center))
        openReview()
        let unknownQuantity = copy("Review unknown ingredient quantities", "Revisa las cantidades de ingredientes desconocidas")
        assertReviewedText(unknownQuantity, initiallyUpward: false)
        let accept = element("dinnerAcceptIdea")
        revealDinnerAcceptanceRow(accept)
        XCTAssertEqual(accept.elementType, .button)
        XCTAssertFalse(accept.isEnabled)
        let disabledState = XCTAttachment(string: accept.debugDescription)
        disabledState.name = "Dinner-unknown-quantity-disabled-accept"; disabledState.lifetime = .keepAlways; add(disabledState)
        capture("Dinner-unknown-quantity-disabled-accept")
        try assertReadableDinnerAcceptance(accept, name: "Dinner-disabled-accept")
        tapVisibleFormRow(accept, marker: "DISABLED_DINNER_ACCEPT_TAP", expectedEnabled: false)
        XCTAssertTrue(accept.exists)
        XCTAssertFalse(accept.isEnabled)
        tapDinnerAcceptancePadding(accept, topEdge: spanish)
        XCTAssertTrue(accept.exists)
        XCTAssertFalse(accept.isEnabled)
        XCTAssertFalse(app.staticTexts[copy("Dinner saved. Choose it separately to add grocery needs.", "Cena guardada. Elígela por separado para agregar sus necesidades de compra.")].exists)
        assertReviewedText(unknownQuantity, initiallyUpward: false)
        // Long reviews keep the same editing action available in the navigation bar.
        XCTAssertTrue(editReview.exists && editReview.isHittable)
        XCTAssertEqual(editReview.label, copy("Edit", "Editar"))
        XCTAssertEqual(editReview.elementType, .button)
        capture("Dinner-review-visible-edit-action")
        editReview.tap()
        XCTAssertFalse(editReview.exists)
        fill(originalAmount, into: amountID, replacing: true, requireDone: true, useVisibleCenter: true, initiallyUpward: false, expectedPriorValue: " ",
             focusedDoneEvidence: (copy("Dinner idea", "Idea para cenar"), copy("Done", "Listo"), "Dinner-idea-Done-restored-amount", copy("Dinner ideas", "Ideas para cenar"), .top))
        openReview()
        // Check the upper review facts before descending to the acceptance row.
        assertReviewedText(copy("Bean and cabbage wraps", "Tortillas rellenas de frijoles y repollo"), initiallyUpward: false)
        assertReviewedText(copy("Shredded cabbage", "Repollo rallado"))
        assertReviewedText(copy("Usable yield is unconfirmed", "El rendimiento aprovechable no está confirmado"))
        capture("First-pickup-editable-dinner-pattern")
        revealDinnerAcceptanceRow(accept); XCTAssertTrue(accept.isEnabled)
        XCTAssertTrue(editReview.exists && editReview.isHittable)
        // Supply rows precede Accept; start toward them without visiting the title again.
        let supplyButton = app.buttons[copy("Review stock and pack for Tortillas", "Revisar existencias y paquete de Tortillas")]
        revealScrollableContent(supplyButton, initiallyUpward: false, entireRow: true)
        supplyButton.tap()
        let supplyHeading = app.staticTexts["ideaSupplyHeading"]
        revealScrollableContent(supplyHeading, entireRow: true)
        XCTAssertEqual(supplyHeading.label, copy("Review ingredient supply", "Revisar el abastecimiento del ingrediente"))
        capture("Dinner-supply-full-heading")
        let selectedFood = app.staticTexts["ideaSupplySelectedFood"]
        revealScrollableContent(selectedFood, entireRow: true)
        XCTAssertEqual(selectedFood.label, copy("No confirmed match", "Sin coincidencia confirmada"))
        capture("Dinner-supply-selected-food")
        func fillSupply(_ text: String, into id: String, sample: FocusedDoneSample) {
            let field = editableElement(id)
            tap(field)
            field.typeText(text)
            XCTAssertEqual(field.value as? String, text, "Entered supply value before Done: " + id)
            XCTAssertTrue(app.keyboards.firstMatch.exists, "Supply entry must show the keyboard: " + id)
            let bar = app.navigationBars[copy("Review ingredient supply", "Revisar el abastecimiento del ingrediente")]
            XCTAssertTrue(bar.exists)
            let doneLabel = copy("Done", "Listo")
            let doneBar = app.otherElements["dinnerFocusedKeyboardDoneBar"]
            XCTAssertTrue(doneBar.exists)
            let doneButtons = doneBar.buttons.matching(identifier: "dinnerFocusedKeyboardDone")
            let done = doneButtons.firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5), "The sheet must offer a top-content Done: " + id)
            XCTAssertEqual(doneButtons.count, 1)
            XCTAssertEqual(done.label, doneLabel)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", doneLabel)).count, 1)
            XCTAssertTrue(done.isEnabled && done.isHittable)
            let cancel = bar.buttons[copy("Cancel", "Cancelar")]
            XCTAssertTrue(cancel.exists && cancel.isHittable)
            guard let target = focusedDoneTarget(done, in: doneBar, below: bar, avoiding: cancel, sample: sample,
                                                    name: "Dinner-supply-Done-" + id) else { return }
            let frame = target.frame
            XCTAssertEqual(done.frame, frame, "Done geometry must remain stable before the coordinate tap")
            target.coordinate.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Done must hide the keyboard: " + id)
            XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Unfocused supply must have no Done: " + id)
            XCTAssertTrue(doneBar.waitForNonExistence(timeout: 5), "No empty Done row after dismissal")
            XCTAssertTrue(bar.exists && cancel.exists, "Done must retain this unsaved supply editor")
            XCTAssertEqual(field.value as? String, text, "Retained supply value after Done: " + id)
            capture("Dinner-supply-Done-" + id + "-after")
            let evidence = XCTAttachment(string: "field=\(id); valueBefore=\(text); valueAfter=\(field.value as? String ?? ""); doneFrame=\(frame); \(target.details); keyboardGone=\(!app.keyboards.firstMatch.exists); doneGone=\(!done.exists); sheetRetained=\(bar.exists)")
            evidence.name = "Dinner-supply-Done-" + id + "-geometry"
            evidence.lifetime = .keepAlways; add(evidence)
        }
        fillSupply("8", into: "ideaSupplyYield", sample: .bottom)
        fillSupply("2.50", into: "ideaSupplyPrice", sample: .left)
        fillSupply("Bag label", into: "ideaSupplySource", sample: .right)
        // Query the known native control by its explicit identifier. A broad
        // Any query also fetches unrelated labels across the stacked forms.
        let reviewedDetailButtons = app.buttons.matching(NSPredicate(format: "identifier == %@", "ideaSupplyConfirm"))
        let reviewedDetails = reviewedDetailButtons.firstMatch
        reveal(reviewedDetails)
        XCTAssertEqual(reviewedDetails.elementType, .button)
        XCTAssertEqual(reviewedDetails.label, copy("Use these reviewed details", "Usar estos datos revisados"))
        XCTAssertEqual(reviewedDetailButtons.count, 1)
        reviewedDetails.tap()
        assertReviewedText(copy("Usable in one pack: 8 units", "Cantidad aprovechable en un paquete: 8 unidades"), initiallyUpward: false)
        assertReviewedText(copy("Whole packs for the remainder: 1", "Paquetes enteros para lo que falta: 1"))
        assertReviewedText(copy("Estimated item cost: $2.50", "Costo estimado del artículo: $2.50"))
        capture(spanish ? "Primera-compra-paquete-revisado" : "First-pickup-reviewed-tortilla-pack")
        assertReviewedText(copy("Recipe needs: 1 cup", "La receta necesita: 1 taza"))
        try assertReadableDinnerAcceptance(accept, name: "Dinner-enabled-accept")
        XCTAssertTrue(accept.isEnabled)
        tapDinnerAcceptancePadding(accept, topEdge: spanish)
        assertText(copy("Dinner saved. Choose it separately to add grocery needs.", "Cena guardada. Elígela por separado para agregar sus necesidades de compra."))
        XCTAssertFalse(editReview.exists)
        app.terminate(); launch(reset: false, spanish: spanish)
        tap(app.tabBars.buttons[copy("Dinners", "Cenas")])
        dinnerRoot()
        tap(element("dinnerLibrary"))
        assertText(copy("Bean and cabbage wraps", "Tortillas rellenas de frijoles y repollo"))
        revealScrollableContent(app.buttons["ledgerChooseTemplate"])
        XCTAssertTrue(app.buttons["ledgerChooseTemplate"].isEnabled)
        XCTAssertEqual(app.buttons.matching(identifier: "ledgerChooseTemplate").count, 1)
        openShoppingList()
        assertText(copy("Add your first grocery.", "Añade tu primer producto."))
    }

    private func dinnerAcceptanceViewport(for gestureArea: CGRect, bounds measuredBounds: CGRect? = nil) -> CGRect {
        // Horizontal gesture safety margins are not obstructions over a native Form row.
        let bounds = measuredBounds ?? app.frame
        return CGRect(x: bounds.minX, y: gestureArea.minY + 12, width: bounds.width,
                      height: max(0, gestureArea.height - 24))
    }

    /// Dinner review can span many screens at accessibility sizes. Keep moving
    /// through observed content; a gesture count alone does not mean we reached an end.
    private func revealScrollableContent(_ target: XCUIElement, initiallyUpward: Bool = true, entireRow: Bool = false) {
        var upward = initiallyUpward
        var previous: [String] = []
        var previousArea: CGRect?
        var unchanged = 0
        var reversed = false
        var trace: [String] = []
        defer {
            let evidence = XCTAttachment(string: trace.joined(separator: "\n"))
            evidence.name = "Dinner-review-scroll-progress"
            evidence.lifetime = .keepAlways
            add(evidence)
        }
        for attempt in 0..<24 {
            let exists = target.exists
            let frame = exists ? target.frame : .zero
            let hittable = exists && target.isHittable
            // A live actionable target needs no whole-screen geometry unless
            // this caller also requires its complete row inside the viewport.
            if hittable && !entireRow {
                trace.append("found after \(attempt) gestures; target=\(target.identifier); frame=\(frame)")
                return
            }
            let snapshot = try? app.snapshot()
            let area = scrollableArea(from: snapshot)
            let viewport = dinnerAcceptanceViewport(for: area, bounds: snapshot?.frame)
            if hittable && viewport.contains(frame) {
                trace.append("found after \(attempt) gestures; target=\(target.identifier); frame=\(frame)")
                return
            }
            var visible: [String] = []
            var elements = snapshot.map { [$0] } ?? []
            while let element = elements.popLast() {
                if [.navigationBar, .tabBar, .keyboard].contains(element.elementType) { continue }
                let frame = element.frame
                if [.staticText, .button].contains(element.elementType), !frame.isEmpty, frame.intersects(area) {
                    // Keep full frames: clipping a tall label to the viewport hides movement.
                    let geometry = [frame.minX, frame.minY, frame.width, frame.height].map { $0.rounded() }
                    visible.append("\(element.elementType.rawValue)|\(element.identifier)|\(element.label)|\(geometry)")
                }
                elements.append(contentsOf: element.children)
            }
            visible.sort()
            let stable = !visible.isEmpty && visible == previous && previousArea == area
            unchanged = stable ? unchanged + 1 : 0
            if exists && !frame.isEmpty {
                upward = frame.midY > area.midY
            } else if unchanged >= 2 && !reversed {
                // Repeated no progress can be an end or an intercepted gesture.
                // It justifies one bounded search in the other direction, not a pass.
                upward.toggle(); reversed = true; unchanged = 0
            }
            trace.append("gesture=\(attempt + 1); upward=\(upward); exists=\(exists); frame=\(frame); area=\(area); unchanged=\(unchanged); reversed=\(reversed); visible=\(visible)")
            previous = visible; previousArea = area
            // A full search drag can coast past both edges of a located row on
            // a small screen. Once located, drag toward the viewport center.
            let positioningDistance = entireRow && exists && !frame.isEmpty ? abs(frame.midY - viewport.midY) : nil
            scrollContent(upward: upward, area: area, bounds: snapshot?.frame, positioningDistance: positioningDistance)
        }
        let viewport = dinnerAcceptanceViewport(for: scrollableArea())
        XCTAssertTrue(target.exists && target.isHittable && (!entireRow || viewport.contains(target.frame)),
                      "Dinner review target not reached within 24 gestures")
    }

    private func revealDinnerAcceptanceRow(_ button: XCUIElement) {
        revealScrollableContent(button, entireRow: true)
        let viewport = dinnerAcceptanceViewport(for: scrollableArea())
        XCTAssertTrue(button.exists && button.isHittable && viewport.contains(button.frame))
        XCTAssertEqual(button.elementType, .button)
        XCTAssertEqual(app.buttons.matching(identifier: "dinnerAcceptIdea").count, 1)
        let cell = app.cells.containing(.button, identifier: "dinnerAcceptIdea").firstMatch
        XCTAssertTrue(cell.exists)
        // Compare to the actual native row, not a screen-width assumption.
        for (actual, expected) in [(button.frame.minX, cell.frame.minX), (button.frame.minY, cell.frame.minY),
                                   (button.frame.width, cell.frame.width), (button.frame.height, cell.frame.height)] {
            XCTAssertEqual(actual, expected, accuracy: 1, "Accept must own the complete native Form row")
        }
    }

    private func tapDinnerAcceptancePadding(_ button: XCUIElement, topEdge: Bool) {
        revealDinnerAcceptanceRow(button)
        let frame = button.frame
        let point = topEdge ? CGPoint(x: frame.midX, y: frame.minY + 4) : CGPoint(x: frame.minX + 4, y: frame.midY)
        XCTAssertTrue(dinnerAcceptanceViewport(for: scrollableArea()).contains(point) && frame.contains(point))
        XCTAssertFalse(frame.insetBy(dx: 16, dy: 15).contains(point), "Exercise native row padding outside the painted shape")
        let evidence = XCTAttachment(string: "\(button.debugDescription)\nrowPaddingTap=\(point); topEdge=\(topEdge)")
        evidence.name = "Dinner-accept-row-padding-target"; evidence.lifetime = .keepAlways; add(evidence)
        button.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x - frame.minX, dy: point.y - frame.minY)).tap()
    }

    private func assertReadableDinnerAcceptance(_ button: XCUIElement, name: String) throws {
        revealDinnerAcceptanceRow(button)
        let full = button.screenshot()
        let image = try XCTUnwrap(full.image.cgImage)
        let frame = button.frame
        XCTAssertGreaterThan(frame.width, 66); XCTAssertGreaterThan(frame.height, 34)
        let scaleX = CGFloat(image.width) / frame.width, scaleY = CGFloat(image.height) / frame.height
        // Remove native row padding and the entire outline, including corner antialiasing.
        let crop = CGRect(x: ceil(33 * scaleX), y: ceil(17 * scaleY),
                          width: floor((frame.width - 66) * scaleX), height: floor((frame.height - 34) * scaleY))
        let interior = try XCTUnwrap(image.cropping(to: crop))
        let whole = XCTAttachment(screenshot: full)
        whole.name = name + "-whole-button"; whole.lifetime = .keepAlways; add(whole)
        let label = XCTAttachment(image: UIImage(cgImage: interior))
        label.name = name + "-label-interior"; label.lifetime = .keepAlways; add(label)
        let state = XCTAttachment(string: "\(button.debugDescription)\nlabelInteriorPixels=\(crop); sourcePixels=\(image.width)x\(image.height)")
        state.name = name + "-state-and-crop"; state.lifetime = .keepAlways; add(state)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: interior.width, height: interior.height, bitsPerComponent: 8,
            bytesPerRow: interior.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.draw(interior, in: CGRect(x: 0, y: 0, width: interior.width, height: interior.height))
        let bytes = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
        let linear = (0...255).map { byte -> Double in
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let luminance = (0..<(interior.width * interior.height)).map { pixel in
            let index = pixel * 4
            return 0.2126 * linear[Int(bytes[index])] + 0.7152 * linear[Int(bytes[index + 1])]
                + 0.0722 * linear[Int(bytes[index + 2])]
        }.sorted()
        let trim = luminance.count / 100
        let contrast = (luminance[luminance.count - 1 - trim] + 0.05) / (luminance[trim] + 0.05)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, button.label)
    }

    private func dismissSystemPrintSheet() {
        // The native print sheet can expose its dismiss action as Close or Cancel.
        let printOptions = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["Options", "Printer Options"])).firstMatch
        let dismissPrint = printOptions.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cancel"])).firstMatch
        let dismissReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: dismissPrint)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissReady], timeout: 12), .completed, app.debugDescription)
        dismissPrint.tap()
        XCTAssertTrue(printOptions.waitForNonExistence(timeout: 8), app.debugDescription)
    }

    private func launch(reset: Bool, spanish: Bool = false, region: String = "US", privateRecovery: Bool = false, sourceRemoval: Bool = false,
                        sharedReceiptToken: String? = nil, contentSize: UIContentSizeCategory? = nil) {
        let language = spanish ? "es" : "en"
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_\(region)"]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        if let sharedReceiptToken { app.launchArguments += ["--receipt-share-test-store", sharedReceiptToken] }
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize.rawValue] }
        if privateRecovery { app.launchArguments.append("--seed-private-recovery") }
        if sourceRemoval { app.launchArguments.append("--seed-source-removal") }
        app.launch()
        XCTAssertTrue(app.tabBars.buttons[spanish ? "Compras" : "Shop"].waitForExistence(timeout: 15))
    }
    private func restart() { app.terminate(); launch(reset: false) }
    private func avoidIOS17SnapshotLoggingCrash() {
        // High-volume accessibility snapshots can crash XCTAutomationSupport
        // during iOS 17 logging quarantine. Keep XCTest action logs available.
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17 {
            app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        }
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func editableElement(_ id: String) -> XCUIElement {
        // Ingredient amounts have explicit identities and are native TextFields.
        // Avoid the all-descendants/multiple-type query after the lazy row is
        // visible; that broader snapshot query timed out in the dinner journey.
        if id.hasPrefix("ingredient.") && id.hasSuffix(".amount") {
            return app.textFields.matching(identifier: id).firstMatch
        }
        let editableTypes: [XCUIElement.ElementType] = [.textField, .textView, .secureTextField, .searchField]
        return app.descendants(matching: .any).matching(identifier: id)
            .matching(NSPredicate(format: "elementType IN %@", editableTypes.map { $0.rawValue })).firstMatch
    }

    private func selectPackagePlace(_ option: String) {
        tap(app.buttons["productBatch.location"])
        let choice = app.buttons["pantry.place." + option]
        tap(choice)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
    }

    private func closeReviewedProduct() {
        let review = app.navigationBars["Review product"]
        let keep = review.buttons["productBatch.finishEditing"]
        guard keep.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("Keep edits must be available on the reviewed product.")
        }
        keep.tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 8), "Keep edits must return to the batch.")
    }
    private func tap(_ target: XCUIElement) { reveal(target); target.tap() }

    private func replaceSelectedText(in field: XCUIElement, from original: String, with replacement: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        tap(field)
        XCTAssertEqual(field.value as? String, original, file: file, line: line)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(replacement)
        XCTAssertEqual(field.value as? String, replacement, file: file, line: line)
    }
    private func enableSwitch(_ label: String, diagnosticName: String? = nil, position: ((XCUIElement) -> Void)? = nil) {
        let control = app.switches[label]
        if let position { position(control) }
        else {
            reveal(control)
            let area = scrollableArea()
            if control.frame.midY > area.maxY { scrollContent(upward: true) }
            else if control.frame.midY < area.minY { scrollContent(upward: false) }
        }
        if let diagnosticName { captureSwitchState(control, name: diagnosticName + "-before") }
        if control.value as? String == "0" {
            // The accessibility frame includes the Form label. Tap the trailing switch itself.
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        if let diagnosticName { captureSwitchState(control, name: diagnosticName + "-after") }
        let confirmed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: control)
        XCTAssertEqual(XCTWaiter.wait(for: [confirmed], timeout: 4), .completed, "The reviewed switch must be on: \(label)")
    }
    private func captureSwitchState(_ control: XCUIElement, name: String) {
        // Retain evidence for the hosted one-tap/animation-wait failure. These
        // reads never retry the tap, disable animations or change app state.
        let exists = control.exists
        var facts = ["Captured at: \(Date().timeIntervalSince1970)", "Exists: \(exists)"]
        if exists {
            let frame = control.frame
            let tapPoint = CGPoint(x: frame.minX + frame.width * 0.92, y: frame.midY)
            facts += ["Frame: \(frame)", "Requested tap point: \(tapPoint)", "Enabled: \(control.isEnabled)",
                      "Hittable: \(control.isHittable)", "Value: \(String(describing: control.value))"]
        }
        facts.append("Software keyboard present: \(app.keyboards.firstMatch.exists)")
        facts.append("Measured content area: \(scrollableArea())")
        let state = XCTAttachment(string: facts.joined(separator: "\n"))
        state.name = name + "-state"; state.lifetime = .keepAlways; add(state)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = name + "-accessibility"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        captureSystemScreen(name)
    }
    private enum FocusedDoneSample: String { case center, top, bottom, left, right }
    private struct FocusedDoneTarget {
        let coordinate: XCUICoordinate
        let frame: CGRect
        let details: String
    }
    /// One sampled coordinate is exercised per existing interaction; this is not a hit-region map.
    private func focusedDoneTarget(_ done: XCUIElement, in bar: XCUIElement, below navigationBar: XCUIElement,
                                      avoiding other: XCUIElement, sample: FocusedDoneSample,
                                      name: String) -> FocusedDoneTarget? {
        let frame = done.frame, barFrame = bar.frame, otherFrame = other.frame, appFrame = app.frame
        let navigationFrame = navigationBar.frame, keyboardFrame = app.keyboards.firstMatch.frame
        let region = CGRect(x: frame.midX - 22, y: frame.midY - 22, width: 44, height: 44)
        // Reuse the existing before capture to measure rendered pixels per UI-test point.
        let screenshot = app.screenshot()
        let before = XCTAttachment(screenshot: screenshot)
        before.name = name + "-before"; before.lifetime = .keepAlways; add(before)
        guard let image = screenshot.image.cgImage,
              image.width > 0, image.height > 0, appFrame.width > 0, appFrame.height > 0 else {
            XCTFail("Cannot establish screenshot pixel/point conversion for Done"); return nil
        }
        let pixelX = appFrame.width / CGFloat(image.width)
        let pixelY = appFrame.height / CGFloat(image.height)
        guard pixelX.isFinite, pixelY.isFinite, pixelX > 0, pixelY > 0,
              pixelX <= 1, pixelY <= 1, abs(pixelX - pixelY) < 0.000001 else {
            XCTFail("Unexpected screenshot/app coordinate scale for Done"); return nil
        }
        var point = CGPoint(x: region.midX, y: region.midY)
        // Predeclared symmetric interior-edge policy: half a captured pixel inside every edge.
        switch sample {
        case .center: break
        case .top: point.y = region.minY + pixelY / 2
        case .bottom: point.y = region.maxY - pixelY / 2
        case .left: point.x = region.minX + pixelX / 2
        case .right: point.x = region.maxX - pixelX / 2
        }
        let coordinate = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x - appFrame.minX, dy: point.y - appFrame.minY))
        // This measures raster-edge alignment; it does not assert touch-event quantization.
        let edgePixels = [(region.minX - appFrame.minX) / pixelX, (region.maxX - appFrame.minX) / pixelX,
                          (region.minY - appFrame.minY) / pixelY, (region.maxY - appFrame.minY) / pixelY]
        let edgePixelResiduals = edgePixels.map { $0 - $0.rounded() }
        let details = "policy=symmetric-half-rendered-pixel-inset-v1; edgePixelResiduals=minX,maxX,minY,maxY:\(edgePixelResiduals); sample=\(sample.rawValue); AXFrame=\(frame); region44=\(region); plannedPoint=\(point); coordinatePoint=\(coordinate.screenPoint); pixelX=\(pixelX); pixelY=\(pixelY); barFrame=\(barFrame); navigationFrame=\(navigationFrame); keyboardFrame=\(keyboardFrame); otherButtonFrame=\(otherFrame); sparseSampleOnly=true"
        let geometry = XCTAttachment(string: details)
        geometry.name = name + "-target-before"; geometry.lifetime = .keepAlways; add(geometry)
        XCTAssertTrue([frame.minX, frame.minY, frame.width, frame.height, barFrame.minX, barFrame.minY,
                       barFrame.width, barFrame.height, navigationFrame.minY, navigationFrame.maxY,
                       keyboardFrame.minY, keyboardFrame.maxY, otherFrame.minX, otherFrame.minY,
                       otherFrame.width, otherFrame.height, point.x, point.y].allSatisfy(\.isFinite))
        // Millipoint tolerance covers CGFloat roundoff, not a smaller target or shifted tap.
        XCTAssertGreaterThanOrEqual(frame.width, 44 - 0.001)
        XCTAssertGreaterThanOrEqual(frame.height, 44 - 0.001)
        XCTAssertTrue(frame.insetBy(dx: -0.001, dy: -0.001).contains(region))
        XCTAssertTrue(barFrame.contains(region), "The planned 44-point region must stay inside the owned Done row")
        XCTAssertGreaterThanOrEqual(region.minY, navigationFrame.maxY + 8 - 0.001)
        XCTAssertGreaterThanOrEqual(region.minY, barFrame.minY + 8 - 0.001)
        XCTAssertLessThanOrEqual(region.maxY, barFrame.maxY - 8 + 0.001)
        XCTAssertFalse(keyboardFrame.intersects(region))
        XCTAssertTrue(appFrame.contains(region))
        XCTAssertFalse(otherFrame.intersects(region), "The planned region must avoid the separate Back/Cancel target")
        XCTAssertTrue(region.contains(point) && barFrame.contains(point))
        XCTAssertEqual(coordinate.screenPoint.x, point.x, accuracy: 0.000001)
        XCTAssertEqual(coordinate.screenPoint.y, point.y, accuracy: 0.000001)
        return FocusedDoneTarget(coordinate: coordinate, frame: frame, details: details)
    }

    private func fill(_ text: String, into id: String, replacing: Bool = false, requireDone: Bool = false, useVisibleCenter: Bool = false, initiallyUpward: Bool = true, expectedPriorValue: String? = nil,
                      focusedDoneEvidence: (title: String, label: String, name: String, back: String, sample: FocusedDoneSample)? = nil,
                      control: XCUIElement? = nil) {
        // Persistent labels can share the field's accessible name. Match only
        // editable controls, using the caller's known native type when supplied.
        let field = control ?? editableElement(id)
        if useVisibleCenter {
            if focusedDoneEvidence != nil {
                // This scoped dinner editor can retain a deep review offset.
                // Find the original field using observed progress, then tap the
                // same visible center without granting another scroll budget.
                revealScrollableContent(field, initiallyUpward: initiallyUpward, entireRow: true)
                let frame = field.frame, area = scrollableArea().insetBy(dx: 0, dy: 12)
                XCTAssertTrue(field.isHittable && area.contains(CGPoint(x: frame.midX, y: frame.midY)))
                print("RECOVERY_FIELD_TAP id=\(field.identifier) frame=\(frame) area=\(area)")
                field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                tapVisibleFormRow(field, marker: "RECOVERY_FIELD_TAP")
            }
        } else if id == "ledgerImportText" {
            // The sheet can be hittable before its text view accepts input,
            // especially when returning from a filtered grocery list.
            reveal(field)
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let importDone = app.buttons["ledgerImport.keyboardDone"]
            guard importDone.wait(for: \.isHittable, toEqual: true, timeout: 8),
                  app.keyboards.firstMatch.waitForExistence(timeout: 5) else {
                XCTFail("The import editor must focus and offer Done before typing")
                return
            }
        } else { tap(field) }
        if let expectedPriorValue {
            XCTAssertEqual(field.identifier, id, "Keep the originally selected ingredient field")
            XCTAssertEqual(field.value as? String, expectedPriorValue, "Verify the same ingredient before replacing its amount")
        }
        if replacing, let old = field.value as? String, old != field.placeholderValue { field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        field.typeText(text)
        let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Listo"])).firstMatch
        if requireDone { XCTAssertTrue(done.waitForExistence(timeout: 5) && done.isHittable, "Done must be reachable from \(id)") }
        var evidenceFrame: CGRect?
        var focusedTarget: FocusedDoneTarget?
        if let evidence = focusedDoneEvidence {
            XCTAssertEqual(field.value as? String, text, "Entered amount before Done")
            XCTAssertTrue(app.keyboards.firstMatch.exists)
            let bar = app.navigationBars[evidence.title]
            XCTAssertTrue(bar.exists)
            let doneBar = app.otherElements["dinnerFocusedKeyboardDoneBar"]
            XCTAssertTrue(doneBar.exists)
            let barDone = doneBar.buttons.matching(identifier: "dinnerFocusedKeyboardDone")
            XCTAssertEqual(barDone.count, 1)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Listo"])).count, 1)
            XCTAssertEqual(done.label, evidence.label)
            XCTAssertTrue(done.isEnabled && done.isHittable)
            let back = bar.buttons[evidence.back]
            XCTAssertTrue(back.exists && back.isHittable)
            guard let target = focusedDoneTarget(done, in: doneBar, below: bar, avoiding: back,
                                                    sample: evidence.sample, name: evidence.name) else { return }
            evidenceFrame = target.frame
            focusedTarget = target
        }
        var doneTapped = false
        if let target = focusedTarget {
            XCTAssertEqual(done.frame, target.frame, "Done geometry must remain stable before the coordinate tap")
            target.coordinate.tap(); doneTapped = true
        } else if done.exists && done.isHittable { done.tap(); doneTapped = true }
        if let evidence = focusedDoneEvidence {
            XCTAssertTrue(doneTapped, "The original Done action must execute exactly once")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertTrue(done.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.otherElements["dinnerFocusedKeyboardDoneBar"].waitForNonExistence(timeout: 5))
            let bar = app.navigationBars[evidence.title]
            XCTAssertTrue(bar.exists, "Done must retain the editable idea before Review")
            XCTAssertEqual(field.value as? String, text, "Exact entered amount must survive Done")
            capture(evidence.name + "-after")
            let geometry = XCTAttachment(string: "field=\(id); valueBefore=\(String(reflecting: text)); valueAfter=\(String(reflecting: field.value as? String ?? "<missing>")); doneFrame=\(String(describing: evidenceFrame)); \(focusedTarget?.details ?? "<missing>"); keyboardGone=\(!app.keyboards.firstMatch.exists); doneGone=\(!done.exists); editorRetained=\(bar.exists); doneTapped=\(doneTapped)")
            geometry.name = evidence.name + "-geometry"; geometry.lifetime = .keepAlways; add(geometry)
        }
    }
    private func reveal(_ target: XCUIElement, initiallyUpward: Bool = true, requiredHit: CGVector? = nil) {
        for attempt in 0..<24 {
            // Offscreen lazy rows can be absent from the accessibility tree.
            // Check once before asking for hittability, which otherwise makes
            // XCTest retry the missing element before each bounded scroll.
            let exists = target.exists
            if exists && target.isHittable {
                if let requiredHit {
                    if scrollableArea().contains(target.coordinate(withNormalizedOffset: requiredHit).screenPoint) { return }
                } else { return }
            }
            let area = scrollableArea()
            let upward: Bool
            // A keyboard dismissal can unmount a lazy row between the first
            // query and the viewport read. Reacquire it on the next scroll.
            if exists, let frame = try? target.snapshot().frame {
                upward = frame.isEmpty ? (attempt < 16 ? initiallyUpward : !initiallyUpward) : frame.midY > area.midY
            } else { upward = attempt < 16 ? initiallyUpward : !initiallyUpward }
            scrollContent(upward: upward, area: area, positioningDistance: requiredHit == nil ? nil : area.height * 0.6)
        }
        XCTAssertTrue(target.isHittable, "Missing actionable UI element: \(target.debugDescription)")
    }
    private func scrollableArea(from suppliedSnapshot: (any XCUIElementSnapshot)? = nil, usingTabBarFrame: Bool = false) -> CGRect {
        // Navigation and sheet transitions can replace a bar between separate
        // XCUI queries. Measure the keyboard and bars from one captured tree.
        let snapshot = suppliedSnapshot ?? (try? app.snapshot())
        let bounds = snapshot?.frame ?? app.frame
        var keyboardTop = bounds.maxY
        var tabBarTop = bounds.maxY
        var productReviewTop = bounds.maxY
        var barBottom = bounds.minY + 88
        var elements = snapshot.map { [$0] } ?? []
        while let element = elements.popLast() {
            let frame = element.frame
            if frame.height > 0 && frame.intersects(bounds) {
                // The prediction strip is a separate input view above the keyboard keys.
                if element.elementType == .keyboard || element.identifier == "SystemInputAssistantView" {
                    keyboardTop = min(keyboardTop, frame.minY)
                }
                if element.elementType == .tabBar { tabBarTop = min(tabBarTop, frame.minY) }
                if element.elementType == .navigationBar { barBottom = max(barBottom, frame.maxY) }
                if ["productBatch.showConfirmation", "productBatch.review", "productBatch.reviewPending"].contains(element.identifier) {
                    productReviewTop = min(productReviewTop, frame.minY)
                }
            }
            elements.append(contentsOf: element.children)
        }
        let top = max(bounds.minY + 88, min(barBottom + 12, keyboardTop - 140))
        let bottom = min(usingTabBarFrame ? tabBarTop : bounds.maxY - 100, keyboardTop - 16, productReviewTop - 8)
        return CGRect(x: bounds.minX + 24, y: top, width: bounds.width - 48, height: max(80, bottom - top))
    }
    private func scrollContent(upward: Bool, area measuredArea: CGRect? = nil, bounds measuredBounds: CGRect? = nil,
                               positioningDistance: CGFloat? = nil) {
        // Whole-app swipes can start on the software keyboard. Drag only in
        // the observed unobscured content, and still require real hittability.
        let area = measuredArea ?? scrollableArea(), bounds = measuredBounds ?? app.frame
        let maximumDistance = area.height * 0.6
        let distance = min(positioningDistance ?? maximumDistance, maximumDistance)
        let high = area.midY - distance / 2, low = area.midY + distance / 2
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? low : high) - bounds.minY))
        let end = origin.withOffset(CGVector(dx: area.midX - bounds.minX, dy: (upward ? high : low) - bounds.minY))
        if positioningDistance != nil {
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        } else {
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }
    private func assertText(_ text: String) {
        let target = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        // The matching query checks the text; reveal requires it to be hittable.
        reveal(target)
    }
    private func assertElementContains(_ id: String, _ text: String) {
        let target = element(id); reveal(target); XCTAssertTrue(target.label.contains(text), target.label)
    }
    private func choose(_ label: String, value: String) {
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
        tap(app.buttons[value])
    }
    private func dinnerRoot() { returnToVisibleAnchor(app.buttons["dinnerLibrary"], rootTitles: ["Dinners", "Cenas"]) }
    private func shopRoot() {
        let tab = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Shop", "Compras"])).firstMatch
        tap(tab)
        returnToVisibleAnchor(app.buttons["newComparison"], rootTitles: ["Shop", "Compras"])
    }
    private func openShoppingList() {
        // The caller requests this source through Shop. A restart may already
        // have restored a detail, so use the native Back controls to the root.
        shopRoot()
        tap(app.buttons["openPickupList"])
    }
    private func startAnotherPickupFromList() {
        let picker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8) && picker.isEnabled)
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17 && !picker.isHittable {
            // iOS 17 can report no hit point for this visible SwiftUI menu.
            let frame = picker.frame
            let navigation = app.navigationBars.firstMatch.frame
            let tabBar = app.tabBars.firstMatch.frame
            XCTAssertFalse(frame.isEmpty)
            XCTAssertTrue(app.frame.contains(frame) && frame.minY >= navigation.maxY && frame.maxY <= tabBar.minY)
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            tap(picker)
        }
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
    }
    private func back(to label: String) {
        returnToVisibleAnchor(app.buttons.matching(identifier: label).firstMatch)
    }
    private func returnToVisibleAnchor(_ target: XCUIElement, rootTitles: [String] = []) {
        for _ in 0..<8 {
            let activeBar = app.navigationBars.allElementsBoundByAccessibilityElement.last(where: { $0.exists && $0.isHittable })
            let back = activeBar.flatMap { bar -> XCUIElement? in
                // A tab reselect can remove Back between two accessibility queries. Choose
                // its identity and position from the same bar snapshot, then bind it by name.
                guard let snapshot = try? bar.snapshot() else { return nil }
                var pending = snapshot.children
                var buttons: [any XCUIElementSnapshot] = []
                while let child = pending.popLast() {
                    if child.elementType == .button, child.isEnabled, child.frame.intersects(snapshot.frame),
                       child.identifier != "settings", child.identifier != "dinner.sections",
                       !child.identifier.isEmpty || !child.label.isEmpty {
                        buttons.append(child)
                    }
                    pending.append(contentsOf: child.children)
                }
                // Older navigation bars can expose Back under its destination title.
                let candidate = buttons.first(where: { $0.identifier == "BackButton" }) ??
                    buttons.filter { $0.frame.midX < snapshot.frame.midX }.min { $0.frame.minX < $1.frame.minX }
                guard let candidate else { return nil }
                let source = app.navigationBars.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                    snapshot.identifier, snapshot.label)).firstMatch
                return source.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                    candidate.identifier, candidate.label)).firstMatch
            }
            if !rootTitles.isEmpty {
                let rootBar = app.navigationBars.matching(NSPredicate(format: "identifier IN %@ OR label IN %@", rootTitles, rootTitles)).firstMatch
                let rootTab = app.tabBars.buttons.matching(NSPredicate(format: "identifier IN %@ OR label IN %@", rootTitles, rootTitles)).firstMatch
                if back == nil && rootTab.exists && rootTab.isSelected && rootBar.exists && rootBar.isHittable &&
                    !rootBar.frame.isEmpty && rootBar.frame.intersects(app.frame) {
                    // A root's lazy links may be below large introductory text.
                    // A user-named detail can share the root title. Require
                    // the selected tab and no actionable Back control as well.
                    print("ROOT_ANCHOR_SCROLL root=\(rootBar.identifier)")
                    revealScrollableContent(target)
                    return
                }
            }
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
            // The transition may already have reached its destination. Inspect it again
            // instead of asking XCTest to act on a vanished control or its replacement.
            guard let back, back.exists, back.isHittable else { continue }
            back.tap()
            // A previous and next screen may share a title. Re-evaluate the
            // destination even if that screen keeps an identically named Back.
            _ = back.waitForNonExistence(timeout: 2)
        }
        XCTAssertTrue(target.exists && target.isHittable, "Root or destination is not visible: \(target)")
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func captureSystemScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension FreeJourneyUITests {
    func testInterruptedProductScanResumesAfterTerminationAndCanBeDiscarded() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.productBatch"))
        addTypedProduct("012345000058", using: app.textFields["productBatch.code"])
        reveal(app.buttons["productBatch.row.0"])
        app.terminate()
        launch(reset: false)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["productBatch.resume"])
        let row = app.buttons["productBatch.row.0"]
        reveal(row)
        XCTAssertTrue(row.label.contains("012345000058"), row.debugDescription)
        tap(app.navigationBars["Scan products"].buttons["Cancel"])
        tap(app.pantryToolButton("pantry.productBatch"))
        tap(app.buttons["productBatch.discardDraft"])
        XCTAssertFalse(row.exists)
        tap(app.navigationBars["Scan products"].buttons["Cancel"])
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot.")).count, 0)
    }

    func testStandingStockCheckStartsWithEmptyPantryAndAddsOneGrocery() {
        launch(reset: true)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.standingChecks"))
        let name = app.textFields["pantry.standing.name"]
        tap(name)
        name.typeText("Coffee")
        tap(app.buttons["Save stock check"])
        tap(app.buttons["pantry.standing.add"])
        XCTAssertTrue(app.buttons["pantry.standing.add"].waitForNonExistence(timeout: 12), app.debugDescription)
        app.terminate()
        launch(reset: false)
        tap(app.tabBars.buttons["Pantry"])
        tap(app.pantryToolButton("pantry.standingChecks"))
        XCTAssertFalse(app.buttons["pantry.standing.add"].exists)
        let result = element("pantry.standing.lastAnswer")
        reveal(result)
        openShoppingList()
        let groceries = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "ledgerCheck-", "Check Coffee"))
        reveal(groceries.firstMatch)
        XCTAssertEqual(groceries.count, 1)
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor struct SimulatorPhotosFixture {
    let app: XCUIApplication

    func systemPhotoPicker() throws -> XCUIElement {
        let identifiedGrid = app.scrollViews["photosView_content_scroll_view"]
        // iOS 17 presents an unlabelled grid beneath the native Photos navigation bar.
        let photosBar = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["Photos", "Fotos"])).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            identifiedGrid.exists || photosBar.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed, app.debugDescription)
        if identifiedGrid.exists { return identifiedGrid }
        return try XCTUnwrap(photosBar.exists ? photosBar : nil, "The system photo picker did not open.")
    }

    func cancelSelection() throws {
        let picker = try systemPhotoPicker()
        // The remote Photos sheet and our editor both expose Cancel. XCTest can
        // omit the remote button's hit point even while its frame is onscreen.
        let photosBar = app.navigationBars["Photos"]
        XCTAssertTrue(photosBar.waitForExistence(timeout: 10), app.debugDescription)
        let bar = try photosBar.snapshot()
        let cancel = try XCTUnwrap(bar.children.first { $0.elementType == .button && $0.label == "Cancel" })
        let frame = cancel.frame
        XCTAssertFalse(frame.isEmpty)
        XCTAssertTrue(bar.frame.contains(frame) && app.frame.contains(frame), app.debugDescription)
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX - app.frame.minX,
                                                                        dy: frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
    }

    func chooseNewestSourcePhoto(dismissPrivacyBanner: Bool = false) throws {
        // The system picker can group its thumbnails in one accessible grid.
        // Its snapshot still exposes each photo's label and actual tap target.
        func firstPhoto(in node: any XCUIElementSnapshot) -> CGRect? {
            if (node.elementType == .image || node.elementType == .cell),
               (node.label.hasPrefix("Photo,") || node.label.hasPrefix("Foto,")), !node.frame.isEmpty { return node.frame }
            for child in node.children {
                if let frame = firstPhoto(in: child) { return frame }
            }
            return nil
        }
        let picker = try systemPhotoPicker()
        if dismissPrivacyBanner {
            // At AX5 the native Photos introduction can hide every thumbnail.
            // iOS 27 exposes its title and close button as siblings in the
            // onboarding group. iOS 17 labels the enclosing banner itself.
            let banner: XCUIElement
            if picker.elementType == .scrollView {
                banner = picker.otherElements.matching(identifier: "PXGSingleViewContainerView_AX")
                    .containing(.image, identifier: "PickerOnboardingHeaderViewIcon").firstMatch
            } else {
                banner = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@",
                                                                 "Private Access to Photos", "Acceso privado")).firstMatch
            }
            let close = banner.buttons.matching(NSPredicate(format: "label IN %@", ["Close", "Cerrar"])).firstMatch
            if close.waitForExistence(timeout: 3), close.isHittable { close.tap() }
        }
        // On iOS 17 the Photos bar identifies the picker, but only its window has
        // both the thumbnail descendants and a screen-space frame.
        let grid = picker.elementType == .navigationBar
            ? app.windows.containing(.navigationBar, identifier: picker.identifier).firstMatch : picker
        for _ in 0..<2 {
            // The first-use privacy banner can move the grid after its images appear.
            // Sample the center in picker coordinates until it stays in place.
            var center: CGPoint?
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let view = try? grid.snapshot(), let photo = firstPhoto(in: view) else {
                    center = nil
                    return false
                }
                // A thumbnail can straddle the grid edge by a fraction of a point.
                // The actual center we tap must lie inside the visible picker.
                let screenCenter = CGPoint(x: photo.midX, y: photo.midY)
                guard view.frame.contains(screenCenter) else {
                    center = nil
                    return false
                }
                let point = CGPoint(x: screenCenter.x - view.frame.minX, y: screenCenter.y - view.frame.minY)
                defer { center = point }
                return center == point
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 60), .completed, app.debugDescription)
            let point = try XCTUnwrap(center)
            grid.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: point.x, dy: point.y)).tap()
            if picker.waitForNonExistence(timeout: 5) { return }
        }
        XCTFail("Photos remained open after selecting the newest image. " + app.debugDescription)
    }

    func saveSourcePhoto() {
        let add = app.buttons["Add sample receipt to simulator Photos"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        add.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        // Only dismiss this fixture's add-only Photos prompt. SpringBoard can
        // expose a hittable Allow button while its presentation is still animating.
        let purpose = "Add a synthetic receipt to this test simulator for the Photos picker check."
        let title = NSPredicate(format: "label CONTAINS[c] %@ AND (label CONTAINS[c] %@ OR label CONTAINS[c] %@)",
                                "Room in the Cart", "add photos and videos to your photo library", "add to your photos")
        let byTitle = springboard.alerts.matching(title).firstMatch
        let byPurpose = springboard.alerts.containing(.staticText, identifier: purpose).firstMatch
        if springboard.alerts.firstMatch.waitForExistence(timeout: 6) {
            let prompt = byTitle.exists ? byTitle : byPurpose
            if prompt.exists {
                let allow = prompt.buttons["Allow"].exists ? prompt.buttons["Allow"] : prompt.buttons["OK"]
                for attempt in 0..<2 {
                    guard prompt.exists else { break }
                    guard allow.wait(for: \.isHittable, toEqual: true, timeout: 3) else {
                        XCTFail("The simulator Photos permission button is unavailable. " + springboard.debugDescription)
                        return
                    }
                    allow.tap()
                    if prompt.waitForNonExistence(timeout: 3) { break }
                    if attempt == 1 {
                        XCTFail("The simulator Photos add-only prompt remained after Allow. " + springboard.debugDescription)
                        return
                    }
                }
            }
        }
        let saved = app.staticTexts["fixture.receipt.photoResult"]
        XCTAssertTrue(saved.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(saved.label, "Test photo saved")
    }
}
#endif
