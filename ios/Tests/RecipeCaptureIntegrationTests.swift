import XCTest
import CoreDomain
import RecordArchive
@testable import RoomInTheCart

final class RecipeCaptureIntegrationTests: XCTestCase {
    func testPastedFamilyNotesProposeOnlySupportedAmountsAndKeepOtherWording() throws {
        let note = "Sweet potato pita pockets\nServes 4\nPrep time: 25 minutes\n2 sweet potatoes\n4 pitas\nRoast the potatoes, then fill the pitas."
        let result = try RecipeOCRParser.draft(note, familyNote: true)
        XCTAssertEqual(result.title, "Sweet potato pita pockets")
        XCTAssertEqual(result.servings, "4")
        XCTAssertEqual(result.prepMinutes, 25)
        XCTAssertEqual(result.ingredientLines, ["2 sweet potatoes", "4 pitas"])
        let rows = result.ingredientLines.map(ImportedRecipe.ingredientDraft)
        XCTAssertEqual(rows.map(\.name), ["sweet potatoes", "pitas"])
        XCTAssertEqual(rows.map { $0.quantity?.amount }, [try Rational(2), try Rational(4)])
        XCTAssertEqual(result.instructionLines, ["Roast the potatoes, then fill the pitas."])
        XCTAssertTrue(result.unclassifiedText.isEmpty)
        XCTAssertFalse(result.confirmed)

        let spanish = try RecipeOCRParser.draft("Sopa\nPorciones: 4\nTiempo de preparación: 15 min\n2 camotes\n2–3 tazas de caldo\nHierve los camotes.", familyNote: true)
        XCTAssertEqual(spanish.prepMinutes, 15)
        XCTAssertEqual(spanish.ingredientLines, ["2 camotes"])
        XCTAssertEqual(spanish.unclassifiedText, "2–3 tazas de caldo")
        XCTAssertEqual(spanish.instructionLines, ["Hierve los camotes."])
    }

    func testPastedRecipeStepsHeadingsKeepNumberedDirectionsOutOfIngredients() throws {
        let beans = ["1 cup black beans", "1 cup cooked rice"]
        let frijoles = ["1 taza de frijoles negros", "1 taza de arroz cocido"]
        for (title, ingredientsHeading, ingredients, heading, step) in [
            ("Weeknight bean bowl", "Ingredients", beans, "Steps", "1. Warm the beans and rice together."),
            ("Weeknight bean bowl", "Ingredients:", beans, "STEPS:", "1. Warm the beans and rice together."),
            ("Tazón de frijoles", "Ingredientes", frijoles, "Pasos", "1. Calienta los frijoles y el arroz."),
            ("Tazón de frijoles", "Ingredientes:", frijoles, "Modo de preparación:", "1. Calienta los frijoles y el arroz."),
            ("Tazón de frijoles", "Ingredientes:", frijoles, "Procedimiento:", "1. Calienta los frijoles y el arroz.")
        ] {
            let lines = [title, ingredientsHeading] + ingredients + [heading, step]
            let draft = try RecipeOCRParser.draft(lines.joined(separator: "\n"), familyNote: true)
            XCTAssertEqual(draft.title, title)
            XCTAssertEqual(draft.ingredientLines, ingredients)
            XCTAssertEqual(draft.instructionLines, [step])
            XCTAssertEqual(draft.familyLines.map(\.id), [2, 3, 5])
            XCTAssertEqual(draft.familyLines.map(\.suggestedUse), [.ingredient, .ingredient, .step])
        }

        let product = "Steps Bakery breadcrumbs"
        let draft = try RecipeOCRParser.draft("Bean bowl\nIngredients:\n" + product + "\nInstructions:\nWarm the beans.", familyNote: true)
        XCTAssertEqual(draft.ingredientLines, [product])
        XCTAssertEqual(draft.instructionLines, ["Warm the beans."])
    }

