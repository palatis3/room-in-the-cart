import XCTest
import Combine
import CoreDomain
@testable import RoomInTheCart

@MainActor private final class MemoryDinnerStore: DinnerWorkspaceStore {
    var workspace = LedgerWorkspace()
    var sourceWorkspaceID: UUID? = UUID()
    var ready = true
    var saving = false
    var hasPendingSave = false
    var failSave = false
    var commits = 0
    func change(key: String, _ edit: (inout LedgerWorkspace) throws -> Void) async -> Bool {
        do {
            var candidate = workspace; try edit(&candidate); try candidate.validate()
            guard !failSave else { return false }
            if candidate != workspace { workspace = candidate; commits += 1 }; return true
        } catch { return false }
    }
}
@MainActor final class DinnerFeatureModelTests: XCTestCase {
    func testUnpricedSummaryNamesEachDistinctGroceryOnceInReviewOrder() {
        XCTAssertEqual(dinnerGroceryNames(["Peppers", "Peppers"]), "Peppers")
        let names = ["Peppers", "Onions", "Red peppers"]
        XCTAssertEqual(dinnerGroceryNames(names + names.reversed()), names.formatted(.list(type: .and)))
    }

    func testDinnerStepBodyOnlyRemovesMatchingNumberedPrefixes() {
        XCTAssertEqual(dinnerStepBody("1. Toast the bread.", number: 1), "Toast the bread.")
        XCTAssertEqual(dinnerStepBody("2)  Añade el tomate.", number: 2), "Añade el tomate.")
        for step in ["1.5 cups of rice", "1 cup of rice", "2. Toast the bread.", "1. ", "1)"] {
            XCTAssertEqual(dinnerStepBody(step, number: 1), step)
        }
    }

    func testBatchCookingInstructionsUseOnlyUncoveredDinnerAndPromisedLunchPortions() {
        func action(day: Int = 1, diners: Int, lunches: Int = 0, covered: Int? = 0) -> BatchCookingDayAction {
            BatchCookingDayAction(day: day, offsets: [0, 3], diners: diners, lunches: lunches, covered: covered)
        }
        XCTAssertEqual(action(diners: 0), .none)
        XCTAssertEqual(action(diners: 2, covered: 2), .none)
        XCTAssertEqual(action(diners: 2, covered: 1), .reheat(0))
        XCTAssertEqual(action(diners: 2, lunches: 1, covered: 2), .reheat(0))
        XCTAssertEqual(action(day: 4, diners: 0, lunches: 1), .reheat(1))
        XCTAssertEqual(action(day: 0, diners: 0), .cook(0))
        XCTAssertEqual(action(day: 3, diners: 2, covered: 2), .cook(1))
        XCTAssertEqual(action(diners: 2, covered: nil), .none)
    }

    func testBatchCookingOnlyWarnsBeforeFirstSessionWhenPortionsAreNeeded() {
        func action(diners: Int, lunches: Int = 0, covered: Int = 0) -> BatchCookingDayAction {
            BatchCookingDayAction(day: 0, offsets: [1, 3], diners: diners, lunches: lunches, covered: covered)
        }
        XCTAssertEqual(action(diners: 0), .none)
        XCTAssertEqual(action(diners: 2, covered: 2), .none)
        XCTAssertEqual(action(diners: 2, covered: 1), .noSession)
        XCTAssertEqual(action(diners: 2, lunches: 1, covered: 2), .noSession)
    }

    func testDinnerShoppingCheckKeepsTheRecipeWhenAGroceryIsInTrash() throws {
        let amount = Quantity(amount: try Rational(1), unit: .count, originalLiteral: "1")
        let recipe = MealTemplate(title: "Tacos", ingredients: [
            MealIngredient(name: "Avocado", quantity: amount), MealIngredient(name: "Tortillas", quantity: amount)
        ])
        var shop = ShoppingLedger(title: ledgerText("Shopping list"))
        let meal = try shop.chooseMeal(recipe)
        let line = try XCTUnwrap(shop.lines.first { $0.name == "Avocado" })
        func current() throws -> DinnerShoppingCheck {
            try DinnerShoppingCheck(shop: shop, occurrenceID: meal, savedTemplates: [])
        }
        XCTAssertEqual(dinnerListCaption(shop.title), shop.title)
        XCTAssertTrue(try current().ingredientsInTrash(in: shop).isEmpty)
        try shop.trash(lineID: line.id)
        let check = try current()
        XCTAssertEqual(check.recipe.ingredients.map(\.name), ["Avocado", "Tortillas"])
        XCTAssertEqual(check.ingredientsInTrash(in: shop).map(\.name), ["Avocado"])
        try shop.restore(lineID: line.id)
        XCTAssertTrue(try current().ingredientsInTrash(in: shop).isEmpty)
    }

    func testStoreQuoteEditsUseSavedPesosAndRejectAChangedShopCurrency() throws {
        var draft = DinnerStoreDraft()
        draft.storeID = "Market"; draft.branch = "Centro"; draft.source = "App"; draft.label = "Market"
        draft.total = "40"; draft.tripCash = "5"; draft.itemSubtotal = "30"; draft.allChargesIncluded = true
        draft.orderMinimumKind = .required; draft.minimumAmount = "20"; draft.eligibleSubtotal = "30"
        let commitments = DinnerCommitmentSet(commitments: [])
        let basis = ShopBasis(currency: .mxn)
        let saved = try draft.option(commitments: commitments, basis: basis)
        XCTAssertEqual(saved.quote.pricing, .inclusiveTotal(.exact(Money(minorUnits: 4000, currency: .mxn))))
        XCTAssertEqual(saved.trip.incrementalCash, .exact(Money(minorUnits: 500, currency: .mxn)))
        XCTAssertEqual(saved.orderMinimum?.minimum?.currency, .mxn)
        XCTAssertEqual(saved.observedItemSubtotal?.currency, .mxn)
        let reopened = try JSONDecoder().decode(StoreQuoteOption.self, from: JSONEncoder().encode(saved))
        var edit = DinnerStoreDraft(reopened)
        edit.total = "42"
        let revised = try edit.option(commitments: commitments, basis: basis)
        XCTAssertEqual(revised.quote.pricing, .inclusiveTotal(.exact(Money(minorUnits: 4200, currency: .mxn))))
        XCTAssertThrowsError(try edit.option(commitments: commitments, basis: ShopBasis(currency: .usd)))
    }

    func testFirstDinnerListScopeAcceptsFreshPrivateAccessAndRejectsChangedOwnerWorkspaceOrUnlock() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "DinnerFirstListTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let access = WorkspaceAccess(defaults: defaults)
        let household = HouseholdModel(outboxURL: directory.appendingPathComponent("outbox.json"))
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        cleanup.track(ledger)
        await ledger.open()
        XCTAssertTrue(ledger.workspace.shops.isEmpty)
        let workspace = try XCTUnwrap(ledger.sourceWorkspaceID)
        let owner = try XCTUnwrap(CapturePrivateIdentity.current(access: access, household: household))
        let origin = DinnerFirstListOrigin(workspace: workspace, owner: owner, accessGeneration: access.generation)
        XCTAssertTrue(origin.matches(ledger: ledger, access: access, household: household))

        let otherWorkspace = DinnerFirstListOrigin(workspace: UUID(), owner: owner, accessGeneration: access.generation)
        XCTAssertFalse(otherWorkspace.matches(ledger: ledger, access: access, household: household))
        let otherRole = CapturePrivateIdentity(actorID: owner.actorID, subject: "other", householdID: "other",
                                               memberID: "other", role: "editor")
        let otherOwner = DinnerFirstListOrigin(workspace: workspace, owner: otherRole, accessGeneration: access.generation)
        XCTAssertFalse(otherOwner.matches(ledger: ledger, access: access, household: household))

