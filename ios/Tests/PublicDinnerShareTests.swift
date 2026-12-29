import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class PublicDinnerShareTests: XCTestCase {
    func testEveryOriginalCanBeFoundByEitherSendersTitleAndSavedByTheRecipient() throws {
        let originals = PublicDinnerLink.originals
        XCTAssertEqual(originals.map(\.recipe), DinnerPatternCatalog.patterns)
        XCTAssertEqual(Set(originals.map(\.id)).count, originals.count)
        let spanish = try XCTUnwrap(Bundle(url: XCTUnwrap(Bundle.main.url(forResource: "es", withExtension: "lproj"))))
        let owner = String(repeating: "a", count: 64)
        var workspace = LedgerWorkspace()
        for source in DinnerPatternCatalog.originalLanguagePatterns {
            let item = try XCTUnwrap(originals.first { $0.recipe.id == source.id })
            XCTAssertTrue(item.matches(source.title))
            XCTAssertTrue(item.matches(spanish.localizedString(forKey: source.title, value: nil, table: "Dinners")))
            let url = try XCTUnwrap(URL(string: "roominthecart-debug://dinner/" + item.id))
            let received = try XCTUnwrap(PublicDinnerLink(url: url, scheme: "roominthecart-debug"))
            let before = workspace.catalogRecipeBookmarks.count
            for _ in 0..<2 {
                try workspace.saveCatalogRecipe(received.recipe, owner: owner, currentCatalog: DinnerPatternCatalog.patterns)
            }
            XCTAssertEqual(workspace.catalogRecipeBookmarks.count, before + 1)
            let saved = try XCTUnwrap(workspace.catalogRecipeBookmarks.last)
            XCTAssertEqual(saved.owner, owner)
            XCTAssertEqual(saved.recipe(in: DinnerPatternCatalog.readableEditions, workspace: workspace), received.recipe)
        }
        XCTAssertTrue(workspace.mealTemplates.isEmpty)
        XCTAssertTrue(workspace.shops.isEmpty)
        XCTAssertEqual(workspace.dinnerPlanning, LedgerWorkspace().dinnerPlanning)
        XCTAssertEqual(originals.filter { $0.matches("sandwiches atun") }.map(\.id), ["d28"])
    }

    func testIncomingOriginalCannotOverwritePrivateRecipeOrAnotherAdultsBookmark() throws {
        let url = try XCTUnwrap(URL(string: "roominthecart://dinner/d27"))
        let item = try XCTUnwrap(PublicDinnerLink(url: url, scheme: "roominthecart"))
        let owner = String(repeating: "a", count: 64)
        var privateCopy = item.recipe
        privateCopy.title = "Personal recipe"
        var conflict = LedgerWorkspace(mealTemplates: [privateCopy])
        XCTAssertThrowsError(try conflict.saveCatalogRecipe(item.recipe, owner: owner, currentCatalog: DinnerPatternCatalog.patterns))
        XCTAssertTrue(conflict.catalogRecipeBookmarks.isEmpty)
        XCTAssertEqual(conflict.mealTemplates, [privateCopy])
        XCTAssertFalse(item.recipeText.contains(privateCopy.title))
        XCTAssertTrue(PublicDinnerLink.originals.filter { $0.matches(privateCopy.title) }.isEmpty)
        var workspace = LedgerWorkspace()
        try workspace.saveCatalogRecipe(item.recipe, owner: owner, currentCatalog: DinnerPatternCatalog.patterns)
        let saved = try XCTUnwrap(workspace.catalogRecipeBookmarks.first)
        XCTAssertThrowsError(try workspace.removeCatalogRecipe(saved, owner: String(repeating: "b", count: 64)))
        XCTAssertEqual(workspace.catalogRecipeBookmarks, [saved])
    }

    func testOnlyBundledOriginalsRoundTripThroughThePublicRoute() throws {
        for recipe in ThreeFoods.recipes {
            let link = try XCTUnwrap(PublicDinnerLink(recipe: recipe))
            let url = try XCTUnwrap(URL(string: "roominthecart://dinner/" + link.id))
            XCTAssertEqual(PublicDinnerLink(url: url, scheme: "roominthecart")?.recipe, recipe)
            XCTAssertNil(PublicDinnerLink(url: url, scheme: "roominthecart-debug"))
            XCTAssertNil(PublicDinnerLink(url: url, scheme: nil))
            if (1...29).contains(try XCTUnwrap(Int(link.id.dropFirst()))) {
                XCTAssertEqual(link.page?.absoluteString, "https://api.roominthecart.com/dinner/" + link.id)
            } else {
                XCTAssertNil(link.page, "No public link before the companion site has the dish.")
            }
            XCTAssertTrue(link.recipeText.contains(publicDinnerText("Original recipes")))
            XCTAssertFalse(link.recipeText.contains("://"))
            XCTAssertTrue(link.recipeText.contains(recipe.title))
            for item in recipe.ingredients {
                XCTAssertTrue(link.recipeText.contains(item.name))
                XCTAssertTrue(link.recipeText.contains(item.reviewedAmountLabel))
            }
            for step in recipe.recipeSteps ?? [] { XCTAssertTrue(link.recipeText.contains(step.instruction)) }
            XCTAssertFalse(link.recipeText.contains(recipe.id.uuidString))
            var edited = recipe
            edited.notes = "Private note"
            XCTAssertNil(PublicDinnerLink(recipe: edited))
            edited = recipe
            edited.ingredients[0].name = "Personal pantry name"
            XCTAssertNil(PublicDinnerLink(recipe: edited))
        }
    }

    func testNoUnknownRecipesExtraFieldsOrInvitationRoutes() throws {
        XCTAssertNil(PublicDinnerLink(recipe: MealTemplate(title: "Private dinner")))
        for path in ["dinner/d00", "dinner/d1", "dinner/d01/", "dinner/%6401", "dinner/d01?user=test",
                     "dinner/d01#token=private", "person@dinner/d01", "invitation-dinner/d01", "dinner:80/d01"] {
            let url = try XCTUnwrap(URL(string: "roominthecart://" + path))
            XCTAssertNil(PublicDinnerLink(url: url, scheme: "roominthecart"))
        }
    }
}