    @MainActor func testPastedBreadShortfallKeepsItsReviewedSliceMeasure() throws {
        let source = try RecipeOCRParser.draft("Eggy bread\nServes 2\n2 slices bread\n2 eggs", familyNote: true)
        XCTAssertEqual(source.ingredientLines, ["2 slices bread", "2 eggs"])
        let bread = try ImportedRecipe.ingredientDraft(XCTUnwrap(source.ingredientLines.first))
        let amount = try XCTUnwrap(bread.quantity)
        XCTAssertEqual(bread.name, "bread")
        XCTAssertEqual(bread.originalWording, "2 slices bread")
        XCTAssertTrue(mealIngredientShortfall(amount, ingredient: bread.name).contains("2 slices"))
    }

    func testFamilyLineChoicesKeepDuplicateSourcePositionsAndEditsThroughUndo() throws {
        let source = "Bowl\r\nServes 2\r\n 1 banana \r\n1 cup yogurt\r\n1 banana\r\nSlice thinly.\r\nServe cold.\r\nFor 2 tomorrow"
        let draft = try RecipeOCRParser.draft(source, familyNote: true)
        var review = FamilyRecipeLineReview(draft.familyLines)
        let unknown = review.undecided
        XCTAssertEqual(unknown.map(\.wording), [" 1 banana ", "1 banana", "Slice thinly.", "For 2 tomorrow"])
        review.choose(.note, for: unknown[1].id)
        review.choose(.ingredient, for: unknown[0].id)
        review.choose(.step, for: unknown[2].id)
        review.choose(.note, for: unknown[3].id)
        XCTAssertEqual(review.notes, "1 banana\nFor 2 tomorrow")
        XCTAssertEqual(review.instructions, ["Slice thinly.", "Serve cold."])
        let index = try XCTUnwrap(review.rows.firstIndex { $0.id == unknown[2].id })
        review.rows[index].instruction = "Slice very thinly."
        review.choose(.note, for: unknown[2].id)
        XCTAssertEqual(review.undo(), unknown[2].id)
        XCTAssertEqual(review.instructions, ["Slice very thinly.", "Serve cold."])
        XCTAssertEqual(review.rows[index].wording, "Slice thinly.")
        let evidence = try RecipeSourceEvidence(captureID: UUID(), originalText: source, kind: .pasted)
        XCTAssertEqual(try JSONDecoder().decode(RecipeSourceEvidence.self, from: JSONEncoder().encode(evidence)).originalText, source)
        XCTAssertTrue(review.undecided.isEmpty)
    }

    func testExplicitProduceCountKeepsPackagesAndUncertainAmountsForReviewInBothLanguages() throws {
        for (line, name) in [("1 banana", "banana"), ("1 plátano", "plátano")] {
            XCTAssertNil(ImportedRecipe.ingredientDraft(line).quantity)
            let ingredient = ImportedRecipe.ingredientDraft(line, classifiedAsIngredient: true)
            XCTAssertEqual(ingredient.name, name)
            XCTAssertEqual(ingredient.quantity?.amount, .one)
            XCTAssertEqual(ingredient.quantity?.unit, .count)
            XCTAssertEqual(ingredient.originalWording, line)
        }
        for raw in ["1 banana bunch", "2–3 plátanos", "2 mystery bags"] {
            XCTAssertNil(ImportedRecipe.ingredientDraft(raw, classifiedAsIngredient: true).quantity)
        }
    }

    func testEditingRecipePreservesOriginalEvidenceAndRevisionRules() throws {
        let evidence = try RecipeSourceEvidence(captureID: UUID(), originalText: "Original recipe\nServes 2", kind: .pasted)
        let original = MealTemplate(title: "Reviewed recipe", servings: try Rational(2),
            ingredients: [MealIngredient(name: "Rice", quantity: nil)], notes: "Reviewed instructions", sourceEvidence: evidence)
        var draft = DinnerTemplateDraft(original)
        XCTAssertEqual(try draft.template(), original)
        draft.title = "Our variation"; draft.notes = "Our revised instructions"; draft.source = "https://example.com/moved"
        let edited = try draft.template()
        XCTAssertEqual(edited.sourceEvidence, evidence)
        XCTAssertEqual(edited.revision, original.revision + 1)
        XCTAssertEqual(edited.ingredients, original.ingredients)
    }
}
