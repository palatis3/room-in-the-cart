import XCTest
import SwiftUI
import CoreDomain
import DeviceSurfaces
import LocalStore
import RecordArchive
@testable import RoomInTheCart

@MainActor final class TonightMealModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func q(_ value: Int64) -> Quantity { .init(amount: try! Rational(value), unit: .count, originalLiteral: String(value)) }
    private func input(recipe: MealTemplate, food: UUID, revision: Int64 = 1, profile: MealPreferenceProfile? = nil) -> TonightMealModel.Input {
        var workspace = LedgerWorkspace(mealTemplates: [recipe])
        if let profile { try! workspace.dinnerPlanning.updateMealPreferences(profile.settings, expectedRevision: nil) }
        return .init(workspace: workspace, ledgerRevision: 1,
            basis: .init(originID: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!, inventoryRevision: revision, sourceHeads: []),
            foods: [.init(id: food, name: "Wraps", detail: "Reviewed count", productUnit: .count)],
            freeLots: [.init(id: food, foodID: food, name: "Wraps", usable: q(3), confirmedAt: now, source: .pantry)],
            unresolvedFoods: [], sources: [])
    }
    func testRecordedIngredientNameCanBeFoundWithoutClaimingTheLotHasEnoughFood() {
        let food = TonightMealModel.Food(id: UUID(), name: "Pasta / Spaghetti", detail: "Amount unknown",
            recordedNames: ["Pasta", "Spaghetti"])
        XCTAssertTrue(food.hasRecordedName("pasta"))
        XCTAssertFalse(food.hasRecordedName("Tomatoes"))
        XCTAssertFalse(food.hasRecordedName("Spaghettini"))
    }

    func testRememberedIdentityRechecksStockRestrictionsRecipeAndOwnerOnReopen() async throws {
        let foodID = UUID(), ingredient = MealIngredient(name: "Wrap", quantity: q(2))
        let recipe = MealTemplate(title: "Taco plate", ingredients: [ingredient])
        let stock = input(recipe: recipe, food: foodID)
        var workspace = stock.workspace
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = String(repeating: "a", count: 64)
        let scope = TonightProductMemory.Scope(ledger: UUID(), pantry: stock.basis.originID, owner: owner)
        let store = TonightProductMemory(folder: root)
        func read(owner override: String? = nil, foods: [TonightMealModel.Food]? = nil, lots: [ConfirmedStockLot]? = nil,
                  unresolved: Set<UUID> = [], pantryID: UUID? = nil) -> TonightMealModel.Input {
            .init(workspace: workspace, ledgerRevision: 2, basis: .init(originID: pantryID ?? stock.basis.originID,
                inventoryRevision: 3, sourceHeads: []), foods: foods ?? stock.foods,
                freeLots: lots ?? stock.freeLots, unresolvedFoods: unresolved, sources: [], feedbackOwner: override ?? owner,
                rememberedProducts: (try? TonightProductMemory(folder: root).records(scope)) ?? [])
        }
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { read() })
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: foodID)
        let memory = try XCTUnwrap(model.rememberedCandidate(recipe: recipe, ingredient: ingredient))
        XCTAssertTrue(try store.records(scope).isEmpty)
        XCTAssertThrowsError(try store.replace(nil, with: memory, scope: scope, authorized: { false }))
        try store.replace(nil, with: memory, scope: scope, authorized: { true })
        XCTAssertThrowsError(try store.replace(nil, with: memory, scope: scope, authorized: { true }))
        XCTAssertEqual(try TonightProductMemory(folder: root).records(scope), [memory])
        XCTAssertTrue(try store.records(.init(ledger: UUID(), pantry: scope.pantry, owner: owner)).isEmpty)
        let reopened = TonightMealModel()
        func restore(_ next: TonightMealModel.Input) async -> UUID? {
            reopened.invalidate()
            await reopened.refresh(authorize: { true }, load: { next })
            return reopened.matches[recipe.id]?[ingredient.id]
        }
        let current = await restore(read())
        XCTAssertEqual(current, foodID)
        var countedZero = read(lots: [])
        countedZero.confirmedZeroFoods = [foodID]
        let knownEmpty = await restore(countedZero)
        XCTAssertEqual(knownEmpty, foodID)
        XCTAssertEqual(reopened.reviews.first?.ingredients.first?.confirmedShoppingShortfall?.amount, q(2).amount)
        let smaller = ConfirmedStockLot(id: UUID(), foodID: foodID, name: "Wraps", usable: q(1), confirmedAt: now)
        let lowerStock = await restore(read(lots: [smaller]))
        XCTAssertEqual(lowerStock, foodID)
        XCTAssertEqual(reopened.reviews.first?.ingredients.first?.coverage?.shortfall, .one)
        for next in [read(owner: "another adult"), read(lots: []), read(unresolved: [foodID]), read(pantryID: UUID()),
                     read(foods: [.init(id: foodID, name: "Larger wrap pack", detail: "")])] {
            let stale = await restore(next)
            XCTAssertNil(stale)
        }
        var profile = MealPreferenceSettings(); profile.exclusions = ["wraps"]
        try workspace.dinnerPlanning.updateMealPreferences(profile, expectedRevision: nil)
        let excluded = await restore(read())
        XCTAssertNil(excluded)
        workspace.dinnerPlanning = DinnerPlanningState()
        workspace.mealTemplates[0].revision += 1
        let revision = await restore(read())
        XCTAssertNil(revision)
        try store.replace(memory, with: nil, scope: scope, authorized: { true })
        XCTAssertTrue(try TonightProductMemory(folder: root).records(scope).isEmpty)
        try store.replace(nil, with: memory, scope: scope, authorized: { true })
        try await store.erasePantry(scope.pantry, whole: false) { [] }
        XCTAssertTrue(try store.records(scope).isEmpty)
        try store.replace(nil, with: memory, scope: scope, authorized: { true })
        try store.eraseLedger(scope.ledger)
        XCTAssertTrue(try store.records(scope).isEmpty)
        await reopened.refresh(authorize: { false }, load: { read() })
        XCTAssertNil(reopened.input)
        XCTAssertTrue(reopened.matches.isEmpty)
    }

    func testSecondMealPriceViewUsesTheFirstMealsReviewedPack() async throws {
        let wrapID = UUID(), cheeseID = UUID()
        let shop = ShoppingLedger(title: "Market")
        let shelfDate = Date(timeIntervalSince1970: 1_700_000_000)
        let wrap = MealIngredient(name: "Wrap", quantity: q(1))
        let first = MealTemplate(title: "First", ingredients: [wrap, .init(name: "Cheese", quantity: q(1))])
        let second = MealTemplate(title: "Second", ingredients: [wrap, .init(name: "Cheese", quantity: q(1))])
        let stock = input(recipe: first, food: wrapID)
        let origin = stock.basis.originID
        let access = DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "a", shopID: shop.id, assignedShopperID: "a",
            canPlan: true, canReadBudget: true, hasPaidTools: false, roleRevision: 0, verifiedAt: shelfDate, validUntil: shelfDate.addingTimeInterval(60))
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        for meal in [first, second] {
            var idea = DinnerIdeaDraft(requestID: UUID(), catalogVersion: "reviewed", template: meal, createdAt: shelfDate)
            let pack = PackOffer(id: "slices", label: "Four slices", usableQuantity: q(4), price: Money(minorUnits: 400))
            idea.supplyEvidence = [DinnerIdeaFoodEvidence(ingredient: meal.ingredients[1], workspaceID: origin, shopID: shop.id,
                basisRevision: shop.basisRevision, foodID: cheeseID, pack: pack, source: "Shelf label", observedAt: shelfDate)]
            try workspace.dinnerPlanning.saveIdea(idea, access: access, at: shelfDate)
            try workspace.dinnerPlanning.accept(AcceptedDinner(id: UUID(), template: meal, acceptedAt: shelfDate, sourceIdeaID: idea.id),
                                               access: access, at: shelfDate)
        }
        let read = TonightMealModel.Input(workspace: workspace, ledgerRevision: 8, basis: stock.basis,
            foods: stock.foods, freeLots: stock.freeLots, unresolvedFoods: [], sources: [])
        let model = TonightMealModel(batch: .init(originID: origin, lotID: wrapID))
        await model.refresh(authorize: { true }, load: { read })
        for meal in [first, second] { try model.match(recipeID: meal.id, ingredientID: wrap.id, foodID: wrapID) }
        try model.showFollowingMeals(after: first.id)
        let card = try SecondMealPricesView(first: XCTUnwrap(model.reviews.first { $0.id == first.id }),
            second: XCTUnwrap(model.followingMeals.first { $0.id == second.id }), input: read,
            workspaceID: origin, ledgerRevision: 8, pairingRevision: model.pairingRevision)
        let estimate = try XCTUnwrap(card.estimate)
        XCTAssertTrue(estimate.complete)
        XCTAssertTrue(estimate.packages.isEmpty)
        XCTAssertEqual(estimate.subtotal, .zero)
        let view = VStack(alignment: .leading) { card }.padding().frame(width: 350)
            .foregroundStyle(.black).background(.white).environment(\.locale, Locale(identifier: "en_US"))
        let rendered = try XCTUnwrap(ImageRenderer(content: view).uiImage)
        let proof = XCTAttachment(image: rendered)
        proof.name = "Second meal covered by the first reviewed package"
        proof.lifetime = .keepAlways
        add(proof)
    }

    func testCalendarSummaryUsesChosenDinnerAndCountsAmbiguityWithoutPickingATitle() throws {
        let origin = UUID(), zone = TimeZone.gmt
        var shop = ShoppingLedger(basis: .init(timeZoneIdentifier: zone.identifier))
        let suggested = MealTemplate(title: "Recommended wraps", ingredients: [.init(name: "Wraps", quantity: q(2))])
        let chosen = MealTemplate(title: "Chosen soup", ingredients: [.init(name: "Beans", quantity: q(1))])
        let original = try shop.chooseMeal(chosen, on: now)
        var workspace = LedgerWorkspace(shops: [shop], mealTemplates: [suggested, chosen])
        func summary(at date: Date) throws -> TonightPlannedDinners {
            try TonightPlannedDinners.current(workspace: workspace, ledgerID: origin, journeys: [], now: date, zone: zone)
        }
        XCTAssertEqual(try summary(at: now), .init(count: 1, title: "Chosen soup"))
        XCTAssertEqual(try summary(at: now.addingTimeInterval(86_400)).count, 0)
        let other = try workspace.shops[0].chooseMeal(suggested, on: now)
        XCTAssertEqual(try summary(at: now), .init(count: 2, title: nil))
        try workspace.shops[0].removeMeal(occurrenceID: original)
        XCTAssertEqual(try summary(at: now), .init(count: 1, title: "Recommended wraps"))
        try workspace.shops[0].setMealHidden(occurrenceID: other, hidden: true)
        XCTAssertEqual(try summary(at: now).count, 0)
        try workspace.shops[0].setMealHidden(occurrenceID: other, hidden: false)
        let context = DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "adult", shopID: shop.id,
            assignedShopperID: "adult", canPlan: true, canReadBudget: false, hasPaidTools: false, roleRevision: 0,
            verifiedAt: now, validUntil: now.addingTimeInterval(60))
        let away = DinnerWeekNote(shopID: shop.id, day: try MealDay(date: now, timeZoneIdentifier: zone.identifier), kind: .away, text: "Eating away")
        try workspace.dinnerPlanning.recordWeekNote(away, access: context, at: now)
        XCTAssertEqual(try summary(at: now).count, 0)
    }

    func testHomeSummaryOnlyUsesReviewedFullyCoveredMealsAndCurrentPrivateEvidence() async throws {
        let food = UUID(), ingredient = MealIngredient(name: "Wraps", quantity: q(2))
        var recipe = MealTemplate(title: "Dinner wraps", ingredients: [ingredient])
        var equipment = MealEligibilityEvidence(); equipment.requiredAppliances = []
        recipe.eligibilityEvidence = equipment
        let model = TonightMealModel()
        let unreviewed = input(recipe: recipe, food: food)
        await model.refresh(authorize: { true }, load: { unreviewed })
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        XCTAssertTrue(model.homeScreenChoices.isEmpty)
        var kitchen = MealPreferenceSettings(); kitchen.availableAppliances = []
        let reviewed = input(recipe: recipe, food: food, profile: .init(settings: kitchen))
        await model.refresh(authorize: { true }, load: { reviewed })
        XCTAssertTrue(model.homeScreenChoices.isEmpty)
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        XCTAssertEqual(model.homeScreenChoices.map(\.recipe.title), ["Dinner wraps"])
        let origin = UUID()
        let basis = try TonightHomeBasis(ledger: origin, revision: reviewed.ledgerRevision, stock: reviewed.basis)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("widget")
        let home = AdultHomeSummaryStore(directory: root.appendingPathComponent("private"), widgetDirectory: { directory }, reload: { _ in })
        let identity = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let access = PantryDigestAccess(scope: .init(origin: reviewed.basis.originID, identity: identity), authorized: { true })
        try home.setEnabled(true, kind: .tonight, access: access, ledgerID: origin)
        home.refreshTonight(model, access: access, ledgerID: origin) { basis }
        let widget = try AdultFoodSummaryFile(directory: directory, kind: .tonight)
        let projection = try widget.read()
        let batchModel = TonightMealModel(batch: .init(originID: reviewed.basis.originID, lotID: food))
        await batchModel.refresh(authorize: { true }, load: { reviewed })
        home.refreshTonight(batchModel, access: access, ledgerID: origin) {
            XCTFail("A selected batch must not replace or clear the global Home Screen summary.")
            return basis
        }
        XCTAssertEqual(try widget.read(), projection)
        XCTAssertTrue(home.enabled(.tonight, scope: access.scope))
        XCTAssertEqual(projection.reviewedTitle, "Dinner wraps")
        XCTAssertTrue(home.permitsTonight(projection.route, access: access, basis: basis))
        let changed = try TonightHomeBasis(ledger: origin, revision: reviewed.ledgerRevision + 1, stock: reviewed.basis)
        XCTAssertFalse(home.permitsTonight(projection.route, access: access, basis: changed))
        let privateFile = root.appendingPathComponent("private/tonight.json")
        var previous = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: privateFile)) as? [String: Any])
        previous.removeValue(forKey: "includesPlannedDinners")
        try JSONSerialization.data(withJSONObject: previous).write(to: privateFile)
        XCTAssertFalse(home.includesPlannedDinners(scope: access.scope, ledgerID: origin))
        XCTAssertThrowsError(try home.update(.tonight, access: access, count: 1, reviewedTitle: "Private chosen dinner",
                                             plannedDinner: true, tonightBasis: basis))
        XCTAssertEqual(try widget.read(), projection)
        try home.setEnabled(true, kind: .tonight, access: access, ledgerID: origin)
        XCTAssertTrue(home.includesPlannedDinners(scope: access.scope, ledgerID: origin))
        XCTAssertFalse(home.includesPlannedDinners(scope: access.scope, ledgerID: UUID()))
        let admittedConsent = try XCTUnwrap(home.tonightConsentToken(scope: access.scope, ledger: origin))
        XCTAssertNil(home.tonightConsentToken(scope: access.scope, ledger: UUID()))
        try home.invalidateLedger(origin, forget: false)
        XCTAssertEqual(home.tonightConsentToken(scope: access.scope, ledger: origin), admittedConsent)
        XCTAssertTrue(home.enabled(.tonight, scope: access.scope))
        XCTAssertFalse(home.permitsTonight(projection.route, access: access, basis: basis))
        try home.invalidateLedger(origin, forget: true)
        XCTAssertFalse(home.enabled(.tonight, scope: access.scope))
        XCTAssertFalse(home.permitsTonight(projection.route, access: access, basis: basis))
        XCTAssertNil(home.tonightConsentToken(scope: access.scope, ledger: origin))
        try home.setEnabled(true, kind: .tonight, access: access, ledgerID: origin)
        let newConsent = try XCTUnwrap(home.tonightConsentToken(scope: access.scope, ledger: origin))
        XCTAssertNotEqual(newConsent, admittedConsent)
        var settings = kitchen; settings.exclusions = ["Wraps"]
        let restricted = input(recipe: recipe, food: food, profile: .init(settings: settings))
        await model.refresh(authorize: { true }, load: { restricted })
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        XCTAssertTrue(model.homeScreenChoices.isEmpty)
    }
    func testTwentyMinuteHomeSummaryRequiresReviewedDurationInsideTheStrictLimit() async throws {
        let food = UUID(), ingredient = MealIngredient(name: "Wraps", quantity: q(2))
        var kitchen = MealPreferenceSettings()
        kitchen.availableAppliances = []
        kitchen.timeLimit = .init(maximumMinutes: 20, strict: true)
        var equipment = MealEligibilityEvidence(); equipment.requiredAppliances = []
        let model = TonightMealModel()
        for duration: Int? in [nil, 25, 20] {
            var recipe = MealTemplate(title: "Dinner wraps", ingredients: [ingredient])
            recipe.eligibilityEvidence = equipment; recipe.leadTimeMinutes = duration
            let source = input(recipe: recipe, food: food, profile: .init(settings: kitchen))
            await model.refresh(authorize: { true }, load: { source })
            try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
            let review = try XCTUnwrap(model.reviews.first)
            switch duration {
            case nil:
                XCTAssertTrue(review.eligibility.unresolved.contains(.durationUnknown))
                XCTAssertTrue(model.homeScreenChoices.isEmpty)
            case 25:
                XCTAssertTrue(review.eligibility.blocked.contains(.durationAboveLimit))
                XCTAssertTrue(model.homeScreenChoices.isEmpty)
            default:
                XCTAssertEqual(model.homeScreenChoices.map(\.recipe.title), ["Dinner wraps"])
            }
        }
    }
    func testTwoReviewedFoodsWithUnknownCountsStayLinkedWithoutPromisingDinner() async throws {
        let eggs = UUID(), wheat = UUID(), white = UUID()
        let egg = MealIngredient(name: "huevo", quantity: q(1))
        let bread = ImportedRecipe.ingredientDraft("1 rebanada de pan integral")
        let recipe = MealTemplate(title: "Pan con huevo", ingredients: [egg, bread])
        let seed = input(recipe: recipe, food: eggs)
        let stock = TonightMealModel.Input(workspace: seed.workspace, ledgerRevision: 1, basis: seed.basis,
            foods: [.init(id: eggs, name: "Huevos", detail: ""), .init(id: wheat, name: "Pan integral", detail: ""),
                    .init(id: white, name: "Pan blanco", detail: "")],
            freeLots: [], unresolvedFoods: [eggs, wheat, white], sources: [])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        XCTAssertNil(model.matches[recipe.id]?[bread.id])
        try model.match(recipeID: recipe.id, ingredientID: egg.id, foodID: eggs)
        try model.match(recipeID: recipe.id, ingredientID: bread.id, foodID: wheat)
        let review = try XCTUnwrap(model.reviews.first)
        XCTAssertEqual(review.numericIngredients.map(\.foodID), [eggs, wheat])
        XCTAssertTrue(review.numericIngredients.allSatisfy { $0.hasUnresolvedStock && !$0.covered })
        XCTAssertTrue(review.numericIngredients.allSatisfy { TonightMealModel.missingQuantity($0) == nil })
        XCTAssertFalse(TonightMealModel.canChoose(review))
    }

    func testCookSoonSearchReadsOneOwnerAndKeepsReviewedAndImportedPinsSeparate() {
        let recipe = MealTemplate(title: "Rice bowl", ingredients: [
            MealIngredient(name: "Corn", quantity: q(1), originalWording: "Maíz")
        ])
        let source = TonightMealModel.Source(id: recipe.id.uuidString,
            recipe: ImportedRecipe(title: "Rice salad", ingredients: ["Maíz"]))
        let pins = [CookSoonPin(owner: "A", recipe: .reviewed(recipe.id)),
                    CookSoonPin(owner: "B", recipe: .imported(source.id))]
        var reads = 0
        func owner() -> String? { reads += 1; return "A" }
        let all = TonightMealModel.RecipeFilter(query: "maiz rice", pinnedOnly: false, pins: pins, owner: owner())
        XCTAssertTrue(all.matches(recipe))
        XCTAssertTrue(all.matches(source))
        XCTAssertEqual(reads, 0)
        let reviewed = TonightMealModel.RecipeFilter(query: "maiz rice", pinnedOnly: true, pins: pins, owner: owner())
        XCTAssertTrue(reviewed.matches(recipe))
        XCTAssertFalse(reviewed.matches(source))
        XCTAssertEqual(reads, 1)
        let imported = TonightMealModel.RecipeFilter(query: "", pinnedOnly: true, pins: pins, owner: "B")
        XCTAssertFalse(imported.matches(recipe))
        XCTAssertTrue(imported.matches(source))
        let locked = TonightMealModel.RecipeFilter(query: "", pinnedOnly: true, pins: pins, owner: nil)
        XCTAssertFalse(locked.matches(recipe))
        XCTAssertFalse(locked.matches(source))
        let noMatch = TonightMealModel.RecipeFilter(query: "pasta", pinnedOnly: true, pins: pins, owner: "A")
        XCTAssertFalse(noMatch.matches(recipe))
    }

    func testNoShopBrowseRequiresExplicitMatchAndAllowsKnownShortfallWithoutClaimingFullCoverage() async throws {
        let food = UUID(), ingredient = MealIngredient(name: "Wraps", quantity: q(4))
        let recipe = MealTemplate(title: "Dinner", ingredients: [ingredient]), model = TonightMealModel()
        let read = input(recipe: recipe, food: food)
        await model.refresh(authorize: { true }, load: { read })
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertEqual(model.recipeSections.needsReview.map(\.recipe), [recipe])
        XCTAssertTrue(read.workspace.shops.isEmpty)
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        let review = try XCTUnwrap(model.suggestions.first)
        XCTAssertEqual(review.ingredients.first?.coverage?.shortfall, try Rational(1))
        XCTAssertFalse(review.allIngredientsCovered)
        XCTAssertTrue(TonightMealModel.canChoose(review))
        XCTAssertTrue(try XCTUnwrap(model.input).workspace.shops.isEmpty, "Browsing and matching do not create a pickup")
        var differing = recipe; differing.revision += 1; differing.ingredients[0].quantity = q(2)
        var workspace = read.workspace
        let access = DinnerAccessContext(scope: .local(workspaceID: UUID()), actorID: "owner", shopID: UUID(),
            assignedShopperID: "owner", canPlan: true, canReadBudget: false, hasPaidTools: false,
            roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30))
        try workspace.dinnerPlanning.accept(.init(id: UUID(), template: differing, acceptedAt: now), access: access, at: now)
        let ambiguous = TonightMealModel.Input(workspace: workspace, ledgerRevision: 2, basis: read.basis,
            foods: read.foods, freeLots: read.freeLots, unresolvedFoods: [], sources: [])
        await model.refresh(authorize: { true }, load: { ambiguous })
        XCTAssertTrue(model.recipes.isEmpty, "Two different saved versions must not silently choose a winner")
        XCTAssertEqual(model.conflictingRecipes.count, 2)
        let accepted = try XCTUnwrap(model.conflictingRecipes.first { $0.acceptedAt != nil })
        try model.selectVersion(accepted)
        XCTAssertEqual(model.recipes, [differing])
        XCTAssertTrue(model.matches.isEmpty, "Selecting a version requires new pantry matches")
        XCTAssertEqual(model.input?.workspace.mealTemplates, [recipe], "Selecting a source is read-only")
        let unrelated = MealTemplate(title: "Another restored recipe", ingredients: [.init(name: "Rice", quantity: q(1))])
        workspace.mealTemplates.append(unrelated)
        let reviewedCopy = MealTemplate(title: differing.title, ingredients: differing.ingredients)
        XCTAssertThrowsError(try TonightMealModel.saveReviewedTemplate(reviewedCopy, editing: differing, in: &workspace))
        try TonightMealModel.saveReviewedTemplate(reviewedCopy, editing: differing, replacing: .saved(recipe), in: &workspace)
        XCTAssertEqual(workspace.mealTemplates, [reviewedCopy, unrelated, recipe])
        XCTAssertEqual(workspace.dinnerPlanning.acceptedDinners.first?.template, differing, "Reviewing a copy must retain the accepted original")
    }
    func testRepeatedMixedUnitShortfallUsesCoverageUnitAndUnknownIsNotZero() throws {
        let food = UUID()
        let grams = MealIngredient(name: "Rice", quantity: .init(amount: try Rational(500), unit: .gram, originalLiteral: "500"))
        let kilos = MealIngredient(name: "More rice", quantity: .init(amount: .one, unit: .kilogram, originalLiteral: "1"))
        let recipe = MealTemplate(title: "Rice dinner", ingredients: [grams, kilos])
        let lot = ConfirmedStockLot(id: food, foodID: food, name: "Rice",
            usable: .init(amount: .one, unit: .kilogram, originalLiteral: "1"), confirmedAt: now, source: .pantry)
        let review = try PantryMealMatcher.review(recipe: recipe, reviewedFoods: [grams.id: food, kilos.id: food],
            globallyFreeLots: [lot], unresolvedFoods: [], profile: nil)
        let row = try XCTUnwrap(review.ingredients.first { $0.id == kilos.id })
        let missing = try XCTUnwrap(TonightMealModel.missingQuantity(row))
        XCTAssertEqual(missing.unit, .gram)
        XCTAssertEqual(missing.amount, try Rational(500))
        XCTAssertEqual(try missing.converted(to: .kilogram), try Rational(1, 2))
        let unknown = try PantryMealMatcher.review(recipe: recipe, reviewedFoods: [grams.id: food, kilos.id: food],
            globallyFreeLots: [lot], unresolvedFoods: [food], profile: nil)
        XCTAssertTrue(unknown.ingredients.allSatisfy { TonightMealModel.missingQuantity($0) == nil })
        XCTAssertFalse(TonightMealModel.canChoose(unknown))
    }
    func testCountOrPreferenceChangeClearsReviewedMatchesBeforeNewSuggestion() async throws {
        let food = UUID(), ingredient = MealIngredient(name: "Wraps", quantity: q(2))
        let recipe = MealTemplate(title: "Dinner", ingredients: [ingredient]), model = TonightMealModel()
        let read = input(recipe: recipe, food: food)
        await model.refresh(authorize: { true }, load: { read })
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        await model.refresh(authorize: { true }, load: { read })
        XCTAssertEqual(model.suggestions.count, 1)
        let changed = input(recipe: recipe, food: food, revision: 2)
        await model.refresh(authorize: { true }, load: { changed })
        XCTAssertTrue(model.matches.isEmpty); XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertThrowsError(try model.assertCurrent(read, recipe: recipe, matches: [ingredient.id: food]))
        var settings = MealPreferenceSettings(); settings.exclusions = ["Wraps"]
        let restricted = input(recipe: recipe, food: food, revision: 2, profile: .init(settings: settings))
        await model.refresh(authorize: { true }, load: { restricted })
        XCTAssertFalse(try XCTUnwrap(model.reviews.first).eligibility.eligible)
    }
    func testReadRevocationDuringSuspensionRedactsRecipeAndFoodNames() async throws {
        let food = UUID(), recipe = MealTemplate(title: "Private dinner", ingredients: [.init(name: "Wraps", quantity: q(1))])
        let read = input(recipe: recipe, food: food), model = TonightMealModel()
        var authorized = true
        await model.refresh(authorize: { authorized }, load: { authorized = false; return read })
        XCTAssertNil(model.input); XCTAssertTrue(model.reviews.isEmpty); XCTAssertTrue(model.matches.isEmpty)

        let current = MealTemplate(title: "New workspace dinner", ingredients: [.init(name: "Rice", quantity: q(1))])
        let replacement = input(recipe: current, food: UUID())
        authorized = true
        await model.refresh(authorize: { authorized }, load: {
            authorized = false
            model.invalidate()
            await model.refresh(authorize: { true }, load: { replacement })
            return read
        })
        XCTAssertEqual(model.recipes, [current], "A late response from the previous workspace must leave the new workspace visible.")
    }
    func testProductDetailsAreNotBorrowedFromRecipeAndStaleFoodReviewFails() async throws {
        let food = UUID(), ingredient = MealIngredient(name: "Wraps", quantity: q(2))
        var recipe = MealTemplate(title: "Dinner", ingredients: [ingredient])
        var facts = MealEligibilityEvidence(); facts.reviewedIngredientDetails = ["Rice"]
        recipe.eligibilityEvidence = facts
        var settings = MealPreferenceSettings(); settings.exclusions = ["Milk"]
        let read = input(recipe: recipe, food: food, profile: .init(settings: settings)), model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { read })
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: food)
        XCTAssertTrue(try XCTUnwrap(model.reviews.first).eligibility.unresolved.contains(.ingredientsUnknown))
        try model.reviewFood(try XCTUnwrap(read.foods.first), evidence: facts, original: read)
        XCTAssertEqual(model.suggestions.count, 1)
        let changed = input(recipe: recipe, food: food, revision: 2, profile: read.workspace.dinnerPlanning.privateMealPreferences)
        await model.refresh(authorize: { true }, load: { changed })
        XCTAssertThrowsError(try model.reviewFood(try XCTUnwrap(read.foods.first), evidence: facts, original: read))
    }
    func testPersistedImportsRemainSourcesAndErasedSourceDisappearsAfterReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("recovery-v1.json"), registry = try RecoveryRegistry(url: url)
        let imported = ImportedRecipe(title: "Original saved recipe", yieldText: "serves some", ingredients: ["some wraps"])
        let record = try imported.archiveRecord(origin: "recipe-library-v1", savedAt: now)
        let envelope = try ArchiveCodec.make(records: [record], kind: .personalRecovery, origin: "recipe-library-v1", revision: "one")
        let review = try await registry.review(envelope)
        let commit = try await registry.apply(review, now: now)
        let sources = try await TonightRecipeLibrary.read(url: url, authorize: { true })
        XCTAssertEqual(sources.map(\.recipe), [imported])
        XCTAssertTrue(TonightMealModel.recipes(in: LedgerWorkspace()).isEmpty)
        try await registry.undoImport(insertedCopyIDs: commit.insertedCopyIDs)
        let after = try await TonightRecipeLibrary.read(url: url, authorize: { true })
        XCTAssertTrue(after.isEmpty)
        do { _ = try await TonightRecipeLibrary.read(url: url, authorize: { false }); XCTFail("Locked read") }
        catch { XCTAssertTrue(error is TonightMealModel.Failure) }
    }
    func testCanonicalNoShopSupplyRespectsOtherShopHoldAndUnknownRecount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let store = try ComparisonStore(url: directory.appendingPathComponent("pickup.sqlite"), inventoryEnabled: true)
        cleanup.track(store)
        let food = UUID()
        var journey = PickupJourney(id: UUID(), savedAt: now)
        journey.stockLots = [.init(id: food, foodID: food, name: "Wraps", usable: q(5), confirmedAt: now, source: .pantry)]
        journey.stockNeeds = [.init(id: UUID(), foodID: food, name: "Protected other dinner", amount: q(3), priority: .protected)]
        try PickupModel.validate(journey)
        _ = try await store.save(id: journey.id, title: "Other pickup", payload: JSONEncoder().encode(journey), savedAt: now)
        let mapping = try PantryLegacyMigration.map(originID: store.workspaceID,
            heads: try await store.list().map(PantryLegacyMigration.SourceHead.init), ledger: .unavailable, at: now)
        let package = try PantryMigrationPackage.build(mapping, migrationID: UUID(), sourceToken: await store.inventorySourceToken(),
            inventoryRevision: await store.inventoryState().revision, at: now)
        _ = try await store.beginInventoryMigration(package.plan)
        for chunk in package.chunks { _ = try await store.stageInventoryMigration(id: package.plan.migrationID, chunk: chunk) }
        _ = try await store.finishInventoryMigration(id: package.plan.migrationID, at: now)
        let repository = PantryRepository(store: store, authorize: { true }); cleanup.track(repository)
        let before = try await repository.load(at: now)
        let wrap = MealIngredient(name: "Wrap", quantity: q(1))
        let sauce = MealIngredient(name: "Sauce", quantity: q(1))
        let bigger = MealIngredient(name: "Wraps", quantity: q(2))
        let first = MealTemplate(title: "First wrap", ingredients: [wrap])
        let second = MealTemplate(title: "Tortilla with sauce", ingredients: [bigger, sauce])
        let library = LedgerWorkspace(mealTemplates: [first, second])
        let read = try TonightMealModel.input(workspace: library, ledgerRevision: 0,
            context: .init(snapshot: before, mapping: mapping, asOf: now), sources: [])
        XCTAssertEqual(read.freeLots.first?.usable, q(2))
        XCTAssertTrue(read.workspace.shops.isEmpty)
        let lot = try XCTUnwrap(before.lots.first)
        let model = TonightMealModel(batch: .init(originID: store.workspaceID, lotID: lot.id))
        await model.refresh(authorize: { true }, load: { read })
        XCTAssertEqual(model.selectedLot?.id, lot.id)
        try model.match(recipeID: first.id, ingredientID: wrap.id, foodID: food)
        try model.match(recipeID: second.id, ingredientID: bigger.id, foodID: food)
        XCTAssertEqual(model.suggestions.map(\.id), [second.id, first.id])
        try model.showFollowingMeals(after: first.id)
        let reviewedPair = model.pairingRevision
        await model.refresh(authorize: { true }, load: { read })
        XCTAssertEqual(model.pairingRevision, reviewedPair)
        model.clearPairing()
        XCTAssertNotEqual(model.pairingRevision, reviewedPair)
        try model.showFollowingMeals(after: first.id)
        let reopenedPair = model.pairingRevision
        let next = try XCTUnwrap(model.followingMeals.first)
        XCTAssertEqual(next.id, second.id)
        XCTAssertEqual(next.batchUse?.used.amount, .one)
        XCTAssertEqual(next.batchUse?.remaining.amount, .zero)
        XCTAssertEqual(next.ingredients.first?.coverage?.shortfall, .one)
        XCTAssertEqual(next.ingredients.last?.ingredient, sauce)
        XCTAssertEqual(model.input?.freeLots.first?.usable, q(2))
        var chosen: PantryMealMatcher.Review?
        let offered = try MealChoiceSource.tonight(model, ledgerID: store.workspaceID, following: true, authorized: { true }) { chosen = $0 }
        XCTAssertEqual(offered.options.map(\.id), [second.id])
        XCTAssertThrowsError(try offered.select(first.id))
        try offered.select(second.id)
        XCTAssertEqual(chosen, next)
        let unchanged = try await repository.load(at: now)
        XCTAssertEqual(unchanged.state.revision, before.state.revision)
        XCTAssertEqual(unchanged.reservations, before.reservations)
        let wrong = TonightMealModel(batch: .init(originID: UUID(), lotID: lot.id))
        await wrong.refresh(authorize: { true }, load: { read })
        XCTAssertNil(wrong.selectedLot)
        XCTAssertTrue(wrong.suggestions.isEmpty)
        _ = try await repository.apply(.init(id: UUID(), originID: store.workspaceID, lotID: lot.id, eventID: UUID(),
            expectedRevision: lot.revision, occurredAt: now, change: .count(.unknown, observationID: UUID())),
            reviewedInventoryRevision: before.state.revision, at: now)
        let after = try await repository.load(at: now)
        let changed = try TonightMealModel.input(workspace: library, ledgerRevision: 0,
            context: .init(snapshot: after, mapping: mapping, asOf: now), sources: [])
        await model.refresh(authorize: { true }, load: { changed })
        XCTAssertNotEqual(model.pairingRevision, reopenedPair)
        XCTAssertFalse(offered.isCurrent())
        XCTAssertThrowsError(try offered.select(second.id))
        XCTAssertNil(model.firstRecipeID)
        XCTAssertTrue(model.followingMeals.isEmpty)
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertTrue(changed.freeLots.isEmpty); XCTAssertTrue(changed.unresolvedFoods.contains(food))
    }
}

