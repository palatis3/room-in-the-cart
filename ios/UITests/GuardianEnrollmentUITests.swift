#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import XCTest

@MainActor final class GuardianEnrollmentUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier:"dev.roominthecart.app.debug")
    override func setUpWithError() throws {
        continueAfterFailure = false
        // Keep the XCTest runtime-logging crash workaround limited to iOS 17.
        if #unavailable(iOS 18) { app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable" }
    }
    override func tearDownWithError() throws {
        if (testRun?.failureCount ?? 0) > 0 { capture("Guardian failure " + name) }
        app.terminate()
    }
    private func launch(_ scenario: String? = nil, spanish: Bool = false, rootSynthetic: Bool = false, appleLocale: String? = nil) {
        app.launchArguments = ["--ui-testing","--guardian-enrollment-fixture","-AppleLanguages",spanish ? "(es)" : "(en)","-AppleLocale",appleLocale ?? (spanish ? "es_US" : "en_US")]
        if spanish { app.launchArguments.append("--guardian-fixture-largest-text") }
        if let scenario { app.launchArguments.append(scenario) }
        if scenario == "--guardian-fixture-root" { app.launchArguments.append("--reset-guardian-root-fixture") }
        if rootSynthetic { app.launchArguments.append("--guardian-root-synthetic-vaults") }
        app.launch()
        if scenario == "--guardian-fixture-root" {
            XCTAssertTrue(app.buttons["Unlock private workspace"].waitForExistence(timeout:15))
            XCTAssertTrue(element("guardian.fixture.rootReady").waitForExistence(timeout:15))
        } else {
            XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout:15))
            if scenario == "--guardian-fixture-child" { reveal(element("guardian.childClaim")) }
        }
    }
    private func element(_ id: String) -> XCUIElement {
        let button = app.buttons.matching(identifier:id).firstMatch
        if button.exists { return button }
        return app.descendants(matching:.any).matching(identifier:id).firstMatch
    }
    private func viewport(in scrollView: XCUIElement? = nil) -> CGRect {
        // The keyboard toolbar can disappear between separate existence and frame queries.
        guard let screen = try? app.snapshot() else {
            XCTFail("Could not measure the Guardian viewport from the accessibility tree")
            return .zero
        }
        var elements: [any XCUIElementSnapshot] = []
        var pending = [screen]
        while let node = pending.popLast() {
            elements.append(node)
            pending.append(contentsOf: node.children.reversed())
        }
        let containerFrame: CGRect?
        if let scrollView {
            containerFrame = scrollView.exists ? scrollView.frame : nil
        } else {
            containerFrame = elements.first { $0.elementType == .collectionView }?.frame
        }
        let bounds = containerFrame?.intersection(screen.frame) ?? screen.frame
        let navBars = elements.filter { $0.elementType == .navigationBar }
        let nav = scrollView == nil ? navBars.first : navBars.last
        let keyboard = elements.first { $0.elementType == .keyboard }
        var top = bounds.minY, bottom = bounds.maxY
        if let nav, nav.frame.intersects(bounds) { top = max(top,nav.frame.maxY) }
        if let keyboard { bottom = min(bottom,keyboard.frame.minY) }
        if scrollView == nil {
            for toolbar in elements where toolbar.elementType == .toolbar && toolbar.frame.minY > top {
                bottom = min(bottom,toolbar.frame.minY)
            }
            if let evidence = elements.first(where: { $0.elementType == .staticText && $0.identifier == "guardian.fixture.rootReady" }) {
                bottom = min(bottom,evidence.frame.minY)
            }
        }
        return CGRect(x:bounds.minX+8,y:top+4,width:max(1,bounds.width-16),height:max(1,bottom-top-8))
    }
    private func isInBar(_ value: XCUIElement) -> Bool {
        guard !value.identifier.isEmpty else { return false }
        return app.navigationBars.descendants(matching:.any).matching(identifier:value.identifier).firstMatch.exists ||
            app.toolbars.descendants(matching:.any).matching(identifier:value.identifier).firstMatch.exists
    }
    private func visible(_ value: XCUIElement, hitTarget: Bool, in scrollView: XCUIElement? = nil) -> Bool {
        guard value.exists, !value.frame.isEmpty else { return false }
        if isInBar(value) { return value.isHittable && app.frame.contains(CGPoint(x:value.frame.midX,y:value.frame.midY)) }
        let area = viewport(in: scrollView), frame = value.frame
        if hitTarget {
            return value.isHittable && frame.minY >= area.minY && frame.maxY <= area.maxY && area.contains(CGPoint(x:frame.midX,y:frame.midY))
        }
        let intersection = area.intersection(frame)
        if frame.height > area.height {
            return !intersection.isNull && intersection.height >= area.height*0.80 && frame.minY <= area.minY+area.height*0.15
        }
        return !intersection.isNull && intersection.height >= min(44,frame.height)
    }
    private func scrollContent(upward: Bool, in scrollView: XCUIElement? = nil) {
        let container = scrollView ?? app.collectionViews.firstMatch
        guard container.exists else { XCTFail("No active scroll container"); return }
        let area = viewport(in: scrollView), bounds = container.frame
        let start = container.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:area.midX-bounds.minX,dy:(upward ? area.maxY-area.height*0.20 : area.minY+area.height*0.20)-bounds.minY))
        let end = container.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:area.midX-bounds.minX,dy:(upward ? area.minY+area.height*0.20 : area.maxY-area.height*0.20)-bounds.minY))
        start.press(forDuration:0.05,thenDragTo:end)
    }
    private func alignTextBeginning(_ value: XCUIElement) {
        // An oversized accessibility label can intersect most of the viewport
        // while its first lines remain above the navigation bar. Capture the
        // actual beginning as well as the continuation of the warning.
        for _ in 0..<8 {
            let area=viewport(), delta=area.minY+12-value.frame.minY
            if abs(delta) <= 12 { break }
            let container=app.collectionViews.firstMatch, bounds=container.frame
            let distance=max(-area.height*0.40,min(area.height*0.40,delta))
            let start=container.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:area.midX-bounds.minX,dy:area.midY-bounds.minY))
            let end=start.withOffset(CGVector(dx:0,dy:distance))
            start.press(forDuration:0.05,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.3)
        }
        XCTAssertGreaterThanOrEqual(value.frame.minY,viewport().minY-4)
        XCTAssertLessThanOrEqual(value.frame.minY,viewport().minY+40)
    }
    private func reveal(_ value: XCUIElement, hitTarget: Bool = true, searchTowardStart: Bool = false,
                        in scrollView: XCUIElement? = nil) {
        for attempt in 0..<32 {
            if visible(value,hitTarget:hitTarget,in:scrollView) { return }
            let area = viewport(in: scrollView)
            let upward: Bool
            if value.exists, !value.frame.isEmpty { upward = value.frame.midY > area.midY }
            else { upward = searchTowardStart ? attempt >= 22 : attempt < 22 }
            scrollContent(upward:upward,in:scrollView)
        }
        capture("Could not reveal " + value.identifier)
        XCTAssertTrue(visible(value,hitTarget:hitTarget,in:scrollView),value.debugDescription)
    }
    private func tap(_ id: String, searchTowardStart: Bool = false) {
        let value = element(id)
        reveal(value, searchTowardStart: searchTowardStart)
        value.tap()
    }
    private func toggle(_ id: String, searchTowardStart: Bool = false) {
        let value=element(id); reveal(value, searchTowardStart: searchTowardStart)
        if value.value as? String != "1" { value.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap() }
    }
    private func type(_ field: XCUIElement, _ value: String) {
        // The editable field can already be on a presented sheet while the root fixture's
        // footer is still in the accessibility tree. Let XCTest focus that specific field.
        if !field.exists { reveal(field) }
        field.tap()
        // All callers edit single-line fields. Send Return to the focused field.
        // A software keyboard key can still exist after its hit target disappears.
        field.typeText(value + "\n")
    }
    private func selectSetup() { tap("guardian.enrollment.10000000-0000-4000-8000-000000000001") }
    private func state(_ expected:String) {
        let result=element("guardian.state"); reveal(result,hitTarget:false)
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@",expected),object:result)],timeout:10),.completed)
    }
    private func capture(_ name: String) {
        let screenshot = XCTAttachment(screenshot:app.screenshot()); screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let accessibility = XCTAttachment(string:app.debugDescription); accessibility.name = name + " accessibility"; accessibility.lifetime = .keepAlways; add(accessibility)
    }
    private func signInFromPrivateSettings(hasHousehold: Bool, loseFirstWorkspaceList: Bool = false, adultInvite: Bool = false) {
        app.launchArguments = ["--ui-testing","--guardian-enrollment-fixture","--guardian-fixture-root",
            "--reset-guardian-root-fixture","--household-first-sign-in","-AppleLanguages","(en)","-AppleLocale","en_US"]
        if !hasHousehold { app.launchArguments.append("--no-existing-households") }
        if adultInvite { app.launchArguments.append("--adult-invitation-preview") }
        if loseFirstWorkspaceList { app.launchArguments.append("--lose-first-workspace-list") }
        app.launch()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout:15))
        settings.tap()
        tap("Household requests")
        tap("Create an account")
        type(app.textFields["Email"], "shopper@example.invalid")
        toggle("household.adultEmailDeclaration")
        tap("Email me a code")
        type(app.secureTextFields["Email sign-in code"], "123456")
        tap("Verify code")
    }

    func testPrivatePlanningAgeBandKeepsFreeAndAccountRightsInEnglish() { checkPrivatePlanningAgeBand(spanish: false) }
    func testPrivatePlanningAgeBandKeepsFreeAndAccountRightsInMexicanSpanish() { checkPrivatePlanningAgeBand(spanish: true) }

    private func checkPrivatePlanningAgeBand(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--guardian-enrollment-fixture", "--guardian-fixture-root",
                               "--reset-guardian-root-fixture", "--household-first-sign-in", "--shared-age-private-planning",
                               "-AppleLanguages", spanish ? "(es-MX)" : "(en-US)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        for (tab, entry) in [(spanish ? "Cenas" : "Dinners", "dinner.planTogether"),
                             (spanish ? "Historial" : "History", "records.planTogether")] {
            app.tabBars.buttons[tab].tap()
            XCTAssertFalse(app.buttons[entry].exists)
            XCTAssertFalse(app.buttons["membership.sample.membership"].exists)
        }
        tap("settings")
        XCTAssertFalse(element(spanish ? "Membresía del hogar" : "Household membership").exists)
        tap(spanish ? "Solicitudes del hogar" : "Household requests")
        let guidance = app.staticTexts["household.privatePlanning"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 10))
        XCTAssertTrue(guidance.label.contains(spanish ? "lista privada" : "private shopping list"))
        XCTAssertFalse(app.textFields[spanish ? "Correo electrónico" : "Email"].exists)
        XCTAssertTrue(element("household.accountDeletion").exists)
        XCTAssertFalse(app.buttons["household.planTogether"].exists)
        XCTAssertTrue(element(spanish ? "Administrar suscripciones del App Store" : "Manage App Store subscriptions").exists)
        XCTAssertFalse(app.buttons[spanish ? "Restaurar compras" : "Restore Purchases"].exists)
    }

    // Free can move outside the scroll view into a bottom inset at accessibility sizes.
    private var signedOutMembershipContent: XCUIElement {
        app.scrollViews.containing(.staticText, identifier: "membership.freeInclusions").firstMatch
    }

    func testSignedOutAdultSeesHowToStartSharingAndFindSubscriptionPrice() {
        for language in ["en", "es"] {
            app.launchArguments = ["--ui-testing", "--guardian-enrollment-fixture", "--guardian-fixture-root",
                                   "--reset-guardian-root-fixture", "--household-first-sign-in", "--no-existing-households",
                                   "-AppleLanguages", "(\(language))", "-AppleLocale", "\(language)_US"]
            app.launch()
            tap("settings")
            let title = language == "en" ? "Household membership" : "Membresía del hogar"
            tap(title)
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 8))
            let membership = signedOutMembershipContent
            XCTAssertTrue(membership.waitForExistence(timeout: 8))

            let listOptions = language == "en" ? "List options" : "Opciones de la lista"
            let option = language == "en" ? "Preview list copy" : "Vista previa de la lista"
            // The membership stack can expose its identifier on both the heading and the instruction.
            let sharing = membership.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", option)).firstMatch
            reveal(sharing, hitTarget: false, in: membership)
            XCTAssertTrue(sharing.label.contains(listOptions))
            let review = language == "en" ? "review the message before choosing a recipient" :
                "revisa el mensaje antes de elegir un destinatario"
            XCTAssertTrue(sharing.label.contains(review))
            let price = membership.staticTexts.matching(NSPredicate(format: "identifier IN %@", [
                "membership.catalogPrice", "membership.priceGuidance", "membership.storefrontGuidance"
            ])).firstMatch
            reveal(price, hitTarget: false, searchTowardStart: true, in: membership)
            switch price.identifier {
            case "membership.catalogPrice":
                XCTAssertTrue(price.label.contains(language == "en" ? "per year" : "al año"))
            case "membership.storefrontGuidance":
                let expected = language == "en" ? [
                    "Free planning is available in Mexico. Open your household to check your planning access.",
                    "New annual subscriptions are unavailable on this storefront. You can keep planning for free."
                ] : [
                    "En México puedes planear gratis. Abre tu hogar para consultar tu acceso.",
                    "Las suscripciones anuales nuevas no están disponibles en esta tienda. Puedes seguir planeando gratis."
                ]
                XCTAssertTrue(expected.contains(price.label), price.label)
                XCTAssertFalse(membership.staticTexts["membership.catalogPrice"].exists)
            default:
                XCTAssertEqual(price.identifier, "membership.priceGuidance")
                XCTAssertTrue(price.label.contains(language == "en" ? "App Store price is unavailable" : "precio del App Store no está disponible"))
                XCTAssertTrue(price.label.contains(language == "en" ? "sign in" : "iniciar sesión"))
            }
            reveal(membership.buttons["membership.offlinePrivacy"], in: membership)
            XCTAssertFalse(app.buttons["membership.subscribe"].exists)
            capture("Signed-out membership and privacy in " + language)
            app.terminate()
        }
    }

    func testEnglishMembershipKeepsRejectedEmailAndRetriesWithoutLeavingSetup() {
        checkMembershipEmailRetry(spanish: false)
    }

    func testMexicanSpanishMembershipKeepsRejectedEmailAndRetriesWithoutLeavingSetup() {
        checkMembershipEmailRetry(spanish: true)
    }

    private func checkMembershipEmailRetry(spanish: Bool) {
        app.launchArguments = ["--ui-testing", "--guardian-enrollment-fixture", "--guardian-fixture-root",
                               "--reset-guardian-root-fixture", "--household-first-sign-in", "--reject-first-email-code",
                               "-AppleLanguages", spanish ? "(es-MX)" : "(en-US)", "-AppleLocale", spanish ? "es_MX" : "en_US"]
        app.launch()
        tap("settings")
        tap(spanish ? "Membresía del hogar" : "Household membership")
        let membership = signedOutMembershipContent
        XCTAssertTrue(membership.waitForExistence(timeout: 8))
        let account = membership.buttons["membership.accountOptions"]
        reveal(account, in: membership)
        account.tap()
        let email = spanish ? "Correo electrónico" : "Email"
        let send = spanish ? "Enviarme un código por correo" : "Email me a code"
        let address = "shopper@example.invalid"
        tap(spanish ? "Crear una cuenta" : "Create an account")
        let field = app.textFields[email]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.label, email)
        type(field, address)
        XCTAssertFalse(app.buttons[send].isEnabled)
        toggle("household.adultEmailDeclaration")
        tap(send)
        let notice = app.staticTexts["household.notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.isHittable)
        XCTAssertEqual(notice.label, spanish
            ? "No se pudo enviar un código de acceso. Revisa el correo electrónico o sigue planificando gratis."
            : "A sign-in code could not be sent. Check the email address or continue planning for free.")
        XCTAssertEqual(field.value as? String, address)
        tap(send)
        let code = spanish ? "Código de acceso del correo" : "Email sign-in code"
        let codeField = app.secureTextFields[code]
        XCTAssertTrue(codeField.waitForExistence(timeout: 10))
        XCTAssertEqual(codeField.label, code)
        type(codeField, "123456")
        tap(spanish ? "Verificar código" : "Verify code")
        XCTAssertTrue(app.buttons["Fixture family"].waitForExistence(timeout: 10))
    }

    func testMembershipRestoreLeavesSignupAndItsCodeBehind() {
        app.launchArguments = ["--ui-testing", "--guardian-enrollment-fixture", "--guardian-fixture-root",
                               "--reset-guardian-root-fixture", "--household-first-sign-in",
                               "-AppleLanguages", "(en-US)", "-AppleLocale", "en_US"]
        app.launch()
        tap("settings")
        tap("Household membership")
        let membership = signedOutMembershipContent
        XCTAssertTrue(membership.waitForExistence(timeout: 8))
        let account = membership.buttons["membership.accountOptions"]
        reveal(account, in: membership)
        account.tap()
        tap("Create an account")
        let email = app.textFields["Email"]
        XCTAssertTrue(email.waitForExistence(timeout: 8))
        let address = "shopper@example.invalid"
        type(email, address)
        toggle("household.adultEmailDeclaration")
        tap("Email me a code")
        let code = app.secureTextFields["Email sign-in code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(membership.waitForExistence(timeout: 8))
        let restore = membership.buttons["membership.alreadyPaid"]
        reveal(restore, in: membership)
        restore.tap()
        tap("membership.accountOptions")
        XCTAssertTrue(app.staticTexts["household.adultRestoreGuide"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Create an account"].exists)
        XCTAssertFalse(app.switches["household.adultEmailDeclaration"].exists)
        XCTAssertFalse(code.exists)
        XCTAssertEqual(email.value as? String, address)
        capture("Original account sign-in after leaving a signup")
        tap("Email me a code")
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        type(code, "123456")
        tap("Verify code")
        XCTAssertTrue(app.buttons["Fixture family"].waitForExistence(timeout: 10))
        assertHeadingBelowNavigation(element("household.restoreHeading"))
        XCTAssertFalse(app.buttons["Create household"].exists)
        XCTAssertFalse(app.secureTextFields["household.invite.code"].exists)
        capture("Recover the original household after verification")
    }

    private func assertHeadingBelowNavigation(_ heading: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars["Household"]
        XCTAssertTrue(bar.waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertTrue(heading.waitForExistence(timeout: 8), file: file, line: line)
        XCTAssertFalse(heading.frame.isEmpty, file: file, line: line)
        XCTAssertGreaterThanOrEqual(heading.frame.minY, bar.frame.maxY - 1,
                                    "The title covers the first instruction after verification.", file: file, line: line)
    }

    func testPantryOffersHouseholdChoiceWithoutRevealingPrivateFood() {
        app.launchArguments = ["--ui-testing", "--guardian-enrollment-fixture", "--guardian-fixture-root",
                               "--reset-guardian-root-fixture", "--household-first-sign-in", "--pantry-household-choice",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        tap("pantry.openHousehold")
        let family = app.buttons["Fixture family"]
        XCTAssertTrue(family.waitForExistence(timeout: 10))
        XCTAssertFalse(family.isEnabled)
        XCTAssertTrue(app.staticTexts["household.chooseInstructions"].exists)
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)
        toggle("Keep my existing work private on this phone")
        XCTAssertTrue(family.isEnabled)
        XCTAssertFalse(app.staticTexts["household.chooseInstructions"].exists)
        tap("Fixture family")
        XCTAssertTrue(app.buttons["Refresh household"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["Unlock private workspace"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)
    }

    func testMembershipListRetriesAfterVerifiedSignInWithoutAnotherCode() {
        signInFromPrivateSettings(hasHousehold: true, loseFirstWorkspaceList: true)
        let retry = app.buttons["household.workspaces.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Create household"].exists)
        XCTAssertFalse(app.buttons["Email me a code"].exists)
        tap("household.workspaces.retry")
        let family = app.buttons["Fixture family"]
        XCTAssertTrue(family.waitForExistence(timeout: 10))
        XCTAssertFalse(family.isEnabled)
        toggle("Keep my existing work private on this phone")
        tap("Fixture family")
        XCTAssertTrue(app.buttons["Refresh household"].waitForExistence(timeout: 10))
    }

    func testFirstSignInWithoutHouseholdsShowsOnlySetupPrivacyChoice() {
        signInFromPrivateSettings(hasHousehold: false)
        let adult = app.switches["I confirm I am an adult"]
        XCTAssertTrue(adult.waitForExistence(timeout:10))
        XCTAssertFalse(app.switches["Keep my existing work private on this phone"].exists)
        type(app.textFields["Your household alias"], "First shopper")
        toggle("I confirm I am an adult")
        type(app.textFields["Household name"], "First household")
        let create = app.buttons["Create household"]
        reveal(create, hitTarget:false)
        XCTAssertFalse(create.isEnabled)
        toggle("Keep my lists and plans private when creating or joining a household", searchTowardStart:true)
        reveal(create)
        XCTAssertTrue(create.isEnabled)
    }

    func testAdultInvitationShowsHouseholdAndOfferedRoleBeforeExplicitJoin() {
        signInFromPrivateSettings(hasHousehold: false, adultInvite: true)
        let adult = app.switches["I confirm I am an adult"]
        XCTAssertTrue(adult.waitForExistence(timeout: 10), app.debugDescription)
        toggle("I confirm I am an adult")
        let token = "10000000-0000-4000-8000-000000000001." + String(repeating: "a", count: 43)
        type(app.secureTextFields["household.invite.code"], token)
        let household = element("household.invite.household"), role = element("household.invite.role")
        reveal(household, hitTarget: false)
        XCTAssertEqual(household.label, "Fixture family")
        reveal(role, hitTarget: false)
        XCTAssertEqual(role.label, "Adult contributor")
        XCTAssertEqual(element("household.invite.access").label, "You can send and track your own grocery requests for free.")
        let join = app.buttons["household.invite.join"]
        reveal(join, hitTarget: false)
        XCTAssertFalse(join.isEnabled)
        XCTAssertFalse(app.buttons["Refresh household"].exists)
        let privacyInstruction = element("household.invite.privacyInstruction")
        XCTAssertTrue(privacyInstruction.exists)
        XCTAssertEqual(app.switches.matching(NSPredicate(format: "label == %@", "Keep my lists and plans private when creating or joining a household")).count, 1)
        capture("Signed-in invitation before choosing Join")
        toggle("Keep my lists and plans private when creating or joining a household", searchTowardStart: true)
        reveal(join)
        XCTAssertTrue(join.isEnabled)
        XCTAssertFalse(privacyInstruction.exists)
        join.tap()
        XCTAssertTrue(app.buttons["Refresh household"].waitForExistence(timeout: 10))
        XCTAssertFalse(join.exists)
    }

    func testPrivateSettingsFirstSignInContinuesToHouseholdAndBackgroundReturnsToLock() {
        signInFromPrivateSettings(hasHousehold: true)

        // Nothing else is tapped between verification and choosing the household.
        let family = app.buttons["Fixture family"]
        XCTAssertTrue(family.waitForExistence(timeout:10))
        XCTAssertFalse(family.isEnabled)
        XCTAssertEqual(app.switches["Keep my existing work private on this phone"].value as? String,"0")
        XCTAssertEqual(app.tabBars.count,0)
        XCTAssertFalse(app.buttons["settings"].exists)
        assertHeadingBelowNavigation(app.staticTexts["Join or create a household"])
        capture("First sign-in continued to household with consent off")
        toggle("Keep my existing work private on this phone")
        XCTAssertTrue(family.isEnabled)
        tap("Fixture family")
        XCTAssertTrue(app.buttons["Refresh household"].waitForExistence(timeout:10))
        XCTAssertEqual(app.tabBars.count,0)
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for:.runningBackground,timeout:8))
        app.activate()
        let unlock = app.buttons["Unlock private workspace"]
        XCTAssertTrue(unlock.waitForExistence(timeout:10))
        XCTAssertFalse(family.exists)
        XCTAssertEqual(app.tabBars.count,0)
        app.buttons["Household requests"].tap()
        XCTAssertTrue(app.buttons["Unlock household access"].waitForExistence(timeout:5))
        XCTAssertFalse(family.exists)
        let back = app.navigationBars["Household"].buttons.element(boundBy: 0)
        XCTAssertTrue(back.isHittable)
        back.tap()
        XCTAssertTrue(unlock.waitForExistence(timeout: 5))
        XCTAssertEqual(app.tabBars.count, 0)

        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-guardian-root-fixture" }
        app.launch()
        XCTAssertTrue(unlock.waitForExistence(timeout:10))
        XCTAssertFalse(family.exists)
        XCTAssertEqual(app.tabBars.count,0)
    }
    func testRealRootLeaveCancelAndConfirmedExitRestoreLockedAdultAccess() { rootLifecycle(synthetic:false) }
    func testRealRootColdChildMarkerAndSyntheticVaultCleanupPreserveAdultData() { rootLifecycle(synthetic:true) }
    private func rootLifecycle(synthetic: Bool) {
        let evidence = synthetic ? "Synthetic child vaults" : "Empty child vaults"
        launch("--guardian-fixture-root",rootSynthetic:synthetic)
        XCTAssertEqual(app.tabBars.count,0)
        app.buttons["Household requests"].tap()
        let boundary = app.staticTexts["guardian.childEntryBoundary"]
        XCTAssertTrue(boundary.waitForExistence(timeout: 8))
        XCTAssertTrue(boundary.label.contains("even if child sign-in is unavailable"))
        XCTAssertTrue(boundary.label.contains("iPhone’s passcode"))
        tap("household.childInvitation")
        var leave=element("guardian.leaveChildSpace")
        XCTAssertTrue(leave.waitForExistence(timeout:10))
        XCTAssertFalse(app.buttons["Unlock private workspace"].exists)
        XCTAssertFalse(element("settings.help").exists)
        XCTAssertEqual(app.tabBars.count,0)
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)

        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:leave)],timeout:10),.completed)
        leave.tap()
        XCTAssertTrue(element("guardian.leaveChildCancel").waitForExistence(timeout:5))
        element("guardian.leaveChildCancel").tap()
        XCTAssertTrue(leave.exists)
        XCTAssertFalse(app.buttons["Unlock private workspace"].exists)
        XCTAssertEqual(app.tabBars.count,0)
        capture(evidence + " child root after cancel")

        // Kill while child mode is active. The real protected marker must choose
        // child root before any adult account/store is restored on the next launch.
        app.terminate()
        app.launchArguments.removeAll { $0 == "--reset-guardian-root-fixture" }
        app.launch()
        leave=element("guardian.leaveChildSpace")
        XCTAssertTrue(leave.waitForExistence(timeout:15))
        XCTAssertTrue(element("guardian.fixture.rootReady").waitForExistence(timeout:15))
        XCTAssertFalse(app.buttons["Unlock private workspace"].exists)
        XCTAssertFalse(element("settings.help").exists)
        XCTAssertEqual(app.tabBars.count,0)
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)
        capture(evidence + " cold child root")

        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"enabled == true"),object:leave)],timeout:10),.completed)
        leave.tap()
        let signOut = NSPredicate(format: "identifier == %@ AND label == %@", "guardian.confirmChildSignOut", "Sign out child")
        let matches = app.buttons.matching(signOut)
        XCTAssertTrue(matches.element(boundBy: 0).waitForExistence(timeout: 5))
        // iOS 27 exposes the confirmation action as a button nested inside a matching button.
        let actions = matches.allElementsBoundByIndex.filter { button in
            button.isHittable && !button.buttons.matching(signOut).allElementsBoundByIndex.contains(where: \.isHittable)
        }
        guard actions.count == 1, let confirm = actions.first else {
            XCTFail("Expected one tappable Sign out child action. \(matches.debugDescription)")
            return
        }
        confirm.tap()
        // No explicit fixture refresh: production RootView must observe presented=false.
        XCTAssertTrue(app.buttons["Unlock private workspace"].waitForExistence(timeout:10))
        XCTAssertFalse(element("guardian.leaveChildSpace").exists)
        XCTAssertEqual(app.tabBars.count,0)
        XCTAssertFalse(app.buttons["Shop"].exists); XCTAssertFalse(app.buttons["History"].exists)
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)
        let exitNotice=app.staticTexts.matching(identifier:"guardian.childExitNotice").firstMatch
        XCTAssertTrue(exitNotice.waitForExistence(timeout:5))
        XCTAssertTrue(visible(exitNotice,hitTarget:true))
        XCTAssertEqual(exitNotice.label,"Child access was removed from this device. Remote device revocation could not be confirmed; ask your guardian to review active permission.")
        XCTAssertFalse(app.staticTexts["Fictional adult private item"].exists)
        capture(evidence + " locked adult exit with honest remote cleanup notice")
        element("guardian.fixture.checkPreservation").tap()
        let preserved=element("guardian.fixture.preservation")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","adult records and inbox preserved; child vaults empty; adult locked"),object:preserved)],timeout:10),.completed)
        capture(evidence + " preserved private records and inbox")

        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["Unlock private workspace"].waitForExistence(timeout:15))
        XCTAssertFalse(element("guardian.leaveChildSpace").exists)
        XCTAssertEqual(app.tabBars.count,0)
    }
    func testVerifiedGuardianCanReviewAndCancelWholeChildAccountDeletionWithEnrollmentUnavailable() {
        signInFromPrivateSettings(hasHousehold: true)
        toggle("Keep my existing work private on this phone")
        tap("Fixture family")
        tap("Guardian controls")
        if #unavailable(iOS 18) {
            let done = app.buttons["guardian.closeControls"]
            XCTAssertTrue(done.waitForExistence(timeout: 10))
            done.tap()
            XCTAssertTrue(app.buttons["Refresh household"].waitForExistence(timeout: 10))
            tap("Guardian controls")
        }
        tap("guardian.childDeletionEntry")
        tap("guardian.reviewChildDeletion")
        let verify = element("guardian.verifyDeletionEmail")
        reveal(verify, hitTarget: false)
        XCTAssertFalse(verify.isEnabled)
        type(app.textFields["guardian.childDeletionEmail"], "child@example.invalid")
        tap("guardian.verifyDeletionEmail")
        tap("guardian.confirmChildDeletion")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout:5))
        let confirmation = alert.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Fixture child")).firstMatch
        XCTAssertTrue(confirmation.exists)
        XCTAssertTrue(confirmation.label.contains("the child’s access ends"))
        XCTAssertTrue(confirmation.label.contains("daily at 08:00 UTC"))
        XCTAssertTrue(confirmation.label.contains("more than one run"))
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(alert.exists)
        XCTAssertTrue(element("guardian.confirmChildDeletion").exists)
        XCTAssertFalse(app.buttons["Check deletion status"].exists)
        capture("Guardian cancelled permanent child account deletion after review")

        let reviewForm: XCUIElement?
        if #available(iOS 18, *) {
            tap("guardian.manualReviewEntry")
            reviewForm = nil
        } else {
            let deletionForm = app.collectionViews.containing(.button, identifier: "guardian.confirmChildDeletion").firstMatch
            let entry = deletionForm.buttons["guardian.manualReviewEntry"]
            reveal(entry, in: deletionForm)
            entry.tap()
            let form = app.collectionViews["guardian.manualReviewForm"]
            XCTAssertTrue(form.waitForExistence(timeout: 10))
            reviewForm = form
        }
        let closed = app.staticTexts["This review case is closed. Only a deletion receipt confirms that the account was erased."]
        reveal(closed, hitTarget: false, in: reviewForm)
        let unmatched = element("guardian.manualReviewCandidate")
        reveal(unmatched, in: reviewForm)
        XCTAssertTrue(unmatched.label.contains("account unconfirmed"))
        unmatched.tap()
        let investigationMessage = "A sign-in code was requested, but the child’s account has not been confirmed. Ask the review team to investigate the interrupted setup."
        let investigate = app.staticTexts.matching(NSPredicate(format: "label == %@", investigationMessage)).firstMatch
        reveal(investigate, hitTarget: false, in: reviewForm)
        let destructiveAction = (reviewForm ?? app).buttons["guardian.confirmChildDeletion"]
        XCTAssertFalse(destructiveAction.exists)
        capture("Private review for an interrupted setup with a separate closed case")
        if #unavailable(iOS 18) {
            app.buttons["guardian.closeManualReview"].tap()
            XCTAssertTrue(app.buttons["guardian.confirmChildDeletion"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["Check deletion status"].exists)
        }
    }

    func testSpanishChildInPartialSetupCanFindGuardianDeletionInstructions() {
        launch("--guardian-fixture-child",spanish:true)
        let help = element("guardian.childDeletionHelp")
        reveal(help,hitTarget:false)
        XCTAssertTrue(help.label.contains("Eliminar la cuenta de un menor"), help.label)
        XCTAssertFalse(element("guardian.childDeletionEntry").exists)
        XCTAssertFalse(element("guardian.confirmChildDeletion").exists)
        capture("Spanish partial child enrollment directs verified guardian to deletion")
    }

    func testUnavailableNeverOffersCreationOrAdultVerification() {
        launch("--guardian-fixture-unavailable")
        XCTAssertTrue(element("guardian.unavailable").exists)
        XCTAssertFalse(element("guardian.create").exists); XCTAssertFalse(element("guardian.verify").exists)
        capture("Guardian unavailable English")
    }
    func testSpanishLargestTextUnavailableGateRemainsReadableAndClosed() {
        launch("--guardian-fixture-unavailable",spanish:true)
        let unavailable=app.staticTexts.matching(identifier:"guardian.unavailable").firstMatch
        reveal(unavailable,hitTarget:false)
        alignTextBeginning(unavailable)
        XCTAssertTrue(unavailable.label.contains("no está disponible"))
        XCTAssertFalse(element("guardian.create").exists); XCTAssertFalse(element("guardian.verify").exists)
        capture("Guardian unavailable Spanish largest text beginning")
        scrollContent(upward:true)
        capture("Guardian unavailable Spanish largest text continuation")
    }
    func testUncertainAttemptCanRefreshButCannotSendAnotherVerification() {
        launch("--guardian-fixture-uncertain")
        selectSetup()
        state("Verification result is not confirmed")
        XCTAssertFalse(element("guardian.verify").exists)
        tap("guardian.refresh")
        XCTAssertFalse(element("guardian.verify").exists)
        reveal(element("guardian.fixture.verificationRequests"),hitTarget:false)
        XCTAssertEqual(element("guardian.fixture.verificationRequests").label,"0")
    }
    func testMexicoEnrollmentRequiresExplicitChildResidenceOnAMexicanDevice() {
        launch("--guardian-fixture-mexico", appleLocale: "es_MX")
        toggle("guardian.reviewedNotice", searchTowardStart: true)
        toggle("guardian.declaration")
        let create = element("guardian.create")
        reveal(create)
        XCTAssertFalse(create.isEnabled)
        let picker = element("guardian.childCountry")
        reveal(picker, searchTowardStart: true)
        XCTAssertTrue(picker.label.contains("Child's country of residence"))
        let placeholder = picker.staticTexts["Choose a country"]
        XCTAssertTrue(placeholder.exists && placeholder.isHittable)
        placeholder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let mexico = app.buttons["Mexico"]
        XCTAssertTrue(mexico.waitForExistence(timeout: 6) && mexico.isHittable)
        mexico.tap()
        tap("guardian.create")
        state("Adulthood verification needed")
        let confirmed = element("guardian.fixture.confirmedLocation")
        reveal(confirmed, hitTarget: false)
        XCTAssertEqual(confirmed.label, "MX")
    }
    func testNoticeDeclarationVerificationPermissionPairingAndDialogCancellation() {
        launch()
        reveal(element("guardian.create")); XCTAssertFalse(element("guardian.create").isEnabled)
        toggle("guardian.reviewedNotice", searchTowardStart: true); type(app.textFields["guardian.childLocation"], "US"); toggle("guardian.declaration")
        tap("guardian.create"); state("Adulthood verification needed")
        XCTAssertFalse(element("guardian.grant").exists)
        tap("guardian.verify"); state("Waiting for verified adulthood result")
        XCTAssertFalse(element("guardian.grant").exists)
        tap("guardian.fixture.providerVerified", searchTowardStart: true); state("Adulthood verified; permission still needed")
        reveal(element("guardian.grant")); XCTAssertFalse(element("guardian.grant").isEnabled)
        toggle("guardian.reviewedNotice", searchTowardStart: true); type(app.textFields["guardian.childAlias"], "Sam")
        type(app.textFields["guardian.childSignInEmail"], "fictional-child@example.invalid"); toggle("guardian.grantReviewed")
        tap("guardian.grant"); state("Permission recorded; child invitation needed")
        capture("Guardian separate permission recorded")
        tap("guardian.invite"); XCTAssertTrue(element("guardian.invitationToken").waitForExistence(timeout:10))
        tap("household.shareBrowserInvitation")
        let activity = app.otherElements["ActivityListView"]
        XCTAssertTrue(activity.waitForExistence(timeout: 90))
        let popover = app.popovers.containing(.other, identifier: "ActivityListView").firstMatch
        if popover.exists {
            let invitation = activity.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", "https://fixture.invalid/child-invite", "fixture-opaque-invitation"
            )).firstMatch
            XCTAssertTrue(invitation.waitForExistence(timeout: 90))
            let dismiss = app.otherElements["PopoverDismissRegion"]
            XCTAssertTrue(dismiss.exists)
            let bounds = dismiss.frame, sheet = popover.frame
            let above = sheet.minY - bounds.minY, below = bounds.maxY - sheet.maxY
            let outsideY = above > below ? above / 2 : bounds.height - below / 2
            dismiss.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: bounds.width / 2, dy: outsideY)).tap()
        } else {
            guard let closeShare = readySystemShareClose(in: app) else { return }
            closeShare.tap()
        }
        XCTAssertTrue(activity.waitForNonExistence(timeout: 10))
        let invitationToken = element("guardian.invitationToken")
        XCTAssertTrue(invitationToken.waitForExistence(timeout: 10))
        let beforeCancel = invitationToken.label
        XCTAssertFalse(beforeCancel.isEmpty)
        let clearRetry = app.buttons["Check status, then clear local retry"]
        reveal(clearRetry, searchTowardStart: true)
        clearRetry.tap()
        let cancel = element("guardian.clearRetryCancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        // Scrolling back to the retry can unload the invitation row. Bring
        // it into view and verify continuity without printing its contents.
        reveal(invitationToken, hitTarget: false)
        XCTAssertTrue(invitationToken.exists && invitationToken.label == beforeCancel)
        let continueSharing=app.buttons["I finished sharing; continue to pairing"]; reveal(continueSharing); continueSharing.tap()
        tap("guardian.fixture.childClaimed", searchTowardStart: true); state("Child device is waiting for your confirmation")
        reveal(element("guardian.confirmChild")); XCTAssertFalse(element("guardian.confirmChild").isEnabled)
        type(app.textFields["guardian.pairingCode"], "ABCD2345"); tap("guardian.confirmChild")
        state("Child device confirmed; finish on that device")
        XCTAssertFalse(app.staticTexts["Own-request access is active"].exists)
        capture("Guardian pairing confirmed without local activation")
    }
    func testChildForgetCancelAndForegroundKeepTheSamePairingWithoutActivation() {
        launch("--guardian-fixture-child")
        type(app.secureTextFields["guardian.childToken"], "fixture-invitation"); tap("guardian.childClaim")
        XCTAssertTrue(element("guardian.childPairingCode").waitForExistence(timeout:10))
        let code=element("guardian.childPairingCode").label
        tap("guardian.childForget")
        XCTAssertTrue(element("guardian.childForgetCancel").waitForExistence(timeout:5)); element("guardian.childForgetCancel").tap()
        XCTAssertEqual(element("guardian.childPairingCode").label,code)
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(element("guardian.childRetry").waitForExistence(timeout:10)); tap("guardian.childRetry")
        XCTAssertEqual(element("guardian.childPairingCode").label,code)
        XCTAssertFalse(element("guardian.childFinish").exists)
    }
    func testCancelSetupDialogHasExplicitCancelAndForegroundRestoresStatus() {
        launch("--guardian-fixture-awaiting")
        selectSetup()
        let cancel=app.buttons["Cancel this setup"]; reveal(cancel); cancel.tap()
        XCTAssertTrue(element("guardian.cancelSetupCancel").waitForExistence(timeout:5)); element("guardian.cancelSetupCancel").tap()
        state("Adulthood verification needed")
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(app.collectionViews.firstMatch.waitForExistence(timeout:10))
        tap("guardian.refresh")
        selectSetup()
        state("Adulthood verification needed")
        reveal(element("guardian.verify"))
        XCTAssertTrue(element("guardian.verify").exists)
    }
}
#endif