        access.background()
        XCTAssertTrue(access.unlocked)
        XCTAssertFalse(origin.matches(ledger: ledger, access: access, household: household))
        access.protect()
        let locked = DinnerFirstListOrigin(workspace: workspace, owner: owner, accessGeneration: access.generation)
        XCTAssertFalse(locked.matches(ledger: ledger, access: access, household: household))
        XCTAssertTrue(ledger.workspace.shops.isEmpty)
    }

    func testDinnerPickupOpeningSeparatesLoadingFailureAndLostAccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        // A regular file in place of the parent directory produces a genuine open failure.
        try Data().write(to: root)
        let pickup = PickupModel(databaseURL: root.appendingPathComponent("pickup.sqlite"))
        func state(authorized: Bool = true, retryAvailable: Bool = false) -> DinnerPickupOpeningState {
            DinnerPickupOpeningState(pickup: pickup, authorized: authorized, retryAvailable: retryAvailable)
        }

        XCTAssertEqual(state(), .opening)
        XCTAssertEqual(state(authorized: false), .denied)
        let failure = pTr("Could not open saved pickups. Retry; existing records have not been replaced.")
        XCTAssertEqual(state(retryAvailable: true), .failed(failure))
        await pickup.load()
        XCTAssertFalse(pickup.ready)
        XCTAssertEqual(state(), .failed(failure))
        XCTAssertEqual(state(authorized: false, retryAvailable: true), .denied)

        try FileManager.default.removeItem(at: root)
        await pickup.load()
        XCTAssertTrue(pickup.ready)
        XCTAssertEqual(state(), .ready)
    }

    func testPrivateMealPreferenceSaveWithoutPickupReopensAndRejectsAnOlderEditor() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ledger.sqlite")
        let model = LedgerModel(databaseURL: url)
        await model.open()
        let origin = try XCTUnwrap(model.sourceWorkspaceID)
        var settings = MealPreferenceSettings()
        settings.exclusions = ["peanut"]
        let denied = await model.saveMealPreferences(settings, expectedRevision: nil, workspaceID: origin, authorize: { false })
        XCTAssertFalse(denied)
        let saved = await model.saveMealPreferences(settings, expectedRevision: nil, workspaceID: origin, authorize: { true })
        XCTAssertTrue(saved)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertNil(reopened.shop)
        let profile = try XCTUnwrap(reopened.workspace.dinnerPlanning.privateMealPreferences)
        XCTAssertEqual(profile.settings, settings)
        let stale = await reopened.saveMealPreferences(.init(), expectedRevision: nil, workspaceID: origin, authorize: { true })
        XCTAssertFalse(stale)
        let removed = await reopened.saveMealPreferences(.init(), expectedRevision: profile.revision, workspaceID: origin, authorize: { true })
        XCTAssertTrue(removed)
        XCTAssertNotEqual(reopened.workspace.dinnerPlanning.privateMealPreferences?.revision, profile.revision)
        XCTAssertNil(reopened.shop)
    }

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func fixture(paid: Bool = false, catalog: [MealTemplate] = []) -> (MemoryDinnerStore, DinnerFeatureModel) {
        let store = MemoryDinnerStore()
        let shop = ShoppingLedger(title: "Actual pickup", basis: ShopBasis(timeZoneIdentifier: "America/Los_Angeles"))
        store.workspace.shops = [shop]; store.workspace.selectedShopID = shop.id
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "local", shopID: id,
                assignedShopperID: "local", canPlan: true, canReadBudget: true, hasPaidTools: paid,
                roleRevision: 0, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, ideaCatalog: catalog, clock: { self.now })
        return (store, model)
    }
    func testMilestonePresentationRequiresLivePrivateAccess() {
        let (store, restricted) = fixture()
        XCTAssertFalse(restricted.milestoneAccess())
        var privateAccess = true
        let live = DinnerFeatureModel(store: store, access: restricted.accessProvider,
            phase: restricted.phaseProvider, milestoneAccess: { privateAccess })
        XCTAssertTrue(live.milestoneAccess())
        privateAccess = false
        XCTAssertFalse(live.milestoneAccess())
    }

    func testFirstAcceptedDinnerFeedbackRequiresMatchingFreshOriginAndDurableCommit() async throws {
        let template = try recipe()
        for enrollment in [0, 1, 2] {
            let (store, model) = fixture()
            // Legacy, recovered from a different origin, and newly enrolled.
            store.workspace.firstDinnerFeedbackOrigin = [nil, UUID(), store.sourceWorkspaceID][enrollment]
            let firstID = UUID()
            var events: [DinnerFeatureModel.FirstDinnerSave] = []
            store.failSave = true
            let failed = await model.accept(template, id: firstID, fallback: false) { events.append($0) }
            XCTAssertFalse(failed)
            XCTAssertTrue(events.isEmpty)
            store.failSave = false
            let saved = await model.accept(template, id: firstID, fallback: false) { events.append($0) }
            XCTAssertTrue(saved)
            XCTAssertEqual(events.map(\.acceptedID), enrollment == 2 ? [firstID] : [])
            if let first = events.first {
                XCTAssertEqual(first.planningRevision, model.state.revisionID)
                XCTAssertEqual(first.editor, model.editorIdentity)
            }
            let repeated = await model.accept(template, id: firstID, fallback: false) { events.append($0) }
            let second = await model.accept(try recipe(), id: UUID(), fallback: false) { events.append($0) }
            XCTAssertTrue(repeated && second)
            XCTAssertEqual(events.count, enrollment == 2 ? 1 : 0)
            XCTAssertEqual(store.commits, 2)
        }
    }

    func testEditableIdeaDoesNotConsumeFirstAcceptance() async throws {
        let (store, model) = fixture(catalog: DinnerPatternCatalog.patterns)
        store.workspace.firstDinnerFeedbackOrigin = store.sourceWorkspaceID
        var idea = try model.newIdea(seed: 0, exclusions: [])
        idea.availabilityConfirmed = true
        idea.yieldConfirmed = true
        let draftSaved = await model.saveIdea(idea)
        XCTAssertTrue(draftSaved)
        XCTAssertEqual(store.workspace.firstDinnerFeedbackOrigin, store.sourceWorkspaceID)
        let id = UUID()
        var events: [DinnerFeatureModel.FirstDinnerSave] = []
        let saved = await model.acceptIdea(idea, acceptedID: id) { events.append($0) }
        let repeated = await model.acceptIdea(idea, acceptedID: id) { events.append($0) }
        XCTAssertTrue(saved && repeated)
        XCTAssertEqual(events.map(\.acceptedID), [id])
        XCTAssertNil(store.workspace.firstDinnerFeedbackOrigin)
    }

    func testTwoEditorsCompeteForOneDurableDinnerMilestone() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("ledger.sqlite")
        let ledger = LedgerModel(databaseURL: url)
        await ledger.open()
        let shop = ShoppingLedger(title: "Dinner pickup")
        let started = await ledger.change(key: "start") { workspace in
            workspace.shops = [shop]
            workspace.selectedShopID = shop.id
        }
        XCTAssertTrue(started)
        let origin = try XCTUnwrap(ledger.sourceWorkspaceID)
        XCTAssertEqual(ledger.workspace.firstDinnerFeedbackOrigin, origin)
        let other = LedgerModel(databaseURL: url)
        await other.open()
        func editor(_ ledger: LedgerModel) -> DinnerFeatureModel {
            DinnerFeatureModel(store: ledger, access: { id in
                DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "adult", shopID: id,
                    assignedShopperID: "adult", canPlan: true, canReadBudget: true, hasPaidTools: false,
                    roleRevision: 0, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(300))
            }, phase: { _ in .draft }, clock: { self.now })
        }
        let firstEditor = editor(ledger), otherEditor = editor(other), recipe = try recipe()
        var events: [DinnerFeatureModel.FirstDinnerSave] = []
        let first = Task { await firstEditor.accept(recipe, id: UUID(), fallback: false) { events.append($0) } }
        let second = Task { await otherEditor.accept(recipe, id: UUID(), fallback: false) { events.append($0) } }
        let firstWon = await first.value
        let secondWon = await second.value
        XCTAssertNotEqual(firstWon, secondWon)
        let reopened = LedgerModel(databaseURL: url)
        await reopened.open()
        XCTAssertEqual(reopened.workspace.dinnerPlanning.acceptedDinners.map(\.id), events.map(\.acceptedID))
        XCTAssertEqual(events.count, 1)
        XCTAssertNil(reopened.workspace.firstDinnerFeedbackOrigin)
        let later = await editor(reopened).accept(try self.recipe(), id: UUID(), fallback: false) { events.append($0) }
        XCTAssertTrue(later)
        XCTAssertEqual(events.count, 1)
    }

    func testTotalServingsValidationNamesTheFieldAndRetainsDraftAndStore() throws {
        let (store, model) = fixture()
        var original = try recipe()
        original.notes = "Keep the beans separate."
        original.sourceURL = "https://example.invalid/unavailable-recipe"
        original.servingGroups = [ServingGroup(name: "Dinner", servings: .one)]
        let before = store.workspace
        for input in ["", "0", "-1", "beans", "1/0"] {
            var draft = DinnerTemplateDraft(original)
            draft.servings = input
            XCTAssertThrowsError(try draft.template()) { failure in
                XCTAssertEqual(failure as? DinnerDraftValidationError, .totalServings)
                model.report(failure)
            }
            XCTAssertEqual(model.error, dinnerText("Total servings: enter a number greater than zero."))
            XCTAssertEqual(draft.servings, input)
            XCTAssertEqual(draft.title, original.title)
            XCTAssertEqual(draft.notes, original.notes)
            XCTAssertEqual(draft.source, original.sourceURL)
            XCTAssertEqual(draft.ingredients.map(\.id), original.ingredients.map(\.id))
            XCTAssertEqual(draft.groups.map(\.id), original.servingGroups.map(\.id))
            XCTAssertEqual(draft.original, original)
            XCTAssertEqual(store.workspace, before)
            XCTAssertEqual(store.commits, 0)
            XCTAssertNil(model.preview)
        }
    }

    func testCorrectedServingsReviewClearsStaleFeedbackAndSavesRetainedDraft() async throws {
        let (store, model) = fixture()
        var original = try recipe()
        original.notes = "Keep the beans separate."
        original.sourceURL = "https://example.invalid/unavailable-recipe"
        var draft = DinnerTemplateDraft(original)
        draft.servings = "0"
        do { _ = try draft.template(); XCTFail("Zero servings must reject") }
        catch { model.report(error) }
        XCTAssertNotNil(model.error)
        let before = store.workspace
        draft.servings = "1,5"
        let reviewed = try draft.template()
        model.clearErrorAfterSuccessfulReview()
        XCTAssertNil(model.error)
        XCTAssertEqual(store.workspace, before)
        XCTAssertEqual(store.commits, 0)
        XCTAssertEqual(reviewed.servings, try Rational(3, 2))
        XCTAssertEqual(reviewed.notes, original.notes)
        XCTAssertEqual(reviewed.sourceURL, original.sourceURL)
        XCTAssertEqual(reviewed.ingredients, original.ingredients)
        let saved = await model.accept(reviewed, id: UUID(), fallback: false)
        XCTAssertTrue(saved)
        XCTAssertNil(model.error)
        XCTAssertEqual(store.workspace.dinnerPlanning.acceptedDinners.map(\.template), [reviewed])
        XCTAssertEqual(store.workspace.shops, before.shops)
        XCTAssertEqual(store.commits, 1)
    }

    func testOtherInvalidNumericFieldsAreNotReportedAsTotalServings() throws {
        let (_, model) = fixture()
        var draft = DinnerTemplateDraft(try recipe())
        draft.ingredients[0].amount = "not an amount"
        XCTAssertThrowsError(try draft.template()) { failure in
            XCTAssertNil(failure as? DinnerDraftValidationError)
            model.report(failure)
        }
        XCTAssertEqual(model.error, dinnerText("Check the entered amounts, dates and required fields. Nothing has been applied."))
        for input in ["2", "1/2", "1,5"] {
            var valid = DinnerTemplateDraft(try recipe())
            valid.servings = input
            XCTAssertGreaterThan(try valid.template().servings, .zero)
        }
    }

    func testBundledFreeIdeasAreEditableAndApprovalKeepsShoppingListUntouched() async throws {
        let patterns = DinnerPatternCatalog.patterns
        let (store, model) = fixture(catalog: patterns)
        let before = store.workspace
        XCTAssertEqual(Set(patterns.map(\.id)).count, 29)
        for (index, pattern) in patterns.enumerated() {
            try pattern.validate()
            XCTAssertGreaterThan(pattern.ingredients.count, 1)
            XCTAssertNotNil(pattern.leadTimeMinutes)
            XCTAssertFalse(pattern.notes.isEmpty)
            let draft = try model.newIdea(seed: UInt64(index), exclusions: [])
            XCTAssertEqual(draft.template, pattern)
            XCTAssertFalse(draft.availabilityConfirmed)
            XCTAssertFalse(draft.yieldConfirmed)
            XCTAssertFalse(DinnerIdeaEngine.review(draft).canClaimCoverage)
        }
        XCTAssertEqual(store.workspace, before)
        let excluded = try XCTUnwrap(patterns.first?.ingredients.first?.name)
        var proposal = try model.newIdea(seed: 0, exclusions: [excluded])
        proposal.yieldConfirmed = true
        proposal.availabilityConfirmed = true
        XCTAssertFalse(DinnerIdeaEngine.review(proposal).canAccept)
        proposal.template.ingredients.removeAll { $0.name == excluded }
        let approved = await model.acceptIdea(proposal, acceptedID: UUID())
        XCTAssertTrue(approved)
        XCTAssertEqual(store.workspace.dinnerPlanning.acceptedDinners.count, 1)
        XCTAssertEqual(store.workspace.shops, before.shops)
    }
    func testIdeaPreparationAbandonRepeatSaveAcceptAndChooseHaveSeparateEffects() async throws {
        // Preparation is synchronous: abandoning means dropping an unsaved value,
        // not cancelling an invented asynchronous generator or persistence job.
        let (store, model) = fixture(catalog: DinnerPatternCatalog.patterns)
        let before = store.workspace
        var abandoned: DinnerIdeaDraft? = try model.newIdea(seed: 0, exclusions: [])
        let abandonedID = try XCTUnwrap(abandoned).id
        let preparedTemplate = try XCTUnwrap(abandoned).template
        XCTAssertEqual(store.workspace, before); XCTAssertEqual(store.commits, 0)
        abandoned = nil
        XCTAssertNil(abandoned)
        XCTAssertEqual(store.workspace, before); XCTAssertEqual(store.commits, 0)

        var draft = try model.newIdea(seed: 0, exclusions: [])
        XCTAssertNotEqual(draft.id, abandonedID)
        XCTAssertEqual(draft.template, preparedTemplate)
        XCTAssertEqual(store.workspace, before); XCTAssertEqual(store.commits, 0)
        draft.availabilityConfirmed = true; draft.yieldConfirmed = true
        XCTAssertTrue(DinnerIdeaEngine.review(draft).canAccept)
        let saved = await model.saveIdea(draft); XCTAssertTrue(saved)
        let afterSave = store.workspace
        XCTAssertEqual(afterSave.dinnerPlanning.ideas.map(\.id), [draft.id])
        XCTAssertTrue(afterSave.dinnerPlanning.acceptedDinners.isEmpty)
        XCTAssertEqual(afterSave.shops, before.shops); XCTAssertEqual(store.commits, 1)
        let savedAgain = await model.saveIdea(draft); XCTAssertTrue(savedAgain)
        XCTAssertEqual(store.workspace, afterSave); XCTAssertEqual(store.commits, 1)

        let acceptedID = UUID()
        let accepted = await model.acceptIdea(draft, acceptedID: acceptedID); XCTAssertTrue(accepted)
        let afterAccept = store.workspace
        XCTAssertEqual(afterAccept.dinnerPlanning.ideas.map(\.id), [draft.id])
        XCTAssertEqual(afterAccept.dinnerPlanning.acceptedDinners.map(\.id), [acceptedID])
        XCTAssertEqual(afterAccept.dinnerPlanning.freeReusableDinnerID, acceptedID)
        XCTAssertEqual(afterAccept.shops, before.shops); XCTAssertEqual(store.commits, 2)
        let acceptedAgain = await model.acceptIdea(draft, acceptedID: acceptedID); XCTAssertTrue(acceptedAgain)
        XCTAssertEqual(store.workspace, afterAccept); XCTAssertEqual(store.commits, 2)

        // Only a separately reviewed choose may create grocery needs.
        let acceptedDinner = try XCTUnwrap(model.state.acceptedDinners.first)
        let choice = PlannedDinner(acceptedDinnerID: acceptedID, template: acceptedDinner.template)
        XCTAssertTrue(model.prepare([.choose(choice)]))
        XCTAssertEqual(store.workspace, afterAccept); XCTAssertEqual(store.commits, 2)
        model.cancelPreview()
        XCTAssertEqual(store.workspace, afterAccept); XCTAssertEqual(store.commits, 2)
        XCTAssertTrue(model.prepare([.choose(choice)]))
        let applied = await model.applyPreview(); XCTAssertTrue(applied)
        let afterChoose = store.workspace
        let shop = try XCTUnwrap(model.shop)
        XCTAssertEqual(shop.mealOccurrences.map(\.id), [choice.occurrenceID])
        XCTAssertEqual(Set(shop.contributions.map(\.id)), Set(choice.contributionIDs))
        XCTAssertEqual(shop.contributions.count, choice.contributionIDs.count)
        XCTAssertEqual(afterChoose.dinnerPlanning.applyReceipts.count, 1)
        XCTAssertEqual(store.commits, 3)
        let appliedAgain = await model.applyPreview(); XCTAssertFalse(appliedAgain)
        XCTAssertEqual(store.workspace, afterChoose); XCTAssertEqual(store.commits, 3)
    }

    func testIdeaGenerateSaveAndAcceptRecheckDeniedRuntimeWithoutAnyCommit() async throws {
        let (store, _) = fixture()
        var runtimeAvailable = true
        var canPlan = true
        let model = DinnerFeatureModel(store: store, access: { id in
            guard runtimeAvailable else { return nil }
            return DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "adult", shopID: id,
                assignedShopperID: "adult", canPlan: canPlan, canReadBudget: true, hasPaidTools: false,
                roleRevision: 1, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, ideaCatalog: DinnerPatternCatalog.patterns, clock: { self.now })
        var draft = try model.newIdea(seed: 0, exclusions: [])
        draft.availabilityConfirmed = true; draft.yieldConfirmed = true
        XCTAssertTrue(DinnerIdeaEngine.review(draft).canAccept)
        let baseline = store.workspace
        let acceptedID = UUID()
        for missingContext in [true, false] {
            runtimeAvailable = !missingContext; canPlan = false
            XCTAssertThrowsError(try model.newIdea(seed: 0, exclusions: [])) { error in
                XCTAssertEqual(error as? DinnerPlanningError, .forbidden)
            }
            XCTAssertEqual(store.workspace, baseline); XCTAssertEqual(store.commits, 0)
            let saved = await model.saveIdea(draft); XCTAssertFalse(saved)
            XCTAssertEqual(store.workspace, baseline); XCTAssertEqual(store.commits, 0)
            let accepted = await model.acceptIdea(draft, acceptedID: acceptedID); XCTAssertFalse(accepted)
            XCTAssertEqual(store.workspace, baseline); XCTAssertEqual(store.commits, 0)
        }
        // Identical draft and accepted ID succeed once genuine access is restored;
        // malformed content or a store that rejects everything cannot satisfy this test.
        runtimeAvailable = true; canPlan = true
        XCTAssertNoThrow(try model.newIdea(seed: 0, exclusions: []))
        XCTAssertEqual(store.workspace, baseline); XCTAssertEqual(store.commits, 0)
        let saved = await model.saveIdea(draft); XCTAssertTrue(saved)
        let accepted = await model.acceptIdea(draft, acceptedID: acceptedID); XCTAssertTrue(accepted)
        XCTAssertEqual(model.state.ideas.map(\.id), [draft.id])
        XCTAssertEqual(model.state.acceptedDinners.map(\.id), [acceptedID])
        XCTAssertEqual(store.workspace.shops, baseline.shops); XCTAssertEqual(store.commits, 2)
    }

    private func recipe() throws -> MealTemplate {
        MealTemplate(title: "Wraps", servings: try Rational(2), ingredients: [MealIngredient(name: "Wraps",
            quantity: Quantity(amount: try Rational(6), unit: .count, originalLiteral: "6"))])
    }
    func testFreeManualPreviewIsReadonlyCancelAndApplyOnce() async throws {
        let (store, model) = fixture(); let before = store.workspace
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        XCTAssertEqual(store.workspace, before); XCTAssertTrue(model.canApply)
        model.cancelPreview(); XCTAssertEqual(store.workspace, before)
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        let proposal = try XCTUnwrap(model.preview?.proposal)
        let saved = await model.applyPreview(); XCTAssertTrue(saved)
        XCTAssertEqual(store.workspace.shops[0].mealOccurrences.count, 1)
        XCTAssertEqual(store.workspace.dinnerPlanning.applyReceipts.map(\.id), [proposal.id])
        let again = await model.applyPreview(); XCTAssertFalse(again); XCTAssertEqual(store.commits, 1)
    }
    func testFailedDurableSaveRetainsExactPreviewAndSavedWorkspace() async throws {
        let (store, model) = fixture(); let before = store.workspace
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))])); let preview = model.preview
        store.failSave = true
        let failed = await model.applyPreview(); XCTAssertFalse(failed)
        XCTAssertEqual(store.workspace, before); XCTAssertEqual(model.preview, preview)
        store.failSave = false
        let retried = await model.applyPreview(); XCTAssertTrue(retried)
        XCTAssertEqual(store.workspace.dinnerPlanning.applyReceipts.first?.id, preview?.proposal.id)
    }
    func testChangedLedgerRejectsReviewedApply() async throws {
        let (store, model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        _ = try store.workspace.shops[0].addManualLine(name: "Milk", quantity: nil)
        let revision = store.workspace.shops[0].revisionID
        let saved = await model.applyPreview(); XCTAssertFalse(saved)
        XCTAssertEqual(store.workspace.shops[0].revisionID, revision)
        XCTAssertTrue(store.workspace.shops[0].mealOccurrences.isEmpty)
    }
    func testAuthRevocationIsRecheckedBeforeApply() async throws {
        let (store, _) = fixture(); var allowed = true
        let model = DinnerFeatureModel(store: store, access: { id in
            guard allowed else { return nil }
            return DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "a", shopID: id,
                assignedShopperID: "a", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 1,
                verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, clock: { self.now })
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        allowed = false
        XCTAssertFalse(model.canApply)
        let saved = await model.applyPreview(); XCTAssertFalse(saved); XCTAssertEqual(store.commits, 0)
    }
    func testSavedDinnerProposalIsReadableAfterReopenWithoutChangingDinnerOrGroceries() async throws {
        let (store, writer) = fixture()
        let day = try MealDay(year: 2026, month: 12, day: 8, timeZoneIdentifier: "America/Mexico_City")
        let template = try recipe()
        XCTAssertTrue(writer.prepare([.choose(PlannedDinner(template: template, day: day))]))
        let saved = await writer.savePreviewAsProposal()
        XCTAssertTrue(saved)
        let before = store.workspace
        let reader = DinnerFeatureModel(store: store, access: writer.accessProvider, phase: writer.phaseProvider, clock: writer.clock)
        let proposal = try XCTUnwrap(reader.savedProposals.first)
        let lines = DinnerSavedProposalsView.lines(for: proposal, shop: reader.shop)
        XCTAssertEqual(lines, [template.title, ledgerMealDay(day), dinnerFormat("Servings: %@", "2"),
                               "Wraps · " + dinnerQuantity(template.ingredients[0].quantity)])
        XCTAssertNil(reader.preview)
        XCTAssertEqual(store.workspace, before)
        XCTAssertEqual(store.commits, 1)
        XCTAssertTrue(reader.shop?.mealOccurrences.isEmpty == true)
        XCTAssertTrue(reader.shop?.contributions.isEmpty == true)
    }

    func testSavedDinnerProposalsRecheckActorScopeListBudgetAndExpiry() async throws {
        let (store, _) = fixture()
        let original = try XCTUnwrap(store.workspace.selectedShopID)
        let other = ShoppingLedger(title: "Other list")
        store.workspace.shops.append(other)
        var actor = "planner", household = "A", budget = true, seated = true
        var clock = now
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .household(id: household), actorID: actor, shopID: id,
                assignedShopperID: "shopper", canPlan: true, canReadBudget: budget, hasPaidTools: seated,
                roleRevision: 1, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(30))
        }, phase: { _ in .draft }, clock: { clock })
        let dinner = try recipe()
        let acceptedID = UUID()
        let accepted = await model.accept(dinner, id: acceptedID, fallback: false)
        XCTAssertTrue(accepted)
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(acceptedDinnerID: acceptedID, template: dinner))], tool: .pairing))
        let saved = await model.savePreviewAsProposal()
        XCTAssertTrue(saved)
        model.cancelPreview()
        XCTAssertEqual(model.savedProposals.count, 1)
        budget = false
        XCTAssertTrue(model.savedProposals.isEmpty)
        budget = true; seated = false
        XCTAssertTrue(model.savedProposals.isEmpty)
        seated = true; actor = "other"
        XCTAssertTrue(model.savedProposals.isEmpty)
        actor = "planner"; household = "B"
        XCTAssertTrue(model.savedProposals.isEmpty)
        household = "A"; store.workspace.selectedShopID = other.id
        XCTAssertTrue(model.savedProposals.isEmpty)
        store.workspace.selectedShopID = original
        XCTAssertEqual(model.savedProposals.count, 1)
        clock = now.addingTimeInterval(31)
        XCTAssertTrue(model.savedProposals.isEmpty)
        XCTAssertEqual(store.commits, 2)
    }

    func testSharedEvenAuthorizedFlagCannotApplyThroughLocalAdapter() async throws {
        let (store, _) = fixture()
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .household(id: "verified-household"), actorID: "adult", shopID: id,
                assignedShopperID: "adult", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 1,
                verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600), sharedCommitAuthorized: true)
        }, phase: { _ in .draft }, clock: { self.now })
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        XCTAssertFalse(model.canApply); XCTAssertTrue(model.sharedPreview)
        let saved = await model.savePreviewAsProposal(); XCTAssertTrue(saved)
        XCTAssertEqual(store.workspace.dinnerPlanning.proposals.count, 1)
        XCTAssertTrue(store.workspace.shops[0].mealOccurrences.isEmpty)
    }
    func testLocalBindingCannotUseImportedWorkspaceIdentity() throws {
        let (store, _) = fixture()
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "local", shopID: id,
                assignedShopperID: "local", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0,
                verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, clock: { self.now })
        XCTAssertFalse(model.prepare([.choose(PlannedDinner(template: try recipe()))])); XCTAssertFalse(model.accessAvailable)
    }
    func testAcceptedRecipeCannotDisplaceAFullSetOfPrivateFavorites() async throws {
        let (store, model) = fixture()
        let originals = try [recipe(), recipe(), recipe()]
        for dinner in originals {
            try TonightMealModel.saveReviewedTemplate(dinner, editing: nil, in: &store.workspace)
        }
        var edited = originals[1]
        edited.revision += 1
        edited.title = "Updated backup"
        try TonightMealModel.saveReviewedTemplate(edited, editing: originals[1], in: &store.workspace)
        let saved = await model.accept(try recipe(), id: UUID(), fallback: false)
        XCTAssertTrue(saved)
        let version = try XCTUnwrap(model.state.acceptedDinners.first)
        XCTAssertFalse(model.choose(version, day: nil))
        XCTAssertEqual(store.workspace.dinnerFavorites.map(\.template), [originals[0], edited, originals[2]])
        let switched = await model.selectFavorite(.accepted(version), replacing: .saved(edited))
        XCTAssertTrue(switched)
        XCTAssertTrue(model.choose(version, day: nil))
        XCTAssertTrue(store.workspace.mealTemplates.contains(edited))
        XCTAssertTrue(store.workspace.shops[0].lines.isEmpty)
    }

    func testIdeaAcceptDoesNotChooseAndFreeSlotSwitchIsExplicit() async throws {
        let (store, model) = fixture()
        let idea = try model.newIdea(seed: 0, exclusions: [], manual: recipe())
        let firstID = UUID(); let accepted = await model.acceptIdea(idea, acceptedID: firstID); XCTAssertTrue(accepted)
        XCTAssertTrue(store.workspace.shops[0].mealOccurrences.isEmpty)
        XCTAssertTrue(store.workspace.shops[0].contributions.isEmpty)
        XCTAssertEqual(store.workspace.dinnerPlanning.freeReusableDinnerID, firstID)
        let secondID = UUID(); let saved = await model.accept(try recipe(), id: secondID, fallback: true); XCTAssertTrue(saved)
        let second = try XCTUnwrap(model.state.acceptedDinners.first { $0.id == secondID })
        XCTAssertTrue(model.choose(second, day: nil))
        model.cancelPreview()
        for _ in 0..<2 {
            let saved = await model.accept(try recipe(), id: UUID(), fallback: false)
            XCTAssertTrue(saved)
        }
        let fourth = model.state.acceptedDinners[3]
        XCTAssertFalse(model.choose(fourth, day: nil))
        let switched = await model.selectFavorite(.accepted(fourth), replacing: .accepted(second))
        XCTAssertTrue(switched)
        XCTAssertFalse(model.choose(second, day: nil))
        XCTAssertTrue(model.choose(fourth, day: nil))
        XCTAssertTrue(store.workspace.shops[0].mealOccurrences.isEmpty)
    }
    func testUndatedOccurrenceGetsCivilDateWithoutNewNeeds() async throws {
        let (store, model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))])); _ = await model.applyPreview()
        let meal = try XCTUnwrap(model.shop?.mealOccurrences.first); let needs = model.shop?.contributions
        let day = try MealDay(year: 2026, month: 11, day: 8, timeZoneIdentifier: "America/Los_Angeles")
        XCTAssertTrue(model.prepare([.move(occurrenceID: meal.id, day: day)])); _ = await model.applyPreview()
        XCTAssertEqual(store.workspace.shops[0].mealOccurrences.first?.id, meal.id)
        XCTAssertEqual(store.workspace.shops[0].mealOccurrences.first?.scheduledDay, day)
        XCTAssertEqual(store.workspace.shops[0].contributions, needs)
    }
    func testGroupedDinnerMovesWithoutClearingReviewedAmountsButQuantityChangesStillRequireReview() async throws {
        let (store, model) = fixture()
        let adults = ServingGroup(name: "Adults", servings: .one)
        let children = ServingGroup(name: "Children", servings: .one)
        var template = try recipe()
        template.servingGroups = [adults, children]
        let sunday = try MealDay(year: 2026, month: 11, day: 8, timeZoneIdentifier: "America/Los_Angeles")
        let monday = try MealDay(year: 2026, month: 11, day: 9, timeZoneIdentifier: sunday.timeZoneIdentifier)
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: template, day: sunday))]))
        _ = await model.applyPreview()
        let meal = try XCTUnwrap(model.shop?.mealOccurrences.first)
        let source = try XCTUnwrap(model.shop?.contributions.first)
        let portions = try zip(template.servingGroups, [Int64(4), 2]).map { group, count in
            DinnerPortionBinding(occurrenceID: meal.id, contributionID: source.id, groupID: group.id,
                quantity: Quantity(amount: try Rational(count), unit: .count, originalLiteral: String(count)), servings: group.servings)
        }
        let saved = await model.saveBindings(portions, occurrenceID: meal.id)
        XCTAssertTrue(saved)
        let bindings = zip(template.servingGroups, portions).map { DinnerBindingDraft(contribution: source, group: $0, existing: $1) }
        func draft(_ day: MealDay, amount: String) -> DinnerAdjustmentDraft {
            var row = DinnerIngredientDraft(MealIngredient(id: source.id, name: source.productName, quantity: source.quantity))
            row.amount = amount
            return DinnerAdjustmentDraft(day: day, servings: "2", groups: meal.servingGroups.map(DinnerGroupDraft.init),
                amounts: [row], bindings: bindings)
        }
        let original = draft(sunday, amount: "6")
        let move = try draft(monday, amount: "6").change(for: meal, original: original, editsPlan: true)
        XCTAssertEqual(move, .move(occurrenceID: meal.id, day: monday))
        XCTAssertTrue(model.prepare([move]))
        XCTAssertEqual(try model.preview?.reviewedPortionBindings(from: model.state), portions)
        XCTAssertEqual(model.shop?.mealOccurrences.first?.scheduledDay, sunday)
        _ = await model.applyPreview()
        let reopened = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(store.workspace))
        XCTAssertEqual(reopened.shops.first?.mealOccurrences.first?.scheduledDay, monday)
        XCTAssertEqual(reopened.shops.first?.contributions, [source])
        XCTAssertEqual(reopened.dinnerPlanning.portionBindings, portions)
        let edit = try draft(monday, amount: "7").change(for: meal, original: original, editsPlan: true)
        guard case .adjust(let adjustment) = edit else { return XCTFail("A quantity edit must reach the list") }
        XCTAssertEqual(adjustment.quantities.first?.quantity?.amount, try Rational(7))
        XCTAssertNil(adjustment.portionBindings)
    }

    func testGroupServingsMustFitNewAndEditedDinners() throws {
        let (store, model) = fixture()
        let dinner = ServingGroup(name: "Dinner", servings: try Rational(3, 2))
        let lunch = ServingGroup(name: "Lunch", servings: .one, isProtected: true)
        var template = try recipe()
        template.servingGroups = [dinner, lunch]
        var draft = DinnerTemplateDraft(template)
        for validate in [true, false] {
            XCTAssertThrowsError(try draft.template(validate: validate)) { model.report($0) }
            XCTAssertEqual(model.error, dinnerServingGroupsWarning)
        }
        draft.servings = "2.5"
        let corrected = try draft.template()
        var shop = try XCTUnwrap(model.shop)
        try shop.chooseMeal(corrected, at: now)
        let meal = try XCTUnwrap(shop.mealOccurrences.first)
        let invalid = DinnerAdjustmentDraft(day: nil, servings: "2", groups: draft.groups, amounts: draft.ingredients, bindings: [])
        XCTAssertThrowsError(try invalid.change(for: meal, original: nil, editsPlan: false)) {
            XCTAssertEqual($0 as? DinnerPlanningError, .reviewRequired("servingGroups"))
        }
        XCTAssertEqual(store.commits, 0)
        XCTAssertNil(model.preview)
    }

    func testGuestBindingsAreRequiredAndFreeExplorationCannotApply() async throws {
        let (_, model) = fixture()
        let group = ServingGroup(name: "Dinner", servings: try Rational(2))
        var template = try recipe(); template.servingGroups = [group]
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: template))])); _ = await model.applyPreview()
        let meal = try XCTUnwrap(model.shop?.mealOccurrences.first)
        XCTAssertFalse(model.previewGuests(occurrenceID: meal.id, servings: [group.id: try Rational(4)], isolated: true))
        let source = try XCTUnwrap(model.shop?.contributions.first)
        let saved = await model.saveBindings([DinnerPortionBinding(occurrenceID: meal.id, contributionID: source.id, groupID: group.id,
            quantity: source.quantity!, servings: group.servings)], occurrenceID: meal.id)
        XCTAssertTrue(saved)
        XCTAssertTrue(model.previewGuests(occurrenceID: meal.id, servings: [group.id: try Rational(4)], isolated: true))
        XCTAssertEqual(model.preview?.projectedContributions.first?.quantity?.amount, try Rational(12))
        XCTAssertTrue(model.canReviewPreview)
        let storedProposal = await model.savePreviewAsProposal()
        XCTAssertFalse(storedProposal)
        XCTAssertFalse(model.canApply)
        let applied = await model.applyPreview(); XCTAssertFalse(applied)
        XCTAssertEqual(model.shop?.contributions.first?.quantity?.amount, try Rational(6))
    }
    func testUpcomingDinnerUsesLocalDaysAndNeverOffersAnEmptySlotOverOtherPlans() async throws {
        let (store, model) = fixture()
        let start = try MealDay(year: 2026, month: 10, day: 31, timeZoneIdentifier: "America/Los_Angeles")
        let days = try model.week(start: start).days
        XCTAssertEqual(days.prefix(3).map { $0.day.iso8601 }, ["2026-10-31", "2026-11-01", "2026-11-02"])
        let tomorrow = days[1].day
        let empty = DinnerHomeNight(day: days[1], current: DinnerCurrentMeals(all: []))
        XCTAssertEqual(empty.action(canPlan: true), .add(tomorrow))
        XCTAssertEqual(empty.action(canPlan: false), .week(tomorrow))
        let choice = PlannedDinner(template: try recipe(), day: tomorrow)
        XCTAssertTrue(model.prepare([.choose(choice)]))
        let applied = await model.applyPreview()
        XCTAssertTrue(applied)
        let meal = try XCTUnwrap(model.shop?.mealOccurrences.first)
        let current = DinnerCurrentMeals(all: [.original(meal)])
        let planned = DinnerHomeNight(day: try model.week(start: start).days[1], current: current)
        XCTAssertEqual(planned.action(canPlan: true), .planned(meal.id))
        let origin = try XCTUnwrap(model.chosenMealsOrigin)
        let note = DinnerWeekNote(shopID: origin.shopID, day: tomorrow, kind: .away, text: "Away")
        let saved = await model.saveNote(note, editor: try XCTUnwrap(model.editorIdentity))
        XCTAssertTrue(saved)
        let away = DinnerHomeNight(day: try model.week(start: start).days[1], current: current)
        XCTAssertTrue(away.away)
        XCTAssertEqual(away.action(canPlan: true), .week(tomorrow))
        let count = store.commits
        store.sourceWorkspaceID = UUID()
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: false), .close)
        XCTAssertEqual(store.commits, count)
    }

    func testAwayNoteDoesNotRemoveDinner() async throws {
        let (_, model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))])); _ = await model.applyPreview()
        let before = model.shop
        let day = try MealDay(year: 2026, month: 11, day: 8, timeZoneIdentifier: "America/Los_Angeles")
        let note = DinnerWeekNote(shopID: model.shop!.id, day: day, kind: .away, text: "Away")
        let editor = try XCTUnwrap(model.editorIdentity)
        let saved = await model.saveNote(note, editor: editor)
        XCTAssertTrue(saved); XCTAssertEqual(model.shop, before); XCTAssertEqual(try model.week(start: day).days[0].notes.count, 1)
    }
    func testChosenMealsCoverAnAuthorizedSaveAndCloseAfterOriginChanges() throws {
        let (store, _) = fixture()
        var household = "first household"
        var roleRevision = 1
        var authorized = true
        let model = DinnerFeatureModel(store: store, access: { id in
            guard authorized else { return nil }
            return DinnerAccessContext(scope: .household(id: household), actorID: "adult", shopID: id,
                assignedShopperID: "adult", canPlan: true, canReadBudget: true, hasPaidTools: false,
                roleRevision: roleRevision, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, clock: { self.now })
        let origin = try XCTUnwrap(model.chosenMealsOrigin)
        authorized = false
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: true), .coveredWhileSaving)
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: false), .close)
        authorized = true
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: false), .visible)
        roleRevision += 1
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: true), .close)
        roleRevision = 1
        household = "another household"
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: false), .close)
        household = "first household"
        let other = ShoppingLedger()
        store.workspace.shops.append(other)
        store.workspace.selectedShopID = other.id
        authorized = false
        XCTAssertEqual(model.chosenMealsAccess(for: origin, saving: true), .close)

        let (privateStore, privateModel) = fixture()
        let local = try XCTUnwrap(privateModel.chosenMealsOrigin)
        privateStore.sourceWorkspaceID = UUID()
        XCTAssertEqual(privateModel.chosenMealsAccess(for: local, saving: true), .close)
    }

    func testDayNoteEditorLosesWriteAccessWhenAnotherPickupIsSelected() async throws {
        let (store, model) = fixture()
        let editor = try XCTUnwrap(model.editorIdentity)
        let day = try MealDay(year: 2026, month: 11, day: 1, timeZoneIdentifier: "America/New_York")
        let note = DinnerWeekNote(shopID: editor.shopID, day: day, kind: .guests, text: "Nine")
        let other = ShoppingLedger()
        store.workspace.shops.append(other)
        store.workspace.selectedShopID = other.id
        let saved = await model.saveNote(note, editor: editor)
        XCTAssertFalse(saved)
        XCTAssertTrue(store.workspace.dinnerPlanning.weekNotes.isEmpty)
    }
    func testLockedBasketPreviewOnlyAndCalendarRemainsManual() async throws {
        let (store, _) = fixture()
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "a", shopID: id, assignedShopperID: "a",
                canPlan: true, canReadBudget: true, hasPaidTools: false, roleRevision: 0, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .frozen }, clock: { self.now })
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))])); XCTAssertTrue(model.preview!.needsPurchaseAmendment)
        XCTAssertFalse(model.canApply)
    }
    func testParsingExactFractionSpanishDecimalAndUnknown() throws {
        XCTAssertEqual(try DinnerEntry.rational("1/3"), try Rational(1, 3))
        XCTAssertEqual(try DinnerEntry.rational("1,25"), try Rational(5, 4))
        var draft = DinnerTemplateDraft(try recipe())
        draft.servings = "1½"
        draft.ingredients[0].amount = "1 1/2"
        draft.ingredients[0].unit = .cup
        let reviewed = try draft.template()
        XCTAssertEqual(reviewed.servings, try Rational(3, 2))
        XCTAssertEqual(reviewed.ingredients[0].quantity, Quantity(amount: try Rational(3, 2), unit: .cup, originalLiteral: "1 1/2"))
        XCTAssertEqual(try DinnerTemplateDraft(reviewed).template().ingredients, reviewed.ingredients)
        for invalid in ["1 3/2", "1 1/2 cups", "1\n1/2", "1 and a half", "1.5 1/2"] {
            XCTAssertThrowsError(try DinnerEntry.quantity(invalid, unit: .cup), invalid)
        }
        XCTAssertThrowsError(try DinnerEntry.money("1 1/2"))
        XCTAssertNil(try DinnerEntry.quantity("", unit: .count))
        XCTAssertNil(try DinnerEntry.money(" "))
        XCTAssertThrowsError(try DinnerEntry.money("0.001"))
        XCTAssertThrowsError(try DinnerEntry.rational("1,000.25"))
        XCTAssertThrowsError(try DinnerEntry.positive("0"))
    }
    func testStoreDraftNeverInventsChargesOrTravel() throws {
        var draft = DinnerStoreDraft(); draft.label = "Store"; draft.storeID = "store"; draft.branch = "branch"; draft.source = "Retailer receipt"; draft.total = "12.50"
        let commitments = DinnerCommitmentSet(commitments: [DinnerCommitment(name: "Dinner", kind: .dinner, portions: .one)])
        let option = try draft.option(commitments: commitments, basis: ShopBasis())
        XCTAssertNil(try CheckoutEngine.evaluate(option.quote).total.exact)
        XCTAssertNil(option.available)
        if case .unknown = option.trip.incrementalCash {} else { XCTFail("Missing trip cash must stay unknown") }
        draft.allChargesIncluded = true
        let reviewed = try draft.option(commitments: commitments, basis: ShopBasis())
        XCTAssertEqual(try CheckoutEngine.evaluate(reviewed.quote).total.exact, Money(minorUnits: 1250))

        // A pasted thousands separator must not turn a $1,000 quote into $1.
        let (store, model) = fixture()
        for ambiguous in ["1,000", "1.250"] {
            draft.total = ambiguous
            XCTAssertThrowsError(try draft.option(commitments: commitments, basis: ShopBasis())) { error in
                XCTAssertEqual(error as? DinnerDraftValidationError, .currencyPrecision)
                model.report(error)
            }
            XCTAssertEqual(draft.total, ambiguous)
            XCTAssertEqual(model.error, DinnerDraftValidationError.currencyPrecision.errorDescription)
        }
        for (literal, cents) in [("1000", 100_000), ("1000,50", 100_050), ("1000.50", 100_050)] {
            draft.total = literal
            let corrected = try draft.option(commitments: commitments, basis: ShopBasis())
            XCTAssertEqual(try CheckoutEngine.evaluate(corrected.quote).total.exact, Money(minorUnits: Int64(cents)))
        }
        let shop = try XCTUnwrap(model.shop)
        var second = draft
        second.id = UUID()
        second.storeID = "other"
        let pair = try TwoStoreQuotePair(shopID: shop.id, baseRevisionID: shop.revisionID, basisRevision: shop.basisRevision,
            first: draft.option(commitments: commitments, basis: shop.basis),
            second: second.option(commitments: commitments, basis: shop.basis))
        _ = try model.compare(pair)
        XCTAssertNil(model.error)
        XCTAssertEqual(store.commits, 0)
    }
    func testEditorBaseChangeRejectsRatherThanOverwritingCurrentAmounts() throws {
        let (store, model) = fixture(); let base = model.shop!.revisionID
        _ = try store.workspace.shops[0].addManualLine(name: "New item", quantity: nil)
        XCTAssertFalse(model.prepare([.choose(PlannedDinner(template: try recipe()))], expectedRevision: base))
        XCTAssertNil(model.preview); XCTAssertTrue(model.shop!.mealOccurrences.isEmpty)
    }
    func testSwitchingShopHidesOldPreviewAndCannotApplyIt() throws {
        let (store, model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        let second = ShoppingLedger(title: "Other pickup"); store.workspace.shops.append(second); store.workspace.selectedShopID = second.id
        XCTAssertFalse(model.canReviewPreview); XCTAssertFalse(model.canApply)
    }
    func testCancellingContextualReviewRestoresOnlyTheStillCurrentPendingDecision() async throws {
        let (store,model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        let pending = try XCTUnwrap(model.preview)
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        XCTAssertNotEqual(model.preview?.proposal.id, pending.proposal.id)
        model.endDecision(restoring: pending)
        XCTAssertEqual(model.preview?.proposal.id,pending.proposal.id)
        XCTAssertEqual(store.commits,0)
        let applied = await model.applyPreview()
        XCTAssertTrue(applied)
        model.endDecision(restoring: pending)
        XCTAssertNil(model.preview)
        XCTAssertEqual(store.commits,1)
    }

    func testInvalidReplacementPreviewClearsPreviousPendingPreview() throws {
        let (_, model) = fixture()
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
        XCTAssertFalse(model.prepare([.choose(PlannedDinner(template: MealTemplate(title: "")))]))
        XCTAssertNil(model.preview)
    }
    func testTemplateRevisionPreservedUntilAnExplicitEdit() throws {
        var original = try recipe(); original.revision = 4
        var draft = DinnerTemplateDraft(original)
        XCTAssertEqual(try draft.template(), original)
        draft.notes = "Reviewed change"
        XCTAssertEqual(try draft.template().revision, 5)
        XCTAssertEqual(try draft.template().id, original.id)
    }
    func testThreeDinnerStartAfterGainingASeatLoadsFreshOpenDatesAndRecipes() async throws {
        let (store, seeder) = fixture()
        let ids = [UUID(), UUID(), UUID()]
        for id in ids {
            let accepted = await seeder.accept(try recipe(), id: id, fallback: false)
            XCTAssertTrue(accepted)
        }
        var seated = false
        var time = now
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "local", shopID: id,
                assignedShopperID: "local", canPlan: true, canReadBudget: true, hasPaidTools: seated,
                roleRevision: 0, verifiedAt: time, validUntil: time.addingTimeInterval(3600))
        }, phase: { _ in .draft }, clock: { time }, basketPrepAccess: { true })
        let shop = try XCTUnwrap(model.shop)
        let opening = ThreeDinnerBasketOpening(model: model, shop: shop)
        let untouched = store.workspace
        XCTAssertTrue(opening.matches(model))
        XCTAssertNil(opening.setup(model))

        // A membership check can span midnight. Both entry paths must use
        // the current local day, not the date when the Free view opened.
        time = time.addingTimeInterval(86_400)
        seated = true
        XCTAssertTrue(opening.matches(model))
        let setup = try XCTUnwrap(opening.setup(model))
        let direct = try XCTUnwrap(ThreeDinnerBasketOpening(model: model, shop: shop).setup(model))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: shop.basis.timeZoneIdentifier))
        XCTAssertEqual(setup.days.first, calendar.startOfDay(for: time))
        XCTAssertEqual(Set(setup.days).count, 3)
        XCTAssertEqual(setup.days, direct.days)
        XCTAssertEqual(setup.selected, Set(ids))
        XCTAssertEqual(setup.selected, direct.selected)
        XCTAssertEqual(store.workspace, untouched)
        XCTAssertNil(model.preview)
        seated = false
        XCTAssertNil(opening.setup(model))
    }

    func testThreeDinnerSeatGainCannotReplaceAChangedPrivateSource() async throws {
        let (store, seeder) = fixture()
        var seated = false, budget = true, permitted = true
        var actor = "local"
        var phase = BasketPhase.draft
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: actor, shopID: id,
                assignedShopperID: actor, canPlan: true, canReadBudget: budget, hasPaidTools: seated,
                roleRevision: 0, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in phase }, clock: { self.now }, basketPrepAccess: { permitted })
        let shop = try XCTUnwrap(model.shop)
        let opening = ThreeDinnerBasketOpening(model: model, shop: shop)
        seated = true
        XCTAssertNotNil(opening.setup(model))
        actor = "other"
        XCTAssertNil(opening.setup(model))
        actor = "local"
        budget = false
        XCTAssertNil(opening.setup(model))
        budget = true
        permitted = false
        XCTAssertNil(opening.setup(model))
        permitted = true
        phase = .frozen
        XCTAssertNil(opening.setup(model))
        phase = .draft

        let before = store.workspace
        let other = ShoppingLedger(title: "Different list")
        store.workspace.shops.append(other)
        store.workspace.selectedShopID = other.id
        XCTAssertNil(opening.setup(model))
        store.workspace = before
        _ = try store.workspace.shops[0].addManualLine(name: "Milk", quantity: nil)
        XCTAssertNil(opening.setup(model))
        store.workspace = before
        let saved = await seeder.accept(try recipe(), id: UUID(), fallback: false)
        XCTAssertTrue(saved)
        XCTAssertEqual(model.shop?.revisionID, shop.revisionID)
        XCTAssertNil(opening.setup(model))
    }

    func testLosingSeatHidesPendingRotationAndAdditionalDinnerButKeepsFreeChoice() async throws {
        let (store, _) = fixture()
        var seated = true
        let model = DinnerFeatureModel(store: store, access: { id in
            DinnerAccessContext(scope: .local(workspaceID: store.sourceWorkspaceID!), actorID: "local", shopID: id,
                assignedShopperID: "local", canPlan: true, canReadBudget: true, hasPaidTools: seated,
                roleRevision: 0, verifiedAt: self.now, validUntil: self.now.addingTimeInterval(3600))
        }, phase: { _ in .draft }, clock: { self.now })
        let first = UUID(), fourth = UUID()
        _ = await model.accept(try recipe(), id: first, fallback: false)
        for _ in 0..<2 { _ = await model.accept(try recipe(), id: UUID(), fallback: false) }
        _ = await model.accept(try recipe(), id: fourth, fallback: true)
        let entry = DinnerRotationEntry(acceptedDinnerID: first, dayOffset: 0)
        let rotation = DinnerRotation(title: "Monday", entries: [entry])
        let saved = await model.saveRotation(rotation)
        XCTAssertTrue(saved)
        let start = try MealDay(year: 2026, month: 11, day: 9, timeZoneIdentifier: "America/Los_Angeles")
        XCTAssertTrue(model.previewRotation(rotation, selected: [entry.id], start: start))
        XCTAssertTrue(model.canReviewPreview)
        let before = store.workspace
        let pending = try XCTUnwrap(model.preview)
        seated = false
        XCTAssertFalse(model.canReviewPreview)
        XCTAssertFalse(model.canApply)
        let storedProposal = await model.savePreviewAsProposal()
        XCTAssertFalse(storedProposal)
        model.endDecision(restoring: pending)
        XCTAssertNil(model.preview)
        seated = true
        let other = try XCTUnwrap(model.state.acceptedDinners.first { $0.id == fourth })
        XCTAssertTrue(model.choose(other, day: start))
        XCTAssertTrue(model.canApply)
        seated = false
        XCTAssertFalse(model.canReviewPreview)
        let applied = await model.applyPreview()
        XCTAssertFalse(applied)
        XCTAssertEqual(before, store.workspace)
        let free = try XCTUnwrap(model.state.acceptedDinners.first { $0.id == first })
        XCTAssertTrue(model.choose(free, day: start))
        XCTAssertTrue(model.canReviewPreview)
        XCTAssertTrue(model.canApply)
        XCTAssertEqual(model.state.rotations, [rotation])
    }

    func testFreeRotationCannotSaveButManualStillWorks() async throws {
        let (_, model) = fixture(); let id = UUID()
        _ = await model.accept(try recipe(), id: id, fallback: false)
        let rotation = DinnerRotation(title: "Usual week", entries: [DinnerRotationEntry(acceptedDinnerID: id, dayOffset: 0)])
        let saved = await model.saveRotation(rotation); XCTAssertFalse(saved); XCTAssertTrue(model.state.rotations.isEmpty)
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: try recipe()))]))
    }
    func testWeekLabelsPreserveCivilDaysAndMarkOnlyTheOffsetTransition() throws {
        let spanish = Locale(identifier: "es_MX")
        let shopZone = "America/New_York"
        let start = try MealDay(year: 2026, month: 10, day: 31, timeZoneIdentifier: shopZone)
        let change = try MealDay(year: 2026, month: 11, day: 1, timeZoneIdentifier: shopZone)
        let next = try MealDay(year: 2026, month: 11, day: 2, timeZoneIdentifier: shopZone)
        let startDate = try XCTUnwrap(start.date)
        XCTAssertFalse(DinnerWeekDate.changesOffset(on: start, weekStart: startDate))
        XCTAssertTrue(DinnerWeekDate.changesOffset(on: change, weekStart: startDate))
        XCTAssertFalse(DinnerWeekDate.changesOffset(on: next, weekStart: startDate))
        XCTAssertFalse(DinnerWeekDate.changesOffset(on: change, weekStart: try XCTUnwrap(change.date)))
        XCTAssertNotEqual(DinnerWeekDate.zoneLabel(start, locale: spanish), DinnerWeekDate.zoneLabel(change, locale: spanish))
        XCTAssertTrue(DinnerWeekDate.label(change, locale: spanish).contains("noviembre"))
        XCTAssertFalse(DinnerWeekDate.label(change, locale: spanish).contains(shopZone))
        let travel = try MealDay(year: 2026, month: 11, day: 1, timeZoneIdentifier: "Pacific/Honolulu")
        XCTAssertEqual(DinnerWeekDate.label(travel, locale: spanish), DinnerWeekDate.label(change, locale: spanish))
        XCTAssertNotEqual(DinnerWeekDate.zoneLabel(travel, locale: spanish), DinnerWeekDate.zoneLabel(change, locale: spanish))
    }

    func testStoreSlotReviewUsesTheRecordedBranchZoneAcrossMidnight() throws {
        let date = try XCTUnwrap(DinnerStoreDraft.slotDate("2026-11-13T01:30:00.358Z"))
        XCTAssertEqual(date, DinnerStoreDraft.slotDate("2026-11-12T17:30:00.358-08:00"))
        XCTAssertNil(DinnerStoreDraft.slotDate("Thursday evening"))
        let locale = Locale(identifier: "en_US")
        let west = dinnerStoreSlot(date, zoneID: "America/Los_Angeles", locale: locale)
        let utc = dinnerStoreSlot(date, zoneID: "UTC", locale: locale)
        XCTAssertTrue(west.contains("Nov 12") && west.contains("5:30") && west.contains("Los_Angeles"), west)
        XCTAssertTrue(utc.contains("Nov 13") && utc.contains("1:30"), utc)
    }

    func testSavedQuoteEditPreservesImportedEvidenceAndSeparateCommitmentsOnTheCurrentBasis() throws {
        let shop = ShoppingLedger(title: "Pickup", basis: ShopBasis(cap: Money(minorUnits: 3800)))
        let day = try MealDay(year: 2026, month: 11, day: 8, timeZoneIdentifier: "America/Los_Angeles")
        let firstSet = DinnerCommitmentSet(commitments: [
            DinnerCommitment(name: "Lunch", kind: .lunch, portions: try Rational(7, 3), protected: true, day: day,
                             reviewedPortion: .init(occurrenceID: UUID(), groupID: UUID()))])
        let secondSet = DinnerCommitmentSet(commitments: [DinnerCommitment(name: "Staples", kind: .staple, portions: .one)])
        let range = CostEvidence.bounded(lower: .init(minorUnits: 301), upper: .init(minorUnits: 309), reason: "Package weight")
        let itemized = CheckoutPricing.components(lines: [.init(id: UUID(), name: "Beans", cost: range)], lineSetComplete: false,
            fees: [.init(id: "pickup", rule: .fixed(.unknown(reason: "Weekend fee")))], discounts: [], tax: .exact(.zero), deposits: .exact(.zero))
        func option(_ set: DinnerCommitmentSet, pricing: CheckoutPricing, slot: String) -> StoreQuoteOption {
            StoreQuoteOption(label: " Quoted ", commitments: set, quote: .init(scope: .dinner,
                context: .init(storeID: "North", branchID: "Market", mode: .delivery, slot: slot, commitmentsID: set.id,
                               observedAt: now, source: "Printed quote"), pricing: pricing), available: nil, quantitiesMatched: false, singleStore: false,
                trip: .init(incrementalCash: range, extraMinutes: nil, tripAlreadyPlanned: false), eligibilityTerms: "Card required")
        }
        let saved = TwoStoreQuotePair(shopID: shop.id, baseRevisionID: UUID(), basisRevision: 44,
            first: option(firstSet, pricing: itemized, slot: "After lunch"),
            second: option(secondSet, pricing: .inclusiveTotal(range), slot: "2026-11-08T09:30:10.123-08:00"))
        let persisted = try JSONDecoder().decode(TwoStoreQuotePair.self, from: JSONEncoder().encode(saved))
        var draft = DinnerQuoteEditDraft(persisted)
        XCTAssertTrue(draft.hasSeparateCommitments)
        draft.first.label = " Correct retailer "; draft.second.eligibilityTerms = "Member weekends"
        let revised = try draft.pair(for: shop)
        try revised.validate()
        XCTAssertNotEqual(revised.id, saved.id); XCTAssertEqual(revised.baseRevisionID, shop.revisionID)
        XCTAssertEqual(revised.basisRevision, shop.basisRevision)
        XCTAssertEqual(revised.first.commitments, firstSet); XCTAssertEqual(revised.second.commitments, secondSet)
        XCTAssertEqual(revised.first.quote, saved.first.quote); XCTAssertEqual(revised.second.quote, saved.second.quote)
        XCTAssertEqual(revised.first.trip, saved.first.trip); XCTAssertEqual(revised.second.trip, saved.second.trip)
        XCTAssertNil(revised.first.available); XCTAssertNil(revised.first.adoptionBasis)
        XCTAssertEqual(revised.first.cap?.amount, shop.basis.cap)
        XCTAssertEqual(revised.second.label, " Quoted ")
        XCTAssertEqual(revised.first.label, "Correct retailer"); XCTAssertEqual(revised.second.eligibilityTerms, "Member weekends")
        XCTAssertEqual(saved.second.eligibilityTerms, "Card required")
        XCTAssertThrowsError(try draft.pair(for: ShoppingLedger(title: "Other pickup")))
    }

    func testEnteredUnreviewedQuoteTotalSurvivesSavingWithoutMakingCheckoutExact() throws {
        let shop = ShoppingLedger(title: "Saturday")
        let set = DinnerCommitmentSet(commitments: [DinnerCommitment(name: "Supper", kind: .dinner, portions: .one)])
        var entry = DinnerStoreDraft(); entry.storeID = "A"; entry.label = "Market"; entry.branch = "South"; entry.source = "App"
        entry.total = "37.19"; entry.tripCash = "0"; entry.itemSubtotal = "30.43"
        let original = try entry.option(commitments: set, basis: shop.basis)
        let decoded = try JSONDecoder().decode(StoreQuoteOption.self, from: JSONEncoder().encode(original))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        legacy.removeValue(forKey: "unreviewedInclusiveTotal")
        let old = try JSONDecoder().decode(StoreQuoteOption.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(DinnerStoreDraft(old).total, "")
        XCTAssertNil(try CheckoutEngine.evaluate(old.quote).total.exact)
        var edit = DinnerStoreDraft(decoded)
        XCTAssertEqual(edit.total, "37.19"); XCTAssertFalse(edit.allChargesIncluded)
        XCTAssertEqual(edit.tripCash, "0"); XCTAssertEqual(edit.itemSubtotal, "30.43")
        XCTAssertEqual(edit.observedAt, original.quote.context.observedAt); XCTAssertEqual(edit.extraMinutes, "")
        XCTAssertEqual(try edit.option(commitments: set, basis: shop.basis), original)
        edit.allChargesIncluded = true
        let confirmed = try edit.option(commitments: set, basis: shop.basis)
        XCTAssertNil(confirmed.unreviewedInclusiveTotal)
        XCTAssertEqual(try CheckoutEngine.evaluate(confirmed.quote).total.exact, Money(minorUnits: 3719))
        XCTAssertNil(try CheckoutEngine.evaluate(original.quote).total.exact)
    }

    func testQuoteProofSavedThenBasisAdoptionIsExplicitAndStalesOnEdit() async throws {
        let (store, model) = fixture()
        let commitments = DinnerCommitmentSet(commitments: [DinnerCommitment(name: "Dinner", kind: .dinner, portions: .one)])
        var a = DinnerStoreDraft(); a.label = "A"; a.storeID = "a"; a.branch = "branch-a"; a.source = "Reviewed retailer total"
        a.orderMinimumKind = .noneRequired; a.eligibilityReviewed = true
        a.allChargesIncluded = true; a.total = "12"; a.quantitiesMatched = true; a.singleStore = true; a.availability = 1; a.tripCash = "0"
        var b = a; b.id = UUID(); b.label = "B"; b.storeID = "b"; b.branch = "branch-b"; b.total = "10"
        let shop = model.shop!
        let pair = TwoStoreQuotePair(shopID: shop.id, baseRevisionID: shop.revisionID, basisRevision: shop.basisRevision,
            first: try a.option(commitments: commitments, basis: shop.basis), second: try b.option(commitments: commitments, basis: shop.basis))
        XCTAssertFalse(model.previewAdoption(pair, option: pair.second))
        let saved = await model.saveQuotePair(pair); XCTAssertTrue(saved)
        XCTAssertTrue(model.previewAdoption(pair, option: pair.second)); XCTAssertEqual(model.shop, shop)
        let applied = await model.applyPreview(); XCTAssertTrue(applied)
        XCTAssertEqual(model.shop?.basis.branch, "branch-b"); XCTAssertEqual(model.shop?.basisRevision, shop.basisRevision + 1)
        XCTAssertEqual(model.shop?.contributions, shop.contributions)
        XCTAssertEqual(store.workspace.dinnerPlanning.quotePairs, [pair])
        XCTAssertFalse(model.previewAdoption(pair, option: pair.first)); XCTAssertNil(model.preview)
    }

    func testRetryAcceptedDinnerPreservesOriginalTimestampAndOneCommit() async throws {
        let (store, original) = fixture(); var clock = now
        let model = DinnerFeatureModel(store: store, access: original.accessProvider, phase: { _ in .draft }, clock: { clock })
        let id = UUID(); let template = try recipe()
        let first = await model.accept(template, id: id, fallback: false); XCTAssertTrue(first)
        clock = now.addingTimeInterval(60)
        let retry = await model.accept(template, id: id, fallback: false); XCTAssertTrue(retry)
        XCTAssertEqual(store.commits, 1); XCTAssertEqual(model.state.acceptedDinners.first?.acceptedAt, now)
    }

    func testLegacyTemplatesAndChosenOccurrencesRemainReadableWithoutAdoption() async throws {
        let (store, model) = fixture(); var template = try recipe(); template.revision = 3
        store.workspace.mealTemplates = [template]
        _ = try store.workspace.shops[0].chooseMeal(template)
        let savedShop = store.workspace.shops[0]
        XCTAssertTrue(model.state.acceptedDinners.isEmpty)
        let start = try MealDay(date: now, timeZoneIdentifier: savedShop.basis.timeZoneIdentifier)
        XCTAssertEqual(try model.week(start: start).unscheduled.map(\.id), savedShop.mealOccurrences.map(\.id))
        let accepted = await model.accept(template, id: UUID(), fallback: false); XCTAssertTrue(accepted)
        XCTAssertEqual(model.state.acceptedDinners.first?.template, template)
        XCTAssertEqual(model.workspace.mealTemplates, [template]); XCTAssertEqual(model.shop, savedShop)
    }
    func testRuntimePublisherRefreshesVisibleFeatureState() async {
        let (_, model) = fixture(); let changes = PassthroughSubject<Void, Never>()
        model.observeRuntime(changes.eraseToAnyPublisher())
        let expectation = expectation(description: "Runtime change forwarded")
        let subscription = model.objectWillChange.sink { expectation.fulfill() }
        changes.send(())
        await fulfillment(of: [expectation], timeout: 2)
        withExtendedLifetime(subscription) {}
    }

    func testReviewedGuestTotalChangesOnlySelectedUnprotectedGroup() async throws {
        let (_, model) = fixture(paid: true)
        let dinner = ServingGroup(name: "Dinner", servings: try Rational(2))
        let lunch = ServingGroup(name: "Lunch", servings: .one, isProtected: true)
        var template = try recipe(); template.servings = try Rational(3); template.servingGroups = [dinner, lunch]
        template.ingredients[0].quantity = Quantity(amount: try Rational(9), unit: .count, originalLiteral: "9")
        XCTAssertTrue(model.prepare([.choose(PlannedDinner(template: template))])); _ = await model.applyPreview()
        let meal = model.shop!.mealOccurrences[0]; let source = model.shop!.contributions[0]
        let bindings = [DinnerPortionBinding(occurrenceID: meal.id, contributionID: source.id, groupID: dinner.id,
            quantity: Quantity(amount: try Rational(6), unit: .count, originalLiteral: "6"), servings: dinner.servings),
            DinnerPortionBinding(occurrenceID: meal.id, contributionID: source.id, groupID: lunch.id,
                quantity: Quantity(amount: try Rational(3), unit: .count, originalLiteral: "3"), servings: lunch.servings)]
        _ = await model.saveBindings(bindings, occurrenceID: meal.id)
        let original = model.shop!; let revision = original.revisionID
        XCTAssertTrue(model.previewGuestTotal(occurrenceID: meal.id, groupID: dinner.id, total: try Rational(4), reviewedRevision: revision))
        XCTAssertEqual(model.shop, original)
        XCTAssertEqual(model.preview?.projectedMeals[0].servingGroups.first { $0.id == lunch.id }?.servings, .one)
        XCTAssertEqual(model.preview?.projectedContributions[0].quantity?.amount, try Rational(15))
        XCTAssertFalse(model.previewGuestTotal(occurrenceID: meal.id, groupID: lunch.id, total: try Rational(2), reviewedRevision: revision))
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.previewGuestTotal(occurrenceID: meal.id, groupID: dinner.id, total: try Rational(4), reviewedRevision: UUID()))
        XCTAssertEqual(model.shop, original)
    }

}