extension TonightMealModelTests {
    private func freshPantry(_ rows: [(String, Quantity)], workspace: LedgerWorkspace = LedgerWorkspace(),
                             useFirst: Set<Int> = []) -> TonightMealModel.Input {
        var foods: [TonightMealModel.Food] = []
        var lots: [ConfirmedStockLot] = []
        for (i, row) in rows.enumerated() {
            let id = UUID()
            foods.append(.init(id: id, name: row.0, detail: "", productUnit: row.1.unit))
            lots.append(.init(id: UUID(), foodID: id, name: row.0, usable: row.1, confirmedAt: now, useFirst: useFirst.contains(i)))
        }
        return .init(workspace: workspace, ledgerRevision: 1,
            basis: .init(originID: UUID(), inventoryRevision: 1, sourceHeads: []),
            foods: foods, freeLots: lots, unresolvedFoods: [], sources: [])
    }

    func testSkilletUsesOnlyReviewedPublicVocabularyAndConfirmedStock() async throws {
        let recipe = try XCTUnwrap(DinnerPatternCatalog.patterns.first { DinnerPatternCatalog.publicCode(for: $0) == "d04" })
        XCTAssertEqual(DinnerPatternCatalog.publicDishes.count, 29)
        XCTAssertEqual(DinnerPatternCatalog.publicDishes["d04"], ["ground_beef", "peas", "corn"])
        XCTAssertEqual(recipe.ingredients.map { $0.quantity?.unit }, [.ounce, .cup, .cup])
        XCTAssertEqual(recipe.ingredients.map { $0.quantity?.amount }, [try Rational(8), try Rational(1, 2), try Rational(1, 2)])
        XCTAssertTrue(recipe.recipeSteps?.contains { $0.instruction.contains("160") && $0.instruction.contains("71.1") } == true)
        for labels in [["Ground beef", "Frozen peas", "Canned corn"],
                       ["Carne molida de res", "CHICHAROS CONGELADOS", "Elote en lata"],
                       ["Ground beef", "Peas", "Corn"]] {
            let pantry = freshPantry(labels.map { ($0, q(1)) })
            let model = TonightMealModel()
            await model.refresh(authorize: { true }, load: { pantry })
            let first = try XCTUnwrap(model.discoveryIdeas.first)
            XCTAssertEqual(first.id, recipe.id)
            XCTAssertEqual(first.candidateNames, labels)
            XCTAssertEqual(first.readiness, .needsReview)
            XCTAssertEqual(model.publicTokens(for: first), ["ground_beef", "peas", "corn"])
            XCTAssertTrue(model.matches.isEmpty)
            XCTAssertTrue(model.recommendedPantryIdeas.isEmpty)
            XCTAssertFalse(first.review.hasConfirmedPantryFood)
            XCTAssertThrowsError(try model.confirmSuggestions([recipe.ingredients[0].id: pantry.foods[0].id], for: recipe))
            XCTAssertTrue(model.matches.isEmpty)
            try model.declineSuggestion(for: recipe.ingredients[0], in: recipe)
            let declined = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(declined.suggestedMatchCount, 2)
            XCTAssertFalse(model.publicTokens(for: declined).contains("ground_beef"))
            XCTAssertEqual(model.input, pantry)
            await model.refresh(authorize: { false }, load: { pantry })
            XCTAssertTrue(model.discoveryIdeas.isEmpty)
            XCTAssertTrue(model.publicTokens(for: first).isEmpty)
        }
    }

