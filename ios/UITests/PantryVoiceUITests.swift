import UIKit
import Vision
import XCTest

/// Uses ordinary private pantry records, the shipping review controls and the system keyboard.
@MainActor final class PantryVoiceUITests: XCTestCase {
    private var app: XCUIApplication!
    private let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    }

    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 { capture("Pantry-voice-failure") }
        if app.state != .notRunning { app.terminate() }
    }

    func testEnglishMultiItemUseClarifiesTheBreadAndAmountAndSavesOnlyAfterReview() {
        openPantry(reset: true)
        let eggs = addLot("Eggs", amount: "6")
        let wheat = addLot("Wheat bread", amount: "7")
        let white = addLot("White bread", amount: "8")
        let flour = addLot("Flour", amount: "5")

        enterCommand("Hey I just used two eggs and two pieces of bread and some flour")
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        tap(element("pantry.voiceLot.1"))
        let chooseWheat = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Wheat bread")).firstMatch
        let chooseWhite = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "White bread")).firstMatch
        XCTAssertTrue(chooseWheat.exists && chooseWhite.exists)
        capture("Pantry-voice-01-choose-bread")
        tap(chooseWheat)
        tap(element("pantry.voiceUnit.1"))
        tap(app.buttons["units"])
        tap(element("pantry.voiceUseAmount.2"))
        fill("1", into: "pantry.voiceAmount.2")
        dismissVoiceKeyboard()
        tap(element("pantry.voiceUnit.2"))
        tap(app.buttons["units"])
        tap(app.buttons["pantry.voicePreview"])
        let expectedReview: [(food: String, remaining: String)] = [("Eggs", "4 units"), ("Wheat bread", "5 units"), ("Flour", "4 units")]
        for (index, expected) in expectedReview.enumerated() {
            let summary = element("pantry.voiceSummary.\(index)")
            reveal(summary)
            XCTAssertTrue(summary.label.contains(expected.food) && summary.label.contains(expected.remaining), summary.label)
        }
        capture("Pantry-voice-02-reviewed-uses")
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        app.terminate()
        openPantry(reset: false)
        assertLot(eggs, contains: "4 units")
        assertLot(wheat, contains: "5 units")
        assertLot(white, contains: "8 units")
        assertLot(flour, contains: "4 units")

        enterCommand("Delete the bread, I used it all")
        tap(element("pantry.voiceLot.0"))
        tap(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "White bread")).firstMatch)
        tap(app.buttons["pantry.voicePreview"])
        let removal = element("pantry.voiceSummary.0")
        reveal(removal)
        XCTAssertTrue(removal.label.contains("0 units"), removal.label)
        tap(app.buttons["pantry.voiceCancel"])
        assertLot(white, contains: "8 units")
        assertLot(wheat, contains: "5 units")
    }

    func testOneUnknownCountCanWaitAndAnInvalidLabelDoesNotDeduct() {
        openPantry(reset: true)
        let id = addLot("Cabbage", amount: "")
        tap(app.buttons["pantry.recheck"])
        let later = app.buttons["pantry.recheck.later"]
        reveal(later)
        capture("One uncertain count")
        tap(later)
        XCTAssertFalse(app.buttons["pantry.recheck.save"].exists)
        tap(app.buttons["pantry.recheck.done"])
        reveal(app.buttons[id])
        tap(app.buttons["pantry.moreTools"])
        tap(app.buttons["pantry.leftoverLabels"])
        let code = app.textFields["leftovers.code"]
        tap(code)
        code.typeText("2222-2222-2222\n")
        tap(app.buttons["leftovers.open"])
        XCTAssertTrue(element("leftovers.noMatch").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["leftovers.claim"].exists)
        capture("Unmatched private container label")
    }

    func testDiscardReasonShowsOnNextShopAndCanBeHidden() {
        openPantry(reset: true)
        let id = addLot("Peaches", amount: "4")
        tap(app.buttons[id])
        tap(app.buttons["pantry.discarded"])
        tap(app.buttons["pantry.discardChoices"])
        tap(app.buttons["Too much"])
        let reason = element("pantry.discardReason")
        XCTAssertEqual(reason.value as? String, "Too much")
        capture("Choose an optional reason")
        tap(app.buttons["Review discard"])
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        tap(app.tabBars.buttons["Shop"])
        let entry = element("quickGrocery.name")
        tap(entry)
        entry.typeText("Peaches\n")
        XCTAssertTrue(app.buttons["quickGrocery.undo"].waitForExistence(timeout: 8))
        tap(app.buttons["quickGrocery.dismissKeyboard"])
        tap(app.buttons["openPickupList"])
        let reminder = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shop.lastDiscard.")).firstMatch
        XCTAssertTrue(reminder.waitForExistence(timeout: 8))
        XCTAssertTrue(reminder.label.contains("Too much"))
        capture("Next purchase reminder")
        tap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "shop.hideDiscard.")).firstMatch)
        XCTAssertTrue(reminder.waitForNonExistence(timeout: 8))
    }

    func testDiscardHistoryKeepsTheReasonAndShowsOneEventAfterRelaunch() {
        openPantry(reset: true)
        let id = addLot("Peaches", amount: "4")
        tap(app.buttons[id])
        tap(app.buttons["pantry.discarded"])
        let reason = element("pantry.discardReason")
        tap(reason)
        reason.typeText("Bruised on the way home")
        tap(app.buttons["Review discard"])
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons["History"])
        let link = app.buttons["records.foodDiscarded"]
        XCTAssertTrue(link.waitForExistence(timeout: 12))
        tap(link)
        let events = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "pantry.discardEvent."))
        XCTAssertTrue(events.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events.firstMatch.label.contains("Bruised on the way home"))
        capture("History — One discard with its original reason")
    }

    func testHistoryFindsOneUnmeasuredUseAfterColdReturnEnglish() {
        verifyUnmeasuredUseFromHistory(spanish: false)
    }

    func testHistoryFindsOneUnmeasuredUseAfterColdReturnMexicanSpanish() {
        verifyUnmeasuredUseFromHistory(spanish: true)
    }

    private func verifyUnmeasuredUseFromHistory(spanish: Bool) {
        openPantry(reset: true, spanish: spanish, locale: spanish ? "es_MX" : "en_US")
        let name = spanish ? "Leche de avena" : "Oat milk"
        _ = addLot(name, amount: "")
        _ = addLot(spanish ? "Leche entera" : "Whole milk", amount: "")
        let words = spanish ? "Usé un poco de leche de avena" : "I used some oat milk"
        enterCommand(words)
        assertTranscript(words)
        tap(app.buttons["pantry.voicePreview"])
        let summary = element("pantry.voiceSummary.0")
        reveal(summary)
        XCTAssertTrue(summary.label.contains(spanish ? "Se registrará un uso" : "One use will be recorded"), summary.label)
        XCTAssertTrue(summary.label.contains(spanish ? "Se desconoce cuánto queda" : "Amount remaining unknown"), summary.label)
        let locale = spanish ? "es-MX" : "en-US"
        capture("Food used - unknown quantity preview - " + locale)
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-test-workspace" }
        app.launch()
        tap(app.tabBars.buttons[spanish ? "Historial" : "History"])
        let link = app.buttons["records.foodUsed"]
        let expected = NSPredicate(format: "enabled == true AND label CONTAINS %@ AND label CONTAINS %@", name, spanish ? "Usé un poco" : "Used some")
        expectation(for: expected, evaluatedWith: link)
        waitForExpectations(timeout: 12)
        reveal(link)
        capture("Food used - History after cold return - " + locale)
        tap(link)
        let count = element("pantry.usageCount")
        reveal(count)
        XCTAssertTrue(count.label.hasSuffix(", 1") || count.value as? String == "1", count.debugDescription)
        let batchName = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", name, name + ", ")).firstMatch
        XCTAssertTrue(batchName.exists, app.debugDescription)
        let event = element("pantry.usageEvent.0")
        reveal(event)
        XCTAssertTrue(event.label.contains(spanish ? "Usé un poco" : "Used some"), event.debugDescription)
        XCTAssertFalse(element("pantry.usageEvent.1").exists)
        capture("Food used - exact batch history - " + locale)
    }

    func testSpanishBalanceHistoryClosesAndReopensWithoutRecordingAUse() {
        openPantry(reset: true, spanish: true)
        let lotID = addLot("Ajonjolí", amount: "2")
        let question = "¿Cuánto ajonjolí me queda en la alacena?"
        enterCommand(question)
        for _ in 0..<2 {
            tap(app.buttons["Historial de uso · Alacena"])
            let count = app.staticTexts["pantry.usageCount"]
            reveal(count, needsTap: false)
            XCTAssertTrue(count.label.hasSuffix(", 0") || count.value as? String == "0", count.debugDescription)
            tap(app.buttons["pantry.balanceHistoryClose"])
            assertTranscript(question)
            XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        }
        app.terminate()
        openPantry(reset: false, spanish: true)
        assertLot(lotID, contains: "2 unidades")
    }

    func testSpanishDateQuestionDistinguishesThePrintedWordingFromMissingEvidence() {
        openPantry(reset: true, spanish: true)
        let recorded = addLot("Salsa de tomate clásica", amount: "2")
        let unrecorded = addLot("Salsa de tomate picante", amount: "3")
        tap(app.buttons[recorded])
        tap(app.buttons["pantry.packageDate"])
        let wording = "CONSUMIR PREFERENTEMENTE ANTES DE 03/04"
        fill(wording, into: "packageDate.wording")
        let done = app.buttons["packageDate.done"]
        if done.exists { tap(done) }
        // Leave both possible interpretations unselected. Only the literal label should survive reopening.
        reveal(app.buttons["4 de marzo"])
        reveal(app.buttons["3 de abril"])
        XCTAssertFalse(app.textFields["packageDate.year"].exists)
        tap(app.buttons["packageDate.save"])
        let original = "Texto impreso original"
        let printedWording = app.descendants(matching: .any).matching(NSPredicate(format:
            "label == %@ OR (label == %@ AND value == %@)", original + ", " + wording, original, wording)).firstMatch
        reveal(printedWording)
        app.terminate()
        openPantry(reset: false, spanish: true)
        for (id, name) in [(recorded, "Salsa de tomate clásica"), (unrecorded, "Salsa de tomate picante")] {
            let question = "¿Está vencida mi salsa de tomate?"
            enterCommand(question)
            XCTAssertTrue(app.navigationBars["Dictar o escribir"].exists)
            assertTranscript(question)
            XCTAssertFalse(element("pantry.voiceOriginal.0").exists)
            XCTAssertFalse(element("pantry.voiceDateResult").exists)
            let picker = app.buttons["pantry.voiceLot.0"]
            reveal(picker)
            picker.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            let choice = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[cd] %@", name + " · ")).firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            tap(choice)
            XCTAssertTrue(picker.label.localizedCaseInsensitiveContains(name), picker.label)
            tap(app.buttons["pantry.voiceDate"])
            let result = element("pantry.voiceDateResult")
            XCTAssertTrue(result.waitForExistence(timeout: 10))
            reveal(result)
            let noQuality = app.staticTexts["No hay un periodo de calidad verificado de FoodKeeper para este lote."]
            reveal(noQuality)
            if id == recorded {
                XCTAssertTrue(printedWording.exists, app.debugDescription)
                capture("Pantry-voice-03-fecha-impresa")
            } else {
                XCTAssertFalse(printedWording.exists)
                XCTAssertTrue(app.staticTexts["No hay una fecha impresa verificada para este envase."].exists, app.debugDescription)
                tap(app.buttons["pantry.voiceAddLabel"])
                let newWording = "CONSUMIR PREFERENTEMENTE ANTES DE 05/06"
                fill(newWording, into: "packageDate.wording")
                if app.buttons["packageDate.done"].exists { tap(app.buttons["packageDate.done"]) }
                tap(app.buttons["packageDate.save"])
                let saved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value == %@", newWording, newWording)).firstMatch
                XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(picker.label.localizedCaseInsensitiveContains(name), picker.label)
            }
            XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
            app.terminate()
            openPantry(reset: false, spanish: true)
        }
        assertLot(recorded, contains: "2 unidades")
        assertLot(unrecorded, contains: "3 unidades")
    }

    func testSpanishLargestTextChoosesTheRefrigeratedBatchFromTiedCheckDates() {
        openPantry(reset: true, spanish: true, locale: "es_MX")
        let name = "Lentejas verdes de la abuela"
        let first = addLot(name, amount: "2")
        let second = addLot(name, amount: "7", location: "Refrigerador", excluding: first)
        XCTAssertNotEqual(first, second)
        let day = Date()
        let formatter = DateFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "es_MX")
        calendar.timeZone = .current
        formatter.locale = calendar.locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateStyle = .long
        for (id, amount) in [(first, "2 unidades"), (second, "7 unidades")] {
            tapPantryEntry(app.buttons[id], above: app.buttons["pantry.add"], captureVisibleRow: id == second)
            let summary = element("pantry.lotSummary")
            XCTAssertTrue(summary.waitForExistence(timeout: 8))
            XCTAssertTrue(summary.label.contains(amount), summary.label)
            tap(app.buttons["pantry.digest.checkDate"])
            app.chooseCalendarDay(day, from: Date(), in: app.datePickers.firstMatch, formatter: formatter, tap: tap)
            tap(app.buttons["pantry.digest.saveDate"])
            let status = element("pantry.digest.dateStatus")
            XCTAssertTrue(status.waitForExistence(timeout: 8))
            XCTAssertEqual(status.label, "Se guardó la fecha de revisión.")
            let setup = app.buttons["pantry.digest.setupFromDate"]
            reveal(setup)
            XCTAssertEqual(setup.label, "Configurar avisos diarios")
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(summary.waitForExistence(timeout: 8))
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Mi despensa"].waitForExistence(timeout: 8))
        }
        reveal(app.buttons["pantry.digest"])
        capture("Pantry - lotes y cantidades por ubicación")
        app.terminate()
        openPantry(reset: false, spanish: true, accessibilityText: true, locale: "es_MX", readyButton: "pantry.add")
        let card = app.buttons["pantry.digest"]
        let heading = element("pantry.digest.heading")
        reveal(heading, needsTap: false)
        let expectedDay = formatter.calendar.isDateInToday(day) ? "Revisar hoy" : "Revisión del"
        XCTAssertTrue(heading.label.contains(expectedDay) && heading.label.contains(name), heading.label)
        XCTAssertTrue(heading.label.contains("2 lotes"), heading.label)
        for (id, location, amount) in [(first, "Alacena", "2 unidades"), (second, "Refrigerador", "7 unidades")] {
            let preview = element(id.replacingOccurrences(of: "pantry.lot.", with: "pantry.digest.preview."))
            reveal(preview)
            XCTAssertTrue(preview.label.contains(location) && preview.label.contains(amount), preview.label)
            XCTAssertTrue(preview.label.contains("Tu fecha de revisión"), preview.label)
        }
        capture("Pantry - cantidades de ambos lotes en la portada AX5")
        let add = app.buttons["pantry.add"]
        let receipt = app.buttons["pantry.receipt"]
        reveal(add)
        XCTAssertEqual(add.label, "Añadir alimento")
        XCTAssertTrue(receipt.exists)
        capture("Pantry - acciones de alimento y recibo AX5")
        reveal(card)
        XCTAssertEqual(card.label, "Elige un lote")
        XCTAssertGreaterThanOrEqual(card.frame.height, 44)
        tap(card)
        let shelf = app.buttons["pantry.digest.batch." + first.replacingOccurrences(of: "pantry.lot.", with: "")]
        reveal(shelf, needsTap: false)
        XCTAssertTrue(shelf.label.contains("2 unidades") && shelf.label.contains("Alacena"), shelf.label)
        let suffix = second.replacingOccurrences(of: "pantry.lot.", with: "")
        let cold = app.buttons["pantry.digest.batch." + suffix]
        reveal(cold)
        XCTAssertTrue(cold.label.contains("Refrigerador") && cold.label.contains(name), cold.label)
        XCTAssertTrue(cold.label.contains("Fecha que elegiste para revisar"), cold.label)
        capture("Pantry - elegir el lote del refrigerador AX5")
        tap(cold)
        let balance = element("tonight.batch.available")
        reveal(balance, needsTap: false)
        XCTAssertTrue((balance.label + " " + (balance.value as? String ?? "")).contains("7"), balance.debugDescription)
        app.navigationBars.buttons.firstMatch.tap()
        reveal(cold, needsTap: false)
        XCTAssertTrue(cold.exists)
    }

    func testPantryAmountAsksAboutAmbiguousCommaBeforeReview() {
        openPantry(reset: true, spanish: true, locale: "es_MX")
        tap(app.buttons["pantry.setup.firstFood"])
        let name = app.textFields["pantry.foodName"]
        tap(name)
        name.typeText("Manzanas\n")
        let amount = app.textFields["pantry.amount"]
        tap(amount)
        amount.typeText("2,000\n")
        app.choosePantryPlace()
        let review = app.navigationBars.buttons["pantry.review"]
        tap(review)
        let error = app.staticTexts["pantry.amountError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("2500") && error.label.contains("2.5"), error.label)
        XCTAssertEqual(amount.value as? String, "2,000")
        XCTAssertFalse(app.buttons["pantry.confirm"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        capture("Pantry - ambiguous quantity stays editable")
        amount.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 5))
        amount.typeText("2,5\n")
        XCTAssertEqual(amount.value as? String, "2,5")
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))
        tap(review)
        XCTAssertTrue(app.buttons["pantry.confirm"].waitForExistence(timeout: 8))
        XCTAssertTrue(element("pantry.lotSummary").label.contains("2,5"))
        capture("Pantry - decimal quantity ready for review")
    }

    func testSpanishLargeTextCanEditManualPreviewAndLeaveStockEmpty() {
        openPantry(reset: true, spanish: true, accessibilityText: true, locale: "es_MX")
        tap(app.buttons["pantry.setup.firstFood"])
        let heading = app.staticTexts["pantry.foodEditorHeading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.label, "Añadir alimento")
        XCTAssertTrue(app.frame.contains(heading.frame))
        let bar = app.navigationBars.containing(.button, identifier: "pantry.review").firstMatch
        XCTAssertTrue(bar.buttons["Cancelar"].isHittable)
        XCTAssertTrue(bar.buttons["pantry.review"].exists)
        capture("Kitchen 2 - añadir alimento AX5")
        let name = app.textFields["pantry.foodName"]
        tap(name)
        // Keep the name and amount in one input session. Dismissing and
        // reopening the keyboard here can strand XCTest waiting for animation.
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        name.typeText("Frijoles negros")
        // On a cold keyboard the accessibility value can still be the
        // placeholder in the first snapshot after typeText returns.
        let named = expectation(for: NSPredicate(format: "value == %@", "Frijoles negros"), evaluatedWith: name)
        wait(for: [named], timeout: 8)
        XCTAssertTrue(app.buttons["pantry.editorDone"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        let amount = app.textFields["pantry.amount"]
        reveal(amount, fullyVisible: true)
        // The accessible row includes the wrapped Spanish label above the outlined input.
        let input = amount.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        XCTAssertTrue(app.frame.contains(input.screenPoint))
        input.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        amount.typeText("3")
        let counted = expectation(for: NSPredicate(format: "value == %@", "3"), evaluatedWith: amount)
        wait(for: [counted], timeout: 8)
        XCTAssertTrue(app.buttons["pantry.keyboardPlace"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.choosePantryPlace()
        // UIKit can retain dismissed input nodes in the accessibility tree.
        // Both the toolbar and the software keyboard must stop accepting taps.
        let done = app.buttons["pantry.editorDone"]
        let keyboard = app.keyboards.firstMatch
        let resigned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (!done.exists || !done.isHittable) && (!keyboard.exists || !keyboard.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [resigned], timeout: 8), .completed)
        XCTAssertTrue(app.buttons["pantry.review"].isEnabled)
        tap(app.buttons["pantry.review"])
        let edit = app.buttons["pantry.cancelReview"]
        reveal(edit)
        XCTAssertEqual(edit.label, "Editar datos")
        let location = element("pantry.reviewLocation")
        XCTAssertTrue(location.label.contains("Lugar de almacenamiento"), location.label)
        XCTAssertTrue(location.label.contains("Alacena"), location.label)
        capture("Kitchen 2 - vista previa de frijoles AX5")
        tap(edit)
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "3")
        // Editing returns to the quantity the shopper just changed. The name is above it at AX5.
        let returnedForm = app.collectionViews.containing(.textField, identifier: "pantry.amount").firstMatch
        for _ in 0..<3 where !name.exists { returnedForm.swipeDown() }
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertEqual(name.value as? String, "Frijoles negros")
        XCTAssertFalse(app.buttons["pantry.confirm"].exists)
        tap(bar.buttons["Cancelar"])
        app.terminate()
        openPantry(reset: false, spanish: true, accessibilityText: true, locale: "es_MX")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot.")).count, 0)
        XCTAssertTrue(app.buttons["pantry.add"].waitForExistence(timeout: 8))
    }

    func testSpanishInterruptedExactUseReturnsToCurrentShelfWithoutSaving() {
        openPantry(reset: true, spanish: true)
        let batch = addLot("Avena S7", amount: "2")
        app.terminate()
        openPantry(reset: false, spanish: true)
        tap(app.buttons[batch])
        let use = app.buttons["pantry.voiceUsedSome"]
        tap(use)
        XCTAssertTrue(app.navigationBars["Registrar uso"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["pantry.voiceUseAmount.0"].waitForExistence(timeout: 8))
        tap(app.buttons["pantry.voiceCancel"])
        XCTAssertTrue(use.wait(for: \.isHittable, toEqual: true, timeout: 8))
        tap(use)
        tap(app.buttons["pantry.voiceUseAmount.0"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText("1")
        tap(app.buttons["pantry.voiceKeyboardDone"])
        tap(app.buttons["pantry.voicePreview"])
        XCTAssertTrue(element("pantry.voiceSummary.0").waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["pantry.voiceConfirm"].exists)
        tap(app.buttons["pantry.voiceEdit"])
        let amount = app.textFields["pantry.voiceAmount.0"]
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "1")
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        tap(app.buttons["pantry.voicePreview"])
        let preview = element("pantry.voiceSummary.0")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(preview.label.contains("Avena S7"), preview.label)
        capture("Kitchen 2 - revisar consumo privado")
        XCUIDevice.shared.press(.home)
        app.activate()
        let closed = element("pantry.use.interrupted")
        XCTAssertTrue(closed.waitForExistence(timeout: 10))
        XCTAssertTrue(closed.label.contains("no hubieras confirmado"), closed.label)
        XCTAssertFalse(element("pantry.voiceSummary.0").exists)
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        let returnButton = app.buttons["pantry.use.backToItem"]
        XCTAssertEqual(returnButton.label, "Volver al alimento de la despensa")
        XCTAssertTrue(returnButton.isHittable)
        let bar = app.navigationBars["Registrar uso"]
        XCTAssertTrue(bar.exists)
        XCTAssertGreaterThanOrEqual(closed.frame.minY, bar.frame.maxY - 1)
        XCTAssertGreaterThanOrEqual(returnButton.frame.height, 44)
        returnButton.tap()
        XCTAssertTrue(closed.waitForNonExistence(timeout: 8))
        let guidance = element("pantry.lot.returnGuidance")
        XCTAssertTrue(guidance.waitForExistence(timeout: 8))
        XCTAssertEqual(guidance.label, "Usa el botón Atrás para volver a Mi despensa y abrir el alimento de nuevo.")
        XCTAssertFalse(app.staticTexts["Desbloquea el espacio privado autorizado para ver los alimentos de la despensa."].exists)
        XCTAssertFalse(app.buttons["pantry.voiceUsedSome"].exists)
        let itemBar = app.navigationBars["Alimento de la despensa"]
        XCTAssertTrue(guidance.isHittable)
        XCTAssertGreaterThanOrEqual(guidance.frame.minY, itemBar.frame.maxY - 1)
        XCTAssertLessThan(guidance.frame.maxY, app.frame.midY)
        let back = itemBar.buttons.element(boundBy: 0)
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(guidance.waitForNonExistence(timeout: 8))
        let tabs = app.tabBars.firstMatch
        for tab in ["Compras", "Despensa", "Cenas", "Historial"] {
            XCTAssertTrue(tabs.buttons[tab].wait(for: \.isHittable, toEqual: true, timeout: 8), tab)
        }
        XCTAssertTrue(app.buttons["pantry.add"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        assertLot(batch, contains: "2 unidades")
        tap(app.buttons[batch])
        tap(app.buttons["pantry.usageHistory"])
        let count = element("pantry.usageCount")
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(count.label.contains("0") || (count.value as? String)?.contains("0") == true)
        XCTAssertFalse(element("pantry.usageEvent.0").exists)
        tap(tabs.buttons["Compras"])
        XCTAssertTrue(tabs.buttons["Compras"].isSelected)
        tap(tabs.buttons["Despensa"])
        XCTAssertTrue(tabs.buttons["Despensa"].isSelected)
        XCTAssertTrue(count.waitForExistence(timeout: 8))
    }

    func testEnglishLowStockKeepsItsWordingAndOffersRestockingSeparately() {
        checkLowStock(spanish: false)
    }

    func testSpanishLargestTextExactAmountOpensVisibleAndReadyForTyping() {
        openPantry(reset: true, spanish: true)
        let eggs = addLot("Huevos", amount: "8")
        app.terminate()
        openPantry(reset: false, spanish: true, accessibilityText: true, locale: "es_MX")
        let batch = app.buttons[eggs]
        reveal(batch)
        tap(batch)
        let use = app.buttons["pantry.voiceUsedSome"]
        reveal(use)
        tap(use)
        let exact = app.buttons["pantry.voiceUseAmount.0"]
        reveal(exact)
        let keyboard = app.keyboards.firstMatch
        XCTAssertFalse(keyboard.exists)
        tap(exact)

        let field = element("pantry.voiceAmount.0")
        let done = app.buttons["pantry.voiceKeyboardDone"]
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        let visibleAmount = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard field.exists, field.isHittable, done.exists, keyboard.exists else { return false }
            let top = self.app.navigationBars.firstMatch.frame.maxY
            let bottom = min(keyboard.frame.minY, done.frame.minY)
            return field.frame.maxY <= bottom + 2 && field.frame.maxY - max(field.frame.minY, top) >= 44
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visibleAmount], timeout: 8), .completed, app.debugDescription)
        app.typeText("2")
        XCTAssertEqual(field.value as? String, "2")
        capture("Cantidad utilizada visible al escribir con texto de accesibilidad")
        tap(done)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        let preview = app.buttons["pantry.voicePreview"]
        reveal(preview)
        tap(preview)
        let summary = element("pantry.voiceSummary.0")
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("6 unidades"), summary.label)
    }

    func testSpanishLargeTextKeepsPantryInputAndClarificationVisible() throws {
        openPantry(reset: true, spanish: true, accessibilityText: true, locale: "es_MX", startWithTools: true)
        tapPantryEntry(app.pantryToolButton("pantry.voiceEntry"))
        let words = "Gasté dos huevos y un poco de harina. Me queda menos de media botella de kétchup. Se acabó el pan blanco."
        let field = element("pantry.voiceText")
        let review = app.buttons["pantry.voiceReview"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        let fullPrompt = "¿Qué usaste o qué quieres consultar?"
        XCTAssertEqual(field.label, fullPrompt)
        let initialField = field.frame.intersection(app.frame)
        XCTAssertGreaterThanOrEqual(initialField.height, 44)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: initialField.midX - app.frame.minX, dy: initialField.midY - app.frame.minY)).tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))

        func editorViewport() -> CGRect {
            let top = app.navigationBars.firstMatch.frame.maxY
            let bottom = min(review.frame.minY, keyboard.frame.minY)
            return CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: max(0, bottom - top))
        }
        func editorFits() -> Bool {
            guard field.exists, field.isHittable, review.exists, keyboard.exists else { return false }
            let frame = field.frame
            return frame.height > 0 && editorViewport().insetBy(dx: -1, dy: -1).contains(frame) &&
                review.frame.height < app.frame.height / 4
        }
        func visibleLines(_ evidenceName: String) throws -> [String] {
            let screenshot = app.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = evidenceName
            attachment.lifetime = .keepAlways
            add(attachment)
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width
            let visibleEditor = field.frame.intersection(editorViewport())
            let crop = try XCTUnwrap(image.cropping(to: visibleEditor.offsetBy(dx: -app.frame.minX, dy: -app.frame.minY)
                .applying(CGAffineTransform(scaleX: scale, y: scale))))
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .fast
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: crop).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }
        let firstFocus = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in editorFits() }, object: nil)
        let initiallyVisible = XCTWaiter.wait(for: [firstFocus], timeout: 5) == .completed
        let promptLines = try visibleLines("Spanish pantry editor on first focus")
        XCTAssertTrue(promptLines.contains { $0.range(of: "Escribe aquí", options: [.caseInsensitive, .diacriticInsensitive]) != nil },
                      "The complete prompt should fit on one line. Visible lines: \(promptLines)")
        XCTAssertEqual(field.label, fullPrompt)

        // Send input to the current responder without a second tap or an XCTest scroll.
        app.typeText(words)
        XCTAssertEqual(field.value as? String, words)
        let visibleWords = try visibleLines("Spanish pantry editor at the end of a wrapped instruction").joined(separator: " ")
        let finalWordVisible = visibleWords.localizedCaseInsensitiveContains("blanco")
        let stillFits = editorFits()
        XCTAssertTrue(initiallyVisible && stillFits && finalWordVisible,
                      "Complete field visible on focus: \(initiallyVisible), after typing: \(stillFits). Visible words: \(visibleWords)")
        review.tap()
        let message = element("pantry.voiceStatus")
        let messageVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard message.exists, message.isHittable, !keyboard.exists else { return false }
            return message.frame.minY >= self.app.navigationBars.firstMatch.frame.maxY - 2 &&
                message.frame.minY < self.app.frame.midY
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [messageVisible], timeout: 8), .completed)
        XCTAssertTrue(message.label.contains("La despensa sigue igual"))
        XCTAssertEqual(field.value as? String, words)
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
    }

    func testSpanishAccessibilityStorageFilterDisplaysAndChangesTheFullSelection() throws {
        openPantry(reset: true, spanish: true, accessibilityText: true, locale: "es_MX", startWithTools: true)
        tap(app.pantryToolsNavigationBar.buttons.firstMatch)
        let filter = app.buttons["pantry.locationFilter"]
        reveal(filter, fullyVisible: true)
        XCTAssertEqual(filter.label, "Filtrar por lugar")
        XCTAssertEqual(filter.value as? String, "Todos los lugares")

        func visibleText(of element: XCUIElement, named name: String) throws -> String {
            let screenshot = element.screenshot()
            let attachment = XCTAttachment(screenshot: screenshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["es-ES"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: try XCTUnwrap(screenshot.image.cgImage)).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }

        func assertSelection(_ value: String, file: StaticString = #filePath, line: UInt = #line) {
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: filter)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, file: file, line: line)
        }

        func words(in text: String) -> [Substring] {
            // Dynamic Type can hyphenate a word and Vision can read the picker chevrons as a separate symbol.
            let unwrapped = text.replacingOccurrences(of: #"(?<=\p{L})[-\u2010\u2011\u00AD]\s+(?=\p{L})"#,
                                                      with: "", options: .regularExpression)
            return unwrapped.split(whereSeparator: \.isWhitespace).filter { token in
                !token.allSatisfy { $0.isSymbol || $0.isPunctuation }
            }
        }

        let visible = try visibleText(of: filter, named: "Spanish storage filter at accessibility size")
        XCTAssertEqual(words(in: visible), ["Filtrar", "por", "lugar", "Todos", "los", "lugares"], visible)

        let refrigerator = app.buttons["Refrigerador"]
        filter.tap()
        XCTAssertTrue(refrigerator.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(refrigerator.isHittable)
        refrigerator.tap()
        assertSelection("Refrigerador")
        reveal(filter, fullyVisible: true)
        let renderedValue = filter.staticTexts["Refrigerador"]
        XCTAssertTrue(renderedValue.waitForExistence(timeout: 5), app.debugDescription)
        let selectedText = try visibleText(of: renderedValue, named: "Spanish selected refrigerator value")
        XCTAssertEqual(words(in: selectedText), ["Refrigerador"], selectedText)

        let cancel = app.buttons["pantry.cancelLocationFilter"]
        filter.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(cancel.label, "Cancelar")
        XCTAssertTrue(cancel.isHittable)
        XCTAssertTrue(refrigerator.isSelected)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        assertSelection("Refrigerador")

        let findExisting = app.pantryToolButton("pantry.findPack")
        reveal(findExisting)
        XCTAssertTrue(findExisting.label.contains("Buscar un producto que ya tengo"), findExisting.label)
        let scanToAdd = app.buttons["pantry.productBatch"]
        reveal(scanToAdd)
        XCTAssertTrue(scanToAdd.label.contains("Escanear productos para agregar"), scanToAdd.label)
        XCTAssertFalse(filter.isHittable, "The directory is a separate destination.")
        tap(app.pantryToolsNavigationBar.buttons.firstMatch)
        assertSelection("Refrigerador")
        reveal(filter, fullyVisible: true)

        let allLocations = app.buttons["Todos los lugares"]
        filter.tap()
        XCTAssertTrue(allLocations.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(allLocations.isHittable)
        allLocations.tap()
        assertSelection("Todos los lugares")
    }

    func testSpanishLowStockKeepsItsWordingAndOffersRestockingSeparately() {
        checkLowStock(spanish: true)
    }

    private func checkLowStock(spanish: Bool) {
        let name = spanish ? "Kétchup" : "Ketchup"
        let used = spanish ? "Usé como la mitad de la botella de kétchup" : "I used about half the bottle of ketchup"
        let low = spanish ? "Me queda poco kétchup, me queda menos de media botella"
                          : "I'm running low on ketchup, I have less than half a bottle left"
        openPantry(reset: true, spanish: spanish)
        let id = addLot(name, amount: "3")

        // A fraction used tells the app nothing about the stock still present.
        enterCommand(used)
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        let remaining = app.buttons["pantry.voiceRemaining.0"]
        reveal(remaining)
        remaining.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapRemainingChoice(spanish ? "No lo sé" : "Not sure", spanish: spanish, wholeBatch: true)
        let unchanged = element("pantry.voiceStatus")
        reveal(unchanged)
        XCTAssertEqual(unchanged.label, spanish ? "No seleccionaste ningún cambio para la despensa." : "No pantry changes selected.")
        XCTAssertFalse(app.buttons["pantry.voicePreview"].exists)
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        capture(spanish ? "Pantry-voice-sin-cambios" : "Pantry-voice-no-changes")
        tap(app.buttons["pantry.voiceCancel"])
        assertLot(id, contains: spanish ? "3 unidades" : "3 units")
        XCTAssertTrue(app.tabBars.firstMatch.isHittable)

        let about = spanish ? "Me queda como media botella de kétchup" : "I have about half a bottle of ketchup left"
        enterCommand(about)
        assertTranscript(about)
        if !spanish {
            tap(element("pantry.voiceTranscript"))
            let input = element("pantry.voiceText")
            XCTAssertTrue(input.waitForExistence(timeout: 8))
            XCTAssertEqual(input.value as? String, about)
            dismissVoiceKeyboard()
            tap(app.buttons["pantry.voiceReview"])
        }
        tap(app.buttons["pantry.voicePreview"])
        XCTAssertTrue(element("pantry.voiceSummary.0").waitForExistence(timeout: 8))
        tap(app.buttons["pantry.voiceCancel"])
        assertLot(id, contains: spanish ? "3 unidades" : "3 units")

        enterCommand(low)
        assertTranscript(low)
        tap(app.buttons["pantry.voicePreview"])
        let summary = element("pantry.voiceSummary.0")
        reveal(summary)
        capture(spanish ? "Pantry-voice-05-poco-ketchup" : "Pantry-voice-04-low-ketchup")
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        let saved = element("pantry.voiceSavedWording.0")
        reveal(saved)
        let observation = spanish ? "menos de media botella" : "less than half a bottle left"
        XCTAssertTrue(saved.label.localizedCaseInsensitiveContains(observation), saved.label)
        reveal(element("pantry.restock.review"))
        reveal(element("pantry.restock.checkDate"))
        XCTAssertFalse(system.alerts.firstMatch.exists)
        if !spanish {
            tap(app.buttons["pantry.restock.review"])
            let proposed = element("ledgerImportText")
            XCTAssertTrue(proposed.waitForExistence(timeout: 10))
            XCTAssertEqual(proposed.value as? String, name)
            tap(app.navigationBars.buttons["Close"])
            XCTAssertTrue(proposed.waitForNonExistence(timeout: 8))
            tap(app.buttons["pantry.restock.checkDate"])
            XCTAssertTrue(app.buttons["pantry.digest.saveDate"].waitForExistence(timeout: 8))
            XCTAssertFalse(system.alerts.firstMatch.exists)
        }

        app.terminate()
        openPantry(reset: false, spanish: spanish, expectEmptyShop: true)
        assertLot(id, contains: spanish ? "(estimación)" : "(estimate)")
        assertLot(id, contains: observation)
    }

    func testEnglishSavedUseCanOpenCloseAndReopenItsPersonalCheckDay() {
        checkSavedUseDate(spanish: false)
    }

    func testSpanishSavedUseCanOpenCloseAndReopenItsPersonalCheckDay() {
        checkSavedUseDate(spanish: true)
    }

    private func checkSavedUseDate(spanish: Bool) {
        let name = spanish ? "Arroz integral" : "Brown rice"
        let words = spanish ? "Usé arroz integral, creo que queda un poco." : "I used some brown rice."
        openPantry(reset: true, spanish: spanish)
        let lotID = addLot(name, amount: "2")
        tapPantryEntry(app.pantryToolButton("pantry.voiceEntry"))
        fill(words, into: "pantry.voiceText")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let reviewWords = app.buttons["pantry.voiceReview"]
        let keyboard = app.keyboards.firstMatch
        let reviewAboveKeyboard = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard keyboard.exists, reviewWords.exists, reviewWords.isHittable else { return false }
            let button = reviewWords.frame
            return button.height > 0 && button.maxY <= keyboard.frame.minY + 2
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reviewAboveKeyboard], timeout: 8), .completed, app.debugDescription)
        reviewWords.tap()
        let picker = app.buttons["pantry.voiceRemaining.0"]
        XCTAssertTrue(picker.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 8))
        assertTranscript(words)
        reveal(picker)
        picker.tap()
        tapRemainingChoice(spanish ? "Queda menos de la mitad" : "Less than half left", spanish: spanish)
        tap(app.buttons["pantry.voicePreview"])
        assertTranscript(words)
        tap(app.buttons["pantry.voiceConfirm"])
        let saved = element("pantry.voiceSaved")
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        let checkDay = app.buttons["pantry.restock.checkDate"]
        reveal(checkDay)
        tap(checkDay)
        let saveDate = app.buttons["pantry.digest.saveDate"]
        XCTAssertTrue(saveDate.waitForExistence(timeout: 8), app.debugDescription)
        tap(app.buttons["pantry.restock.closeDigest"])
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        reveal(checkDay)
        tap(checkDay)
        XCTAssertTrue(saveDate.waitForExistence(timeout: 8))
        tap(saveDate)
        XCTAssertTrue(element("pantry.digest.dateStatus").waitForExistence(timeout: 8))
        XCTAssertFalse(system.alerts.firstMatch.exists)
        tap(app.buttons["pantry.restock.closeDigest"])
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        tap(app.buttons[spanish ? "Listo" : "Done"])
        XCTAssertTrue(app.pantryToolsNavigationBar.waitForExistence(timeout: 8), app.debugDescription)
        let directoryReceipt = element("pantry.tools.status")
        reveal(directoryReceipt)
        XCTAssertTrue(directoryReceipt.label.contains(name), directoryReceipt.label)
        app.terminate()
        openPantry(reset: false, spanish: spanish)
        let shelfBar = app.navigationBars[spanish ? "Mi despensa" : "My Pantry"]
        let tools = shelfBar.buttons["pantry.moreTools"]
        let meals = app.buttons["pantry.discoverMeals"]
        let mealTitle = spanish ? "¿Qué puedo preparar?" : "What can I make?"
        reveal(meals)
        XCTAssertTrue(meals.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(meals.label.contains(mealTitle), meals.label)
        XCTAssertEqual(tools.label, spanish ? "Herramientas de la despensa" : "Pantry tools")
        XCTAssertTrue(tools.isHittable)
        capture(spanish ? "Despensa con fecha, ideas y herramientas" : "Dated pantry, meal ideas and tools")
        meals.tap()
        let dinnerList = app.navigationBars[mealTitle]
        XCTAssertTrue(dinnerList.waitForExistence(timeout: 8))
        dinnerList.buttons.firstMatch.tap()
        XCTAssertTrue(shelfBar.waitForExistence(timeout: 8))
        tools.tap()
        let directory = app.pantryToolsNavigationBar
        XCTAssertTrue(directory.waitForExistence(timeout: 8))
        directory.buttons.firstMatch.tap()
        XCTAssertTrue(shelfBar.waitForExistence(timeout: 8))
        tapPantryEntry(app.buttons[lotID], above: app.buttons["pantry.add"])
        tap(app.buttons["pantry.usageHistory"])
        let count = element("pantry.usageCount")
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(count.label.contains("1") || (count.value as? String) == "1", count.debugDescription)
        XCTAssertTrue(element("pantry.usageEvent.0").exists)
        XCTAssertFalse(element("pantry.usageEvent.1").exists)
    }

    func testSpanishPlaceChangeNamesCurrentAndNewShelfBeforeSaveAndUndo() {
        openPantry(reset: true, spanish: true, locale: "es_MX")
        let id = addLot("Elote en lata", amount: "1", location: "Repisa")
        let batch = String(id.dropFirst("pantry.lot.".count))
        tap(app.buttons[id])
        tap(app.buttons["pantry.lot.place"])
        let selected = element("pantry.organize.selectedCount")
        XCTAssertTrue(selected.waitForExistence(timeout: 8))
        XCTAssertEqual(selected.label, "1 lote seleccionado")
        let picker = app.buttons["pantry.organize.place"]
        tap(picker)
        tap(app.buttons["pantry.place.pantry"])
        tap(app.buttons["pantry.organize.review"])
        let current = element("pantry.organize.current." + batch)
        let next = element("pantry.organize.new." + batch)
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertEqual(current.label, "Lugar actual")
        XCTAssertEqual(next.label, "Nuevo lugar")
        XCTAssertTrue((current.value as? String)?.contains("Repisa") == true, current.debugDescription)
        XCTAssertTrue((next.value as? String)?.contains("Despensa") == true, next.debugDescription)
        XCTAssertLessThan(current.frame.minY, next.frame.minY)
        let save = app.buttons["pantry.organize.save"]
        XCTAssertEqual(save.label, "Guardar nuevo lugar")
        tap(save)
        let undo = app.buttons["pantry.organize.undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertEqual(selected.label, "1 lote seleccionado")
        XCTAssertTrue((picker.value as? String)?.contains("Despensa") == true, picker.debugDescription)
        tap(undo)
        XCTAssertTrue(undo.waitForNonExistence(timeout: 8))
        XCTAssertTrue((picker.value as? String)?.contains("Repisa") == true, picker.debugDescription)
    }

    func testSpanishShelfCountOffersSavedPlacesAndOnlyChecksTheSelectedShelf() {
        openPantry(reset: true, spanish: true, locale: "es_MX")
        let corn = addLot("Elote en lata", amount: "1", location: "Repisa")
        let beans = addLot("Frijoles", amount: "2", location: "Alacena")
        tap(app.pantryToolButton("pantry.shelfCount"))
        let first = app.switches["pantry.shelf.batch." + String(corn.dropFirst("pantry.lot.".count))]
        let other = app.switches["pantry.shelf.batch." + String(beans.dropFirst("pantry.lot.".count))]
        XCTAssertTrue(first.waitForExistence(timeout: 8))
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        let filter = app.buttons["pantry.shelf.location"]
        tap(filter)
        XCTAssertFalse(app.buttons["Todos los lugares"].exists)
        tap(app.buttons["Repisa"])
        XCTAssertTrue(other.waitForNonExistence(timeout: 8))
        XCTAssertEqual(filter.value as? String, "Repisa")
        XCTAssertTrue(first.isHittable)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(first.value as? String, "1")
        tap(app.buttons["pantry.shelf.start"])
        XCTAssertTrue(app.buttons["Volver a contar"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Elote en lata"].exists)
        XCTAssertFalse(app.staticTexts["Frijoles"].exists)
        tap(app.buttons["Añadir un alimento encontrado"])
        fill("Garbanzos\n", into: "pantry.foodName")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        let place = app.buttons["pantry.foodLocation"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        XCTAssertTrue((place.value as? String)?.contains("Repisa") == true, place.debugDescription)
        tap(app.buttons["pantry.review"])
        let reviewedPlace = element("pantry.reviewLocation")
        XCTAssertTrue(reviewedPlace.waitForExistence(timeout: 8))
        XCTAssertTrue((reviewedPlace.label + (reviewedPlace.value as? String ?? "")).contains("Repisa"))
        tap(app.buttons["pantry.confirm"])
        let reviewed = app.buttons["pantry.shelf.reviewedBatches"]
        XCTAssertTrue(reviewed.waitForExistence(timeout: 10))
        tap(reviewed)
        reveal(app.staticTexts["Garbanzos"], needsTap: false)
        XCTAssertTrue(app.staticTexts["Contado de nuevo"].exists)
        tap(app.buttons["Finalizar el recuento"])
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        XCTAssertEqual(first.value as? String, "0")
        XCTAssertEqual(other.value as? String, "0")
    }

    func testSpanishShelfRecountAcceptsItsOwnCorrectionAndClearsTheFinishedSelection() {
        openPantry(reset: true, spanish: true, locale: "es_MX")
        addLot("Jitomates", amount: "4")
        tap(app.pantryToolButton("pantry.shelfCount"))
        let shelf = app.textFields["Nombre del estante (opcional)"]
        tap(shelf)
        shelf.typeText("Estante alto\n")
        let tomatoes = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Jitomates")).firstMatch
        XCTAssertTrue(tomatoes.waitForExistence(timeout: 5))
        tomatoes.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(tomatoes.value as? String, "1")
        tap(app.buttons["Iniciar el recuento"])
        tap(app.buttons["Volver a contar"])
        let amount = app.textFields["pantry.amount"]
        tap(amount)
        XCTAssertEqual(amount.value as? String, "4")
        amount.typeText(XCUIKeyboardKey.delete.rawValue + "3\n")
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let reviewed = app.buttons["pantry.shelf.reviewedBatches"]
        XCTAssertTrue(reviewed.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Este lote ha cambiado. Vuelve a revisarlo."].exists)
        tap(reviewed)
        XCTAssertTrue(app.staticTexts["3 unidades"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Contado de nuevo"].exists)
        tap(app.buttons["Finalizar el recuento"])
        XCTAssertTrue(tomatoes.waitForExistence(timeout: 8))
        XCTAssertEqual(tomatoes.value as? String, "0")
        XCTAssertNotEqual(shelf.value as? String, "Estante alto")
    }

    func testManualDecimalAndUnitSurvivePlaceAndEditBeforeSavingAnotherBatch() {
        openPantry(reset: true)
        tap(app.buttons["pantry.setup.firstFood"])
        let amount = app.textFields["pantry.amount"]
        let unit = app.buttons["pantry.foodUnit"]
        let review = app.buttons["pantry.review"]
        fill("Ground beef\n", into: "pantry.foodName")
        fill("0.5", into: "pantry.amount")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(review.isEnabled)
        tap(unit)
        XCTAssertTrue(app.buttons["pantry.unit.count"].isSelected)
        tap(app.buttons["pantry.unit.kilogram"])
        XCTAssertTrue(unit.waitForExistence(timeout: 5))
        XCTAssertEqual(unit.value as? String, "Kilograms (kg)")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pantry.foodLocation"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        app.choosePantryPlace("fridge")
        XCTAssertEqual(amount.value as? String, "0.5")
        tap(review)
        let summary = element("pantry.lotSummary")
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("0.5 kilogram"), "New-batch review preserves the typed amount: " + summary.label)
        XCTAssertTrue(element("pantry.reviewLocation").label.contains("Fridge"))
        tap(app.buttons["pantry.cancelReview"])
        XCTAssertTrue(unit.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "0.5")
        XCTAssertEqual(unit.value as? String, "Kilograms (kg)")
        XCTAssertEqual(app.buttons["pantry.foodLocation"].value as? String, "Fridge")
        tap(review)
        tap(app.buttons["pantry.confirm"])
        XCTAssertTrue(lot("Ground beef").waitForExistence(timeout: 10))

        tap(app.buttons["pantry.add"])
        tap(app.buttons["pantry.chooseExistingFood"])
        let sameFood = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                       "pantry.existingFood.", "Ground beef")).firstMatch
        tap(sameFood)
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertFalse(review.isEnabled)
        XCTAssertTrue([nil, "", amount.placeholderValue].contains(amount.value as? String))
        let reuse = app.buttons["pantry.usePreviousUnitAndPlace"]
        XCTAssertTrue(reuse.waitForExistence(timeout: 5))
        XCTAssertTrue(reuse.label.contains("Kilograms (kg)"), reuse.label)
        XCTAssertTrue(reuse.label.contains("Fridge"), reuse.label)
        tap(reuse)
        XCTAssertTrue(review.isEnabled)
        XCTAssertEqual(unit.value as? String, "Kilograms (kg)")
        XCTAssertEqual(app.buttons["pantry.foodLocation"].value as? String, "Fridge")
        XCTAssertTrue([nil, "", amount.placeholderValue].contains(amount.value as? String))

        tap(app.buttons["pantry.newFood"])
        XCTAssertFalse(review.isEnabled)
        XCTAssertEqual(unit.value as? String, "Count · Individual items")
        tap(app.buttons["pantry.chooseExistingFood"])
        tap(sameFood)
        tap(reuse)
        app.choosePantryPlace("freezer")
        tap(review)
        XCTAssertTrue(summary.waitForExistence(timeout: 8))
        XCTAssertTrue(summary.label.contains("Amount unknown"))
        XCTAssertTrue(element("pantry.reviewLocation").label.contains("Freezer"))
        tap(app.buttons["pantry.confirm"])
        XCTAssertTrue(app.buttons["pantry.confirm"].waitForNonExistence(timeout: 8))
        let batches = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                      "pantry.lot.", "Ground beef"))
        XCTAssertEqual(batches.count, 2)
    }

    func testFirstFoodReviewWithKeyboardAndFreshConsecutiveAdd() {
        checkFirstFoodAndConsecutiveAdd(spanish: false)
    }

    func testSpanishFirstFoodReviewWithKeyboardAndFreshConsecutiveAdd() {
        checkFirstFoodAndConsecutiveAdd(spanish: true)
    }

    private func checkFirstFoodAndConsecutiveAdd(spanish: Bool) {
        let first = spanish ? "Repollo" : "Cabbage"
        let unknown = spanish ? "cantidad desconocida" : "amount unknown"
        let cupboard = spanish ? "Alacena" : "Cupboard"
        let cancel = spanish ? "Cancelar" : "Cancel"
        let name = app.textFields["pantry.foodName"]
        let amount = app.textFields["pantry.amount"]
        let review = app.buttons["pantry.review"]
        let edit = app.buttons["pantry.cancelReview"]
        let confirm = app.buttons["pantry.confirm"]
        let add = app.buttons["pantry.add"]
        let lots = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pantry.lot."))

        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", spanish ? "(es)" : "(en)",
            "-AppleLocale", spanish ? "es_MX" : "en_US", "-UIPreferredContentSizeCategoryName",
            (spanish ? UIContentSizeCategory.extraLarge : UIContentSizeCategory.large).rawValue]
        app.launch()
        tap(app.pantryTab)
        tap(app.buttons["pantry.setup.firstFood"])
        let editorBar = app.navigationBars[spanish ? "Alimento" : "Add food"]
        XCTAssertTrue(editorBar.waitForExistence(timeout: 8))
        let requiredPlace = app.staticTexts["pantry.place.required"]
        XCTAssertTrue(requiredPlace.waitForExistence(timeout: 5))
        XCTAssertEqual(requiredPlace.label, spanish ? "Elige dónde guardarlo para continuar." : "Choose a storage place to continue.")
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(requiredPlace.frame.maxY, amount.frame.minY)
        tap(name)
        name.typeText(first)
        XCTAssertEqual(name.value as? String, first)
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let quickPlace = app.buttons["pantry.keyboardPlace"]
        XCTAssertTrue(quickPlace.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let locationLabel = spanish ? "Lugar de almacenamiento" : "Storage place"
        XCTAssertEqual(quickPlace.label, locationLabel)
        XCTAssertFalse(app.buttons["pantry.foodLocation"].exists)
        XCTAssertFalse(review.isEnabled)
        // The short picker title should leave the full, spoken control name intact.
        quickPlace.tap()
        let pickerBar = app.navigationBars[spanish ? "Lugar" : "Place"]
        XCTAssertTrue(pickerBar.waitForExistence(timeout: 8))
        tap(pickerBar.buttons[cancel])
        XCTAssertTrue(pickerBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(requiredPlace.waitForExistence(timeout: 5))
        XCTAssertFalse(review.isEnabled)
        XCTAssertEqual(name.value as? String, first)
        let place = app.buttons["pantry.foodLocation"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        XCTAssertEqual(place.label, locationLabel)
        app.choosePantryPlace()
        XCTAssertTrue(requiredPlace.waitForNonExistence(timeout: 5))
        XCTAssertTrue(review.isEnabled)
        review.tap()
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertTrue(edit.exists)
        XCTAssertFalse(app.staticTexts["pantryMeals.recountPreview"].exists,
                       "An ordinary pantry addition has no recipe-specific preview.")
        if spanish {
            let heading = app.staticTexts["pantry.reviewHeading"]
            XCTAssertTrue(heading.isHittable)
            XCTAssertEqual(heading.label, "Revisar alimento")
        }
        let summary = element("pantry.lotSummary")
        XCTAssertTrue(summary.label.localizedCaseInsensitiveContains(unknown), summary.debugDescription)
        tap(edit)
        XCTAssertEqual(name.value as? String, first)
        XCTAssertTrue([nil, "", amount.placeholderValue].contains(amount.value as? String))
        tap(app.navigationBars.buttons[cancel])
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertEqual(lots.count, 0)

        // Repeat from the activated empty shelf. Leave the keyboard up until Review.
        add.tap()
        app.choosePantryPlace("fridge")
        tap(name)
        name.typeText(first)
        review.tap()
        tap(confirm)
        XCTAssertTrue(add.wait(for: \.isHittable, toEqual: true, timeout: 10))
        add.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 8))
        XCTAssertTrue([nil, "", name.placeholderValue].contains(name.value as? String))
        XCTAssertTrue([nil, "", amount.placeholderValue].contains(amount.value as? String))
        tap(name)
        name.typeText("Tortillas")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.exists)
        reveal(amount, fullyVisible: true)
        XCTAssertTrue(keyboard.exists, "The amount must be reachable with the keyboard open.")
        amount.tap()
        amount.typeText("4")
        XCTAssertEqual(amount.value as? String, "4")
        XCTAssertFalse(review.isEnabled)
        app.choosePantryPlace()
        review.tap()
        let location = element("pantry.reviewLocation")
        XCTAssertTrue(location.waitForExistence(timeout: 8))
        XCTAssertTrue((location.label + (location.value as? String ?? "")).contains(cupboard))
        XCTAssertTrue(summary.label.contains("4"), summary.debugDescription)
        tap(confirm)
        XCTAssertTrue(lot("Tortillas").waitForExistence(timeout: 10))
        app.terminate()
        openPantry(reset: false, spanish: spanish, locale: spanish ? "es_MX" : "en_US")
        XCTAssertEqual(lots.count, 2)
        XCTAssertTrue(lot(first).label.localizedCaseInsensitiveContains(unknown))
        XCTAssertTrue(lot("Tortillas").label.contains(spanish ? "4 unidades" : "4 units"))
        tapPantryEntry(lot("Tortillas"), above: add)
        tap(app.buttons["pantry.recount"])
        XCTAssertTrue(amount.waitForExistence(timeout: 8))
        XCTAssertEqual(amount.value as? String, "4")
        XCTAssertFalse(name.exists)
        tap(app.navigationBars.buttons[cancel])
    }

    func testSpanishFirstFoodRecordsOneUnmeasuredUseAndKeepsMonthOnlyLabel() {
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es)", "-AppleLocale", "es_MX"]
        app.launch()
        tap(app.tabBars.buttons["Despensa"])
        tap(app.buttons["pantry.setup.firstFood"])
        let name = app.textFields["pantry.foodName"]
        tap(name)
        name.typeText("Lentejas\n")
        app.choosePantryPlace()
        tap(app.buttons["pantry.review"])
        tap(app.buttons["pantry.confirm"])
        let row = lot("Lentejas")
        tap(row)
        tap(app.buttons["pantry.voiceUsedSome"])
        tap(app.buttons["pantry.recordOneUse"])
        let history = app.buttons["pantry.usageHistory"]
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        let latest = NSPredicate(format: "label CONTAINS %@", "Usé un poco")
        expectation(for: latest, evaluatedWith: history)
        waitForExpectations(timeout: 8)
        XCTAssertTrue(element("pantry.lotSummary").label.localizedCaseInsensitiveContains("cantidad desconocida"))
        tap(history)
        XCTAssertTrue(element("pantry.usageCount").label.contains("1") || element("pantry.usageCount").value as? String == "1")
        tap(app.navigationBars.buttons.firstMatch)
        tap(app.buttons["pantry.packageDate"])
        let wording = "Consumo preferente: noviembre de 2026"
        fill(wording, into: "packageDate.wording")
        if app.buttons["packageDate.done"].exists { tap(app.buttons["packageDate.done"]) }
        XCTAssertEqual(app.switches["packageDate.hasDay"].value as? String, "0")
        tap(app.buttons["packageDate.save"])
        XCTAssertTrue(app.navigationBars["Lentejas"].waitForExistence(timeout: 8))
        app.terminate()
        openPantry(reset: false, spanish: true)
        tap(lot("Lentejas"))
        XCTAssertTrue(history.waitForExistence(timeout: 8))
        expectation(for: latest, evaluatedWith: history)
        waitForExpectations(timeout: 8)
        tap(app.buttons["pantry.packageDate"])
        XCTAssertEqual(element("packageDate.wording").value as? String, wording)
        XCTAssertEqual(app.switches["packageDate.hasDay"].value as? String, "0")
    }

    func testReturningFromConfirmedRemainingEstimateNamesTheFoodAndOriginalWording() {
        openPantry(reset: true)
        _ = addLot("Ketchup", amount: "1")
        enterCommand("My ketchup bottle is almost empty.")
        tap(app.buttons["pantry.voicePreview"])
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSavedWording.0").waitForExistence(timeout: 10))
        tap(app.buttons["Done"])
        let notice = element("pantry.status")
        XCTAssertTrue(notice.wait(for: \.label, toEqual: "Saved remaining estimate for Ketchup: almost empty", timeout: 8),
                      app.debugDescription)
    }

    func testReturningFromConfirmedFlourUseShowsTheSameReceiptOnce() {
        openPantry(reset: true)
        let flour = addLot("Flour", amount: "2")
        enterCommand("I used some flour.")
        tap(app.buttons["pantry.voicePreview"])
        tap(app.buttons["pantry.voiceConfirm"])
        let receipt = app.staticTexts.matching(NSPredicate(format: "label == %@", "Recorded one use of Flour.")).firstMatch
        XCTAssertTrue(receipt.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(receipt.identifier, "pantry.voiceSaved")
        let savedRow = app.cells.containing(.staticText, identifier: "pantry.voiceSaved").firstMatch
        XCTAssertTrue(savedRow.exists)
        XCTAssertEqual(savedRow.images.count, 0, "The receipt has a single accessible reading.")
        capture("Confirmed flour use")
        tap(app.buttons["Done"])
        let shelf = app.navigationBars["My Pantry"]
        XCTAssertTrue(shelf.waitForExistence(timeout: 8))
        XCTAssertTrue(receipt.wait(for: \.isHittable, toEqual: true, timeout: 8), app.debugDescription)
        XCTAssertEqual(receipt.identifier, "pantry.status")
        let statusRow = app.cells.containing(.staticText, identifier: "pantry.status").firstMatch
        XCTAssertTrue(statusRow.exists)
        XCTAssertEqual(statusRow.images.count, 0, "The shelf status must not announce a separate status image.")
        capture("Flour use receipt on returning to My Pantry")

        enterCommand("I used some flour.")
        tap(app.buttons["pantry.voiceCancel"])
        XCTAssertTrue(shelf.waitForExistence(timeout: 8))
        XCTAssertFalse(receipt.exists)
        XCTAssertTrue(app.buttons[flour].wait(for: \.isHittable, toEqual: true, timeout: 6))
        XCTAssertFalse(app.buttons["three.start"].exists)
        capture("First batch accessible after recording flour")
        tap(app.buttons[flour])
        tap(app.buttons["pantry.usageHistory"])
        XCTAssertTrue(element("pantry.usageEvent.0").waitForExistence(timeout: 8))
        XCTAssertFalse(element("pantry.usageEvent.1").exists)
    }

    func testLargestTextHalfLeftConfirmationHasOneAccessibleSentence() {
        openPantry(reset: true)
        let lotID = addLot("Sourdough sandwich bread", amount: "2")
        app.terminate()
        openPantry(reset: false, accessibilityText: true, locale: "en_CA")
        tap(app.buttons[lotID])
        tap(app.buttons["pantry.voiceUsedSome"])
        tap(app.buttons["pantry.voiceHalf.0"])
        tap(app.buttons["pantry.voicePreview"])
        tap(app.buttons["pantry.voiceConfirm"])

        let status = app.staticTexts["pantry.voiceSaved"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(status.label, "Recorded one use of Sourdough sandwich bread.")
    }

    func testUsedSomeFromBatchAndTypedUseProduceTwoPrivateHistoryEntries() {
        openPantry(reset: true)
        let id = addLot("Ketchup", amount: "3")
        tap(app.buttons[id])
        tap(app.buttons["pantry.voiceUsedSome"])
        XCTAssertTrue(app.navigationBars["Record use"].waitForExistence(timeout: 8))
        XCTAssertFalse(element("pantry.voiceOriginal.0").exists)
        tap(app.buttons["pantry.voiceHalf.0"])
        tap(app.buttons["pantry.voicePreview"])
        let preview = element("pantry.voiceSummary.0")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertTrue(preview.label.contains("After this change, About half left (estimate)"), preview.label)
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        XCTAssertTrue(element("pantry.voiceSavedWording.0").label.contains("About half left"))
        tap(app.buttons["Done"])
        let detail = element("pantry.lotSummary")
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        XCTAssertTrue(detail.label.hasPrefix("Ketchup, About half left (estimate)"), detail.label)
        XCTAssertTrue(detail.label.contains("Available for other meals, Recount to check"), detail.label)
        app.terminate()

        openPantry(reset: false, expectEmptyShop: true)
        assertLot(id, contains: "About half left (estimate)")
        enterCommand("I used some ketchup")
        assertTranscript("I used some ketchup")
        let explanation = app.staticTexts["Record one use. The amount remaining will be unknown."]
        reveal(explanation)
        tap(app.buttons["pantry.voicePreview"])
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        app.terminate()

        openPantry(reset: false, expectEmptyShop: true)
        assertLot(id, contains: "amount unknown")
        tap(app.tabBars.buttons["History"])
        let uses = app.buttons["records.foodUsed"]
        let showsLatest = NSPredicate(format: "enabled == true AND label CONTAINS %@ AND label CONTAINS %@", "Ketchup", "Used some")
        expectation(for: showsLatest, evaluatedWith: uses)
        waitForExpectations(timeout: 12)
        tap(uses)
        let count = element("pantry.usageCount")
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertTrue(count.label.contains("2") || (count.value as? String)?.contains("2") == true, count.debugDescription)
        let recent = element("pantry.usageCount30Days")
        XCTAssertTrue(recent.label.contains("2") || (recent.value as? String)?.contains("2") == true, recent.debugDescription)
        XCTAssertTrue(element("pantry.usageEvent.0").exists)
        XCTAssertTrue(element("pantry.usageEvent.1").exists)
        XCTAssertFalse(element("pantry.usageEvent.2").exists)
        capture("Pantry-voice-06-private-use-history")
    }

    func testPartialCanUseRequiresAWholeBatchDecisionAndSurvivesReopening() {
        openPantry(reset: true)
        let id = addLot("Canned tomatoes", amount: "2")
        let words = "I used about half of one can of canned tomatoes"
        enterCommand(words)
        assertTranscript(words)
        XCTAssertTrue(element("pantry.voiceContainerScope").exists)
        XCTAssertFalse(app.buttons["pantry.voiceHalf.0"].exists)
        XCTAssertFalse(app.buttons["pantry.voiceConfirm"].exists)
        tap(app.buttons["pantry.voicePreviewContainerUse"])
        let summary = element("pantry.voiceSummary.0")
        reveal(summary)
        XCTAssertTrue(summary.label.contains("One use will be recorded"), summary.label)
        XCTAssertTrue(summary.label.contains("Amount remaining unknown"), summary.label)
        XCTAssertTrue(summary.label.contains("2 units"), summary.label)
        tap(app.buttons["pantry.voiceCancel"])
        assertLot(id, contains: "2 units")

        enterCommand(words)
        tap(app.buttons["pantry.voicePreviewContainerUse"])
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 10))
        app.terminate()
        openPantry(reset: false, expectEmptyShop: true)
        assertLot(id, contains: "amount unknown")
        tap(app.buttons[id])
        tap(app.buttons["pantry.usageHistory"])
        let count = element("pantry.usageCount")
        XCTAssertTrue(count.waitForExistence(timeout: 10))
        XCTAssertTrue(count.label.contains("1") || (count.value as? String)?.contains("1") == true, count.debugDescription)
    }

    func testSpanishContextualRemainingAnswerKeepsTheSelectedCustomFoodWithoutOfferingRestock() {
        openPantry(reset: true, spanish: true)
        let id = addLot("Caldo de la casa", amount: "4")
        enterCommand("Usé un poco de caldo de la casa")
        let lot = element("pantry.voiceLot.0")
        XCTAssertTrue(lot.label.localizedCaseInsensitiveContains("Caldo de la casa"), lot.label)
        let remaining = app.buttons["pantry.voiceRemaining.0"]
        reveal(remaining)
        remaining.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapRemainingChoice("Describir cuánto queda", spanish: true)
        let reply = "más de la mitad"
        fill(reply, into: "pantry.voiceRemainingText.0")
        dismissVoiceKeyboard()
        tap(app.buttons["pantry.voiceApplyRemaining.0"])
        XCTAssertTrue(lot.label.localizedCaseInsensitiveContains("Caldo de la casa"), lot.label)
        tap(app.buttons["pantry.voicePreview"])
        let summary = element("pantry.voiceSummary.0")
        reveal(summary)
        XCTAssertTrue(summary.label.localizedCaseInsensitiveContains(reply), summary.label)
        capture("Pantry-voice-08-estimacion-caldo")
        tap(app.buttons["pantry.voiceConfirm"])
        XCTAssertTrue(element("pantry.voiceSaved").waitForExistence(timeout: 8))
        XCTAssertFalse(element("pantry.restock.review").exists)
        app.terminate()
        openPantry(reset: false, spanish: true, expectEmptyShop: true, readyButton: "pantry.recordFoodUse")
        assertLot(id, contains: reply)
        assertLot(id, contains: "(estimación)")
    }

    func testOnDeviceDictationOffersTypingWhenRecognitionOrPermissionIsUnavailable() {
        app.resetAuthorizationStatus(for: .microphone)
        defer { app.resetAuthorizationStatus(for: .microphone) }
        openPantry(reset: true, startWithTools: true)
        tapPantryEntry(app.pantryToolButton("pantry.voiceEntry"))
        assertDictationIdle()
        let typed = "Is my ketchup expired"
        fill(typed, into: "pantry.voiceText")
        dismissVoiceKeyboard()
        tap(app.buttons["pantry.voice.start"])
        let alert = system.alerts.firstMatch
        if alert.waitForExistence(timeout: 4) {
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(deny.waitForExistence(timeout: 4), alert.debugDescription)
            deny.tap()
        }
        let fallback = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS[c] %@",
                                                            "pantry.voice.status", "you can type")).firstMatch
        XCTAssertTrue(fallback.waitForExistence(timeout: 10), app.debugDescription)
        capture("Pantry-voice-07-dictation-fallback")
        XCTAssertFalse(element("pantry.voice.listening").exists)
        XCTAssertFalse(element("pantry.voice.transcript").exists)
        XCTAssertEqual(element("pantry.voiceText").value as? String, typed)
        fill("?", into: "pantry.voiceText")
        dismissVoiceKeyboard()
        tap(app.buttons["pantry.voiceReview"])
        XCTAssertTrue(app.buttons["pantry.voiceDate"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(element("pantry.voiceConfirm").exists)
    }

    private func tapRemainingChoice(_ label: String, spanish: Bool, wholeBatch: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        let title = wholeBatch
            ? (spanish ? "Estimar cuánto queda en todo el lote" : "Estimate what’s left in the whole batch")
            : (spanish ? "Indicar cuánto queda" : "Choose how much is left")
        let named = NSPredicate(format: "label == %@", label)
        XCTAssertTrue(app.buttons.matching(named).firstMatch.waitForExistence(timeout: 6),
                      app.debugDescription, file: file, line: line)
        // The same native confirmation dialog appears as a named Sheet on iOS 27 and Other on iOS 17.
        let sheet = app.sheets[title]
        let dialog = sheet.exists ? sheet : app.otherElements[title]
        XCTAssertTrue(dialog.exists, app.debugDescription, file: file, line: line)
        let choices = dialog.buttons.matching(named)
        XCTAssertEqual(choices.count, 1, dialog.debugDescription, file: file, line: line)
        XCTAssertTrue(choices.element.isHittable, dialog.debugDescription, file: file, line: line)
        choices.element.tap()
    }

    private func tapPantryEntry(_ entry: XCUIElement, above footer: XCUIElement? = nil, captureVisibleRow: Bool = false) {
        let list = app.collectionViews.firstMatch
        let top = max(list.frame.minY, app.navigationBars.firstMatch.frame.maxY) + 4
        let tabs = app.tabBars.firstMatch
        let bottom = min(list.frame.maxY, tabs.exists ? tabs.frame.minY : app.frame.maxY,
                         footer.map { $0.frame.minY - 4 } ?? app.frame.maxY) - 4
        let area = CGRect(x: list.frame.minX + 8, y: top, width: list.frame.width - 16, height: bottom - top)
        func visibleRow() -> CGRect? {
            guard entry.exists, entry.isHittable else { return nil }
            let visible = entry.frame.intersection(area)
            if footer != nil && visible.height < entry.frame.height { return nil }
            return visible.height >= 44 && visible.width >= 44 ? visible : nil
        }
        for attempt in 0..<10 {
            if visibleRow() != nil { break }
            // The last save can leave the list near its bottom. Large text can instead move
            // the entry below the initial viewport. Search above first only when virtualized.
            let searchAbove = entry.exists ? entry.frame.midY < area.midY : attempt < 3
            if searchAbove { list.swipeDown(velocity: .slow) } else { list.swipeUp(velocity: .slow) }
        }
        var prior: CGRect?
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let visible = visibleRow() else { return false }
            defer { prior = visible }
            return visible == prior
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 8), .completed, app.debugDescription)
        guard let visible = visibleRow() else { return XCTFail("Pantry entry is outside the visible list") }
        if captureVisibleRow { capture("Pantry - lote refrigerado visible sobre las acciones") }
        entry.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: visible.midX - entry.frame.minX,
                                                                         dy: visible.midY - entry.frame.minY)).tap()
    }

    private func assertDictationIdle() {
        XCTAssertTrue(app.buttons["pantry.voice.start"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(element("pantry.voice.listening").exists)
        XCTAssertFalse(element("pantry.voice.stop").exists)
        XCTAssertFalse(system.alerts.firstMatch.exists)
    }

    private func dismissVoiceKeyboard() {
        let done = app.buttons["pantry.voiceKeyboardDone"]
        if done.exists { tap(done) }
    }

    private func enterCommand(_ wording: String) {
        // These journeys continue on the populated shelf after the voice editor closes.
        tap(app.buttons["pantry.recordFoodUse"])
        assertDictationIdle()
        let field = element("pantry.voiceText")
        reveal(field)
        let bounds = app.frame
        let visible = field.frame.intersection(bounds)
        XCTAssertFalse(visible.isEmpty)
        // On iOS 17 the multiline editor's synthesized AX tap can miss its editable surface.
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: visible.midX - bounds.minX, dy: visible.midY - bounds.minY)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        app.typeText(wording)
        XCTAssertEqual(field.value as? String, wording)
        let doneID = "pantry.voiceKeyboardDone"
        XCTAssertTrue(app.waitForDoneAboveKeyboard(identifier: doneID, timeout: 5))
        tap(app.buttons[doneID])
        XCTAssertTrue(app.waitForKeyboardDismissal(doneIdentifier: doneID))
        XCTAssertEqual(field.value as? String, wording)
        tap(app.buttons["pantry.voiceReview"])
        XCTAssertFalse(element("pantry.voice.listening").exists)
        XCTAssertFalse(system.alerts.firstMatch.exists)
    }

    private func openPantry(reset: Bool, spanish: Bool = false, expectEmptyShop: Bool = false, accessibilityText: Bool = false,
                            locale: String? = nil, startWithTools: Bool = false, readyButton: String = "pantry.moreTools") {
        app.launchArguments = [
            "--ui-testing", "-AppleLanguages", spanish ? "(es)" : "(en)",
            "-AppleLocale", locale ?? (spanish ? "es_US" : "en_US")
        ]
        if reset { app.launchArguments.append("--reset-test-workspace") }
        if accessibilityText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        }
        app.launch()
        if expectEmptyShop {
            tap(app.tabBars.buttons[spanish ? "Compras" : "Shop"])
            XCTAssertTrue(app.buttons["shop.addFirstList"].waitForExistence(timeout: 12), app.debugDescription)
        }
        tap(app.tabBars.buttons[spanish ? "Despensa" : "Pantry"])
        if reset {
            XCTAssertTrue(app.buttons["pantry.setup.firstFood"].waitForExistence(timeout: 10), app.debugDescription)
            if !startWithTools { return }
            tap(app.buttons["pantry.setup.apply"])
            XCTAssertTrue(app.pantryToolsNavigationBar.waitForExistence(timeout: 10), app.debugDescription)
            return
        }
        XCTAssertTrue(app.buttons[readyButton].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func assertTranscript(_ expected: String) {
        let original = element("pantry.voiceTranscript")
        reveal(original)
        XCTAssertEqual(original.value as? String, expected)
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func reveal(_ control: XCUIElement, needsTap: Bool = true, fullyVisible: Bool = false) {
        let tabBar = app.tabBars.firstMatch
        for attempt in 0..<16 {
            if !needsTap && control.exists { return }
            // A dismissing sheet can remove a navigation bar between indexed queries.
            let snapshot = try? app.snapshot()
            let bounds = snapshot?.frame ?? app.frame
            var nodes = snapshot.map { [$0] } ?? []
            var navigationBottom: CGFloat?
            var bottom = tabBar.exists && (fullyVisible || tabBar.isHittable) ? tabBar.frame.minY : app.frame.maxY
            while let node = nodes.popLast() {
                if !node.frame.isEmpty && node.frame.intersects(bounds) {
                    if navigationBottom == nil && node.elementType == .navigationBar { navigationBottom = node.frame.maxY }
                    // The first-use typing tip can hide the keyboard frame.
                    // The editor toolbar still marks the bottom of the form.
                    if node.elementType == .keyboard || node.identifier == "SystemInputAssistantView" ||
                        node.identifier == "pantry.editorDone" {
                        bottom = min(bottom, node.frame.minY)
                    }
                }
                nodes.append(contentsOf: node.children)
            }
            let top = navigationBottom ?? app.frame.minY
            guard top >= app.frame.minY, bottom <= app.frame.maxY, bottom - top >= 100 else { continue }
            let area = CGRect(x: app.frame.minX + 12, y: top, width: app.frame.width - 24, height: bottom - top)
            if control.exists, control.isHittable {
                let frame = control.frame
                if fullyVisible ? (frame.minY >= top && frame.maxY <= bottom) : area.contains(CGPoint(x: frame.midX, y: frame.midY)) { return }
            }
            let upward = control.exists ? control.frame.midY > area.midY : attempt < 8
            // Drag the displayed form without flicking past a short row or scrolling the list behind a sheet.
            let dragArea = fullyVisible && control.exists ? area.insetBy(dx: 0, dy: area.height / 4) : area
            app.scrollForm(in: dragArea, upward: upward, besideFields: true)
        }
        if fullyVisible { return XCTFail("Could not show the entire row above the tab bar: \(control.debugDescription)") }
        XCTAssertTrue(control.waitForExistence(timeout: 8) && (!needsTap || control.isHittable), app.debugDescription)
    }

    private func tap(_ control: XCUIElement) {
        if (!control.exists && !control.waitForExistence(timeout: 2)) || !control.isHittable { reveal(control) }
        control.tap()
    }

    private func fill(_ value: String, into id: String) {
        let field = element(id)
        tap(field)
        field.typeText(value)
    }

    private func lot(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS[c] %@",
                                        "pantry.lot.", name)).firstMatch
    }

    @discardableResult private func addLot(_ name: String, amount: String, location: String? = nil, excluding: String? = nil) -> String {
        let firstFood = app.buttons["pantry.setup.firstFood"]
        tap(firstFood.exists ? firstFood : app.buttons["pantry.add"])
        let nameField = app.textFields["pantry.foodName"], amountField = app.textFields["pantry.amount"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 8), app.debugDescription)
        tap(nameField)
        nameField.typeText(name)
        XCTAssertEqual(nameField.value as? String, name)
        nameField.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        if !amount.isEmpty {
            tap(amountField)
            amountField.typeText(amount)
            XCTAssertEqual(amountField.value as? String, amount)
            amountField.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        let review = app.navigationBars.buttons["pantry.review"]
        if let location {
            tap(app.buttons["pantry.foodLocation"])
            tap(app.buttons[location])
            XCTAssertTrue(review.wait(for: \.isHittable, toEqual: true, timeout: 8))
        } else {
            app.choosePantryPlace()
        }
        review.tap()
        if let location {
            let selected = element("pantry.reviewLocation")
            XCTAssertTrue(selected.waitForExistence(timeout: 8))
            XCTAssertTrue((selected.label + " " + (selected.value as? String ?? "")).contains(location), selected.debugDescription)
        }
        let confirm = app.buttons["pantry.confirm"]
        tap(confirm)
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8), app.debugDescription)
        let row = excluding.map { earlier in
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@ AND label CONTAINS %@",
                                             "pantry.lot.", earlier, name)).firstMatch
        } ?? lot(name)
        reveal(row, needsTap: false)
        return row.identifier
    }

    private func assertLot(_ id: String, contains expected: String) {
        let row = app.buttons[id]
        reveal(row, needsTap: false)
        XCTAssertTrue(row.label.localizedCaseInsensitiveContains(expected), row.label)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}


