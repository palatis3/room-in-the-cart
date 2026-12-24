import CoreDomain
import XCTest
@testable import RoomInTheCart

@MainActor final class PublicDinnerShareTests: XCTestCase {
    func testOnlyBundledOriginalsRoundTripThroughThePublicRoute() throws {
        for recipe in ThreeFoods.recipes {
            let link = try XCTUnwrap(PublicDinnerLink(recipe: recipe))
            let url = try XCTUnwrap(URL(string: "roominthecart://dinner/" + link.id))
            XCTAssertEqual(PublicDinnerLink(url: url, scheme: "roominthecart")?.recipe, recipe)
            XCTAssertNil(PublicDinnerLink(url: url, scheme: "roominthecart-debug"))
            XCTAssertNil(PublicDinnerLink(url: url, scheme: nil))
            #if PUBLIC_DINNER_PAGES_LIVE
            XCTAssertEqual(link.page?.absoluteString, "https://api.roominthecart.com/dinner/" + link.id)
            #else
            XCTAssertNil(link.page)
            #endif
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