    func testWholeKitchenRechecksTheSameDishAfterUseReservationEmptyAndRestock() async throws {
        let original = freshPantry([("Ground beef", q(1)), ("Frozen peas", q(1)), ("Canned corn", q(1))])
        let model = TonightMealModel()
        let beef = original.foods[0].id
        let all = Set(original.foods.map(\.id))
        func snapshot(_ revision: Int64, used: Set<UUID> = [], held: Set<UUID> = []) -> TonightMealModel.Input {
            .init(workspace: original.workspace, ledgerRevision: revision,
                  basis: .init(originID: original.basis.originID, inventoryRevision: revision, sourceHeads: []),
                  foods: original.foods,
                  freeLots: original.freeLots.filter { !used.contains($0.foodID) && !held.contains($0.foodID) },
                  unresolvedFoods: [], sources: [], reservedFoods: held, confirmedZeroFoods: used)
        }
        await model.refresh(authorize: { true }, load: { original })
        let full = try XCTUnwrap(model.discoveryIdeas.first)
        XCTAssertEqual(DinnerPatternCatalog.publicCode(for: full.review.recipe), "d04")
        XCTAssertEqual(full.candidateNames, original.foods.map(\.name))
        for changed in [snapshot(2, held: [beef]), snapshot(3, used: [beef])] {
            await model.refresh(authorize: { true }, load: { changed })
            let partial = try XCTUnwrap(model.discoveryIdeas.first { $0.id == full.id })
            XCTAssertEqual(partial.candidateNames, ["Frozen peas", "Canned corn"])
            XCTAssertNotEqual(partial.readiness, .ready)
            XCTAssertFalse(model.canPlanFromPantry(partial.review))
            XCTAssertFalse(model.publicTokens(for: partial).contains("ground_beef"))
            XCTAssertTrue(model.publicTokens(for: full).isEmpty)
        }
        await model.refresh(authorize: { true }, load: { snapshot(4, used: all) })
        XCTAssertTrue(model.discoveryIdeas.isEmpty)
        XCTAssertTrue(model.pantryIdeas.contains { $0.id == full.id }, "The cookbook must remain available.")
        await model.refresh(authorize: { true }, load: { snapshot(5) })
        let restocked = try XCTUnwrap(model.discoveryIdeas.first)
        XCTAssertEqual(restocked.id, full.id)
        XCTAssertEqual(restocked.candidateNames, full.candidateNames)
        XCTAssertEqual(restocked.readiness, .needsReview)
        XCTAssertTrue(model.matches.isEmpty)
    }

