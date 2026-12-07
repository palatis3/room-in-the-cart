#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE && targetEnvironment(simulator)
import XCTest

@MainActor final class HouseholdCheckUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 {
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "Household question hierarchy"
            add(hierarchy)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Household question failure"
            add(screenshot)
        }
        app.terminate()
    }

    func testNamedAdultAnswersDinnerAndShopperReviews() {
        launch(spanish: false)
        openPage()
        XCTAssertTrue(contains("Dani Rivera").exists)
        choose("Dinner", option: "Tacos de frijoles")
        XCTAssertTrue(contains("The question expires in 24 hours.").exists)
        tap(app.buttons["adultChecks.send"])
        counts("1/0/1/0")
        XCTAssertTrue(contains("Waiting for a reply").exists)

        switchTo("dani")
        openPage()
        XCTAssertFalse(app.buttons["adultChecks.send"].exists)
        XCTAssertTrue(contains("Tacos de frijoles").exists)
        tap(app.buttons["Save me a plate"])
        XCTAssertTrue(app.navigationBars["Review reply"].waitForExistence(timeout: 5))
        tap(app.buttons["Cancel"])
        counts("1/0/1/0")
        tap(app.buttons["Save me a plate"])
        tap(app.buttons["Send reply"])
        counts("1/1/2/0")

        switchTo("shopper")
        openPage()
        XCTAssertTrue(contains("Save me a plate").exists)
        XCTAssertTrue(contains("Set aside a dinner portion for later.").exists)
        tap(app.buttons["Review this dinner"])
        let occurrence = app.buttons["meal-change-occurrence"]
        XCTAssertTrue(occurrence.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(occurrence.label.contains("Tacos de frijoles") || (occurrence.value as? String)?.contains("Tacos de frijoles") == true)
        XCTAssertFalse(occurrence.isEnabled)
        let portions = app.steppers.firstMatch
        XCTAssertTrue(portions.exists && portions.isEnabled, app.debugDescription)
        tap(app.buttons["Cancel"])
        counts("1/1/2/0")
        tap(app.buttons["Mark reply reviewed"])
        counts("1/1/3/0")
        XCTAssertTrue(contains("Reply reviewed").exists)

        switchTo("dani")
        openPage()
        tap(app.buttons["adultChecks.correct"])
        let savedAnswer = app.buttons["Save me a plate"]
        let updatedAnswer = app.buttons["Eating elsewhere"]
        let sendUpdate = app.buttons["Send updated reply"]
        XCTAssertTrue(savedAnswer.waitForExistence(timeout: 5) && savedAnswer.isSelected)
        XCTAssertFalse(sendUpdate.isEnabled)
        tap(updatedAnswer)
        XCTAssertTrue(updatedAnswer.isSelected && sendUpdate.isEnabled)
        tap(sendUpdate)
        counts("1/1/4/0")
        switchTo("shopper")
        openPage()
        XCTAssertTrue(contains("Eating elsewhere").exists)
        XCTAssertTrue(contains("Previous reply").exists)
        tap(app.buttons["Mark reply reviewed"])
        counts("1/1/5/0")
    }

    func testInvitedDinnerKeepsTheDatedOccurrenceLockedThroughProposalAndReturn() {
        app.launchArguments = ["--ui-testing", "--adult-checks-fixture", "--invited-dinner-fixture", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        switchTo("dani")
        tap(app.buttons["household.invite.propose"])
        let back = app.buttons["household.invite.return"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(contains("December 2, 2026").waitForExistence(timeout: 10))
        XCTAssertFalse(contains("December 9, 2026").exists)
        XCTAssertFalse(app.buttons["meal-change-occurrence"].exists)
        let portions = app.steppers.firstMatch
        XCTAssertTrue(portions.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(portions.value as? String, "4")
        let increment = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "Increment", "Portions")).firstMatch
        tap(increment)
        XCTAssertEqual(portions.value as? String, "5")
        let reason = app.descendants(matching: .any).matching(identifier: "meal-change-reason").firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        // Keep the insertion point above the area the software keyboard will occupy.
        if reason.frame.midY > app.frame.midY { app.swipeUp() }
        XCTAssertTrue(reason.isHittable, app.debugDescription)
        reason.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)).tap()
        let doneID = "meal-change-keyboard-done"
        let done = app.buttons[doneID]
        XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
        reason.typeText("One more serving")
        XCTAssertEqual(reason.value as? String, "One more serving")
        tap(done)
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        tap(app.buttons["meal-change-prepare"])
        XCTAssertTrue(contains("Alex").exists)
        tap(app.buttons["meal-change-send"])
        XCTAssertTrue(back.waitForNonExistence(timeout: 10), app.debugDescription)
        let pending = app.descendants(matching: .any).matching(identifier: "household.invite.pending.55555555-5555-4555-8555-555555555555").firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(pending.label, "Pending shopper review.")
        XCTAssertTrue(app.navigationBars["Invited dinner"].exists)
        XCTAssertTrue(contains("December 2, 2026").exists)
        XCTAssertFalse(contains("December 9, 2026").exists)
        XCTAssertFalse(app.buttons["household.invite.propose"].exists)
    }

    func testSpanishInvitationReturnsToTheSameDinnerAfterCancel() {
        app.launchArguments = ["--ui-testing", "--adult-checks-fixture", "--invited-dinner-fixture", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        switchTo("dani")
        tap(app.buttons["household.invite.propose"])
        let back = app.buttons["household.invite.return"]
        XCTAssertTrue(back.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(contains("2 de diciembre de 2026").waitForExistence(timeout: 10))
        XCTAssertFalse(contains("9 de diciembre de 2026").exists)
        XCTAssertEqual(back.label, "Volver a la cena de la invitación")
        tap(back)
        XCTAssertTrue(app.buttons["household.invite.propose"].waitForExistence(timeout: 10))
        XCTAssertTrue(contains("Tacos de frijoles").exists)
        XCTAssertFalse(contains("9 de diciembre de 2026").exists)
    }

    func testSpanishCupboardAnswerRequiresNamedSeat() {
        launch(spanish: true)
        openPage()
        XCTAssertTrue(contains("Dani Rivera").exists)
        choose("Pregunta", option: "Revisar un ingrediente")
        choose("Artículo", option: "Arroz integral")
        XCTAssertTrue(contains("Paquetes en la lista de compras").exists)
        tap(app.buttons["adultChecks.send"])
        counts("1/0/1/0")

        switchTo("contributor")
        XCTAssertTrue(app.textFields["Artículo"].waitForExistence(timeout: 10) || app.buttons["household.request.review"].exists)
        XCTAssertFalse(app.buttons["household.adultChecks"].exists)
        XCTAssertFalse(contains("Arroz integral").exists)
        counts("1/0/1/0")

        switchTo("dani")
        openPage()
        XCTAssertTrue(contains("Arroz integral").exists)
        XCTAssertFalse(contains("Tacos de frijoles").exists)
        tap(app.buttons["Queda poco"])
        XCTAssertTrue(app.navigationBars["Revisar respuesta"].waitForExistence(timeout: 5))
        XCTAssertTrue(contains("Solo se comparte tu respuesta").exists)
        tap(app.buttons["Enviar respuesta"])
        counts("1/1/2/0")

        switchTo("shopper")
        openPage()
        XCTAssertTrue(contains("Queda poco").exists)
        XCTAssertTrue(contains("Revisa si los paquetes de la lista alcanzan para lo que necesitas.").exists)
        tap(app.buttons["adultChecks.openGrocery"])
        let name = app.staticTexts["sharedGrocery.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertEqual(name.label, "Arroz integral")
        XCTAssertFalse(contains("Arroz blanco").exists)
        XCTAssertTrue(contains("Queda poco").exists)
        let current = app.descendants(matching: .any).matching(identifier: "sharedGrocery.currentPacks").firstMatch
        XCTAssertTrue(current.label.contains("2") || (current.value as? String)?.contains("2") == true, app.debugDescription)
        XCTAssertFalse(app.buttons["sharedGrocery.review"].exists)
        counts("1/1/2/0")
        tap(app.buttons["sharedGrocery.keep"])
        counts("1/1/2/0")
        tap(app.buttons["Marcar como revisada"])
        counts("1/1/3/0")
        XCTAssertTrue(contains("Respuesta revisada").exists)
    }

    func testCannotCheckKeepsAmountUnknownAndWithdrawalRequiresConfirmation() {
        launch(spanish: false)
        openPage()
        choose("Question", option: "Check one ingredient")
        choose("Grocery", option: "Arroz integral")
        tap(app.buttons["adultChecks.send"])
        counts("1/0/1/0")
        switchTo("dani")
        openPage()
        tap(app.buttons["Can’t check"])
        XCTAssertTrue(contains("The shopper will know the amount is still unknown.").waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["Amount on hand (optional)"].exists)
        tap(app.buttons["Send reply"])
        counts("1/1/2/0")
        switchTo("shopper")
        openPage()
        XCTAssertTrue(contains("The amount at home is still unknown.").waitForExistence(timeout: 5))
        for control in ["adultChecks.openGrocery", "Mark reply reviewed", "adultChecks.withdraw"] {
            let action = app.buttons[control]
            XCTAssertTrue(action.waitForExistence(timeout: 5), control)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44, control)
        }
        let withdrawal = app.alerts["Withdraw this question?"]
        tap(app.buttons["adultChecks.withdraw"])
        XCTAssertTrue(withdrawal.waitForExistence(timeout: 5))
        XCTAssertTrue(contains("This removes the question and any reply").waitForExistence(timeout: 5))
        tap(withdrawal.buttons["Cancel"])
        XCTAssertTrue(withdrawal.waitForNonExistence(timeout: 5))
        counts("1/1/2/0")
        tap(app.buttons["adultChecks.withdraw"])
        XCTAssertTrue(withdrawal.waitForExistence(timeout: 5))
        tap(withdrawal.buttons["Withdraw question"])
        counts("0/0/3/0")
        XCTAssertTrue(contains("No questions for this trip yet.").waitForExistence(timeout: 5))
        switchTo("dani")
        openPage()
        XCTAssertFalse(contains("Arroz integral").exists)
    }

    func testCookingStepOfferedAndAcceptedInSpanish() {
        app.launchArguments = ["--ui-testing", "--adult-checks-fixture", "--cook-handoff-fixture", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.buttons["cookHandoff.currentStep"])
        XCTAssertTrue(contains("Dani Rivera").waitForExistence(timeout: 5))
        tap(app.buttons["cookHandoff.offer"])
        XCTAssertTrue(contains("En espera de respuesta").waitForExistence(timeout: 5))
        switchTo("contributor")
        XCTAssertFalse(app.buttons["cookHandoff.inbox"].exists)
        switchTo("dani")
        tap(app.buttons["cookHandoff.inbox"])
        XCTAssertTrue(contains("Enjuaga el arroz").waitForExistence(timeout: 5))
        tap(app.buttons["cookHandoff.accept"])
        XCTAssertTrue(contains("Marca el avance de la preparación por separado.").waitForExistence(timeout: 5))
        switchTo("shopper")
        tap(app.buttons["cookHandoff.inbox"])
        XCTAssertTrue(contains("Se encarga de este paso").waitForExistence(timeout: 5))
    }

    private func launch(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--adult-checks-fixture", "-AppleLanguages", spanish ? "(es)" : "(en)",
                               "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
    }
    private func switchTo(_ actor: String) {
        tap(app.buttons["fixture.checks." + actor])
    }
    private func counts(_ expected: String) {
        let count = app.staticTexts["fixture.checks.counts"]
        XCTAssertTrue(count.wait(for: \.label, toEqual: expected, timeout: 8), app.debugDescription)
    }
    private func openPage() {
        tap(app.buttons["household.adultChecks"])
        let questions = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@ OR label ==[c] %@",
                                                           "Questions for this trip", "Preguntas para esta compra")).firstMatch
        XCTAssertTrue(questions.waitForExistence(timeout: 12), app.debugDescription)
    }
    private func contains(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }
    private func choose(_ name: String, option: String) {
        let picker = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ",")).firstMatch
        tap(picker)
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", option)).firstMatch)
    }
    private func tap(_ element: XCUIElement) {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 2), element.isHittable { element.tap(); return }
            app.swipeUp()
        }
        XCTFail("Control unavailable: " + element.description + "\n" + app.debugDescription)
    }
}
#endif
