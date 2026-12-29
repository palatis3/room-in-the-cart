#if DEBUG && targetEnvironment(simulator)
import Vision
import XCTest

/// Uses the normal empty local workspace and production pantry setup. No seeded
/// recipe or selected shop hides the no-shop composition requirement.
@MainActor final class TonightUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let state = XCTAttachment(string: app.debugDescription); state.lifetime = .keepAlways; add(state)
            let screen = XCTAttachment(screenshot: app.screenshot()); screen.lifetime = .keepAlways; add(screen)
        }
        app.terminate()
    }
    func testIncomingOriginalCanBeSavedAndFoundInEitherLanguageWithoutPantrySetup() throws {
        let id = "60FAD324-EDB2-472A-B387-829051D61C00"
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Dinners"].waitForExistence(timeout: 10))
        app.open(try XCTUnwrap(URL(string: "roominthecart-debug://dinner/d28")))
        let save = app.buttons["dinner.bookmark." + id]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertEqual(save.label, "Save to Bookmarked ideas")
        tap(save)
        XCTAssertTrue(app.staticTexts["Saved privately in Dinners → Bookmarked ideas."].waitForExistence(timeout: 8))
        tap(app.buttons["publicDinner.done"])
        app.terminate()

        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        tap(app.buttons["dinner.savedRecipes"])
        let saved = app.buttons["dinner.savedRecipe." + id]
        reveal(saved)
        XCTAssertTrue(saved.label.contains("Sándwiches de atún"))
        tap(app.navigationBars.buttons.element(boundBy: 0))
        tap(app.buttons["dinner.originalRecipes"])
        let search = app.textFields["publicDinner.search"]
        tap(search)
        search.typeText("Tuna sandwiches\n")
        tap(app.buttons["publicDinner.open.d28"])
        XCTAssertTrue(app.buttons["publicDinner.share.d28"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dinner.bookmark." + id].isSelected)
    }

    func testBookmarkOriginalBeforePantrySetupReopensInSpanish() {
        let bowl = "60FAD324-EDB2-472A-B387-829051D60100"
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.discoverMeals"])
        tap(app.buttons["dinner.bookmark." + bowl])
        XCTAssertTrue(app.staticTexts["Saved privately in Dinners → Bookmarked ideas."].waitForExistence(timeout: 8))

        app.terminate()
        app.launchArguments = ["--ui-testing", "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        tap(app.buttons["dinner.savedRecipes"])
        let original = app.buttons["dinner.savedRecipe." + bowl]
        reveal(original)
        XCTAssertTrue(original.label.contains("Tazones de arroz con frijoles y maíz"))
        tap(original)
        let step = app.descendants(matching: .any)["dinner.bookmark.step.0"]
        reveal(step)
        XCTAssertTrue(step.label.contains("Calienta el arroz cocido, los frijoles cocidos y los granos de maíz en un sartén."), step.label)
        tap(app.buttons["dinner.bookmark.plan"])
        XCTAssertTrue(app.buttons["dinner.handoff.startPickup"].waitForExistence(timeout: 5))
        tap(app.buttons["dinner.handoff.done"])
        XCTAssertTrue(app.buttons["dinner.bookmark." + bowl].exists)
    }

    func testFreshPantryOpensDinnerIdeasAndStepsWithoutSavingARecipe() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        let firstFood = app.buttons["pantry.setup.firstFood"]
        XCTAssertTrue(firstFood.waitForExistence(timeout: 8))
        let discover = app.buttons["pantry.discoverMeals"]
        let bowlID = "60FAD324-EDB2-472A-B387-829051D60100"
        let bowl = app.buttons["pantryMeals.idea." + bowlID]
        reveal(discover)
        capture("Dinner discovery on the first Pantry visit")
        tap(discover)
        reveal(bowl)
        XCTAssertTrue(bowl.label.contains("Rice bowls with beans and corn"), bowl.label)
        XCTAssertTrue(bowl.label.contains("Pantry not checked"), bowl.label)
        capture("First-visit dinner ideas with an unchecked pantry")
        tap(bowl)
        let step = app.descendants(matching: .any).matching(identifier: "pantryMeals.step.0").firstMatch
        reveal(step)
        XCTAssertTrue(step.label.localizedCaseInsensitiveContains("warm"), step.label)
        capture("Dinner instructions browsed from Pantry before setup")

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        let saveRecipe = app.buttons["dinner.saveFirstRecipe"]
        reveal(saveRecipe)
        XCTAssertEqual(saveRecipe.label, "Save a recipe")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.savedRecipe.")).firstMatch.exists)
        tap(app.pantryTab)
        tap(firstFood)
        let corn = "Corn kernels"
        let name = app.textFields["pantry.foodName"]
        tap(name)
        name.typeText(corn + "\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        // A blank amount records presence only. The shopper has not confirmed even half a cup.
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        tap(discover)
        tap(bowl)
        let cornID = "60FAD324-EDB2-472A-B387-829051D60103"
        tapVisibleRecipeControl(app.buttons["tonight.match." + cornID])
        tap(app.buttons[corn])
        let evidence = app.staticTexts["pantryMeals.evidence." + cornID]
        reveal(evidence)
        XCTAssertTrue(evidence.label.contains("Check the pantry amount"), evidence.label)
        let state = app.descendants(matching: .any).matching(identifier: "pantryMeals.state." + bowlID).firstMatch
        reveal(state)
        XCTAssertFalse(state.label.localizedCaseInsensitiveContains("ready"), state.label)
    }

    func testFreshBilingualSkilletAcrossPlacesAndIndependentRecipeMeasurements() {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace",
                "-AppleLanguages", spanish ? "(es-MX)" : "(en)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
            app.launch()
            tap(app.pantryTab)
            let foods = spanish ? ["Carne molida de res", "Chícharos congelados", "Elote en lata"]
                                : ["Ground beef", "Frozen peas", "Canned corn"]
            for (index, food) in foods.enumerated() {
                tap(app.buttons[index == 0 ? "pantry.setup.firstFood" : "pantry.add"])
                let name = app.textFields["pantry.foodName"]
                tap(name)
                name.typeText(food + "\n")
                XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
                app.choosePantryPlace(["fridge", "freezer", "cupboard"][index])
                tap(app.buttons["pantry.review"])
                let confirm = app.buttons["pantry.confirm"]
                tap(confirm)
                XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
            }
            let preview = app.buttons["pantry.discoverMeals"]
            let title = spanish ? "Carne molida de res con chícharos y elote" : "Ground beef with peas and corn"
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", title), object: preview)
            reveal(preview)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 12), .completed, preview.label)
            tap(app.buttons["pantry.locationFilter"])
            tap(app.buttons[spanish ? "Congelador" : "Freezer"])
            reveal(preview)
            XCTAssertTrue(preview.label.contains(title), preview.label)
            XCTAssertTrue(preview.label.contains(spanish ? "todos los lugares" : "all locations"), preview.label)
            tap(preview)
            let prefix = "60FAD324-EDB2-472A-B387-829051D604"
            let card = app.buttons["pantryMeals.idea." + prefix + "00"]
            reveal(card)
            for food in foods { XCTAssertTrue(card.label.contains(food), card.label) }
            XCTAssertFalse(app.buttons["pantryMeals.checkPossible"].exists)
            tap(card)
            let amount = app.textFields["pantryMeals.portionAmount"]
            for (line, measure) in [("03", "1/4"), ("01", "8")] {
                let check = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantryMeals.portion." + prefix + line + ".")).firstMatch
                // A partially exposed row can be reported as hittable even
                // with its activation point behind the planning action.
                let plan = app.buttons.matching(NSPredicate(format: "identifier IN %@",
                    ["pantryMeals.planByDate", "pantryMeals.plan"])).firstMatch
                reveal(check)
                if line == "03" {
                    // Check the viewport before scrolling the rest of the
                    // row into view. A safe-area overlay fails this assertion.
                    XCTAssertTrue(plan.waitForExistence(timeout: 5))
                    let list = app.collectionViews.containing(.button, identifier: check.identifier).firstMatch
                    XCTAssertTrue(list.exists)
                    XCTAssertLessThanOrEqual(list.frame.maxY, plan.frame.minY + 1)
                    let proof = XCTAttachment(screenshot: app.screenshot())
                    proof.name = spanish ? "Elote y plan" : "Corn and Plan"
                    proof.lifetime = .keepAlways
                    add(proof)
                }
                for _ in 0..<4 {
                    if !plan.exists || check.frame.maxY <= plan.frame.minY { break }
                    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.66))
                    start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.43)))
                }
                if plan.exists {
                    XCTAssertLessThanOrEqual(check.frame.maxY, plan.frame.minY)
                }
                XCTAssertTrue(check.isHittable)
                check.tap()
                let review = app.buttons["pantryMeals.portionReview"]
                XCTAssertTrue(review.waitForExistence(timeout: 8))
                XCTAssertFalse(review.isEnabled)
                let prompt = line == "03"
                    ? (spanish ? "Revisar la cantidad escurrida" : "Check the drained amount")
                    : (spanish ? "Revisar la presentación y la cantidad" : "Check the form and amount")
                XCTAssertTrue(app.staticTexts[prompt].exists)
                tap(amount)
                amount.typeText(measure)
                let keyboardReview = app.buttons["pantryMeals.portionKeyboardReview"]
                XCTAssertTrue(keyboardReview.waitForExistence(timeout: 5))
                let keyboard = app.keyboards.firstMatch
                let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    guard amount.exists, amount.isHittable, keyboard.exists, keyboardReview.isHittable else { return false }
                    return amount.frame.maxY <= keyboardReview.frame.minY &&
                        keyboardReview.frame.maxY <= keyboard.frame.minY + 1
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 8), .completed,
                               "The keyboard controls must leave the typed amount visible.")
                XCTAssertEqual(amount.value as? String, measure)
                keyboardReview.tap()
                tap(app.buttons["pantryMeals.portionConfirm"])
                XCTAssertTrue(amount.waitForNonExistence(timeout: 8))
                let corn = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@",
                    "pantryMeals.portion." + prefix + "03.")).firstMatch
                reveal(corn)
                XCTAssertTrue(corn.label.contains(spanish ? "faltan ¼ de taza" : "¼ cup short"), corn.label)
            }
            XCTAssertFalse(app.buttons["pantryMeals.plan"].exists)
            app.terminate()
        }
    }

    func testWholeKitchenReviewsAllNamesAndMakesNewIdeasWithoutNetwork() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--preview-whole-pantry",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        addMeasuredPantryFood("Cooked rice", amount: "2", unitLabel: "cups")
        addMeasuredPantryFood("Cooked beans", amount: "1", unitLabel: "cups")
        tap(app.buttons["pantry.discoverMeals"])
        let open = app.buttons["pantryIdeas.choose"]
        tap(open)
        let first = app.switches["wholePantry.food.0"]
        let send = app.buttons["wholePantry.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["wholePantry.idea.0"].exists)
        tap(first, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertFalse(send.isEnabled)
        tap(app.buttons["Cancel"])
        tap(open)
        tap(send)
        let idea = app.buttons["wholePantry.idea.0"]
        XCTAssertTrue(idea.waitForExistence(timeout: 5))
        tap(idea)
        let save = app.buttons["wholePantry.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isEnabled, "An idea may be saved without making up amounts.")
        XCTAssertTrue(app.staticTexts["Time to save"].waitForExistence(timeout: 5))
        let amount = app.textFields["wholePantry.amount.0"]
        tap(amount)
        amount.typeText("2")
        XCTAssertTrue(save.isEnabled)
        tap(save)
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        tap(app.navigationBars.buttons["Done"].firstMatch)
        tap(app.buttons["wholePantry.back"])
        XCTAssertTrue(open.waitForExistence(timeout: 5))
    }

    func testOptionalDinnerRankingIsExplicitAndPreservesLocalChoicesWithoutNetwork() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--preview-pantry-ideas",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        addMeasuredPantryFood("Cooked rice", amount: "2", unitLabel: "cups")
        addMeasuredPantryFood("Cooked beans", amount: "1", unitLabel: "cups")
        tap(app.buttons["pantry.discoverMeals"])
        let open = app.buttons["pantryIdeas.choose"]
        tap(open)
        let rice = app.switches["pantryIdeas.select.cooked_rice"]
        let beans = app.switches["pantryIdeas.select.cooked_beans"]
        let review = app.buttons["pantryIdeas.review"]
        reveal(review)
        XCTAssertFalse(review.isEnabled)
        tap(rice, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertFalse(review.isEnabled)
        tap(beans, at: CGVector(dx: 0.92, dy: 0.5))
        tap(review)
        XCTAssertFalse(app.buttons["pantryIdeas.result.d01"].exists)
        let run = app.buttons["pantryIdeas.send"]
        XCTAssertEqual(run.label, "Run local example")
        tap(app.buttons["Cancel"])
        tap(open)
        reveal(review)
        XCTAssertFalse(review.isEnabled)
        tap(rice, at: CGVector(dx: 0.92, dy: 0.5))
        tap(beans, at: CGVector(dx: 0.92, dy: 0.5))
        tap(review)
        tap(run)
        tap(app.buttons["pantryIdeas.result.d01"])
        let firstStep = app.descendants(matching: .any).matching(identifier: "pantryMeals.step.0").firstMatch
        reveal(firstStep)
        XCTAssertTrue(firstStep.label.localizedCaseInsensitiveContains("warm"), firstStep.label)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--preview-pantry-ideas" || $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.discoverMeals"])
        let card = app.buttons["pantryMeals.idea.60FAD324-EDB2-472A-B387-829051D60100"]
        reveal(card)
        XCTAssertFalse(open.exists)
    }

    func testQuickDinnerChecksOneCountAndOpensCookingWithoutAShoppingList() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        for (food, amount) in [("Cooked rice", "2"), ("Cooked beans", ""), ("Corn kernels", "1/2")] {
            addMeasuredPantryFood(food, amount: amount, unitLabel: "cups")
        }
        tap(app.tabBars.buttons["Dinners"])
        let shortcut = app.buttons["tonight.quickDinner"]
        tap(shortcut)
        tap(app.buttons["quickDinner.keep"])
        tap(shortcut)
        let bowl = "60FAD324-EDB2-472A-B387-829051D60100"
        tap(app.buttons["quickDinner.confirm." + bowl])
        let question = app.buttons["quickDinner.count"]
        reveal(question)
        XCTAssertTrue(question.label.contains("Cooked beans"))
        let start = app.buttons["quickDinner.start." + bowl]
        XCTAssertFalse(start.exists)
        capture("One count before the quick dinner")
        tap(question)
        tap(app.buttons["pantryMeals.measuredRequirement"])
        tap(app.buttons["pantry.confirm"])
        reveal(start)
        capture("No shop dinner ready to cook")
        tap(start)
        let step = app.staticTexts["cooking.instruction"]
        XCTAssertTrue(step.waitForExistence(timeout: 10))
        XCTAssertTrue(step.label.localizedCaseInsensitiveContains("warm"))
        XCTAssertFalse(app.buttons["dinner.handoff.startPickup"].exists)
    }

    func testRecountUnknownBeansFromDinnerAndReviewQuarterCupInEnglish() {
        recountUnknownBeans(spanish: false)
    }

    func testRecountUnknownBeansFromDinnerAndReviewQuarterCupInSpanish() {
        recountUnknownBeans(spanish: true)
    }

    private func confirmVisibleEquipment() {
        let equipment = app.buttons["pantryMeals.confirmEquipment"]
        tapVisibleRecipeControl(equipment)
        XCTAssertTrue(equipment.waitForNonExistence(timeout: 8))
    }

    private func tapVisibleRecipeControl(_ control: XCUIElement) {
        // A partially obscured row behind the pinned planning button can report a hit point.
        // Bring the whole control into the recipe before tapping its center.
        let plan = app.buttons.matching(NSPredicate(format: "identifier IN %@",
            ["pantryMeals.plan", "pantryMeals.planByDate"])).firstMatch
        for _ in 0..<16 {
            let top = app.navigationBars.firstMatch.frame.maxY
            let bottom = plan.exists && plan.isHittable ? plan.frame.minY : app.tabBars.firstMatch.frame.minY
            let visible = CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: bottom - top)
            if control.exists && control.isHittable && visible.contains(control.frame) {
                control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            let upward = !control.exists || control.frame.midY > visible.midY
            app.scrollForm(in: visible, upward: upward, besideFields: true)
        }
        XCTFail("Could not bring the recipe control fully above the planning action or tab bar.")
    }

    private func recountUnknownBeans(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es-MX)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        let cups = spanish ? "tazas" : "cups"
        addMeasuredPantryFood(spanish ? "Arroz cocido" : "Cooked rice", amount: "2", unitLabel: cups)
        addMeasuredPantryFood(spanish ? "Frijoles cocidos" : "Cooked beans", amount: "", unitLabel: cups)
        addMeasuredPantryFood(spanish ? "Granos de elote" : "Corn kernels", amount: "1/2", unitLabel: cups)
        tap(app.buttons["pantry.discoverMeals"])
        let bowl = "60FAD324-EDB2-472A-B387-829051D60100"
        tap(app.buttons["pantryMeals.idea." + bowl])
        tap(app.buttons["pantryMeals.confirmMatches"])
        confirmVisibleEquipment()
        // iOS 17 may expose the recipe title as the first navigation button.
        let back = app.navigationBars.buttons.matching(NSPredicate(format: "identifier == %@ OR label IN %@",
            "BackButton", spanish ? ["¿Qué puedo preparar?", "Atrás"] : ["What can I make?", "Back"])).firstMatch
        tap(back)
        let card = app.buttons["pantryMeals.idea." + bowl]
        reveal(card)
        XCTAssertTrue(card.label.contains(spanish ? "1 taza" : "1 cup"), card.label)
        XCTAssertTrue(card.label.contains(spanish ? "2 porciones" : "2 servings"), card.label)
        XCTAssertTrue(card.label.localizedCaseInsensitiveContains(spanish ? "frijoles" : "beans"), card.label)
        let check = app.buttons["pantryMeals.cardRecount." + bowl]
        tap(check)
        tap(app.buttons[spanish ? "Todavía no lo sé" : "I’m not sure yet"])
        tap(card)
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantryMeals.recount.")).firstMatch)
        tap(app.buttons["pantryMeals.differentAmount"])
        let amount = app.textFields["pantry.amount"]
        tap(amount, at: CGVector(dx: 0.5, dy: 0.72))
        amount.typeText("3/4\n")
        tap(app.buttons["pantry.review"])
        let preview = app.staticTexts["pantryMeals.recountPreview"]
        reveal(preview)
        XCTAssertTrue(preview.label.contains("¼"), preview.label)
        tap(app.buttons["pantry.cancelReview"])
        tap(app.buttons[spanish ? "Cancelar" : "Cancel"])
        let previous = app.descendants(matching: .any).matching(identifier: "pantryMeals.previousCount").firstMatch
        reveal(previous)
        let recorded = [previous.label, previous.value as? String ?? ""].joined(separator: " ")
        XCTAssertTrue(recorded.localizedCaseInsensitiveContains(spanish ? "Cantidad desconocida" : "Amount unknown"), recorded)
        tap(app.buttons["pantryMeals.differentAmount"])
        tap(amount, at: CGVector(dx: 0.5, dy: 0.72))
        XCTAssertFalse((amount.value as? String)?.contains("3/4") == true, "Cancelled review must leave this batch unmeasured.")
        amount.typeText("3/4\n")
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let state = app.descendants(matching: .any).matching(identifier: "pantryMeals.state." + bowl).firstMatch
        let short = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS[c] %@", "¼", spanish ? "frijoles" : "beans")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: short, object: state)], timeout: 15), .completed)
        tap(back)
        reveal(card)
        XCTAssertTrue(card.label.contains("¼") && card.label.contains("¾"), card.label)
        XCTAssertTrue(card.label.contains(spanish ? "1 taza" : "1 cup"), card.label)
        tap(card)
        let title = app.staticTexts["pantryMeals.detail." + bowl]
        reveal(title)
        if spanish && app.frame.width <= 440 {
            XCTAssertGreaterThan(title.frame.height, 43, "The full Spanish dish title needs two lines at this width.")
        }
        let covered = app.staticTexts["pantryMeals.covered"]
        XCTAssertTrue(covered.label.contains(spanish ? "2 tazas de" : "2 cups of"), covered.label)
        XCTAssertTrue(covered.label.contains(spanish ? "½ de taza de" : "½ cup of"), covered.label)
        let shop = app.buttons["pantryMeals.reviewShortfall"]
        reveal(shop)
        capture(spanish ? "Frijoles medidos — falta un cuarto de taza" : "Measured beans — one quarter cup short")
        tap(shop)
        XCTAssertTrue(app.buttons["dinner.handoff.startPickup"].exists || app.buttons["dinner.handoff.confirm"].exists ||
                      app.buttons["dinner.handoff.pickup"].waitForExistence(timeout: 5))
    }

    func testCatalogDinnerAddsOnlyMeasuredCornShortfallAndKeepsFreeRecipeSlot() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        app.completePantrySetupOnShelf()
        for (food, amount) in [("Cooked rice", "2"), ("Cooked beans", "1"), ("Corn kernels", "1/4")] {
            addMeasuredPantryFood(food, amount: amount, unitLabel: "cups")
        }

        tap(app.tabBars.buttons["Shop"])
        let grocery = app.descendants(matching: .any).matching(identifier: "quickGrocery.name").firstMatch
        tap(grocery)
        grocery.typeText("Coffee")
        tap(app.buttons["quickGrocery.add"])
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.pantryTab)
        tap(app.buttons["pantry.discoverMeals"])
        let bowlID = "60FAD324-EDB2-472A-B387-829051D60100"
        let cornID = "60FAD324-EDB2-472A-B387-829051D60103"
        let bowlCard = app.buttons["pantryMeals.idea." + bowlID]
        tap(bowlCard)
        tap(app.buttons["pantryMeals.confirmMatches"])
        tap(app.navigationBars.buttons.firstMatch)
        reveal(bowlCard)
        XCTAssertTrue(bowlCard.label.localizedCaseInsensitiveContains("Stovetop"), bowlCard.label)
        XCTAssertTrue(bowlCard.label.contains("¼") && bowlCard.label.localizedCaseInsensitiveContains("Corn kernels"), bowlCard.label)
        tap(bowlCard)
        let equipment = app.buttons["pantryMeals.confirmEquipment"]
        XCTAssertTrue(equipment.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "Answer the equipment question from the recipe summary without scrolling.")
        XCTAssertTrue((equipment.value as? String ?? "").localizedCaseInsensitiveContains("Stovetop"))
        capture("Rice bowls — answer the stovetop check beside the pantry summary")
        equipment.tap()
        let state = app.descendants(matching: .any).matching(identifier: "pantryMeals.state." + bowlID).firstMatch
        let visible = NSPredicate(format: "exists == true AND hittable == true")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: state)], timeout: 8), .completed)
        XCTAssertTrue(state.label.contains("Still needed: ¼ cup") && state.label.contains("Corn kernels"), state.label)
        let shoppingAction = app.buttons["pantryMeals.reviewShortfall"]
        reveal(shoppingAction)
        XCTAssertEqual(shoppingAction.label, "Review missing amount for shopping")
        capture("Rice bowls — measured shortage from a three-food pantry")
        tapVisibleRecipeControl(app.buttons["pantryMeals.shortfall." + cornID])

        let amount = app.descendants(matching: .any).matching(identifier: "dinner.handoff.amount." + cornID).firstMatch
        reveal(amount)
        XCTAssertTrue(amount.label.contains("Needed for this recipe · ¼ cup"), amount.label)
        let confirm = app.buttons["dinner.handoff.confirm"]
        reveal(confirm)
        XCTAssertTrue(confirm.label.hasPrefix("Add ¼ cup of Corn kernels to "), confirm.label)
        capture("Reviewed shopping addition from a bundled pantry dinner")
        tap(confirm)
        let saved = app.descendants(matching: .any).matching(identifier: "dinner.handoff.saved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        reveal(amount)
        XCTAssertTrue(amount.label.contains("Added ¼ cup of Corn kernels to "), amount.label)
        capture("Saved shopping receipt — one quarter cup of corn")
        tap(app.buttons["dinner.handoff.done"])
        let savedRow = app.buttons["pantryMeals.shortfall." + cornID]
        reveal(savedRow)
        XCTAssertEqual(savedRow.label, "View what you added")
        capture("Recipe ingredient reopens its shopping record")
        tapVisibleRecipeControl(savedRow)
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertFalse(confirm.exists)
        XCTAssertTrue(app.buttons["dinner.handoff.undoAddition"].exists)

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        let inspect = app.fullListGrocery(labeled: "Inspect Corn kernels")
        reveal(inspect)
        let cornRows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "ledgerInspect-", "Inspect Corn kernels"))
        XCTAssertEqual(cornRows.count, 1)
        let savedAmount = inspect.value as? String ?? ""
        XCTAssertTrue(savedAmount.contains("1/4") && savedAmount.localizedCaseInsensitiveContains("cup"), savedAmount)
        XCTAssertTrue(app.fullListCheck(labeled: "Check Coffee").exists)
        XCTAssertFalse(app.fullListCheck(labeled: "Check Cooked rice").exists)
        XCTAssertFalse(app.fullListCheck(labeled: "Check Cooked beans").exists)
        tap(app.tabBars.buttons["Dinners"])
        let saveRecipe = app.buttons["dinner.saveFirstRecipe"]
        reveal(saveRecipe)
        XCTAssertEqual(saveRecipe.label, "Save a recipe")

        // Reopen the persisted receipt through the recipe whose shortage was added.
        tap(app.pantryTab)
        tap(app.buttons["pantry.discoverMeals"])
        tap(bowlCard)
        tap(app.buttons["pantryMeals.confirmMatches"])
        confirmVisibleEquipment()
        reveal(shoppingAction)
        XCTAssertEqual(shoppingAction.label, "View what you added")
        capture("Recipe reopens the recorded addition after relaunch")
        tap(shoppingAction)
        reveal(amount)
        XCTAssertTrue(amount.label.contains("Added ¼ cup of Corn kernels to "), amount.label)
        let undo = app.buttons["dinner.handoff.undoAddition"]
        tap(undo)
        let undone = NSPredicate(format: "label CONTAINS %@", "Addition undone")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: undone, object: saved)], timeout: 10), .completed)
        XCTAssertFalse(undo.exists)
        XCTAssertTrue(amount.label.hasPrefix("Removed ¼ cup of Corn kernels from "), amount.label)
        tap(app.buttons["dinner.handoff.openList"])
        let coffee = app.fullListCheck(labeled: "Check Coffee")
        reveal(coffee)
        XCTAssertEqual(cornRows.count, 0)

        app.terminate()
        app.launch()
        tap(app.tabBars.buttons["Shop"])
        // Shop restores the already-open list selected before the second relaunch.
        let restoredList = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(restoredList.waitForExistence(timeout: 8))
        XCTAssertEqual(restoredList.label, "Shopping list")
        reveal(coffee)
        XCTAssertEqual(cornRows.count, 0)
    }

    func testNewManualRecipeWarnsBeforeDiscardAndKeepsTheEnteredFields() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        let open = app.buttons["dinner.saveFirstRecipe"]
        let editor = app.navigationBars["Enter a recipe"]
        let cancel = editor.buttons["tonight.recipe.cancel"]
        XCTAssertTrue(open.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["dinner.pasteRecipe"].exists)
        let dinnersBar = app.navigationBars["Dinners"].frame
        let outsidePoint = CGPoint(x: dinnersBar.midX, y: dinnersBar.midY)
        tap(open)
        let write = app.buttons["Write a recipe"]
        let paste = app.buttons["Paste ingredients and steps"]
        XCTAssertTrue(write.waitForExistence(timeout: 5))
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        let cancelSource = app.buttons["Cancel"]
        if cancelSource.exists && cancelSource.isHittable {
            cancelSource.tap()
        } else {
            // On the anchored presentation, UIKit exposes a backdrop behind
            // the chooser. Tap it at the Dinners title without hitting a choice.
            let backdrop = app.otherElements["PopoverDismissRegion"]
            let popover = app.popovers.firstMatch
            guard backdrop.exists, popover.exists else {
                return XCTFail("Expected the recipe source chooser to offer Cancel or an outside dismissal area.\n\(app.debugDescription)")
            }
            let backdropFrame = backdrop.frame
            let popoverFrame = popover.frame
            let writeFrame = write.frame, pasteFrame = paste.frame
            guard !dinnersBar.isEmpty, !writeFrame.isEmpty, !pasteFrame.isEmpty,
                  popoverFrame.contains(writeFrame.union(pasteFrame)), backdropFrame.contains(outsidePoint),
                  !popoverFrame.contains(outsidePoint), !open.frame.contains(outsidePoint) else {
                return XCTFail("Expected the Dinners title bar to be outside the recipe source chooser.\n\(app.debugDescription)")
            }
            backdrop.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: outsidePoint.x - backdropFrame.minX, dy: outsidePoint.y - backdropFrame.minY)).tap()
        }
        XCTAssertTrue(write.waitForNonExistence(timeout: 5))
        XCTAssertTrue(paste.waitForNonExistence(timeout: 5))
        XCTAssertFalse(editor.exists)
        XCTAssertFalse(app.navigationBars["Paste a recipe"].exists)
        XCTAssertTrue(open.isHittable)
        openDinnerRecipeSource()
        let notice = app.staticTexts["tonight.recipe.saveNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 8))
        XCTAssertTrue(notice.label.contains("restarting the app clears unsaved entries"))
        tap(cancel)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))

        openDinnerRecipeSource()
        let servings = app.textFields["tonight.recipe.servings"]
        let ingredient = app.textFields["tonight.recipe.ingredient"]
        fill(servings, "2")
        fill(ingredient, "Bread")
        let start = editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        start.press(forDuration: 0.1, thenDragTo: end)
        XCTAssertTrue(cancel.isHittable, "The sheet must remain open after a dismissal gesture.")

        tap(cancel)
        let alert = app.alerts["Discard this unsaved recipe?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["Keep editing"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        reveal(servings)
        XCTAssertEqual(servings.value as? String, "2")
        reveal(ingredient)
        XCTAssertEqual(ingredient.value as? String, "Bread")
        tap(cancel)
        alert.buttons["Discard recipe"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
        openDinnerRecipeSource()
        XCTAssertTrue(servings.waitForExistence(timeout: 8))
        // XCTest can expose the visible example as the value of an empty field.
        let reopenedServings = servings.value as? String ?? ""
        XCTAssertTrue(reopenedServings.isEmpty || reopenedServings == "e.g. 2",
                      "Discarding the draft must clear the entered servings, found \(reopenedServings)")
        reveal(ingredient)
        XCTAssertEqual(ingredient.value as? String ?? "", "")
        tap(cancel)
        XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
    }

    func testThreePrivateFavoritesSurviveRestartAndFourthRequiresChoosingWhichToSwitch() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        let titles = ["Rice bowls", "Quick toast", "Bean tacos"]
        for title in titles + ["Soup"] {
            openDinnerRecipeSource()
            fill(app.textFields["tonight.recipe.title"], title)
            fill(app.textFields["tonight.recipe.servings"], "2")
            fill(app.textFields["tonight.recipe.ingredient"], "Tomatoes")
            fill(app.textFields["Amount (required)"], "1")
            tap(app.buttons["tonight.recipe.review"])
            let save = app.buttons["tonight.recipe.save"]
            if title == "Soup" {
                reveal(app.descendants(matching: .any)["dinner.favorite.replace"])
                XCTAssertFalse(save.isEnabled)
                capture("Choose which of three favorites to replace")
            } else {
                tap(save)
                tap(app.buttons["tonight.recipe.done"])
            }
        }
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        for title in titles {
            let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "dinner.savedRecipe.", title)).firstMatch
            reveal(edit)
        }
        XCTAssertEqual(app.buttons["dinner.saveFirstRecipe"].label, "Switch a favorite")
    }

    func testDinnersCanSaveAndReopenRecipeBeforeStartingPickupOrPantry() throws {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeSource()
        fill(app.textFields["tonight.recipe.title"], "Corn and beans")
        fill(app.textFields["tonight.recipe.servings"], "2")
        fill(app.textFields["tonight.recipe.minutes"], "10")
        fill(app.textFields["tonight.recipe.ingredient"], "Corn")
        let cornSwitches = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
            "tonight.recipe.manual.", "Corn"))
        XCTAssertEqual(cornSwitches.count, 1)
        let corn = cornSwitches.firstMatch
        tap(corn, at: CGVector(dx: 0.15, dy: 0.5))
        XCTAssertEqual(corn.value as? String, "1", "Tapping the words must select the unmeasured option.")
        tap(corn, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertEqual(corn.value as? String, "0", "The native thumb must switch it off once.")
        let amount = app.textFields["Amount (required)"]
        XCTAssertTrue(amount.exists)
        tap(app.buttons["tonight.recipe.review"])
        let error = app.staticTexts["tonight.recipe.amountError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertEqual(error.label, "Enter an amount greater than zero for Corn.")
        XCTAssertTrue(amount.isHittable)
        amount.typeText("1")  // Validation focuses the ingredient needing correction.
        dismissRecipeKeyboard()
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        let correctedAmount = XCTAttachment(screenshot: app.screenshot())
        correctedAmount.name = "Corrected recipe ingredient with a persistent amount label"
        correctedAmount.lifetime = .keepAlways
        add(correctedAmount)
        tap(app.buttons["tonight.recipe.review"])
        let time = app.descendants(matching: .any).matching(identifier: "tonight.recipe.reviewedMinutes").firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        XCTAssertTrue([time.label, time.value as? String ?? ""].joined(separator: " ").contains("10"))
        tap(app.buttons["tonight.recipe.save"])
        XCTAssertTrue(app.descendants(matching: .any)["tonight.recipe.saved"].waitForExistence(timeout: 8))
        tap(app.buttons["tonight.recipe.done"])
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.savedRecipe.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertEqual(saved.label, "Edit saved recipe, Corn and beans")
        tap(saved)
        XCTAssertEqual(app.textFields["tonight.recipe.title"].value as? String, "Corn and beans")
        tap(app.buttons["Cancel"])
        XCTAssertTrue(saved.waitForExistence(timeout: 8))

        // Editing only a previously saved measure must count as an unsaved change.
        tap(saved)
        tap(amount)
        amount.typeText(XCUIKeyboardKey.delete.rawValue + "3")
        dismissRecipeKeyboard()
        let cancelEdit = app.buttons["tonight.recipe.cancel"]
        let editBar = app.navigationBars["Edit recipe"]
        let drag = editBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        drag.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(cancelEdit.isHittable)
        tap(cancelEdit)
        let discard = app.alerts["Discard changes to this recipe?"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.buttons["Keep editing"].tap()
        XCTAssertTrue(discard.waitForNonExistence(timeout: 5))
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "3")
        tap(cancelEdit)
        discard.buttons["Discard changes"].tap()
        tap(saved)
        reveal(amount)
        XCTAssertEqual(amount.value as? String, "1")
        tap(cancelEdit)
        XCTAssertEqual(app.buttons["dinner.saveFirstRecipe"].label, "Add another favorite")
        XCTAssertTrue(saved.exists)
        verifyNoPickupAfterRecipeReview()
        let cook = app.buttons["cooking.openReusableDinner"]
        revealInList(cook, towardEnd: false)
        tap(cook)
        revealInList(app.buttons["cooking.start"])
        XCTAssertTrue(app.buttons["cooking.start"].isHittable)
        XCTAssertFalse(app.textFields["tonight.recipe.title"].exists)
    }

    func testPastedRecipePricesWholePacksAndCreatesListBeforeSavingFavorite() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeSource("Paste ingredients and steps")
        let sourceField = app.textViews["dinner.recipe.sourceText"]
        let ingredients = "Rice bowls\nServes 2\nIngredients\n3 cups rice\n2 eggs"
        tap(sourceField)
        sourceField.typeText(ingredients)
        app.finishKeyboardEntry(sourceField, expected: ingredients, doneID: "tonight.recipe.keyboardDone")
        tap(app.buttons["dinner.recipe.reviewPaste"])
        let pack = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recipeShopping.pack.")).firstMatch
        reveal(pack)
        capture("Recipe ingredient and pack review")
        let toggleEggs = app.buttons["Skip eggs"]
        tap(toggleEggs)
        let addGroceries = app.buttons["recipeShopping.add"]
        reveal(addGroceries)
        XCTAssertEqual(addGroceries.label, "Create “Rice bowls” with 1 item")
        capture("One ingredient selected for shopping")
        tap(app.buttons["Include eggs"])
        tap(pack)
        let size = app.textFields["recipeShopping.packSize"]
        XCTAssertTrue(size.waitForExistence(timeout: 6))
        capture("Price one pack")
        tap(size)
        size.typeText("2")
        let price = app.textFields["recipeShopping.packPrice"]
        tap(price)
        price.typeText("3")
        tap(app.buttons["recipeShopping.usePrice"])
        let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "6.00")).firstMatch
        reveal(total)
        XCTAssertTrue(total.exists)
        XCTAssertTrue(app.staticTexts["Items without a price are excluded."].exists)
        reveal(addGroceries)
        XCTAssertEqual(addGroceries.label, "Create “Rice bowls” with 2 items")
        capture("Recipe cost with unknown price")
        tap(addGroceries)
        let openList = app.buttons["recipeShopping.openList"]
        XCTAssertTrue(openList.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["recipeShopping.add"].exists)
        let saveFavorite = app.buttons["tonight.recipe.save"]
        reveal(saveFavorite)
        XCTAssertTrue(saveFavorite.exists && saveFavorite.isEnabled)
        capture("Recipe can still be saved after adding groceries")
        tap(openList)
        for name in ["rice", "eggs"] {
            let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@", "ledgerInspect-", name)).firstMatch
            reveal(item)
            XCTAssertTrue(item.exists, app.debugDescription)
        }
        capture("Missing recipe ingredients on the shopping list")
        tap(app.navigationBars.buttons.firstMatch)
        tap(saveFavorite)
        XCTAssertTrue(app.descendants(matching: .any)["tonight.recipe.saved"].waitForExistence(timeout: 8))
        capture("Saved recipe after returning from the grocery list")
        tap(app.buttons["tonight.recipe.done"])
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        tap(app.buttons["ledger.reuseList"])
        tap(app.buttons["Favorite dinners"])
        let favorite = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                       "dinner.favorite.shop.", "Rice bowls")).firstMatch
        reveal(favorite)
        capture("Favorite dinners from Shop")
        tap(favorite)
        XCTAssertTrue(app.navigationBars["Missing ingredients"].waitForExistence(timeout: 8))
        reveal(app.descendants(matching: .any)["recipeShopping.servings"].firstMatch)
        let status = app.descendants(matching: .any).matching(identifier: "recipeShopping.nothingToAdd")
        reveal(status.firstMatch)
        XCTAssertEqual(status.count, 1)
        XCTAssertEqual(status.firstMatch.label, "Nothing to add for these servings.")
        XCTAssertFalse(app.buttons["recipeShopping.add"].exists)
        capture("Check a favorite before shopping")
    }

    func testPastedBreadRecipeTimerCanReturnToFirstStepWithoutRestarting() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        openDinnerRecipeSource("Pegar ingredientes y pasos")
        fill(app.textViews["dinner.recipe.sourceText"], [
            "Pan con huevo", "Rinde 1 porción", "Ingredientes", "1 rebanada de pan integral", "1 huevo",
            "Preparación", "Tuesta el pan.", "Sirve el huevo."
        ].joined(separator: "\n"))
        tap(app.buttons["dinner.recipe.reviewPaste"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["tonight.recipe.done"])
        tap(app.buttons["cooking.openReusableDinner"])
        let instruction = app.staticTexts["cooking.instruction"]
        XCTAssertEqual(instruction.label, "Tuesta el pan.")
        tap(app.buttons["cooking.start"])
        // A sliver of this row can remain hittable under the navigation bar
        // after scrolling to the timer. Bring its center into the visible list.
        let next = app.buttons["Paso siguiente"]
        revealInList(next, towardEnd: false)
        XCTAssertTrue(next.isHittable, app.debugDescription)
        next.tap()
        XCTAssertEqual(instruction.label, "Sirve el huevo.")
        tap(app.buttons["cooking.timersShortcut"])
        tap(app.buttons["cooking.overview.read.0"])
        tap(app.buttons["cooking.overview.returnToStep"])
        XCTAssertTrue(instruction.waitForExistence(timeout: 8))
        XCTAssertEqual(instruction.label, "Tuesta el pan.")
        XCTAssertEqual(app.buttons["cooking.timersShortcut"].value as? String, "1")
    }

    func testSpanishDinnerEntryShowsEntireActionAtAccessibilityLarge() throws {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        let addRecipe = app.buttons["dinner.saveFirstRecipe"]
        reveal(addRecipe)
        // A sliver above the tab bar counts as hittable. OCR needs the entire action in view.
        let window = app.windows.firstMatch.frame
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = app.tabBars.firstMatch.frame.minY
        let visible = CGRect(x: window.minX, y: top, width: window.width, height: bottom - top)
        for _ in 0..<6 {
            if visible.contains(addRecipe.frame) { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let offset = addRecipe.frame.midY < visible.midY ? visible.height * 0.24 : -visible.height * 0.24
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: offset)),
                        withVelocity: .slow, thenHoldForDuration: 0)
        }
        XCTAssertTrue(visible.contains(addRecipe.frame), "Show the whole recipe shortcut before reading it.")
        let shot = addRecipe.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "Guardar una receta at accessibility large"
        attachment.lifetime = .keepAlways
        add(attachment)
        let text = VNRecognizeTextRequest()
        text.recognitionLanguages = ["es-ES"]
        text.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: XCTUnwrap(shot.image.cgImage)).perform([text])
        let wording = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string.lowercased() }
            .joined().filter(\.isLetter)
        XCTAssertTrue(wording.contains("guardarunareceta"), wording)
    }

    func testSpanishLargeTypeKeyboardAdvancesFromTitleThroughIngredientAmount() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        openDinnerRecipeSource("Escribir una receta")
        XCTAssertTrue(app.navigationBars["Escribir una receta"].waitForExistence(timeout: 5))
        // The caption occupies the upper portion of the field’s advertised
        // accessibility frame on the small device at this text size.
        tap(app.textFields["tonight.recipe.title"], at: CGVector(dx: 0.22, dy: 0.22))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        app.typeText("Sopa")
        let next = app.buttons["tonight.recipe.keyboardNext"]
        for value in ["8", "10", "Limón", "1"] {
            tap(next)
            app.typeText(value)
        }
        dismissRecipeKeyboard()
        tap(app.buttons["tonight.recipe.review"])
        let minutes = app.descendants(matching: .any).matching(identifier: "tonight.recipe.reviewedMinutes").firstMatch
        let reviewedTitle = app.buttons["tonight.recipe.review.title"]
        XCTAssertTrue(reviewedTitle.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(reviewedTitle.label.contains("Sopa"))
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        XCTAssertTrue([minutes.label, minutes.value as? String ?? ""].joined(separator: " ").contains("10"))
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Limón", "1")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let servings = app.buttons["tonight.recipe.review.servings"]
        tap(servings)
        let field = app.textFields["tonight.recipe.servings"]
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "8")
        XCTAssertGreaterThan(field.frame.midY, app.navigationBars.firstMatch.frame.maxY)
        app.typeText(XCUIKeyboardKey.delete.rawValue + "2")
        XCTAssertEqual(field.value as? String, "2")
        tap(app.buttons["tonight.recipe.reviewChanges"])
        XCTAssertTrue(servings.waitForExistence(timeout: 5))
        XCTAssertTrue(servings.label.contains("2"))
        XCTAssertTrue(minutes.label.contains("10"))
        XCTAssertTrue(row.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Spanish accessibility-sized recipe facts after keyboard entry"
        shot.lifetime = .keepAlways
        add(shot)
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["tonight.recipe.done"])
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        let saved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.savedRecipe.")).firstMatch
        tap(saved)
        XCTAssertTrue(app.navigationBars["Editar receta"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "2")
        XCTAssertEqual(app.textFields["tonight.recipe.title"].value as? String, "Sopa")
    }

    func testJustPlannedDinnerKeepsAllocationReviewWhenMissingListAmountsAreSaved() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
        app.launch()
        tap(app.tabBars.buttons["Shop"])
        for name in ["Milk", "Oats"] {
            let grocery = app.descendants(matching: .any).matching(identifier: "quickGrocery.name").element
            tap(grocery)
            grocery.typeText(name)
            tap(app.buttons["quickGrocery.add"])
            XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        }
        tap(app.tabBars.buttons["Pantry"])
        let firstFood = app.buttons["pantry.setup.firstFood"]
        if #unavailable(iOS 18) {
            // After leaving the Shop text input, XCTest can withhold a hit point for this visible button.
            // Exercise the actual screen coordinate and require the food editor to open.
            XCTAssertTrue(firstFood.waitForExistence(timeout: 8))
            XCTAssertTrue(firstFood.isEnabled)
            let viewport = CGRect(x: app.frame.minX, y: app.navigationBars.firstMatch.frame.maxY,
                                  width: app.frame.width,
                                  height: app.tabBars.firstMatch.frame.minY - app.navigationBars.firstMatch.frame.maxY)
            XCTAssertTrue(viewport.contains(firstFood.frame))
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: firstFood.frame.midX, dy: firstFood.frame.midY)).tap()
        } else {
            tap(firstFood)
        }
        XCTAssertTrue(app.textFields["pantry.foodName"].waitForExistence(timeout: 8))
        for (id, value) in [("pantry.foodName", "Bread"), ("pantry.amount", "1")] {
            let field = app.textFields[id]
            tap(field)
            field.typeText(value + "\n")
        }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        XCTAssertTrue(app.buttons["pantry.confirm"].waitForNonExistence(timeout: 8))
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeLibrary()
        tap(app.buttons["tonight.addRecipe"])
        fill(app.textFields["tonight.recipe.title"], "Cheese toast")
        fill(app.textFields["tonight.recipe.servings"], "1")
        let ingredients = app.textFields.matching(identifier: "tonight.recipe.ingredient")
        let amounts = app.textFields.matching(NSPredicate(format: "label == %@", "Amount (required)"))
        fill(ingredients.firstMatch, "Bread")
        fill(amounts.firstMatch, "1")
        tap(app.buttons["Add ingredient"])
        fill(ingredients.element(boundBy: 1), "Cheese")
        fill(amounts.element(boundBy: 1), "1")
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        // iOS 17 includes the Dinners tab and Tonight list behind this sheet.
        let savedRecipe = app.collectionViews.containing(.any, identifier: "tonight.recipe.saved").element
        tap(savedRecipe.buttons["dinner.planSaved"])
        tap(app.buttons["dinner.handoff.matchPantry"])
        let bread = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@",
                                                     "dinner.handoff.pantryProduct.", "Bread")).element
        tap(bread)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Bread · ")).element)
        tap(app.buttons["Use these product matches"])
        tap(app.buttons["dinner.handoff.confirm"])
        let savedOccurrence = app.collectionViews.containing(.any, identifier: "dinner.handoff.saved").element
        XCTAssertTrue(savedOccurrence.waitForExistence(timeout: 10))
        tap(savedOccurrence.buttons["dinner.checkShopping"])
        let review = app.buttons["Review shopping allocations"]
        let allocation = app.collectionViews.containing(.button, identifier: "Review shopping allocations").firstMatch
        XCTAssertTrue(allocation.staticTexts["Cheese toast"].waitForExistence(timeout: 8),
                      "The purchase review should identify the dinner whose groceries are being reviewed.")
        tap(review)
        let screen = app.navigationBars["Check what to buy"]
        for name in ["Milk", "Oats"] {
            tap(app.buttons["Set amount for " + name])
            let field = app.textFields["Quantity (optional)"]
            tap(field)
            field.typeText("1")
            tap(app.buttons["ledgerSaveContributionChanges"])
            XCTAssertTrue(app.navigationBars["Quantity and notes"].waitForNonExistence(timeout: 8))
            XCTAssertTrue(screen.exists && screen.isHittable, "Saving must return to this dinner's allocation review.")
            XCTAssertFalse(app.buttons["Set amount for " + name].exists)
        }
        tap(review)
        let save = app.buttons["dinner.allocation.reserve"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        let scope = app.descendants(matching: .any)["dinner.allocation.checkoutScope"]
        XCTAssertTrue(scope.label.contains("all 4 buying entries"))
        let otherEntries = app.buttons["dinner.allocation.otherDraftEntries"]
        tap(otherEntries)
        for name in ["Milk", "Oats", "Cheese"] {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
            XCTAssertTrue(row.exists, "The reservation draft includes the full shopping list.")
        }
        tap(otherEntries)
        tap(save)
        let reviewFood = app.buttons["dinner.allocation.reviewList"]
        XCTAssertTrue(reviewFood.waitForExistence(timeout: 10))
        XCTAssertFalse(save.exists)
        capture("allocation-01-reserved-and-still-on-the-list")
        tap(reviewFood)
        let counts = app.descendants(matching: .any)["dinner.allocation.counts"]
        XCTAssertEqual(counts.label, "4 to buy now, 3 after confirming.")
        capture("allocation-02-before-and-after")
        tap(app.buttons["dinner.allocation.keepList"])
        XCTAssertTrue(reviewFood.waitForExistence(timeout: 8))
        tap(reviewFood)
        let useHome = app.buttons["dinner.allocation.confirmHome"]
        tap(useHome)
        let restorePurchase = app.buttons["dinner.allocation.restore"]
        XCTAssertTrue(restorePurchase.waitForExistence(timeout: 10))
        let result = app.descendants(matching: .any)["dinner.allocation.result"]
        XCTAssertTrue(result.label.hasSuffix("3 to buy."))
        capture("allocation-03-purchases-after-using-home-food")
        tap(restorePurchase)
        XCTAssertTrue(reviewFood.waitForExistence(timeout: 10))
        tap(reviewFood)
        XCTAssertEqual(counts.label, "4 to buy now, 3 after confirming.",
                       "Restoring the purchase must keep the stock reserved and restore only this dinner's bread.")
        capture("allocation-04-scoped-restore-and-retained-reservation")
        tap(useHome)
        XCTAssertTrue(restorePurchase.waitForExistence(timeout: 10))
        let savedAllocation = app.collectionViews.containing(.button, identifier: "dinner.allocation.restore").element
        tap(savedAllocation.buttons["Shopping list"])
        let listPicker = app.buttons["ledgerShopPicker"]
        XCTAssertTrue(listPicker.waitForExistence(timeout: 8))
        XCTAssertEqual(listPicker.label, "Shopping list")
        let checkBread = app.fullListCheck(labeled: "Check Bread")
        for name in ["Milk", "Oats", "Cheese"] {
            let check = app.fullListCheck(labeled: "Check " + name)
            reveal(check)
            XCTAssertTrue(check.isEnabled)
            XCTAssertFalse(checkBread.exists, "The reserved bread is not an active purchase.")
        }
        let shoppingList = app.collectionViews.containing(NSPredicate(format: "identifier BEGINSWITH %@", "ledgerCheck-")).element
        let home = shoppingList.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Using food at home")).element
        reveal(home)
        let reservedBread = shoppingList.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "dinner.allocation.line.", "Bread")).firstMatch
        reveal(reservedBread)
        XCTAssertFalse(checkBread.exists)
    }

    private func startPrivatePantryDinner(food: String, recipe: String) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Pantry"])
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.add"])
        for (field, wording) in [("pantry.foodName", food), ("pantry.amount", "4")] {
            let input = app.textFields[field]
            tap(input)
            input.typeText(wording + "\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        XCTAssertTrue(app.buttons["pantry.confirm"].waitForNonExistence(timeout: 8))
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeSource()
        fill(app.textFields["tonight.recipe.title"], recipe)
        fill(app.textFields["tonight.recipe.servings"], "2")
        fill(app.textFields["tonight.recipe.minutes"], "10")
        fill(app.textFields["tonight.recipe.ingredient"], food)
        fill(app.textFields["Amount (required)"], "4")
        tap(app.buttons["tonight.recipe.review"])
        let minutes = app.buttons["tonight.recipe.reviewedMinutes"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        XCTAssertTrue(minutes.label.contains("10"), minutes.label)
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["dinner.planSaved"].firstMatch)
        let namePickup = app.buttons["dinner.handoff.startPickup"]
        XCTAssertTrue(namePickup.waitForExistence(timeout: 5))
        XCTAssertEqual(namePickup.label, "Name your shopping list")
        tap(namePickup)
        let createPickup = app.buttons["ledgerCreateShop"]
        XCTAssertTrue(createPickup.waitForExistence(timeout: 5))
        XCTAssertEqual(createPickup.label, "Create shopping list")
        tap(createPickup)
    }

    func testLargestTypeIngredientMatchShowsWholeWordsAndPreservesProductChoices() throws {
        startPrivatePantryDinner(food: "Cheddar cheese", recipe: "Toast")
        let destination = app.descendants(matching: .any)["dinner.handoff.destination"]
        reveal(destination)
        XCTAssertTrue(destination.label.contains("Groceries for Toast"))
        // The pantry and recipe persist. Naming a destination inside an unconfirmed
        // dinner does not create a list, even when the app is terminated.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        tap(app.buttons["dinner.planSaved"].firstMatch)
        // At the largest text size the list-naming row can be below the form’s first screen.
        let nameList = app.buttons["dinner.handoff.startPickup"]
        revealFollowingAction(nameList)
        nameList.tap()
        tap(app.buttons["ledgerCreateShop"])
        tap(app.buttons["dinner.handoff.matchPantry"])
        let picker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.pantryProduct.")).firstMatch
        reveal(picker)
        XCTAssertEqual(picker.label, "Cheddar cheese")
        XCTAssertEqual(picker.value as? String, "Not matched")
        XCTAssertGreaterThanOrEqual(picker.frame.width, app.frame.width - 80)
        XCTAssertGreaterThanOrEqual(picker.frame.height, 44)

        let top = app.navigationBars["Match food at home"].frame.maxY
        let form = CGRect(x: app.frame.minX + 8, y: top, width: app.frame.width - 16, height: app.frame.maxY - top - 20)
        for _ in 0..<8 {
            let frame = picker.frame
            if form.minY <= frame.minY && frame.maxY <= form.maxY { break }
            let offset = frame.midY - form.midY
            let distance = min(abs(offset), form.height * 0.35)
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: form.minX, dy: form.midY))
            let end = start.withOffset(CGVector(dx: 0, dy: offset > 0 ? -distance : distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        let shot = picker.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "Largest type dinner ingredient and unmatched pantry product"
        attachment.lifetime = .keepAlways
        add(attachment)
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US"]
        recognition.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(shot.image.cgImage)).perform([recognition])
        let words = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: " ").lowercased().split(whereSeparator: { !$0.isLetter })
        for word in ["cheddar", "cheese", "not", "matched"] {
            XCTAssertTrue(words.contains(Substring(word)), "Missing whole word \(word) from \(words)")
        }
        tap(picker)
        let food = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Cheddar cheese · ")).firstMatch
        XCTAssertTrue(food.waitForExistence(timeout: 5))
        let productName = food.label
        tap(food)
        XCTAssertEqual(picker.value as? String, productName)
        tap(picker)
        tap(app.buttons["Not matched"])
        XCTAssertEqual(picker.value as? String, "Not matched")
    }

    func testPlanSavedEggsForTwoInNamedPickupAndReopenDinner() {
        startPrivatePantryDinner(food: "Eggs", recipe: "Scrambled eggs")
        let confirm = app.buttons["dinner.handoff.confirm"]
        let destination = app.descendants(matching: .any)["dinner.handoff.destination"]
        reveal(destination)
        XCTAssertTrue(destination.label.contains("Groceries for Scrambled eggs"))
        let match = app.buttons["dinner.handoff.matchPantry"]
        reveal(match)
        let choices = app.buttons["dinner.handoff.chooseIngredients"]
        reveal(choices)
        XCTAssertLessThan(match.frame.maxY, choices.frame.midY)
        let quantities = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Shopping list quantities for Groceries for Scrambled eggs")).firstMatch
        reveal(quantities)
        XCTAssertLessThan(choices.frame.midY, quantities.frame.midY)
        let amount = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.amount.")).firstMatch
        reveal(amount)
        XCTAssertLessThan(quantities.frame.midY, amount.frame.midY)
        XCTAssertTrue(amount.label.contains("Eggs"), amount.label)
        capture("Choose ingredients before reviewing updated groceries")
        tap(match)
        let picker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.pantryProduct.")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let useMatches = app.buttons["Use these product matches"]
        XCTAssertFalse(useMatches.isEnabled)
        tap(picker)
        let food = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Eggs · ")).firstMatch
        tap(food)
        XCTAssertTrue(useMatches.isEnabled)
        tap(app.navigationBars["Match food at home"].buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Match food at home"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Clear product matches"].exists)
        reveal(quantities)
        revealFollowingAction(confirm)
        XCTAssertEqual(confirm.label, "Plan for tonight")
        confirm.tap()
        XCTAssertTrue(app.descendants(matching: .any)["dinner.handoff.saved"].waitForExistence(timeout: 10))
        tap(app.buttons["dinner.handoff.done"])
        tap(app.buttons["tonight.recipe.done"])
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        XCTAssertTrue(app.staticTexts["Scrambled eggs"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["No dinner planned"].exists)
    }

    func testSecondNightKeepsOptionalFoodOffReceiptInEnglish() {
        checkSecondNightReceipt(spanish: false)
    }

    func testSecondNightKeepsOptionalFoodOffReceiptInMexicanSpanish() {
        checkSecondNightReceipt(spanish: true)
    }

    private func checkSecondNightReceipt(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        let dinners = app.tabBars.buttons[spanish ? "Cenas" : "Dinners"]
        let staple = spanish ? "Huevos" : "Eggs"
        let pairing = spanish ? "Vino (opcional)" : "Wine (optional)"
        let amounts = app.textFields.matching(NSPredicate(format: "label == %@", spanish ? "Cantidad (obligatoria)" : "Amount (required)"))
        let ingredients = app.textFields.matching(identifier: "tonight.recipe.ingredient")
        tap(dinners)
        openDinnerRecipeSource(spanish ? "Escribir una receta" : "Write a recipe")
        fill(app.textFields["tonight.recipe.title"], spanish ? "Tacos de huevo" : "Egg tacos")
        fill(app.textFields["tonight.recipe.servings"], "2")
        fill(ingredients.firstMatch, staple)
        fill(amounts.firstMatch, "2")
        tap(app.buttons[spanish ? "Añadir ingrediente" : "Add ingredient"])
        fill(ingredients.element(boundBy: 1), pairing)
        fill(amounts.element(boundBy: 1), "1")
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["dinner.planSaved"].firstMatch)
        tap(app.buttons["dinner.handoff.startPickup"])
        tap(app.buttons["ledgerCreateShop"])

        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.amount."))
        let stapleRows = rows.matching(NSPredicate(format: "label CONTAINS %@", staple))
        let pairingRows = rows.matching(NSPredicate(format: "label CONTAINS %@", pairing))
        func assertQuantities(_ expected: [Int], includesPairing: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
            let item = stapleRows.firstMatch
            reveal(item)
            let numbers = item.label.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
            XCTAssertEqual(numbers, expected, item.label, file: file, line: line)
            XCTAssertEqual(pairingRows.firstMatch.exists, includesPairing, "Grocery demand must use this night's choice", file: file, line: line)
        }
        assertQuantities([0, 2, 2])
        let choices = app.buttons["dinner.handoff.chooseIngredients"]
        reveal(choices)
        XCTAssertEqual(choices.label, spanish ? "Cambiar los ingredientes que lleva esta cena" : "Change which ingredients go in this dinner")
        XCTAssertGreaterThanOrEqual(choices.frame.height, 44)
        XCTAssertGreaterThan(choices.frame.width, app.frame.width / 2)
        let wine = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                     "dinner.handoff.planIngredient.", pairing)).firstMatch
        reveal(wine)
        XCTAssertEqual(wine.value as? String, "0")
        tap(wine, at: CGVector(dx: 0.92, dy: 0.5))
        assertQuantities([0, 2, 2], includesPairing: true)
        let confirm = app.buttons["dinner.handoff.confirm"]
        tap(confirm)
        let saved = app.descendants(matching: .any).matching(identifier: "dinner.handoff.saved").firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        assertQuantities([0, 2, 2], includesPairing: true)
        tap(app.buttons["dinner.handoff.anotherNight"])
        tap(app.buttons["dinner.plan.reviewFacts"])
        assertQuantities([2, 2, 4])
        tap(confirm)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        assertQuantities([2, 2, 4])

        // Reopening must preserve the two accepted nights. A third preview remains read-only.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(dinners)
        tap(app.buttons["dinner.planSaved"].firstMatch)
        assertQuantities([4, 2, 6])
    }

    func testClassifiedFamilyRecipeReachesShopAndCookAfterRelaunchInEnglish() {
        checkClassifiedFamilyRecipe(spanish: false)
    }

    func testClassifiedFamilyRecipeReachesShopAndCookAfterRelaunchInSpanish() {
        checkClassifiedFamilyRecipe(spanish: true)
    }

    private func checkClassifiedFamilyRecipe(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        let title = spanish ? "Tazón de yogur" : "Yogurt bowl"
        let fruit = spanish ? "plátano" : "banana"
        let step = spanish ? "Rebana el plátano y sírvelo con el yogur." : "Slice the banana and serve with yogurt."
        let note = spanish ? "Para 2 personas mañana." : "For 2 guests tomorrow."
        let source = [title, spanish ? "Rinde 2 porciones" : "Serves 2", spanish ? "1 taza de yogur griego" : "1 cup Greek yogurt",
                      "1 " + fruit, step, note].joined(separator: "\n")
        app.launch()
        let dinners = app.tabBars.buttons[spanish ? "Cenas" : "Dinners"]
        tap(dinners)
        openDinnerRecipeSource(spanish ? "Pegar ingredientes y pasos" : "Paste ingredients and steps")
        fill(app.textViews["dinner.recipe.sourceText"], source)
        tap(app.buttons["dinner.recipe.reviewPaste"])
        func choose(_ index: Int, _ use: String) {
            tap(app.buttons["dinner.recipe.sourceLine.\(index)"])
            tap(app.buttons["dinner.recipe.use." + use])
        }
        choose(3, "note")
        tap(app.buttons["dinner.recipe.undoLine"])
        XCTAssertEqual(app.buttons["dinner.recipe.sourceLine.3"].value as? String,
                       spanish ? "Dejar solo en el original" : "Leave in original only")
        choose(3, "ingredient")
        choose(4, "step")
        choose(5, "note")
        tap(app.buttons["tonight.recipe.cancel"])
        let keep = app.alerts.firstMatch.buttons[spanish ? "Seguir editando" : "Keep editing"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        // The final row loads as we scroll. A drag along the trailing
        // edge can grab the scroll indicator and move the form back up.
        let reviewRecipe = app.buttons["tonight.recipe.review"]
        revealFollowingAction(reviewRecipe)
        reviewRecipe.tap()
        let kept = app.staticTexts["dinner.recipe.keptNotes"]
        reveal(kept)
        XCTAssertEqual(kept.label, note)
        attachRecipeReadback("Reviewed source lines", spanish: spanish)
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["dinner.shopSaved"].firstMatch)
        tap(app.buttons["dinner.handoff.startPickup"])
        tap(app.buttons["ledgerCreateShop"])
        let choices = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.ingredient."))
        let banana = choices.matching(NSPredicate(format: "label CONTAINS %@", fruit)).firstMatch
        XCTAssertTrue(banana.waitForExistence(timeout: 6))
        XCTAssertEqual(choices.count, 2)
        attachRecipeReadback("Shop reads yogurt and banana", spanish: spanish)
        XCTAssertEqual(banana.value as? String, "0")
        XCTAssertFalse(app.buttons["dinner.handoff.review"].isEnabled)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(dinners)
        tap(app.buttons["cooking.openReusableDinner"])
        let instruction = app.staticTexts["cooking.instruction"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 6))
        XCTAssertEqual(instruction.label, step)
        attachRecipeReadback("Cook reads the classified step after relaunch", spanish: spanish)
    }

    private func attachRecipeReadback(_ name: String, spanish: Bool) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name + (spanish ? " · es-MX" : " · en-US")
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testShoppingOnlyReturnsToTomorrowWithoutCreatingTheStagedList() {
        checkShoppingDetour(spanish: false)
    }

    func testShoppingOnlyReturnsToTomorrowWithoutCreatingTheStagedListInSpanish() {
        checkShoppingDetour(spanish: true)
    }

    private func checkShoppingDetour(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        let bowl = "60FAD324-EDB2-472A-B387-829051D60100"
        let corn = "60FAD324-EDB2-472A-B387-829051D60103"
        let name = spanish ? "Ingredientes para Tazones de arroz con frijoles y maíz" : "Groceries for Rice bowls with beans and corn"
        tap(app.pantryTab)
        // This journey checks private pantry matching as well as a newly staged grocery list.
        app.completePantrySetupOnShelf()
        tap(app.buttons["pantry.discoverMeals"])
        tap(app.buttons["pantryMeals.browseRecipes"])
        // The two-food ideas can outrank this three-food bowl in an empty
        // kitchen. Find the same recipe by name in each storefront language.
        let search = app.textFields["pantryMeals.search"]
        tap(search)
        search.typeText(spanish ? "Tazones de arroz\n" : "Rice bowls\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        let bookmark = app.buttons["dinner.bookmark." + bowl]
        tap(bookmark)
        XCTAssertTrue(bookmark.wait(for: \.isSelected, toEqual: true, timeout: 8))
        tap(app.tabBars.buttons[spanish ? "Cenas" : "Dinners"])
        tap(app.buttons["dinner.savedRecipes"])
        tap(app.buttons["dinner.savedRecipe." + bowl])
        let plan = app.buttons["dinner.bookmark.plan"]
        tap(plan)
        let edit = app.buttons["dinner.handoff.editPlan"]
        tap(edit)
        tap(app.buttons["dinner.plan.tomorrow"])
        tap(app.buttons["dinner.plan.servings.more"])
        XCTAssertEqual(app.textFields["dinner.plan.servings"].value as? String, "3")
        tap(app.buttons["dinner.plan.reviewFacts"])
        let startList = app.buttons["dinner.handoff.startPickup"]
        tap(startList)
        tap(app.buttons["ledgerCreateShop"])
        let destination = app.descendants(matching: .any)["dinner.handoff.destination"]
        reveal(destination)
        XCTAssertTrue(destination.label.contains(name), destination.label)
        let staged = destination.label
        let effect = app.staticTexts["dinner.handoff.effect"]
        reveal(effect)
        XCTAssertEqual(effect.label, spanish ? "Se creará \(name) y se añadirán los 3 ingredientes." : "Create \(name) and add all 3 ingredients.")
        let guidance = app.staticTexts["dinner.handoff.pantryGuidance"]
        reveal(guidance)
        XCTAssertEqual(guidance.label, spanish ? "Deja seleccionados los ingredientes que tienes en casa y vincúlalos con productos de tu despensa. Después de guardar la cena, confirma cuáles puedes quitar de la lista de compras." : "Keep ingredients you have at home selected and match them to pantry products. After saving the dinner, confirm which covered purchases to remove.")
        tap(app.buttons["dinner.handoff.chooseIngredients"])
        let plannedCorn = app.switches["dinner.handoff.planIngredient." + corn]
        setIngredientSwitch(plannedCorn, included: false)
        let partial = spanish ? "Se creará \(name) y se añadirán 2 de 3 ingredientes." : "Create \(name) and add 2 of 3 ingredients."
        reveal(effect)
        XCTAssertEqual(effect.label, partial)
        let facts = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", spanish ? " · 3 porciones" : " · 3 servings")).firstMatch
        XCTAssertTrue(facts.waitForExistence(timeout: 5))
        let tomorrow = facts.label

        // Buy precisely the ingredient omitted from dinner, stopping at its separate review.
        let shopOnly = app.buttons["dinner.handoff.select"]
        revealFollowingAction(shopOnly)
        XCTAssertGreaterThanOrEqual(shopOnly.frame.height, 44)
        shopOnly.tap()
        let back = app.buttons["dinner.handoff.backToPlan"]
        reveal(back)
        XCTAssertTrue(back.label.contains(tomorrow), back.label)
        XCTAssertTrue(app.staticTexts[spanish ? "Porciones de la receta original: 2" : "Original recipe servings: 2"].exists)
        setIngredientSwitch(app.switches["dinner.handoff.ingredient." + corn], included: true)
        let reviewGroceries = app.buttons["dinner.handoff.review"]
        reveal(reviewGroceries)
        XCTAssertTrue(reviewGroceries.isEnabled)
        reviewGroceries.tap()
        let confirm = app.buttons["dinner.handoff.confirm"]
        reveal(confirm)
        XCTAssertEqual(confirm.label, (spanish ? "Añadir un ingrediente a " : "Add 1 ingredient to ") + name)
        XCTAssertFalse(effect.exists)
        tap(back)
        reveal(destination)
        XCTAssertEqual(destination.label, staged)
        reveal(plannedCorn)
        XCTAssertEqual(plannedCorn.value as? String, "0")
        reveal(effect)
        XCTAssertEqual(effect.label, partial)
        XCTAssertEqual(facts.label, tomorrow)

        // The all-off case still creates the list on confirmation, without promising groceries.
        for ingredient in ["60FAD324-EDB2-472A-B387-829051D60101", "60FAD324-EDB2-472A-B387-829051D60102"] {
            setIngredientSwitch(app.switches["dinner.handoff.planIngredient." + ingredient], included: false)
        }
        reveal(effect)
        XCTAssertEqual(effect.label, spanish ? "Se creará \(name) sin añadir artículos." : "Create \(name) with no groceries.")
        reveal(confirm)
        // Emptying the dinner is a composition change even when the shopper only wanted to avoid buying food.
        XCTAssertEqual(confirm.label, spanish ? "Planificar la cena sin ingredientes" : "Plan dinner without ingredients")
        let matchFood = app.buttons["dinner.handoff.matchPantry"]
        // The disabled button is above the confirmation. A lazy list may remove
        // it from the accessibility tree even while the neighboring text is visible.
        let viewport = app.frame
        func matchIsOnScreen() -> Bool {
            guard matchFood.exists else { return false }
            let row = matchFood.frame
            return !row.isEmpty && viewport.contains(CGPoint(x: row.midX, y: row.midY))
        }
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.38))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.63))
        for _ in 0..<8 {
            if matchIsOnScreen() { break }
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertTrue(matchIsOnScreen(), "The pantry matching action must remain visible when every ingredient is off")
        XCTAssertFalse(matchFood.isEnabled)
        let warning = app.staticTexts["dinner.handoff.emptyPlan"]
        reveal(warning)
        XCTAssertEqual(warning.label, spanish ? "Desmarcaste todos los ingredientes. Esta cena se guardará sin ingredientes para cocinar." : "Every ingredient is off. This dinner will have no ingredients to cook with.")
        tap(app.buttons["dinner.handoff.includeAll"])
        reveal(matchFood)
        XCTAssertTrue(matchFood.isEnabled)
        reveal(effect)
        XCTAssertEqual(effect.label, spanish ? "Se creará \(name) y se añadirán los 3 ingredientes." : "Create \(name) and add all 3 ingredients.")
        XCTAssertFalse(warning.exists)
        reveal(confirm)
        XCTAssertEqual(confirm.label, spanish ? "Planear y agregar 3 ingredientes" : "Plan and add 3 ingredients")
        XCTAssertFalse(app.descendants(matching: .any)["dinner.handoff.saved"].exists)

        // A full cancellation must leave no active list, receipt or grocery addition.
        tap(app.buttons["dinner.handoff.done"])
        tap(plan)
        XCTAssertTrue(startList.waitForExistence(timeout: 8))
        XCTAssertFalse(destination.exists)
        XCTAssertFalse(app.buttons["dinner.handoff.pickup"].exists)
        tap(app.buttons["dinner.handoff.done"])
    }

    func testPastedFamilyNotePlansTomorrowAndChangesOccurrenceBeforeColdReturn() {
        checkFamilyPlanEdit(maximumText: false)
    }

    func testLargestTextKeepsScheduleOnlyConfirmationAheadOfOptionalPriceReview() {
        checkFamilyPlanEdit(maximumText: true)
    }

    private func checkFamilyPlanEdit(maximumText: Bool) {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if maximumText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeSource("Paste ingredients and steps")
        let source = app.textViews["dinner.recipe.sourceText"]
        fill(source, "Family pita supper\nServes 4\nPrep time: 25 minutes\n2 sweet potatoes\n4 pitas\nRoast the potatoes.")
        tap(app.buttons["dinner.recipe.reviewPaste"])
        let minutes = app.buttons["tonight.recipe.reviewedMinutes"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 5))
        XCTAssertTrue(minutes.label.contains("25"), minutes.label)
        // At accessibility sizes the final Save row enters the Form's accessibility tree only after scrolling.
        let saveRecipe = app.buttons["tonight.recipe.save"]
        revealFollowingAction(saveRecipe)
        saveRecipe.tap()
        tap(app.buttons["dinner.planSaved"].firstMatch)
        tap(app.buttons["dinner.handoff.editPlan"])
        tap(app.buttons["dinner.plan.tomorrow"])
        tap(app.buttons["dinner.plan.reviewFacts"])
        tap(app.buttons["dinner.handoff.startPickup"])
        tap(app.buttons["ledgerCreateShop"])
        let confirm = app.buttons["dinner.handoff.confirm"]
        revealFollowingAction(confirm)
        XCTAssertEqual(confirm.label, "Plan for this day")
        confirm.tap()
        tap(app.buttons["dinner.handoff.openPlan"])
        tap(app.buttons["dinner.occurrence.editPlan"])
        tap(app.buttons["dinner.plan.today"])
        let less = app.buttons["dinner.occurrence.servings.less"]
        tap(less)
        tap(less)
        let servingField = app.textFields["dinner.occurrence.servings"]
        XCTAssertEqual(servingField.value as? String, "2")
        if !maximumText {
            let cancel = app.buttons["dinner.occurrence.cancelEdit"]
            tap(cancel)
            let warning = app.alerts["Discard changes to this dinner?"]
            XCTAssertTrue(warning.waitForExistence(timeout: 5))
            warning.buttons["Keep editing"].tap()
            XCTAssertTrue(warning.waitForNonExistence(timeout: 5))
            XCTAssertEqual(servingField.value as? String, "2")
        }
        tap(app.buttons["dinner.occurrence.review"])
        let stableGroceries = app.descendants(matching: .any)["dinner.schedule.groceries"]
        XCTAssertTrue(stableGroceries.waitForExistence(timeout: 8))
        XCTAssertTrue(stableGroceries.label.contains("sweet potatoes") && stableGroceries.label.contains("pitas"))
        let preview = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinnerPreviewMeal-")).firstMatch
        XCTAssertTrue(preview.label.contains("Family pita supper") && preview.label.contains("Servings: 2"))
        XCTAssertFalse(app.staticTexts["guestFeeImpact"].exists)
        XCTAssertFalse(app.staticTexts["guestCheckoutImpact"].exists)
        let confirmChanges = app.buttons["dinnerApply"]
        if maximumText && !(confirmChanges.exists && confirmChanges.isHittable) { app.swipeUp() }
        XCTAssertTrue(confirmChanges.isHittable, "Saving should take at most one scroll after reviewing this meal.")
        XCTAssertEqual(confirmChanges.label, "Save dinner plan")
        XCTAssertTrue(app.navigationBars["Dinner preview"].exists)
        XCTAssertTrue(app.buttons["dinnerDecisionCancel"].exists)
        tap(confirmChanges)
        XCTAssertTrue(app.buttons["dinnerApply"].waitForNonExistence(timeout: 12))
        let saved = app.descendants(matching: .any).matching(identifier: "dinner.schedule.saved")
            .matching(NSPredicate(format: "label == %@", "Dinner changes saved.")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 6))
        let dinnerBar = app.navigationBars["Dinner"]
        XCTAssertTrue(dinnerBar.waitForExistence(timeout: 6))
        if maximumText {
            XCTAssertGreaterThanOrEqual(saved.frame.minY, dinnerBar.frame.maxY - 1,
                                        "The saved confirmation should open below the navigation bar.")
            XCTAssertLessThanOrEqual(saved.frame.maxY, app.windows.firstMatch.frame.maxY,
                                     "The full confirmation should be visible before scrolling the receipt.")
        }
        let closeReceipt = app.buttons["dinner.schedule.closeReceipt"]
        XCTAssertTrue(closeReceipt.waitForExistence(timeout: 6))
        XCTAssertEqual(closeReceipt.label, "Done")
        XCTAssertFalse(app.buttons["dinnerDecisionCancel"].exists)
        XCTAssertTrue(preview.label.contains("Servings: 2"))
        closeReceipt.tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 6))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        let occurrence = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Family pita supper", "Servings: 2")).firstMatch
        XCTAssertTrue(occurrence.waitForExistence(timeout: 12), app.debugDescription)
    }

    func testDinnerCanTargetAnotherListWithoutChangingTheActiveList() {
        startPrivatePantryDinner(food: "Rice", recipe: "Rice bowls")
        let target = "Groceries for Rice bowls", active = "Weekend list"
        let confirm = app.buttons["dinner.handoff.confirm"]
        let saved = app.descendants(matching: .any)["dinner.handoff.saved"]
        tap(confirm)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        tap(app.buttons["dinner.handoff.done"])
        tap(app.buttons["tonight.recipe.done"])
        tap(app.tabBars.buttons["Shop"])
        tap(app.buttons["openPickupList"])
        let picker = app.buttons["ledgerShopPicker"]
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "ledger.createAnotherList", "Create another list")).firstMatch)
        let name = app.descendants(matching: .any)["ledgerShopName"]
        tap(name)
        name.typeText(active)
        tap(app.buttons["ledger.shopName.done"])
        tap(app.buttons["ledgerCreateShop"])
        XCTAssertTrue(picker.wait(for: \.label, toEqual: active, timeout: 8))

        func chooseTarget() {
            tap(app.tabBars.buttons["Dinners"])
            tap(app.buttons["dinner.planSaved"].firstMatch)
            tap(app.buttons["dinner.handoff.pickup"])
            tap(app.buttons[target])
            XCTAssertTrue(app.descendants(matching: .any)["dinner.handoff.destination"].label.contains(target))
        }
        chooseTarget()
        tap(app.buttons["dinner.handoff.done"])
        tap(app.tabBars.buttons["Shop"])
        XCTAssertEqual(picker.label, active)
        chooseTarget()
        tap(confirm)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let rice = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "dinner.handoff.amount.", "Rice")).firstMatch
        tap(rice)
        XCTAssertTrue(app.staticTexts["Current list total · 8 units"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Current contribution · 4 units"].exists)
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["Shop"])
        if !picker.exists { tap(app.buttons["openPickupList"]) }
        XCTAssertTrue(picker.wait(for: \.label, toEqual: active, timeout: 8))
    }

    func testFirstSavedDinnerCarriesIntoNewPickupAndAddsOnlySelectedIngredient() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeSource()
        fill(app.textFields["tonight.recipe.title"], "Lemon chickpeas")
        fill(app.textFields["tonight.recipe.servings"], "2")
        fill(app.textFields["tonight.recipe.ingredient"], "Lemon")
        fill(app.textFields["Amount (required)"], "1")
        tap(app.buttons["Add ingredient"])
        fill(app.textFields.matching(identifier: "tonight.recipe.ingredient").element(boundBy: 1), "Chickpeas")
        let manual = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Chickpeas")).firstMatch
        tap(manual, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertEqual(manual.value as? String, "1", "The chickpeas must be explicitly marked unmeasured.")
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["dinner.shopSaved"].firstMatch)
        let nameList = app.buttons["dinner.handoff.startPickup"]
        XCTAssertEqual(nameList.label, "Name your shopping list")
        tap(nameList)
        let createList = app.buttons["ledgerCreateShop"]
        XCTAssertTrue(createList.waitForExistence(timeout: 5))
        XCTAssertEqual(createList.label, "Create shopping list")
        XCTAssertEqual(app.descendants(matching: .any)["ledgerShopName"].label, "Shopping list name (required)")
        tap(createList)
        XCTAssertTrue(app.navigationBars["Shop for ingredients only"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["dinner.handoff.backToPlan"].exists, "Direct shopping has no dinner draft to return to.")
        let changeList = app.descendants(matching: .any).matching(identifier: "dinner.handoff.pickup").firstMatch
        XCTAssertTrue(changeList.waitForExistence(timeout: 5))
        XCTAssertEqual(changeList.label, "Change list")
        tap(changeList, at: CGVector(dx: 0.8, dy: 0.5))
        let createAnotherList = app.buttons["Create shopping list"]
        XCTAssertTrue(createAnotherList.waitForExistence(timeout: 5), "The trailing area of Change list must open its menu.")
        tap(createAnotherList)
        tap(app.navigationBars["Create shopping list"].buttons["Cancel"])
        let select = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'dinner.handoff.ingredient.' AND label CONTAINS %@", "Lemon")).firstMatch
        let chickpeas = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH 'dinner.handoff.ingredient.' AND label CONTAINS %@", "Chickpeas")).firstMatch
        tap(select, at: CGVector(dx: 0.22, dy: 0.5))
        XCTAssertEqual(select.value as? String, "1", "The visible ingredient label selects only this row.")
        XCTAssertEqual(chickpeas.value as? String, "0")
        tap(select, at: CGVector(dx: 0.92, dy: 0.5))
        XCTAssertEqual(select.value as? String, "0", "One thumb tap deselects once.")
        tap(select, at: CGVector(dx: 0.22, dy: 0.5))
        XCTAssertEqual(select.value as? String, "1")
        XCTAssertEqual(chickpeas.value as? String, "0")
        tap(app.buttons["dinner.handoff.review"])
        let confirm = app.buttons["dinner.handoff.confirm"]
        XCTAssertEqual(confirm.label, "Add 1 ingredient to Groceries for Lemon chickpeas")
        XCTAssertFalse(app.buttons["dinner.handoff.backToPlan"].exists)
        tap(confirm)
        XCTAssertTrue(app.descendants(matching: .any)["dinner.handoff.saved"].waitForExistence(timeout: 10))
        tap(app.buttons["dinner.handoff.openList"])
        XCTAssertTrue(app.fullListCheck(labeled: "Check Lemon").waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.fullListCheck(labeled: "Check Chickpeas").exists)

        tap(app.navigationBars["Shopping list"].buttons.firstMatch)
        tap(app.buttons["dinner.handoff.done"])
        tap(app.buttons["tonight.recipe.done"])
        let replaceRecipe = app.buttons["dinner.saveFirstRecipe"]
        reveal(replaceRecipe)
        XCTAssertEqual(replaceRecipe.label, "Add another favorite")
        XCTAssertFalse(app.buttons["dinner.pasteRecipe"].exists)
        openDinnerRecipeSource("Paste ingredients and steps")
        XCTAssertTrue(app.navigationBars["Paste a recipe"].waitForExistence(timeout: 5))
        tap(app.buttons["tonight.recipe.cancel"])
        XCTAssertTrue(replaceRecipe.waitForExistence(timeout: 8))
    }

    func testExampleRecipeRecoversServingsAndReturnsToOnlyTheSelectedIngredient() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.tonight"))
        tap(app.buttons["tonight.exampleRecipe"])
        XCTAssertEqual(app.textFields["tonight.recipe.title"].value as? String, "Tomato pasta")
        tap(app.buttons["tonight.recipe.review"])
        let error = app.descendants(matching: .any)["tonight.recipe.servingsError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        let servings = app.textFields["tonight.recipe.servings"]
        XCTAssertTrue(servings.isHittable)
        servings.typeText("2")
        dismissRecipeKeyboard()
        for name in ["Pasta", "Tomatoes"] {
            let toggle = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "tonight.recipe.manual.", name)).firstMatch
            tap(toggle, at: CGVector(dx: 0.92, dy: 0.5))
        }
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["tonight.recipe.returnToMatches"])
        let choose = app.buttons["Choose Tomatoes for shopping list"]
        tap(choose)
        tap(app.buttons["dinner.handoff.startPickup"])
        tap(app.buttons["ledgerCreateShop"])
        let targets = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.handoff.ingredient."))
        XCTAssertEqual(targets.matching(NSPredicate(format: "label CONTAINS %@", "Tomatoes")).firstMatch.value as? String, "1")
        XCTAssertEqual(targets.matching(NSPredicate(format: "label CONTAINS %@", "Pasta")).firstMatch.value as? String, "0")
        tap(app.buttons["dinner.handoff.review"])
        tap(app.buttons["dinner.handoff.confirm"])
        XCTAssertTrue(app.descendants(matching: .any)["dinner.handoff.saved"].waitForExistence(timeout: 8))
        tap(app.buttons["dinner.handoff.done"])
        XCTAssertTrue(choose.waitForExistence(timeout: 8))
        XCTAssertTrue(choose.isHittable)
    }

    func testTonightOffersTypeAndPasteBeforePantrySetup() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.tabBars.buttons["Cenas"])
        openDinnerRecipeLibrary()
        XCTAssertTrue(app.buttons["tonight.addRecipe"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["dinner.recipeSearch"].exists)
        tap(app.buttons["tonight.pasteRecipe"])
        XCTAssertTrue(app.navigationBars["Pegar una receta"].waitForExistence(timeout: 5))
        tap(app.buttons["tonight.recipe.cancel"])
        XCTAssertTrue(app.buttons["tonight.addRecipe"].waitForExistence(timeout: 5))
    }

    func testBothPrivateTonightEntriesWorkWithoutShopAndCancelCreatesNothing() throws {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.apply"])
        tap(app.pantryToolButton("pantry.tonight"))
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 12))
        let empty = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Save a recipe you cook.")).firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 12))
        XCTAssertFalse(app.textFields["dinner.recipeSearch"].exists)
        XCTAssertFalse(app.buttons["tonight.clearFilters"].exists)
        tap(app.buttons["tonight.pasteRecipe"])
        XCTAssertTrue(app.navigationBars["Paste a recipe"].waitForExistence(timeout: 5))
        tap(app.buttons["tonight.recipe.cancel"])
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        tap(app.buttons["tonight.addRecipe"])
        XCTAssertTrue(app.navigationBars["Enter a recipe"].waitForExistence(timeout: 8))
        tap(app.buttons["Cancel"])
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 8))
        // A real reviewed recipe can be saved before any shop exists. Canceling
        // earlier must not have filled the reusable slot or created a pickup.
        tap(app.buttons["tonight.addRecipe"])
        fill(app.textFields["tonight.recipe.title"], "No-shop rice dinner")
        fill(app.textFields["tonight.recipe.servings"], "1")
        fill(app.textFields["tonight.recipe.ingredient"], "Rice")
        fill(app.textFields["Amount (required)"], "1")
        tap(app.buttons["tonight.recipe.review"])
        tap(app.buttons["tonight.recipe.save"])
        tap(app.buttons["tonight.recipe.returnToMatches"])
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 10))
        let match = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tonight.match.")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 8), "Return to the saved recipe’s ingredient matches.")
        let recipe = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "tonight.result.", "No-shop rice dinner")).firstMatch
        let unresolvedPrice = app.staticTexts.matching(NSPredicate(format: "label == %@", "Some amounts or package prices still need review.")).firstMatch
        revealInList(unresolvedPrice)
        XCTAssertTrue(unresolvedPrice.exists, app.debugDescription)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tonight.choose.")).firstMatch.isEnabled,
                       "No stock match cannot be offered as a pantry-based dinner")
        tap(app.navigationBars["Tonight"].buttons["Pantry tools"])
        tap(app.pantryToolsNavigationBar.buttons["My Pantry"])
        tap(app.tabBars.buttons["Dinners"])
        openDinnerRecipeLibrary()
        XCTAssertTrue(app.navigationBars["Tonight"].waitForExistence(timeout: 8))
        // This tab starts at the top of its own list; the same saved recipe is available here.
        revealInList(recipe)
        XCTAssertTrue(recipe.isHittable, recipe.debugDescription)
        tap(app.navigationBars["Tonight"].buttons.firstMatch)
        let discovery = app.navigationBars["What can I make?"]
        XCTAssertTrue(discovery.waitForExistence(timeout: 8))
        tap(discovery.buttons.matching(NSPredicate(format: "label IN %@", ["Dinners", "Close"])).firstMatch)
        verifyNoPickupAfterRecipeReview()
        XCTAssertFalse(app.buttons["tonight.apply"].exists)
    }

    private func verifyNoPickupAfterRecipeReview() {
        XCTAssertTrue(app.navigationBars["Dinners"].waitForExistence(timeout: 8))
        // The saved recipe sits above Dinner tools. Scroll to the action that
        // only exists before a pickup, without creating one during the check.
        let start = app.buttons["dinnerStartPickup"]
        revealInList(start)
        XCTAssertTrue(start.isHittable, "Browsing or saving a recipe alone must not start a pickup")
        XCTAssertFalse(app.buttons["dinnerWeekEntry"].exists)
    }
    func testImportedSeasoningAndCookSoonInPrivateChooserEnglishAndSpanish() throws {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "--shopper-recipe-sources",
                                   "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_US" : "en_US"]
            app.launch()
            tap(app.tabBars.buttons[spanish ? "Despensa" : "Pantry"])
            app.completePantrySetupOnShelf()
            let products = ["Red lentils", "Green lentils"]
            for product in products {
                addMeasuredPantryFood(product, amount: product == products[0] ? "2" : "1/2",
                                      unitLabel: spanish ? "tazas" : "cups")
            }
            let tonight = app.pantryToolButton("pantry.tonight")
            revealInList(tonight)
            XCTAssertTrue(tonight.isHittable)
            tonight.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let search = app.textFields["dinner.recipeSearch"]
            XCTAssertTrue(search.waitForExistence(timeout: 8))
            XCTAssertTrue(app.navigationBars.buttons["tonight.addRecipe"].isHittable,
                          "Imported sources make this a populated library before the shopper searches.")
            tap(search)
            search.typeText("cilantrox")
            let noMatch = app.staticTexts["tonight.recipeNoMatch"]
            XCTAssertTrue(noMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts.matching(identifier: "tonight.recipeNoMatch").count, 1)
            tap(app.buttons["tonight.clearFilters"])
            XCTAssertTrue(noMatch.waitForNonExistence(timeout: 5))
            tap(search)
            search.typeText("cilantro\n")
            let source = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "tonight.source.", "Sopa de lentejas")).firstMatch
            XCTAssertTrue(source.waitForExistence(timeout: 5))
            XCTAssertTrue(source.isHittable, "An ingredient search should put its matching import directly below the search field.")
            XCTAssertFalse(noMatch.exists)
            let addRecipe = app.navigationBars.buttons["tonight.addRecipe"]
            XCTAssertTrue(addRecipe.isHittable, "Adding a recipe must also be reachable from the filtered library.")
            XCTAssertEqual(addRecipe.label, spanish ? "Añadir receta" : "Add recipe")
            XCTAssertEqual(app.buttons.matching(identifier: "tonight.addRecipe").count, 1)
            tap(source)
            let servings = app.textFields["tonight.recipe.servings"]
            XCTAssertTrue(servings.waitForExistence(timeout: 5))
            XCTAssertEqual(servings.value as? String, "4", "The imported wording ‘4 porciones’ supplies the serving count in either language.")
            let handCheck = app.switches.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "tonight.recipe.manual.", "cilantro al gusto")).firstMatch
            setIngredientSwitch(handCheck, included: true)
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = spanish ? "Cilantro al gusto revisado" : "Hand-reviewed seasoning and imported measure"
            shot.lifetime = .keepAlways; add(shot)
            tap(app.buttons["tonight.recipe.review"])
            let handStatus = spanish ? "Revisado sin medir" : "Checked by hand · unmeasured"
            let reviewed = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", handStatus, handStatus)).firstMatch
            XCTAssertTrue(reviewed.waitForExistence(timeout: 5))
            tap(app.buttons["tonight.recipe.save"])
            tap(app.buttons["tonight.recipe.done"])
            // The trailing chevron also activates the full-row disclosure in either language.
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                "tonight.result.", "Sopa de lentejas")).firstMatch
            let chevron = CGVector(dx: 0.94, dy: 0.5)
            tap(row, at: chevron)
            let pin = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "dinner.cookSoon.reviewed.")).firstMatch
            tap(pin)
            let pinned = NSPredicate(format: "label == %@", spanish ? "Quitar de Cocinar pronto" : "Remove from Cook soon")
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: pinned, object: pin)], timeout: 8), .completed)
            XCTAssertTrue(pin.isHittable, "Pinning must leave the reviewed recipe open and in view.")
            let picker = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tonight.match.")).firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 5))
            let ingredient = String(picker.identifier.dropFirst("tonight.match.".count))
            let remember = app.buttons["tonight.remember." + ingredient]
            let forget = app.buttons["tonight.forget." + ingredient]
            func assertVisibleTarget(_ button: XCUIElement) {
                XCTAssertTrue(button.waitForExistence(timeout: 8), button.debugDescription)
                XCTAssertTrue(button.isHittable, "Updating a match must keep the same reviewed ingredient visible.")
                // XCTest subtracts floating-point screen coordinates to derive each dimension.
                let coordinateTolerance: CGFloat = 1e-9
                XCTAssertGreaterThanOrEqual(button.frame.height + coordinateTolerance, 44)
                XCTAssertGreaterThanOrEqual(button.frame.width + coordinateTolerance, 44)
            }
            tap(picker)
            tap(app.buttons[products[0]])
            assertVisibleTarget(remember)
            remember.tap()
            assertVisibleTarget(forget)
            XCTAssertTrue(picker.isHittable)
            picker.tap()
            tap(app.buttons[products[1]])
            assertVisibleTarget(remember)
            XCTAssertEqual(remember.label, spanish ? "Cambiar el producto guardado" : "Change remembered product")
            remember.tap()
            XCTAssertTrue(remember.waitForNonExistence(timeout: 8))
            assertVisibleTarget(forget)
            forget.tap()
            XCTAssertTrue(forget.waitForNonExistence(timeout: 8))
            XCTAssertTrue(picker.isHittable)
            XCTAssertFalse(picker.label.contains(products[1]))
            picker.tap()
            tap(app.buttons[products[1]])
            let shortfall = app.staticTexts["tonight.shortfall." + ingredient]
            revealInList(shortfall)
            XCTAssertTrue(shortfall.label.hasSuffix(spanish ? " · 1 taza estadounidense" : " · 1 US cup"), shortfall.label)
            revealInList(row, towardEnd: false)
            tap(row, at: chevron)
            revealInList(app.staticTexts["tonight.section.matches"], towardEnd: false)
            XCTAssertFalse(picker.exists, "The closed recipe should now appear under current pantry matches.")
            revealInList(search, towardEnd: false)
            tap(search)
            XCTAssertEqual(search.value as? String, "cilantro")
            app.terminate()
        }
    }

    func testMealExplanationOfflineFallbackInEnglishAndSpanishDoesNotRequireAccount() throws {
        for spanish in [false, true] {
            app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)", "-AppleLocale", spanish ? "es_US" : "en_US"]
            app.launch()
            tap(app.pantryTab)
            tap(app.buttons["pantry.setup.apply"])
            tap(app.pantryToolButton("pantry.tonight"))
            let about = spanish ? "Acerca de las coincidencias con la despensa" : "About pantry matches"
            tap(app.buttons[about])
            let text = spanish ? "La ayuda en línea requiere una cuenta de adulto autorizada. Puedes seguir revisando coincidencias locales sin iniciar sesión." : "Online help requires an authorized adult account. Keep reviewing local matches without signing in."
            let fallback = app.staticTexts[text]
            revealInList(fallback)
            XCTAssertTrue(fallback.exists, app.debugDescription)
            XCTAssertFalse(app.buttons["tonight.explanations.send"].exists)
            XCTAssertFalse(app.buttons["tonight.explanations.open"].exists)
            XCTAssertFalse(app.buttons["tonight.apply"].exists)
            app.terminate()
        }
    }
    private func setIngredientSwitch(_ control: XCUIElement, included: Bool) {
        // A partly exposed row can be hittable while the sheet clips its switch.
        reveal(control)
        for _ in 0..<8 {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let visible = app.frame.insetBy(dx: 12, dy: 0)
            let area = CGRect(x: visible.minX, y: top, width: visible.width,
                              height: visible.maxY - 42 - top)
            if control.exists, area.contains(control.frame), control.isHittable {
                XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 5))
                XCTAssertEqual(control.value as? String, included ? "0" : "1")
                // A reflowing sheet can move a relative switch coordinate during
                // dispatch. Use the center of the visible trailing switch once,
                // then allow the reviewed quantities and selection to update.
                let row = control.frame
                let target = CGPoint(x: row.maxX - min(30, row.width / 2), y: row.midY)
                XCTAssertTrue(area.contains(target))
                app.coordinate(withNormalizedOffset: .zero).withOffset(
                    CGVector(dx: target.x - app.frame.minX, dy: target.y - app.frame.minY)
                ).tap()
                let changed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "value == %@", included ? "1" : "0"), object: control)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 8), .completed, app.debugDescription)
                XCTAssertEqual(control.value as? String, included ? "1" : "0")
                return
            }
            app.scrollForm(in: area, upward: control.exists && control.frame.midY > area.midY, besideFields: true)
        }
        XCTFail("Ingredient switch was not fully visible. " + app.debugDescription)
    }

    private func revealInList(_ element: XCUIElement, towardEnd: Bool = true) {
        for _ in 0..<12 {
            let top = app.navigationBars.firstMatch.frame.maxY
            let bottom = app.tabBars.firstMatch.frame.minY
            let area = CGRect(x: app.frame.minX + 12, y: top, width: app.frame.width - 24, height: bottom - top)
            if element.exists, area.contains(CGPoint(x: element.frame.midX, y: element.frame.midY)) { return }
            let upward = element.exists ? element.frame.midY > area.midY : towardEnd
            app.scrollForm(in: area, upward: upward, besideFields: true)
        }
        XCTFail("Expected the requested row in the visible list: " + app.debugDescription)
    }
    private func addMeasuredPantryFood(_ product: String, amount stockAmount: String, unitLabel: String) {
        let add = app.buttons["pantry.add"]
        revealInList(add, towardEnd: false)
        // The empty pantry can report Add food as hittable behind the navigation bar.
        add.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let name = app.textFields["pantry.foodName"], amount = app.textFields["pantry.amount"]
        tap(name)
        name.typeText(product)
        let enteredName = NSPredicate(format: "value == %@", product)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enteredName, object: name)], timeout: 5), .completed)
        name.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        if !stockAmount.isEmpty {
            tap(amount, at: CGVector(dx: 0.5, dy: 0.72))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            amount.typeText(stockAmount)
            let enteredAmount = NSPredicate(format: "value == %@", stockAmount)
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enteredAmount, object: amount)], timeout: 5), .completed)
            amount.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        let unit = app.buttons["pantry.foodUnit"]
        tapPantryRowBelowName(unit)
        tap(app.buttons["pantry.unit.cup"])
        XCTAssertTrue(unit.waitForExistence(timeout: 8))
        XCTAssertTrue((unit.value as? String ?? "").localizedCaseInsensitiveContains(unitLabel))
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
    }

    private func tapPantryRowBelowName(_ row: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let keyboard = app.keyboards.firstMatch
        let accessory = app.otherElements["SystemInputAssistantView"].firstMatch
        for _ in 0..<8 {
            let bottom = min(keyboard.exists ? keyboard.frame.minY : app.frame.maxY,
                             accessory.exists ? accessory.frame.minY : app.frame.maxY)
            let top = app.navigationBars.allElementsBoundByIndex.last?.frame.maxY ?? app.frame.minY
            let area = CGRect(x: app.frame.minX + 12, y: top, width: app.frame.width - 24, height: bottom - top)
            // A partly exposed row can report hittable with its center behind the prediction bar on iOS 17.
            if row.exists, row.isHittable, row.frame.minY >= top, row.frame.maxY <= bottom {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
            app.scrollForm(in: area, upward: !row.exists || row.frame.midY > area.midY, besideFields: true)
        }
        XCTFail("Expected the pantry row to be visible above the keyboard: " + row.debugDescription, file: file, line: line)
    }
    private func openDinnerRecipeSource(_ label: String = "Write a recipe") {
        // After saving the first favorite the control moves down the list.
        // On iOS 26 a sliver behind the floating tab bar still reports a hit.
        let source = app.buttons["dinner.saveFirstRecipe"]
        reveal(source)
        tapVisibleRecipeControl(source)
        let choice = app.buttons[label]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "One tap should present the recipe source menu.")
        choice.tap()
    }
    private func openDinnerRecipeLibrary() {
        tap(app.buttons["dinner.tonight"])
        tap(app.buttons["pantryMeals.library"])
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    private func fill(_ element: XCUIElement, _ value: String) {
        tap(element)
        element.typeText(value)
        dismissRecipeKeyboard()
    }
    private func dismissRecipeKeyboard() {
        let done = app.buttons["tonight.recipe.keyboardDone"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        done.tap()
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: "tonight.recipe.keyboardDone"))
    }
    private func tap(_ element: XCUIElement, at offset: CGVector? = nil) {
        reveal(element)
        if let offset { element.coordinate(withNormalizedOffset: offset).tap() }
        else { element.tap() }
    }

    private func revealFollowingAction(_ action: XCUIElement) {
        for _ in 0..<8 {
            if action.exists && action.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(action.exists && action.isHittable, app.debugDescription)
    }

    private func reveal(_ element: XCUIElement) {
        _ = element.waitForExistence(timeout: 3)
        for index in 0..<16 {
            if element.exists && element.isHittable { break }
            let moveDown = element.exists ? element.frame.midY > app.frame.midY : index < 8
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: moveDown ? 0.65 : 0.36))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: moveDown ? 0.38 : 0.63))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable, element.debugDescription)
    }
}
#endif
