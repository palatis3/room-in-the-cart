import XCTest
import CoreDomain
import RecordArchive
@testable import RoomInTheCart

final class MealPrepPostTests: XCTestCase {
    private let caption = """
    Recipe 1: Rice bowls
    Serves 2
    Ingredients
    1 cup cooked rice
    2 eggs
    Steps
    1. Heat the rice.
    2. Top with cooked eggs.

    Recipe 2: Egg tacos
    Ingredients
    2 eggs
    4 tortillas
    Steps
    Fill the warm tortillas.

    Recipe 3: Rice wraps
    Ingredients
    1 cup cooked rice
    2 tortillas
    1–2 tomatoes
    """
    private let link = "https://example.test/post/123"

    func testShopperPricesTheCombinedDinnersOnceAndKeepsTheSourcePrivate() throws {
        var dishes = try MealPrepPost.split(caption, sourceURL: link)
        XCTAssertEqual(dishes.map(\.title), ["Rice bowls", "Egg tacos", "Rice wraps"])
        XCTAssertEqual(dishes.map(\.yieldText), ["Serves 2", "", ""])
        XCTAssertEqual(dishes.last?.unclear, ["1–2 tomatoes"])
        XCTAssertThrowsError(try MealPrepBatch(dishes, paid: false, title: "This week"))
        for index in dishes.indices { dishes[index].approved = true }
        let batch = try MealPrepBatch(dishes, paid: false, title: "This week")
        let imported = try RecipeImporter.stage(batch.libraryDocument()).recipes
        XCTAssertEqual(imported, batch.recipes)
        XCTAssertEqual(imported.map(\.sourceURL), [link, link, link])
        XCTAssertEqual(imported.first?.steps.count, 2)
        XCTAssertNil(imported.last?.suggestedServings)
        XCTAssertEqual(batch.omitted, ["Rice wraps · 1–2 tomatoes"])
        let cart = batch.shopping
        XCTAssertNil(cart.sourceURL)
        XCTAssertTrue(cart.notes.isEmpty)
        XCTAssertEqual(cart.ingredients.map(\.name), ["cooked rice", "eggs", "tortillas"])
        XCTAssertEqual(cart.ingredients.compactMap { $0.quantity?.amount }, [try Rational(2), try Rational(4), try Rational(6)])

        let shop = ShoppingLedger(title: "Weekend", basis: .init(currency: .usd))
        var workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id)
        let now = Date(), origin = UUID()
        let match = try PantryMealMatcher.review(recipe: cart, reviewedFoods: [:], globallyFreeLots: [],
                                                 unresolvedFoods: [], profile: nil)
        let plan = try RecipeShoppingPlan(original: cart, saved: false, match: match, basis: nil)
        let rice = try XCTUnwrap(cart.ingredients.first)
        let pack = PackOffer(id: "rice", label: "2 cups", usableQuantity: rice.quantity, price: Money(minorUnits: 350))
        let price = try TonightPurchaseEstimate.ReviewedPack(offer: pack, source: "Shelf", date: now)
        let estimate = try TonightPurchaseEstimate.estimate(match, workspace: workspace, workspaceID: origin,
                                                            shopID: shop.id, at: now, reviewedPacks: [rice.id: price])
        XCTAssertEqual(estimate.packages.first?.count, 1)
        XCTAssertEqual(estimate.subtotal, Money(minorUnits: 350))
        XCTAssertFalse(estimate.complete)
        let access = DinnerAccessContext(scope: .local(workspaceID: origin), actorID: "adult",
            receiptOwner: String(repeating: "b", count: 64), shopID: shop.id, assignedShopperID: "adult",
            canPlan: true, canReadBudget: false, hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        let review = try SavedDinnerReview(recipe: cart, action: .groceries(Set(plan.missing.map(\.id))),
            workspace: workspace, access: access, phase: .draft, at: now, shopping: plan)
        XCTAssertTrue(workspace.shops[0].lines.isEmpty)
        try review.apply(to: &workspace, access: access, phase: .draft, at: now)
        try review.apply(to: &workspace, access: access, phase: .draft, at: now)
        XCTAssertEqual(workspace.shops[0].lines.count, 3)
        XCTAssertTrue(workspace.shops[0].mealOccurrences.isEmpty)
        XCTAssertTrue(workspace.mealTemplates.isEmpty)
        let saved = String(decoding: try JSONEncoder().encode(workspace), as: UTF8.self)
        XCTAssertFalse(saved.contains("example.test"))
        XCTAssertFalse(saved.contains("Rice bowls"))
    }

