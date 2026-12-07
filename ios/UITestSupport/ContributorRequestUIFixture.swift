#if DEBUG && CONTRIBUTOR_CAPTURE_UI_FIXTURE
import SwiftUI
import HouseholdClient

@main struct RoomInTheCartContributorFixtureApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
                fixtureContent
            } else { Color.clear }
        }
    }
    @ViewBuilder private var fixtureContent: some View {
        #if AWAY_CARRYOVER_UI_FIXTURE
        if ProcessInfo.processInfo.arguments.contains("--away-carryover-fixture") { AwayCarryoverUIFixtureRoot() }
        else { otherFixtureContent }
        #else
        otherFixtureContent
        #endif
    }
    @ViewBuilder private var otherFixtureContent: some View {
        #if STOCK_REVIEW_UI_FIXTURE
        if ProcessInfo.processInfo.arguments.contains("--stock-review-fixture") { StockReviewUIFixtureRoot() }
        else { standardFixtureContent }
        #else
        standardFixtureContent
        #endif
    }
    @ViewBuilder private var standardFixtureContent: some View {
        if ProcessInfo.processInfo.arguments.contains("--adult-checks-fixture") {
            #if targetEnvironment(simulator)
            AdultChecksFixtureRoot()
            #endif
        }
        else if ProcessInfo.processInfo.arguments.contains("--receipt-file-source-fixture") {
            #if targetEnvironment(simulator)
            ReceiptFileSourceFixture()
            #endif
        }
        else if ProcessInfo.processInfo.arguments.contains("--import-recovery-fixture") { ImportRecoveryUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--staple-recall-fixture") {
            #if targetEnvironment(simulator)
            StapleRecallUIFixture()
            #endif
        }
        else if ProcessInfo.processInfo.arguments.contains("--membership-fixture") {
            #if targetEnvironment(simulator)
            MembershipUIFixtureRoot()
            #endif
        }
        else if ProcessInfo.processInfo.arguments.contains("--paid-pickup-recovery") {
            #if targetEnvironment(simulator)
            PaidPickupRecoveryFixtureRoot()
            #endif
        }
        else if ProcessInfo.processInfo.arguments.contains("--shared-delivery-fixture") { SharedDeliveryFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-operation-undo-fixture") { SharedOperationUndoFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-food-editor-fixture") { SharedFoodEditorFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-meal-fixture") { S17SharedMealFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-store-quotes-fixture") { S27StoreQuotesFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-records-fixture") { SharedRecordsUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--records-media-fixture") { RecordsMediaUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--measurement-fixture") { MeasurementUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--recipe-library-fixture") { RecipeLibraryUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--correction-privacy-fixture") { CorrectionPrivacyUIFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--history-grant-read-fixture") { H09HistoryGrantFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--shared-idea-fixture") { S26SharedMealIdeaFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--request-pack-fixture") { S24RequestPackFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--request-duplicates-fixture") { S23DuplicateRequestFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--household-devices-fixture") { HouseholdDevicesFixtureRoot() }
        else if ProcessInfo.processInfo.arguments.contains("--guardian-enrollment-fixture") { GuardianEnrollmentFixtureRoot() }
        else { ContributorRequestUIFixtureRoot() }
    }
}