@MainActor
extension XCUIApplication {
    /// Fresh manual additions have no implicit storage type. Exercise the same place
    /// sheet from the form or from the action above the keyboard.
    func choosePantryPlace(_ place: String = "cupboard", file: StaticString = #filePath, line: UInt = #line) {
        func choose(_ control: XCUIElement) {
            for _ in 0..<9 {
                let top = navigationBars.allElementsBoundByIndex.last?.frame.maxY ?? frame.minY
                let area = CGRect(x: frame.minX + 12, y: top, width: frame.width - 24, height: frame.maxY - top)
                if control.exists && control.isHittable && area.contains(CGPoint(x: control.frame.midX, y: control.frame.midY)) {
                    control.tap()
                    return
                }
                scrollForm(in: area, upward: !control.exists || control.frame.midY > area.midY, besideFields: true)
            }
            XCTFail("The storage choice is out of reach.", file: file, line: line)
        }
        let quick = buttons["pantry.keyboardPlace"]
        let form = buttons["pantry.foodLocation"]
        if keyboards.firstMatch.exists && quick.wait(for: \.isHittable, toEqual: true, timeout: 2) {
            quick.tap()
            XCTAssertTrue(waitForKeyboardDismissal(doneIdentifier: "pantry.editorDone"), file: file, line: line)
        } else {
            choose(form)
        }
        let option = buttons["pantry.place." + place]
        XCTAssertTrue(buttons["pantry.place.cupboard"].waitForExistence(timeout: 5), file: file, line: line)
        choose(option)
        XCTAssertTrue(option.waitForNonExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(buttons["pantry.review"].wait(for: \.isHittable, toEqual: true, timeout: 5), file: file, line: line)
    }

    var pantryToolsNavigationBar: XCUIElement {
        navigationBars.matching(NSPredicate(format: "identifier IN %@",
            ["Pantry tools", "Herramientas de la despensa"])).firstMatch
    }

    /// Empty setup opens tools, while migration of existing stock opens the shelf itself.
    func completePantrySetupOnShelf(file: StaticString = #filePath, line: UInt = #line) {
        let apply = buttons["pantry.setup.apply"]
        XCTAssertTrue(apply.waitForExistence(timeout: 10), file: file, line: line)
        let opensTools = buttons["pantry.setup.firstFood"].exists
        apply.tap()
        if opensTools {
            let directory = pantryToolsNavigationBar
            XCTAssertTrue(directory.waitForExistence(timeout: 10), file: file, line: line)
            directory.buttons.firstMatch.tap()
        }
        XCTAssertTrue(buttons["pantry.moreTools"].waitForExistence(timeout: 10), file: file, line: line)
    }

    /// Pantry management stays reachable from the toolbar at any shelf scroll position.
    func pantryToolButton(_ identifier: String, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let directory = pantryToolsNavigationBar
        let toolbar = buttons["pantry.moreTools"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            directory.exists || toolbar.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, file: file, line: line)
        if !directory.exists { toolbar.tap() }
        XCTAssertTrue(directory.waitForExistence(timeout: 8), file: file, line: line)
        return buttons[identifier]
    }
}
