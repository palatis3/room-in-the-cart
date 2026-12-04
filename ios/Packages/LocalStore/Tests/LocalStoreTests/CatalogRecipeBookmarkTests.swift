import CoreDomain
import Foundation
import LocalStore
import XCTest

final class CatalogRecipeBookmarkTests: XCTestCase {
    private let owner = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private let recipe = MealTemplate(title: "Rice bowls", servings: try! Rational(2),
        ingredients: [MealIngredient(name: "Rice", quantity: Quantity(amount: .one, unit: .cup, originalLiteral: "1"))],
        revision: 1, recipeSteps: [RecipeStep("Warm the rice.")])

    func testBookmarkReopensFromSQLiteWithoutChangingAListPlanOrRecipeSlot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("ledger.sqlite")
        let store = try LedgerStore(url: url)
        let original = LedgerWorkspace(mealTemplates: [MealTemplate(title: "My free recipe")])
        let encoder = JSONEncoder()
        let old = try encoder.encode(original)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("catalogRecipeBookmarks"))
        var workspace = try JSONDecoder().decode(LedgerWorkspace.self, from: old)
        try workspace.saveCatalogRecipe(recipe, owner: owner, currentCatalog: [recipe])
        try workspace.saveCatalogRecipe(recipe, owner: owner, currentCatalog: [recipe])
        try workspace.saveCatalogRecipe(recipe, owner: other, currentCatalog: [recipe])
        XCTAssertEqual(workspace.withoutRecipeShortcuts(), original)
        try await store.save(payload: encoder.encode(workspace), expectedRevision: 0, operationID: UUID(), savedAt: Date())

        let reopened = try LedgerStore(url: url)
        let latest = try await reopened.load()
        var persisted = try JSONDecoder().decode(LedgerWorkspace.self, from: XCTUnwrap(latest).payload)
        let reference = try XCTUnwrap(persisted.catalogRecipeBookmarks.first { $0.owner == owner })
        XCTAssertEqual(persisted.catalogRecipeBookmarks.count, 2)
        XCTAssertEqual(reference.recipe(in: [recipe], workspace: persisted), recipe)
        XCTAssertThrowsError(try persisted.removeCatalogRecipe(reference, owner: other))
        try persisted.removeCatalogRecipe(reference, owner: owner)
        try persisted.removeCatalogRecipe(reference, owner: owner)
        XCTAssertEqual(persisted.catalogRecipeBookmarks.map(\.owner), [other])
        XCTAssertEqual(persisted.withoutRecipeShortcuts(), original)
        try await reopened.save(payload: encoder.encode(persisted), expectedRevision: 1, operationID: UUID(), savedAt: Date())
        let after = try await store.load()
        XCTAssertEqual(try JSONDecoder().decode(LedgerWorkspace.self, from: XCTUnwrap(after).payload), persisted)
    }

    func testPublishedRevisionAndLanguageAreResolvedWithoutCrossingSourceBoundaries() throws {
        var workspace = LedgerWorkspace()
        try workspace.saveCatalogRecipe(recipe, owner: owner, currentCatalog: [recipe])
        let bookmark = try XCTUnwrap(workspace.catalogRecipeBookmarks.first)
        var newer = recipe
        newer.revision += 1
        newer.recipeSteps = [RecipeStep("Revised steps.")]
        var spanish = recipe
        spanish.title = "Tazones de arroz"
        spanish.recipeSteps = [RecipeStep("Calienta el arroz.")]
        XCTAssertEqual(bookmark.recipe(in: [recipe, newer], workspace: workspace), recipe)
        XCTAssertEqual(bookmark.recipe(in: [spanish, newer], workspace: workspace), spanish)
        XCTAssertNil(bookmark.recipe(in: [newer], workspace: workspace))
        XCTAssertNil(bookmark.recipe(in: [], workspace: workspace))
        try workspace.removeCatalogRecipe(bookmark, owner: owner)
        XCTAssertThrowsError(try workspace.restoreCatalogRecipe(bookmark, owner: owner, readableCatalog: [newer]))
        XCTAssertThrowsError(try workspace.restoreCatalogRecipe(bookmark, owner: other, readableCatalog: [recipe, newer]))
        try workspace.restoreCatalogRecipe(bookmark, owner: owner, readableCatalog: [recipe, newer])
        XCTAssertThrowsError(try workspace.saveCatalogRecipe(newer, owner: owner, currentCatalog: [recipe]))
        workspace.mealTemplates.append(recipe)
        XCTAssertNil(bookmark.recipe(in: [recipe, newer], workspace: workspace))
        XCTAssertThrowsError(try workspace.saveCatalogRecipe(recipe, owner: other, currentCatalog: [recipe]))
        XCTAssertEqual(workspace.catalogRecipeBookmarks, [bookmark])
    }
}