/// Included only in an explicitly flagged test build. No live credential/provider path.
@MainActor final class ContributorRequestUIFixtureState: ObservableObject {
    @Published var household: HouseholdModel?
    @Published var requestPosts = 0
    @Published var persistedRequests = 0
    @Published var setupFailure = false
    @Published var reportPosts = 0
    @Published var reportText = ""
    @Published var unexpectedReportWrites = 0
    @Published var reportReadOnly = false
    var cookingReportFixture: Bool { server.cookingReport }
    func makeReportReadOnly() async {
        server.makeReportReadOnly()
        await household?.lifecycle?.loadHelper()
        reportReadOnly = true
    }
    private let server = ContributorRequestUIFixtureServer()
    func start() async {
        guard household == nil, ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        do {
            server.changed = { [weak self] posts, records in Task { @MainActor in self?.requestPosts = posts; self?.persistedRequests = records } }
            server.reportChanged = { [weak self] posts, text, unexpected in
                Task { @MainActor in
                    self?.reportPosts = posts; self?.reportText = text; self?.unexpectedReportWrites = unexpected
                }
            }
            ContributorRequestUIFixtureProtocol.handler = server.respond
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ContributorRequestUIFixtureProtocol.self]
            let transport = HTTPTransport(session: URLSession(configuration: config))
            let auth = AdultAuth(configuration: try .init(projectURL: URL(string: "https://contributor-identity.invalid")!, publishableKey: "sb_publishable_fixture_only"), vault: ContributorRequestUIFixtureVault(), transport: transport)
            let service = HouseholdService(configuration: try .init(baseURL: URL(string: "https://contributor-household.invalid")!), auth: auth, deviceVault: ContributorRequestUIFixtureVault(), transport: transport)
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UITestWorkspace/ContributorRequest-" + UUID().uuidString, isDirectory: true)
            let model = HouseholdModel(auth: auth, service: service, outboxURL: directory.appendingPathComponent("outbox.json"), deletionVault: ContributorRequestUIFixtureVault(), exitVault: ContributorRequestUIFixtureVault(), guardianChildOnly: server.childPickups)
            if server.childPickups {
                _ = try await auth.verifyEmailCode(email: "child@example.invalid", code: "123456")
                let access = try await auth.childInvitationAccess()
                try await model.adoptGuardianChildEnrollment(receipt: server.childReceipt(), expectedAccess: access)
                household = model
                return
            }
            model.email = "sam@example.invalid"; model.code = "123456"; await model.verifyCode()
            if server.helperReadback, let lifecycle = model.lifecycle {
                lifecycle.keepLocalPrivate = true
                lifecycle.adultAttestation = true
                lifecycle.invitationCode = server.household + "." + String(repeating: "a", count: 43)
                await lifecycle.previewInvitation()
                await lifecycle.redeemInvitation()
                guard lifecycle.isHelper else { setupFailure = true; return }
                if server.cookingReport { lifecycle.correction = "Keep the original correction draft" }
                household = model
                return
            }
            guard let workspace = model.workspaces.first else { setupFailure = true; return }
            model.keepLocalPrivate = true; await model.join(workspace)
            if server.preferenceOrganizer || server.preferenceReader {
                guard model.mealPreferenceScope?.administer == server.preferenceOrganizer else { setupFailure = true; return }
                household = model
                return
            }
            if server.pantryCorrection {
                guard model.householdPantryScope?.managesGrants == true else { setupFailure = true; return }
                household = model
                return
            }
            guard model.contributorRequestScope != nil else { setupFailure = true; return }
            if server.rejectedCorrection {
                model.item = "Cereal"
                await model.sendRequest()
                guard let cereal = model.requests.first else { setupFailure = true; return }
                model.edit(cereal)
                model.quantity = "2 boxes"
                await model.sendRequest()
                guard model.canReviewRejectedCorrection else { setupFailure = true; return }
                model.item = "Rice"
                model.quantity = "3 bags"
            }
            household = model
        } catch { setupFailure = true }
    }
}
struct ContributorRequestUIFixtureRoot: View {
    @StateObject private var fixture = ContributorRequestUIFixtureState()
    var body: some View {
        if !Set(["--household-receipt-fixture", "--household-tonight-fixture"]).isDisjoint(with: ProcessInfo.processInfo.arguments) {
            if let household = fixture.household {
                GroceryWindow(notificationDelegate: SurfaceNotificationDelegate(), household: household)
            } else {
                Group {
                    if fixture.setupFailure { Text("Fixture setup failed") }
                    else { ProgressView() }
                }.task { await fixture.start() }
            }
        } else { contributorContent }
    }
    private var contributorContent: some View {
        VStack(spacing: 0) {
            Text("Fixture request POSTs: \(fixture.requestPosts)").accessibilityIdentifier("fixture.requestPosts")
            Text("Fixture saved requests: \(fixture.persistedRequests)").accessibilityIdentifier("fixture.requestRows")
            if fixture.cookingReportFixture {
                Text("Report POSTs: \(fixture.reportPosts)").accessibilityIdentifier("fixture.reportPosts")
                Text("Other writes: \(fixture.unexpectedReportWrites)").accessibilityIdentifier("fixture.reportOtherWrites")
                Text(fixture.reportText).lineLimit(1).accessibilityLabel(fixture.reportText).accessibilityIdentifier("fixture.reportText")
                Button(fixture.reportReadOnly ? "Fixture grant is read-only" : "Fixture make grant read-only") {
                    Task { await fixture.makeReportReadOnly() }
                }.disabled(fixture.reportReadOnly).accessibilityIdentifier("fixture.reportReadOnly")
            }
            if let household = fixture.household {
                NavigationStack {
                    if household.guardianChildOnly { GuardianChildRequestsView(household: household) }
                    else { HouseholdSettingsView(model: household) }
                }
            } else if fixture.setupFailure { Text("Fixture setup failed").accessibilityIdentifier("fixture.failure") }
            else { ProgressView("Opening isolated contributor fixture") }
        }.task { await fixture.start() }
    }
}
final class ContributorRequestUIFixtureVault: RefreshTokenVault, @unchecked Sendable {
    private var value: String?
    func read() throws -> String? { value }; func write(_ value: String) throws { self.value = value }; func clear() throws { value = nil }
}
private final class ContributorRequestUIFixtureServer: @unchecked Sendable {
    let household = UUID().uuidString.lowercased(), member = UUID().uuidString.lowercased(), shop = UUID().uuidString.lowercased()
    let rejectedCorrection = ProcessInfo.processInfo.arguments.contains("--rejected-correction-fixture")
    let cookingReport = ProcessInfo.processInfo.arguments.contains("--cook-report-fixture")
    let messageSafety = ProcessInfo.processInfo.arguments.contains("--message-safety-fixture")
    private var firstReportBytes: Data?
    private var senderBlocked = false
    var helperReadback: Bool { cookingReport || ProcessInfo.processInfo.arguments.contains("--helper-revision-fixture") }
    private let reportLock = NSLock()
    private var readOnlyReport = false
    private var reportReceipts: [String: [String: Any]] = [:]
    private var reportPosts = 0
    private var reportText = ""
    private var reportUnexpectedWrites = 0
    var reportChanged: ((Int, String, Int) -> Void)?
    func makeReportReadOnly() { reportLock.withLock { readOnlyReport = true } }
    let grant = UUID().uuidString.lowercased()
    let preferenceOrganizer = ProcessInfo.processInfo.arguments.contains("--household-meal-organizer")
    let preferenceReader = ProcessInfo.processInfo.arguments.contains("--household-meal-reader")
    private var preferenceRevision: String?
    private var profile: [String: Any]?
    private let reader = UUID().uuidString.lowercased()
    private var readerEnabled = false
    private let tonightFixture = ProcessInfo.processInfo.arguments.contains("--household-tonight-fixture")
    private let tonightHasShop = ProcessInfo.processInfo.arguments.contains("--tonight-assigned-shop")
    private var savedTonight: [String: Any]?
    private let tonightLabelFixture = ProcessInfo.processInfo.arguments.contains("--tonight-package-review")
    private var tonightReads = 0
    private var chosenTonight: [String: Any]?
    private let tonightRecipeID = UUID().uuidString
    private let tonightIngredientID = UUID().uuidString
    private let receiptFixture = ProcessInfo.processInfo.arguments.contains("--household-receipt-fixture")
    private let receiptReplayWindow = UUID()
    private var receiptWindowAttempts = 0
    private var receiptCommandAttempts = 0
    private var receiptLots: [[String: Any]] = []
    var pantryCorrection: Bool { tonightFixture || receiptFixture || ProcessInfo.processInfo.arguments.contains("--household-pantry-correction") ||
        ProcessInfo.processInfo.arguments.contains("--household-staple-reminders") }
    private let stapleFixture = ProcessInfo.processInfo.arguments.contains("--household-staple-reminders")
    private var stapleRevision = UUID().uuidString
    private let stapleGroup = UUID().uuidString
    private var stapleAnswered = false
    private var extraStapleName: String?
    private let extraGroup = UUID().uuidString
    private let extraHead = UUID().uuidString
    private let pastSources = [UUID().uuidString, UUID().uuidString, UUID().uuidString]
    private let pantryDevice = UUID().uuidString, pantryLot = UUID().uuidString
    private var pantryRow: [String: Any]?
    private var pantryReceipts: [String: [String: Any]] = [:]
    let childPickups = ProcessInfo.processInfo.arguments.contains("--guardian-request-pickups-fixture")
    private let rejectCurrentChildPickup = ProcessInfo.processInfo.arguments.contains("--reject-current-child-pickup-fixture")
    private let nextOnlyPickup = "22222222-2222-4222-8222-222222222222"
    private let childSession = UUID().uuidString.lowercased()