    func testScreenshotsKeepTheirOwnLinksAndEditsRevokeOnlyTheirApproval() throws {
        let shots = """
        Caldo
        Porciones: 2
        Ingredientes
        1 taza de arroz cocido
        1 taza de arroz seco
        Fuente: https://example.test/caldo
        ---
        Ensalada
        Ingredientes
        2 tazas de arroz cocido
        100 g de arroz cocido
        Sal al gusto
        https://example.test/ensalada
        """
        var dishes = try MealPrepPost.split(shots)
        XCTAssertEqual(dishes.map(\.link), ["https://example.test/caldo", "https://example.test/ensalada"])
        XCTAssertEqual(dishes.last?.unclear, ["Sal al gusto"])
        for index in dishes.indices { dishes[index].approved = true }
        let batch = try MealPrepBatch(dishes, paid: false, title: "Comidas")
        XCTAssertEqual(batch.merged, ["arroz cocido"])
        XCTAssertEqual(batch.shopping.ingredients.count, 3)
        XCTAssertEqual(batch.shopping.ingredients.first?.quantity?.amount, try Rational(3))
        dishes[0].ingredients = "1 taza de arroz"
        XCTAssertFalse(dishes[0].approved)
        XCTAssertEqual(try MealPrepBatch(dishes, paid: false, title: "Comidas").recipes.map(\.title), ["Ensalada"])
        dishes[0].link = "https://user:password@example.test"
        XCTAssertThrowsError(try dishes[0].recipe())
    }

    func testFreeSelectionAndDuplicateGuardNeverTruncateOrDoubleAnApprovedDish() throws {
        let text = (1...4).map { "Dish \($0): Eggs \($0)\n2 eggs" }.joined(separator: "\n")
        var dishes = try MealPrepPost.split(text)
        for index in dishes.indices { dishes[index].approved = true }
        XCTAssertThrowsError(try MealPrepBatch(dishes, paid: false, title: "Week"))
        XCTAssertEqual(try MealPrepBatch(dishes, paid: true, title: "Week").recipes.count, 4)
        XCTAssertThrowsError(try MealPrepBatch([dishes[0], dishes[0]], paid: false, title: "Week"))
        XCTAssertThrowsError(try MealPrepPost.split(String(repeating: "X", count: 20_001)))
    }

    func testBlankSectionGapsDoNotSplitDishesAndKnownPiecePluralsCombine() throws {
        var dishes = try MealPrepPost.split("""
        Breakfast
        Serves 1

        Ingredients:
        • 1 egg
        250 g rice
        1 cup rice
        Steps:
        1. Cook the rice.
        2. Add the egg.

        Dinner
        Ingredients:
        2 eggs
        0.5 kg rice
        1 cup rice and 2 eggs
        """)
        XCTAssertEqual(dishes.map(\.title), ["Breakfast", "Dinner"])
        for index in dishes.indices { dishes[index].approved = true }
        let batch = try MealPrepBatch(dishes, paid: false, title: "Today")
        XCTAssertEqual(batch.shopping.ingredients.compactMap { $0.quantity?.amount }, [try Rational(3), try Rational(750), .one])
        XCTAssertEqual(batch.omitted, ["Dinner · 1 cup rice and 2 eggs"])
    }

    @MainActor func testLibraryReviewStaysPendingUntilConfirmedThenDetectsDuplicates() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = try RecoveryRegistry(url: directory.appendingPathComponent("manifest.json"))
        let model = RecordsToolsModel(registry: registry, snapshot: { .init() },
            validateNativePayload: { try RecordsNativeCodec.validate($0) }, openRecovered: { _ in })
        var dishes = try MealPrepPost.split(caption, sourceURL: link)
        dishes[0].approved = true
        dishes[2].approved = true
        let batch = try MealPrepBatch(dishes, paid: false, title: "Week")
        try await model.stageMealPrepPost(batch)
        XCTAssertEqual(model.review?.rows.count, 2)
        let pending = try await registry.refreshList()
        XCTAssertTrue(pending.isEmpty)
        await model.applyReviewedImport()
        let saved = try await registry.refreshList()
        XCTAssertEqual(Set(saved.map(\.record.title)), ["Rice bowls", "Rice wraps"])
        try await model.stageMealPrepPost(batch)
        XCTAssertNil(model.review)
        XCTAssertEqual(model.recipeReport?.duplicateCount, 2)
    }
}