    func testPortionPromptDoesNotInferPreparedFoodFromStorageOrUnits() {
        for (batch, ingredient) in [("Ground beef", "Raw ground beef"),
                                    ("Carne molida congelada", "Carne molida de res cruda"),
                                    ("Canned tomato sauce", "Tomato sauce"),
                                    ("Frozen peas", "Peas")] {
            XCTAssertEqual(mealPortionPrompt(batch: batch, ingredient: ingredient), pantryMealText("Check the form and amount"))
        }
        for (batch, ingredient) in [("Canned corn", "Corn kernels"), ("Elote en lata", "Granos de maíz"),
                                    ("Frijoles enlatados", "Frijoles cocidos")] {
            XCTAssertEqual(mealPortionPrompt(batch: batch, ingredient: ingredient), pantryMealText("Check the drained amount"))
        }
    }

    func testSingleRecipePortionShowsItsOwnFractionalGapWithoutCombiningBatchesOrCreditingStock() async throws {
        let recipe = DinnerPatternCatalog.patterns[3], corn = recipe.ingredients[2]
        let half = try XCTUnwrap(corn.quantity)
        let quarter = Quantity(amount: try Rational(1, 4), unit: .cup, originalLiteral: "1/4")
        let can = Quantity(amount: try Rational(15), unit: .ounce, originalLiteral: "15")
        let pantry = freshPantry([("Canned corn", can)])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        let before = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
        let gap = try XCTUnwrap(recipePortionShortfall(required: half, measurements: [quarter]))
        XCTAssertEqual(gap, quarter)
        XCTAssertEqual(mealBatchQuantity(quarter), cookingQuantity(quarter))
        XCTAssertTrue(mealBatchQuantity(quarter).contains("¼"))
        XCTAssertEqual(mealBatchQuantity(q(4)), ledgerQuantity(q(4)))
        XCTAssertEqual(mealBatchQuantity(can), ledgerQuantity(can))
        XCTAssertNil(recipePortionShortfall(required: half, measurements: [quarter, quarter]))
        XCTAssertNil(recipePortionShortfall(required: half, measurements: []))
        XCTAssertNil(recipePortionShortfall(required: half, measurements: [can]))
        XCTAssertNil(recipePortionShortfall(required: half, measurements: [half]))
        XCTAssertNil(recipePortionShortfall(required: quarter, measurements: [half]))
        XCTAssertNil(recipePortionShortfall(required: nil, measurements: [quarter]))
        XCTAssertNil(recipePortionShortfall(required: half, measurements: [
            .init(amount: .zero, unit: .cup, originalLiteral: "0")
        ]))
        XCTAssertEqual(model.input, pantry)
        XCTAssertEqual(model.discoveryIdeas.first { $0.id == recipe.id }, before)
        XCTAssertTrue(before.missingIngredients.isEmpty)
        XCTAssertFalse(before.review.hasConfirmedPantryFood)
        XCTAssertTrue(model.matches.isEmpty)
    }