    func childReceipt() throws -> ChildEnrollmentReceipt {
        let receipt = ["householdId": household, "memberId": member, "role": "contributor",
                       "deviceId": UUID().uuidString.lowercased(), "deviceToken": try GuardianSecret.generate()]
        return try JSONDecoder().decode(ChildEnrollmentReceipt.self, from: JSONSerialization.data(withJSONObject: receipt))
    }
    private var helperReads = 0
    private var rows: [[String: Any]] = [], receipts: [String: [String: Any]] = [:], posts = 0
    var changed: ((Int, Int) -> Void)?
    func respond(_ request: URLRequest) throws -> (Int, Data) {
        guard request.url?.host?.hasSuffix(".invalid") == true else { throw URLError(.unsupportedURL) }
        let path = request.url!.path
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream { stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        func response(_ value: Any, _ status: Int = 200) throws -> (Int, Data) { (status, try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) }
        if preferenceOrganizer || preferenceReader {
            let role = preferenceOrganizer ? "organizer" : "contributor"
            if path == "/v1/me/workspaces" { return try response(["workspaces": [["householdId": household, "label": "Fixture home", "role": role]]]) }
            if path.hasSuffix("/devices") { return try response(["deviceId": pantryDevice, "deviceToken": "fixture-token"], 201) }
            if path.hasSuffix("/bootstrap") {
                let caps = preferenceOrganizer ? ["meal_preferences_read", "meal_preferences_admin"] : ["meal_preferences_read"]
                return try response(["household": ["id": household, "label": "Fixture home"], "memberId": member, "role": role,
                                     "enrolled": true, "queueConsent": false, "capabilities": caps])
            }
            if path.hasSuffix("/language-assistance/meal-preference") {
                guard preferenceOrganizer, request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-sam",
                      request.value(forHTTPHeaderField: "X-Device-Token") == "fixture-token"
                else { return try response([:], 403) }
                if request.httpMethod == "GET" { return try response(["version": 1, "available": true]) }
                guard Set(json.keys) == ["version", "requestID", "issuedAt", "locale", "consent", "sourceLines"],
                      json["consent"] as? Bool == true, let requestID = json["requestID"] as? String,
                      let lines = json["sourceLines"] as? [[String: String]], lines.count == 1,
                      let line = lines.first, Set(line.keys) == ["id", "text"], let id = line["id"], let note = line["text"],
                      ["I dislike peas", "I dislike okra"].contains(note) else { return try response([:], 400) }
                if note == "I dislike okra" {
                    // Another organizer edits the profile while the language request is in flight.
                    preferenceRevision = UUID().uuidString
                }
                return try response(["version": 1, "requestID": requestID, "suggestions": [
                    ["sourceLineID": id, "kind": "dislike", "quote": note == "I dislike peas" ? "peas" : "okra"]]])
            }
            if path.hasSuffix("/meal-preferences") {
                if preferenceReader && profile == nil {
                    profile = ["exclusions": ["peanut"], "timeLimit": ["maximumMinutes": 20, "strict": true], "preferredBrands": [], "dislikes": [], "strictBrands": false,
                               "strictDislikes": false, "strictEffort": false]
                    preferenceRevision = UUID().uuidString
                }
                if request.httpMethod == "POST" {
                    guard preferenceOrganizer else { return try response(["error": ["code": "unavailable"]], 404) }
                    guard json["grantEpoch"] as? Int == 0, json["expectedRevision"] != nil,
                          (json["expectedRevision"] as? String)?.lowercased() == preferenceRevision?.lowercased()
                    else { return try response(["error": ["code": "refresh"]], 409) }
                    profile = json["settings"] as? [String: Any]
                    preferenceRevision = UUID().uuidString
                }
                return try response(["v": 1, "householdId": household, "grantEpoch": 0, "supportsTimeLimit": true, "canWrite": preferenceOrganizer,
                                     "settings": profile as Any? ?? NSNull(), "revision": preferenceRevision as Any? ?? NSNull()])
            }
            if path.hasSuffix("/meal-preferences/grants") {
                guard preferenceOrganizer else { return try response(["error": ["code": "unavailable"]], 404) }
                if request.httpMethod == "POST" { readerEnabled = json["enabled"] as? Bool == true }
                return try response(["v": 1, "adults": [["memberId": reader, "label": "Alex", "enabled": readerEnabled, "grantEpoch": readerEnabled ? 1 : 0]]])
            }
        }
        if pantryCorrection {
            if receiptFixture, path.hasSuffix("/replay-windows"), request.httpMethod == "POST" {
                receiptWindowAttempts += 1
                if receiptWindowAttempts == 1 { throw URLError(.notConnectedToInternet) }
                return try response(["id": receiptReplayWindow.uuidString, "expiresAt": "2099-01-01T00:00:00Z"])
            }
            if receiptFixture || tonightFixture, path.contains("/pantry") {
                guard path.hasPrefix("/v1/households/" + household + "/pantry"),
                      request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-sam",
                      request.value(forHTTPHeaderField: "X-Device-Token") == "fixture-token" else {
                    return try response([:], 403)
                }
            }
            if path == "/v1/me/workspaces" {
                return try response(["workspaces": [["householdId": household, "label": "Fixture home", "role": "organizer"]]])
            }
            if path.hasSuffix("/devices") { return try response(["deviceId": pantryDevice, "deviceToken": "fixture-token"], 201) }
            if tonightFixture, path.hasSuffix("/bootstrap") {
                var projection: [String: Any] = ["household": ["id": household, "label": "Fixture home"], "memberId": member,
                    "role": tonightHasShop ? "shopper" : "organizer", "enrolled": true, "queueConsent": false,
                    "capabilities": ["household_pantry", "household_tonight", "household_pantry_grants", "household_admin"] +
                        (tonightHasShop ? ["shopper_commands", "shopper_inbox", "request_preview"] : [])]
                if tonightHasShop { projection["shopId"] = shop }
                return try response(projection)
            }
            if path.hasSuffix("/bootstrap") {
                return try response(["household": ["id": household, "label": "Fixture home"], "memberId": member, "role": "organizer",
                                     "enrolled": true, "queueConsent": false, "capabilities": ["household_pantry", "household_pantry_grants"]])
            }
            if tonightFixture, path.hasSuffix("/pantry/tonight/recipes"), request.httpMethod == "POST" {
                guard let recipe = json["recipe"] as? [String: Any], let id = json["recipeId"] as? String,
                      let title = recipe["title"], let portions = recipe["portions"], json["reviewed"] as? Bool == true,
                      let rows = recipe["ingredients"] as? [[String: Any]], rows.count == 1,
                      let line = rows.first, let name = line["name"], let ingredient = line["id"],
                      (line["reviewedLotIds"] as? [String])?.map({ $0.lowercased() }) == [pantryLot.lowercased()] else { return try response([:], 400) }
                if tonightLabelFixture {
                    guard let labels = recipe["productReviews"] as? [[String: Any]], labels.count == 1, let statement = labels.first,
                          (statement["lotId"] as? String)?.lowercased() == pantryLot.lowercased(),
                          (statement["observationId"] as? String)?.lowercased() == extraHead.lowercased(),
                          statement["brands"] as? [String] == ["North Farm"], statement["reviewedIngredientDetails"] as? [String] == [] else {
                        return try response([:], 409)
                    }
                }
                let previous = savedTonight?["recipeRevision"] as? Int
                guard (json["baseRevision"] as? Int) == previous, savedTonight == nil || savedTonight?["recipeId"] as? String == id else {
                    return try response([:], 409)
                }
                let revision = (previous ?? 0) + 1
                savedTonight = ["recipeId": id, "recipeRevision": revision, "title": title, "portions": portions, "reviewedRecipe": recipe,
                    "status": "eligible", "ingredients": [["id": ingredient, "name": name, "status": "covered", "useSoon": false]],
                    "reviewToken": String(repeating: "a", count: 64), "checkoutEstimate": "noPurchaseNeeded"]
                return try response(["recipeId": id, "recipeRevision": revision])
            }
            if tonightFixture, path.hasSuffix("/pantry/tonight") {
                tonightReads += 1
                let revised = tonightReads > 1 && ProcessInfo.processInfo.arguments.contains("--tonight-stock-changed")
                let existing: [String: Any] = ["recipeId": tonightRecipeID, "recipeRevision": 1, "title": "Household bean bowls",
                    "portions": 3, "minutes": 20, "status": "eligible", "reviewToken": String(repeating: "b", count: 64),
                    "ingredients": [["id": tonightIngredientID, "name": "Beans", "status": "covered", "useSoon": true]],
                    "checkoutEstimate": "noPurchaseNeeded"]
                if tonightLabelFixture, savedTonight == nil {
                    let source: [String: Any] = ["title": "Reviewed rice supper", "portions": 2, "ingredients": [
                        ["id": tonightIngredientID, "name": "Rice", "quantity": ["amount": ["numerator": 2, "denominator": 1],
                         "unit": "count", "originalLiteral": "2"], "reviewedLotIds": [pantryLot]] as [String: Any]
                    ]]
                    savedTonight = ["recipeId": tonightRecipeID, "recipeRevision": 1, "title": "Reviewed rice supper", "portions": 2,
                        "status": "unresolved", "ingredients": [["id": tonightIngredientID, "name": "Rice", "status": "unknown", "useSoon": false]],
                        "checkoutEstimate": "incomplete", "reviewedRecipe": source]
                }
                let recipes = savedTonight.map { [$0] } ?? (tonightHasShop ? [existing] : [])
                return try response(["v": 1, "householdId": household, "grantEpoch": 0, "pantryRevision": revised ? 1 : 0,
                    "asOf": "2026-11-17T10:00:00Z", "canReviewRecipes": !tonightHasShop, "recipes": recipes, "excludedCount": 0])
            }
            if tonightFixture, tonightHasShop, path.hasSuffix("/shops/" + shop) {
                let quote: [String: Any] = ["currency": "USD", "scope": "wholeCheckout", "complete": false,
                    "capScope": "unknown", "fee": ["kind": "fixed"], "observedAt": "2026-11-16T00:00:00Z", "expiresAt": "2099-01-01T00:00:00Z"]
                return try response(["shopId": shop, "shopRevision": chosenTonight == nil ? 1 : 2, "authorityEpoch": 1,
                    "phase": "draft", "meals": chosenTonight.map { [$0] } ?? [], "quote": quote, "lines": []])
            }
            if tonightFixture, path.hasSuffix("/commands") {
                guard tonightHasShop, chosenTonight == nil, json["shopId"] as? String == shop, json["kind"] as? String == "meal.chooseTonight",
                      let body = json["body"] as? [String: Any], let id = body["occurrenceId"] as? String,
                      (body["recipeId"] as? String)?.lowercased() == tonightRecipeID.lowercased(),
                      body["reviewToken"] as? String == String(repeating: "b", count: 64),
                      let day = body["day"] as? String else { return try response([:], 409) }
                chosenTonight = ["occurrenceId": id, "revision": 1, "meal": ["title": "Household bean bowls", "kind": "dinner",
                    "day": day, "portions": 3, "protected": false]]
                return try response(["operationId": UUID().uuidString, "occurrenceId": id, "kind": "meal.chooseTonight", "shopId": shop,
                    "shopRevision": 2, "authorityEpoch": 1, "disposition": "meal_chosen"])
            }
            if stapleFixture && path.hasSuffix("/pantry/staples") {
                let zone: String
                if request.httpMethod == "POST" {
                    guard let action = json["action"] as? [String: Any], let kind = action["kind"] as? String,
                          (json["expectedRevision"] as? String)?.lowercased() == stapleRevision.lowercased() else { throw URLError(.badServerResponse) }
                    switch kind {
                    case "answer" where action["choice"] as? String == "stillHave": stapleAnswered = true
                    case "purchase" where (action["lotId"] as? String)?.lowercased() == pantryLot.lowercased():
                        guard (action["observationId"] as? String)?.lowercased() == extraHead.lowercased(),
                              let name = action["name"] as? String, !name.isEmpty else { throw URLError(.badServerResponse) }
                        extraStapleName = name
                    default: throw URLError(.badServerResponse)
                    }
                    stapleRevision = UUID().uuidString
                    zone = json["zone"] as? String ?? "UTC"
                } else {
                    zone = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "zone" })?.value ?? "UTC"
                }
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(identifier: zone)
                formatter.dateFormat = "yyyy-MM-dd"
                let today = formatter.string(from: Date())
                let purchases = zip(pastSources, ["2026-09-01", "2026-09-08", "2026-09-15"]).map { ["lotId": $0.0, "day": $0.1, "foodName": "Milk"] }
                let prompt: [String: Any] = ["purchaseDays": 3, "intervalDays": 7, "dueDay": "2026-09-22", "basis": String(repeating: "a", count: 64)]
                var groups: [[String: Any]] = [["id": stapleGroup, "name": "Milk", "purchases": purchases, "prompt": stapleAnswered ? NSNull() as Any : prompt]]
                if let extraStapleName {
                    groups.append(["id": extraGroup, "name": extraStapleName, "purchases": [["lotId": pantryLot, "day": String(today), "foodName": "Oats"]], "prompt": NSNull()])
                }
                return try response(["v": 1, "householdId": household, "memberId": member, "grantEpoch": 0, "pantryRevision": 0,
                                     "today": String(today), "zone": zone, "revision": stapleRevision, "enabled": true, "groups": groups])
            }
            if tonightFixture && path.hasSuffix("/pantry") {
                let amount: [String: Any] = ["unit": "count", "originalLiteral": "3", "amount": ["numerator": 3, "denominator": 1]]
                let lot: [String: Any] = ["lotId": pantryLot, "foodName": "Rice", "location": "pantry", "origin": "manual", "exclusionTags": [],
                    "observation": ["confirmedAt": "2026-11-17T10:00:00Z", "observationId": extraHead, "quantity": amount]]
                return try response(["v": 1, "householdId": household, "grantEpoch": 0, "pantryRevision": 0,
                    "asOf": "2026-11-17T10:00:00Z", "lots": [lot], "nextCursor": NSNull()])
            }
            if stapleFixture && path.hasSuffix("/pantry") {
                let amount: [String: Any] = ["unit": "count", "originalLiteral": "2", "amount": ["numerator": 2, "denominator": 1]]
                let zero: [String: Any] = ["unit": "count", "originalLiteral": "0", "amount": ["numerator": 0, "denominator": 1]]
                let lot: [String: Any] = ["lotId": pantryLot, "foodName": "Oats", "location": "pantry", "origin": "delivery", "exclusionTags": [],
                    "purchaseObservation": ["observationId": extraHead, "confirmedAt": "2026-11-01T12:00:00Z", "quantity": amount],
                    "observation": ["confirmedAt": "2026-11-02T12:00:00Z", "observationId": "00000000-0000-0000-0000-000000000099", "quantity": zero]]
                return try response(["v": 1, "householdId": household, "grantEpoch": 0, "pantryRevision": 0,
                                     "asOf": "2026-11-01T12:00:00Z", "lots": [lot], "nextCursor": NSNull()])
            }
            if path.hasSuffix("/pantry") {
                return try response(["v": 1, "householdId": household, "grantEpoch": 0, "pantryRevision": pantryReceipts.count,
                                     "asOf": "2026-11-17T10:00:00Z", "lots": receiptFixture ? receiptLots : (pantryRow.map { [$0] } ?? []), "nextCursor": NSNull()])
            }
            if path.hasSuffix("/pantry/commands"), let kind = json["kind"] as? String, let key = json["clientKey"] as? String,
               let body = json["body"] as? [String: Any] {
                if receiptFixture {
                    receiptCommandAttempts += 1
                    guard receiptWindowAttempts == 2, receiptCommandAttempts == 1,
                          (json["replayWindow"] as? String)?.lowercased() == receiptReplayWindow.uuidString.lowercased()
                    else { return try response([:], 409) }
                }
                if let existing = pantryReceipts[key] { return try response(existing) }
                if receiptFixture && kind == "pantry.acquireReceipt" {
                    guard json["pantryRevision"] as? Int == pantryReceipts.count, pantryReceipts.isEmpty,
                          let lines = body["lines"] as? [[String: Any]] else { return try response([:], 409) }
                    let acquisition = try JSONDecoder().decode(HouseholdReceiptAcquisition.self, from: JSONSerialization.data(withJSONObject: body))
                    try acquisition.validate()
                    var lots: [[String: Any]] = []
                    var saved: [[String: Any]] = []
                    for (line, rawLine) in zip(acquisition.lines, lines) {
                        guard line.delivery == nil, let quantity = rawLine["usable"] else { return try response([:], 400) }
                        let id = UUID().uuidString
                        var evidence: [String: Any] = ["merchant": acquisition.merchant, "purchaseDay": acquisition.purchaseDay,
                                                       "line": rawLine]
                        if let currency = body["currency"] as? String { evidence["currency"] = currency }
                        lots.append(["lotId": id, "foodName": line.foodName, "location": line.location.rawValue,
                                     "origin": "manual", "exclusionTags": [], "observation": ["observationId": id,
                                         "quantity": quantity, "confirmedAt": "2026-11-17T10:00:00Z"],
                                     "receiptEvidence": evidence])
                        saved.append(["ordinal": line.ordinal, "lotId": id])
                    }
                    let receipt: [String: Any] = ["v": 1, "kind": kind, "householdId": household, "operationId": UUID().uuidString,
                        "grantEpoch": 0, "pantryRevision": 1, "receiptId": acquisition.receiptId.uuidString, "savedCount": saved.count, "receiptLines": saved]
                    receiptLots = lots.sorted { ($0["lotId"] as? String ?? "") < ($1["lotId"] as? String ?? "") }
                    pantryReceipts[key] = receipt
                    return try response(receipt)
                }
                guard json["pantryRevision"] as? Int == pantryReceipts.count, let quantity = body["quantity"],
                      let time = body["confirmedAt"] as? String else { throw URLError(.badServerResponse) }
                let operation: String
                switch kind {
                case "pantry.addLot" where pantryRow == nil:
                    operation = pantryLot
                    pantryRow = ["lotId": pantryLot, "foodName": body["foodName"]!, "location": body["location"]!,
                                 "origin": "manual", "exclusionTags": []]
                case "pantry.correctCount":
                    guard let predecessor = (pantryRow?["observation"] as? [String: Any])?["observationId"] as? String,
                          (body["lotId"] as? String)?.lowercased() == pantryLot.lowercased(),
                          (body["predecessorId"] as? String)?.lowercased() == predecessor.lowercased() else { throw URLError(.badServerResponse) }
                    operation = UUID().uuidString
                default: throw URLError(.badServerResponse)
                }
                pantryRow?["observation"] = ["observationId": operation, "quantity": quantity, "confirmedAt": time]
                let receipt: [String: Any] = ["v": 1, "kind": kind, "householdId": household, "operationId": operation,
                                              "lotId": pantryLot, "grantEpoch": 0, "pantryRevision": pantryReceipts.count + 1]
                pantryReceipts[key] = receipt
                if kind == "pantry.correctCount" { throw URLError(.networkConnectionLost) }
                return try response(receipt)
            }
        }
        if childPickups {
            if path == "/auth/v1/verify" {
                let claims = ["iss": "https://contributor-identity.invalid/auth/v1", "sub": "fixture-sam", "session_id": childSession]
                let encoded = try JSONSerialization.data(withJSONObject: claims).base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
                return try response(["access_token": "fixture." + encoded + ".fixture", "refresh_token": "fixture-refresh",
                                     "expires_in": 3600, "user": ["id": "fixture-sam", "email_confirmed_at": "date"]])
            }
            if path.hasSuffix("/bootstrap") {
                return try response(["household": ["id": household, "label": "Fixture home"], "memberId": member,
                    "role": "contributor", "enrolled": true, "queueConsent": false, "canSelectShop": false,
                    "selectionRequired": true, "capabilities": ["own_requests"]])
            }
            if path.hasSuffix("/requests/pickups") {
                let cursor = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
                guard cursor == nil || cursor == shop else { throw URLError(.badURL) }
                let first = cursor == nil
                let pickup: [String: Any] = ["shopId": first ? shop : nextOnlyPickup,
                                             "createdAt": "2026-11-14T12:00:00Z", "nextShopOnly": !first]
                return try response(["shops": [pickup], "nextCursor": first ? shop as Any : NSNull()])
            }
        }
        if path == "/auth/v1/verify" { return try response(["access_token":"fixture-sam","refresh_token":"fixture-refresh","expires_in":3600,"user":["id":"fixture-sam","email_confirmed_at":"date"]]) }
        if path == "/auth/v1/user" { return try response(["id":"fixture-sam","email_confirmed_at":"date"]) }
        if path == "/v1/me/workspaces" { return try response(["workspaces": helperReadback ? [] : [["householdId":household,"label":"Fixture home","role":"contributor"]]]) }
        if path.hasSuffix("/devices") { return try response(["deviceId":"fixture-device","deviceToken":"fixture-token"],201) }
        if helperReadback {
            if path == "/v1/invites/preview" { return try response(["householdLabel": "Fixture home", "role": cookingReport ? "helper_edit" : "helper_read"]) }
            if path == "/v1/invites/redeem" { return try response(["householdId": household, "memberId": member, "role": cookingReport ? "editor" : "helper", "grantId": grant]) }
            if path.hasSuffix("/bootstrap") {
                return try response(["household": ["id": household, "label": "Fixture home"], "memberId": member,
                    "role": cookingReport ? "editor" : "helper", "grantId": grant, "shopId": shop, "enrolled": true, "queueConsent": false,
                    "capabilities": (cookingReport ? ["helper_view", "helper_propose"] : ["helper_view"]) +
                        (messageSafety && request.value(forHTTPHeaderField:"X-Shared-Content-Safety") == "1" ? ["shared_content_safety"] : [])])
            }
            if messageSafety, path.hasSuffix("/moderation/actions") {
                guard request.value(forHTTPHeaderField:"X-View-Grant-ID") == grant,
                      let source = json["source"] as? [String: Any], source["kind"] as? String == "instruction",
                      source["field"] as? String == "shopLabel", source["id"] as? String == grant else {
                    return try response(["error":["code":"invalid_source"]], 409)
                }
                if json["action"] as? String == "block", json["text"] == nil, json["reason"] == nil {
                    reportLock.withLock { senderBlocked = true }
                    return try response(["receiptId":member, "status":"blocked"])
                }
                guard json["action"] as? String == "report", json["reason"] as? String == "unsafe", json["text"] as? String == "Tuesday" else {
                    return try response(["error":["code":"invalid_report"]], 409)
                }
                let original = reportLock.withLock {
                    let value = firstReportBytes
                    firstReportBytes = value ?? data
                    return value
                }
                guard let original else { throw URLError(.networkConnectionLost) }
                guard data == original else { return try response(["error":["code":"key_reused"]], 409) }
                return try response(["receiptId":member, "status":"received"])
            }
            if path == "/v1/views/" + grant + "/current" {
                if messageSafety && reportLock.withLock({ senderBlocked }) {
                    return try response(["error":["code":"view_unavailable"]], 404)
                }
                helperReads += 1
                let first = cookingReport || helperReads == 1
                let editable = cookingReport && reportLock.withLock { !readOnlyReport }
                return try response(["grantId": grant, "shopId": shop, "shopLabel": "Tuesday", "mode": editable ? "edit" : "read", "canPropose": editable, "canReportContent": messageSafety,
                    "revision": first ? 12 : 13, "asOf": first ? "2026-11-03T12:00:00Z" : "2026-11-05T12:00:00Z",
                    "expiresAt": "2099-01-01T00:00:00Z", "language": "en", "items": [["label": "Wraps", "action": first ? "Save two" : "Save three"]]])
            }
        }
        if cookingReport {
            if path == "/v1/views/" + grant + "/proposals", request.httpMethod == "POST" {
                return try reportLock.withLock {
                    guard !readOnlyReport, request.value(forHTTPHeaderField: "X-View-Grant-ID") == grant,
                          let key = json["clientKey"] as? String, UUID(uuidString: key) != nil,
                          json["baseRevision"] as? Int == 12,
                          let correction = json["correction"] as? String, !correction.isEmpty, correction.utf16.count <= 1000
                    else { throw URLError(.badServerResponse) }
                    reportPosts += 1
                    if let receipt = reportReceipts[key] {
                        reportChanged?(reportPosts, reportText, reportUnexpectedWrites)
                        return try response(receipt)
                    }
                    reportText = correction
                    let receipt: [String: Any] = ["proposalId": UUID().uuidString.lowercased(), "grantId": grant,
                                                  "baseRevision": 12, "status": "pending"]
                    reportReceipts[key] = receipt
                    reportChanged?(reportPosts, reportText, reportUnexpectedWrites)
                    return try response(receipt, 201)
                }
            }
            if request.httpMethod != "GET" {
                reportLock.withLock {
                    reportUnexpectedWrites += 1
                    reportChanged?(reportPosts, reportText, reportUnexpectedWrites)
                }
            }
            throw URLError(.unsupportedURL)
        }
        if path.hasSuffix("/bootstrap") {
            let mealPlanner = ProcessInfo.processInfo.arguments.contains("--contributor-pickup-meal-planner")
            return try response(["household": ["id": household, "label": "Fixture home"], "memberId": member,
                "role": "contributor", "shopId": shop, "enrolled": true, "queueConsent": false,
                "capabilities": mealPlanner ? ["own_requests", "meal_proposals"] : ["own_requests"]])
        }
        if path.hasSuffix("/requests/mine"), ProcessInfo.processInfo.arguments.contains("--own-purchases-fixture") {
            let rice: [String: Any] = ["requestId": "aaaaaaaa-1111-4111-8111-111111111111", "shopId": shop, "revision": 3,
                "originalItem": "Arroz", "ownQuantity": "Una bolsa", "status": "added", "route": "current",
                "authoredAt": "2026-11-07T09:00:00Z", "receivedAt": "2026-11-07T09:01:00Z",
                "ownActionAllowed": false, "purchaseOutcome": "bought"]
            var fruit = rice
            fruit["requestId"] = "bbbbbbbb-1111-4111-8111-111111111111"
            fruit["originalItem"] = "Fruta"
            fruit["purchaseOutcome"] = nil
            return try response(["requests": [rice, fruit], "nextCursor": NSNull()])
        }
        if path.hasSuffix("/requests/mine") { return try response(["requests":rows,"nextCursor":NSNull()]) }
        if path.hasSuffix("/replay-windows") { return try response(["id":UUID().uuidString.lowercased(),"expiresAt":"2099-01-01T00:00:00Z"]) }
        if path.hasSuffix("/commands") {
            if rejectedCorrection, json["kind"] as? String == "request.edit",
               let body = json["body"] as? [String: Any], let id = body["requestId"] as? String,
               let index = rows.firstIndex(where: { $0["requestId"] as? String == id }) {
                rows[index]["status"] = "deferred"
                rows[index]["revision"] = 2
                rows[index]["ownActionAllowed"] = false
                posts += 1
                changed?(posts, rows.count)
                return try response(["error": ["code": "followup_required"]], 409)
            }
            if json["kind"] as? String == "request.withdraw" {
                guard let key = json["clientKey"] as? String else { throw URLError(.badURL) }
                if let receipt = receipts[key] { return try response(receipt) }
                guard let body = json["body"] as? [String: Any], let requestID = body["requestId"] as? String,
                      let shopID = json["shopId"] as? String, let base = json["base"] as? [String: Any],
                      let index = rows.firstIndex(where: { $0["requestId"] as? String == requestID && $0["shopId"] as? String == shopID }),
                      let revision = rows[index]["revision"] as? Int, base["requestRevision"] as? Int == revision,
                      rows[index]["ownActionAllowed"] as? Bool == true else { throw URLError(.badServerResponse) }
                rows[index]["revision"] = revision + 1
                rows[index]["status"] = "withdrawn"
                rows[index]["ownActionAllowed"] = false
                let receipt: [String: Any] = ["operationId": UUID().uuidString, "kind": "request.withdraw", "request": rows[index]]
                receipts[key] = receipt
                posts += 1
                changed?(posts, rows.count)
                return try response(receipt)
            }
            guard json["kind"] as? String == "request.send", let key = json["clientKey"] as? String,
                  let targetShop = json["shopId"] as? String, let body = json["body"] as? [String: Any] else { throw URLError(.unsupportedURL) }
            if childPickups {
                let route = body["route"] as? String
                let currentPickupAllowed = !rejectCurrentChildPickup && targetShop == shop && (route == "current" || route == "next")
                let nextPickupAllowed = targetShop == nextOnlyPickup && route == "next"
                guard currentPickupAllowed || nextPickupAllowed else { throw URLError(.badServerResponse) }
            }
            posts += 1
            if let receipt = receipts[key] { changed?(posts, rows.count); return try response(receipt) }
            let row: [String: Any] = ["requestId":UUID().uuidString.lowercased(),"shopId":targetShop,"revision":1,"originalItem":body["originalItem"]!,"ownQuantity":body["ownQuantity"]!,"authoredAt":body["authoredAt"]!,"receivedAt":"2026-11-03T00:00:00Z","route":body["route"]!,"status":"pending","ownActionAllowed":true,"clarification":NSNull(),"followupTo":NSNull()]
            rows.append(row); let receipt: [String: Any] = ["operationId":UUID().uuidString,"kind":"request.send","request":row]; receipts[key] = receipt
            changed?(posts, rows.count); return try response(receipt)
        }
        throw URLError(.unsupportedURL)
    }
}
final class ContributorRequestUIFixtureProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do { let (status,data) = try Self.handler(request); client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed); client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self) }
        catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
#endif
