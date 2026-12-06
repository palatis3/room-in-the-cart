#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

/// Actual RecordsToolsEntryView with isolated native stores and a real normalized
/// source JPEG. Only system file destination/selection is deterministic; every
/// disclosure, encryption, review, cancellation and import action is production UI.
@MainActor final class RecordsMediaUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "dev.roominthecart.app.debug")
    private let photoID = "77777777-7777-4777-8777-777777777777"
    private var keyMayBeVisible = false
    override func setUpWithError() throws { continueAfterFailure = false }
    override func tearDownWithError() throws {
        if testRun?.failureCount ?? 0 > 0 && !keyMayBeVisible {
            capture("F07 failure")
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "F07 failure accessibility"; hierarchy.lifetime = .keepAlways; add(hierarchy)
        }
        app.terminate()
    }
    private func checkCopyOptionsBeforePreparingAFile() {
        let introduction = element("records.copyIntroduction")
        reveal(introduction, requiresHitTarget: false)
        XCTAssertTrue(introduction.label.contains("backup with a key"))
        XCTAssertTrue(introduction.label.contains("one record"))
        XCTAssertFalse(button("records.copyOptions").exists)

        let source = app.switches.matching(NSPredicate(format: "label == %@", "F07 source pickup")).firstMatch
        enableSwitch(source)
        tap(button("records.copyOptions"), upward: true)
        // The shortcut itself must bring the selection into view without a test swipe.
        let count = element("records.exportSelectionCount")
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
        let acknowledgement = element("records.ownerDisclosure")
        reveal(acknowledgement, requiresHitTarget: false)
        XCTAssertEqual(acknowledgement.value as? String, "0")
        let owner = button("records.prepareOwnerText")
        reveal(owner, requiresHitTarget: false)
        XCTAssertFalse(owner.isEnabled)
        let recovery = button("records.encryptedRecovery")
        reveal(recovery)
        XCTAssertEqual(recovery.value as? String, "Collapsed")
        let helper = element("records.helperIntroduction")
        reveal(helper, requiresHitTarget: false)
        XCTAssertTrue(helper.label.contains("Choose one record"))
        tap(button("records.clearSelection"), upward: true)
        XCTAssertTrue(button("records.copyOptions").waitForNonExistence(timeout: 5))
        XCTAssertFalse(button("records.saveFile").exists)
        XCTAssertFalse(element("records.status").exists)
        XCTAssertTrue(waitForLabel("fixture.records.savedFiles", "F07 encrypted files: 0"))
        assertEvidence(copies: 1)
    }

    func testSelectedPhotoDisclosureEncryptedPreviewCancelSiblingRecoveryAndReadablePhoto() {
        // Keep the XCTest runtime-logging crash workaround limited to iOS 17.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
        app.launchArguments = ["--ui-testing", "--records-media-fixture", "--reset-records-media-fixture",
            "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Data and recovery"].waitForExistence(timeout: 20))
        assertEvidence(copies: 1)
        checkCopyOptionsBeforePreparingAFile()
        let source = app.switches.matching(NSPredicate(format: "label == %@", "F07 source pickup")).firstMatch
        enableSwitch(source, upward: true)
        let recovery = button("records.encryptedRecovery")
        reveal(recovery)
        XCTAssertTrue(recovery.label.contains("Encrypted personal recovery"), "The disclosure action must have a meaningful accessibility label")
        tap(recovery)
        let selection = element("records.mediaSelection." + photoID)
        reveal(selection)
        XCTAssertEqual(selection.value as? String, "0", "Photo inclusion must begin off")
        let preview = button("records.mediaPreview." + photoID)
        reveal(preview)
        XCTAssertTrue(preview.label.contains("Preview source reference"))
        tap(preview)
        let photo = element("records.mediaImage." + photoID)
        reveal(photo, requiresHitTarget: false)
        XCTAssertTrue(photo.exists)
        reveal(element("records.mediaWording." + photoID), requiresHitTarget: false)
        XCTAssertTrue(element("records.mediaWording." + photoID).label.contains("F07 package wording: 8 wraps per pack"))
        capture("F07 actual source JPEG and original wording before selection")
        enableSwitch(selection, upward: true)
        let summary = element("records.mediaSummary")
        reveal(summary, requiresHitTarget: false)
        XCTAssertTrue(summary.label.hasPrefix("Selected references: 1"))
        XCTAssertTrue(summary.label.contains("KB"), "The selected reference's nonzero size must be disclosed")
        capture("F07 selected source reference and disclosed size")

        tap(element("records.generateKey"))
        let secureKey = app.secureTextFields["records.recoveryKey"]
        reveal(secureKey, requiresHitTarget: false)
        XCTAssertTrue(secureKey.exists)
        let revealKey = button("records.recoveryKey.reveal")
        XCTAssertEqual(revealKey.label, "Show key for export")
        keyMayBeVisible = true
        tap(revealKey)
        // SwiftUI's vertical TextField can bridge to different accessibility
        // element types. Check its identity without reading or logging its value.
        let visibleKey = element("records.recoveryKey.visible")
        XCTAssertTrue(visibleKey.waitForExistence(timeout: 5))
        XCTAssertTrue(secureKey.waitForNonExistence(timeout: 5))
        XCTAssertEqual(revealKey.label, "Hide key for export")
        tap(revealKey)
        XCTAssertTrue(secureKey.waitForExistence(timeout: 5))
        XCTAssertTrue(visibleKey.waitForNonExistence(timeout: 5))
        XCTAssertEqual(revealKey.label, "Show key for export")
        keyMayBeVisible = false
        enableSwitch(element("records.savedKey"))
        let prepare = element("records.prepareRecovery")
        reveal(prepare, requiresHitTarget: false)
        XCTAssertFalse(prepare.isEnabled, "A saved key alone cannot bypass the selected-media privacy disclosure")
        let disclosure = element("records.mediaDisclosure")
        reveal(disclosure, upward: true)
        XCTAssertEqual(disclosure.value as? String, "0")
        XCTAssertTrue(disclosure.label.contains("private source details"))
        enableSwitch(disclosure)
        reveal(prepare)
        XCTAssertTrue(prepare.isEnabled, "Prepare must become available after the selected-media privacy disclosure")
        capture("F07 Prepare available after private-content disclosure")
        tap(prepare)
        XCTAssertTrue(waitForLabel("records.status", "Your file is ready to review and save."))
        let save = element("records.saveFile")
        capture("F07 ready result before scrolling to Save")
        reveal(save, upward: true)
        XCTAssertTrue(app.staticTexts["Private owner file ready"].exists)
        capture("F07 encrypted recovery prepared after private-content disclosure")
        tap(save)
        XCTAssertTrue(waitForLabel("fixture.records.savedFiles", "F07 encrypted files: 1"))
        XCTAssertTrue(waitForLabel("fixture.records.fileHidesSource", "F07 file hides source: yes"))
        assertEvidence(copies: 1)

        tap(element("records.chooseFile"))
        let related = app.staticTexts["Related revision — keep both copies"]
        // Separate native Form rows are lazy: bring passive review text into the
        // viewport before querying it. Completed-action status below must still
        // become visible automatically, without this scrolling helper.
        reveal(related, requiresHitTarget: false)
        capture("F07 sibling review before cancelling import")
        tap(element("records.cancelImport"))
        assertEvidence(copies: 1)
        assertVisibleStatus("Import cancelled. Your records are unchanged.")
        XCTAssertFalse(element("records.applyImport").exists)

        tap(element("records.chooseFile"), upward: true)
        reveal(related, requiresHitTarget: false)
        tap(element("records.applyImport"))
        assertEvidence(copies: 2)
        assertVisibleStatus("Saved separate recovered copies. Your current work is unchanged.")
        capture("F07 import outcome returned to visible result anchor")
        let recovered = button("records.recovered.F07 source pickup")
        reveal(recovered)
        XCTAssertTrue(recovered.label.contains("Recovered copy: F07 source pickup"))
        tap(recovered)
        tap(button("records.mediaPreview." + photoID))
        let kind = app.staticTexts["Package reference"]
        reveal(kind, requiresHitTarget: false)
        XCTAssertTrue(kind.exists)
        reveal(element("records.mediaImage." + photoID), requiresHitTarget: false)
        reveal(element("records.mediaWording." + photoID), requiresHitTarget: false)
        XCTAssertTrue(element("records.mediaWording." + photoID).label.contains("F07 package wording: 8 wraps per pack"))
        capture("F07 readable recovered source photo beside newer separate work")
        assertEvidence(copies: 2)
        tap(app.buttons["Delete recovered copies from this source"])
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Recovered copies selected for deletion: 2.")).firstMatch.waitForExistence(timeout: 5))
        alert.buttons["Cancel"].tap()
        assertEvidence(copies: 2)
        tap(app.buttons["Delete this recovered copy"])
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Recovered copies selected for deletion: 1.")).firstMatch.waitForExistence(timeout: 5))
        alert.buttons["Delete from this iPhone"].tap()
        assertEvidence(copies: 1)
        assertVisibleStatus("The recovered copies and their separate workspaces were permanently deleted from this iPhone.")
        capture("F07 deletion outcome returned to visible result anchor")
    }
    private func assertEvidence(copies: Int) {
        XCTAssertTrue(waitForLabel("fixture.records.recoveredCount", "F07 recovered copies: \(copies)"))
        XCTAssertTrue(waitForLabel("fixture.records.sourceUnchanged", "F07 source unchanged: yes"))
        XCTAssertFalse(element("fixture.records.failure").exists)
        XCTAssertFalse(element("records.error").exists)
    }
    private func waitForLabel(_ id: String, _ expected: String) -> Bool {
        let value = element(id)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: value)], timeout: 12) == .completed
    }
    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func button(_ id: String) -> XCUIElement { app.buttons.matching(identifier: id).firstMatch }
    private func tap(_ value: XCUIElement, upward: Bool = false) {
        reveal(value, upward: upward)
        XCTAssertTrue(value.isHittable, value.debugDescription)
        value.tap()
    }
    private func enableSwitch(_ value: XCUIElement, upward: Bool = false) {
        reveal(value, upward: upward)
        let nativeSwitch = value.switches.firstMatch
        XCTAssertTrue(nativeSwitch.exists, "The reviewed row must contain its native switch")
        reveal(nativeSwitch, upward: upward, requiresFullFrame: true)
        enableVisibleRecordsSwitch(nativeSwitch, in: value)
    }
    private func assertVisibleStatus(_ expected: String) {
        XCTAssertTrue(waitForLabel("records.status", expected))
        let status = element("records.status")
        // Do not scroll here: the completed model action must route its own result.
        XCTAssertTrue(touchableArea().contains(CGPoint(x: status.frame.midX, y: status.frame.midY)), "The completed action's result was not brought into view")
    }
    private func reveal(_ value: XCUIElement, upward: Bool = false, requiresHitTarget: Bool = true, requiresFullFrame: Bool = false) {
        func visible(in viewport: CGRect) -> Bool {
            guard value.exists, !requiresHitTarget || value.isHittable else { return false }
            let frame = value.frame
            return requiresFullFrame ? viewport.insetBy(dx: 0, dy: 8).contains(frame) : viewport.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        for attempt in 0..<48 {
            let viewport = touchableArea()
            if visible(in: viewport) { return }
            let contentUp: Bool
            if value.exists && !value.frame.isEmpty { contentUp = value.frame.midY > viewport.midY }
            else { contentUp = attempt < 24 ? !upward : upward }
            scrollContent(upward: contentUp)
        }
        XCTAssertTrue(visible(in: touchableArea()), value.debugDescription)
    }
    private func touchableArea() -> CGRect {
        let bounds = app.frame, keyboard = app.keyboards.firstMatch, tabs = app.tabBars.firstMatch
        let keyboardTop = keyboard.exists ? keyboard.frame.minY : bounds.maxY
        let tabTop = tabs.exists && tabs.isHittable && !tabs.frame.isEmpty ? tabs.frame.minY : bounds.maxY
        let navigation = app.navigationBars.firstMatch
        let top = navigation.exists && navigation.isHittable ? navigation.frame.maxY : bounds.minY + 88
        return CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, min(keyboardTop, tabTop) - top - 4))
    }
    private func scrollContent(upward: Bool, distanceFraction: CGFloat = 0.6) {
        let viewport = touchableArea(), bounds = app.frame
        let drag = viewport.insetBy(dx: 24, dy: 16)
        let halfDistance = drag.height * distanceFraction / 2
        let high = drag.midY - halfDistance, low = drag.midY + halfDistance
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: drag.midX - bounds.minX, dy: (upward ? low : high) - bounds.minY)).press(forDuration: 0.05,
            thenDragTo: origin.withOffset(CGVector(dx: drag.midX - bounds.minX, dy: (upward ? high : low) - bounds.minY)))
    }
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        let accessibility = XCTAttachment(string: app.debugDescription)
        accessibility.name = name + " accessibility"; accessibility.lifetime = .keepAlways; add(accessibility)
    }
}
#endif