    func testSpentOrHeldCookedRiceCannotHideAReviewableRiceBatch() async throws {
        let recipe = DinnerPatternCatalog.patterns[0], rice = recipe.ingredients[0]
        let amount = try XCTUnwrap(rice.quantity)
        let stock = freshPantry([("Cooked rice", amount), ("Rice", amount)])
        let exact = stock.foods[0], generic = stock.foods[1]
        let origin = stock.basis.originID
        let focus = TonightMealModel.Batch(originID: origin, lotID: stock.freeLots[1].id)
        for batch in [nil, focus] {
            let model = TonightMealModel(batch: batch)
            for held in [false, true] {
                let input = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
                    foods: stock.foods, freeLots: [stock.freeLots[1]], unresolvedFoods: [], sources: [],
                    reservedFoods: held ? [exact.id] : [], confirmedZeroFoods: [exact.id])
                await model.refresh(authorize: { true }, load: { input })
                let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
                XCTAssertEqual(idea.candidateNames, ["Rice"])
                XCTAssertTrue(model.candidateFoods(for: rice, in: recipe).contains(generic))
                XCTAssertFalse(model.suggestedFoods(for: rice, in: recipe).contains(generic))
                XCTAssertThrowsError(try model.confirmSuggestions([rice.id: generic.id], for: recipe))
                XCTAssertEqual(idea.readiness, .needsReview)
                XCTAssertFalse(idea.review.hasConfirmedPantryFood)
                XCTAssertTrue(idea.missingIngredients.isEmpty)
                XCTAssertNil(idea.review.batchUse)
            }
            let unknown = InventoryLot(id: focus.lotID, foodID: generic.id, name: generic.name,
                source: .manual(originID: origin, sourceID: UUID()), revision: 1, location: .cupboard, unit: .cup,
                count: .unknown, observationID: UUID(), confirmedAt: now, updatedAt: now)
            let uncounted = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
                foods: stock.foods, freeLots: [], unresolvedFoods: [generic.id], sources: [],
                confirmedZeroFoods: [exact.id], reviewLots: [unknown])
            await model.refresh(authorize: { true }, load: { uncounted })
            let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(model.portionLots(for: rice, in: idea), [unknown])
            XCTAssertFalse(idea.review.hasConfirmedPantryFood)
            XCTAssertTrue(idea.missingIngredients.isEmpty)
        }
    }

    func testDepletedMemoryOffersASeparatePeaProductForReviewAndRespectsRemainingFreeStock() async throws {
        let recipe = DinnerPatternCatalog.patterns[1], peas = recipe.ingredients[2]
        let amount = try XCTUnwrap(peas.quantity)
        let owner = String(repeating: "b", count: 64)
        for label in ["Peas", "My garden bag"] {
            var stock = freshPantry([(label, amount), (label, amount)])
            stock.feedbackOwner = owner
            let remembered = stock.foods[0], replacement = stock.foods[1]
            let origin = stock.basis.originID
            let first = TonightMealModel()
            await first.refresh(authorize: { true }, load: { stock })
            try first.match(recipeID: recipe.id, ingredientID: peas.id, foodID: remembered.id)
            let memory = try XCTUnwrap(first.rememberedCandidate(recipe: recipe, ingredient: peas))
            let focus = TonightMealModel.Batch(originID: origin, lotID: stock.freeLots[1].id)
            let unknown = InventoryLot(id: focus.lotID, foodID: replacement.id, name: replacement.name,
                source: .manual(originID: origin, sourceID: UUID()), revision: 1, location: .freezer, unit: .cup,
                count: .unknown, observationID: UUID(), confirmedAt: now, updatedAt: now)
            for batch in [nil, focus] {
                let model = TonightMealModel(batch: batch)
                for held in [false, true] {
                    for measured in [false, true] {
                        let input = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 2, basis: stock.basis,
                            foods: stock.foods, freeLots: measured ? [stock.freeLots[1]] : [],
                            unresolvedFoods: measured ? [] : [replacement.id], sources: [],
                            reservedFoods: held ? [remembered.id] : [], confirmedZeroFoods: [remembered.id],
                            feedbackOwner: owner, rememberedProducts: [memory], reviewLots: measured ? [] : [unknown])
                        await model.refresh(authorize: { true }, load: { input })
                        let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
                        XCTAssertNil(model.matches[recipe.id]?[peas.id])
                        XCTAssertTrue(model.candidateFoods(for: peas, in: recipe).contains(replacement))
                        XCTAssertFalse(idea.review.hasConfirmedPantryFood)
                        XCTAssertTrue(idea.missingIngredients.isEmpty)
                        XCTAssertNil(idea.review.batchUse)
                        XCTAssertEqual(idea.readiness, .needsReview)
                        XCTAssertEqual(model.input?.rememberedProducts, [memory])
                        if label == "My garden bag" {
                            XCTAssertTrue(model.suggestedFoods(for: peas, in: recipe).isEmpty)
                            XCTAssertThrowsError(try model.confirmSuggestions([peas.id: replacement.id], for: recipe))
                            XCTAssertTrue(model.publicTokens(for: idea).isEmpty)
                        }
                    }
                }
                // Partial holds leave the canonical free remainder intact. An
                // explicit focus on B must still allow review without claiming B.
                let remainder = Quantity(amount: try Rational(1, 4), unit: .cup, originalLiteral: "1/4")
                let partlyHeld = ConfirmedStockLot(id: stock.freeLots[0].id, foodID: remembered.id, name: label,
                                                  usable: remainder, confirmedAt: now)
                let partial = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 3, basis: stock.basis,
                    foods: stock.foods, freeLots: [partlyHeld, stock.freeLots[1]], unresolvedFoods: [], sources: [],
                    reservedFoods: [remembered.id], feedbackOwner: owner, rememberedProducts: [memory])
                await model.refresh(authorize: { true }, load: { partial })
                let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
                if batch == nil {
                    XCTAssertEqual(model.matches[recipe.id]?[peas.id], remembered.id)
                    XCTAssertEqual(idea.review.ingredients.first { $0.id == peas.id }?.coverage?.allocated, remainder.amount)
                } else {
                    XCTAssertNil(model.matches[recipe.id]?[peas.id])
                    XCTAssertNil(idea.review.batchUse)
                    XCTAssertFalse(idea.review.hasConfirmedPantryFood)
                }
                if label == "My garden bag" {
                    var otherOwner = partial
                    otherOwner.feedbackOwner = String(repeating: "c", count: 64)
                    await model.refresh(authorize: { true }, load: { otherOwner })
                    XCTAssertTrue(model.candidateFoods(for: peas, in: recipe).isEmpty)
                    XCTAssertFalse(model.discoveryIdeas.contains { $0.id == recipe.id })
                }
            }
        }
    }

    func testFocusedUnknownBatchesStayDistinctAndBecomeUnavailableAfterRefresh() async throws {
        let foods = ["Ground beef", "Frozen peas", "Canned corn", "Frozen corn"]
        let stock = freshPantry(foods.map { ($0, q(1)) })
        let origin = stock.basis.originID
        let places: [InventoryLocation] = [.fridge, .freezer, .cupboard, .freezer]
        let lots = stock.foods.enumerated().map { index, food in
            InventoryLot(id: UUID(), foodID: food.id, name: food.name, source: .manual(originID: origin, sourceID: UUID()),
                         revision: 1, location: places[index], unit: .count, count: .unknown,
                         observationID: UUID(), confirmedAt: now, updatedAt: now)
        }
        let pantry = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
            foods: stock.foods, freeLots: [], unresolvedFoods: Set(stock.foods.map(\.id)), sources: [], reviewLots: lots)
        for focus in [nil, lots[2].id, lots[3].id] {
            let batch = focus.map { TonightMealModel.Batch(originID: origin, lotID: $0) }
            let model = TonightMealModel(batch: batch)
            await model.refresh(authorize: { true }, load: { pantry })
            let idea = try XCTUnwrap(model.discoveryIdeas.first)
            XCTAssertEqual(DinnerPatternCatalog.publicCode(for: idea.review.recipe), "d04")
            XCTAssertEqual(idea.readiness, .needsReview)
            XCTAssertTrue(idea.missingIngredients.isEmpty)
            XCTAssertTrue(model.publicTokens(for: idea).isEmpty)
            let corn = idea.review.recipe.ingredients[2]
            XCTAssertEqual(idea.evidenceByIngredient[corn.id], .ambiguous)
            let expected = lots.suffix(2).filter { focus == nil || focus == $0.id }
            XCTAssertEqual(model.portionLots(for: corn, in: idea), Array(expected))
            XCTAssertTrue(model.matches.isEmpty)
            let held = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
                foods: stock.foods, freeLots: [], unresolvedFoods: [], sources: [], reservedFoods: Set(stock.foods.map(\.id)),
                confirmedZeroFoods: Set(stock.foods.map(\.id)))
            await model.refresh(authorize: { true }, load: { held })
            XCTAssertTrue(model.discoveryIdeas.isEmpty)
            XCTAssertTrue(model.portionLots(for: corn, in: idea).isEmpty)
        }
    }

    func testFocusedCornCanBeRecheckedAfterSkipOrAbsenceWithoutSilentlyCreditingStock() async throws {
        let recipe = DinnerPatternCatalog.patterns[3], corn = recipe.ingredients[2]
        let pantry = freshPantry([("Ground beef", q(1)), ("Frozen peas", q(1)), ("Canned corn", q(1))])
        let batch = TonightMealModel.Batch(originID: pantry.basis.originID, lotID: pantry.freeLots[2].id)
        let model = TonightMealModel(batch: batch)
        await model.refresh(authorize: { true }, load: { pantry })
        for absent in [true, false] {
            XCTAssertTrue(model.discoveryIdeas.contains { $0.id == recipe.id })
            if absent {
                try model.confirmAbsent(recipeID: recipe.id, ingredientID: corn.id)
            } else {
                try model.declineSuggestion(for: corn, in: recipe)
            }
            XCTAssertEqual(model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: corn.id), absent)
            XCTAssertFalse(model.pantryIdeas.contains { $0.id == recipe.id })
            XCTAssertFalse(model.discoveryIdeas.contains { $0.id == recipe.id })
            let undo = try XCTUnwrap(model.declinedBatchLines[recipe.id])
            XCTAssertEqual(undo.ingredient, corn)
            XCTAssertEqual(undo.batch, batch)
            await model.refresh(authorize: { true }, load: { pantry })
            XCTAssertEqual(model.declinedBatchLines[recipe.id], undo)
            try model.reopenBatchLine(undo)
            XCTAssertNil(model.declinedBatchLines[recipe.id])
            XCTAssertFalse(model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: corn.id))
            XCTAssertEqual(model.candidateFoods(for: corn, in: recipe).map(\.id), [pantry.foods[2].id])
            let restored = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(restored.readiness, .needsReview)
            XCTAssertNil(restored.review.batchUse)
            XCTAssertFalse(model.canPlanFromPantry(restored.review))
            XCTAssertFalse(restored.review.hasConfirmedPantryFood)
            XCTAssertNil(model.matches[recipe.id]?[corn.id])
            XCTAssertEqual(model.input, pantry)
            XCTAssertThrowsError(try model.reopenBatchLine(undo))
        }
        try model.declineSuggestion(for: corn, in: recipe)
        let old = try XCTUnwrap(model.declinedBatchLines[recipe.id])
        await model.refresh(authorize: { false }, load: { pantry })
        XCTAssertTrue(model.declinedBatchLines.isEmpty)
        XCTAssertThrowsError(try model.reopenBatchLine(old))
    }

    func testFocusedCannedCornCanRecoverAfterChoosingFrozenCornWithoutCreditingEitherBatch() async throws {
        let recipe = DinnerPatternCatalog.patterns[3], corn = recipe.ingredients[2]
        let amount = try XCTUnwrap(corn.quantity)
        let pantry = freshPantry([("Canned corn", amount), ("Frozen corn", amount), ("Sweet corn", amount)])
        let batch = TonightMealModel.Batch(originID: pantry.basis.originID, lotID: pantry.freeLots[0].id)
        let model = TonightMealModel(batch: batch)
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertTrue(model.discoveryIdeas.contains { $0.id == recipe.id })
        try model.match(recipeID: recipe.id, ingredientID: corn.id, foodID: pantry.foods[1].id)
        XCTAssertFalse(model.pantryIdeas.contains { $0.id == recipe.id })
        let first = try XCTUnwrap(model.declinedBatchLines[recipe.id])
        XCTAssertEqual(first.alternative, pantry.foods[1])
        XCTAssertEqual(first.batch, batch)
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertEqual(model.declinedBatchLines[recipe.id], first)
        XCTAssertEqual(model.matches[recipe.id]?[corn.id], pantry.foods[1].id)
        // The old recovery action must not remove a later selection.
        try model.match(recipeID: recipe.id, ingredientID: corn.id, foodID: pantry.foods[2].id)
        XCTAssertThrowsError(try model.reopenBatchLine(first))
        XCTAssertEqual(model.matches[recipe.id]?[corn.id], pantry.foods[2].id)
        let latest = try XCTUnwrap(model.declinedBatchLines[recipe.id])
        XCTAssertEqual(latest.alternative, pantry.foods[2])
        try model.reopenBatchLine(latest)
        XCTAssertNil(model.declinedBatchLines[recipe.id])
        XCTAssertNil(model.matches[recipe.id]?[corn.id])
        let restored = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
        XCTAssertEqual(restored.readiness, .needsReview)
        XCTAssertNil(restored.review.batchUse)
        XCTAssertFalse(restored.review.hasConfirmedPantryFood)
        XCTAssertFalse(model.canPlanFromPantry(restored.review))
        XCTAssertEqual(restored.evidenceByIngredient[corn.id], .ambiguous)
        XCTAssertEqual(model.input, pantry)
        XCTAssertThrowsError(try model.reopenBatchLine(latest))
    }

    func testFocusedUncountedLotCannotBorrowSiblingCoverageOrPlanningPermission() async throws {
        let recipe = DinnerPatternCatalog.patterns[0]
        let original = freshPantry(try recipe.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) })
        let food = original.foods[0], origin = original.basis.originID
        let unknown = InventoryLot(id: UUID(), foodID: food.id, name: food.name,
            source: .manual(originID: origin, sourceID: UUID()), revision: 1, location: .fridge, unit: .cup, count: .unknown,
            observationID: UUID(), confirmedAt: now, updatedAt: now)
        let links = Dictionary(uniqueKeysWithValues: zip(recipe.ingredients.map(\.id), original.foods.map(\.id)))
        var pantry = original
        pantry.reviewLots = [unknown]
        pantry.partiallyUncountedFoods = [food.id]
        let measured = original.freeLots[0]
        for focus in [nil, unknown.id, measured.id] {
            let model = TonightMealModel(batch: focus.map { .init(originID: origin, lotID: $0) })
            await model.refresh(authorize: { true }, load: { pantry })
            try model.confirmSuggestions(links, for: recipe)
            try model.confirmEquipment(for: recipe)
            let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
            if focus == unknown.id {
                let line = recipe.ingredients[0]
                XCTAssertEqual(idea.readiness, .needsReview)
                XCTAssertEqual(idea.uncertainIngredients.map(\.id), [line.id])
                XCTAssertTrue(idea.missingIngredients.isEmpty)
                XCTAssertFalse(idea.review.measuredIngredientsCovered)
                XCTAssertNil(idea.review.batchUse)
                XCTAssertFalse(model.canPlanFromPantry(idea.review))
                XCTAssertEqual(model.portionLots(for: line, in: idea), [unknown])
                XCTAssertEqual(model.recountLots(for: food.id, in: [unknown]), [unknown])
                XCTAssertEqual(idea.evidenceByIngredient[line.id],
                               .food(id: food.id, name: food.name, reserved: false, availability: .unknown))
            } else {
                XCTAssertEqual(idea.readiness, .ready)
                XCTAssertTrue(model.canPlanFromPantry(idea.review))
                if focus == measured.id {
                    XCTAssertEqual(idea.review.batchUse?.lotID, measured.id)
                    XCTAssertTrue(model.recountLots(for: food.id, in: [unknown]).isEmpty)
                }
            }
        }
        // A fully held, removed or confirmed-zero selected lot cannot borrow its
        // sibling's name or free amount to remain in the focused results.
        let model = TonightMealModel(batch: .init(originID: origin, lotID: unknown.id))
        for reserved in [false, true] {
            var unavailable = original
            if reserved { unavailable.reservedFoods = [food.id] }
            await model.refresh(authorize: { true }, load: { unavailable })
            XCTAssertTrue(model.discoveryIdeas.isEmpty)
            XCTAssertNil(model.selectedLot)
        }
        let frozen = ConfirmedStockLot(id: unknown.id, foodID: food.id, name: food.name,
            usable: measured.usable, confirmedAt: now, source: .freezer)
        let cold = TonightMealModel.Input(workspace: original.workspace, ledgerRevision: 1, basis: original.basis,
            foods: original.foods, freeLots: original.freeLots + [frozen], unresolvedFoods: [], sources: [])
        await model.refresh(authorize: { true }, load: { cold })
        try model.confirmSuggestions(links, for: recipe)
        try model.confirmEquipment(for: recipe)
        let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
        XCTAssertEqual(idea.review.batchUse?.lotID, frozen.id)
        XCTAssertTrue(idea.needsThawCheck)
        XCTAssertEqual(idea.readiness, .needsReview)
    }

    func testPositiveDryRiceCannotCreditAZeroCookedRiceAliasOfTheSameFood() async throws {
        let recipe = DinnerPatternCatalog.patterns[0], rice = recipe.ingredients[0]
        let stock = freshPantry(try recipe.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) })
        let id = stock.foods[0].id
        let labels: Set<String> = ["Cooked rice", "Dry rice"]
        let mixed = TonightMealModel.Food(id: id, name: "Cooked rice / Dry rice", detail: "", recordedNames: labels)
        let dry = ConfirmedStockLot(id: UUID(), foodID: id, name: "Dry rice",
                                    usable: try XCTUnwrap(rice.quantity), confirmedAt: now)
        let pantry = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
            foods: [mixed] + Array(stock.foods.dropFirst()), freeLots: [dry] + Array(stock.freeLots.dropFirst()),
            unresolvedFoods: [], sources: [])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertEqual(model.candidateFoods(for: rice, in: recipe).map(\.id), [id])
        XCTAssertTrue(model.suggestedFoods(for: rice, in: recipe).isEmpty)
        XCTAssertFalse(model.canLinkGroupedFood(mixed, to: rice, in: recipe))
        let links = Dictionary(uniqueKeysWithValues: zip(recipe.ingredients.map(\.id), pantry.foods.map(\.id)))
        XCTAssertThrowsError(try model.confirmSuggestions(links, for: recipe))
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertThrowsError(try model.match(recipeID: recipe.id, ingredientID: rice.id, foodID: id))
        let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
        XCTAssertEqual(idea.evidenceByIngredient[rice.id], .ambiguous)
        XCTAssertEqual(idea.readiness, .needsReview)
        XCTAssertFalse(idea.review.hasConfirmedPantryFood)
        XCTAssertFalse(model.publicTokens(for: idea).contains("cooked_rice"))
        XCTAssertTrue(model.portionLots(for: rice, in: idea).isEmpty)
        let equivalent = TonightMealModel.Food(id: id, name: "Arroz cocido / Cooked rice", detail: "",
                                              recordedNames: ["Arroz cocido", "Cooked rice"])
        XCTAssertTrue(model.canLinkGroupedFood(equivalent, to: rice, in: recipe))
    }

    func testRestrictionsShowAnUnverifiedOverlapButNeverAnExcludedOrReadyDish() async throws {
        let recipe = DinnerPatternCatalog.patterns[3]
        var settings = MealPreferenceSettings()
        settings.exclusions = ["wheat"]
        var workspace = LedgerWorkspace()
        try workspace.dinnerPlanning.updateMealPreferences(settings, expectedRevision: nil)
        let stock = freshPantry([("Ground beef", q(1)), ("Canned corn", q(1)), ("Peas", q(1))], workspace: workspace)
        for focus in [nil, stock.freeLots[0].id] {
            let model = TonightMealModel(batch: focus.map { .init(originID: stock.basis.originID, lotID: $0) })
            await model.refresh(authorize: { true }, load: { stock })
            let idea = try XCTUnwrap(model.discoveryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(idea.readiness, .needsReview)
            XCTAssertEqual(idea.suggestedMatchCount, 3)
            XCTAssertEqual(pantryMealStatus(idea), pantryMealText("Check meal preferences"))
            XCTAssertTrue(idea.review.ingredients.isEmpty)
            XCTAssertTrue(model.publicTokens(for: idea).isEmpty)
            XCTAssertFalse(model.canPlanFromPantry(idea.review))
        }
        settings.exclusions = ["beef"]
        var blocked = LedgerWorkspace()
        try blocked.dinnerPlanning.updateMealPreferences(settings, expectedRevision: nil)
        let model = TonightMealModel()
        let excluded = freshPantry([("Ground beef", q(1))], workspace: blocked)
        await model.refresh(authorize: { true }, load: { excluded })
        XCTAssertFalse(model.pantryIdeas.contains { $0.id == recipe.id })
    }

    func testReviewNamesNeverMatchUnrelatedProductsOrExportPrivateWording() async throws {
        let labels = ["Corn syrup", "Corn chips", "Popcorn", "Cornmeal", "Chickpeas", "Split peas", "Beef broth",
                      "Ground turkey", "Cooked ground beef", "Dry beans", "Dry rice", "Sam’s corn, 3 cans", "peas\nprivate"]
        for name in labels { XCTAssertNil(DinnerPatternCatalog.publicToken(for: name)) }
        XCTAssertNil(DinnerPatternCatalog.publicToken(for: "Carne molida"))
        let model = TonightMealModel()
        let pantry = freshPantry(labels.map { ($0, q(1)) })
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertTrue(model.discoveryIdeas.isEmpty)
        let spanishBundle = try XCTUnwrap(Bundle(url: XCTUnwrap(Bundle.main.url(forResource: "es", withExtension: "lproj"))))
        let spanish = DinnerPatternCatalog.templates { spanishBundle.localizedString(forKey: $0, value: nil, table: "Dinners") }
        XCTAssertEqual(spanish.count, 39)
        XCTAssertEqual(spanish.map(\.id), DinnerPatternCatalog.patterns.map(\.id))
        for (index, recipe) in DinnerPatternCatalog.patterns.enumerated() {
            try spanish[index].validate()
            let share = try XCTUnwrap(DinnerPatternCatalog.shareCode(for: recipe))
            XCTAssertEqual(share, String(format: "d%02d", index + 1))
            if index >= 29 {
                XCTAssertNil(DinnerPatternCatalog.publicCode(for: recipe))
                XCTAssertNil(DinnerPatternCatalog.publicDishes[share])
                XCTAssertNotEqual(spanish[index].title, DinnerPatternCatalog.originalLanguagePatterns[index].title)
                XCTAssertFalse(spanish[index].recipeSteps?.isEmpty ?? true)
                continue
            }
            let code = try XCTUnwrap(DinnerPatternCatalog.publicCode(for: recipe))
            XCTAssertEqual(code, share)
            let tokens = try XCTUnwrap(DinnerPatternCatalog.publicDishes[code])
            XCTAssertEqual(tokens, spanish[index].ingredients.compactMap { DinnerPatternCatalog.publicToken(for: $0.name) })
            XCTAssertEqual(tokens, recipe.ingredients.compactMap { DinnerPatternCatalog.publicToken(for: $0.name) })
        }
    }

    func testPantrySuggestionKeepsReservationSeparateFromVerifiedAvailability() async throws {
        let ingredient = MealIngredient(name: "Tortillas", quantity: q(4))
        let recipe = MealTemplate(title: "Wraps", ingredients: [ingredient])
        let stock = freshPantry([(ingredient.name, q(2))], workspace: .init(mealTemplates: [recipe]))
        let food = stock.foods[0]
        let model = TonightMealModel()
        typealias Evidence = TonightMealModel.PantryMatchEvidence
        @MainActor func check(lots: [ConfirmedStockLot], unresolved: Bool = false, partial: Bool = false,
                   zero: Bool = false, expected: Evidence.Availability) async throws {
            let next = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
                foods: stock.foods, freeLots: lots, unresolvedFoods: unresolved ? [food.id] : [], sources: [],
                reservedFoods: [food.id], partiallyUncountedFoods: partial ? [food.id] : [],
                confirmedZeroFoods: zero ? [food.id] : [])
            await model.refresh(authorize: { true }, load: { next })
            let idea = try XCTUnwrap(model.pantryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(idea.evidenceByIngredient[ingredient.id],
                           .food(id: food.id, name: food.name, reserved: true, availability: expected))
            XCTAssertFalse(idea.hasKitchenLead)
            XCTAssertTrue(model.matches.isEmpty)
            XCTAssertEqual(model.input, next)
        }
        try await check(lots: [], zero: true, expected: .noneFree)
        try await check(lots: [], expected: .unknown)
        try await check(lots: stock.freeLots, expected: .measured(batches: [q(2)], partiallyUncounted: false))
        try await check(lots: stock.freeLots, partial: true, expected: .measured(batches: [q(2)], partiallyUncounted: true))
        try await check(lots: [], partial: true, expected: .unknown)
        try await check(lots: stock.freeLots, unresolved: true, expected: .unknown)
        await model.refresh(authorize: { false }, load: { stock })
        XCTAssertNil(model.input)
        XCTAssertTrue(model.pantryIdeas.isEmpty)
    }

    func testSameNamePantryCandidatesNeverShareAReservationOrBalance() async throws {
        let ingredient = MealIngredient(name: "Tortillas", quantity: q(4))
        let recipe = MealTemplate(title: "Wraps", ingredients: [ingredient])
        let stock = freshPantry([(ingredient.name, q(1)), (ingredient.name, q(3))],
                                workspace: .init(mealTemplates: [recipe]))
        let held = stock.foods[0], free = stock.foods[1]
        let input = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
            foods: stock.foods, freeLots: [stock.freeLots[1]], unresolvedFoods: [], sources: [],
            reservedFoods: [held.id], confirmedZeroFoods: [held.id])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { input })
        @MainActor func evidence() throws -> TonightMealModel.PantryMatchEvidence {
            try XCTUnwrap(model.pantryIdeas.first { $0.id == recipe.id }?.evidenceByIngredient[ingredient.id])
        }
        XCTAssertEqual(try evidence(), .ambiguous)
        XCTAssertThrowsError(try model.confirmSuggestions([ingredient.id: held.id], for: recipe))
        XCTAssertTrue(model.matches.isEmpty)
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: free.id)
        XCTAssertEqual(try evidence(), .food(id: free.id, name: free.name, reserved: false,
                                             availability: .measured(batches: [q(3)], partiallyUncounted: false)))
        try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: held.id)
        XCTAssertEqual(try evidence(), .food(id: held.id, name: held.name, reserved: true, availability: .noneFree))
        XCTAssertEqual(model.input, input)
    }

    func testFreshCatalogConfirmsExactFormsTogetherChecksEquipmentAndNeverUsesARecipeSlot() async throws {
        let recipe = DinnerPatternCatalog.patterns[0]
        let rows = Array(zip(["Arroz cocido", "Frijoles cocidos", "Granos de elote"], try recipe.ingredients.map { try XCTUnwrap($0.quantity) }))
        let pantry = freshPantry(rows + [("Dry rice", q(99)), ("Rice", q(99))])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertEqual(model.pantryIdeas.count, DinnerPatternCatalog.patterns.count)
        XCTAssertEqual(model.pantryIdeas.first?.id, recipe.id)
        XCTAssertTrue(model.savedRecipes.isEmpty)
        XCTAssertTrue(model.suggestions.isEmpty)
        XCTAssertFalse(model.pantryIdeas.contains { $0.readiness == .ready })
        XCTAssertTrue(model.matches.isEmpty)
        var links: [UUID:UUID] = [:]
        for (index, ingredient) in recipe.ingredients.enumerated() {
            let candidates = model.suggestedFoods(for: ingredient, in: recipe)
            XCTAssertEqual(candidates.map(\.id), [pantry.foods[index].id])
            links[ingredient.id] = candidates.first?.id
        }
        try model.confirmSuggestions(links, for: recipe)
        XCTAssertTrue(model.pantryIdeas.first?.review.allIngredientsCovered == true)
        XCTAssertEqual(model.pantryIdeas.first?.readiness, .needsReview)
        try model.confirmEquipment(for: recipe)
        XCTAssertEqual(model.pantryIdeas.first?.readiness, .ready)
        XCTAssertEqual(model.input?.workspace, pantry.workspace)
        XCTAssertTrue(model.isBundledRecipe(recipe))
        model.invalidate()
        XCTAssertTrue(model.pantryIdeas.isEmpty)
        XCTAssertFalse(model.isBundledRecipe(recipe))
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertTrue(model.requiresEquipmentCheck(for: recipe))
    }

    func testReviewedCornShortfallKeepsLinksForTheSameAdultOnlyWhilePantryStockIsUnchanged() async throws {
        var list = ShoppingLedger(title: "Shopping list")
        _ = try list.addManualLine(name: "Coffee", quantity: nil)
        try await checkCornHandoff(from: LedgerWorkspace(shops: [list], selectedShopID: list.id), revision: 1, to: list)
    }

    func testReviewedCornShortfallCreatesTheFirstListAndReopensItsOwnedReceipt() async throws {
        try await checkCornHandoff(from: LedgerWorkspace(), revision: 0, to: ShoppingLedger(title: "First shopping list"))
    }

    func testReviewedCornShortfallReopensAlternateListOnlyWhenOriginalSelectionIsPreserved() async throws {
        let active = ShoppingLedger(title: "A")
        let destination = ShoppingLedger(title: "B")
        let workspace = LedgerWorkspace(shops: [active, destination], selectedShopID: active.id)
        try await checkCornHandoff(from: workspace, revision: 1, to: destination)
    }

    private func checkCornHandoff(from original: LedgerWorkspace, revision: Int64, to list: ShoppingLedger) async throws {
        let adult = CapturePrivateIdentity(actorID: UUID(), subject: "cook", householdID: "home", memberID: "cook", role: "shopper")
        let ledgerID = UUID()
        var workspace = original
        let access = DinnerAccessContext(scope: .local(workspaceID: ledgerID), actorID: adult.actorID.uuidString,
            receiptOwner: adult.mealFeedbackOwner, shopID: list.id, assignedShopperID: adult.actorID.uuidString,
            canPlan: true, canReadBudget: false, hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30))
        let catalog = DinnerPatternCatalog.patterns
        let bowl = try XCTUnwrap(catalog.first { DinnerPatternCatalog.publicCode(for: $0) == "d01" })
        let corn = bowl.ingredients[2]
        let quarter = try Rational(1, 4)
        var rows = try bowl.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) }
        rows[2].1 = Quantity(amount: quarter, unit: .cup, originalLiteral: "1/4")
        let stock = freshPantry(rows)
        let pantry = TonightMealModel.Input(workspace: original, ledgerRevision: revision, basis: stock.basis,
            foods: stock.foods, freeLots: stock.freeLots, unresolvedFoods: [], sources: [], feedbackOwner: adult.mealFeedbackOwner)
        let links = Dictionary(uniqueKeysWithValues: zip(bowl.ingredients.map(\.id), pantry.foods.map(\.id)))
        @MainActor func reviewedModel() async throws -> TonightMealModel {
            let model = TonightMealModel()
            await model.refresh(authorize: { true }, load: { pantry })
            try model.confirmSuggestions(links, for: bowl)
            try model.confirmEquipment(for: bowl)
            return model
        }
        let model = try await reviewedModel()
        let idea = try XCTUnwrap(model.pantryIdeas.first { $0.id == bowl.id })
        XCTAssertEqual(idea.missingIngredients.map(\.id), [corn.id])
        let shortfall = DinnerShoppingShortfall(match: idea.review, basis: pantry.basis, reviewedIngredientIDs: [corn.id])
        let addition = try SavedDinnerReview(recipe: bowl, action: .groceries([corn.id]), workspace: workspace,
            access: access, phase: .draft, at: now, newList: original.shops.isEmpty ? list : nil, catalog: catalog, shortfall: shortfall)
        try addition.apply(to: &workspace, access: access, phase: .draft, at: now, catalog: catalog, pantryBasis: pantry.basis)
        workspace.listLayout.applyDepartmentMemory(to: workspace.shops, previous: original.shops)
        if revision == 0 {
            XCTAssertEqual(original, LedgerWorkspace())
            workspace.firstDinnerFeedbackOrigin = ledgerID
        }
        XCTAssertEqual(workspace.selectedShopID, original.selectedShopID ?? list.id)
        XCTAssertTrue(addition.isApplied(in: workspace))
        let receipt = try XCTUnwrap(workspace.shops.first { $0.id == list.id }?.revisions.last?.savedDinnerReceipt)
        XCTAssertEqual(receipt.id, addition.id)
        XCTAssertTrue(receipt.belongs(to: adult.actorID.uuidString, owner: adult.mealFeedbackOwner, workspaceID: ledgerID))
        XCTAssertEqual(addition.receipt.changes.map(\.id), [corn.id])
        XCTAssertEqual(addition.receipt.changes.first?.added?.amount, quarter)

        @MainActor func afterSave(_ ledger: LedgerWorkspace) -> TonightMealModel.Input {
            .init(workspace: ledger, ledgerRevision: revision + 1, basis: pantry.basis,
                foods: pantry.foods, freeLots: pantry.freeLots, unresolvedFoods: [], sources: [], feedbackOwner: adult.mealFeedbackOwner)
        }
        let saved = afterSave(workspace)
        await model.refresh(authorize: { true }, load: { saved })
        XCTAssertEqual(model.input, saved)
        XCTAssertEqual(model.matches[bowl.id], links)
        XCTAssertFalse(model.requiresEquipmentCheck(for: bowl))
        let reopened = try XCTUnwrap(model.pantryIdeas.first { $0.id == bowl.id })
        XCTAssertEqual(reopened.missingIngredients.map(\.id), [corn.id])
        XCTAssertEqual(reopened.missingIngredients.first?.confirmedShoppingShortfall?.amount, quarter)

        @MainActor func destination(_ reader: TonightMealModel, actor: CapturePrivateIdentity, ledger: UUID) -> UUID? {
            guard let current = reader.input?.workspace else { return nil }
            return reader.lastShortfallList(recipe: bowl, ingredient: corn.id, actor: actor, ledgerID: ledger, workspace: current)
        }
        XCTAssertEqual(destination(model, actor: adult, ledger: ledgerID), list.id)
        // A signed-in persona can have the same owner digest on a different installation.
        let foreign = CapturePrivateIdentity(actorID: UUID(), subject: adult.subject, householdID: adult.householdID,
            memberID: adult.memberID, role: adult.role)
        XCTAssertEqual(foreign.mealFeedbackOwner, adult.mealFeedbackOwner)
        XCTAssertNil(destination(model, actor: foreign, ledger: ledgerID))
        let otherAdult = CapturePrivateIdentity(actorID: adult.actorID, subject: "other", householdID: adult.householdID,
            memberID: "other", role: adult.role)
        XCTAssertNil(destination(model, actor: otherAdult, ledger: ledgerID))
        XCTAssertNil(destination(model, actor: adult, ledger: UUID()))
        XCTAssertEqual(destination(model, actor: adult, ledger: ledgerID), list.id)

        // The ingredient and summary actions should both signal a read, including
        // after relaunch when only the active list's persisted receipt is in scope.
        @MainActor func showsReceipt(_ reader: TonightMealModel, _ actor: CapturePrivateIdentity, _ ledger: UUID) -> Bool {
            reader.hasShortfallReceipt(recipe: bowl, ingredient: corn.id, actor: actor, ledgerID: ledger, workspace: workspace)
        }
        XCTAssertTrue(showsReceipt(model, adult, ledgerID))
        XCTAssertFalse(showsReceipt(model, foreign, ledgerID))
        XCTAssertFalse(showsReceipt(model, otherAdult, ledgerID))
        XCTAssertFalse(showsReceipt(model, adult, UUID()))
        let cold = TonightMealModel()
        await cold.refresh(authorize: { true }, load: { saved })
        XCTAssertEqual(showsReceipt(cold, adult, ledgerID), workspace.selectedShopID == list.id)
        XCTAssertFalse(showsReceipt(cold, foreign, ledgerID))
        XCTAssertFalse(showsReceipt(cold, adult, UUID()))
        XCTAssertFalse(cold.hasShortfallReceipt(recipe: bowl, ingredient: bowl.ingredients[0].id, actor: adult,
                                                 ledgerID: ledgerID, workspace: workspace))

        if let selected = original.selectedShopID, selected != list.id {
            let switched = try await reviewedModel()
            var redirected = workspace
            redirected.selectedShopID = list.id
            let changedSelection = afterSave(redirected)
            await switched.refresh(authorize: { true }, load: { changedSelection })
            XCTAssertEqual(switched.input, changedSelection)
            XCTAssertTrue(switched.matches.isEmpty)
            XCTAssertNil(destination(switched, actor: adult, ledger: ledgerID))
        }

        // The same grocery receipt must not carry the review across a simultaneous corn recount.
        let changed = try await reviewedModel()
        var lots = pantry.freeLots
        let prior = lots[2]
        lots[2] = ConfirmedStockLot(id: prior.id, foodID: prior.foodID, name: prior.name,
            usable: try XCTUnwrap(corn.quantity), confirmedAt: now.addingTimeInterval(1))
        let recounted = TonightMealModel.Input(workspace: workspace, ledgerRevision: saved.ledgerRevision,
            basis: .init(originID: pantry.basis.originID, inventoryRevision: pantry.basis.inventoryRevision + 1, sourceHeads: []),
            foods: pantry.foods, freeLots: lots, unresolvedFoods: [], sources: [], feedbackOwner: adult.mealFeedbackOwner)
        await changed.refresh(authorize: { true }, load: { recounted })
        XCTAssertEqual(changed.input, recounted)
        XCTAssertTrue(changed.matches.isEmpty)
        XCTAssertTrue(changed.requiresEquipmentCheck(for: bowl))
        let unreviewed = try XCTUnwrap(changed.pantryIdeas.first { $0.id == bowl.id })
        XCTAssertEqual(unreviewed.readiness, .needsReview)
        XCTAssertTrue(unreviewed.missingIngredients.isEmpty)

        // A later recount must also erase a destination already remembered on this visit.
        await model.refresh(authorize: { true }, load: { recounted })
        XCTAssertEqual(model.input, recounted)
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertNil(destination(model, actor: adult, ledger: ledgerID))
    }

    func testCatalogShortageSeparatesPartialConfirmedAbsenceUnknownAndAmbiguity() async throws {
        let recipe = DinnerPatternCatalog.patterns[1]
        let pea = recipe.ingredients[2], sauce = recipe.ingredients[1]
        var rows = try recipe.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) }
        rows[1].1 = Quantity(amount: try Rational(3, 4), unit: .cup, originalLiteral: "3/4")
        rows.append((pea.name, q(8)))
        var pantry = freshPantry(rows)
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        let foodIDs = pantry.foods.map(\.id)
        let allLinks = Dictionary(uniqueKeysWithValues: zip(recipe.ingredients.map(\.id), foodIDs))
        XCTAssertThrowsError(try model.confirmSuggestions(allLinks, for: recipe))
        XCTAssertTrue(model.matches.isEmpty, "An ambiguous group must not partially apply")
        try model.confirmSuggestions([recipe.ingredients[0].id: foodIDs[0], sauce.id: foodIDs[1]], for: recipe)
        try model.confirmEquipment(for: recipe)
        @MainActor func idea() throws -> TonightMealModel.PantryIdea { try XCTUnwrap(model.pantryIdeas.first { $0.id == recipe.id }) }
        XCTAssertEqual(try idea().uncertainIngredients.map(\.id), [pea.id])
        XCTAssertEqual(try idea().missingIngredients.map(\.id), [sauce.id])
        XCTAssertEqual(try XCTUnwrap(try idea().missingIngredients.first?.confirmedShoppingShortfall).amount, try Rational(1,4))
        try model.confirmAbsent(recipeID: recipe.id, ingredientID: pea.id)
        XCTAssertEqual(try idea().readiness, .missingSeveral)
        XCTAssertTrue(model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: pea.id))
        try model.match(recipeID: recipe.id, ingredientID: pea.id, foodID: foodIDs[2])
        XCTAssertEqual(try idea().readiness, .missingOne)
        XCTAssertFalse(model.isConfirmedAbsent(recipeID: recipe.id, ingredientID: pea.id))
        pantry.partiallyUncountedFoods = [foodIDs[1]]
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertTrue(model.matches.isEmpty)
        try model.confirmSuggestions([sauce.id: foodIDs[1]], for: recipe)
        let unknown = try XCTUnwrap(try idea().uncertainIngredients.first { $0.id == sauce.id })
        XCTAssertTrue(unknown.hasUnresolvedStock)
        XCTAssertNil(unknown.confirmedShoppingShortfall)
        XCTAssertTrue(try idea().missingIngredients.isEmpty)
    }

    func testGeneralBrowseRanksReadyFirstAndFocusedBatchKeepsItsOwnOrder() async throws {
        let readyIngredient = MealIngredient(name: "Local ready", quantity: q(2))
        let priorityIngredient = MealIngredient(name: "Use first", quantity: q(4))
        var ready = MealTemplate(title: "First dinner", ingredients: [readyIngredient], recipeSteps: [.init("Prepare and serve.")])
        var usesBatch = MealTemplate(title: "Second dinner", ingredients: [priorityIngredient], recipeSteps: [.init("Prepare and serve.")])
        var facts = MealEligibilityEvidence(); facts.requiredAppliances = []
        ready.eligibilityEvidence = facts; usesBatch.eligibilityEvidence = facts
        let pantry = freshPantry([(readyIngredient.name,q(2)), (priorityIngredient.name,q(1))],
                                workspace: LedgerWorkspace(mealTemplates: [ready, usesBatch]), useFirst: [1])
        let useFirst = pantry.freeLots[1]
        for model in [TonightMealModel(), TonightMealModel(batch: .init(originID: pantry.basis.originID, lotID: useFirst.id))] {
            await model.refresh(authorize: { true }, load: { pantry })
            try model.match(recipeID: ready.id, ingredientID: readyIngredient.id, foodID: pantry.foods[0].id)
            try model.match(recipeID: usesBatch.id, ingredientID: priorityIngredient.id, foodID: useFirst.foodID)
            let sections = model.recipeSections
            XCTAssertEqual(sections.matches.map(\.id), model.batch == nil ? [usesBatch.id, ready.id] : [usesBatch.id])
            XCTAssertEqual(sections.needsReview.map(\.id), model.batch == nil ? [] : [ready.id])
            XCTAssertEqual(model.pantryIdeas.first?.id, model.batch == nil ? ready.id : usesBatch.id)
            if model.batch != nil { XCTAssertEqual(model.pantryIdeas.map(\.id), [usesBatch.id]) }
        }
    }

    func testOneReviewedBeanRecountRestoresLinksAndSeparatesThreeQuartersFromOneCup() async throws {
        let bowl = DinnerPatternCatalog.patterns[0]
        let quantities = try bowl.ingredients.map { try XCTUnwrap($0.quantity) }
        let stock = freshPantry(Array(zip(bowl.ingredients.map(\.name), quantities)))
        let bean = stock.foods[1].id
        let beanLot = stock.freeLots[1]
        let unknown = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1, basis: stock.basis,
            foods: stock.foods, freeLots: stock.freeLots.filter { $0.foodID != bean }, unresolvedFoods: [bean], sources: [])
        for measured in [try Rational(3, 4), .one] {
            let model = TonightMealModel()
            await model.refresh(authorize: { true }, load: { unknown })
            let ids = Dictionary(uniqueKeysWithValues: zip(bowl.ingredients.map(\.id), stock.foods.map(\.id)))
            try model.confirmSuggestions(ids, for: bowl)
            try model.confirmEquipment(for: bowl)
            let before = try XCTUnwrap(model.recommendedPantryIdeas.first { $0.id == bowl.id })
            XCTAssertEqual(before.uncertainIngredients.map(\.id), [bowl.ingredients[1].id])
            XCTAssertTrue(before.missingIngredients.isEmpty)
            let links = try XCTUnwrap(model.recountLinks(for: bowl))
            let recounted = TonightMealModel.Input(workspace: stock.workspace, ledgerRevision: 1,
                basis: .init(originID: stock.basis.originID, inventoryRevision: 2, sourceHeads: []),
                foods: stock.foods, freeLots: unknown.freeLots + [.init(id: beanLot.id, foodID: bean, name: beanLot.name,
                    usable: .init(amount: measured, unit: .cup, originalLiteral: measured.description), confirmedAt: now)],
                unresolvedFoods: [], sources: [])
            await model.refresh(authorize: { true }, load: { recounted })
            XCTAssertTrue(model.matches.isEmpty)
            XCTAssertThrowsError(try model.restoreAfterRecount(links, savedRevision: 3))
            try model.restoreAfterRecount(links, savedRevision: 2)
            let after = try XCTUnwrap(model.recommendedPantryIdeas.first)
            XCTAssertEqual(after.id, bowl.id)
            XCTAssertEqual(after.readiness, measured == .one ? .ready : .missingOne)
            XCTAssertEqual(after.missingIngredients.first?.confirmedShoppingShortfall?.amount, measured == .one ? nil : try Rational(1, 4))
            XCTAssertEqual(model.input?.workspace, stock.workspace)
        }
    }

    func testCatalogBrowseSeparatesUnrelatedDishesAndChecksEquipmentMethodAndFrozenStock() async throws {
        let bowl = DinnerPatternCatalog.patterns[0]
        var rows = try bowl.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) }
        rows[1].1 = .init(amount: try Rational(3, 4), unit: .cup, originalLiteral: "3/4")
        let sparse = freshPantry([("Unrelated food", q(2))])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { sparse })
        XCTAssertTrue(model.recommendedPantryIdeas.isEmpty)
        XCTAssertTrue(model.pantryIdeas.contains { $0.id == bowl.id })

        let ambiguous = freshPantry([("Cooked beans", q(2)), ("Cooked beans", q(3))])
        await model.refresh(authorize: { true }, load: { ambiguous })
        XCTAssertTrue(model.recommendedPantryIdeas.isEmpty)
        XCTAssertEqual(model.suggestedFoods(for: bowl.ingredients[1], in: bowl).count, 2)

        var noMethod = MealTemplate(title: "Personal beans", ingredients: bowl.ingredients, recipeSteps: [.init("Warm the beans."), .init("  ")])
        noMethod.eligibilityEvidence = bowl.eligibilityEvidence
        let pantry = freshPantry(rows, workspace: .init(mealTemplates: [noMethod]))
        await model.refresh(authorize: { true }, load: { pantry })
        let links = Dictionary(uniqueKeysWithValues: zip(bowl.ingredients.map(\.id), pantry.foods.map(\.id)))
        try model.confirmSuggestions(links, for: bowl)
        let unresolved = try XCTUnwrap(model.pantryIdeas.first { $0.id == bowl.id })
        XCTAssertEqual(unresolved.readiness, .needsReview)
        XCTAssertEqual(unresolved.missingIngredients.first?.confirmedShoppingShortfall?.amount, try Rational(1, 4))
        try model.confirmEquipment(for: bowl)
        try model.confirmSuggestions(links, for: noMethod)
        try model.confirmEquipment(for: noMethod)
        XCTAssertEqual(model.pantryIdeas.first { $0.id == noMethod.id }?.readiness, .needsReview)
        XCTAssertEqual(model.recommendedPantryIdeas.first?.id, bowl.id)
        XCTAssertEqual(model.recommendedPantryIdeas.first?.readiness, .missingOne)

        let frozen = pantry.freeLots.map { lot in
            ConfirmedStockLot(id: lot.id, foodID: lot.foodID, name: lot.name, usable: lot.usable, confirmedAt: now, source: .freezer)
        }
        for lots in [frozen, pantry.freeLots + frozen.map { .init(id: UUID(), foodID: $0.foodID, name: $0.name,
            usable: $0.usable, confirmedAt: now, source: .freezer) }] {
            let cold = TonightMealModel.Input(workspace: pantry.workspace, ledgerRevision: 1, basis: pantry.basis,
                foods: pantry.foods, freeLots: lots, unresolvedFoods: [], sources: [])
            await model.refresh(authorize: { true }, load: { cold })
            try model.confirmSuggestions(links, for: bowl)
            try model.confirmEquipment(for: bowl)
            let idea = try XCTUnwrap(model.pantryIdeas.first { $0.id == bowl.id })
            XCTAssertTrue(idea.needsThawCheck, "At least part of the beans requires the frozen stock")
            XCTAssertEqual(idea.readiness, .needsReview)
        }
    }

    func testUngroundedCountMeasureIsACheckWithOriginalWordingInsteadOfAReadyDishOrShortfall() async throws {
        let ingredient = MealIngredient(name: "Parsley", quantity: .init(amount: try Rational(2), unit: .count,
            originalLiteral: "2 bunches"))
        var recipe = MealTemplate(title: "Parsley dish", ingredients: [ingredient], recipeSteps: [.init("Prepare and serve.")])
        var equipment = MealEligibilityEvidence()
        equipment.requiredAppliances = []
        recipe.eligibilityEvidence = equipment
        for count in [Int64(1), 2] {
            let pantry = freshPantry([("Parsley", q(count))], workspace: .init(mealTemplates: [recipe]))
            let model = TonightMealModel()
            await model.refresh(authorize: { true }, load: { pantry })
            try model.match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: pantry.foods[0].id)
            let idea = try XCTUnwrap(model.recommendedPantryIdeas.first { $0.id == recipe.id })
            XCTAssertEqual(idea.readiness, .needsReview)
            XCTAssertTrue(idea.missingIngredients.isEmpty)
            XCTAssertTrue(try XCTUnwrap(idea.uncertainIngredients.first).needsShoppingCountReview)
            XCTAssertEqual(ingredient.reviewedAmountLabel, "2 bunches")
        }
    }

    func testReadyWithMeasuredFoodAndHandCheckedSeasoningKeepsUnmeasuredFact() async throws {
        let beans = MealIngredient(name: "Prepared beans", quantity: q(2))
        let salt = MealIngredient(name: "Salt to taste", quantity: nil, checkedWithoutAmount: true)
        var recipe = MealTemplate(title: "Seasoned beans", ingredients: [beans, salt], recipeSteps: [.init("Season and serve the prepared beans.")])
        var kitchen = MealEligibilityEvidence()
        kitchen.requiredAppliances = []
        recipe.eligibilityEvidence = kitchen
        let stock = freshPantry([(beans.name, q(2))], workspace: .init(mealTemplates: [recipe]))
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { stock })
        try model.match(recipeID: recipe.id, ingredientID: beans.id, foodID: stock.foods[0].id)
        let idea = try XCTUnwrap(model.pantryIdeas.first { $0.id == recipe.id })
        XCTAssertEqual(idea.readiness, .ready)
        XCTAssertTrue(TonightMealModel.canChoose(idea.review))
        XCTAssertTrue(idea.review.hasHandCheckedIngredients)
        XCTAssertFalse(idea.review.allIngredientsCovered)
        XCTAssertTrue(idea.uncertainIngredients.isEmpty)
        XCTAssertTrue(idea.missingIngredients.isEmpty)
        XCTAssertNil(idea.review.ingredients.first { $0.id == salt.id }?.coverage)
    }

    func testReviewedStovetopAndEstufaSurviveLanguageChangesWithoutSubstitutingAnotherAppliance() {
        let english = DinnerPatternCatalog.templates { $0 }[1]
        let spanish = DinnerPatternCatalog.templates { $0 == "Stovetop" ? "Estufa" : $0 }[1]
        for (available, recipe) in [("Estufa", english), ("Stovetop", spanish)] {
            var settings = MealPreferenceSettings()
            settings.availableAppliances = [available]
            let saved = MealPreferenceProfile(settings: settings)
            XCTAssertTrue(MealEligibilityPolicy.evaluate(profile: saved, template: recipe).eligible)
            XCTAssertEqual(saved.settings.availableAppliances, [available])
            settings.availableAppliances = ["Microwave"]
            XCTAssertFalse(MealEligibilityPolicy.evaluate(profile: .init(settings: settings), template: recipe).eligible)
        }
    }

    func testOptInCatalogBindingReopensWithoutSavedRecipeAndCannotTransferToPersonalCopy() async throws {
        let recipe = DinnerPatternCatalog.patterns[0]
        let rice = recipe.ingredients[0]
        var input = freshPantry([(rice.name, try XCTUnwrap(rice.quantity))])
        let owner = String(repeating: "b", count: 64)
        input.feedbackOwner = owner
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { input })
        try model.confirmSuggestions([rice.id: input.foods[0].id], for: recipe)
        let memory = try XCTUnwrap(model.rememberedCandidate(recipe: recipe, ingredient: rice))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TonightProductMemory(folder: folder)
        let scope = TonightProductMemory.Scope(ledger: UUID(), pantry: input.basis.originID, owner: owner)
        XCTAssertTrue(try store.records(scope).isEmpty)
        try store.replace(nil, with: memory, scope: scope, authorized: { true })
        input.rememberedProducts = try store.records(scope, in: input.workspace)
        model.invalidate()
        await model.refresh(authorize: { true }, load: { input })
        XCTAssertEqual(model.matches[recipe.id]?[rice.id], input.foods[0].id)
        let copy = TonightMealModel.Input(workspace: .init(mealTemplates: [recipe]), ledgerRevision: 2,
            basis: input.basis, foods: input.foods, freeLots: input.freeLots, unresolvedFoods: [], sources: [],
            feedbackOwner: owner, rememberedProducts: [memory])
        await model.refresh(authorize: { true }, load: { copy })
        XCTAssertNil(model.matches[recipe.id]?[rice.id])
        XCTAssertFalse(model.isBundledRecipe(recipe))
    }

    func testMorePossibleFormsRanksPastaFirstWithoutCreditingAnyUnreviewedFood() async throws {
        let pasta = DinnerPatternCatalog.patterns[1]
        let amounts = try pasta.ingredients.map { try XCTUnwrap($0.quantity) }
        let pantry = freshPantry(Array(zip(["Pasta corta seca", "Salsa de tomate", "Chícharos"], amounts)) +
                                 [("Granos de maíz", amounts[2]), ("Tortilla", q(4))])
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        let originalIDs = Set(DinnerPatternCatalog.patterns.prefix(3).map(\.id))
        XCTAssertEqual(model.pantryIdeas.filter { originalIDs.contains($0.id) }.map(\.suggestedMatchCount), [3, 1, 1])
        XCTAssertEqual(model.pantryIdeas.first?.id, DinnerPatternCatalog.patterns[1].id)
        XCTAssertFalse(model.pantryIdeas.contains { $0.review.hasConfirmedPantryFood || $0.readiness == .ready })
    }

    func testCatalogAliasesCanExcludeAFormButCannotClearWheatOrGlutenRestrictions() async throws {
        let recipe = DinnerPatternCatalog.patterns[2]
        var settings = MealPreferenceSettings()
        settings.exclusions = ["gluten", "wheat"]
        var workspace = LedgerWorkspace()
        try workspace.dinnerPlanning.updateMealPreferences(settings, expectedRevision: nil)
        let pantry = freshPantry(try recipe.ingredients.map { ($0.name, try XCTUnwrap($0.quantity)) }, workspace: workspace)
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        let links = Dictionary(uniqueKeysWithValues: zip(recipe.ingredients.map(\.id), pantry.foods.map(\.id)))
        try model.confirmSuggestions(links, for: recipe)
        let review = try XCTUnwrap(model.pantryIdeas.first { $0.id == recipe.id })
        XCTAssertEqual(review.readiness, .needsReview)
        XCTAssertTrue(review.review.eligibility.unresolved.contains(.ingredientsUnknown))
        XCTAssertFalse(TonightMealModel.canChoose(review.review))
        XCTAssertFalse(MealEligibilityPolicy.evaluate(profile: workspace.dinnerPlanning.privateMealPreferences, template: recipe).eligible)
        settings.exclusions = ["repollo"]
        let exclusions = MealEligibilityPolicy.evaluate(profile: .init(settings: settings), template: recipe)
        XCTAssertTrue(exclusions.blocked.contains(.excluded("repollo")))
        XCTAssertTrue(exclusions.unresolved.contains(.ingredientsUnknown))
        var reviewed = recipe
        reviewed.eligibilityEvidence?.reviewedIngredientDetails = ["wheat flour"]
        settings.exclusions = ["wheat"]
        XCTAssertTrue(MealEligibilityPolicy.evaluate(profile: .init(settings: settings), template: reviewed).blocked.contains(.excluded("wheat")))
    }

    func testSavedPublishedEditionRetainsLocalizedIngredientsAndMethodAfterAnUpdate() throws {
        let english = try XCTUnwrap(DinnerPatternCatalog.originalLanguagePatterns.first)
        let bundleURL = try XCTUnwrap(Bundle.main.url(forResource: "es", withExtension: "lproj"))
        let spanishBundle = try XCTUnwrap(Bundle(url: bundleURL))
        let spanish = try XCTUnwrap(DinnerPatternCatalog.templates {
            spanishBundle.localizedString(forKey: $0, value: nil, table: "Dinners")
        }.first)
        var updated = spanish
        updated.revision += 1
        updated.recipeSteps = [RecipeStep("Nueva versión")]
        let owner = String(repeating: "a", count: 64)
        var workspace = LedgerWorkspace()
        try workspace.saveCatalogRecipe(english, owner: owner, currentCatalog: [english])
        let saved = try XCTUnwrap(workspace.catalogRecipeBookmarks.first)
        let editions = DinnerPatternCatalog.editionsForReading(current: [updated], retained: [spanish])
        let reopened = try XCTUnwrap(saved.recipe(in: editions, workspace: workspace))
        XCTAssertEqual(reopened.title, "Tazones de arroz con frijoles y maíz")
        XCTAssertEqual(reopened.ingredients.map(\.quantity), english.ingredients.map(\.quantity))
        XCTAssertEqual(reopened.recipeSteps?.map(\.instruction), [
            "Calienta el arroz cocido, los frijoles cocidos y los granos de maíz en un sartén.", "Reparte la mezcla en dos tazones."
        ])
        let withdrawn = DinnerPatternCatalog.editionsForReading(current: [], retained: [spanish])
        XCTAssertNil(saved.recipe(in: withdrawn, workspace: workspace))
    }

    func testPublishedCatalogFactsHaveStableLineIDsAndSavedIDCollisionKeepsItsOwnFacts() async throws {
        let english = DinnerPatternCatalog.templates { $0 }
        let localized = DinnerPatternCatalog.templates { "localized " + $0 }
        for (left, right) in zip(english, localized) {
            try left.validate()
            try right.validate()
            XCTAssertEqual(left.revision, 1)
            XCTAssertEqual(left.id, right.id)
            XCTAssertNotEqual(left.title, right.title)
            XCTAssertEqual(left.ingredients.map(\.id), right.ingredients.map(\.id))
            XCTAssertEqual(left.ingredients.map(\.quantity), right.ingredients.map(\.quantity))
            XCTAssertGreaterThanOrEqual(left.recipeSteps?.count ?? 0, 2)
            if english.prefix(3).contains(left) { XCTAssertEqual(left.recipeSteps?.count, 2) }
            XCTAssertTrue(left.recipeSteps?.allSatisfy { !$0.instruction.isEmpty } == true)
        }
        let original = DinnerPatternCatalog.patterns[0]
        var edited = original
        edited.title = "Edited local meal"
        edited.ingredients[0].name = "Unrelated food"
        let pantry = freshPantry([("Arroz cocido", q(2))], workspace: .init(mealTemplates: [edited]))
        let model = TonightMealModel()
        await model.refresh(authorize: { true }, load: { pantry })
        XCTAssertFalse(model.isBundledRecipe(original))
        XCTAssertFalse(model.isBundledRecipe(edited))
        XCTAssertEqual(model.pantryIdeas.filter { $0.id == original.id }.map(\.review.recipe), [edited])
        XCTAssertTrue(model.suggestedFoods(for: edited.ingredients[0], in: edited).isEmpty)
        await model.refresh(authorize: { false }, load: { pantry })
        XCTAssertTrue(model.pantryIdeas.isEmpty)
    }
}