@MainActor final class DinnerScenarioDraftTests: XCTestCase {
    private func fixture(exclusions: [String] = []) throws -> (ShoppingLedger, DinnerPlanningState, DinnerScenarioDraft) {
        let shop = ShoppingLedger(title: "Actual shop", basis: ShopBasis(branch: "Branch", timeZoneIdentifier: "America/Los_Angeles"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let access = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "a", shopID: shop.id, assignedShopperID: "a",
            canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(3600))
        let wraps = MealIngredient(name: "Wraps", quantity: Quantity(amount: try Rational(6), unit: .count, originalLiteral: "6"))
        let beans = MealIngredient(name: "Beans", quantity: Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2"))
        let first = AcceptedDinner(id: UUID(), template: MealTemplate(title: "Wrap dinner", servings: try Rational(2), ingredients: [wraps, beans], exclusions: exclusions), acceptedAt: now)
        let second = AcceptedDinner(id: UUID(), template: MealTemplate(title: "Alternative", servings: try Rational(2), ingredients: [wraps, beans], exclusions: exclusions), acceptedAt: now, acceptedFallback: true)
        var state = DinnerPlanningState(); try state.accept(first, access: access, at: now); try state.accept(second, access: access, at: now)
        var draft = DinnerScenarioDraft(shop: shop, state: state)
        draft.meals[0].name = "Dinner"; draft.meals[0].portions = "2"; draft.meals[0].currentDinnerID = first.id; draft.meals[0].candidateDinnerID = second.id
        try draft.prepareMatches(accepted: state.acceptedDinners)
        var wrapFood = DinnerFoodEvidenceDraft(); wrapFood.name = "Wraps"; wrapFood.packLabel = "Wrap pack"; wrapFood.packAmount = "10"; wrapFood.packPrice = "3"; wrapFood.yieldReviewed = true; wrapFood.availability = 1
        var beanFood = DinnerFoodEvidenceDraft(); beanFood.name = "Beans"; beanFood.packLabel = "Bean pack"; beanFood.packAmount = "4"; beanFood.packPrice = "2"; beanFood.yieldReviewed = true; beanFood.availability = 1
        draft.foods = [wrapFood, beanFood]
        for index in draft.matches.indices {
            // These assignments stand in for explicit picker choices, never a production name matcher.
            draft.matches[index].foodID = draft.matches[index].ingredientID == wraps.id ? wrapFood.id : beanFood.id
        }
        draft.store = "Retailer"; draft.source = "Reviewed shelf observation"; draft.recipeYieldsReviewed = true
        draft.baselineComplete = true; draft.baselineExcludesComparedRecipes = true
        draft.fee = "0"; draft.tax = "0"; draft.deposits = "0"
        draft.currentHands = "15"; draft.currentLead = "20"; draft.candidateHands = "15"; draft.candidateLead = "20"; draft.availableMinutes = "60"
        return (shop, state, draft)
    }
    func testEveryDemandRetainsExplicitRecipeIngredientIdentity() throws {
        let (shop, state, draft) = try fixture()
        let review = try draft.build(shop: shop, state: state)
        XCTAssertEqual(Set(review.current.demands.compactMap(\.ingredientID)), Set(state.acceptedDinners[0].template.ingredients.map(\.id)))
        XCTAssertEqual(review.current.commitments, review.candidate.commitments)
        XCTAssertEqual(review.current.baselineLines, review.candidate.baselineLines)
        let result = try DinnerScenarioEngine.evaluate(review.candidate, acceptedDinners: state.acceptedDinners)
        XCTAssertTrue(result.foodCoverageComplete); XCTAssertEqual(result.checkout.total.exact, Money(minorUnits: 500))
    }
    func testBlankFoodChoiceDoesNotGuessFromEqualNames() throws {
        let (shop, state, original) = try fixture(); var draft = original; draft.matches[0].foodID = nil
        XCTAssertThrowsError(try draft.build(shop: shop, state: state))
    }
    func testPortionChangeRequiresNewReviewAndScalesExactRecipeQuantities() throws {
        let (shop, state, original) = try fixture(); var draft = original; draft.meals[0].portions = "3"
        XCTAssertThrowsError(try draft.build(shop: shop, state: state))
        try draft.prepareMatches(accepted: state.acceptedDinners)
        XCTAssertTrue(draft.matches.allSatisfy { $0.foodID == nil })
        let quantities = draft.matches.compactMap { $0.quantity?.amount }
        XCTAssertTrue(quantities.contains(try Rational(9))); XCTAssertTrue(quantities.contains(try Rational(3)))
    }
    func testConfirmedStockCannotIgnoreUnreviewedOutsideReservations() throws {
        let (shop, state, original) = try fixture(); var draft = original
        draft.foods[0].stockAmount = "2"; draft.foods[0].stockConfirmed = true
        XCTAssertThrowsError(try draft.build(shop: shop, state: state))
        draft.foods[0].outsideReservationsReviewed = true; draft.foods[0].outsideAmount = "1"
        let review = try draft.build(shop: shop, state: state)
        let result = try DinnerScenarioEngine.evaluate(review.current, acceptedDinners: state.acceptedDinners)
        XCTAssertEqual(review.current.stock.count, 1); XCTAssertEqual(review.current.otherReservations.count, 1)
        let wrapNeed = review.current.demands.first { $0.foodID == draft.foods[0].id }!
        XCTAssertEqual(result.stockAllocation.demands.first { $0.id == wrapNeed.id }?.allocated, .one)
    }
    func testCanonicalFreeStockAndReviewedEssentialAreAppliedOnce() throws {
        let (shop, state, original) = try fixture()
        var draft = original
        let wraps = draft.foods[0]
        let free = Quantity(amount: try Rational(4), unit: .count, originalLiteral: "4 free")
        draft.reviewedLeftovers = [ConfirmedStockLot(id: UUID(), foodID: wraps.id, name: wraps.name,
            usable: free, confirmedAt: Date(), source: .pantry)]
        draft.leftoverPantryBasis = .init(originID: UUID(), inventoryRevision: 7, sourceHeads: [])
        draft.essentials = [DinnerBaselineCostDraft(id: UUID(), name: "Laundry soap", cost: "4.50", feeEligible: false)]
        let reviewed = try draft.build(shop: shop, state: state)
        for plan in [reviewed.current, reviewed.candidate] {
            XCTAssertEqual(plan.baselineLines.filter { $0.id == draft.essentials[0].id }.count, 1)
            let result = try DinnerScenarioEngine.evaluate(plan, acceptedDinners: state.acceptedDinners)
            let pack = try XCTUnwrap(result.packs.first { $0.foodID == wraps.id }?.result)
            XCTAssertEqual(pack.amountToBuy, try Rational(2))
            XCTAssertEqual(pack.packsToBuy, 1)
        }
        draft.foods[0].outsideReservationsReviewed = true
        draft.foods[0].outsideAmount = "2"
        XCTAssertThrowsError(try draft.build(shop: shop, state: state))
    }

    func testUnknownPackYieldAndPriceNeverBecomeZeroOrCoverage() throws {
        let (shop, state, original) = try fixture(); var draft = original
        draft.foods[0].yieldReviewed = false; draft.foods[0].packPrice = ""
        let review = try draft.build(shop: shop, state: state)
        let result = try DinnerScenarioEngine.evaluate(review.candidate, acceptedDinners: state.acceptedDinners)
        XCTAssertFalse(result.foodCoverageComplete); XCTAssertNil(result.checkout.total.exact)
    }
    func testIncompleteUnchangedBasketPreventsExactCheckout() throws {
        let (shop, state, original) = try fixture(); var draft = original
        draft.baselineExcludesComparedRecipes = false
        let review = try draft.build(shop: shop, state: state)
        XCTAssertNil(try DinnerScenarioEngine.evaluate(review.candidate, acceptedDinners: state.acceptedDinners).checkout.total.exact)
    }
    func testStaleLedgerBlocksEvidenceBuiltBeforeEdit() throws {
        var (shop, state, draft) = try fixture()
        _ = try shop.addManualLine(name: "New staple", quantity: nil)
        XCTAssertThrowsError(try draft.build(shop: shop, state: state))
    }
    func testProtectedRecipeDoesNotAutomaticallyScaleAllGroups() throws {
        var (shop, state, draft) = try fixture()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let access = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "a", shopID: shop.id, assignedShopperID: "a",
            canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(100))
        var recipe = state.acceptedDinners[0].template; recipe.revision += 1; recipe.servingGroups = [ServingGroup(name: "Lunch", servings: .one, isProtected: true)]
        let protected = AcceptedDinner(id: UUID(), template: recipe, acceptedAt: now)
        try state.accept(protected, access: access, at: now)
        draft = DinnerScenarioDraft(shop: shop, state: state); draft.meals[0].name = "Dinner"; draft.meals[0].portions = "3"; draft.meals[0].candidateDinnerID = protected.id
        XCTAssertThrowsError(try draft.prepareMatches(accepted: state.acceptedDinners))
    }
    func testExcludedFoodAndPackLabelsCannotPassAnExplicitMatch() throws {
        let (shop, state, original) = try fixture(exclusions: ["peanut"])
        var draft = original; draft.foods[0].name = "Peanut wraps"
        XCTAssertThrowsError(try draft.build(shop: shop, state: state)) { error in
            guard case LedgerError.excludedIngredient = error else { return XCTFail("Expected exclusion rejection") }
        }
        draft = original; draft.foods[0].packLabel = "Peanut wrap pack"
        XCTAssertThrowsError(try draft.build(shop: shop, state: state)) { error in
            guard case LedgerError.excludedIngredient = error else { return XCTFail("Expected exclusion rejection") }
        }
    }
    func testTwoDinnerDemandsUseOneConfirmedStockLotOnlyOnce() throws {
        let (shop, state, original) = try fixture(); var draft = original
        var next = DinnerScenarioMealDraft(); next.name = "Second dinner"; next.portions = "2"
        next.currentDinnerID = draft.meals[0].currentDinnerID; next.candidateDinnerID = draft.meals[0].candidateDinnerID
        draft.meals.append(next); try draft.prepareMatches(accepted: state.acceptedDinners); draft.recipeYieldsReviewed = true
        let wrapIngredientID = state.acceptedDinners[0].template.ingredients[0].id
        for index in draft.matches.indices { draft.matches[index].foodID = draft.matches[index].ingredientID == wrapIngredientID ? draft.foods[0].id : draft.foods[1].id }
        draft.foods[0].stockAmount = "6"; draft.foods[0].stockConfirmed = true; draft.foods[0].outsideReservationsReviewed = true
        let review = try draft.build(shop: shop, state: state)
        let result = try DinnerScenarioEngine.evaluate(review.candidate, acceptedDinners: state.acceptedDinners)
        let allocated = try result.stockAllocation.demands.filter { $0.foodID == draft.foods[0].id }.reduce(Rational.zero) { try $0.adding($1.allocated ?? .zero) }
        XCTAssertEqual(allocated, try Rational(6))
        XCTAssertEqual(result.packs.first { $0.foodID == draft.foods[0].id }?.result?.packsToBuy, 1)
    }

}
