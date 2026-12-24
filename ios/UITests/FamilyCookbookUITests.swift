#if DEBUG && targetEnvironment(simulator)
import XCTest

@MainActor
final class FamilyCookbookUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")

    func testSpanishRecipeCardRequiresPageReviewAndPermissionBeforeSharing() {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--reset-test-workspace", "-AppleLanguages", "(es-MX)", "-AppleLocale", "es_MX"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Cenas"].waitForExistence(timeout: 15))
        tap(app.tabBars.buttons["Cenas"])
        tap(app.buttons["dinner.recipeFiles"])
        tap(app.buttons["records.addManualRecipe"])
        let title = app.textFields["Título de la comida"]
        tap(title)
        title.typeText("Pozole de la abuela")
        tap(app.buttons["records.recipeEditorDone"])
        tap(app.buttons["Revisar receta"])
        tap(app.buttons["records.applyImport"])
        tap(app.buttons["cookbook.start"])
        XCTAssertTrue(app.navigationBars["Recetario familiar"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["cookbook.preview"].exists)
        let add = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "cookbook.add.")).firstMatch
        tap(add)
        let chapter = app.textFields["cookbook.chapter"]
        tap(chapter)
        chapter.typeText("Domingos")
        tap(app.buttons["cookbook.done"])
        tap(app.buttons["cookbook.preview"])
        let share = app.buttons["cookbook.share"]
        let permission = app.switches["cookbook.permission"].firstMatch
        XCTAssertTrue(app.navigationBars["Revisar PDF"].waitForExistence(timeout: 8))
        XCTAssertFalse(share.exists)
        XCTAssertFalse(permission.exists)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Recetario familiar antes de aprobar la página"
        preview.lifetime = .keepAlways
        self.add(preview)
        tap(app.buttons["cookbook.approve"])
        XCTAssertFalse(share.exists)
        tap(permission)
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        tap(app.buttons["cookbook.edit"])
        XCTAssertEqual(chapter.value as? String, "Domingos")
        tap(app.buttons["cookbook.preview"])
        XCTAssertTrue(app.navigationBars["Revisar PDF"].waitForExistence(timeout: 8))
        XCTAssertFalse(share.exists)
        XCTAssertFalse(permission.exists)
        tap(app.buttons["cookbook.approve"])
        XCTAssertTrue(permission.waitForExistence(timeout: 5))
        XCTAssertFalse(share.exists)
    }

    private func tap(_ element: XCUIElement) {
        _ = element.waitForExistence(timeout: 3)
        for attempt in 0..<10 {
            if element.exists && element.isHittable { element.tap(); return }
            if element.exists && element.frame.midY < app.frame.midY || !element.exists && attempt >= 7 {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
        XCTFail("Could not reach \(element)")
    }
}
#endif
